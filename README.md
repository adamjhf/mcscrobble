# McScrobble

A macOS menu bar app that scrobbles Apple Music plays from all your devices to Last.fm.

It polls your account's recently played tracks every minute, works out which entries are new,
estimates when they were played, and sends them to Last.fm. It runs on one always-on Mac and
needs no server.

## What Apple Music allows

These limits come from Apple's API, not from this app:

- **No play times.** `GET /v1/me/recent/played/tracks` lists tracks, newest first, without
  timestamps. Every scrobble time is an estimate. While the app runs, the estimate is within
  about half a poll interval. After downtime it can be off by up to half the downtime.
- **Repeats are partly invisible.** By current reports Apple lists a track once and moves it to
  the top when replayed. Replaying a track after others is detected. Looping the newest track
  is not, unless Apple lists it twice.
- **Skipped tracks look like plays.** Apple does not say how long a track played.
- **History is short.** 30 tracks per page and, by reports, 150 to 200 in total. If more than
  that is played while the app is down, the plays in between are gone; the app says so.
- **The list is unreliable.** In August and September 2026 library songs vanished from it and
  came back. The app requests `types=songs,library-songs`, never treats a vanished entry as
  new when it returns, and scrobbles an entry that surfaces below known plays once, with a
  time estimated from its neighbours.
- **No richer native source.** `MusicRecentlyPlayedRequest` uses the same backend. Library
  `lastPlayedDate` covers library tracks only and syncs between devices in batches hours or
  days late, so it is not used. Local player notifications cover only this Mac.

## Design

- **MusicKit tokens.** `MusicDataRequest` attaches and renews the developer and user tokens, so
  there is nothing to re-authenticate. This needs an App ID with the MusicKit app service and
  an app signed by your team.
- **Detection by position.** Every detected play is stored, newest first. A new snapshot is
  aligned against that list; what sits above the known plays is new.
- **First run starts from now.** Only plays made after setup are scrobbled. The menu then
  offers, once, to also scrobble the plays the history already listed, back to a time you
  choose. Their times are estimated by taking them as played back to back until setup, so
  they are only right for an unbroken listening session.
- **No duplicates.** A play is saved before it is sent and keeps its timestamp across retries
  and restarts. Last.fm does not reliably deduplicate, so the app does.
- **Outages.** Apple down: nothing is lost, the next poll covers a longer window. Last.fm down:
  plays queue and go out in order with backoff. Plays older than two weeks fail, as Last.fm
  refuses them.
- **Last.fm policy (December 2026).** Only `track.scrobble`, `auth.getToken` and
  `auth.getSession` are called; these stay free for existing API keys. Creating a new key needs
  Last.fm Pro once.
- **Safe testing.** Sign in with a separate Last.fm account.
- **State.** One JSON file in `~/Library/Application Support/McScrobble`. Secrets are in the
  Keychain.

## Setup

1. In the Apple Developer portal, register an explicit App ID with the **MusicKit** app service.
2. Copy `App/Config/Local.xcconfig.example` to `App/Config/Local.xcconfig` and set your team
   and that bundle ID.
3. Build and run the `McScrobble` scheme in `App/McScrobble.xcodeproj`.
4. Allow Apple Music access, enter your Last.fm API key and secret in Settings, and sign in.

## Development

See [AGENTS.md](AGENTS.md). The logic is the `ScrobbleCore` package, tested on Linux and macOS:

```sh
nix develop -c swift test
```
