# Tempo for iOS

An IPTV player for iPhone and iPad. Sign in with the Xtream Codes details from
your provider (server address, username, password) and watch live TV, movies and
series. It is the iOS edition of [Tempo Player](https://github.com/Panagiotis1226/Tempo)
for Android TV and Fire TV, with the same library engine and the same features.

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
- Continue watching on the Home screen: movies part-way through, series at the
  episode you were on, channels watched lately. Remove any of them.

**Player**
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

## Installing

There is no App Store or TestFlight build; both need a paid Apple Developer
account. Every run of CI on `main` produces an unsigned `Tempo-unsigned.ipa`:

1. Open the latest green run under **Actions → CI** and download the
   `Tempo-unsigned-ipa` artifact (you need to be signed in to GitHub). Unzip it.
2. Sign and install the `.ipa` with [Sideloadly](https://sideloadly.io) or
   [AltStore](https://altstore.io) and your own Apple ID.

With a free Apple ID the app has to be re-signed every 7 days; a paid developer
account makes that a year.

## Building

You need a Mac with Xcode 16 or later.

```bash
brew install xcodegen
xcodegen generate
open Tempo.xcodeproj
```

Pick your team under Signing & Capabilities and run on a device or simulator.
The first build downloads VLCKit, which is large.

To try the app without a provider:

```bash
python3 Tools/mock_panel.py
```

Then sign in with server `127.0.0.1:8080` (from the simulator), user `demo`,
password `demo`.

The library engine is a Swift package that also builds on Linux:

```bash
swift test --package-path TempoCore
```

## Differences from the Android app

- No in-app updater. iOS does not let an app install a new version of itself.
- No Exit button. iOS apps are closed from the app switcher.
- "Video player: another app" opens the VLC app, the one other player that takes
  a stream address from another app.
- Made for touch: swipe up or down to change channel, swipe right for the
  channel list, touch and hold a category to lock or hide it.

## Contributing

Read [AGENTS.md](AGENTS.md) first; it covers the structure, the conventions and
what CI checks.

## Licence

GPL-3.0, see [LICENSE](LICENSE). Playback uses
[VLCKit](https://code.videolan.org/videolan/VLCKit) (LGPL-2.1).
