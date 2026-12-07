import Foundation

/// One detected play and what became of it.
public struct Play: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Already in the history when scrobbling was set up; never scrobbled.
        case baseline
        /// Waiting to be sent to Last.fm.
        case pending
        case submitted
        /// Last.fm filtered the artist or track.
        case ignored
        /// Cannot be scrobbled.
        case failed
        /// Deliberately not scrobbled: paused or too short.
        case skipped
    }

    public var id: UUID
    public var track: Track
    public var detectedAt: Date
    /// Estimated start of playback; the scrobble timestamp.
    public var startedAt: Date
    public var status: Status
    /// Why the play has its status, when that needs explaining.
    public var detail: String?

    public init(
        id: UUID, track: Track, detectedAt: Date, startedAt: Date, status: Status, detail: String? = nil
    ) {
        self.id = id
        self.track = track
        self.detectedAt = detectedAt
        self.startedAt = startedAt
        self.status = status
        self.detail = detail
    }
}

/// A period whose plays are lost: when it ended, nothing in Apple's history was known any more.
public struct HistoryGap: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var from: Date
    public var to: Date

    public init(id: UUID, from: Date, to: Date) {
        self.id = id
        self.from = from
        self.to = to
    }
}

/// Everything that must survive a restart: the detected plays, which double as the known
/// history for reconciliation, the scrobble queue, and the list shown in the UI.
public struct ScrobblerState: Codable, Equatable, Sendable {
    /// Newest first.
    public var plays: [Play] = []
    /// When Apple's history was last read successfully.
    public var lastSnapshotAt: Date?
    /// Newest first.
    public var gaps: [HistoryGap] = []
    /// Whether the plays that were in the history on first run can still be scrobbled.
    public var offersEarlierPlays = false
    /// While paused, new plays are recorded but not scrobbled, and nothing is sent.
    public var isPaused = false

    static let playLimit = 1000
    static let gapLimit = 20
    /// Last.fm's rule: only tracks longer than 30 seconds count.
    static let minimumDuration: TimeInterval = 30
    /// Last.fm ignores scrobbles older than about two weeks.
    static let maximumScrobbleAge: TimeInterval = 14 * 86_400
    public static let batchSize = 50
    /// How much longer than the time between two polls new plays may run in total and still
    /// count as played in that time.
    static let windowTolerance: TimeInterval = 120

    public init() {}

    public var historyKeys: [String] { plays.map(\.track.key) }

    // MARK: Earlier plays

    /// Queues the plays that were in the history on first run and are estimated to have
    /// started since `cutoff`, and closes the offer; nil only closes it. Their times come from
    /// `TimestampEstimator.backfill`. Returns the number of plays queued.
    @discardableResult
    public mutating func scrobbleEarlierPlays(since cutoff: Date?, now: Date) -> Int {
        guard offersEarlierPlays else { return 0 }
        offersEarlierPlays = false
        guard let cutoff else { return 0 }
        let earliest = max(cutoff, now.addingTimeInterval(-TimestampEstimator.maximumAge))
        var queued = 0
        for index in plays.indices where plays[index].status == .baseline && plays[index].startedAt >= earliest {
            (plays[index].status, plays[index].detail) = initialStatus(for: plays[index].track)
            if plays[index].status == .pending { queued += 1 }
        }
        return queued
    }

    // MARK: Detecting plays

    public struct Ingestion: Equatable, Sendable {
        public var kind: Reconciliation.Kind
        public var newPlays = 0
    }

    /// Records the plays that `snapshot` (newest first) shows beyond the known history.
    public mutating func ingest(snapshot: [Track], now: Date, makeID: () -> UUID = UUID.init) -> Ingestion {
        // Apple sometimes drops entries; an empty list never means the history was erased.
        guard !snapshot.isEmpty else { return Ingestion(kind: .aligned) }
        guard let windowStart = lastSnapshotAt else {
            // First run: scrobbling starts with what is played from now on. The plays already
            // listed have no known times and another app may have scrobbled them, so they are
            // only remembered, with estimated times in case the user asks for them.
            let starts = TimestampEstimator.backfill(durations: snapshot.map(\.duration), now: now)
            plays = zip(snapshot, starts).map { track, startedAt in
                Play(id: makeID(), track: track, detectedAt: now, startedAt: startedAt, status: .baseline)
            }
            lastSnapshotAt = now
            offersEarlierPlays = true
            return Ingestion(kind: .aligned)
        }

        let window = now.timeIntervalSince(windowStart)
        let reconciliation = Reconciler.reconcile(snapshot: snapshot.map(\.key), history: historyKeys) { count in
            // Every play but the newest ran its course before the next one started.
            let earlier = snapshot[1..<count].reduce(0) { $0 + ($1.duration ?? TimestampEstimator.fallbackDuration) }
            return earlier <= window + ScrobblerState.windowTolerance
        }
        var ingestion = Ingestion(kind: reconciliation.kind)

        // Entries that surfaced below known plays: plays that reached Apple's history late. Their
        // place is known but not their time, so it is put halfway between their neighbours.
        // Insert bottom-up to keep indices valid.
        for insertion in reconciliation.insertions.reversed() {
            let track = snapshot[insertion.snapshotIndex]
            let index = min(insertion.historyIndex, plays.count)
            let older = plays[index...].first { $0.status != .baseline }
            let newer = plays[..<index].last { $0.status != .baseline }
            // Among the first-run plays it stays one of them, just after the play below it.
            let below = index < plays.count ? plays[index].startedAt.addingTimeInterval(1) : .distantPast
            var play = Play(id: makeID(), track: track, detectedAt: now, startedAt: below, status: .baseline)
            if let older {
                let upper = newer?.startedAt ?? now
                let span = max(0, upper.timeIntervalSince(older.startedAt))
                play.startedAt = older.startedAt.addingTimeInterval((span / 2).rounded(.down))
                (play.status, play.detail) = initialStatus(for: track)
                ingestion.newPlays += 1
            }
            plays.insert(play, at: index)
        }

        let newTracks = Array(snapshot[..<reconciliation.newCount].reversed()) // oldest first
        let starts = TimestampEstimator.estimate(
            durations: newTracks.map(\.duration),
            windowStart: windowStart,
            now: now,
            after: plays.first { $0.status != .baseline }?.startedAt
        )
        for (track, startedAt) in zip(newTracks, starts) {
            var play = Play(id: makeID(), track: track, detectedAt: now, startedAt: startedAt, status: .pending)
            (play.status, play.detail) = initialStatus(for: track)
            plays.insert(play, at: 0)
        }
        ingestion.newPlays += newTracks.count

        if reconciliation.kind == .noOverlap {
            gaps.insert(HistoryGap(id: makeID(), from: windowStart, to: now), at: 0)
            if gaps.count > ScrobblerState.gapLimit {
                gaps.removeLast(gaps.count - ScrobblerState.gapLimit)
            }
        }

        lastSnapshotAt = now
        if plays.count > ScrobblerState.playLimit {
            plays.removeLast(plays.count - ScrobblerState.playLimit)
        }
        return ingestion
    }

    /// The status of a newly detected play, with the reason when it will not be scrobbled.
    private func initialStatus(for track: Track) -> (Play.Status, String?) {
        if isPaused { return (.skipped, "Scrobbling was paused") }
        if let duration = track.duration, duration <= ScrobblerState.minimumDuration {
            return (.skipped, "Shorter than 30 seconds")
        }
        return (.pending, nil)
    }

    // MARK: Scrobbling

    /// The next plays to send, oldest first. Plays too old for Last.fm are marked failed.
    public mutating func nextBatch(now: Date) -> [Play] {
        let cutoff = now.addingTimeInterval(-ScrobblerState.maximumScrobbleAge)
        for index in plays.indices where plays[index].status == .pending && plays[index].startedAt < cutoff {
            plays[index].status = .failed
            plays[index].detail = "Older than Last.fm's two-week limit"
        }
        return Array(plays.reversed().lazy.filter { $0.status == .pending }.prefix(ScrobblerState.batchSize))
    }

    /// Applies Last.fm's per-scrobble verdicts to the batch that was sent.
    /// Returns whether Last.fm asked to wait before sending more.
    public mutating func apply(_ results: [ScrobbleResult], to batch: [Play]) -> Bool {
        var shouldWait = false
        for (play, result) in zip(batch, results) {
            guard let index = plays.firstIndex(where: { $0.id == play.id }) else { continue }
            switch result {
            case .accepted:
                plays[index].status = .submitted
                plays[index].detail = nil
            case .ignored(let reason):
                switch reason {
                case .artistFiltered, .trackFiltered, .other:
                    plays[index].status = .ignored
                case .timestampTooOld:
                    plays[index].status = .failed
                case .timestampTooNew, .dailyLimitExceeded:
                    shouldWait = true // stays pending
                }
                plays[index].detail = reason.description
            }
        }
        return shouldWait
    }

    public func plays(with status: Play.Status) -> [Play] {
        plays.filter { $0.status == status }
    }
}
