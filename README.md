<p align="center">
  <img src="docs/logo.png" alt="Helmetalk logo" width="180">
</p>

<h1 align="center">Helmetalk</h1>

<p align="center">
  <b>Offline group intercom and shared music for motorcycle riders, on iPhone.</b><br>
  No server, no mobile data for voice, no subscription: phones talk to each other directly.
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-iOS%2017%2B-8E63F2">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5-8E63F2">
  <img alt="SwiftUI" src="https://img.shields.io/badge/UI-SwiftUI-8E63F2">
  <img alt="License" src="https://img.shields.io/badge/license-Apache%202.0-8E63F2">
</p>

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/home.png" alt="Ride screen" width="200">
  &nbsp;
  <img src="docs/screenshots/lobby.png" alt="Lobby" width="200">
  &nbsp;
  <img src="docs/screenshots/search.png" alt="Search and queue" width="200">
  &nbsp;
  <img src="docs/screenshots/profile.png" alt="Profile" width="200">
</p>

<p align="center"><sub>Ride screen · Lobby · Search &amp; queue · Emoji profile</sub></p>

## Features

- **Group intercom, offline:** up to 8 riders talk over a direct Wi‑Fi/Bluetooth mesh (Apple MultipeerConnectivity). Voice never touches the internet.
- **Low latency voice:** 10 ms packets, an adaptive jitter buffer per rider, and echo cancellation when the phone speaker is used.
- **Clear, never-distorted mic:** automatic gain lifts quiet speech and caps peaks before they can clip.
- **Lobby:** press **Start** and everyone nearby who also pressed Start appears. Pick riders, or **Select all**, then **Connect**.
- **Stays connected:** riders who drift out of range rejoin the same group automatically when they're close again.
- **Live rider row:** each rider's emoji with a green / yellow / red link-quality dot.
- **Shared music, in sync:** search YouTube, **Play now / Play next / Add to queue**. Anyone can play, pause, skip, jump ±10 s or drag the progress bar, and every phone follows instantly. The newest action always wins.
- **Your own audio files:** play songs stored on your iPhone. Riders who don't have the file receive it automatically. Files keep playing in the background, for example while you navigate.
- **Separate volumes:** rider voice and music have their own sliders, and the voice stays steady when you turn music down.
- **Shared "Recently played":** stored as links only; any rider can remove a song for everyone.
- **Emoji profiles:** pick any emoji as your picture; it shows on every rider's phone.
- **One Start/Stop switch:** Stop closes the mic, the connection, the music and all background work.

## Requirements

- iPhone with iOS 17 or later (2 to 8 phones per group).
- A Mac with Xcode 16 or later.
- An Apple ID to sign the app (a free one works; see [Signing](#signing-and-the-7-day-limit)).
- Optional: a YouTube Data API v3 key for song search.

## Getting started

### Option A: Xcode

1. Clone the repository and open `Helmetalk.xcodeproj`.
2. Select the **Helmetalk** target › **Signing & Capabilities**, choose your team and set a unique **Bundle Identifier** (for example `com.yourname.helmetalk`).
3. *(Optional, for YouTube search)* set the build setting `YOUTUBE_API_KEY` to your key ([how to get one](#youtube-search-key)). Don't commit it.
4. Plug in your iPhone, select it as the run destination and press **Run**.
5. On the iPhone, enable **Settings › Privacy & Security › Developer Mode**. After the first install, trust your developer profile in **Settings › General › VPN & Device Management**.

### Option B: one-click installer (macOS)

Double-click **`Install Helmetalk.command`**. It builds the app and installs it on every iPhone connected to or paired with the Mac.

| Command | What it does |
|---|---|
| `./Install\ Helmetalk.command` | Build and install on all connected iPhones |
| `ONLY_DEVICE="Name" ./Install\ Helmetalk.command` | Install only on phones whose name matches |
| `--youtube-key` | Save your YouTube API key (kept on the Mac, outside git) |
| `--auto-on` / `--auto-off` | Daily automatic re-signing at 20:00 (free Apple IDs) |
| `--status` | Show devices and days left before re-signing |

First time only, sign in to **Xcode › Settings › Accounts** with your Apple ID. The installer detects your team, picks a unique bundle ID, and guides you through the rest. Settings and logs are kept in `~/Library/Application Support/Helmetalk-Installer/`.

### YouTube search key

1. In [Google Cloud Console](https://console.cloud.google.com/), create a project and enable **YouTube Data API v3**.
2. Under **Credentials**, create an **API key**. Restrict it to iOS apps and your bundle identifier.
3. Add the key to the `YOUTUBE_API_KEY` build setting, or run `./Install\ Helmetalk.command --youtube-key`.

The free quota allows about 100 searches a day. Without a key, everything else (intercom, audio files, pasted YouTube links) still works.

## Using Helmetalk

1. **Start**: tap Start. The **Lobby** opens and lists nearby riders who pressed Start too.
2. **Connect**: select riders (or **Select all**) and tap **Connect**. Their emojis appear in the rider row under the player:
   - 🟢 Strong link.
   - 🟡 Weak link.
   - 🔴 Out of range (reconnects automatically).
3. **Talk**: just speak. Use **Mute mic** when needed, and the **Rider volume** slider for everyone's voice.
4. **Music**: tap **Search & queue**. Tap a result to play it, or use **⋯** for **Play next** / **Add to queue**. Everyone shares the queue and the controls.
5. **Profile**: tap your emoji (top right) to set your name and picture.
6. **Stop**: ends everything. Your group is remembered and reconnects the next time you start.

> **Note:** YouTube songs only play while Helmetalk is on screen, as required by iOS and YouTube's terms. Voice, the connection and audio files keep running in the background.

## How it works

```
 Rider A ─┐                                         ┌─ Rider C
          │  MultipeerConnectivity (Wi‑Fi / BT mesh)│
 Rider B ─┴──────── voice · control · files ────────┴─ Rider D
```

| File | Role |
|---|---|
| [`PeerLink.swift`](Helmetalk/PeerLink.swift) | Discovery, lobby, group (crew) membership, invitations and automatic rejoin. Every phone advertises and browses; the smaller id re-invites so invitations never cross. |
| [`AudioEngine.swift`](Helmetalk/AudioEngine.swift) | One `AVAudioEngine`: low-latency mic capture (sink node) → automatic gain → 16 kHz µ-law, 10 ms frames. A jitter buffer and player per rider, a music player node, and recovery from route changes and interruptions. |
| [`AppModel.swift`](Helmetalk/AppModel.swift) | Riders, link quality, per-rider clock offsets (min-RTT pings) and the shared `PlaybackState`. The newest change wins and is relayed through the group. |
| [`Wire.swift`](Helmetalk/Wire.swift) | Packet framing, playback state and the µ-law codec. |
| [`YouTube.swift`](Helmetalk/YouTube.swift) | Search (YouTube Data API), titles (oEmbed) and the IFrame player in a `WKWebView`. |
| [`Library.swift`](Helmetalk/Library.swift) | Local audio files in the app's Documents folder. |
| [`ContentView.swift`](Helmetalk/ContentView.swift) | SwiftUI interface: ride screen, lobby, search & queue, profile. |

**Music sync:** every phone holds the same playback state ("song X was at position P at time T") and plays the song itself. Each phone sends times on its own clock; receivers convert them with the clock offset they measured to that rider. Any action (play, pause, jump, next) creates a newer state that every phone applies, so the whole group stays in step without constant re-seeking.

## Signing and the 7-day limit

Apps signed with a **free** Apple ID stop opening 7 days after installation, and a free account can register up to 3 devices. Re-run the installer to renew (your data is kept), or enable `--auto-on`. A paid Apple Developer account removes both limits.

## Privacy

- Voice and control data travel only between nearby phones. The link is unencrypted, so connecting and reconnecting are near-instant; a device close by could in principle pick up the audio.
- The app uses the internet only for YouTube search and playback.
- No accounts, analytics or tracking.

## Safety

Keep the volume low enough to hear traffic, set things up before you ride, and follow local laws on headsets and phone use while riding.

## Contributing

Issues and pull requests are welcome. Please keep the app simple, lightweight and robust: no new dependencies without a strong reason.

## License

Released under the [Apache License 2.0](LICENSE).
