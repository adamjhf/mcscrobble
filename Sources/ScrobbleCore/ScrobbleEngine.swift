import Foundation

/// Where scrobbles go.
public protocol ScrobbleSubmitter: Sendable {
    /// Sends `plays` (at most 50, oldest first) and returns one result per play, in order.
    func submit(_ plays: [Play]) async throws -> [ScrobbleResult]
}

public struct LastFMSubmitter: ScrobbleSubmitter {
    public var client: LastFMClient
    public var sessionKey: String

    public init(client: LastFMClient, sessionKey: String) {
        self.client = client
        self.sessionKey = sessionKey
    }

    public func submit(_ plays: [Play]) async throws -> [ScrobbleResult] {
        try await client.scrobble(plays, sessionKey: sessionKey)
    }
}

public protocol StateStore: Sendable {
    /// The saved state, or nil when there is none.
    func load() throws -> ScrobblerState?
    func save(_ state: ScrobblerState) throws
}

/// Keeps the state in one JSON file, replaced atomically on every save.
public struct JSONFileStore: StateStore {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() throws -> ScrobblerState? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do {
            return try decoder.decode(ScrobblerState.self, from: data)
        } catch {
            // Keep the unreadable file for inspection and start over. Starting over cannot cause
            // duplicate scrobbles: the current history becomes the new baseline.
            let aside = url.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: url, to: aside)
            return nil
        }
    }

    public func save(_ state: ScrobblerState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(state).write(to: url, options: .atomic)
    }
}

/// Reads Apple Music's history, records new plays, and sends them to Last.fm.
public actor ScrobbleEngine {
    public struct SyncReport: Equatable, Sendable {
        public var newPlays = 0
        public var submitted = 0
        public var historyError: String?
        public var submitError: String?
        public var needsLastFMAuthorization = false
        public var storageError: String?
    }

    public private(set) var state: ScrobblerState
    private var persisted: ScrobblerState

    private let source: any HistorySource
    private let store: any StateStore
    private let now: @Sendable () -> Date
    private var submitter: (any ScrobbleSubmitter)?
    private var submitFailures = 0
    private var submitNotBefore: Date?

    /// Apple serves 30 tracks per page and, by reports, 150 to 200 in total.
    static let maximumPages = 10
    /// Known plays that must line up before older pages are left unread.
    static let sufficientOverlap = 3

    public init(
        source: any HistorySource, store: any StateStore, submitter: (any ScrobbleSubmitter)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.source = source
        self.store = store
        self.submitter = submitter
        self.now = now
        let state = try store.load() ?? ScrobblerState()
        self.state = state
        self.persisted = state
    }

    public func setSubmitter(_ submitter: (any ScrobbleSubmitter)?) {
        self.submitter = submitter
        submitFailures = 0
        submitNotBefore = nil
    }

    public func setPaused(_ paused: Bool) throws {
        state.isPaused = paused
        try saveNow()
    }

    public func dismissGaps() throws {
        state.gaps = []
        try saveNow()
    }

    private func saveNow() throws {
        try store.save(state)
        persisted = state
    }

    /// Queues the first-run plays estimated to have started since `cutoff` and sends them;
    /// nil declines the offer. See `ScrobblerState.scrobbleEarlierPlays`.
    public func scrobbleEarlierPlays(since cutoff: Date?) async -> SyncReport {
        var report = SyncReport()
        report.newPlays = state.scrobbleEarlierPlays(since: cutoff, now: now())
        save(into: &report)
        await submitPending(force: true, into: &report)
        return report
    }

    /// One poll: read the history, record new plays, send what is pending.
    /// `force` sends even while backing off after a Last.fm failure.
    public func sync(force: Bool = false) async -> SyncReport {
        var report = SyncReport()
        do {
            let snapshot = try await fetchSnapshot()
            report.newPlays = state.ingest(snapshot: snapshot, now: now()).newPlays
            // Save before sending, so a crash cannot make a play be detected twice.
            save(into: &report)
        } catch {
            report.historyError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
        await submitPending(force: force, into: &report)
        return report
    }

    /// Saves when something changed. A poll that found nothing only moves `lastSnapshotAt`,
    /// which is written at most every five minutes to keep an idle app off the disk.
    private func save(into report: inout SyncReport) {
        var comparable = state
        comparable.lastSnapshotAt = persisted.lastSnapshotAt
        let age = (state.lastSnapshotAt ?? .distantPast).timeIntervalSince(persisted.lastSnapshotAt ?? .distantPast)
        guard comparable != persisted || age >= 300 else { return }
        do {
            try store.save(state)
            persisted = state
        } catch {
            report.storageError = error.localizedDescription
        }
    }

    /// Reads pages, newest first, until the known history is reached.
    private func fetchSnapshot() async throws -> [Track] {
        let history = state.historyKeys
        var tracks: [Track] = []
        var offset = 0
        for _ in 0..<ScrobbleEngine.maximumPages {
            let page = try await source.fetchPage(offset: offset)
            tracks += page.tracks
            guard let nextOffset = page.nextOffset else { break }
            if !history.isEmpty {
                let reconciliation = Reconciler.reconcile(snapshot: tracks.map(\.key), history: history)
                if reconciliation.kind == .aligned, reconciliation.matched >= ScrobbleEngine.sufficientOverlap { break }
            }
            offset = nextOffset
        }
        return tracks
    }

    private func submitPending(force: Bool, into report: inout SyncReport) async {
        guard let submitter, !state.isPaused else { return }
        if !force, let submitNotBefore, now() < submitNotBefore { return }

        while true {
            let batch = state.nextBatch(now: now())
            guard !batch.isEmpty else { break }
            do {
                // A request whose outcome is unknown (say, a timeout) is sent again unchanged:
                // same tracks, same timestamps.
                let results = try await submitter.submit(batch)
                let shouldWait = state.apply(results, to: batch)
                report.submitted += results.filter { $0 == .accepted }.count
                save(into: &report)
                submitFailures = 0
                submitNotBefore = nil
                if shouldWait {
                    submitNotBefore = now().addingTimeInterval(15 * 60)
                    break
                }
            } catch {
                let failure = error as? LastFMError
                report.needsLastFMAuthorization = failure?.needsAuthorization ?? false
                report.submitError = failure?.description ?? error.localizedDescription
                submitFailures += 1
                let delay = min(60 * pow(2, Double(submitFailures - 1)), 3600)
                submitNotBefore = now().addingTimeInterval(delay)
                break
            }
        }
        save(into: &report)
    }
}
