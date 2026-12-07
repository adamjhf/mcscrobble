import AppKit
import MusicKit
import Observation
import ScrobbleCore
import ServiceManagement

/// What the menu and the settings window show, and the actions they offer.
@MainActor @Observable
final class AppModel {
    enum LastFMAccount: Equatable {
        case missingAPIKey
        case signedOut
        case waitingForApproval
        case signedIn(username: String)
    }

    private(set) var state = ScrobblerState()
    private(set) var appleMusicAccess = MusicAuthorization.Status.notDetermined
    private(set) var lastFM = LastFMAccount.missingAPIKey
    private(set) var isSyncing = false
    private(set) var lastChecked: Date?
    private(set) var historyError: String?
    private(set) var submitError: String?
    private(set) var storageError: String?
    private(set) var launchesAtLogin = false

    /// Demo mode shows sample data and must not read, send, or change anything.
    private let isDemo = ProcessInfo.processInfo.environment["MCSCROBBLE_DEMO"] != nil
    private var engine: ScrobbleEngine?
    private var polling: Task<Void, Never>?
    private var wakeObserver: (any NSObjectProtocol)?

    /// Seconds between polls of Apple Music's history. A play's time is known to within half
    /// of this while the app is running.
    static let pollInterval: Duration = .seconds(60)

    init() {
        if isDemo {
            loadDemo()
        } else {
            start()
        }
    }

    // MARK: Status

    var needsAppleMusicAccess: Bool { appleMusicAccess != .authorized }

    var needsLastFMSignIn: Bool {
        if case .signedIn = lastFM { return false }
        return !state.settings.isDryRun
    }

    var hasProblem: Bool {
        needsAppleMusicAccess || needsLastFMSignIn || historyError != nil || submitError != nil || storageError != nil
    }

    var menuBarSymbol: String {
        if hasProblem { return "exclamationmark.triangle" }
        if state.settings.isPaused { return "pause.circle" }
        return "music.note"
    }

    // MARK: Start-up

    private func start() {
        appleMusicAccess = MusicAuthorization.currentStatus
        launchesAtLogin = SMAppService.mainApp.status == .enabled
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            let store = JSONFileStore(url: support.appendingPathComponent("McScrobble/state.json"))
            let engine = try ScrobbleEngine(source: AppleMusicSource(), store: store)
            self.engine = engine
            Task {
                state = await engine.state
                await connectSubmitter()
                startPolling()
            }
        } catch {
            storageError = error.localizedDescription
        }
        // After sleep the timer is late; catch up at once.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }
    }

    private func startPolling() {
        polling?.cancel()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll(force: false)
                try? await Task.sleep(for: AppModel.pollInterval, tolerance: .seconds(10))
            }
        }
    }

    // MARK: Syncing

    func sync() {
        Task { await poll(force: true) }
    }

    private func poll(force: Bool) async {
        guard let engine, !isSyncing, appleMusicAccess == .authorized else { return }
        isSyncing = true
        let report = await engine.sync(force: force)
        state = await engine.state
        historyError = report.historyError
        submitError = report.submitError
        storageError = report.storageError
        if report.historyError == nil { lastChecked = Date() }
        if report.needsLastFMAuthorization {
            // The session was revoked on last.fm; the queue is kept until the user signs in again.
            Keychain.delete(.lastFMSession)
            lastFM = .signedOut
            await engine.setSubmitter(nil)
        }
        isSyncing = false
    }

    private func update(_ change: (inout ScrobblerSettings) -> Void) {
        var settings = state.settings
        change(&settings)
        state.settings = settings
        perform { [settings] in try await $0.setSettings(settings) }
    }

    /// Runs an engine action and shows its result.
    private func perform(_ action: @escaping @Sendable (ScrobbleEngine) async throws -> Void) {
        guard let engine else { return }
        Task {
            do {
                try await action(engine)
            } catch {
                storageError = error.localizedDescription
            }
            state = await engine.state
        }
    }

    func setPaused(_ paused: Bool) { update { $0.isPaused = paused } }
    func setDryRun(_ dryRun: Bool) { update { $0.isDryRun = dryRun } }
    func setHoldsUncertainPlays(_ holds: Bool) { update { $0.holdsUncertainPlays = holds } }

    func resolveHeld(_ plays: [Play], scrobble: Bool) {
        let ids = Set(plays.map(\.id))
        state.resolveHeld(ids, scrobble: scrobble)
        perform { try await $0.resolveHeld(ids, scrobble: scrobble) }
        if scrobble { sync() }
    }

    func dismissGaps() {
        state.gaps = []
        perform { try await $0.dismissGaps() }
    }

    // MARK: Apple Music

    func requestAppleMusicAccess() {
        guard !isDemo else { return }
        Task {
            appleMusicAccess = await MusicAuthorization.request()
            if appleMusicAccess == .denied {
                // macOS asks only once; after that the switch is in System Settings.
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Media")!)
            }
            await poll(force: true)
        }
    }

    // MARK: Last.fm

    var lastFMCredentials: LastFMCredentials? {
        guard let apiKey = Keychain.string(.lastFMAPIKey), let secret = Keychain.string(.lastFMSharedSecret) else { return nil }
        return LastFMCredentials(apiKey: apiKey, sharedSecret: secret)
    }

    private var lastFMClient: LastFMClient? {
        lastFMCredentials.map { LastFMClient(credentials: $0, transport: URLSessionTransport()) }
    }

    func saveLastFMCredentials(apiKey: String, sharedSecret: String) {
        Keychain.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: .lastFMAPIKey)
        Keychain.set(sharedSecret.trimmingCharacters(in: .whitespacesAndNewlines), for: .lastFMSharedSecret)
        signOutOfLastFM()
    }

    private func connectSubmitter() async {
        guard let client = lastFMClient else {
            lastFM = .missingAPIKey
            await engine?.setSubmitter(nil)
            return
        }
        guard let data = Keychain.data(.lastFMSession),
              let session = try? JSONDecoder().decode(LastFMSession.self, from: data)
        else {
            lastFM = .signedOut
            await engine?.setSubmitter(nil)
            return
        }
        lastFM = .signedIn(username: session.username)
        await engine?.setSubmitter(LastFMSubmitter(client: client, sessionKey: session.key))
    }

    /// Opens last.fm for the user to approve the app, then waits for the approval.
    func signInToLastFM() {
        guard let client = lastFMClient else { return }
        Task {
            do {
                let token = try await client.requestToken()
                NSWorkspace.shared.open(client.authorizationURL(token: token))
                lastFM = .waitingForApproval
                // Last.fm does not call back; ask until the token is approved or the user gives up.
                for _ in 0..<100 where lastFM == .waitingForApproval {
                    try await Task.sleep(for: .seconds(3))
                    do {
                        let session = try await client.session(token: token)
                        Keychain.set(try JSONEncoder().encode(session), for: .lastFMSession)
                        submitError = nil
                        await connectSubmitter()
                        await poll(force: true)
                        return
                    } catch LastFMError.api(code: 14, _) {
                        continue // not approved yet
                    }
                }
                if lastFM == .waitingForApproval { lastFM = .signedOut }
            } catch {
                lastFM = .signedOut
                submitError = (error as? LastFMError)?.description ?? error.localizedDescription
            }
        }
    }

    func signOutOfLastFM() {
        Keychain.delete(.lastFMSession)
        Task { await connectSubmitter() }
    }

    // MARK: Login item

    func setLaunchesAtLogin(_ enabled: Bool) {
        guard !isDemo else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            storageError = error.localizedDescription
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Demo

    /// Sample content for screenshots and UI work: `MCSCROBBLE_DEMO=1`. Nothing is read or sent.
    private func loadDemo() {
        state = DemoData.state(now: Date())
        appleMusicAccess = .authorized
        lastFM = .signedIn(username: "adam-test")
        lastChecked = Date().addingTimeInterval(-20)
        if ProcessInfo.processInfo.environment["MCSCROBBLE_DEMO"] == "setup" {
            state = ScrobblerState()
            appleMusicAccess = .notDetermined
            lastFM = .missingAPIKey
            lastChecked = nil
        }
    }
}
