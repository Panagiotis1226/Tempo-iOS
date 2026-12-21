# Agent guidelines for Tempo for iOS

This file is for coding agents and for people who want the short version of how
this repository works. It is the single source of truth; `CLAUDE.md` imports it.

## Contents

- [STOP and ask the user before](#stop-and-ask-the-user-before)
- [Quick reference](#quick-reference)
- [Structure](#structure)
- [Principles](#principles)
- [Comments](#comments)
- [Testing](#testing)
- [Pitfalls](#pitfalls)
- [Commits, PRs, releases](#commits-prs-releases)
- [After you push: CI](#after-you-push-ci)

## STOP and ask the user before

- **Opening a pull request.** Ask first; small agreed work may go straight to a
  branch. Never open one on your own initiative.
- **Adding, removing or bumping a dependency.** The app has exactly one, VLCKit,
  pinned to an exact version in `project.yml`. A new VLCKit build changes what
  streams play, so it is a decision, not housekeeping.
- **Changing the stored data.** The catalogue schema in `Db.swift`, the settings
  keys in `Repo.swift` and the Keychain entry hold users' favourites, resume
  positions and sign-ins. A change needs a migration and a test that opens data
  written by the version before.
- **Narrowing or removing the App Transport Security exception** in
  `App/Info.plist`. Plain http providers are the normal case for this app; see
  [Pitfalls](#pitfalls).
- **Committing anything that signs or identifies**: certificates, provisioning
  profiles, App Store Connect keys, a real provider address, username or
  password, or a captured playlist. Tests use `Tools/mock_panel.py` only.
- **Adding something heavy**: storing the whole guide, background downloads,
  analytics, accounts of our own. The app holds lists and small pictures and
  nothing else.
- **Force-pushing `main`**, force-pushing a branch under review, amending pushed
  commits, or changing a workflow to make a check pass.

## Quick reference

```bash
# Core: builds and tests on Linux and macOS, no Xcode needed
swift test --package-path TempoCore

# Core tests against a real HTTP server
python3 Tools/mock_panel.py --port 8097 &
TEMPO_TEST_PANEL=127.0.0.1:8097 swift test --package-path TempoCore

# App (macOS with Xcode): the project is generated, never committed
brew install xcodegen
xcodegen generate
open Tempo.xcodeproj

# UI tests expect the mock panel on port 8080
python3 Tools/mock_panel.py &
xcodebuild test -project Tempo.xcodeproj -scheme Tempo \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

Sign in to the mock panel with server `127.0.0.1:8080`, user `demo`, password
`demo`. It serves 60 channels, 40 movies and 12 series with a guide, catch-up on
channel 1, and a few channels that only play as HLS.

## Structure

```text
TempoCore/         Swift package, Foundation and SQLite only. Everything that
                   can be tested without a screen lives here.
  Sources/TempoCore
    XtreamApi      requests to the provider, stream addresses
    JSON           streaming reader for lists too big to hold in memory
    Db             the catalogue: items, categories, favourites, progress
    Repo           users, settings, refresh, guide, continue watching
    Playlist       what the player is working through; last channel
    FreezeWatch    notices a picture that stopped under playing sound
    QuietWatch     notices a channel that stopped sending
  Tests            FakePanel is an in-memory provider with fault switches
App/               the SwiftUI app
  AppModel         shared state; republishes Repo changes to the screens
  Player/          PlayerEngine wraps VLCKit; PlayerModel decides what to
                   open, retry and resume; PlayerScreen draws; ChannelPreview
                   is the small picture in a Live TV list
  Views/           one file per screen
UITests/           drives the app against the mock panel on a simulator
Tools/             mock_panel.py and the two clips it serves
project.yml        XcodeGen spec; the only place build settings live
```

## Principles

- **Logic goes in TempoCore.** If it can be decided without a view, it is
  decided there and tested there. Screens read state and call methods.
- **Nothing blocks the main thread.** Database reads for a screen run in a
  detached task; a list of 50,000 channels must open at once and scroll.
- **Lists are paged or lazy.** Never build views for a whole category.
- **The provider is untrusted and often broken.** Replies arrive truncated, as
  HTML, with numbers as strings, with fields missing. Parse leniently, fail with
  words a viewer can act on, and keep the list from before when a refresh fails.
- **Words on screen are plain.** Say what happened and what to do. No error
  codes, no jargon.
- **This is an original app.** Do not copy another player's layout, artwork,
  wording or code.

## Comments

Explain why, not what. A comment earns its place when it records a provider
quirk, a platform trap or a decision that looks wrong without context. Keep
lines under about 90 characters. Never mention a task, a pull request or the
conversation that led to the code.

## Testing

- A change in TempoCore comes with a test in `TempoCore/Tests`. Use `FakePanel`
  and its switches (`failing`, `blank`, `cut`, `unreachable`) rather than
  sleeping or hitting the network.
- Tests must pass on Linux: no Apple-only API in TempoCore without a
  `#if canImport` guard.
- A change to a screen is checked by the UI tests in CI, which save screenshots
  as artifacts. Look at them; a green run with a broken layout is not done.
- Only the parts that changed need retesting by hand.
- Say plainly what was not checked. Nothing here runs on a real iPhone in CI.

## Pitfalls

- **http must keep working.** Providers give out `http://host:port` addresses.
  `NSAllowsArbitraryLoads` in `App/Info.plist` is what lets `URLSession` fetch
  lists and pictures from them; VLC does its own networking for streams. Listing
  exception domains is not an option because the host is typed by the user.
- **`Category` is ambiguous in the app target.** The Objective-C runtime exports
  a type of that name; write `TempoCore.Category`.
- **VLCKit reports the old stream stopping after a new one was asked for.**
  `PlayerEngine` ignores events until the new stream says it is opening. Keep
  that gate when touching `open` or `stop`.
- **VLCKit does not keep a stream's media alive for its own events.** An event
  about the stream being left can arrive after the player has let go of its
  media, and the app is gone. `PlayerEngine.outlive` holds the old media for a
  while; keep that call wherever the media is replaced or the player shut down.
- **HLS arrives a piece at a time.** Nothing is received between pieces while
  the picture carries on, so "no data for a while" is not a lost channel.
  `QuietWatch` also wants the playback clock to stand still.
- **A live stream that "ends" has dropped.** `PlayerModel` retries it, switching
  between MPEG-TS and HLS; do not treat it as finished.
- **Every push goes through `Navigator`.** The stack is driven by one list of
  `Route` values. A screen pushed with `navigationDestination(isPresented:)`
  is not in that list, and the next value pushed after it bounces straight
  back. Use `NavigationLink(value:)` or `nav.open(_:)`.
- **Playback starts from a screen, not a sheet.** The player is a full-screen
  cover on the root view; presenting it while a sheet is up fails silently.
- **The simulator build must stay ad-hoc signed.** The Keychain refuses unsigned
  apps there. Only the device build for the IPA passes `CODE_SIGNING_ALLOWED=NO`.
- **The project file is generated.** Change `project.yml`, never an
  `.xcodeproj`.

## Commits, PRs, releases

- **Commit subjects and PR titles start with a bracketed tag**: `[core]`,
  `[app]`, `[player]`, `[ci]`, `[docs]`, `[tools]`, or several comma-separated
  in one pair of brackets.

  ```text
  [player] Reopen a live stream that stops sending
  [core,app] Remember the sort order per section
  ```

- **Body: why before what.** Lead with the problem and the reason for this
  approach. No list of files changed, no walkthrough of the diff.
- **Use the PR template** and keep the description short: a few paragraphs,
  well under 1000 words. Reviewers read the diff; the description is for what
  the diff cannot say.
- **No `Co-Authored-By` or tool-attribution trailers**, in commits or in PR
  descriptions. Whoever opens the PR is its author and answers for every line.
- **Review fixes are new commits.** Do not rewrite a branch someone is reading.
- **One PR, one purpose**, and keep it small.
- **Releases.** CI attaches an unsigned `.ipa` to every run on `main`. There is
  no TestFlight or App Store upload; that needs a paid developer account and
  signing secrets, and is the owner's decision.

## After you push: CI

Pushing is not the end of the task. Watch the run and drive it to green.

```bash
gh run list --limit 5
gh run view <run-id> --log-failed
```

- **Core (Linux)** runs the package tests, including against the mock panel.
- **App (simulator)** generates the project, builds, and runs the UI tests.
  Compile errors appear as annotations on the run; screenshots and the full
  log are in the `ui-test-results` artifact, with the player's own log
  (`app.log`), the mock panel's requests and any crash report. A test that
  "lost the app" is a crash: read the report before anything else.
- **IPA (unsigned)** builds for a device without signing and uploads
  `Tempo-unsigned.ipa`.

Never report a change as finished while a check is pending or red. If a check
fails for a reason you cannot explain, say so rather than re-running it until
it passes.
