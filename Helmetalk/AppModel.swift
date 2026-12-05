import AVFoundation
import Observation
import UIKit

/// Glue between the peer link, the audio engine, the YouTube player and the UI.
/// Music sync: both phones hold the same PlaybackState (converted to their own clock
/// using a ping-estimated offset) and each plays the song itself to match it.
/// YouTube songs stream on each phone; songs on the phone are sent over if missing.
@MainActor @Observable
final class AppModel {
    // MARK: UI state
    var riderName = UserDefaults.standard.string(forKey: "riderName") ?? "Rider"
    var peerName: String?
    var connected = false
    /// Start/Stop: when false, nothing runs (no mic, no network, no music).
    private(set) var active = false
    var online = false
    var micDenied = false
    var muted = false { didSet { audio.micMuted = muted } }
    var voiceVolume = UserDefaults.standard.object(forKey: "voiceVolume") as? Double ?? 0.8 {
        didSet { audio.voiceVolume = Float(voiceVolume); UserDefaults.standard.set(voiceVolume, forKey: "voiceVolume") }
    }
    var musicVolume = UserDefaults.standard.object(forKey: "musicVolume") as? Double ?? 0.6 {
        didSet { audio.musicVolume = Float(musicVolume); UserDefaults.standard.set(musicVolume, forKey: "musicVolume") }
    }
    private(set) var songs: [Song] = []
    private(set) var state = PlaybackState()
    var position: Double = 0
    var duration: Double = 0
    var notice: String?

    var isYouTube: Bool { state.track.flatMap(Song.videoID) != nil }
    var title: String? {
        guard let t = state.track else { return nil }
        return songs.first { $0.id == t }?.title ?? state.title ?? (t as NSString).deletingPathExtension
    }

    // MARK: Internals
    let link = PeerLink()
    let audio = AudioEngine()
    @ObservationIgnored let youtube = YouTubePlayer()
    @ObservationIgnored private var youtubeSongs: [Song] = []
    @ObservationIgnored private var peerID: String?
    @ObservationIgnored private var lastSeen: Double = 0
    @ObservationIgnored private var clockSamples: [(rtt: Double, offset: Double)] = []
    @ObservationIgnored private var pendingRemote: PlaybackState?
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private var lastResync: Double = 0
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var started = false
    /// How far ahead to seek YouTube so it lands on time; learned from each correction.
    @ObservationIgnored private var seekLead = 0.3
    @ObservationIgnored private var lastResume: Double = 0
    @ObservationIgnored private var ytBuffering = false
    @ObservationIgnored private var seekIssuedAt: Double?
    @ObservationIgnored private var seeksInARow = 0
    @ObservationIgnored private var syncPausedUntil: Double = 0
    @ObservationIgnored private var driftStrikes = 0

    private var isForeground: Bool { UIApplication.shared.applicationState == .active }

    /// Peer clock minus our clock, from the lowest-latency recent ping.
    private var clockOffset: Double? { clockSamples.min { $0.rtt < $1.rtt }?.offset }
    private var isLeader: Bool { peerID.map { link.myID < $0 } ?? true }

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        if let data = UserDefaults.standard.data(forKey: "youtubeSongs"),
           let saved = try? JSONDecoder().decode([Song].self, from: data) { youtubeSongs = saved }
        refreshSongs()

        audio.voiceVolume = Float(voiceVolume)
        audio.musicVolume = Float(musicVolume)
        audio.onMicFrame = { [link] seq, bytes in link.send(Wire.voice(seq: seq, payload: bytes), reliable: false) }
        audio.onRebuilt = { [weak self] in MainActor.assumeIsolated { self?.reapplyLocal() } }
        youtube.onEvent = { [weak self] e in self?.youtubeEvent(e) }

        link.onConnection = { [weak self] up, name in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.linkChanged(up, name: name) } }
        }
        link.onData = { [weak self] data in self?.receive(data) }
        link.onResource = { [weak self] name, url in
            let ok = Library.add(url, name: name)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receivedTrack(name, ok: ok) } }
        }

        if UserDefaults.standard.bool(forKey: "rideActive") { startRide() }
    }

    /// Start: microphone, voice, connection to the other rider and music sync all begin.
    func startRide() {
        guard !active else { return }
        active = true
        UserDefaults.standard.set(true, forKey: "rideActive")
        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.micDenied = !granted
                    if self.active { self.audio.start() }
                }
            }
        }
        link.start(name: riderName)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    /// Stop: closes everything. Mic off, music off, disconnected, nothing running in the background.
    func stopRide() {
        guard active else { return }
        active = false
        UserDefaults.standard.set(false, forKey: "rideActive")
        timer?.invalidate()
        timer = nil
        youtube.pause()
        link.stop()
        audio.stop()
        linkChanged(false, name: nil)
        peerName = nil
        // Fresh local state (keeps the queue); on the next start the other rider's state wins.
        var s = PlaybackState()
        s.queue = state.queue
        state = s
        position = 0
        duration = 0
        notice = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func becameActive() {
        refreshSongs()
        if active {
            audio.restartIfNeeded()
            if isYouTube { apply(state, force: true) }   // iOS pauses web video in the background
        }
    }

    func rename(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != riderName else { return }
        riderName = n
        UserDefaults.standard.set(n, forKey: "riderName")
        if active { link.start(name: n) }
    }

    // MARK: Song list

    private func refreshSongs() {
        let local = Library.tracks().map { Song(id: $0, title: ($0 as NSString).deletingPathExtension) }
        songs = youtubeSongs + local
    }

    private func saveYouTubeSongs() {
        if let data = try? JSONEncoder().encode(youtubeSongs) { UserDefaults.standard.set(data, forKey: "youtubeSongs") }
        refreshSongs()
    }

    /// Adds a YouTube / YouTube Music link. Returns false if it isn't a video link.
    @discardableResult
    func addYouTube(_ text: String) async -> Bool {
        guard let id = YouTubeLink.videoID(from: text) else {
            notice = "That isn't a YouTube or YouTube Music song link"
            return false
        }
        await addYouTubeSong(id: "yt:" + id, title: nil)
        return true
    }

    private func addYouTubeSong(id: String, title: String?) async {
        if !youtubeSongs.contains(where: { $0.id == id }) {
            youtubeSongs.insert(Song(id: id, title: title ?? "YouTube song"), at: 0)
            saveYouTubeSongs()
        }
        guard title == nil, let vid = Song.videoID(id), let fetched = await YouTubeLink.title(for: vid),
              let i = youtubeSongs.firstIndex(where: { $0.id == id }) else { return }
        youtubeSongs[i].title = fetched
        saveYouTubeSongs()
    }

    func importFiles(_ urls: [URL]) {
        for u in urls { Library.add(u) }
        refreshSongs()
    }

    func remove(_ song: Song) {
        if song.videoID != nil {
            youtubeSongs.removeAll { $0.id == song.id }
            saveYouTubeSongs()
        } else {
            Library.remove(song.id)
            refreshSongs()
        }
    }

    // MARK: Music commands (either phone)

    func togglePlay() {
        guard state.track != nil else {
            if let first = songs.first { play(first.id) }
            return
        }
        commit(track: state.track, position: state.position(at: Clock.now()), playing: !state.playing)
    }

    var queue: [Song] { state.queue }

    /// Next song: the front of the shared queue, otherwise the next song in the list.
    func next() {
        if let first = state.queue.first {
            commit(track: first.id, title: first.title, position: 0, playing: true, queue: Array(state.queue.dropFirst()))
        } else {
            step(+1)
        }
    }

    func previous() {
        if state.position(at: Clock.now()) > 3 {
            commit(track: state.track, position: 0, playing: state.playing)
        } else {
            step(-1)
        }
    }

    func play(_ id: String) { commit(track: id, position: 0, playing: true) }

    func playNow(_ song: Song) {
        remember(song)
        commit(track: song.id, title: song.title, position: 0, playing: true,
               queue: state.queue.filter { $0.id != song.id })
    }

    func playNext(_ song: Song) {
        remember(song)
        guard state.track != nil else { playNow(song); return }
        updateQueue([song] + state.queue.filter { $0.id != song.id })
    }

    func addToQueue(_ song: Song) {
        remember(song)
        guard state.track != nil else { playNow(song); return }
        guard !state.queue.contains(where: { $0.id == song.id }) else { return }
        updateQueue(state.queue + [song])
    }

    func removeFromQueue(at offsets: IndexSet) {
        var q = state.queue
        q.remove(atOffsets: offsets)
        updateQueue(q)
    }

    func moveInQueue(from source: IndexSet, to destination: Int) {
        var q = state.queue
        q.move(fromOffsets: source, toOffset: destination)
        updateQueue(q)
    }

    /// Changes only the queue: playback carries on untouched on both phones.
    private func updateQueue(_ q: [Song]) {
        var s = state
        s.queue = q
        s.seq += 1
        s.origin = link.myID
        apply(s)
        sendState()
    }

    /// Searched songs join the song list so they can be found again.
    private func remember(_ song: Song) {
        guard song.videoID != nil, !youtubeSongs.contains(where: { $0.id == song.id }) else { return }
        youtubeSongs.insert(song, at: 0)
        saveYouTubeSongs()
    }

    private func step(_ delta: Int) {
        guard !songs.isEmpty else { return }
        let n = songs.count
        let i = state.track.flatMap { t in songs.firstIndex { $0.id == t } }.map { (($0 + delta) % n + n) % n } ?? 0
        play(songs[i].id)
    }

    private func commit(track: String?, title: String? = nil, position: Double, playing: Bool, queue: [Song]? = nil) {
        // Start a little in the future so the other phone receives it in time.
        let lead = playing ? (connected ? 0.4 : 0.05) : 0
        let title = title ?? track.flatMap { t in songs.first { $0.id == t }?.title }
        let s = PlaybackState(track: track, title: title, position: position, anchor: Clock.now() + lead,
                              playing: playing, seq: state.seq + 1, origin: link.myID, queue: queue ?? state.queue)
        apply(s)
        sendState()
    }

    // MARK: Applying state

    /// `force` re-drives playback even if the timeline is unchanged (rebuilds, drift, returning to foreground).
    private func apply(_ s: PlaybackState, force: Bool = false) {
        let old = state
        let trackChanged = s.track != old.track
        state = s
        let now = Clock.now()
        if !force, s.track != nil, !trackChanged, s.playing == old.playing,
           abs(s.position(at: now) - old.position(at: now)) < 0.05 { return }   // only the queue changed
        lastResync = Clock.now()
        if trackChanged { duration = 0; notice = nil; seeksInARow = 0; syncPausedUntil = 0; driftStrikes = 0 }
        audio.keepVoiceSteady = s.track.flatMap(Song.videoID) != nil
        guard let track = s.track else {
            audio.stopMusic(); youtube.pause(); return
        }
        if let vid = Song.videoID(track) {
            audio.stopMusic()
            applyYouTube(vid, s, continuing: !force && !trackChanged && old.playing && s.playing)
            if !songs.contains(where: { $0.id == track }) {
                Task { await addYouTubeSong(id: track, title: s.title) }
            }
            for song in s.queue where song.videoID != nil && !songs.contains(where: { $0.id == song.id }) {
                remember(song)
            }
            return
        }
        youtube.pause()
        applyLocal(track, s)
    }

    private func applyYouTube(_ vid: String, _ s: PlaybackState, continuing: Bool) {
        let now = Clock.now()
        // Same song keeps playing and only the timeline moved (the other phone re-synced):
        // don't seek now; the next sync check seeks only if this phone is really off.
        if continuing && youtube.videoID == vid {
            lastResync = now - 10
            return
        }
        guard s.playing else {
            if youtube.videoID != vid { youtube.load(vid, at: s.position, play: false) }
            else { youtube.pause(); youtube.seek(s.position) }
            return
        }
        // Wait for a start time in the future, then start slightly ahead to cover seek time.
        let wait = s.anchor - now - seekLead
        if wait > 0.02 {
            let seq = s.seq
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.state.seq == seq, self.state.playing else { return }
                    self.startYouTube(vid)
                }
            }
        } else {
            startYouTube(vid)
        }
    }

    private func startYouTube(_ vid: String) {
        let target = state.position(at: Clock.now() + seekLead)
        if youtube.videoID != vid {
            youtube.load(vid, at: target, play: true)
        } else {
            youtube.seek(target)
            youtube.play()
        }
    }

    private func applyLocal(_ track: String, _ s: PlaybackState) {
        guard let url = Library.url(for: track) else {
            audio.stopMusic(); fetch(track); return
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

    private func reapplyLocal() { if !isYouTube { apply(state, force: true) } }

    private func youtubeEvent(_ e: YouTubePlayer.Event) {
        print("[HT] youtube \(e)")
        guard isYouTube else { return }
        switch e {
        case .buffering:
            ytBuffering = true
        case .playing(let d):
            ytBuffering = false
            if let t = seekIssuedAt {
                // How long a seek really takes on this connection: start that far ahead next time.
                seekLead = min(4, max(0.1, 0.6 * seekLead + 0.4 * (Clock.now() - t)))
                seekIssuedAt = nil
            }
            if d > 0, abs(duration - d) > 0.5 { duration = d }
            if notice != nil { notice = nil }
            if !state.playing { youtube.pause(); return }
            lastResync = Clock.now()   // let playback settle ~4 s before checking sync
        case .paused:
            // Paused by iOS or the player itself while we should be playing: resume in sync.
            let now = Clock.now()
            if state.playing, isForeground, now - lastResume > 5 {
                lastResume = now
                youtube.play()
            }
        case .ended:
            if state.playing && (!online || isLeader) { next() }
        case .error(let code):
            notice = [101, 150, 152].contains(code)
                ? "The owner doesn't allow this video in other apps. Try another upload of the song."
                : "Couldn't play this video (check the internet connection)"
            let seq = state.seq
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.state.seq == seq, self.state.playing, !self.online || self.isLeader else { return }
                    self.next()
                }
            }
        }
    }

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
        refreshSongs()
        if state.track == name { ok ? apply(state, force: true) : (notice = "Couldn't receive song") }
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
        let isOnline = connected && now - lastSeen < 6
        if online != isOnline { online = isOnline }

        let pos = state.position(at: now)
        let shown = (duration > 0 ? min(pos, duration) : pos).rounded()
        if position != shown { position = shown }   // whole seconds: fewer screen updates
        guard state.playing, state.track != nil else { return }

        if isYouTube {
            if !isForeground {
                if duration > 0, pos > duration + 4, !online || isLeader { next() }
                return
            }
            if duration > 0, pos > duration + 4, !online || isLeader { next(); return }  // missed "ended"
            guard !ytBuffering, now - lastResync > 4 else { return }
            lastResync = now
            let track = state.track
            youtube.currentTime { [weak self] t, at in
                MainActor.assumeIsolated { self?.correctYouTube(t, at: at, track: track) }
            }
            return
        }

        guard duration > 0 else { return }
        if pos >= duration - 0.05 {
            // The leader advances; the other phone follows (or takes over if the leader is silent).
            if !online || isLeader || pos > duration + 3 { next() }
            return
        }
        // Song files: alone or as the leader the player *is* the timing, so never re-sync;
        // the other phone re-syncs only for an offset seen twice in a row.
        guard online, !isLeader, now - lastResync > 5, let actual = audio.musicPosition() else { return }
        lastResync = now
        if abs(actual.position - state.position(at: actual.at)) > 0.08 {
            driftStrikes += 1
            if driftStrikes >= 2 { driftStrikes = 0; apply(state, force: true) }
        } else {
            driftStrikes = 0
        }
    }

    /// YouTube streams can stall to buffer, so the player is never forced to a fixed clock:
    /// - alone, or the leader: the shared timeline follows this player (no seeking at all);
    ///   the leader shares the corrected timeline so the other phone can follow.
    /// - the other phone: seeks only when more than 1 s off, learning how long a seek takes.
    private func correctYouTube(_ t: Double, at: Double, track: String?) {
        guard state.playing, state.track == track else { return }
        let error = t - state.position(at: at)          // > 0: ahead
        if !online || isLeader {
            guard abs(error) > 0.4 else { return }
            var s = state
            s.position = t
            s.anchor = at
            if online {
                s.seq += 1
                s.origin = link.myID
                state = s
                sendState()
            } else {
                state = s
            }
            return
        }
        let now = Clock.now()
        guard abs(error) > 1.0 else { seeksInARow = 0; return }
        guard now >= syncPausedUntil else { return }
        // If seeking keeps failing to settle (slow network), stop chasing for a while
        // instead of looping over the same part of the song.
        if seeksInARow >= 3 { seeksInARow = 0; syncPausedUntil = now + 30; return }
        seeksInARow += 1
        seekIssuedAt = now
        youtube.seek(state.position(at: now + seekLead))
    }
}
