import Testing
@testable import ScrobbleCore

@Suite struct ReconcilerTests {
    private func reconcile(_ snapshot: String, known history: String, fitsWindow: Bool = true) -> Reconciliation {
        Reconciler.reconcile(
            snapshot: snapshot.split(separator: " ").map(String.init),
            history: history.split(separator: " ").map(String.init),
            fitsWindow: { _ in fitsWindow }
        )
    }

    @Test func unchangedHistoryHasNoNewPlays() {
        let result = reconcile("A B C", known: "A B C")
        #expect(result.kind == .aligned)
        #expect(result.newCount == 0)
    }

    @Test func newPlaysAreOnTop() {
        let result = reconcile("E D A B C", known: "A B C")
        #expect(result.kind == .aligned)
        #expect(result.newCount == 2)
    }

    @Test func replayedTrackThatMovedToTheTopIsOnePlay() {
        // Apple lists a track once: replaying B moves it above A.
        let result = reconcile("B A C", known: "A B C")
        #expect(result.kind == .aligned)
        #expect(result.newCount == 1)
    }

    @Test func replayedTrackThatIsListedTwiceIsOnePlay() {
        // The other reported behaviour: the earlier entry stays.
        let result = reconcile("B A B C", known: "A B C")
        #expect(result.kind == .aligned)
        #expect(result.newCount == 1)
    }

    @Test func repeatOfTheNewestTrackIsSeenOnlyWhenListedTwice() {
        #expect(reconcile("A A B C", known: "A B C").newCount == 1)
        #expect(reconcile("A B C", known: "A B C").newCount == 0)
    }

    @Test func knownHistoryMayHoldPlaysAppleNoLongerLists() {
        // Known plays, newest first: A, B, A, C. Apple lists A once, so it showed "A B C".
        // Then C and B were played again.
        let result = reconcile("B C A", known: "A B A C")
        #expect(result.kind == .aligned)
        #expect(result.newCount == 2)
    }

    @Test func snapshotMayReachPastTheKnownHistory() {
        let result = reconcile("D A B X Y", known: "A B")
        #expect(result.kind == .aligned)
        #expect(result.newCount == 1)
    }

    @Test func nothingKnownInTheSnapshotIsNoOverlap() {
        let result = reconcile("X Y Z", known: "A B C")
        #expect(result.kind == .noOverlap)
        #expect(result.newCount == 3)
    }

    @Test func entriesAppleDroppedAreNotNewPlays() {
        // B and D vanished from Apple's list; only X is new.
        let result = reconcile("X A C E", known: "A B C D E")
        #expect(result.kind == .anomalous)
        #expect(result.newCount == 1)
        #expect(result.insertions.isEmpty)
    }

    @Test func entryBelowKnownPlaysIsAReplayOnlyIfThereWasTimeForIt() {
        // Z sits below A and B. Either Z was played and then B and A again, or Z surfaced late.
        let replayed = reconcile("A B Z C D", known: "A B C D", fitsWindow: true)
        #expect(replayed.kind == .aligned)
        #expect(replayed.newCount == 3)

        let late = reconcile("A B Z C D", known: "A B C D", fitsWindow: false)
        #expect(late.kind == .anomalous)
        #expect(late.newCount == 0)
        #expect(late.insertions == [.init(snapshotIndex: 2, historyIndex: 2)])
    }

    @Test func newPlaysOnTopNeedNoTimeCheck() {
        // Skipping through three tracks in a minute is still three entries on top.
        let result = reconcile("G F E A B C", known: "A B C", fitsWindow: false)
        #expect(result.kind == .aligned)
        #expect(result.newCount == 3)
    }
}
