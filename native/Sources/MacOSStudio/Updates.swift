import AppKit
import Combine
import Sparkle
import Foundation

@MainActor final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published var canCheck = false
    @Published private(set) var startupPending = false
    @Published private(set) var availableVersion: String?
    /// True while the start screen checks for, downloads and installs an update.
    @Published private(set) var launchActive = false
    /// The update the start screen is loading, with its progress.
    @Published private(set) var launchUpdate: LaunchUpdate?
    var isBusy: () -> Bool = { false }
    private lazy var userDriver: AutoRelaunchUserDriver = {
        let driver = AutoRelaunchUserDriver(hostBundle: .main, delegate: nil)
        driver.isBusy = { [weak self] in self?.isBusy() ?? false }
        driver.owner = self
        return driver
    }()
    private(set) lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: userDriver, delegate: self)
    private var updaterStarted = false
    var automaticChecks: Bool {
        get { updater.automaticallyChecksForUpdates }
        set { objectWillChange.send(); updater.automaticallyChecksForUpdates = newValue }
    }
    /// Download updates silently and install them as soon as nothing is running.
    var automaticInstall: Bool {
        get { updater.automaticallyDownloadsUpdates }
        set { objectWillChange.send(); updater.automaticallyDownloadsUpdates = newValue }
    }
    private func startUpdater() {
        guard !updaterStarted else { return }
        do { try updater.start(); updaterStarted = true }
        catch { NSLog("Sparkle konnte nicht gestartet werden: %@", error.localizedDescription) }
    }

    override init() {
        super.init()
        let defaults = UserDefaults.standard
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        if let build = defaults.string(forKey: "availableUpdateBuild"),
           build.compare(current, options: .numeric) == .orderedDescending {
            availableVersion = defaults.string(forKey: "availableUpdateVersion")
        } else {
            defaults.removeObject(forKey: "availableUpdateBuild")
            defaults.removeObject(forKey: "availableUpdateVersion")
        }
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    }

    private var startupCheckStarted = false

    /// Start screen: look for a newer version and, if there is one, download, install and relaunch it
    /// right there ("Update gefunden – wird geladen"). Nothing the user started can be running yet,
    /// so the busy check does not apply here.
    func checkOnLaunch() async {
        guard !startupCheckStarted else { return }
        startupCheckStarted = true
        launchActive = true
        await resolveCurrentFeed()
        startUpdater()
        guard updaterStarted, updater.automaticallyChecksForUpdates else { launchActive = false; return }
        guard updater.automaticallyDownloadsUpdates else {
            // Automatic install switched off: only look, the update waits in the dock and on the home page.
            launchActive = false
            updater.checkForUpdatesInBackground()
            return
        }
        updater.checkForUpdates()
    }

    /// "Ohne Update starten" on the start screen, or the start screen gave up waiting.
    func skipLaunchUpdate() {
        guard launchActive else { return }
        let cancel = launchCancellation
        endLaunch()
        cancel?()
    }

    fileprivate var launchCancellation: (() -> Void)?
    fileprivate var expectedLength: UInt64 = 0
    fileprivate var receivedLength: UInt64 = 0

    fileprivate func launchFound(_ version: String) {
        launchUpdate = LaunchUpdate(version: version)
    }
    fileprivate func launchStage(_ stage: LaunchUpdate.Stage, progress: Double? = nil) {
        guard var update = launchUpdate else { return }
        update.stage = stage
        update.progress = progress
        launchUpdate = update
    }
    fileprivate func endLaunch() {
        launchActive = false
        launchCancellation = nil
        if launchUpdate?.stage != .installing { launchUpdate = nil }
    }

    // A unique query avoids stale GitHub/CDN and URL-loading caches for each check.
    // The feed and archive still require their Ed25519 signatures.
    func feedURLString(for updater: SPUUpdater) -> String? {
        if let resolvedFeed { return resolvedFeed }
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              var url = URLComponents(string: feed) else { return nil }
        url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "check", value: UUID().uuidString)]
        return url.url?.absoluteString
    }

    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        startupPending = false
        resolvedFeed = nil
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        startupPending = false
    }

    private var resolvedFeed: String?
    private var resolving = false

    private func resolveCurrentFeed() async {
        resolvedFeed = nil
        // Only the GitHub feed is pinned to the newest commit (a test copy with its own feed keeps it).
        guard (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)?.contains("raw.githubusercontent.com/kislab/macos-studio") == true else { return }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/kislab/macos-studio/commits/main?check=" + UUID().uuidString)!)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("OS-Studio", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sha = json["sha"] as? String,
                  sha.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else { return }
            resolvedFeed = "https://raw.githubusercontent.com/kislab/macos-studio/" + sha + "/appcast.xml"
        } catch { /* Use the signed main feed when the API is unavailable. */ }
    }

    func check() {
        guard !resolving else { return }
        resolving = true
        Task {
            await resolveCurrentFeed()
            resolving = false
            startUpdater()
            updater.checkForUpdates()
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        availableVersion = item.displayVersionString
        UserDefaults.standard.set(item.versionString, forKey: "availableUpdateBuild")
        UserDefaults.standard.set(item.displayVersionString, forKey: "availableUpdateVersion")
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if !launchActive && isBusy() {
            throw NSError(domain: "MacOSStudio.Updates", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Bitte den laufenden Vorgang zuerst abschließen oder abbrechen.")])
        }
    }

    /// A silently downloaded update would wait for the next quit; install it right away instead,
    /// or as soon as the running download/flash/USB task is done.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        pendingInstall?.cancel()
        pendingInstall = Task { [weak self] in
            while self?.isBusy() ?? false {
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            }
            guard self != nil, !Task.isCancelled else { return }
            immediateInstallationBlock()
        }
        return true
    }
    private var pendingInstall: Task<Void, Never>?

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        // Never replace/relaunch the app while downloading, flashing or deleting.
        launchActive || !isBusy()
    }
}

struct LaunchUpdate: Equatable {
    enum Stage { case found, downloading, extracting, installing }
    var version: String
    var stage: Stage = .found
    /// 0…1 while downloading or unpacking, nil when unknown.
    var progress: Double?
}

/// Standard Sparkle UI, but once an update is downloaded and verified the app
/// installs it and relaunches without a second click — unless a task is running.
/// During the start screen no Sparkle windows appear: the progress shows on the start screen.
@MainActor final class AutoRelaunchUserDriver: SPUStandardUserDriver {
    var isBusy: () -> Bool = { false }
    weak var owner: AppUpdates?
    private var launch: Bool { owner?.launchActive ?? false }

    override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        if launch { owner?.launchCancellation = cancellation } else { super.showUserInitiatedUpdateCheck(cancellation: cancellation) }
    }
    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard launch else { return super.showUpdateFound(with: appcastItem, state: state, reply: reply) }
        owner?.launchFound(appcastItem.displayVersionString)
        reply(.install)
    }
    override func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        guard launch else { return super.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement) }
        acknowledgement()
        owner?.endLaunch()
    }
    override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        guard launch else { return super.showUpdaterError(error, acknowledgement: acknowledgement) }
        NSLog("Update beim Start fehlgeschlagen: %@", error.localizedDescription)
        acknowledgement()
        owner?.endLaunch()
    }
    override func showDownloadInitiated(cancellation: @escaping () -> Void) {
        guard launch, let owner else { return super.showDownloadInitiated(cancellation: cancellation) }
        owner.launchCancellation = cancellation
        owner.expectedLength = 0; owner.receivedLength = 0
        owner.launchStage(.downloading)
    }
    override func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        guard launch, let owner else { return super.showDownloadDidReceiveExpectedContentLength(expectedContentLength) }
        owner.expectedLength = expectedContentLength
        owner.launchStage(.downloading, progress: 0)
    }
    override func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard launch, let owner else { return super.showDownloadDidReceiveData(ofLength: length) }
        owner.receivedLength += length
        let progress = owner.expectedLength > 0 ? min(1, Double(owner.receivedLength) / Double(owner.expectedLength)) : nil
        owner.launchStage(.downloading, progress: progress)
    }
    override func showDownloadDidStartExtractingUpdate() {
        guard launch else { return super.showDownloadDidStartExtractingUpdate() }
        owner?.launchStage(.extracting, progress: 0)
    }
    override func showExtractionReceivedProgress(_ progress: Double) {
        guard launch else { return super.showExtractionReceivedProgress(progress) }
        owner?.launchStage(.extracting, progress: progress)
    }
    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if launch { owner?.launchStage(.installing); reply(.install) }
        else if isBusy() { super.showReady(toInstallAndRelaunch: reply) }
        else { reply(.install) }
    }
    override func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        guard launch else { return super.showInstallingUpdate(withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication) }
        owner?.launchStage(.installing)
    }
    override func dismissUpdateInstallation() {
        if launch && owner?.launchUpdate?.stage != .installing { owner?.endLaunch() }
        super.dismissUpdateInstallation()
    }
}
