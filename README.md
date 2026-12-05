# Helmetalk

Offline rider-to-rider intercom with synced music for two iPhones. No server and no internet: the phones talk directly over Wi-Fi/Bluetooth with MultipeerConnectivity.

## Install on iPhones (one click)
Double-click **`Install Helmetalk.command`**. It builds the app and installs it on every iPhone paired with this Mac.

First time only:
1. Xcode must be installed. The script finishes its setup and asks for your Mac password once.
2. Sign in to Xcode › Settings › Accounts with an Apple ID. A free one works. Then select the team and choose **Manage Certificates… › + › Apple Development**. The script opens Xcode and waits.
3. On each iPhone: plug it in, unlock it, tap **Trust**, and turn on **Settings › Privacy & Security › Developer Mode**. After the first install, trust the developer in **Settings › General › VPN & Device Management**.
4. Optional: in Xcode › Window › Devices and Simulators, tick **Connect via network** so later installs work over Wi-Fi.

With a free Apple ID the app stops opening 7 days after signing. Run the script again to renew; the app's data and songs are kept.
- `./Install\ Helmetalk.command --auto-on`: renews automatically. It checks daily at 20:00 and renews when under 2 days remain, if the phones are reachable.
- `--auto-off` turns that off. `--status` shows devices and days left.

Free-account limits: up to 3 devices and 3 apps at a time.

## Music
Tap **Search & queue**, search for a song or artist, and tap a result to play it. Use **⋯** for **Play next** or **Add to queue**. The **Up next** queue is shared: either rider can add, reorder (Edit), remove or skip, and both phones play the same song in sync.
- Search uses the YouTube Data API. Create a free key in Google Cloud (enable "YouTube Data API v3", then Credentials › API key, restricted to iOS apps and this app's bundle id). Give it to the installer with `./Install\ Helmetalk.command --youtube-key`. The key stays on this Mac, outside git. The free quota allows about 100 searches a day.
- YouTube songs only play while Helmetalk is on screen, as required by iOS and YouTube's rules. Voice and the connection keep working in the background, for example while you navigate.
- Audio files (Search & queue › Add audio files) also keep playing in the background, in sync. If the other phone doesn't have a file, it's sent over automatically.
- iOS doesn't let apps set YouTube's volume, so use the phone's volume buttons.

## How it works
| File | Role |
|---|---|
| `PeerLink.swift` | Discovery and connection. Both phones advertise and browse; the smaller id invites. Any drop gives a fresh session and a new search. |
| `AudioEngine.swift` | One `AVAudioEngine` with voice processing (echo cancellation). Mic → 16 kHz µ-law, 20 ms frames, sent unreliable. Received voice → ~80 ms jitter buffer, latency capped at 300 ms. Separate player nodes for voice and music (two sliders). Rebuilds itself after route changes or interruptions. |
| `AppModel.swift` | Presence (ping every 2 s, offline after 6 s), clock offset from min-RTT pings, shared `PlaybackState` (last change wins), scheduled start, drift check every 5 s (re-sync if off by > 50 ms). |
| `Wire.swift` | Packet format, playback state, µ-law codec. |
| `YouTube.swift` | YouTube link parsing, titles via oEmbed, and the IFrame player in a WKWebView, driven from Swift. |
| `Library.swift` | Songs are files in Documents; the track id is the file name. |

## Notes
- Volume sliders are app-level gain; iOS doesn't let apps set the system volume.
- Keep the app open while riding (the screen stays on). Background audio is enabled, but iOS may still suspend networking in the background.
- Voice uses about 130 kbps.
- Keep the volume low enough to hear traffic, and check the local rules on wearing headphones while riding.
