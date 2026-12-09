import Foundation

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
    }

    public enum RepairDetector {
        static let battery = #"(akku|batterie|battery)[\s\-/]*(tausch|wechsel|ersatz|austausch|replacement|swap|service)|(akku|batterie|battery)\s+(ge)?(tauschen|wechseln|getauscht|gewechselt|ersetzt|ersetzen|erneuert|erneuern|replaced)"#
        static let display = #"(display|bildschirm|screen|lcd|oled)[\s\-/]*(tausch|wechsel|ersatz|austausch|replacement|swap)|(display|bildschirm|screen)\s+(ge)?(tauschen|wechseln|getauscht|gewechselt|ersetzt|ersetzen|erneuert|erneuern|replaced)"#
        // Spaces/tabs only between the words, so a model at the end of a field doesn't swallow the line break.
        static let model = #"iphone[ \t]*(?:se(?:[ \t]*\(?[ \t]*[1-9]\.?[ \t]*(?:gen(?:eration)?)?[ \t]*\)?)?|1[0-9](?:[ \t]*(?:pro[ \t]*max|pro|plus|mini|e))?|[1-9](?:[ \t]*(?:plus|s[ \t]*plus|s))?|x[sr]?(?:[ \t]*max)?|air)"#
        static let orderNames = ["auftrag", "rma", "vorgang", "ticket", "repair", "reparatur-nr", "reparaturnr", "rep-nr", "repnr", "job", "nummer", "nr"]

        /// `fields`: name → value of the current record (names may be empty when unknown).
        public static func analyze(_ fields: [(name: String, value: String)]) -> Repair? {
            let text = fields.map(\.value).joined(separator: "\n")
            var kinds: [PartKind] = []
            if matches(battery, in: text) { kinds.append(.battery) }
            if matches(display, in: text) { kinds.append(.display) }
            guard !kinds.isEmpty else { return nil }
            let order = orderNumber(fields)
            let key = order.map { "order:" + $0 } ?? "fields:" + fingerprint(fields.map(\.value))
            return Repair(kinds: kinds, model: iPhoneModel(in: text), order: order, key: key)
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

        static func orderNumber(_ fields: [(name: String, value: String)]) -> String? {
            for wanted in orderNames {
                for field in fields where field.name.lowercased().contains(wanted) {
                    let value = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty, value.count <= 40, !value.contains("\n"), value.contains(where: \.isNumber) { return value }
                }
            }
            return nil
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
                return parts.count >= 2 ? (parts[0], parts.dropFirst().joined(separator: "\u{1F}")) : ("", parts[0])
            }
        }
    }
}
