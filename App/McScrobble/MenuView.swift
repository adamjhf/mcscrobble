import ScrobbleCore
import SwiftUI

/// The window under the menu bar icon.
struct MenuView: View {
    let model: AppModel

    private var waiting: Int { model.state.plays(with: .pending).count }
    private var recent: [Play] {
        Array(model.state.plays.lazy.filter { $0.status != .baseline }.prefix(10))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 340)
    }

    /// The menu bar window takes its height from its content, which a scroll view does not
    /// have, so the lists are capped instead of scrolled.
    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            notices
            recentSection
        }
        .padding(12)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle).font(.headline)
                Text(statusDetail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.setPaused(!model.state.isPaused)
            } label: {
                Image(systemName: model.state.isPaused ? "play.fill" : "pause.fill")
            }
            .help(model.state.isPaused ? "Resume scrobbling" : "Pause scrobbling")
            Button {
                model.sync()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Sync now")
            .disabled(model.isSyncing || model.needsAppleMusicAccess)
        }
        .buttonStyle(.borderless)
        .padding(12)
    }

    private var statusTitle: String {
        if model.needsAppleMusicAccess || model.needsLastFMSignIn { return "Setup needed" }
        if model.state.isPaused { return "Paused" }
        if model.historyError != nil { return "Can't read Apple Music" }
        if model.submitError != nil { return "Can't reach Last.fm" }
        return "Scrobbling"
    }

    private var statusDetail: String {
        var parts: [String] = []
        if case .signedIn(let username) = model.lastFM { parts.append(username) }
        if waiting > 0 { parts.append("\(waiting) waiting") }
        if model.isSyncing {
            parts.append("syncing…")
        } else if let checked = model.lastChecked {
            parts.append("checked \(checked.formatted(date: .omitted, time: .shortened))")
        }
        return parts.isEmpty ? "Not checked yet" : parts.joined(separator: " · ")
    }

    // MARK: Notices

    @ViewBuilder private var notices: some View {
        if model.needsAppleMusicAccess {
            Notice(symbol: "music.note", tint: .orange, text: "McScrobble needs access to your Apple Music listening history.") {
                Button("Allow Access") { model.requestAppleMusicAccess() }
            }
        }
        if model.needsLastFMSignIn {
            Notice(symbol: "person.crop.circle.badge.exclamationmark", tint: .orange, text: lastFMNotice) {
                SettingsButton(title: "Open Settings")
            }
        }
        if model.state.offersEarlierPlays {
            EarlierPlaysOffer(model: model)
        }
        if let error = model.historyError {
            Notice(symbol: "exclamationmark.triangle", tint: .red, text: "Apple Music: \(error)")
        }
        if let error = model.submitError {
            Notice(symbol: "exclamationmark.triangle", tint: .red, text: "\(error). Plays are kept and sent later.")
        }
        if let error = model.storageError {
            Notice(symbol: "externaldrive.badge.exclamationmark", tint: .red, text: error)
        }
        if !model.state.gaps.isEmpty {
            Notice(symbol: "calendar.badge.exclamationmark", tint: .orange, text: gapText) {
                Button("Dismiss") { model.dismissGaps() }
            }
        }
    }

    private var lastFMNotice: String {
        switch model.lastFM {
        case .missingAPIKey: "Add your Last.fm API key to start scrobbling."
        case .waitingForApproval: "Waiting for you to approve McScrobble on last.fm."
        default: "Sign in to Last.fm to start scrobbling. Plays are kept until you do."
        }
    }

    private var gapText: String {
        guard let gap = model.state.gaps.first else { return "" }
        let from = gap.from.formatted(date: .abbreviated, time: .shortened)
        let to = gap.to.formatted(date: .abbreviated, time: .shortened)
        var text = "Plays between \(from) and \(to) may be missing: Apple Music's history no longer reached back to the last play McScrobble knew."
        if model.state.gaps.count > 1 { text += " \(model.state.gaps.count - 1) earlier gaps are not shown." }
        return text
    }

    // MARK: Sections

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Recent")
            if recent.isEmpty {
                Text("Plays appear here about a minute after they start on any of your devices.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(recent) { play in
                PlayRow(play: play)
            }
        }
    }

    private var footer: some View {
        HStack {
            SettingsButton(title: "Settings…")
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct SectionTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }
}

/// Opens the settings window and brings it in front, which a menu bar app does not do itself.
private struct SettingsButton: View {
    let title: String

    var body: some View {
        SettingsLink { Text(title) }
            .simultaneousGesture(TapGesture().onEnded { NSApp.activate() })
    }
}

/// Shown after the first run until answered. Apple Music's history already listed earlier
/// plays then, without times.
private struct EarlierPlaysOffer: View {
    let model: AppModel
    @State private var since = Date().addingTimeInterval(-86_400)

    var body: some View {
        Notice(
            symbol: "clock.arrow.circlepath", tint: .accentColor,
            text: "McScrobble scrobbles what you play from now on. You can also scrobble earlier plays. Apple Music does not record when they were played, so their times are estimated from track lengths."
        ) {
            DatePicker("Since", selection: $since, in: Date().addingTimeInterval(-13 * 86_400)...Date())
                .datePickerStyle(.stepperField)
            HStack {
                Button("Scrobble Earlier Plays") { model.scrobbleEarlierPlays(since: since) }
                Button("Dismiss") { model.scrobbleEarlierPlays(since: nil) }
            }
        }
        .disabled(model.isSyncing)
    }
}

private struct Notice<Actions: View>: View {
    let symbol: String
    let tint: Color
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                actions.controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension Notice where Actions == EmptyView {
    init(symbol: String, tint: Color, text: String) {
        self.init(symbol: symbol, tint: tint, text: text) { EmptyView() }
    }
}

private struct PlayRow: View {
    let play: Play

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 18)
                .help(statusText)
            VStack(alignment: .leading, spacing: 1) {
                Text(play.track.title).lineLimit(1)
                Text(play.detail.map { "\(play.track.artist) · \($0)" } ?? play.track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Text(time)
                .monospacedDigit()
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(play.track.title), \(play.track.artist), \(statusText), \(time)")
    }

    private var time: String {
        if Calendar.current.isDateInToday(play.startedAt) {
            play.startedAt.formatted(date: .omitted, time: .shortened)
        } else if play.startedAt.timeIntervalSinceNow > -6 * 86_400 {
            play.startedAt.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        } else {
            play.startedAt.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    private var symbol: String {
        switch play.status {
        case .submitted: "checkmark.circle.fill"
        case .pending: "clock"
        case .ignored: "nosign"
        case .failed: "xmark.circle.fill"
        case .skipped, .baseline: "minus.circle"
        }
    }

    private var tint: Color {
        switch play.status {
        case .submitted: .green
        case .failed: .red
        default: .secondary
        }
    }

    private var statusText: String {
        switch play.status {
        case .submitted: "Scrobbled"
        case .pending: "Waiting to be sent"
        case .ignored: "Ignored by Last.fm"
        case .failed: "Failed"
        case .skipped, .baseline: "Not scrobbled"
        }
    }
}
