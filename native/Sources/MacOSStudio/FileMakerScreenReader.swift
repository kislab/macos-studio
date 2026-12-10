import AppKit
import ApplicationServices
import StudioCore

/// Reads the texts of FileMaker's windows through the macOS Accessibility API (Bedienungshilfen).
/// Used when FileMaker refuses Apple events (error -10004: the account lacks "fmextscriptaccess").
enum FileMakerScreenReader {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// The macOS dialog "OS Studio möchte … Bedienungshilfen" – it also puts OS Studio into the list in System Settings.
    @discardableResult static func prompt() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Is FileMaker on this Mac (running or installed)?
    static var fileMakerInstalled: Bool {
        if NSWorkspace.shared.runningApplications.contains(where: { PrintBooking.isFileMaker($0) }) { return true }
        for id in ["com.filemaker.client.pro12", "com.filemaker.client.advanced12", "com.filemaker.client.pro", "com.filemaker.client.advanced"]
        where NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil { return true }
        let apps = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        return apps.contains { $0.lowercased().hasPrefix("filemaker") }
    }

    /// Shows the system prompt and opens the Accessibility list in System Settings.
    static func requestPermission() {
        prompt()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// All text elements of FileMaker's windows, main window first. Runs off the main thread.
    static func read(pid: pid_t) async -> [Workshop.RepairDetector.ScreenItem] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: readNow(pid: pid))
            }
        }
    }

    private static func readNow(pid: pid_t) -> [Workshop.RepairDetector.ScreenItem] {
        guard trusted else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        var windows: [AXUIElement] = []
        if let main = attribute(app, kAXMainWindowAttribute) { windows.append(main as! AXUIElement) }
        for window in (attribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] where !windows.contains(where: { CFEqual($0, window) }) {
            windows.append(window)
        }
        var items: [Workshop.RepairDetector.ScreenItem] = []
        var visited = 0
        let started = Date()
        func walk(_ element: AXUIElement, depth: Int, inList: Bool = false) {
            guard depth < 40, visited < 3000, Date().timeIntervalSince(started) < 4 else { return }
            visited += 1
            let role = string(element, kAXRoleAttribute)
            // The print dialog (a sheet: "Kopien 1", "Seiten" …) is no part of the order.
            if role == "AXSheet" { return }
            let value = string(element, kAXValueAttribute)
            if !value.isEmpty, ["AXStaticText", "AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton", "AXCell"].contains(role) {
                let label = [string(element, kAXTitleAttribute), string(element, kAXDescriptionAttribute)].first { !$0.isEmpty } ?? ""
                items.append(.init(role: role, label: label, value: value, frame: frame(element), inList: inList))
            }
            let list = inList || ["AXRow", "AXTable", "AXOutline", "AXList"].contains(role)
            for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth: depth + 1, inList: list) }
        }
        for window in windows.prefix(6) {
            let subrole = string(window, kAXSubroleAttribute)
            if subrole == "AXDialog" || subrole == "AXSystemDialog" || subrole == "AXFloatingWindow" { continue }   // print/page setup dialogs
            walk(window, depth: 0)
        }
        return items
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func string(_ element: AXUIElement, _ name: String) -> String {
        guard let value = attribute(element, name) else { return "" }
        if let text = value as? String { return text }
        if let attributed = value as? NSAttributedString { return attributed.string }
        if let number = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() { return number.stringValue }
        return ""
    }
    private static func frame(_ element: AXUIElement) -> CGRect {
        var origin = CGPoint.zero, size = CGSize.zero
        if let p = attribute(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID() { AXValueGetValue(p as! AXValue, .cgPoint, &origin) }
        if let s = attribute(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() { AXValueGetValue(s as! AXValue, .cgSize, &size) }
        return CGRect(origin: origin, size: size)
    }
}

/// Calls back as soon as FileMaker opens a window – e.g. the order layout that its print script shows briefly.
final class FileMakerWindowWatcher {
    let pid: pid_t
    private var observer: AXObserver?
    private let onWindow: () -> Void

    init?(pid: pid_t, onWindow: @escaping () -> Void) {
        self.pid = pid; self.onWindow = onWindow
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<FileMakerWindowWatcher>.fromOpaque(refcon).takeUnretainedValue().onWindow()
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return nil }
        observer = created
        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] {
            AXObserverAddNotification(created, app, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
    }

    deinit {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
    }
}
