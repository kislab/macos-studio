import Foundation
import StudioCore

/// Fetching a macOS installer app from another Mac: tar stream straight into a temporary folder on the
/// target volume, then size, structure and Apple's code signature are checked before it goes to Programme.
extension FirmwareShare {
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "FirmwareShare", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func fetchInstaller(_ entry: FirmwareShareProtocol.InstallerEntry, from peer: Peer, model: StudioModel) async {
        guard installerTransfer == nil, !model.busy, FirmwareShareProtocol.isInstallerName(entry.name) else { return }
        let destination: URL
        do { destination = try model.installDestination(for: entry.name) } catch {
            model.error = error.localizedDescription; return
        }
        let folder = destination.deletingLastPathComponent()
        guard Disk.hasSpace(forPath: folder.path, need: entry.size) else {
            model.error = String(localized: "Nicht genug freier Speicher für „\(entry.name)“ (\(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)) plus Reserve).")
            return
        }
        model.busy = true
        installerTransfer = InstallerTransfer(name: entry.name, peer: peer.name, total: entry.size,
                                              phase: String(localized: "Wird von „\(peer.name)“ übertragen …"))
        model.localNotice = ""
        defer { model.busy = false; installerTransfer = nil; installerRequest = nil }
        signal(SIGPIPE, SIG_IGN)                    // a stopped tar must give an error, not end the app

        var work: URL?
        defer { if let work { try? FileManager.default.removeItem(at: work) } }
        do {
            let temporary = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
            work = temporary
            try await receive(entry, from: peer, into: temporary)
            let app = try await check(entry, in: temporary)
            try FileManager.default.moveItem(at: app, to: destination)
            guard let installed = LocalInstaller.inspect(destination.path), installed.preparationIssue == nil else {
                throw Self.failure(String(localized: "Der Installer wurde übernommen, ist aber unvollständig:\n\(destination.path)"))
            }
            model.adoptInstaller(installed)
            model.localNotice = String(localized: "„\(installed.name)“ wurde von „\(peer.name)“ übernommen und geprüft.")
        } catch is CancellationError {
            model.localNotice = String(localized: "Übernahme abgebrochen. Es wurde nichts gespeichert.")
        } catch {
            model.localNotice = String(localized: "Übernahme fehlgeschlagen. Es wurde nichts gespeichert.")
            model.error = error.localizedDescription
            ActivityLog.shared.record(.macOS, entry.name, detail: ActivityLog.firstLine(error.localizedDescription), success: false)
        }
    }

    func cancelInstallerTransfer() { installerRequest?.cancel() }

    /// Streams the tar from the other Mac into `tar -x` in `folder`.
    private func receive(_ entry: FirmwareShareProtocol.InstallerEntry, from peer: Peer, into folder: URL) async throws {
        let tar = Process()
        let input = Pipe()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-x", "-f", "-", "-C", folder.path]     // without -P: no absolute paths, no "..", no writing through links
        tar.standardInput = input
        tar.standardOutput = FileHandle.nullDevice
        tar.standardError = FileHandle.nullDevice
        let exited = AsyncStream<Int32> { continuation in
            tar.terminationHandler = { continuation.yield($0.terminationStatus); continuation.finish() }
        }
        try tar.run()
        try? input.fileHandleForReading.close()

        let request = PeerRequest(endpoint: peer.endpoint)
        installerRequest = request
        let throttle = Throttle()
        do {
            _ = try await request.run(path: FirmwareShareProtocol.path(forInstaller: entry.name), handle: input.fileHandleForWriting, stream: true) { received, total in
                guard throttle.due(received) else { return }
                Task { @MainActor [weak self] in
                    self?.installerTransfer?.received = received
                    if total > 0 { self?.installerTransfer?.total = total }
                }
            }
        } catch {
            tar.terminate()
            for await _ in exited {}
            throw error
        }
        var status: Int32 = -1
        for await code in exited { status = code }
        guard status == 0 else {
            throw Self.failure(String(localized: "Die Übertragung von „\(peer.name)“ war unvollständig."))
        }
    }

    /// Exactly the expected app, same size as on the other Mac, complete, and signed by Apple.
    private func check(_ entry: FirmwareShareProtocol.InstallerEntry, in folder: URL) async throws -> URL {
        installerTransfer?.received = installerTransfer?.total ?? 0
        installerTransfer?.phase = String(localized: "Apple-Signatur wird geprüft …")
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard contents == [entry.name] else {
            throw Self.failure(String(localized: "Die Übertragung enthielt nicht genau den erwarteten Installer und wurde verworfen."))
        }
        let app = folder.appendingPathComponent(entry.name)
        let path = app.path
        let checked = await Task.detached(priority: .userInitiated) { LocalInstaller.inspect(path) }.value
        guard let checked, checked.preparationIssue == nil, checked.bytes == entry.size else {
            throw Self.failure(String(localized: "Der übertragene Installer ist unvollständig und wurde verworfen."))
        }
        let signature = try await Command().run("/usr/bin/codesign", ["--verify", "--deep", "-R=anchor apple", path], timeout: 1800)
        guard signature.status == 0 else {
            throw Self.failure(String(localized: "Der übertragene Installer ist nicht gültig von Apple signiert und wurde verworfen.\n\n") + String(signature.output.replacingOccurrences(of: path, with: entry.name).suffix(800)))
        }
        return app
    }
}

/// Lets a progress update through every 32 MB (called on the request's queue).
private final class Throttle: @unchecked Sendable {
    private var last: Int64 = 0
    func due(_ value: Int64) -> Bool {
        guard value - last >= 32 << 20 || value < last else { return false }
        last = value
        return true
    }
}
