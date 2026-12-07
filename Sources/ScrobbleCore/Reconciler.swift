import Foundation

/// How a fresh history snapshot relates to the plays already known.
public struct Reconciliation: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The snapshot is the known history with new plays on top.
        case aligned
        /// The snapshot overlaps the known history, but not in the way new plays alone explain.
        case anomalous
        /// Nothing in the snapshot is known: plays in between may be lost.
        case noOverlap
    }

    /// A snapshot entry that appeared below already known plays.
    public struct Insertion: Equatable, Sendable {
        public var snapshotIndex: Int
        /// Index in the known history that the entry sits directly above.
        public var historyIndex: Int
    }

    public var kind: Kind
    /// `snapshot[..<newCount]` are new plays, newest first.
    public var newCount: Int
    /// Snapshot entries that matched known plays.
    public var matched: Int
    public var insertions: [Insertion] = []
}

/// Finds new plays by comparing a history snapshot with the known history.
///
/// Apple's list has no timestamps or play IDs, so new plays are found by position. Both lists are
/// track keys, newest first. The known history keeps every detected play, while Apple may list a
/// track only once and move it to the top when it is replayed, so a known play may be missing
/// from the snapshot when its track appears higher up.
public enum Reconciler {
    static let anomalyHistoryLimit = 600

    /// - Parameters:
    ///   - snapshot: Apple's list now.
    ///   - history: The known plays.
    ///   - fitsWindow: Whether the newest `count` snapshot entries can all have been played
    ///     since the previous snapshot.
    public static func reconcile(
        snapshot: [String], history: [String], fitsWindow: (_ count: Int) -> Bool = { _ in true }
    ) -> Reconciliation {
        if history.isEmpty {
            return Reconciliation(kind: .aligned, newCount: snapshot.count, matched: 0)
        }
        let recent = Array(history.prefix(anomalyHistoryLimit))
        guard let (newCount, matched) = alignedPrefix(snapshot: snapshot, history: history) else {
            return bestEffort(snapshot: snapshot, history: recent)
        }
        let aligned = Reconciliation(kind: .aligned, newCount: newCount, matched: matched)
        // Any entry that surfaces below known plays can also be read as that entry followed by
        // replays of everything above it. Believe the replays only if there was time for them;
        // otherwise prefer the reading with fewer changes, which takes the entry as one late play.
        if newCount > 0, !fitsWindow(newCount) {
            let alternative = bestEffort(snapshot: snapshot, history: recent)
            if alternative.newCount + alternative.insertions.count < newCount { return alternative }
        }
        return aligned
    }

    /// The smallest number of top entries that, taken as new plays, makes the rest of the snapshot
    /// read as the known history in order.
    private static func alignedPrefix(snapshot: [String], history: [String]) -> (Int, Int)? {
        for newCount in 0..<snapshot.count {
            let new = Set(snapshot[..<newCount])
            var seen = Set<String>()
            var position = 0
            var matched = 0
            var consistent = true
            for key in snapshot[newCount...] {
                // A known play may be gone only because its track is listed higher up.
                while position < history.count, history[position] != key,
                      new.contains(history[position]) || seen.contains(history[position]) {
                    position += 1
                }
                if position == history.count { break } // older than everything known
                guard history[position] == key else {
                    consistent = false
                    break
                }
                matched += 1
                seen.insert(key)
                position += 1
            }
            if consistent, matched > 0 { return (newCount, matched) }
        }
        return nil
    }

    /// Longest common subsequence, preferring to leave the snapshot's top entries unmatched.
    private static func bestEffort(snapshot: [String], history: [String]) -> Reconciliation {
        let rows = snapshot.count, columns = history.count
        var length = [[Int]](repeating: [Int](repeating: 0, count: columns + 1), count: rows + 1)
        for row in stride(from: rows - 1, through: 0, by: -1) {
            for column in stride(from: columns - 1, through: 0, by: -1) {
                length[row][column] = snapshot[row] == history[column]
                    ? length[row + 1][column + 1] + 1
                    : max(length[row + 1][column], length[row][column + 1])
            }
        }
        guard length[0][0] > 0 else {
            return Reconciliation(kind: .noOverlap, newCount: rows, matched: 0)
        }

        var pairs: [(snapshot: Int, history: Int)] = []
        var row = 0, column = 0
        while row < rows, column < columns {
            if length[row + 1][column] == length[row][column] {
                row += 1
            } else if snapshot[row] == history[column] {
                pairs.append((row, column))
                row += 1
                column += 1
            } else {
                column += 1
            }
        }

        let firstMatch = pairs[0].snapshot
        let matchedRows = Set(pairs.map(\.snapshot))
        var insertions: [Reconciliation.Insertion] = []
        var nextPair = 0
        for index in (firstMatch + 1)..<max(rows, firstMatch + 1) where !matchedRows.contains(index) {
            while nextPair < pairs.count, pairs[nextPair].snapshot < index { nextPair += 1 }
            let historyIndex = nextPair < pairs.count ? pairs[nextPair].history : pairs[pairs.count - 1].history + 1
            insertions.append(.init(snapshotIndex: index, historyIndex: historyIndex))
        }
        return Reconciliation(kind: .anomalous, newCount: firstMatch, matched: pairs.count, insertions: insertions)
    }
}
