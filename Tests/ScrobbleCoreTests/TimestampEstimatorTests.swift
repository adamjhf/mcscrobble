import Foundation
import Testing
@testable import ScrobbleCore

@Suite struct TimestampEstimatorTests {
    private func offsets(_ starts: [Date], from now: Date) -> [TimeInterval] {
        starts.map { $0.timeIntervalSince(now) }
    }

    @Test func playSeenByTheNextPollStartedBetweenThePolls() {
        let now = start.addingTimeInterval(60)
        let starts = TimestampEstimator.estimate(durations: [200], windowStart: start, now: now)
        #expect(offsets(starts, from: now) == [-30])
    }

    @Test func playsAfterAnOutageSitInTheMiddleOfTheOutage() {
        // Eight hours without polling, then three 200-second plays show up. The first two take
        // 400 seconds, which leaves 28,400 seconds in which the third may have started.
        let now = start.addingTimeInterval(8 * 3600)
        let starts = TimestampEstimator.estimate(durations: [200, 200, 200], windowStart: start, now: now)
        #expect(offsets(starts, from: now) == [-14_600, -14_400, -14_200])
    }

    @Test func playsThatDoNotFitBetweenThePollsRunBackPastTheEarlierPoll() {
        // Three tracks appear within a minute: they were skipped through or synced late.
        let now = start.addingTimeInterval(60)
        let starts = TimestampEstimator.estimate(durations: [200, 300, 200], windowStart: start, now: now)
        #expect(offsets(starts, from: now) == [-530, -330, -30])
    }

    @Test func estimatesStayAfterTheNewestKnownPlay() {
        let now = start.addingTimeInterval(60)
        let after = now.addingTimeInterval(-100)
        let starts = TimestampEstimator.estimate(
            durations: [200, 200, 200], windowStart: start, now: now, after: after
        )
        #expect(starts[0] > after)
        #expect(starts == starts.sorted())
        #expect(Set(starts).count == 3)
        #expect(starts[2] == now.addingTimeInterval(-30))
    }

    @Test func estimatesAreDistinctWholeSecondsNotInTheFuture() {
        let now = start.addingTimeInterval(0.4)
        let starts = TimestampEstimator.estimate(durations: [200, 200, 200], windowStart: now, now: now, after: now)
        let seconds = starts.map(\.timeIntervalSince1970)
        #expect(seconds == [start.timeIntervalSince1970 - 2, start.timeIntervalSince1970 - 1, start.timeIntervalSince1970])
    }

    @Test func unknownTrackLengthCountsAsFourMinutes() {
        let now = start.addingTimeInterval(60)
        let starts = TimestampEstimator.estimate(durations: [nil, 200], windowStart: start, now: now)
        #expect(offsets(starts, from: now) == [-270, -30])
    }

    @Test func estimatesAreNeverOlderThanLastFMAccepts() {
        let now = start.addingTimeInterval(30 * 86_400)
        let starts = TimestampEstimator.estimate(
            durations: [Double](repeating: 86_400, count: 40), windowStart: start, now: now
        )
        #expect(starts[0] >= now.addingTimeInterval(-13 * 86_400))
        #expect(starts == starts.sorted())
    }

    @Test func firstRunHistoryIsTakenAsPlayedBackToBackUntilNow() {
        // Newest first: the newest ends now, each older one ends as the next begins.
        let starts = TimestampEstimator.backfill(durations: [200, 300.4, nil, 0], now: start.addingTimeInterval(0.7))
        #expect(offsets(starts, from: start) == [-200, -500, -740, -741])
    }
}
