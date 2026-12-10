import Foundation
import CoreGraphics

extension Workshop {
    /// What a printed repair order says: which parts were replaced, on which iPhone, under which order number.
    /// Works on the raw fields of the current FileMaker record, whatever they are called.
    public struct Repair: Equatable, Sendable {
        public var kinds: [PartKind]
        public var model: String?
        /// Order number if a field looks like one (Auftrag, RMA, Vorgang …), else nil.
        public var order: String?
        /// Stable key for "already booked": the order number, or a hash of all field values.
        public var key: String
        /// Digits of the order-like numbers this record carries (the order itself first, then labelled ones such as
        /// "AN-Nr", "Rechnung", "Beleg"). Stored with a booking so a later receipt showing one of them is recognised.
        public var numbers: [String] = []
        /// Every number on the record that might be an order number (the above plus lone 6–12-digit values),
        /// checked against bookings already made.
        public var seenNumbers: [String] = []
    }

    public enum RepairDetector {
        static let battery = #"(akku|batterie|battery)[\s\-/]*(tausch|wechsel|ersatz|austausch|replacement|swap|service)|(akku|batterie|battery)\s+(ge)?(tauschen|wechseln|getauscht|gewechselt|ersetzt|ersetzen|erneuert|erneuern|replaced)"#
        static let display = #"(display|bildschirm|screen|lcd|oled)[\s\-/]*(tausch|wechsel|ersatz|austausch|replacement|swap)|(display|bildschirm|screen)\s+(ge)?(tauschen|wechseln|getauscht|gewechselt|ersetzt|ersetzen|erneuert|erneuern|replaced)"#
        // Spaces/tabs only between the words, so a model at the end of a field doesn't swallow the line break.
        static let model = #"iphone[ \t]*(?:se(?:[ \t]*\(?[ \t]*[1-9]\.?[ \t]*(?:gen(?:eration)?)?[ \t]*\)?)?|1[0-9](?:[ \t]*(?:pro[ \t]*max|pro|plus|mini|e))?|[1-9](?:[ \t]*(?:plus|s[ \t]*plus|s))?|x[sr]?(?:[ \t]*max)?|air)"#
        static let excludedOrderNames = ["pos", "anzahl", "menge", "seite", "zeile", "lfd", "stück", "stueck", "serien", "kunden", "artikel", "imei", "telefon", "mobil", "kd.", "plz", "herstell", "bestell", "kbb", "kgb", "ticket-id"]
        static let orderNames = ["auftrag", "rma", "vorgang", "ticket", "repair", "reparatur-nr", "reparaturnr", "rep-nr", "repnr", "job", "nummer", "nr"]

        /// `fields`: name → value of the current record (names may be empty when unknown).
        public static func analyze(_ fields: [(name: String, value: String)]) -> Repair? {
            let text = fields.map(\.value).joined(separator: "\n")
            var kinds: [PartKind] = []
            if matches(battery, in: text) || fields.contains(where: { RepairWords.mentions(.battery, in: $0.value) || (RepairWords.isFaultField($0.name) && RepairWords.fault(.battery, in: $0.value)) }) { kinds.append(.battery) }
            if matches(display, in: text) || fields.contains(where: { RepairWords.mentions(.display, in: $0.value) || (RepairWords.isFaultField($0.name) && RepairWords.fault(.display, in: $0.value)) }) { kinds.append(.display) }
            guard !kinds.isEmpty else { return nil }
            let order = orderNumber(fields)
            let key = order.map { "order:" + $0 } ?? "fields:" + fingerprint(fields.map(\.value))
            let related = relatedNumbers(fields, order: order)
            return Repair(kinds: kinds, model: iPhoneModel(in: text) ?? modelFromDeviceField(fields), order: order, key: key,
                          numbers: related.numbers, seenNumbers: related.seen)
        }

        /// First iPhone model mentioned, tidied ("iphone13pro max" → "iPhone 13 Pro Max").
        public static func iPhoneModel(in text: String) -> String? {
            guard let range = text.range(of: model, options: [.regularExpression, .caseInsensitive]) else { return nil }
            var rest = String(text[range]).lowercased().replacingOccurrences(of: "iphone", with: "")
            rest = rest.replacingOccurrences(of: #"([0-9])([a-z])"#, with: "$1 $2", options: .regularExpression)
            rest = rest.replacingOccurrences(of: #"([a-z])([0-9])"#, with: "$1 $2", options: .regularExpression)
            rest = rest.replacingOccurrences(of: #"promax"#, with: "pro max", options: .regularExpression)
            let words = rest.split(whereSeparator: \.isWhitespace).map { word -> String in
                switch word {
                case "se", "xs", "xr", "x": return word.uppercased()
                default: return word.prefix(1).uppercased() + word.dropFirst()
                }
            }
            return (["iPhone"] + words).joined(separator: " ")
        }

        /// One text element of a FileMaker window as the macOS Accessibility API shows it.
        public struct ScreenItem: Equatable {
            public var role: String
            /// The element's own title/description (FileMaker sometimes puts the field label here).
            public var label: String
            public var value: String
            public var frame: CGRect
            /// Inside a list/portal row (other records): never labelled by texts around it.
            public var inList: Bool
            public init(role: String, label: String = "", value: String, frame: CGRect, inList: Bool = false) {
                self.role = role; self.label = label; self.value = value; self.frame = frame; self.inList = inList
            }
            var isInput: Bool { ["AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton", "AXCell"].contains(role) }
        }

        /// Turns what is on screen into name/value fields: each input field gets the label left of it on the
        /// same row, or right above it; texts that are no label (e.g. merge fields) come along without a name.
        public static func fields(fromScreen items: [ScreenItem]) -> [(name: String, value: String)] {
            let clean = items.map { item -> ScreenItem in
                var item = item
                item.value = visible(item.value).trimmingCharacters(in: .whitespacesAndNewlines)
                item.label = visible(item.label).trimmingCharacters(in: .whitespacesAndNewlines)
                return item
            }
            let texts = clean.enumerated().filter { $0.element.role == "AXStaticText" && !$0.element.value.isEmpty && !$0.element.inList }
            var usedLabels = Set<Int>()
            var result: [(name: String, value: String)] = []
            for input in clean where input.isInput {
                var name = input.label
                if name.isEmpty, !input.inList {
                    let f = input.frame
                    let tolerance = max(f.height, 12)
                    let left = texts.filter { $0.element.frame.maxX <= f.minX + 6 && abs($0.element.frame.midY - f.midY) < tolerance && f.minX - $0.element.frame.maxX < 260 }
                        .min { f.minX - $0.element.frame.maxX < f.minX - $1.element.frame.maxX }
                    let above = texts.filter { $0.element.frame.maxY <= f.minY + 4 && f.minY - $0.element.frame.maxY < 30
                                               && $0.element.frame.minX < f.maxX && $0.element.frame.maxX > f.minX }
                        .min { f.minY - $0.element.frame.maxY < f.minY - $1.element.frame.maxY }
                    if let label = left ?? above { name = label.element.value; usedLabels.insert(label.offset) }
                }
                name = name.trimmingCharacters(in: CharacterSet(charactersIn: ":").union(.whitespaces))
                guard !input.value.isEmpty else { continue }
                result.append((name, input.value))
            }
            for (index, text) in texts where !usedLabels.contains(index) { result.append(("", text.value)) }
            for item in clean where item.inList && item.role == "AXStaticText" && !item.value.isEmpty { result.append(("", item.value)) }
            return result
        }

        /// Order number and iPhone model of one reading, for remembering "order → model" while the Artikel tab is shown.
        public static func orderAndModel(_ fields: [(name: String, value: String)]) -> (order: String?, model: String?) {
            let text = fields.map(\.value).joined(separator: "\n")
            return (orderNumber(fields), iPhoneModel(in: text) ?? modelFromDeviceField(fields))
        }

        /// Several readings of the screen (now, and the windows of the last seconds): the first one with a repair,
        /// preferring one that also names the iPhone; a missing model may come from another reading of the same order.
        public static func best(_ readings: [[(name: String, value: String)]]) -> (fields: [(name: String, value: String)], repair: Repair)? {
            // Only readings of the order on screen now – never book from another order seen seconds before.
            let nowOrder = readings.first.flatMap { orderNumber($0) }
            let relevant = readings.enumerated().filter { index, fields in
                index == 0 || (nowOrder != nil && orderNumber(fields) == nowOrder)
            }.map(\.element)
            guard var chosen = relevant.lazy.compactMap({ fields in analyze(fields).map { (fields: fields, repair: $0) } }).first else { return nil }
            if chosen.repair.model == nil, let order = chosen.repair.order {
                for fields in relevant where orderNumber(fields) == order {
                    let text = fields.map(\.value).joined(separator: "\n")
                    if let model = iPhoneModel(in: text) ?? modelFromDeviceField(fields) { chosen.repair.model = model; break }
                }
            }
            return chosen
        }

        /// "Modell: 13 Pro" / "Gerät: SE 2020" without the word iPhone.
        static func modelFromDeviceField(_ fields: [(name: String, value: String)]) -> String? {
            let names = ["modell", "model", "gerät", "geraet", "device", "typ", "produkt", "artikel"]
            for field in fields where names.contains(where: { field.name.lowercased().contains($0) }) {
                if let found = iPhoneModel(in: "iPhone " + field.value.trimmingCharacters(in: .whitespacesAndNewlines)) { return found }
            }
            return nil
        }

        /// Without invisible format characters (FileMaker puts e.g. U+200E after "iPhone 14").
        public static func visible(_ text: String) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        }

        /// An order number has at least 3 digits ("28601293", "24-2006", "R-3310") – not "1" from a position or quantity.
        public static func isPlausibleOrder(_ raw: String) -> Bool { plausibleOrder(raw) == raw }
        static func plausibleOrder(_ raw: String) -> String? {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 40, !value.contains("\n"), value.filter(\.isNumber).count >= 3 else { return nil }
            return value
        }

        static func orderNumber(_ fields: [(name: String, value: String)]) -> String? {
            // A label that is exactly "Nummer"/"Auftrag" wins over "Seriennummer" or "Kundennummer".
            let bare = { (name: String) in name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ":.#").union(.whitespaces)) }
            for wanted in orderNames {
                for field in fields where bare(field.name) == wanted || bare(field.name) == wanted + "nummer" || bare(field.name) == wanted + "-nr" {
                    if let value = plausibleOrder(field.value) { return value }
                }
            }
            for wanted in orderNames {
                for field in fields where field.name.lowercased().contains(wanted) && !excludedOrderNames.contains(where: { field.name.lowercased().contains($0) }) {
                    if let value = plausibleOrder(field.value) { return value }
                }
            }
            return unlabeledOrder(fields)
        }

        /// Print preview without labels: a number of 6–10 digits standing alone in a field; the one shown most often
        /// (the order number is usually printed twice, e.g. header and barcode text), 8 digits preferred.
        static func unlabeledOrder(_ fields: [(name: String, value: String)]) -> String? {
            var counts: [String: Int] = [:], first: [String: Int] = [:]
            for (index, field) in fields.enumerated() where field.name.isEmpty || field.name == "–" {
                let value = visible(field.value).trimmingCharacters(in: .whitespacesAndNewlines)
                guard (6...10).contains(value.count), value.allSatisfy(\.isNumber) else { continue }
                counts[value, default: 0] += 1
                if first[value] == nil { first[value] = index }
            }
            return counts.keys.max { a, b in
                let sa = counts[a]! * 10 + (a.count == 8 ? 5 : 0), sb = counts[b]! * 10 + (b.count == 8 ? 5 : 0)
                return sa != sb ? sa < sb : first[a]! > first[b]!
            }
        }

        static let aliasNames = ["auftrag", "rma", "vorgang", "ticket", "nummer", "nr", "beleg", "rechnung", "angebot", "lieferschein", "rep"]
        static let aliasExcluded = excludedOrderNames + ["tel", "fax", "ust", "steuer", "iban", "blz", "konto", "hrb", "kd-", "kunde"]

        /// Numbers of 5–14 digits in a value ("AUF-0123456" → "0123456").
        public static func digitRuns(_ value: String) -> [String] {
            guard let regex = try? NSRegularExpression(pattern: "[0-9]{5,14}") else { return [] }
            let text = visible(value)
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
        }

        static func relatedNumbers(_ fields: [(name: String, value: String)], order: String?) -> (numbers: [String], seen: [String]) {
            var numbers: [String] = []
            func add(_ n: String, to list: inout [String]) { if !list.contains(n) { list.append(n) } }
            if let order { digitRuns(order).forEach { add($0, to: &numbers) } }
            for field in fields where !field.name.isEmpty && field.name != "–" {
                let name = field.name.lowercased()
                guard aliasNames.contains(where: { name.contains($0) }), !aliasExcluded.contains(where: { name.contains($0) }),
                      !field.value.contains("\n") else { continue }
                digitRuns(field.value).forEach { add($0, to: &numbers) }
            }
            var seen = numbers
            for field in fields where field.name.isEmpty || field.name == "–" {
                let value = visible(field.value).trimmingCharacters(in: .whitespacesAndNewlines)
                if (6...12).contains(value.count), value.allSatisfy(\.isASCII), value.allSatisfy(\.isNumber) { add(value, to: &seen) }
            }
            return (Array(numbers.prefix(12)), Array(seen.prefix(20)))
        }

        static func matches(_ pattern: String, in text: String) -> Bool {
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }

        /// FNV-1a over the values, so the same record printed twice gives the same key.
        static func fingerprint(_ values: [String]) -> String {
            var hash: UInt64 = 0xcbf29ce484222325
            for byte in values.joined(separator: "\u{1F}").utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            return String(hash, radix: 16)
        }

        /// Part to take for a repair: same kind and model, in stock first, original first.
        public static func part(for kind: PartKind, model: String?, in parts: [Part]) -> Part? {
            guard let model else { return nil }
            return parts.filter { $0.kind == kind && $0.fits(model) }
                .sorted { a, b in
                    if (a.stock > 0) != (b.stock > 0) { return a.stock > 0 }
                    let ao = a.quality.lowercased() == "original", bo = b.quality.lowercased() == "original"
                    if ao != bo { return ao }
                    return a.stock > b.stock
                }.first
        }

        /// Parses the AppleScript output: records separated by U+001E, name and value by U+001F.
        public static func fields(fromScriptOutput output: String) -> [(name: String, value: String)] {
            output.components(separatedBy: "\u{1E}").compactMap { item in
                guard !item.isEmpty else { return nil }
                let parts = item.components(separatedBy: "\u{1F}")
                return parts.count >= 2 ? (visible(parts[0]), visible(parts.dropFirst().joined(separator: "\u{1F}"))) : ("", visible(parts[0]))
            }
        }
    }
}

/// Tolerant wording for "the battery/display was replaced": compounds and separate words in either order
/// ("Akkutausch", "Akku getauscht", "neuer Akku", "Battery replacement", "Displayreparatur"), typos
/// ("Akutausch", "Akkutasch", "Dispaly-Wechsel"), and no booking when negated ("kein Akkutausch").
public enum RepairWords {
    static let batteryStems = ["akku", "akkus", "accu", "batterie", "batterien", "battery", "batt", "akkumulator"]
    static let displayStems = ["display", "displays", "bildschirm", "screen", "lcd", "oled", "touchscreen", "displayeinheit", "displayglas", "frontglas", "displaymodul"]
    static let actions = ["tausch", "tauschen", "getauscht", "austausch", "austauschen", "ausgetauscht", "wechsel", "wechseln", "gewechselt",
                          "auswechseln", "ausgewechselt", "ersatz", "ersetzen", "ersetzt", "erneuern", "erneuert", "erneuerung", "neu", "neuer",
                          "neues", "neue", "neuen", "einbau", "einbauen", "eingebaut", "reparatur", "repariert", "replacement", "replace",
                          "replaced", "swap", "swapped", "new", "service"]
    static let negations: Set<String> = ["kein", "keine", "keinen", "keiner", "nicht", "ohne", "abgelehnt", "storniert", "verzichtet", "no", "not", "kv", "kostenvoranschlag", "angebot"]
    /// Skipped between part and action word ("Akku wurde getauscht", "Akku iPhone 13 original getauscht").
    static let filler: Set<String> = ["wurde", "wurden", "wird", "ist", "sind", "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen",
                                      "einem", "inkl", "inklusive", "komplett", "kompletter", "original", "originaler", "originales", "orig",
                                      "apple", "iphone", "pro", "max", "plus", "mini", "mit", "und", "the", "was", "gb", "hat", "haben", "erfolgreich"]
    /// Never a display swap: screen protectors and glass for sale.
    static let excluded = ["panzerglas", "schutzglas", "schutzfolie", "displayschutz", "displayfolie", "screenprotector"]

    /// Fields that hold the customer's fault ("Fehlerbeschreibung", FileMaker label "Angaben" …).
    static let faultFieldNames = ["fehler", "angabe", "problem", "beschreibung", "symptom", "defekt", "schaden", "anliegen", "reklamation"]
    /// In a fault field these mean the part is fine or only to be checked.
    static let faultNegations: Set<String> = ["kein", "keine", "keinen", "keiner", "ohne", "ok", "okay", "io", "gut", "intakt", "einwandfrei",
                                              "geprueft", "getestet", "test", "pruefen", "kv", "kostenvoranschlag", "angebot", "abgelehnt", "storniert"]

    public static func isFaultField(_ name: String) -> Bool {
        let lower = name.lowercased()
        return faultFieldNames.contains { lower.contains($0) }
    }

    /// The fault description names the part ("Akku defekt", "Display gesprungen", "Akku hält nicht", "Displaybruch").
    public static func fault(_ kind: Workshop.PartKind, in value: String) -> Bool {
        let tokens = words(value.replacingOccurrences(of: #"\bi\.\s*o\.?"#, with: " io ", options: [.regularExpression, .caseInsensitive]))
        let stems = kind == .battery ? batteryStems : displayStems
        for (index, token) in tokens.enumerated() {
            guard !excluded.contains(where: { token.contains($0) }) else { continue }
            let isPart = stems.contains { close(token, $0) || (token.count > $0.count + 2 && $0.count >= 4 && close(String(token.prefix($0.count)), $0)) }
            guard isPart, !(token.hasSuffix("test") || token.hasSuffix("check")) else { continue }
            let around = tokens[max(0, index - 2)..<min(tokens.count, index + 3)]
            if around.contains(where: { faultNegations.contains($0) }) { continue }
            return true
        }
        return false
    }

    public static func mentions(_ kind: Workshop.PartKind, in value: String) -> Bool {
        let tokens = words(value).filter { !filler.contains($0) && !$0.allSatisfy(\.isNumber) }
        guard !tokens.isEmpty else { return false }
        let stems = kind == .battery ? batteryStems : displayStems
        // A field that is only the part ("Akku", "Display") – e.g. a "Reparaturart" choice.
        if tokens.count == 1, stems.contains(where: { close(tokens[0], $0) }) { return true }
        for start in tokens.indices {
            for length in 1...3 where start + length <= tokens.count {
                let piece = tokens[start..<start + length].joined()
                guard piece.count >= 6, piece.count <= 30, !excluded.contains(where: { piece.contains($0) }) else { continue }
                guard isRepair(piece, stems: stems) else { continue }
                let around = tokens[max(0, start - 2)..<min(tokens.count, start + length + 2)]
                if around.contains(where: { negations.contains($0) }) { continue }
                return true
            }
        }
        return false
    }

    /// The piece splits into part word + action word (either order), each allowing small typos.
    static func isRepair(_ piece: String, stems: [String]) -> Bool {
        let chars = Array(piece)
        for cut in 3..<(chars.count - 2) {
            let head = String(chars[..<cut]), tail = String(chars[cut...])
            if stems.contains(where: { close(head, $0) }) && actions.contains(where: { close(tail, $0) }) { return true }
            if actions.contains(where: { close(head, $0) }) && stems.contains(where: { close(tail, $0) }) { return true }
        }
        return false
    }

    /// Lower-case words, umlauts spelled out, letters and digits only.
    static func words(_ text: String) -> [String] {
        var t = text.lowercased()
        for (a, b) in [("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")] { t = t.replacingOccurrences(of: a, with: b) }
        return t.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// Same word up to small typos: none for ≤3 letters, one for 4–6, two from 7 (swapped letters count as one).
    static func close(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let allowed = b.count <= 3 ? 0 : b.count <= 6 ? 1 : 2
        guard allowed > 0, abs(a.count - b.count) <= allowed else { return false }
        return distance(Array(a), Array(b), limit: allowed) <= allowed
    }

    /// Damerau–Levenshtein (optimal string alignment), stops early above `limit`.
    static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        let n = a.count, m = b.count
        var prev2 = [Int](repeating: 0, count: m + 1)
        var prev = Array(0...m)
        var cur = [Int](repeating: 0, count: m + 1)
        for i in 1...max(n, 1) where n > 0 {
            cur[0] = i
            var rowMin = cur[0]
            for j in 1...max(m, 1) where m > 0 {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { cur[j] = min(cur[j], prev2[j - 2] + 1) }
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > limit { return limit + 1 }
            (prev2, prev, cur) = (prev, cur, prev2)
        }
        return n == 0 ? m : m == 0 ? n : prev[m]
    }
}
