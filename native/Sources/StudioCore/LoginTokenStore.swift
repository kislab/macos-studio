import Foundation

/// Keeps a sign-in token (never a password) in the login keychain through Apple's `security` tool.
///
/// Why not SecItemAdd: for apps without an Apple team ID, macOS ties a keychain entry to the exact build
/// (partition "cdhash:…"), so "Always Allow" was lost with every update. An entry made by `security` belongs
/// to that tool, which stays the same. Trade-off: other programs of the same user can read it the same way.
public struct LoginTokenStore: Sendable {
    let service: String
    /// Only for tests: a separate keychain file instead of the login keychain.
    let keychain: String?
    public init(service: String, keychain: String? = nil) { self.service = service; self.keychain = keychain }

    public func token(for account: String) -> String? {
        guard let target = Self.target(account: account, service: service, keychain: keychain) else { return nil }
        let token = run("find-generic-password -w" + target + "\n").trimmingCharacters(in: .newlines)
        return token.isEmpty ? nil : token
    }

    @discardableResult public func store(_ token: String, for account: String) -> Bool {
        guard let line = Self.addCommand(token: token, account: account, service: service, keychain: keychain) else { return false }
        _ = run(line)
        return self.token(for: account) == token // `security -i` does not report failures reliably
    }

    @discardableResult public func remove(_ account: String) -> Bool {
        guard let target = Self.target(account: account, service: service, keychain: keychain) else { return false }
        _ = run("delete-generic-password" + target + "\n")
        return token(for: account) == nil
    }

    /// The line for `security -i`; nil for values that would not survive it unchanged.
    public static func addCommand(token: String, account: String, service: String, keychain: String?) -> String? {
        guard !token.isEmpty, token.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7f }),
              let target = target(account: account, service: service, keychain: keychain) else { return nil }
        let hex = token.utf8.map { String(format: "%02x", $0) }.joined()
        let line = "add-generic-password -U -X \(hex)" + target + "\n"
        return line.utf8.count < 4000 ? line : nil // line limit of `security -i`
    }
    private static func target(account: String, service: String, keychain: String?) -> String? {
        guard ![account, service, keychain ?? ""].contains(where: { $0.contains(where: \.isNewline) || $0.contains("\0") }) else { return nil }
        func quote(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return " -a \(quote(account)) -s \(quote(service))" + (keychain.map { " " + quote($0) } ?? "")
    }

    /// One command through stdin, so neither token nor account show up in the process list.
    private func run(_ line: String) -> String {
        let process = Process(), out = Pipe(), stdin = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["-i"]
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = stdin
        do { try process.run() } catch { return "" }
        try? stdin.fileHandleForWriting.write(contentsOf: Data(line.utf8))
        try? stdin.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
