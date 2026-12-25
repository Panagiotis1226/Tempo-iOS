# Tempo for iPhone, iPad and Mac

An IPTV player for iPhone, iPad and Mac. Sign in with the Xtream Codes details
from your provider (server address, username, password) and watch live TV,
movies and series. It is the Apple edition of
[Tempo Player](https://github.com/Panagiotis1226/Tempo) for Android TV and Fire
TV, with the same library engine and nearly the same features. The Mac app is
the same app built for macOS 13 and later, Apple silicon and Intel, not the
iPad app in a window. Multi-screen and picture enhancement are on Android only
so far, and the app cannot update itself.

Tempo comes with no channels or content of its own.

## What it does

**Library**
- Several users, each with its own lists, favourites, resume positions and locks.
  Switch, add, edit (new address or password without losing anything) or remove.
- Live TV, Movies and Series by category, with counts, favourites and recently
  watched. Lists of tens of thousands of channels open at once.
- Search inside a section or across everything.
- Sort by provider order, A to Z, Z to A or newest first.
- Refresh one section or all of them; automatic refresh of lists older than a
  time you choose. A failed refresh keeps the list from before and says why.
- Hide categories you never use. Lock categories behind a PIN.
- Select several channels or titles (the tick button at the top of a list, or
  touch and hold one) and add them to favourites, or remove them, in one go.
- Continue watching on the Home screen: movies part-way through, series at the
  episode you were on, channels watched lately. Remove any of them.

**Player**
- Channel preview: tapping a channel in a Live TV list plays it in a small
  picture, above the list on a phone held upright and beside it on an iPad or a
  phone on its side. Tap the picture, or the channel again, for full screen. Only
  one stream is ever open, and Settings can turn the preview off.
- Plays what providers actually send: MPEG-TS, HLS, MKV, MP4, AVI.
- Changes channel with a swipe; channel list over the picture with every
  category; go to a channel by number; back to the last channel.
- Banner with the programme on now and the five that follow.
- Falls back between MPEG-TS and HLS by itself, reconnects a channel that drops,
  and reopens a stream whose picture froze under playing sound.
- Sound track, subtitles, picture size (fit, stretch, zoom) and hardware or
  software decoding while watching, plus stream details.
- Movies and episodes resume where they were left. Next and previous episode
  buttons; the next episode can start by itself.
- Guide per channel, and catch-up for channels whose provider keeps recordings.
- Can hand any stream to the VLC app instead.

**Settings**
- In short sections (Library, Playback, Guide, Connection, Parental control,
  Storage, Account, About), each a page of its own.
- Stream format, buffer size, decoder, picture size, audio and subtitle language.
- 12 or 24-hour clock and a guide time shift.
- User-Agent sent to the provider.
- Picture cache: clear it, or have it cleared after a number of days or past a size.

## Plain http providers

Most providers hand out `http://` addresses, and iOS blocks plain http unless an
app says otherwise. Tempo sets `NSAllowsArbitraryLoads` in its `Info.plist`, so
lists and pictures load from any address you type; streams go through VLC's own
networking. Exception lists per domain cannot work here because the domain is
whatever your provider gave you. If you leave the scheme off an address,
`http://` is assumed.

## Trying it on a Mac

Every run of CI on `main` builds the Mac app. It is not signed by a developer
account, so macOS asks before opening it the first time; after that it opens
like any other app and does not expire.

1. Open the latest green run under **Actions → CI** and download the
   `Tempo-mac-unsigned` artifact (you need to be signed in to GitHub). Unzip it,
   then unzip the `Tempo-mac-<number>.zip` inside it, and move **Tempo** to
   Applications.
2. Open it. macOS says it cannot check the app; close that message.
3. Go to **System Settings → Privacy & Security**, scroll down to the line about
   Tempo and press **Open Anyway**, then confirm.

A newer build is a different app as far as the Keychain is concerned, so after
replacing or updating the app macOS may ask for your login password before
Tempo can read the sign-in it saved; choose *Always Allow*.

### Updates on the Mac

Every build CI makes carries the number of the run that made it, shown in
**Settings → About**. The app looks for a higher number when it opens, and when
you press **Check for updates** there.

- **A release with the Mac app in it:** Tempo offers it, downloads it, puts it in
  its own place and opens again. macOS does not ask about the new version the
  way it did about the first one.
- **No release yet, only a newer build on CI:** Tempo says so and opens the
  run's page, where you download and replace the app as above. Once there are
  releases, builds in between are mentioned only when you ask.

To publish a release, open **Actions → Release → Run workflow** and press the
green button. It takes the newest build that passed CI, checks it, and
publishes it as `build-<number>` with the Mac app and the iPhone `.ipa`
attached; Mac apps on an older build offer it the next time they open. The
form has three things you can leave alone or fill in:

- **Build:** the number of another green CI run, to release that one instead.
- **Notes:** what people read in the app when the update is offered. Left
  empty, the changes since the last release are listed.
- **Draft:** makes the release without publishing it, so that you can look at
  it on the Releases page first. Nobody is offered a draft.

Nothing is built again for a release: the files are the ones CI tested. By
hand it is the same thing: attach a run's `Tempo-mac-<number>.zip`, not
renamed, to a new release. The number in the file's name is how the app knows
which build a release holds.

The app has no developer's signature, so an update is trusted for where it
comes from: the release is read from GitHub over https, the file is fetched
from github.com only, and it must match the checksum GitHub gives for it, hold
this app under the number the release names, and be intact. A copy built on
your own Mac has no number and looks for no updates.

To build it yourself, generate the project as below and run the **TempoMac**
scheme with *My Mac* as the destination. No Apple ID is needed.

In the player: space pauses, the up and down arrows change channel, left opens
the channel list, left and right move through a movie, F or a double-click
fills the screen, and Escape leaves.

## Trying it on an iPhone or iPad

There is no App Store or TestFlight build; both need a paid Apple Developer
account. There are three ways to run the app, easiest first.

### In the simulator (a Mac with Xcode 16 or later, nothing else)

```bash
brew install xcodegen
xcodegen generate
open Tempo.xcodeproj
```

Choose an iPhone simulator at the top of the window and press Run. No Apple ID
and no phone are needed, and http providers work there as they do on a phone.
The first build downloads VLCKit, which is large.

### On your iPhone from Xcode (a free Apple ID)

1. Plug the phone in. In Xcode, select the **Tempo** target, open
   **Signing & Capabilities**, tick *Automatically manage signing* and pick
   your Apple ID as the team (add it under Xcode → Settings → Accounts first).
   If Xcode says the bundle identifier is not available, change it to anything
   of your own, such as `com.yourname.tempo`.
2. On the phone, turn on **Settings → Privacy & Security → Developer Mode**
   (iOS 16 and later; the phone restarts).
3. Choose the phone at the top of the Xcode window and press Run.
4. The first time, iOS refuses to open the app until you trust yourself:
   **Settings → General → VPN & Device Management →** your Apple ID **→ Trust**.

The project file is generated, so the team has to be picked again after
`xcodegen generate`.

### On your iPhone without building (the `.ipa` from CI)

1. Open the latest green run under **Actions → CI**, download the
   `Tempo-unsigned-ipa` artifact (you need to be signed in to GitHub) and unzip
   it to get `Tempo-unsigned.ipa`.
2. Turn on Developer Mode on the phone as above.
3. Install [Sideloadly](https://sideloadly.io) on a Mac or PC, plug the phone in,
   drop the `.ipa` on its window, enter your Apple ID and press Start.
   [AltStore](https://altstore.io) does the same job.
4. Trust your Apple ID on the phone as above, then open Tempo.

Either way on a phone, a free Apple ID signs the app for 7 days. After that it
stops opening until it is installed again the same way; nothing in it is lost.
A paid developer account makes that a year.

### Without a provider

`Tools/mock_panel.py` is a pretend provider with 60 channels, 40 movies and 12
series. For the simulator:

```bash
python3 Tools/mock_panel.py
```

Sign in with server `127.0.0.1:8080`, user `demo`, password `demo`. For a phone
on the same Wi-Fi as the Mac, let it answer other devices and use the Mac's
address instead (System Settings → Wi-Fi → Details shows it):

```bash
python3 Tools/mock_panel.py --host 0.0.0.0
```

iOS asks once whether Tempo may find devices on your local network; allow it.

### The library engine

It is a Swift package that also builds on Linux:

```bash
swift test --package-path TempoCore
```

## Differences from the Android app

- No in-app updater on iOS, which does not let an app install a new version of
  itself. The Mac app updates itself from this repository's releases.
- No Exit button. iOS apps are closed from the app switcher, the Mac app by
  closing its window.
- "Video player: another app" opens the VLC app, the one other player that takes
  a stream address from another app.
- Made for touch on a phone: swipe up or down to change channel, swipe right for
  the channel list, touch and hold a category to lock or hide it. On a Mac the
  same things are the arrow keys and a right-click.
- No multi-screen and no picture enhancement.

## Contributing

Read [AGENTS.md](AGENTS.md) first; it covers the structure, the conventions and
what CI checks.

## Licence

GPL-3.0, see [LICENSE](LICENSE). Playback uses
[VLCKit](https://code.videolan.org/videolan/VLCKit) (LGPL-2.1).
