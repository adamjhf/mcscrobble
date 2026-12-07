import Foundation

/// Estimates when plays started. Apple's history carries no timestamps, so the only facts are:
/// the plays' order, their track lengths, and that they showed up between two polls.
public enum TimestampEstimator {
    /// Used when Apple reports no track length.
    public static let fallbackDuration: TimeInterval = 240
    /// Last.fm ignores scrobbles older than about two weeks; stay inside that.
    public static let maximumAge: TimeInterval = 13 * 86_400

    /// Start times, oldest first, for plays that appeared between two polls.
    /// - Parameters:
    ///   - durations: Track lengths of the new plays, oldest first.
    ///   - windowStart: The previous successful poll, which did not show these plays.
    ///   - now: This poll.
    ///   - after: Start of the newest already known play; estimates stay later than it.
    public static func estimate(
        durations: [TimeInterval?], windowStart: Date, now: Date, after: Date? = nil
    ) -> [Date] {
        guard !durations.isEmpty else { return [] }
        let lengths = durations.map { $0 ?? fallbackDuration }
        let window = max(0, now.timeIntervalSince(windowStart))
        // Every play but the newest ran its course before the next one started.
        let earlier = lengths.dropLast().reduce(0, +)

        var floor = now.addingTimeInterval(-maximumAge)
        if let after { floor = max(floor, after.addingTimeInterval(1)) }

        // If the plays fit the window, the newest started somewhere in the slack that is left;
        // take its middle. If they do not fit (skipped tracks, or plays that synced late), the
        // newest is probably still playing, and the chain runs back past the window start.
        let newestAge = earlier <= window ? (window - earlier) / 2 : min(window, lengths[lengths.count - 1]) / 2
        let newestStart = max(now.addingTimeInterval(-newestAge), min(floor, now))
        let available = max(0, newestStart.timeIntervalSince(floor))
        let scale = earlier > available && earlier > 0 ? available / earlier : 1

        var starts = [Date](repeating: newestStart, count: lengths.count)
        for index in stride(from: lengths.count - 2, through: 0, by: -1) {
            starts[index] = starts[index + 1].addingTimeInterval(-lengths[index] * scale)
        }

        // Last.fm timestamps are whole seconds; keep them distinct and in play order.
        starts = starts.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded()) }
        for index in starts.indices.dropFirst() where starts[index] <= starts[index - 1] {
            starts[index] = starts[index - 1].addingTimeInterval(1)
        }
        let overshoot = starts[starts.count - 1].timeIntervalSince(now)
        if overshoot > 0 {
            starts = starts.map { $0.addingTimeInterval(-overshoot.rounded(.up)) }
        }
        return starts
    }

    /// Start times, newest first, for the plays already in the history on first run. Nothing
    /// says when they were played, so they are taken to have played back to back, the newest
    /// ending now.
    /// - Parameter durations: Track lengths, newest first.
    public static func backfill(durations: [TimeInterval?], now: Date) -> [Date] {
        var start = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        return durations.map { duration in
            start = start.addingTimeInterval(-max(1, (duration ?? fallbackDuration).rounded()))
            return start
        }
    }
}
