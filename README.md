<p align="center">
  <img src="docs/logo.png" alt="Helmetalk logo" width="180">
</p>

<h1 align="center">Helmetalk</h1>

<p align="center">
  <b>Offline group intercom and shared music for motorcycle riders, on iPhone and Android.</b><br>
  No server, no internet, no subscription: phones talk to each other directly.
</p>

<p align="center">
  <img alt="iOS" src="https://img.shields.io/badge/iOS-17%2B-8E63F2">
  <img alt="Android" src="https://img.shields.io/badge/Android-8%2B-8E63F2">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5-8E63F2">
  <img alt="Kotlin" src="https://img.shields.io/badge/Kotlin-2.0-8E63F2">
  <img alt="UI" src="https://img.shields.io/badge/UI-SwiftUI%20%7C%20Compose-8E63F2">
  <img alt="License" src="https://img.shields.io/badge/license-Apache%202.0-8E63F2">
</p>

<p align="center">
  <a href="https://github.com/K-692/Helmetalk/releases/latest/download/Helmetalk.apk"><b>⬇️ Download for Android (APK)</b></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/K-692/Helmetalk/releases">All releases</a>
</p>

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/home.png" alt="iPhone ride screen" width="180">
  &nbsp;
  <img src="docs/screenshots/lobby.png" alt="iPhone lobby" width="180">
  &nbsp;
  <img src="docs/screenshots/profile.png" alt="iPhone profile" width="180">
</p>
<p align="center"><sub>iPhone: ride screen · lobby · emoji profile</sub></p>

<p align="center">
  <img src="docs/screenshots/android-playing.png" alt="Android playing a shared song" width="180">
  &nbsp;
  <img src="docs/screenshots/android-lobby.png" alt="Android lobby" width="180">
  &nbsp;
  <img src="docs/screenshots/android-profile.png" alt="Android profile" width="180">
</p>
<p align="center"><sub>Android: playing a shared song · lobby · emoji profile</sub></p>

## Features

**Talk**
- **Offline group intercom** for up to 8 riders. Voice never touches the internet.
- **Low latency:** 10 ms voice packets, an adaptive jitter buffer per rider (20–80 ms), and every voice mixed.
- **Clear mic:** automatic gain lifts quiet speech and caps peaks, so voices never distort.
- **Noise reduction:** wind, engine and road noise are removed before anyone hears you.
  - A 150 Hz wind filter runs first, then [RNNoise](https://github.com/xiph/rnnoise), a small on-device neural network.
  - Between words, sudden sounds such as claps or helmet knocks are flattened.
  - It adds 10 ms and can be switched off.
- **Echo cancellation** when the phone's own speaker is used. A Bluetooth helmet headset or wired headset is used automatically when connected.
- **Mute mic** and a **Rider volume** slider.

**Ride together**
- **iPhone and Android in one group:**
  - iPhone ↔ iPhone connects directly, with no setup.
  - Any mix with Android uses one rider's phone hotspot. No internet or data is used.
- **Lobby:** press **Start** and everyone nearby who also pressed Start appears. Pick riders, or **Select all**, then **Connect**.
- **Stays connected:**
  - Riders who drop out of range rejoin by themselves within seconds when they're back.
  - A silent link is detected after 6 s and rebuilt.
  - If Wi‑Fi, Bluetooth or mobile data are switched off and on, the app finds the others again.
  - On networks that block UDP, voice moves to TCP automatically.
- **Rider row:** each rider's emoji, with a 🟢 / 🟡 / 🔴 link-quality dot. Long-press a rider to remove them from the group.
- **Emoji profiles:** pick any emoji as your picture; it shows on every rider's phone.

**Music**
- **Shared music, in sync:** anyone can play songs stored on their phone with **Play now / Play next / Add to queue**. Everyone shares the queue.
- **Song hand-off:** a new song is first sent to every rider who doesn't have it, then starts on all phones at the same moment.
  - The sender shows "Sending the song to riders… 1 of 2 ready".
  - The others show "Getting the song from Krish… 45 %".
  - Play, pause and seek are locked until everyone has the song.
- **Shared controls:** anyone can play, pause, skip, jump ±10 s or drag the progress bar, and every phone follows. The newest action wins.
- **Screen off, any app on top:** music, voice and the connection keep running with the screen locked or while you navigate.
- **Separate volumes** for riders and music.

**Simple**
- **One Start/Stop switch:** Stop closes the mic, the connection, the music and all background work.
- **No accounts, no internet, no tracking.**

## Requirements

- 2 to 8 phones: iPhones with **iOS 17+** and/or Android phones with **Android 8.0+**.
- Your own songs as audio files:
  - Both platforms: **MP3, M4A, AAC, WAV, FLAC**.
  - iPhone only: AIFF and CAF.
  - Android only: OGG and Opus. These can't play on iPhones, which say so without holding up the group.
- **iPhone:** a Mac with Xcode 16+ and an Apple ID (free works; see [Signing](#signing-and-the-7-day-limit)).
- **Android:** the APK, or JDK 17 and the Android SDK with NDK 27 to build it.

## Getting started

### iPhone, option A: Xcode

1. Clone the repository and open `Helmetalk.xcodeproj`.
2. Select the **Helmetalk** target › **Signing & Capabilities**, choose your team and set a unique **Bundle Identifier** (for example `com.yourname.helmetalk`).
3. Plug in your iPhone, select it as the run destination and press **Run**.
4. On the iPhone, enable **Settings › Privacy & Security › Developer Mode**. After the first install, trust your developer profile in **Settings › General › VPN & Device Management**.

### iPhone, option B: one-click installer and 7-day renewal (macOS)

Double-click **`Install Helmetalk.command`**. The first time, it asks two questions and remembers the answers:

1. **Which Apple ID signs the app**: it lists the signing teams of the Apple IDs added to Xcode (**Xcode › Settings › Accounts**) and helps you add one.
2. **Which iPhones get Helmetalk**: it lists the iPhones paired with your Mac (plug each one in once and tap **Trust**). Pick some or all.

After that, each run builds the app and installs it on your chosen iPhones, which restarts the 7-day period.

| Command | What it does |
|---|---|
| `./Install\ Helmetalk.command` | Build and install on your saved iPhones (renews them) |
| `--setup` | Choose the Apple ID and iPhones again (for example, a new phone) |
| `--auto-on` / `--auto-off` | Renew automatically: checked daily at 20:00, renewed when under 2 days remain |
| `--status` | Show your Apple ID, saved iPhones, reachability and days left |
| `ONLY_DEVICE="Name" ./Install\ Helmetalk.command` | This time, install only on phones whose name matches |

Settings and logs stay on your Mac in `~/Library/Application Support/Helmetalk-Installer/`, never in the repository. For automatic renewal, the iPhones must be reachable at that time: plugged in, or on the same Wi‑Fi with **Connect via network** enabled in Xcode › Window › Devices and Simulators.

### Android

1. **Download** [**Helmetalk.apk**](https://github.com/K-692/Helmetalk/releases/latest/download/Helmetalk.apk) on the phone (latest version, from [Releases](https://github.com/K-692/Helmetalk/releases)).
2. **Install:** open the downloaded file and allow **Install unknown apps** for your browser or file manager when Android asks. From a computer you can also run `adb install Helmetalk.apk`.
3. Open Helmetalk, tap **Start**, and allow the microphone, notifications and nearby Bluetooth devices.

To build the APK yourself instead, run `cd android && ./gradlew :app:assembleRelease`; it's written to `android/app/build/outputs/apk/release/app-release.apk`.

Android apps don't expire, so there's no renewal.

## Using Helmetalk

1. **Start** on every phone. The **Lobby** opens and lists nearby riders who pressed Start too.
   - **Only iPhones:** nothing to set up.
   - **Android in the group:** one rider turns on their **phone hotspot** and everyone else joins that Wi‑Fi. On iPhone that's Settings › Personal Hotspot; on Android, Settings › Hotspot & tethering. No internet is used, but keep the phones on that Wi‑Fi during the ride.
2. **Connect:** select riders (or **Select all**) and tap **Connect**. Their emojis appear in the rider row:
   - 🟢 Strong link.
   - 🟡 Weak link.
   - 🔴 Out of range (reconnects by itself).
   - The **+** circle reopens the lobby.
3. **Talk:** just speak. Use **Mute mic** when needed, and the **Rider volume** slider for everyone's voice.
4. **Music:** tap **Songs & queue** › **Add songs from Files**. On iPhone you can also copy songs in with Finder; on Android, into `Android/data/app.helmetalk/files/Music` from a computer.
   - Tap a song to play it for everyone.
   - Use **⋯** for **Play next** / **Add to queue**.
   - Songs received from other riders are saved on your phone.
5. **Profile:** tap your emoji (top right) to set your name and picture.
6. **Stop** ends everything. Your group is remembered and reconnects the next time you start.

## How it works

```
                 Apple peer-to-peer (iPhone ↔ iPhone, no setup)
   iPhone ───────────────────────────────────────────────── iPhone
     │  ╲                                                  ╱  │
     │    ╲        Wi‑Fi / phone hotspot (any mix)       ╱    │
     │      ╲   TCP: control, songs  ·  UDP: voice     ╱      │
   Android ─────────────────────────────────────────────── Android
```

Both apps speak the same [protocol](docs/PROTOCOL.md):
- **Discovery:** Bonjour/NSD, plus a probe of the hotspot phone.
- **Mesh:** phones share who they're connected to, so a full mesh forms.
- **Transport:** TCP for control and songs, UDP for voice, falling back to TCP when UDP is blocked.
- **Messages:** the same message format on every link.

**Music sync:**
- Every phone holds the same playback state ("song X was at position P at time T") and plays the song itself.
- Times are sent on the sender's clock. Receivers convert them with the clock offset they measured to that rider, using the fastest of recent pings.
- Any action (play, pause, jump, next) creates a newer state that every phone applies and passes on, so the group stays in step without constant re-seeking.

### iPhone ([`Helmetalk/`](Helmetalk))

| File | Role |
|---|---|
| [`PeerLink.swift`](Helmetalk/PeerLink.swift) | One link to all riders, built from two transports running together; each rider is reached over the best one. |
| [`MultipeerTransport.swift`](Helmetalk/MultipeerTransport.swift) | iPhone ↔ iPhone over Apple peer-to-peer: lobby, group, invitations, fast automatic rejoin. |
| [`LanTransport.swift`](Helmetalk/LanTransport.swift) | Wi‑Fi/hotspot link shared with Android: Bonjour, hotspot probe, TCP + UDP with fallback, mesh gossip. |
| [`AudioEngine.swift`](Helmetalk/AudioEngine.swift) | `AVAudioEngine`: low-latency mic capture → 16 kHz µ-law 10 ms frames; a jitter buffer and player per rider; music player; recovery from route changes and interruptions. |
| [`NoiseReducer.swift`](Helmetalk/NoiseReducer.swift) | Mic clean-up: wind filter, clap limiter, RNNoise (bundled C library in [`RNNoise/`](Helmetalk/RNNoise)). |
| [`AppModel.swift`](Helmetalk/AppModel.swift) | The ride: group, link quality, clock offsets, shared playback state, song hand-off, queue. |
| [`Wire.swift`](Helmetalk/Wire.swift) · [`Library.swift`](Helmetalk/Library.swift) | Message format and µ-law codec · song files in the app's Documents folder. |
| [`ContentView.swift`](Helmetalk/ContentView.swift) | SwiftUI: ride screen, lobby, songs & queue, profile. |

### Android ([`android/`](android))

| Module | Role |
|---|---|
| [`core`](android/core/src/main/kotlin/app/helmetalk/core) | Plain Kotlin, no Android dependencies: message format, Wi‑Fi/hotspot link and the ride session (group, sync, hand-off). Runs and is tested on any computer. |
| [`app`](android/app/src/main/kotlin/app/helmetalk) | The Android app: Compose UI matching the iPhone app, voice engine (AudioRecord/AudioTrack, per-rider jitter buffers, mixing, headset routing, echo cancellation), the same mic chain with RNNoise through JNI, MediaPlayer music, NSD discovery, and a foreground service with wake and Wi‑Fi locks for screen-off riding. |

## Testing

```bash
cd android && ./gradlew :core:test
```

- **Shared format:** every message checked byte for byte against what the iPhone app produces, including the µ-law codec and voice packets.
- **Full rides over real sockets:**
  - Two riders: lobby, join, voice, song hand-off, pause and resume staying in sync.
  - Rejoining after a dropped link.
  - Three riders forming a mesh, with a 2 MB song handed to everyone before playback.
- **Cross-platform, run by hand:**
  - `IPhoneCrossTest` rides with the iPhone app: joining, voice, song hand-off and synced playback.
  - `EmulatorCrossTest` rides with the Android app in the emulator.

## Signing and the 7-day limit

Apps signed with a **free** Apple ID stop opening 7 days after installation, and a free account can register up to 3 devices. Re-run the installer to renew (your data is kept), or turn on `--auto-on`. A paid Apple Developer account removes both limits. Android has no such limit.

## Privacy

- Voice, control data and songs travel only between the riders' phones: directly (iPhone ↔ iPhone) or over the riders' own hotspot Wi‑Fi.
- The links aren't encrypted, which keeps connecting near-instant. A device close by, or on the same Wi‑Fi, could in principle pick up the audio.
- The app doesn't use the internet. No accounts, analytics or tracking.

## Safety

Keep the volume low enough to hear traffic, set things up before you ride, and follow local laws on headsets and phone use while riding.

## Contributing

Issues and pull requests are welcome. Please keep the app simple, lightweight and robust: no new dependencies without a strong reason. Protocol changes must stay compatible on both platforms: update [`docs/PROTOCOL.md`](docs/PROTOCOL.md) and the shared tests.

## License

Released under the [Apache License 2.0](LICENSE). Bundles [RNNoise](https://github.com/xiph/rnnoise) © Xiph.Org Foundation and contributors, under the BSD-3-Clause licence ([text](Helmetalk/RNNoise/LICENSE-RNNoise.txt)).
