import Foundation
import ScrobbleCore

/// Sample plays for `MCSCROBBLE_DEMO=1`, covering every state the menu can show.
enum DemoData {
    static func state(now: Date) -> ScrobblerState {
        func play(
            _ title: String, _ artist: String, minutesAgo: Double, _ status: Play.Status,
            uncertainty: TimeInterval = 30, detail: String? = nil
        ) -> Play {
            Play(
                id: UUID(), track: Track(id: title, title: title, artist: artist, duration: 240),
                detectedAt: now, startedAt: now.addingTimeInterval(-minutesAgo * 60),
                uncertainty: uncertainty, status: status, detail: detail
            )
        }

        var state = ScrobblerState()
        state.lastSnapshotAt = now
        state.plays = [
            play("Hoppípolla", "Sigur Rós", minutesAgo: 1, .pending),
            play("Weird Fishes / Arpeggi", "Radiohead", minutesAgo: 6, .submitted),
            play("Says", "Nils Frahm", minutesAgo: 14, .submitted),
            play("Midnight City", "M83", minutesAgo: 200, .submitted, uncertainty: 5400, detail: "Appeared late in Apple Music's history"),
            play("An Ending (Ascent)", "Brian Eno", minutesAgo: 320, .submitted, uncertainty: 10_800),
            play("Teardrop", "Massive Attack", minutesAgo: 324, .submitted, uncertainty: 10_800),
            play("Intro", "The xx", minutesAgo: 600, .skipped, detail: "Scrobbling was paused"),
            play("Podcast Theme", "Unknown Artist", minutesAgo: 700, .ignored, detail: "Last.fm ignores this artist"),
            play("Svefn-g-englar", "Sigur Rós", minutesAgo: 22_000, .failed, detail: "Older than Last.fm's two-week limit"),
        ]
        state.gaps = [
            HistoryGap(
                id: UUID(), kind: .lostPlays,
                from: now.addingTimeInterval(-3 * 86_400), to: now.addingTimeInterval(-86_400)
            ),
        ]
        return state
    }
}
