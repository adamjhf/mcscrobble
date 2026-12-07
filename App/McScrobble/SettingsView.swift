import ScrobbleCore
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @State private var apiKey = ""
    @State private var sharedSecret = ""

    var body: some View {
        Form {
            Section("Apple Music") {
                LabeledContent("Listening history") {
                    if model.needsAppleMusicAccess {
                        Button("Allow Access…") { model.requestAppleMusicAccess() }
                    } else {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }

            Section {
                TextField("API key", text: $apiKey, prompt: Text("Required"))
                SecureField("Shared secret", text: $sharedSecret, prompt: Text("Required"))
                LabeledContent("Account") {
                    HStack {
                        accountStatus
                        accountButton
                    }
                }
            } header: {
                Text("Last.fm")
            } footer: {
                Text("The key, secret and session are stored in your keychain. To test without touching your real profile, sign in with a separate Last.fm account, or turn on Dry Run.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Toggle("Dry run", isOn: Binding(get: { model.state.settings.isDryRun }, set: model.setDryRun))
                Text("Detect plays and show what would be scrobbled, but send nothing to Last.fm. Plays detected during a dry run are never sent later.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle(
                    "Hold plays with uncertain times for review",
                    isOn: Binding(get: { model.state.settings.holdsUncertainPlays }, set: model.setHoldsUncertainPlays)
                )
                Text("Plays found after McScrobble was not running have estimated times. When off, they are scrobbled with the estimate and marked ≈.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Open at login", isOn: Binding(get: { model.launchesAtLogin }, set: model.setLaunchesAtLogin))
            } header: {
                Text("Scrobbling")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            apiKey = model.lastFMCredentials?.apiKey ?? ""
            sharedSecret = model.lastFMCredentials?.sharedSecret ?? ""
        }
    }

    private var credentialsChanged: Bool {
        apiKey != (model.lastFMCredentials?.apiKey ?? "") || sharedSecret != (model.lastFMCredentials?.sharedSecret ?? "")
    }

    @ViewBuilder private var accountStatus: some View {
        switch model.lastFM {
        case .missingAPIKey: Text("Enter your API key and secret").foregroundStyle(.secondary)
        case .signedOut: Text("Not signed in").foregroundStyle(.secondary)
        case .waitingForApproval: Text("Approve McScrobble in your browser…").foregroundStyle(.secondary)
        case .signedIn(let username): Label(username, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }

    @ViewBuilder private var accountButton: some View {
        if credentialsChanged {
            Button("Save") { model.saveLastFMCredentials(apiKey: apiKey, sharedSecret: sharedSecret) }
                .disabled(apiKey.isEmpty || sharedSecret.isEmpty)
        } else {
            switch model.lastFM {
            case .missingAPIKey: EmptyView()
            case .signedOut: Button("Sign In…") { model.signInToLastFM() }
            case .waitingForApproval: Button("Cancel") { model.signOutOfLastFM() }
            case .signedIn: Button("Sign Out") { model.signOutOfLastFM() }
            }
        }
    }
}
