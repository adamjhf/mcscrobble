import Foundation
import Testing
@testable import ScrobbleCore

@Suite struct ScrobblerStateTests {
    @Test func firstRunScrobblesNothing() {
        var state = ScrobblerState()
        let ingestion = state.ingest(snapshot: tracks("A B C"), now: start)
        #expect(ingestion.newPlays == 0)
        #expect(state.titles(.baseline) == "A B C")
        #expect(state.nextBatch(now: start).isEmpty)
    }

    @Test func earlierPlaysCanBeScrobbledBackToAChosenTime() {
        var state = ScrobblerState()
        // 200 seconds each, taken as played back to back until the first run: A started 200
        // seconds before it, B 400, C 600, D 800.
        _ = state.ingest(snapshot: tracks("A B C D"), now: start)
        #expect(state.offersEarlierPlays)
        // A play made before the user decides.
        _ = state.ingest(snapshot: tracks("E A B C D"), now: start.addingTimeInterval(60))

        let now = start.addingTimeInterval(3600)
        #expect(state.scrobbleEarlierPlays(since: start.addingTimeInterval(-600), now: now) == 3)
        #expect(state.titles(.baseline) == "D")
        let batch = state.nextBatch(now: now)
        #expect(batch.map(\.track.title) == ["C", "B", "A", "E"])
        #expect(batch.map { $0.startedAt.timeIntervalSince(start) } == [-600, -400, -200, 30])

        // The offer is taken once, and later polls treat all of them as known.
        #expect(!state.offersEarlierPlays)
        #expect(state.scrobbleEarlierPlays(since: .distantPast, now: now) == 0)
        #expect(state.ingest(snapshot: tracks("E A B C D"), now: now).newPlays == 0)
    }

    @Test func decliningEarlierPlaysScrobblesNone() {
        var state = ScrobblerState()
        _ = state.ingest(snapshot: tracks("A B C"), now: start)
        #expect(state.scrobbleEarlierPlays(since: nil, now: start) == 0)
        #expect(!state.offersEarlierPlays)
        #expect(state.titles(.baseline) == "A B C")
    }

    @Test func earlierPlaysSkipShortTracksAndStopAtLastFMsAgeLimit() {
        var state = ScrobblerState()
        let days = (1...20).map { track("Day\($0)", duration: 86_400) }
        _ = state.ingest(snapshot: [track("Jingle", duration: 20)] + days, now: start)
        // The jingle is too short; the day-long tracks reach 13 days back after 12 of them.
        #expect(state.scrobbleEarlierPlays(since: .distantPast, now: start) == 12)
        #expect(state.titles(.skipped) == "Jingle")
        #expect(state.plays(with: .baseline).count == 8)
    }

    @Test func newPlaysAreQueuedOnceInPlayOrder() {
        var state = ScrobblerState.knowing("A B C")
        let now = start.addingTimeInterval(60)
        #expect(state.ingest(snapshot: tracks("E D A B C"), now: now).newPlays == 2)
        // The same list again, and again after a restart, adds nothing.
        #expect(state.ingest(snapshot: tracks("E D A B C"), now: now.addingTimeInterval(60)).newPlays == 0)
        let restored = try! JSONDecoder().decode(ScrobblerState.self, from: JSONEncoder().encode(state))
        state = restored
        #expect(state.ingest(snapshot: tracks("E D A B C"), now: now.addingTimeInterval(120)).newPlays == 0)

        let batch = state.nextBatch(now: now)
        #expect(batch.map(\.track.title) == ["D", "E"])
        #expect(batch[0].startedAt < batch[1].startedAt)
        #expect(batch[1].startedAt == now.addingTimeInterval(-30))
    }

    /// Plays one random track per poll and checks that exactly the visible plays are detected.
    @Test(arguments: [true, false]) func everyVisiblePlayIsDetectedExactlyOnce(collapsesRepeats: Bool) {
        var generator = SeededGenerator(state: 7)
        let catalog = (0..<12).map { track("T\($0)") }
        var apple = FakeAppleHistory(collapsesRepeats: collapsesRepeats)
        for name in ["X1", "X2", "X3", "X4"] { apple.play(track(name)) }
        var state = ScrobblerState()
        var now = start
        _ = state.ingest(snapshot: apple.list, now: now)

        var expected: [String] = []
        for _ in 0..<400 {
            let played = catalog.randomElement(using: &generator)!
            // When Apple lists a track once, replaying the newest track changes nothing.
            if !(collapsesRepeats && apple.list.first?.key == played.key) { expected.append(played.title) }
            apple.play(played)
            now += 60
            _ = state.ingest(snapshot: apple.list, now: now)
        }
        let detected = state.plays(with: .pending).reversed().map(\.track.title)
        #expect(detected == expected)
        #expect(state.gaps.isEmpty)
    }

    /// Several plays between polls, on a list that keeps repeats.
    @Test func playsBetweenPollsAreAllDetectedWhenAppleKeepsRepeats() {
        var generator = SeededGenerator(state: 11)
        let catalog = (0..<6).map { track("T\($0)") }
        var apple = FakeAppleHistory(collapsesRepeats: false)
        for name in ["X1", "X2", "X3", "X4"] { apple.play(track(name)) }
        var state = ScrobblerState()
        var now = start
        _ = state.ingest(snapshot: apple.list, now: now)

        var expected: [String] = []
        for _ in 0..<120 {
            let count = Int.random(in: 0...5, using: &generator)
            for _ in 0..<count {
                let played = catalog.randomElement(using: &generator)!
                expected.append(played.title)
                apple.play(played)
            }
            now += 1200
            _ = state.ingest(snapshot: apple.list, now: now)
        }
        #expect(state.plays(with: .pending).reversed().map(\.track.title) == expected)
    }

    @Test func playsMadeDuringAnOutageAreRecoveredInOrder() {
        var state = ScrobblerState.knowing("A B C")
        let now = start.addingTimeInterval(8 * 3600)
        let ingestion = state.ingest(snapshot: tracks("G F E D A B C"), now: now)
        #expect(ingestion == .init(kind: .aligned, newPlays: 4))
        let recovered = state.nextBatch(now: now)
        #expect(recovered.map(\.track.title) == ["D", "E", "F", "G"])
        #expect(recovered.allSatisfy { $0.startedAt > start && $0.startedAt < now })
        #expect(recovered.map(\.startedAt) == recovered.map(\.startedAt).sorted())
        #expect(state.gaps.isEmpty)
    }

    @Test func outageLongerThanTheHistoryIsReportedAsAGap() {
        var state = ScrobblerState.knowing("A B C")
        let now = start.addingTimeInterval(86_400)
        let ingestion = state.ingest(snapshot: tracks("Z Y X"), now: now)
        #expect(ingestion.kind == .noOverlap)
        #expect(state.titles(.pending) == "Z Y X")
        #expect(state.gaps.count == 1)
        #expect(state.gaps[0].from == start)
        #expect(state.gaps[0].to == now)
    }

    @Test func entriesThatAppleDropsAndRestoresAreNotScrobbledAgain() {
        var state = ScrobblerState.knowing("A B C D E")
        var now = start.addingTimeInterval(60)
        // B and D vanish (as library songs did in August 2026) while X is played.
        #expect(state.ingest(snapshot: tracks("X A C E"), now: now).newPlays == 1)
        #expect(state.gaps.isEmpty)
        now += 60
        // They come back.
        let ingestion = state.ingest(snapshot: tracks("X A B C D E"), now: now)
        #expect(ingestion == .init(kind: .aligned, newPlays: 0))
        #expect(state.titles(.pending) == "X")
        #expect(state.titles == "X A B C D E")
    }

    @Test func emptyHistoryResponseChangesNothing() {
        var state = ScrobblerState.knowing("A B C")
        let before = state
        _ = state.ingest(snapshot: [], now: start.addingTimeInterval(60))
        #expect(state == before)
    }

    @Test func entryThatSurfacesBelowKnownPlaysIsOnePlayBetweenItsNeighbours() {
        var state = ScrobblerState.knowing("A B C D")
        let now = start.addingTimeInterval(60)
        // A minute is not enough to have played Z and then B and A again: Z synced late.
        let ingestion = state.ingest(snapshot: tracks("A B Z C D"), now: now)
        #expect(ingestion == .init(kind: .anomalous, newPlays: 1))
        #expect(state.titles == "A B Z C D")
        let batch = state.nextBatch(now: now)
        #expect(batch.map(\.track.title) == ["Z"])
        // Its time is halfway between its neighbours C and B.
        #expect(batch[0].startedAt == start.addingTimeInterval(-500))
        // Seeing the same list again adds nothing.
        #expect(state.ingest(snapshot: tracks("A B Z C D"), now: now.addingTimeInterval(60)).newPlays == 0)
        #expect(state.titles(.pending) == "Z")
    }

    @Test func sameListAfterHoursIsReadAsReplays() {
        var state = ScrobblerState.knowing("A B C D")
        _ = state.ingest(snapshot: tracks("A B Z C D"), now: start.addingTimeInterval(3 * 3600))
        #expect(state.plays(with: .pending).reversed().map(\.track.title) == ["Z", "B", "A"])
    }

    @Test func pausedAndShortPlaysAreNeverQueued() {
        var paused = ScrobblerState.knowing("A")
        paused.isPaused = true
        _ = paused.ingest(snapshot: tracks("B A"), now: start.addingTimeInterval(60))
        #expect(paused.titles(.skipped) == "B")
        // Resuming does not bring the play back.
        paused.isPaused = false
        _ = paused.ingest(snapshot: tracks("B A"), now: start.addingTimeInterval(120))
        #expect(paused.nextBatch(now: start).isEmpty)

        var short = ScrobblerState.knowing("A")
        _ = short.ingest(snapshot: [track("Jingle", duration: 30), track("A")], now: start.addingTimeInterval(60))
        #expect(short.titles(.skipped) == "Jingle")
    }

    @Test func batchIsTheFiftyOldestPendingPlays() {
        var state = ScrobblerState.knowing("A")
        let now = start.addingTimeInterval(86_400)
        let names = (1...60).map { "N\($0)" }
        _ = state.ingest(snapshot: names.reversed().map { track($0) } + tracks("A"), now: now)
        #expect(state.nextBatch(now: now).map(\.track.title) == Array(names.prefix(50)))
    }

    @Test func playsTooOldForLastFMFail() {
        var state = ScrobblerState.knowing("A")
        _ = state.ingest(snapshot: tracks("B A"), now: start.addingTimeInterval(60))
        #expect(state.nextBatch(now: start.addingTimeInterval(15 * 86_400)).isEmpty)
        #expect(state.titles(.failed) == "B")
    }

    @Test func lastFMVerdictsSetEachPlaysStatus() {
        var state = ScrobblerState.knowing("A")
        let now = start.addingTimeInterval(3600)
        _ = state.ingest(snapshot: tracks("F E D C B A"), now: now)
        let batch = state.nextBatch(now: now)
        let wait = state.apply(
            [
                .accepted, .ignored(.artistFiltered), .ignored(.timestampTooOld),
                .ignored(.dailyLimitExceeded), .ignored(.timestampTooNew),
            ],
            to: batch
        )
        #expect(wait)
        #expect(state.plays(with: .submitted).map(\.track.title).contains("B"))
        #expect(state.titles(.ignored) == "C")
        #expect(state.titles(.failed) == "D")
        #expect(state.titles(.pending) == "F E")
    }

    @Test func historyIsCapped() {
        var state = ScrobblerState.knowing("A")
        var now = start
        for index in 0..<1100 {
            now += 60
            _ = state.ingest(snapshot: [track("N\(index)")] + state.plays.prefix(20).map(\.track), now: now)
        }
        #expect(state.plays.count == 1000)
        #expect(state.plays[0].track.title == "N1099")
    }
}
