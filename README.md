<p align="center">
  <img src="docs/logo.png" alt="Helmetalk logo" width="180">
</p>

<h1 align="center">Helmetalk</h1>

<p align="center">
  <b>Offline group intercom and shared music for motorcycle riders, on iPhone and Android.</b><br>
  No server, no mobile data for voice, no subscription: phones talk to each other directly.
</p>

<p align="center">
  <img alt="iOS" src="https://img.shields.io/badge/iOS-17%2B-8E63F2">
  <img alt="Android" src="https://img.shields.io/badge/Android-8%2B-8E63F2">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5-8E63F2">
  <img alt="UI" src="https://img.shields.io/badge/UI-SwiftUI%20%7C%20Compose-8E63F2">
  <img alt="License" src="https://img.shields.io/badge/license-Apache%202.0-8E63F2">
</p>

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/home.png" alt="Ride screen" width="200">
  &nbsp;
  <img src="docs/screenshots/lobby.png" alt="Lobby" width="200">
  &nbsp;
  <img src="docs/screenshots/profile.png" alt="Profile" width="200">
</p>

<p align="center"><sub>Ride screen · Lobby · Emoji profile</sub></p>

## Features

- **Group intercom, offline:** up to 8 riders talk directly phone to phone. Voice never touches the internet.
- **iPhone and Android together:** iPhones connect to each other with no setup (Apple peer-to-peer). For a mixed group, one rider turns on their phone hotspot and the others join it; no internet or data is used. iPhone ↔ iPhone, iPhone ↔ Android and Android ↔ Android all work, in any mix.
- **Low latency voice:** 10 ms packets, an adaptive jitter buffer per rider, and echo cancellation when the phone speaker is used.
- **Clear, never-distorted mic:** automatic gain lifts quiet speech and caps peaks before they can clip.
- **Noise reduction:** wind, engine and road noise are removed from your mic before anyone hears it, using [RNNoise](https://github.com/xiph/rnnoise) (a small on-device neural network, BSD-3) after a 150 Hz wind filter. Between words, sudden sounds like claps or helmet knocks are flattened too. It adds 10 ms and can be switched off.
- **Lobby:** press **Start** and everyone nearby who also pressed Start appears. Pick riders, or **Select all**, then **Connect**.
- **Stays connected:** riders who drift out of range rejoin the same group automatically when they're close again.
- **Live rider row:** each rider's emoji with a green / yellow / red link-quality dot.
- **Shared music, in sync:** play songs stored on any rider's iPhone with **Play now / Play next / Add to queue**. A new song is first sent to every rider who doesn't have it ("Sending the song…" on the sender, "Getting the song from … 40 %" on the others), then starts on all phones at the same moment. Received songs are saved in Helmetalk's folder (**Files › On My iPhone › Helmetalk**). Anyone can play, pause, skip, jump ±10 s or drag the progress bar, and every phone follows instantly. The newest action always wins.
- **Screen off, any app on top:** music, voice and the connection keep running with the screen locked or while you navigate.
- **Separate volumes:** rider voice and music have their own sliders.
- **Emoji profiles:** pick any emoji as your picture; it shows on every rider's phone.
- **One Start/Stop switch:** Stop closes the mic, the connection, the music and all background work.

## Requirements

- iPhones with iOS 17 or later and/or Android phones with Android 8.0 or later (2 to 8 phones per group).
- For iPhone: a Mac with Xcode 16 or later.
- For Android: the APK, or JDK 17 and the Android SDK (with NDK) to build it.
- An Apple ID to sign the app (a free one works; see [Signing](#signing-and-the-7-day-limit)).
- Your own songs as audio files (MP3, M4A, AAC, WAV, AIFF, CAF, FLAC).

## Getting started

### Option A: Xcode

1. Clone the repository and open `Helmetalk.xcodeproj`.
2. Select the **Helmetalk** target › **Signing & Capabilities**, choose your team and set a unique **Bundle Identifier** (for example `com.yourname.helmetalk`).
3. Plug in your iPhone, select it as the run destination and press **Run**.
4. On the iPhone, enable **Settings › Privacy & Security › Developer Mode**. After the first install, trust your developer profile in **Settings › General › VPN & Device Management**.

### Option B: one-click installer and 7-day renewal (macOS)

Double-click **`Install Helmetalk.command`**. The first time, it asks two questions and remembers the answers:

1. **Which Apple ID signs the app**: it lists the signing teams of the Apple IDs added to Xcode (**Xcode › Settings › Accounts**) and lets you add one if there are none. You can type the Apple ID email; it's only used in reminders.
2. **Which iPhones get Helmetalk**: it lists the iPhones paired with your Mac (plug each one in once and tap **Trust**). Pick some or all.

After that, each run builds the app and installs it on your chosen iPhones, which restarts the 7-day period.

| Command | What it does |
|---|---|
| `./Install\ Helmetalk.command` | Build and install on your saved iPhones (renews them) |
| `--setup` | Choose the Apple ID and iPhones again (for example, a new phone) |
| `--auto-on` / `--auto-off` | Renew automatically: checked daily at 20:00, renewed when under 2 days remain |
| `--status` | Show your Apple ID, saved iPhones, reachability and days left |
| `ONLY_DEVICE="Name" ./Install\ Helmetalk.command` | This time, install only on phones whose name matches |

Settings and logs are kept on your Mac in `~/Library/Application Support/Helmetalk-Installer/` (never in the repository). For automatic renewal, the iPhones must be reachable at that time: plugged in, or on the same Wi‑Fi with **Connect via network** enabled in Xcode › Window › Devices and Simulators.

### Option C: Android

1. Get the APK: download `Helmetalk.apk` from the repository's Releases, or build it yourself:
   ```bash
   cd android && ./gradlew :app:assembleRelease
   ```
   The APK is then at `android/app/build/outputs/apk/release/app-release.apk`.
2. Install it: copy it to the phone and open it (allow **Install unknown apps** for your file manager), or run `adb install app-release.apk`.
3. Open Helmetalk, tap **Start**, and allow the microphone, notifications and nearby Bluetooth devices.

Android apps don't expire, so there's no 7-day renewal.

## Using Helmetalk

1. **Start**: tap Start. The **Lobby** opens and lists nearby riders who pressed Start too.
   - All iPhones: nothing to set up.
   - Any Android phone in the group: one rider turns on their **phone hotspot** (iPhone: Settings › Personal Hotspot; Android: Settings › Hotspot & tethering), and everyone else joins that Wi‑Fi. No internet is used, but keep the phones on that Wi‑Fi during the ride.
2. **Connect**: select riders (or **Select all**) and tap **Connect**. Their emojis appear in the rider row under the player:
   - 🟢 Strong link.
   - 🟡 Weak link.
   - 🔴 Out of range (reconnects automatically).
3. **Talk**: just speak. Use **Mute mic** when needed, and the **Rider volume** slider for everyone's voice.
4. **Music**: tap **Songs & queue** › **Add songs from Files** (or copy songs into Helmetalk with the Files app or Finder). Tap a song to play it, or use **⋯** for **Play next** / **Add to queue**. Everyone shares the queue and the controls.
5. **Profile**: tap your emoji (top right) to set your name and picture.
6. **Stop**: ends everything. Your group is remembered and reconnects the next time you start.

## How it works

```
 Rider A ─┐                                         ┌─ Rider C
          │  MultipeerConnectivity (Wi‑Fi / BT mesh)│
 Rider B ─┴──────── voice · control · files ────────┴─ Rider D
```

| File | Role |
|---|---|
| [`PeerLink.swift`](Helmetalk/PeerLink.swift) | One link to all riders, built from two transports that run together; each rider is reached over the best one. |
| [`MultipeerTransport.swift`](Helmetalk/MultipeerTransport.swift) | iPhone ↔ iPhone: Apple peer-to-peer discovery, lobby, group membership, invitations and automatic rejoin. |
| [`LanTransport.swift`](Helmetalk/LanTransport.swift) | Wi‑Fi/hotspot link shared with Android ([protocol](docs/PROTOCOL.md)): Bonjour, hotspot-gateway probe, TCP + UDP, peer gossip for a full mesh. |
| [`AudioEngine.swift`](Helmetalk/AudioEngine.swift) | One `AVAudioEngine`: low-latency mic capture (sink node) → automatic gain → 16 kHz µ-law, 10 ms frames. A jitter buffer and player per rider, a music player node, and recovery from route changes and interruptions. |
| [`AppModel.swift`](Helmetalk/AppModel.swift) | Riders, link quality, per-rider clock offsets (min-RTT pings) and the shared `PlaybackState`. The newest change wins and is relayed through the group. |
| [`NoiseReducer.swift`](Helmetalk/NoiseReducer.swift) | Mic clean-up: 150 Hz high-pass for wind, a clap/knock limiter between words, then RNNoise (bundled C library in `Helmetalk/RNNoise`, BSD-3) at 48 kHz. A spectral Wiener filter remains as a fallback. |
| [`Wire.swift`](Helmetalk/Wire.swift) | Packet framing, playback state and the µ-law codec. |
| [`Library.swift`](Helmetalk/Library.swift) | Songs: audio files in the app's Documents folder (visible in the Files app). |
| [`ContentView.swift`](Helmetalk/ContentView.swift) | SwiftUI interface: ride screen, lobby, songs & queue, profile. |

**Android** ([`android/`](android)) follows the same [protocol](docs/PROTOCOL.md):

| Module | Role |
|---|---|
| [`core`](android/core/src/main/kotlin/app/helmetalk/core) | Plain Kotlin, tested on any computer: wire format, Wi‑Fi/hotspot link and the ride session (group, sync, song hand-off). Its tests include a full ride against the real iPhone app in the iOS Simulator. |
| [`app`](android/app/src/main/kotlin/app/helmetalk) | Android app: Compose UI matching the iPhone app, voice engine (AudioRecord/AudioTrack, per-rider jitter buffers, mixing), the same mic chain with RNNoise through JNI, MediaPlayer music, NSD discovery, and a foreground service so the ride keeps going with the screen off. |

**Music sync:** every phone holds the same playback state ("song X was at position P at time T") and plays the song itself. Each phone sends times on its own clock; receivers convert them with the clock offset they measured to that rider. Any action (play, pause, jump, next) creates a newer state that every phone applies, so the whole group stays in step without constant re-seeking.

## Signing and the 7-day limit

Apps signed with a **free** Apple ID stop opening 7 days after installation, and a free account can register up to 3 devices. Re-run the installer to renew (your data is kept), or enable `--auto-on`. A paid Apple Developer account removes both limits.

## Privacy

- Voice and control data travel only between nearby phones, either directly (iPhone ↔ iPhone) or over the riders' own hotspot Wi‑Fi. Neither link is encrypted, so connecting and reconnecting are near-instant; a device close by, or on the same Wi‑Fi, could in principle pick up the audio.
- The app doesn't use the internet at all.
- No accounts, analytics or tracking.

## Safety

Keep the volume low enough to hear traffic, set things up before you ride, and follow local laws on headsets and phone use while riding.

## Contributing

Issues and pull requests are welcome. Please keep the app simple, lightweight and robust: no new dependencies without a strong reason.

## License

Released under the [Apache License 2.0](LICENSE). Bundles [RNNoise](https://github.com/xiph/rnnoise) © Xiph.Org Foundation and contributors, under the BSD-3-Clause licence ([text](Helmetalk/RNNoise/LICENSE-RNNoise.txt)).
