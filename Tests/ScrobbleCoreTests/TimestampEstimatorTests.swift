import Foundation
import Testing
@testable import ScrobbleCore

@Suite struct TimestampEstimatorTests {
    private func offsets(_ estimates: [TimestampEstimator.Estimate], from now: Date) -> [TimeInterval] {
        estimates.map { $0.start.timeIntervalSince(now) }
    }

    @Test func playSeenByTheNextPollStartedBetweenThePolls() {
        let now = start.addingTimeInterval(60)
        let estimates = TimestampEstimator.estimate(durations: [200], windowStart: start, now: now)
        #expect(offsets(estimates, from: now) == [-30])
        #expect(estimates[0].uncertainty == 30)
    }

    @Test func playsAfterAnOutageSitInTheMiddleOfTheOutage() {
        // Eight hours without polling, then three 200-second plays show up. The first two take
        // 400 seconds, which leaves 28,400 seconds in which the third may have started.
        let now = start.addingTimeInterval(8 * 3600)
        let estimates = TimestampEstimator.estimate(durations: [200, 200, 200], windowStart: start, now: now)
        #expect(offsets(estimates, from: now) == [-14_600, -14_400, -14_200])
        #expect(estimates.map(\.uncertainty) == [14_200, 14_200, 14_200])
    }

    @Test func playsThatDoNotFitBetweenThePollsRunBackPastTheEarlierPoll() {
        // Three tracks appear within a minute: they were skipped through or synced late.
        let now = start.addingTimeInterval(60)
        let estimates = TimestampEstimator.estimate(durations: [200, 300, 200], windowStart: start, now: now)
        #expect(offsets(estimates, from: now) == [-530, -330, -30])
        #expect(estimates.map(\.uncertainty) == [470, 270, 30])
    }

    @Test func estimatesStayAfterTheNewestKnownPlay() {
        let now = start.addingTimeInterval(60)
        let after = now.addingTimeInterval(-100)
        let estimates = TimestampEstimator.estimate(
            durations: [200, 200, 200], windowStart: start, now: now, after: after
        )
        let starts = estimates.map(\.start)
        #expect(starts[0] > after)
        #expect(starts == starts.sorted())
        #expect(Set(starts).count == 3)
        #expect(starts[2] == now.addingTimeInterval(-30))
        // 400 seconds of earlier plays were squeezed into the 69 seconds available.
        #expect(estimates[0].uncertainty == 331)
    }

    @Test func estimatesAreDistinctWholeSecondsNotInTheFuture() {
        let now = start.addingTimeInterval(0.4)
        let estimates = TimestampEstimator.estimate(durations: [200, 200, 200], windowStart: now, now: now, after: now)
        let seconds = estimates.map(\.start.timeIntervalSince1970)
        #expect(seconds == seconds.map { $0.rounded() })
        #expect(seconds == [start.timeIntervalSince1970 - 2, start.timeIntervalSince1970 - 1, start.timeIntervalSince1970])
    }

    @Test func unknownTrackLengthCountsAsFourMinutes() {
        let now = start.addingTimeInterval(60)
        let estimates = TimestampEstimator.estimate(durations: [nil, 200], windowStart: start, now: now)
        #expect(offsets(estimates, from: now) == [-270, -30])
    }

    @Test func estimatesAreNeverOlderThanLastFMAccepts() {
        let now = start.addingTimeInterval(30 * 86_400)
        let estimates = TimestampEstimator.estimate(
            durations: [Double](repeating: 86_400, count: 40), windowStart: start, now: now
        )
        #expect(estimates[0].start >= now.addingTimeInterval(-13 * 86_400))
        #expect(estimates.map(\.start) == estimates.map(\.start).sorted())
    }
}
