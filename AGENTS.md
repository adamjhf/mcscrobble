# McScrobble

Apple Music scrobbler for Last.fm: a macOS menu bar app. See README.md for the design and its limits.

## Layout

- `Package.swift`, `Sources/ScrobbleCore`, `Tests/ScrobbleCoreTests`: all logic (history
  reconciliation, timestamp estimation, state, Last.fm client, sync engine). Foundation only, so
  it builds and tests on Linux and macOS. Put logic here, not in the app.
- `App/`: the Xcode project and the SwiftUI app (MusicKit, Keychain, login item, UI). macOS only.
  `App/McScrobble` is a file-system synchronized group: new files there need no project edit.
- `flake.nix`: the dev environment. Linux gets Swift from nixpkgs; macOS keeps the system Xcode
  (pinned in `.xcode-version`), because Apple's SDKs only ship with Xcode.

## Commands

Linux orb, or any machine with Nix:

```sh
nix develop -c swift test          # ScrobbleCore tests
nix flake check                    # the same tests in the Nix sandbox
```

macOS:

```sh
swift test
xcodebuild -project App/McScrobble.xcodeproj -scheme McScrobble -configuration Debug \
  -derivedDataPath /tmp/mcscrobble-dd CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual build
```

That ad-hoc build runs the UI but cannot reach Apple Music: MusicKit only issues tokens to an
app signed by the team that owns the App ID. For a real build, copy
`App/Config/Local.xcconfig.example` to `Local.xcconfig` (untracked) and build without the two
`CODE_SIGN_*` overrides.

`MCSCROBBLE_DEMO=1` starts the app with sample data and no network or keychain access;
`MCSCROBBLE_DEMO=setup` shows the state before setup and `MCSCROBBLE_DEMO=start` the offer to
scrobble earlier plays. Use these for UI work and screenshots.

## Rules

- No secrets in the repository. The Last.fm key, secret and session live in the Keychain; team
  and bundle ID live in the untracked `Local.xcconfig`.
- Never run tests or the app against a real Last.fm account. Use the test account.
- Only the Last.fm methods `track.scrobble`, `track.updateNowPlaying`, `auth.getToken` and
  `auth.getSession` are free for existing API keys since December 2026. Do not call others.
- Tests use Swift Testing and check behavior through `ScrobblerState` and `ScrobbleEngine` with
  the fakes in `Tests/ScrobbleCoreTests/Support.swift`.
