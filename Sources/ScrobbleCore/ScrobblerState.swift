import Foundation

/// One detected play and what became of it.
public struct Play: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Already in the history when scrobbling was set up; never scrobbled.
        case baseline
        /// Waiting to be sent to Last.fm.
        case pending
        /// Needs the user's decision before it is sent.
        case held
        case submitted
        /// Detected in dry-run mode; never sent.
        case dryRun
        /// Last.fm filtered the artist or track.
        case ignored
        /// Cannot be scrobbled.
        case failed
        /// Deliberately not scrobbled: paused, too short, or discarded by the user.
        case skipped
    }

    public var id: UUID
    public var track: Track
    public var detectedAt: Date
    /// Estimated start of playback; the scrobble timestamp.
    public var startedAt: Date
    /// Seconds by which `startedAt` may be off.
    public var uncertainty: TimeInterval
    public var status: Status
    /// Why the play has its status, when that needs explaining.
    public var detail: String?

    public init(
        id: UUID, track: Track, detectedAt: Date, startedAt: Date, uncertainty: TimeInterval,
        status: Status, detail: String? = nil
    ) {
        self.id = id
        self.track = track
        self.detectedAt = detectedAt
        self.startedAt = startedAt
        self.uncertainty = uncertainty
        self.status = status
        self.detail = detail
    }

    /// Above this, the UI marks the time as uncertain and the play can be held for review.
    public static let uncertainThreshold: TimeInterval = 600

    public var isUncertain: Bool { uncertainty > Play.uncertainThreshold }
}

/// A period in which plays may have been lost or misplaced.
public struct HistoryGap: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Nothing in the history was known any more: plays in between cannot be recovered.
        case lostPlays
        /// The history changed in a way new plays alone do not explain.
        case inconsistentHistory
    }

    public var id: UUID
    public var kind: Kind
    public var from: Date
    public var to: Date

    public init(id: UUID, kind: Kind, from: Date, to: Date) {
        self.id = id
        self.kind = kind
        self.from = from
        self.to = to
    }
}

public struct ScrobblerSettings: Codable, Equatable, Sendable {
    public var isPaused = false
    public var isDryRun = false
    /// Hold plays with uncertain times for review instead of scrobbling them with an estimate.
    public var holdsUncertainPlays = false

    public init() {}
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
    public var settings = ScrobblerSettings()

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

    // MARK: Detecting plays

    public struct Ingestion: Equatable, Sendable {
        public var kind: Reconciliation.Kind
        public var newPlays = 0
        public var heldForReview = 0
    }

    /// Records the plays that `snapshot` (newest first) shows beyond the known history.
    public mutating func ingest(snapshot: [Track], now: Date, makeID: () -> UUID = UUID.init) -> Ingestion {
        // Apple sometimes drops entries; an empty list never means the history was erased.
        guard !snapshot.isEmpty else { return Ingestion(kind: .aligned) }
        guard let windowStart = lastSnapshotAt else {
            // First run: when these were played is unknown, and another scrobbler may already
            // have sent them. Remember them so only later plays count as new.
            plays = snapshot.map {
                Play(id: makeID(), track: $0, detectedAt: now, startedAt: now, uncertainty: 0, status: .baseline)
            }
            lastSnapshotAt = now
            return Ingestion(kind: .aligned)
        }

        let window = now.timeIntervalSince(windowStart)
        let reconciliation = Reconciler.reconcile(snapshot: snapshot.map(\.key), history: historyKeys) { count in
            // Every play but the newest ran its course before the next one started.
            let earlier = snapshot[1..<count].reduce(0) { $0 + ($1.duration ?? TimestampEstimator.fallbackDuration) }
            return earlier <= window + ScrobblerState.windowTolerance
        }
        var ingestion = Ingestion(kind: reconciliation.kind)

        // Entries that surfaced below known plays. Their place is known but not their time, so
        // they are never scrobbled without review. Insert bottom-up to keep indices valid.
        for insertion in reconciliation.insertions.reversed() {
            let track = snapshot[insertion.snapshotIndex]
            let index = min(insertion.historyIndex, plays.count)
            let older = plays[index...].first { $0.status != .baseline }
            let newer = plays[..<index].last { $0.status != .baseline }
            var play = Play(id: makeID(), track: track, detectedAt: now, startedAt: now, uncertainty: 0, status: .baseline)
            if let older {
                let upper = newer?.startedAt ?? now
                let span = max(0, upper.timeIntervalSince(older.startedAt))
                play.startedAt = older.startedAt.addingTimeInterval((span / 2).rounded(.down))
                play.uncertainty = max(span / 2, Play.uncertainThreshold + 1)
                play.status = .held
                play.detail = "Appeared late in Apple Music's history"
                ingestion.heldForReview += 1
            }
            plays.insert(play, at: index)
        }

        let newTracks = Array(snapshot[..<reconciliation.newCount].reversed()) // oldest first
        let estimates = TimestampEstimator.estimate(
            durations: newTracks.map(\.duration),
            windowStart: windowStart,
            now: now,
            after: plays.first { $0.status != .baseline }?.startedAt
        )
        for (track, estimate) in zip(newTracks, estimates) {
            var play = Play(
                id: makeID(), track: track, detectedAt: now,
                startedAt: estimate.start, uncertainty: estimate.uncertainty, status: .pending
            )
            if settings.isPaused {
                play.status = .skipped
                play.detail = "Scrobbling was paused"
            } else if let duration = track.duration, duration <= ScrobblerState.minimumDuration {
                play.status = .skipped
                play.detail = "Shorter than 30 seconds"
            } else if settings.isDryRun {
                play.status = .dryRun
            } else if play.isUncertain, settings.holdsUncertainPlays {
                play.status = .held
                play.detail = "Play time is uncertain"
                ingestion.heldForReview += 1
            }
            plays.insert(play, at: 0)
        }
        ingestion.newPlays = newTracks.count

        switch reconciliation.kind {
        case .aligned: break
        case .anomalous: recordGap(.inconsistentHistory, from: windowStart, to: now, makeID: makeID)
        case .noOverlap: recordGap(.lostPlays, from: windowStart, to: now, makeID: makeID)
        }

        lastSnapshotAt = now
        if plays.count > ScrobblerState.playLimit {
            plays.removeLast(plays.count - ScrobblerState.playLimit)
        }
        return ingestion
    }

    private mutating func recordGap(_ kind: HistoryGap.Kind, from: Date, to: Date, makeID: () -> UUID) {
        gaps.insert(HistoryGap(id: makeID(), kind: kind, from: from, to: to), at: 0)
        if gaps.count > ScrobblerState.gapLimit {
            gaps.removeLast(gaps.count - ScrobblerState.gapLimit)
        }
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

    /// Sends held plays to the queue, or discards them.
    public mutating func resolveHeld(_ ids: Set<UUID>, scrobble: Bool) {
        for index in plays.indices where plays[index].status == .held && ids.contains(plays[index].id) {
            if !scrobble {
                plays[index].status = .skipped
                plays[index].detail = "Discarded"
            } else if settings.isDryRun {
                plays[index].status = .dryRun
            } else {
                plays[index].status = .pending
            }
        }
    }

    public func plays(with status: Play.Status) -> [Play] {
        plays.filter { $0.status == status }
    }
}
