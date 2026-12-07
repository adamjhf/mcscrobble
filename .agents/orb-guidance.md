# McScrobble in Amp orbs

- Work in the orb by default. Everything in ScrobbleCore builds and tests here
  (`nix develop -c swift test`), so most changes need no Mac.
- When a task needs macOS (Xcode builds, running the app, screenshots, signing, MusicKit), use
  one of Adam's Mac runners. Never start a Mac satellite (`mac_sidecar`), even though the tool
  is offered and even if a brief suggests one.
- To use a runner: find it with `list_runners` (currently `mini-amp-app`), then create a thread
  on it with `working_directory` set to this repository's checkout on that Mac. A runner only
  accepts directories it lists; if it lists no McScrobble checkout, ask Adam to clone the
  repository there instead of working from another project's directory.
- A runner thread does not see the orb's files. Push the work first, or have the runner thread
  fetch it with `download_thread_changes`, and say in the brief which one applies.
- The repository is https://github.com/adamjhf/mcscrobble, cloned on `mini-amp-app` at
  `/Users/adam/Projects/mcscrobble`.
- Window screenshots on the runner need its screen unlocked; when it is locked the menu bar
  window cannot be opened or captured.
- The runner is Adam's own Mac. Run the app there only with `MCSCROBBLE_DEMO` unless he asks
  otherwise, capture only the app's own windows, and leave his Keychain and accounts alone.
