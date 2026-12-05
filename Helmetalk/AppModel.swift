import AVFoundation
import Observation

/// Glue between the peer link, the audio engine and the UI.
/// Music sync: both phones hold the same PlaybackState (converted to their own clock
/// using a ping-estimated offset) and each plays its local file to match it.
@MainActor @Observable
final class AppModel {
    // MARK: UI state
    var riderName = UserDefaults.standard.string(forKey: "riderName") ?? "Rider"
    var peerName: String?
    var connected = false
    var online = false
    var micDenied = false
    var muted = false { didSet { audio.micMuted = muted } }
    var voiceVolume = UserDefaults.standard.object(forKey: "voiceVolume") as? Double ?? 0.8 {
        didSet { audio.voiceVolume = Float(voiceVolume); UserDefaults.standard.set(voiceVolume, forKey: "voiceVolume") }
    }
    var musicVolume = UserDefaults.standard.object(forKey: "musicVolume") as? Double ?? 0.6 {
        didSet { audio.musicVolume = Float(musicVolume); UserDefaults.standard.set(musicVolume, forKey: "musicVolume") }
    }
    var tracks: [String] = []
    private(set) var state = PlaybackState()
    var position: Double = 0
    var duration: Double = 0
    var notice: String?

    var title: String? { state.track.map { ($0 as NSString).deletingPathExtension } }

    // MARK: Internals
    let link = PeerLink()
    let audio = AudioEngine()
    @ObservationIgnored private var peerID: String?
    @ObservationIgnored private var lastSeen: Double = 0
    @ObservationIgnored private var clockSamples: [(rtt: Double, offset: Double)] = []
    @ObservationIgnored private var pendingRemote: PlaybackState?
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private var lastResync: Double = 0
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var started = false

    /// Peer clock minus our clock, from the lowest-latency recent ping.
    private var clockOffset: Double? { clockSamples.min { $0.rtt < $1.rtt }?.offset }
    private var isLeader: Bool { peerID.map { link.myID < $0 } ?? true }

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        tracks = Library.tracks()

        audio.voiceVolume = Float(voiceVolume)
        audio.musicVolume = Float(musicVolume)
        audio.onMicFrame = { [link] seq, bytes in link.send(Wire.voice(seq: seq, payload: bytes), reliable: false) }
        audio.onRebuilt = { [weak self] in MainActor.assumeIsolated { self?.reapply() } }

        link.onConnection = { [weak self] up, name in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.linkChanged(up, name: name) } }
        }
        link.onData = { [weak self] data in self?.receive(data) }
        link.onResource = { [weak self] name, url in
            let ok = Library.add(url, name: name)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receivedTrack(name, ok: ok) } }
        }

        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.micDenied = !granted
                    self.audio.start()
                }
            }
        }
        link.start(name: riderName)

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func becameActive() {
        tracks = Library.tracks()
        if started { audio.restartIfNeeded() }
    }

    func rename(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != riderName else { return }
        riderName = n
        UserDefaults.standard.set(n, forKey: "riderName")
        link.start(name: n)
    }

    func importFiles(_ urls: [URL]) {
        for u in urls { Library.add(u) }
        tracks = Library.tracks()
    }

    // MARK: Music commands (either phone)

    func togglePlay() {
        guard state.track != nil else {
            if let first = tracks.first { commit(track: first, position: 0, playing: true) }
            return
        }
        commit(track: state.track, position: state.position(at: Clock.now()), playing: !state.playing)
    }

    func next() { step(+1) }

    func previous() {
        if state.position(at: Clock.now()) > 3 {
            commit(track: state.track, position: 0, playing: state.playing)
        } else {
            step(-1)
        }
    }

    func play(_ track: String) { commit(track: track, position: 0, playing: true) }

    private func step(_ delta: Int) {
        guard !tracks.isEmpty else { return }
        let n = tracks.count
        let i = state.track.flatMap { tracks.firstIndex(of: $0) }.map { (($0 + delta) % n + n) % n } ?? 0
        commit(track: tracks[i], position: 0, playing: true)
    }

    private func commit(track: String?, position: Double, playing: Bool) {
        // Start a little in the future so the other phone receives it in time.
        let lead = playing ? (connected ? 0.4 : 0.05) : 0
        let s = PlaybackState(track: track, position: position, anchor: Clock.now() + lead,
                              playing: playing, seq: state.seq + 1, origin: link.myID)
        apply(s)
        sendState()
    }

    // MARK: Applying state

    private func apply(_ s: PlaybackState) {
        state = s
        lastResync = Clock.now()
        guard let track = s.track else {
            audio.stopMusic(); duration = 0; notice = nil; return
        }
        guard let url = Library.url(for: track) else {
            audio.stopMusic(); duration = 0; fetch(track); return
        }
        guard let d = audio.prepare(url), d > 0 else {
            audio.stopMusic(); notice = "Can't play this song"; return
        }
        notice = nil
        duration = d
        if s.playing {
            let start = max(s.anchor, Clock.now() + 0.05)
            audio.playMusic(from: s.position(at: start), at: start)
        } else {
            audio.stopMusic()
        }
        position = min(s.position(at: Clock.now()), d)
    }

    private func reapply() { apply(state) }

    private func fetch(_ track: String) {
        if connected {
            notice = "Getting song from \(peerName ?? "your rider")…"
            if requested.insert(track).inserted { link.send(Wire.encode(.needTrack(track)), reliable: true) }
        } else {
            notice = "This song isn't on this phone"
        }
    }

    private func receivedTrack(_ name: String, ok: Bool) {
        requested.remove(name)
        tracks = Library.tracks()
        if state.track == name { ok ? apply(state) : (notice = "Couldn't receive song") }
    }

    private func sendState() {
        guard connected, let off = clockOffset, state.seq > 0 else { return }
        link.send(Wire.encode(.state(state.shifted(by: off))), reliable: true)
    }

    // MARK: Peer link

    private func linkChanged(_ up: Bool, name: String?) {
        connected = up
        clockSamples = []
        pendingRemote = nil
        peerID = nil
        requested.removeAll()
        audio.resetVoice()
        if up {
            peerName = name
            lastSeen = Clock.now()
            link.send(Wire.encode(.hello(id: link.myID, name: riderName)), reliable: true)
            for i in 0..<5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1 * Double(i)) { [weak self] in
                    MainActor.assumeIsolated { self?.ping() }
                }
            }
        }
        online = up
    }

    private func ping() {
        guard connected else { return }
        link.send(Wire.encode(.ping(t0: Clock.now())), reliable: false)
    }

    /// Runs on the link's queue. Voice and ping replies stay off the main thread.
    nonisolated private func receive(_ data: Data) {
        guard let packet = Wire.decode(data) else { return }
        switch packet {
        case .voice(let seq, let bytes):
            audio.receiveVoice(seq: seq, payload: bytes)
        case .control(.ping(let t0)):
            link.send(Wire.encode(.pong(t0: t0, t1: Clock.now())), reliable: false)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.lastSeen = Clock.now() } }
        case .control(.pong(let t0, let t1)):
            let t2 = Clock.now()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.gotPong(rtt: t2 - t0, offset: t1 - (t0 + t2) / 2) }
            }
        case .control(let c):
            DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(c) } }
        }
    }

    private func handle(_ c: Control) {
        lastSeen = Clock.now()
        switch c {
        case .hello(let id, let name):
            peerID = id
            peerName = name
        case .state(let s):
            receivedState(s)
        case .needTrack(let name):
            if let url = Library.url(for: name) { link.sendFile(url, name: name) }
        case .ping, .pong:
            break
        }
    }

    private func gotPong(rtt: Double, offset: Double) {
        guard connected, rtt >= 0, rtt < 2 else { return }
        lastSeen = Clock.now()
        let first = clockSamples.isEmpty
        clockSamples.append((rtt, offset))
        if clockSamples.count > 10 { clockSamples.removeFirst() }
        if let p = pendingRemote { pendingRemote = nil; receivedState(p) }
        if first { sendState() }   // handshake: newest state wins on both phones
    }

    private func receivedState(_ remote: PlaybackState) {
        guard let off = clockOffset else {
            if pendingRemote.map({ remote.isNewer(than: $0) }) ?? true { pendingRemote = remote }
            return
        }
        let local = remote.shifted(by: -off)
        if local.isNewer(than: state) { apply(local) }
    }

    // MARK: Heartbeat, progress, song end, drift

    private func tick() {
        let now = Clock.now()
        ticks += 1
        if connected && ticks % 4 == 0 { ping() }              // every 2 s
        online = connected && now - lastSeen < 6

        guard duration > 0 else { position = 0; return }
        let pos = state.position(at: now)
        position = min(pos, duration)
        guard state.playing else { return }

        if pos >= duration - 0.05 {
            // The leader advances; the other phone follows (or takes over if the leader is silent).
            if !online || isLeader || pos > duration + 3 { next() }
            return
        }

        if now - lastResync > 5, let actual = audio.musicPosition() {
            lastResync = now
            if abs(actual.position - state.position(at: actual.at)) > 0.05 { apply(state) }
        }
    }
}
