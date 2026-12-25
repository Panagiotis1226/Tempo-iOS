# Agent guidelines for Tempo for iPhone, iPad and Mac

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
  `App/Info.plist` or `Mac/Info.plist`. Plain http providers are the normal case for this app; see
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

# The Mac app and its UI tests; these sign in to tv.tempo.test:8080, which CI
# points at the mock panel in /etc/hosts
xcodebuild test -project Tempo.xcodeproj -scheme TempoMac \
  -destination 'platform=macOS'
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
    Updates        which build is newer, from GitHub's releases and CI runs
    FreezeWatch    notices a picture that stopped under playing sound
    QuietWatch     notices a channel that stopped sending
  Tests            FakePanel is an in-memory provider with fault switches
App/               the SwiftUI app, built for iOS and for macOS from one source
  AppModel         shared state; republishes Repo changes to the screens
  Platform         what the iPhone and the Mac do differently, in one place
  Player/          PlayerEngine wraps VLCKit; PlayerModel decides what to
                   open, retry and resume; PlayerScreen draws; ChannelPreview
                   is the small picture in a Live TV list
  Views/           one file per screen
Mac/               the Mac app's Info.plist and icon, and the updater, which only
                   the Mac app has: Updater asks, downloads and replaces
UITests/           drives the app against the mock panel on a simulator
MacUITests/        the same for the Mac app, with a pointer and a keyboard
Tools/             mock_panel.py and the two clips it serves; ci/ for the workflow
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
- **One app, two systems.** A screen is written once. What differs between iOS
  and macOS goes behind a name in `App/Platform.swift`; `#if os(macOS)` in a
  screen is for the rare thing that has no counterpart, such as the keyboard in
  the player.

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
- A change to anything in `App/` is a change to both apps. Look at the Mac
  screenshots as well as the phone's.
- Say plainly what was not checked. Nothing here runs on a real iPhone in CI,
  and the Mac tests run on a virtual Mac with a small screen.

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
  cover on the root view; presenting it while a sheet is up fails silently. On
  the Mac, which has no such cover, it is laid over the window's content.
- **VLCKit has other defaults on the Mac.** It forces one way of drawing, pauses
  at the end of a movie and puts up its own windows. `PlayerEngine` hands it the
  iOS settings through the `VLCParams` default before the library is first used;
  keep that ahead of anything that touches `VLCLibrary`.
- **A Mac launch argument without a value is a document to open.** AppKit then
  starts the app without its window. Pass `-name value` pairs only.
- **A Mac build is known by the number of the CI run that made it.** CI passes
  it as `TEMPO_BUILD`, the app reads it from `TempoBuild` in its Info.plist, and
  the zip is named `Tempo-mac-<number>.zip`, which is how the updater tells
  which build a release holds. A build made by hand has no number and checks
  for nothing. Do not rename the file or number builds any other way.
- **The updater asks GitHub and nobody else.** Only a debug build can be
  pointed somewhere else, with `-updateFeed`, which is how the UI test gives it
  an update to install. Keep that behind `#if DEBUG`.
- **A Mac app with a sheet up does not quit.** `NSApp.terminate` returns having
  done nothing. The updater takes its sheet down before it quits to be replaced.
- **Ids in a `List` are per list, not per section, on the Mac.** Two `ForEach`
  in one list that both number their rows from 0 draw the first one's rows
  twice.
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
- **Releases.** CI attaches an unsigned `.ipa` and an unsigned Mac app to every
  run on `main`. There is no TestFlight, App Store or notarized build; those
  need a paid developer account and signing secrets, and are the owner's
  decision. So is publishing a GitHub release, which Mac apps in use then
  install by themselves: the owner runs the **Release** workflow from the
  Actions page. Never start that workflow, and never create, edit or delete a
  release yourself. `Tools/ci/release.sh --dry-run` finds, fetches and checks a
  build without publishing anything, which is how a change to it is tried.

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
- **Mac (UI tests)** builds the Mac app and drives it with a pointer and a
  keyboard. The `mac-ui-test-results` artifact holds the screenshots, the
  app's whole log (`app.log`) and VLC's own (`vlc/`), which says how the
  picture was drawn. The last test has the app update itself for real:
  `Tools/ci/update_fixture.sh` makes an older copy of the app and a folder that
  answers as GitHub would about a release (`feed.log` lists what was asked).
- **Mac app (unsigned)** builds for Apple silicon and Intel under the run's
  number, signs the app to run locally and uploads `Tempo-mac-unsigned`.

**Release** is a second workflow and no check: it runs only when the owner
starts it, and publishes a build that CI already passed.

Never report a change as finished while a check is pending or red. If a check
fails for a reason you cannot explain, say so rather than re-running it until
it passes.
