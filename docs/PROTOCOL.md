# Helmetalk link protocol (v1)

Helmetalk phones talk to each other in two ways:

| Link | Platforms | When |
|---|---|---|
| **Apple peer-to-peer** (MultipeerConnectivity) | iPhone ↔ iPhone | Always on, no setup. |
| **Wi‑Fi / hotspot link** (this document) | iPhone ↔ Android, Android ↔ Android, iPhone ↔ iPhone | When the phones are on the same Wi‑Fi, usually one rider's phone hotspot. No internet is used. |

An iPhone runs both links at once. A rider counts as connected if either link reaches them; messages go over the Wi‑Fi link when it's available, otherwise over the Apple link. Everything above the link (the messages in [Messages](#messages)) is identical on both links and both platforms.

All integers are big-endian. All text is UTF‑8. JSON uses the key names exactly as shown; missing optional keys mean "not set".

## Identity

Every install has a permanent **rider id**: a UUID string such as `3F2B…`, generated once and stored. Riders are always referred to by this id.

## Discovery

A phone finds others in three ways, and uses all of them at once:

1. **DNS-SD (Bonjour / NSD):** each phone registers service type `_htlink._tcp` on its TCP port, with TXT records `id` (rider id), `n` (name, at most 40 characters), `e` (emoji) and `v` (`1`). Browsing for the same type finds the others.
2. **Hotspot gateway probe:** every 3 s, a phone that isn't connected to anyone tries the hotspot host directly at `<gateway>:47811`.
   - Android uses the real gateway address from the Wi‑Fi link properties.
   - iOS tries `172.20.10.1` (iPhone hotspot) and `x.y.z.1` for its own Wi‑Fi address `x.y.z.n` (Android hotspot).
   - This covers phones whose hotspot doesn't pass DNS-SD.
3. **Gossip:** after the handshake, each side sends a `PEERS` frame listing everyone it is linked to (id, IP, TCP port). Unknown entries are dialled, so a full mesh forms even when only the hotspot host was found.

## Ports

| | Port |
|---|---|
| TCP | **47811** if free, otherwise any free port (advertised through DNS-SD and `PEERS`) |
| UDP | **47812** if free, otherwise any free port (announced in `HELLO`) |

## TCP stream

One TCP connection per pair of phones. Each frame is:

```
u32 length   (bytes that follow: 1 + payload)
u8  type
…   payload  (length − 1 bytes)
```

Maximum frame length: 1 MiB. A larger length is a protocol error, and the connection is closed.

| Type | Name | Payload |
|---|---|---|
| `0x10` | `HELLO` | JSON `{"v":1,"id":"…","n":"Name","e":"😎","udp":47812,"tcp":47811,"tok":123456789}` (`udp`/`tcp`: this phone's listening ports; `tok`: a random number from 1 to 2³¹−1, chosen once per Start, that marks this phone's UDP datagrams). The first frame in both directions; sent again when the name, emoji or ports change. |
| `0x11` | `PEERS` | JSON `{"peers":[{"id":"…","ip":"192.168.43.5","tcp":47811}]}`. Sent after `HELLO`, and again when the list changes. |
| `0x12` | `JOIN` | JSON `{"crew":["id", …]}`. "I'm adding you to my group." The receiver accepts automatically and adds these ids to its own group. |
| `0x20` | `WIRE` | One [wire packet](#wire-packets), exactly as carried on the Apple link. Used for reliable messages. |
| `0x30` | `FILE_START` | JSON `{"name":"Song.mp3","size":1234567}` |
| `0x31` | `FILE_DATA` | Raw bytes of the file, in chunks of at most 64 KiB, in order. |
| `0x32` | `FILE_END` | Empty. The receiver checks the size and hands over the file. |

Unknown frame types are ignored, so new types can be added later.

### Connection rules

- **Who dials:** discovery, gossip and the gateway probe all dial. If two connections to the same rider exist after `HELLO`, the one *dialled by the smaller rider id* is kept and the other is closed.
- **Lobby vs group:** a TCP connection with a finished `HELLO` makes the rider **nearby**, shown in the lobby. They become **connected** (voice, music, everything in the app) when either side has the other in its group:
  - Tapping **Connect** in the lobby adds them to your group and sends `JOIN`.
  - On a new connection, a phone whose group already contains the other rider sends `JOIN` at once. This is how riders rejoin automatically.
- **Leaving:** closing the TCP connection disconnects the rider. Dropped connections to known addresses are redialled every 2 s.
- **Keepalive:** pings (see below) every second. The app drops a link that hasn't answered for 6 s and redials.

## UDP datagrams

Used for voice and for ping/pong, the messages sent "unreliably".

```
u8  'H' (0x48)
u8  'T' (0x54)
u32 sender token (the `tok` from the sender's HELLO)
…   one wire packet
```

The sender is the rider whose `HELLO` carried that token. Datagrams with an unknown token are ignored.

**UDP fallback:** if no datagram has arrived from a rider for 3 s, the phone sends that rider's "unreliable" messages (voice, ping, pong) as `WIRE` frames over TCP instead. It does the same while the rider is sending *it* voice, pings or pongs over TCP (their sign that our datagrams aren't arriving), and for 3 s after. It keeps sending control packets over UDP too, so it switches back as soon as datagrams flow again. This keeps voice and sync working on networks that block UDP. Datagrams are sent to the peer's IP (the address of its TCP connection), on the UDP port from its `HELLO`.

## Wire packets

These are identical on both links.

```
voice:    u8 0x01 | u32 sequence | 160 bytes µ-law (G.711, 16 kHz mono, 10 ms)
control:  u8 0x02 | JSON
```

### µ-law

Standard G.711 µ-law with bias 0x84 and clip 32635. Encoding takes a float in −1…1 (×32767). Decoding gives value/32768. Reference values: encode(0.5) = 143, encode(−0.25) = 31, encode(0) = 255, and the decode table starts −0.980347, −0.949097, −0.917847, −0.886597.

## Messages

Control JSON uses one key naming the message. A message with a single unnamed value puts it under `"_0"`.

```json
{"hello":{"id":"A1","name":"Krish","emoji":"😎","crew":["B2"]}}
{"ping":{"t0":12.5}}
{"pong":{"t0":12.5,"t1":99.25}}
{"state":{"_0":{ …PlaybackState… }}}
{"needTrack":{"_0":"Tum Hi Ho.mp3"}}
{"haveTrack":{"_0":"Tum Hi Ho.mp3"}}
```

`emoji` and `crew` in `hello` are optional.

### PlaybackState

```json
{"track":"Tum Hi Ho.mp3","title":"Tum Hi Ho","position":12.5,"anchor":1000.25,
 "playing":true,"seq":7,"origin":"A1","source":"A1","preparing":false,
 "queue":[{"id":"Tum Hi Ho.mp3","title":"Tum Hi Ho","owner":"A1"}]}
```

| Key | Meaning |
|---|---|
| `track` | File name of the song (optional; missing = nothing loaded). |
| `title` | Display title (optional). |
| `position` | Seconds into the song at time `anchor`. |
| `anchor` | **Sender's** monotonic clock, in seconds. |
| `playing` | Whether it's playing. Position at time t = `position + max(0, t − anchor)` while playing. |
| `seq`, `origin` | Last change wins: higher `seq`, then the larger `origin` string. |
| `source` | Rider whose phone has the song file (optional). |
| `preparing` | The song is being sent to everyone and starts when all have it (optional, default false). |
| `queue` | Shared "up next" list. Each item: `id`, `title`, optional `artist` and `owner`. |

### Clocks

Each phone uses its own monotonic clock in seconds: iOS host time, Android `System.nanoTime() / 1e9`.

- **Measuring the offset:** a `ping` carries the sender's time t0. The `pong` adds the replier's time t1. On arrival at t2, offset = t1 − (t0 + t2) / 2, which is their clock minus ours. Keep the offset from the sample with the lowest round-trip time (t2 − t0) among the last 10.
- **Sending a state:** the sender always uses its *own* clock for `anchor`.
- **Receiving a state:** the receiver converts with `anchor − offset(sender)`. If the result is more than 1 s in the future, it is treated as now + 0.4 s.
- **Relaying:** a state relayed to other riders is re-sent on the relaying phone's clock.

### Behaviour

- **Hello:** sent once a rider connects, and again when the name or emoji changes.
- **Ping/pong:** every second, sent unreliably (over UDP). Link quality: good if the last answer came within 3 s and the round trip is under 100 ms; fair if within 6 s and under 400 ms; otherwise poor.
- **Changing playback:** any rider can play, pause, seek, skip or edit the queue. They send a new state with `seq + 1` and themselves as `origin` to every connected rider. Receivers apply it only if it's newer than theirs, then pass it to their other riders.
- **Song hand-off:** a new song started while others are connected is sent as `preparing: true, playing: false, position: 0`.
  - Every phone that lacks the file sends `needTrack` to `source`, or to everyone if `source` isn't connected. The phone with the file sends it.
  - A phone that has the file sends `haveTrack` to everyone.
  - The starter, once every connected rider (and itself) has the file, sends `preparing: false, playing: true, position: 0` with an anchor 0.4 s ahead. If that hasn't happened after 90 s, it starts anyway.
  - While `preparing`, play, pause and seek are disabled.
- **Song end:** the connected rider with the smallest id moves the group to the next song. Others do it only if they're alone, or if 3 s pass without it happening.
- **Voice:** 10 ms µ-law frames are sent to every connected rider. Each sender gets its own adaptive jitter buffer (2–8 frames), and the voices are mixed.
