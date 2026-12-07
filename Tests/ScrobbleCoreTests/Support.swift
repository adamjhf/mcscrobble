import Foundation
@testable import ScrobbleCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

let start = Date(timeIntervalSince1970: 1_800_000_000)

func track(_ name: String, duration: TimeInterval? = 200) -> Track {
    Track(id: "id-\(name)", title: name, artist: "Artist", album: "Album", duration: duration)
}

func tracks(_ names: String) -> [Track] {
    names.split(separator: " ").map { track(String($0)) }
}

extension ScrobblerState {
    /// A state that has seen `names` (newest first) as timed plays ending at `start`.
    static func knowing(_ names: String) -> ScrobblerState {
        var state = ScrobblerState()
        let known = tracks(names)
        state.plays = known.enumerated().map { index, track in
            Play(
                id: UUID(), track: track, detectedAt: start,
                startedAt: start.addingTimeInterval(-200 * Double(index + 1)), uncertainty: 30, status: .submitted
            )
        }
        state.lastSnapshotAt = start
        return state
    }

    var titles: String { plays.map(\.track.title).joined(separator: " ") }

    func titles(_ status: Play.Status) -> String {
        plays(with: status).map(\.track.title).joined(separator: " ")
    }
}

/// Apple's recently played list, under either reported behaviour for repeated tracks.
struct FakeAppleHistory {
    var collapsesRepeats: Bool
    var limit = 150
    private(set) var list: [Track] = []

    mutating func play(_ track: Track) {
        if collapsesRepeats { list.removeAll { $0.key == track.key } }
        list.insert(track, at: 0)
        if list.count > limit { list.removeLast() }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = start

    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

final class FakeSource: HistorySource, @unchecked Sendable {
    struct Unavailable: Error {}

    private let lock = NSLock()
    private var list: [Track] = []
    private var failing = false
    private var offsets: [Int] = []

    var requestedOffsets: [Int] { lock.withLock { offsets } }
    func set(_ tracks: [Track]) { lock.withLock { list = tracks; offsets = [] } }
    func setFailing(_ value: Bool) { lock.withLock { failing = value } }

    func fetchPage(offset: Int) async throws -> HistoryPage {
        try lock.withLock {
            offsets.append(offset)
            if failing { throw Unavailable() }
            let page = Array(list.dropFirst(offset).prefix(AppleMusicHistory.pageSize))
            let next = offset + AppleMusicHistory.pageSize
            return HistoryPage(tracks: page, nextOffset: next < list.count ? next : nil)
        }
    }
}

final class FakeSubmitter: ScrobbleSubmitter, @unchecked Sendable {
    private let lock = NSLock()
    private var received: [[Play]] = []
    private var failures: [LastFMError] = []
    private var verdict: @Sendable (Play) -> ScrobbleResult = { _ in .accepted }

    var batches: [[Play]] { lock.withLock { received } }
    var titles: [String] { batches.flatMap { $0.map(\.track.title) } }
    func failNext(_ error: LastFMError) { lock.withLock { failures.append(error) } }
    func setVerdict(_ verdict: @escaping @Sendable (Play) -> ScrobbleResult) { lock.withLock { self.verdict = verdict } }

    func submit(_ plays: [Play]) async throws -> [ScrobbleResult] {
        try lock.withLock {
            received.append(plays)
            if !failures.isEmpty { throw failures.removeFirst() }
            return plays.map(verdict)
        }
    }
}

final class MemoryStore: StateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: ScrobblerState?

    func load() throws -> ScrobblerState? { lock.withLock { saved } }
    func save(_ state: ScrobblerState) throws { lock.withLock { saved = state } }
}

struct StubTransport: HTTPTransport {
    var status = 200
    var body: String
    var onRequest: @Sendable (URLRequest) -> Void = { _ in }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        onRequest(request)
        return (Data(body.utf8), status)
    }
}
