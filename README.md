# Helmetalk

Offline rider-to-rider intercom with synced music for two iPhones. No server and no internet: the phones talk directly over Wi-Fi/Bluetooth with MultipeerConnectivity.

## Run it
1. Open `Helmetalk.xcodeproj` in Xcode 16 or later.
2. Target **Helmetalk** → Signing & Capabilities: pick your (free) team and change the bundle id `com.helmetalk.app` to something unique.
3. Run on both iPhones (iOS 17+). Allow Local Network and Microphone access.
4. Add songs with **Add songs**, or drop files into *Files → On My iPhone → Helmetalk*. If the other phone is missing a song, it's sent over automatically.

## How it works
| File | Role |
|---|---|
| `PeerLink.swift` | Discovery and connection. Both phones advertise and browse; the smaller id invites. Any drop gives a fresh session and a new search. |
| `AudioEngine.swift` | One `AVAudioEngine` with voice processing (echo cancellation). Mic → 16 kHz µ-law, 20 ms frames, sent unreliable. Received voice → ~80 ms jitter buffer, latency capped at 300 ms. Separate player nodes for voice and music (two sliders). Rebuilds itself after route changes or interruptions. |
| `AppModel.swift` | Presence (ping every 2 s, offline after 6 s), clock offset from min-RTT pings, shared `PlaybackState` (last change wins), scheduled start, drift check every 5 s (re-sync if off by > 50 ms). |
| `Wire.swift` | Packet format, playback state, µ-law codec. |
| `Library.swift` | Songs are files in Documents; the track id is the file name. |

## Notes
- Volume sliders are app-level gain; iOS doesn't let apps set the system volume.
- Keep the app open while riding (the screen stays on). Background audio is enabled, but iOS may still suspend networking in the background.
- Voice uses about 130 kbps.
- Keep the volume low enough to hear traffic, and check the local rules on wearing headphones while riding.
