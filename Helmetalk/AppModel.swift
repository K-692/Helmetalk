import AVFoundation
import Observation
import UIKit

/// A rider in your group.
struct Rider: Identifiable, Equatable, Codable {
    let id: String
    var name: String
    var emoji: String
}

/// Link quality to a rider, from ping round-trip time and how recently they answered.
enum Signal { case good, fair, poor }

/// Glue between the peer link, the audio engine, the YouTube player and the UI.
/// Music sync: every phone holds the same PlaybackState (converted to its own clock
/// using a ping-estimated offset per rider) and plays the song itself to match it.
/// The newest change from anyone wins and is passed on, so the whole group follows it.
/// YouTube songs stream on each phone; songs on a phone are sent to those missing them.
@MainActor @Observable
final class AppModel {
    // MARK: UI state
    var riderName = UserDefaults.standard.string(forKey: "riderName") ?? "Rider"
    /// Riders you picked in the lobby (and those who picked you). Kept, so they rejoin by themselves.
    private(set) var crew: [Rider] = {
        guard let d = UserDefaults.standard.data(forKey: "crew"),
              let c = try? JSONDecoder().decode([Rider].self, from: d) else { return [] }
        return c
    }() {
        didSet { if let d = try? JSONEncoder().encode(crew) { UserDefaults.standard.set(d, forKey: "crew") } }
    }
    /// Everyone nearby who pressed Start (for the lobby).
    private(set) var nearby: [PeerLink.Nearby] = []
    private(set) var connectedIDs: Set<String> = []
    private(set) var signals: [String: Signal] = [:]
    var showLobby = false
    var online: Bool { !connectedIDs.isEmpty }
    /// Start/Stop: when false, nothing runs (no mic, no network, no music).
    private(set) var active = false
    var micDenied = false
    var muted = false { didSet { audio.micMuted = muted } }
    var voiceVolume = UserDefaults.standard.object(forKey: "voiceVolume") as? Double ?? 0.8 {
        didSet { audio.voiceVolume = Float(voiceVolume); UserDefaults.standard.set(voiceVolume, forKey: "voiceVolume") }
    }
    var musicVolume = UserDefaults.standard.object(forKey: "musicVolume") as? Double ?? 0.6 {
        didSet { audio.musicVolume = Float(musicVolume); UserDefaults.standard.set(musicVolume, forKey: "musicVolume") }
    }
    private(set) var songs: [Song] = []
    private(set) var state = PlaybackState() {
        didSet {
            guard state.recent != oldValue.recent else { return }
            if let data = try? JSONEncoder().encode(state.recent) { UserDefaults.standard.set(data, forKey: "recent") }
            refreshSongs()
        }
    }
    var riderEmoji = UserDefaults.standard.string(forKey: "riderEmoji") ?? "🏍️"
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
    @ObservationIgnored private var peers: [String: PeerClock] = [:]
    @ObservationIgnored private var lastDrop: [String: Double] = [:]
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private var lastResync: Double = 0
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var started = false
    /// YouTube starts this far ahead of the shared start time to cover seek/load time.
    @ObservationIgnored private let seekLead = 0.3
    @ObservationIgnored private var lastResume: Double = 0
    /// Last position read from the YouTube player: (seconds, read at, playing).
    @ObservationIgnored private var ytTime: (t: Double, at: Double)?
    @ObservationIgnored private var ytPlaying = false
    @ObservationIgnored private var driftStrikes = 0

    private var isForeground: Bool { UIApplication.shared.applicationState == .active }

    /// The connected phone with the smallest id moves the group to the next song.
    private var isLeader: Bool { !connectedIDs.contains { $0 < link.myID } }
    func name(of id: String) -> String { crew.first { $0.id == id }?.name ?? "a rider" }

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        if let data = UserDefaults.standard.data(forKey: "recent") ?? UserDefaults.standard.data(forKey: "youtubeSongs"),
           let saved = try? JSONDecoder().decode([Song].self, from: data) { state.recent = saved }
        refreshSongs()

        audio.voiceVolume = Float(voiceVolume)
        audio.musicVolume = Float(musicVolume)
        audio.onMicFrame = { [link] seq, bytes in link.send(Wire.voice(seq: seq, payload: bytes), reliable: false) }
        audio.onRebuilt = { [weak self] in MainActor.assumeIsolated { self?.reapplyLocal() } }
        youtube.onEvent = { [weak self] e in self?.youtubeEvent(e) }

        link.onConnection = { [weak self] id, up in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.linkChanged(id, up: up) } }
        }
        link.onData = { [weak self] id, data in self?.receive(data, from: id) }
        link.onNearby = { [weak self] list in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.nearbyChanged(list) } }
        }
        link.onCrew = { [weak self] ids in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.addToCrew(Array(ids)) } }
        }
        link.onResource = { [weak self] name, url in
            let ok = Library.add(url, name: name)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receivedTrack(name, ok: ok) } }
        }

        if UserDefaults.standard.bool(forKey: "rideActive") { startRide(openLobby: crew.isEmpty) }
    }

    /// Start: microphone, voice, connection to the other rider and music sync all begin.
    func startRide(openLobby: Bool = true) {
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
        link.start(name: riderName, emoji: riderEmoji, crew: Set(crew.map(\.id)))
        showLobby = openLobby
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
        connectedIDs = []
        peers = [:]
        signals = [:]
        nearby = []
        requested.removeAll()
        showLobby = false
        // Fresh local state (keeps the queue); on the next start the other rider's state wins.
        state = PlaybackState(queue: state.queue, recent: state.recent)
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
        if active { link.update(name: n, emoji: riderEmoji); sendHello() }
    }

    func setEmoji(_ e: String) {
        guard let first = e.trimmingCharacters(in: .whitespacesAndNewlines).first else { return }
        riderEmoji = String(first)
        UserDefaults.standard.set(riderEmoji, forKey: "riderEmoji")
        if active { link.update(name: riderName, emoji: riderEmoji); sendHello() }
    }

    private func sendHello(to ids: [String]? = nil) {
        guard online else { return }
        let hello = Control.hello(id: link.myID, name: riderName, emoji: riderEmoji, crew: crew.map(\.id))
        link.send(Wire.encode(hello), to: ids, reliable: true)
    }

    // MARK: Lobby and group

    /// Lobby "Connect": these riders join your group and stay in it.
    func connect(_ ids: [String]) {
        addToCrew(ids)
        link.connect(ids)
    }

    /// Takes a rider out of your group (they won't be reconnected).
    func forget(_ id: String) {
        crew.removeAll { $0.id == id }
        link.setCrew(Set(crew.map(\.id)))
    }

    private func addToCrew(_ ids: [String]) {
        for id in ids where id != link.myID && !crew.contains(where: { $0.id == id }) {
            let n = nearby.first { $0.id == id }
            crew.append(Rider(id: id, name: n?.name ?? "Rider", emoji: n?.emoji ?? "🙂"))
        }
        link.setCrew(Set(crew.map(\.id)))
    }

    private func nearbyChanged(_ list: [PeerLink.Nearby]) {
        nearby = list
        for n in list {   // keep names and pictures fresh
            if let i = crew.firstIndex(where: { $0.id == n.id }), crew[i].name != n.name || crew[i].emoji != n.emoji {
                crew[i].name = n.name
                crew[i].emoji = n.emoji
            }
        }
    }

    // MARK: Song list

    private func refreshSongs() {
        let local = Library.tracks().map { Song(id: $0, title: ($0 as NSString).deletingPathExtension) }
        songs = state.recent + local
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
        remember(Song(id: id, title: title ?? "YouTube song"))
        guard title == nil, let vid = Song.videoID(id), let fetched = await YouTubeLink.title(for: vid) else { return }
        updateShared { s in
            guard let i = s.recent.firstIndex(where: { $0.id == id }) else { return }
            s.recent[i].title = fetched
        }
    }

    func importFiles(_ urls: [URL]) {
        for u in urls { Library.add(u) }
        refreshSongs()
    }

    func remove(_ song: Song) {
        if song.videoID != nil {
            updateShared { $0.recent.removeAll { $0.id == song.id } }   // removed for both riders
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
        commit(track: state.track, position: currentPosition(), playing: !state.playing)
    }

    /// Jump to a point in the song (forward or back). Both phones follow.
    func seek(to seconds: Double) {
        guard state.track != nil else { return }
        let d = duration > 0 ? duration - 1 : seconds
        commit(track: state.track, position: max(0, min(seconds, d)), playing: state.playing)
    }

    func skip(by seconds: Double) { seek(to: currentPosition() + seconds) }

    /// Where the song really is on this phone. For YouTube that is the player's own time,
    /// which can differ from the shared timeline after buffering.
    private func currentPosition() -> Double { playerTime() ?? state.position(at: Clock.now()) }

    /// The YouTube player's own time, if read recently.
    private func playerTime() -> Double? {
        let now = Clock.now()
        guard isYouTube, let y = ytTime, now - y.at < 2 else { return nil }
        return y.t + (ytPlaying && state.playing ? now - y.at : 0)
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
        if currentPosition() > 3 {
            commit(track: state.track, position: 0, playing: state.playing)
        } else {
            step(-1)
        }
    }

    func play(_ id: String) { commit(track: id, position: 0, playing: true) }

    func playNow(_ song: Song) {
        commit(track: song.id, title: song.title, position: 0, playing: true,
               queue: state.queue.filter { $0.id != song.id })
    }

    func playNext(_ song: Song) {
        guard state.track != nil else { playNow(song); return }
        updateShared { s in
            s.queue = [song] + s.queue.filter { $0.id != song.id }
            s.recent = Self.adding(song, to: s.recent)
        }
    }

    func addToQueue(_ song: Song) {
        guard state.track != nil else { playNow(song); return }
        guard !state.queue.contains(where: { $0.id == song.id }) else { return }
        updateShared { s in
            s.queue.append(song)
            s.recent = Self.adding(song, to: s.recent)
        }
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
    private func updateQueue(_ q: [Song]) { updateShared { $0.queue = q } }

    /// Changes the shared lists (queue, recent songs) on both phones; playback is untouched.
    private func updateShared(_ change: (inout PlaybackState) -> Void) {
        var s = state
        change(&s)
        guard s != state else { return }
        s.seq += 1
        s.origin = link.myID
        apply(s)
        sendState()
    }

    /// Played and queued YouTube songs join the shared recent list (links only).
    private func remember(_ song: Song) {
        guard song.videoID != nil, !state.recent.contains(where: { $0.id == song.id }) else { return }
        updateShared { $0.recent = Self.adding(song, to: $0.recent) }
    }

    /// New songs go on top; songs already listed keep their place so next/previous walk the list.
    private static func adding(_ song: Song, to list: [Song]) -> [Song] {
        guard song.videoID != nil, !list.contains(where: { $0.id == song.id }) else { return list }
        return Array(([song] + list).prefix(50))
    }

    private func step(_ delta: Int) {
        guard !songs.isEmpty else { return }
        let n = songs.count
        let i = state.track.flatMap { t in songs.firstIndex { $0.id == t } }.map { (($0 + delta) % n + n) % n } ?? 0
        play(songs[i].id)
    }

    private func commit(track: String?, title: String? = nil, position: Double, playing: Bool, queue: [Song]? = nil) {
        // Start a little in the future so the other phone receives it in time.
        let lead = playing ? (online ? 0.4 : 0.05) : 0
        let title = title ?? track.flatMap { t in songs.first { $0.id == t }?.title }
        let recent = track.map { Self.adding(Song(id: $0, title: title ?? "YouTube song"), to: state.recent) } ?? state.recent
        let s = PlaybackState(track: track, title: title, position: position, anchor: Clock.now() + lead,
                              playing: playing, seq: state.seq + 1, origin: link.myID, queue: queue ?? state.queue,
                              recent: recent)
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
        print("[HT] apply seq=\(s.seq) from=\(s.origin.prefix(4)) mine=\(s.origin == link.myID) playing=\(s.playing) pos=\(String(format: "%.1f", s.position(at: now))) track=\(s.track ?? "-") force=\(force) yt=\(ytPlaying)")
        // Nothing a rider did changed playback (only the queue, or a reconnect repeating the same
        // state): leave the player alone. YouTube is only moved for a real jump (> 1 s).
        let tolerance = s.track.flatMap(Song.videoID) != nil ? 1.0 : 0.05
        if !force, s.track != nil, !trackChanged, s.playing == old.playing,
           abs(s.position(at: now) - old.position(at: now)) < tolerance { return }
        lastResync = Clock.now()
        if trackChanged { duration = 0; notice = nil; driftStrikes = 0; ytTime = nil; ytPlaying = false }
        audio.keepVoiceSteady = s.track.flatMap(Song.videoID) != nil
        guard let track = s.track else {
            audio.stopMusic(); youtube.pause(); return
        }
        if let vid = Song.videoID(track) {
            audio.stopMusic()
            applyYouTube(vid, s)
            return
        }
        youtube.pause()
        applyLocal(track, s)
    }

    /// YouTube is synced only on events: a new song, play, pause, a jump, or reconnecting.
    /// Between events each phone just plays; nothing re-checks or re-seeks on a timer.
    private func applyYouTube(_ vid: String, _ s: PlaybackState) {
        let now = Clock.now()
        guard s.playing else {
            if youtube.videoID != vid { youtube.load(vid, at: s.position, play: false) }
            else {
                let here = playerTime()
                youtube.pause()
                if here.map({ abs($0 - s.position) >= 1.0 }) ?? true { youtube.seek(s.position) }
            }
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

    /// Starts (or resumes) YouTube at the shared position.
    /// A paused player is always started with a fresh load at that position: this is the same
    /// path as starting a new song, which works on every phone no matter who pressed play.
    /// Seeking a paused web player and calling play from code is what left phones silent.
    private func startYouTube(_ vid: String, attempt: Int = 0) {
        audio.ensureSession()
        let target = state.position(at: Clock.now() + seekLead)
        if youtube.videoID != vid || !ytPlaying || attempt > 0 {
            print("[HT] youtube start \(vid) at \(Int(target))s attempt \(attempt)")
            youtube.load(vid, at: target, play: true)
        } else if let t = playerTime(), abs(t - target) < 1.0 {
            youtube.play()                 // already playing in the right place
        } else {
            youtube.seek(target)           // a jump while playing
            youtube.play()
        }
        // Check it really plays; if not, load it again (twice at most).
        guard attempt < 2 else { return }
        let seq = state.seq
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state.seq == seq, self.state.playing, self.isForeground,
                      !self.ytPlaying, self.state.track.flatMap(Song.videoID) == vid else { return }
                print("[HT] player didn't start, reloading")
                self.startYouTube(vid, attempt: attempt + 1)
            }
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
            ytPlaying = false
        case .playing(let d):
            ytPlaying = true
            if d > 0, abs(duration - d) > 0.5 { duration = d }
            if notice != nil { notice = nil }
            if !state.playing { youtube.pause(); return }
        case .paused:
            ytPlaying = false
            // Paused by iOS or the player itself while we should be playing: resume in sync.
            let now = Clock.now()
            if state.playing, isForeground, now - lastResume > 5, let vid = state.track.flatMap(Song.videoID) {
                lastResume = now
                startYouTube(vid, attempt: 1)   // fresh load at the shared position
            }
        case .ended:
            ytPlaying = false
            guard state.playing else { return }
            if !online || isLeader { next(); return }
            // The other phone moves on; if it doesn't (its player stalled), move on after 10 s.
            let seq = state.seq
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.state.seq == seq, self.state.playing else { return }
                    self.next()
                }
            }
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

    /// A song file that isn't on this phone: ask whoever started it (or everyone).
    private func fetch(_ track: String) {
        if online {
            let from = connectedIDs.contains(state.origin) ? state.origin : nil
            notice = "Getting song from \(from.map(name(of:)) ?? "your group")…"
            if requested.insert(track).inserted {
                link.send(Wire.encode(.needTrack(track)), to: from.map { [$0] }, reliable: true)
            }
        } else {
            notice = "This song isn't on this phone"
        }
    }

    private func receivedTrack(_ name: String, ok: Bool) {
        requested.remove(name)
        refreshSongs()
        if state.track == name { ok ? apply(state, force: true) : (notice = "Couldn't receive song") }
    }

    /// Sends the current state to riders, or all but one. Times are sent on *this* phone's
    /// clock; each receiver converts them to its own clock with its measured offset to us.
    /// (Converting on both ends doubled the clock difference between phones, so a play from
    /// another phone was scheduled seconds or hours away and never started.)
    private func sendState(to ids: [String]? = nil, except: String? = nil) {
        guard state.seq > 0 else { return }
        let targets = (ids ?? Array(connectedIDs)).filter { $0 != except }
        guard !targets.isEmpty else { return }
        link.send(Wire.encode(.state(state)), to: targets, reliable: true)
    }

    // MARK: Peer link

    private func linkChanged(_ id: String, up: Bool) {
        guard active else { return }
        if up {
            connectedIDs.insert(id)
            peers[id] = PeerClock(lastSeen: Clock.now())
            signals[id] = .fair
            addToCrew([id])
            sendHello(to: [id])
            for i in 0..<5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1 * Double(i)) { [weak self] in
                    MainActor.assumeIsolated { self?.ping(id) }
                }
            }
        } else {
            connectedIDs.remove(id)
            peers[id] = nil
            signals[id] = .poor
            audio.resetVoice(id)
        }
    }

    private func ping(_ id: String) {
        guard connectedIDs.contains(id) else { return }
        link.send(Wire.encode(.ping(t0: Clock.now())), to: [id], reliable: false)
    }

    /// Runs on the link's queue. Voice and ping replies stay off the main thread.
    nonisolated private func receive(_ data: Data, from id: String) {
        guard let packet = Wire.decode(data) else { return }
        switch packet {
        case .voice(let seq, let bytes):
            audio.receiveVoice(from: id, seq: seq, payload: bytes)
        case .control(.ping(let t0)):
            link.send(Wire.encode(.pong(t0: t0, t1: Clock.now())), to: [id], reliable: false)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.peers[id]?.lastSeen = Clock.now() } }
        case .control(.pong(let t0, let t1)):
            let t2 = Clock.now()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.gotPong(id, rtt: t2 - t0, offset: t1 - (t0 + t2) / 2) }
            }
        case .control(let c):
            DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(c, from: id) } }
        }
    }

    private func handle(_ c: Control, from id: String) {
        peers[id]?.lastSeen = Clock.now()
        switch c {
        case .hello(_, let name, let emoji, let theirCrew):
            addToCrew([id] + (theirCrew ?? []))
            if let i = crew.firstIndex(where: { $0.id == id }) {
                crew[i].name = name
                if let emoji { crew[i].emoji = emoji }
            }
        case .state(let s):
            receivedState(s, from: id)
        case .needTrack(let name):
            if let url = Library.url(for: name) { link.sendFile(url, name: name, to: id) }
        case .ping, .pong:
            break
        }
    }

    private func gotPong(_ id: String, rtt: Double, offset: Double) {
        guard var p = peers[id], rtt >= 0, rtt < 2 else { return }
        let first = p.samples.isEmpty
        p.lastSeen = Clock.now()
        p.samples.append((rtt, offset))
        if p.samples.count > 10 { p.samples.removeFirst() }
        let pending = p.pending
        p.pending = nil
        peers[id] = p
        if let pending { receivedState(pending, from: id) }
        if first { print("[HT] clock offset to \(id.prefix(4)): \(String(format: "%.3f", offset)) s, rtt \(Int(rtt * 1000)) ms") }
        if first { sendState(to: [id]) }   // handshake: newest state wins on every phone
    }

    private func receivedState(_ remote: PlaybackState, from id: String) {
        guard let off = peers[id]?.offset else {
            if peers[id]?.pending.map({ remote.isNewer(than: $0) }) ?? true { peers[id]?.pending = remote }
            return
        }
        var local = remote.shifted(by: -off)        // their clock → ours
        // A start time can only be a moment ahead (the 0.4 s lead); never wait longer than that.
        if local.playing, local.anchor > Clock.now() + 1 { local.anchor = Clock.now() + 0.4 }
        guard local.isNewer(than: state) else {
            print("[HT] ignored state seq=\(remote.seq) from=\(remote.origin.prefix(4)) (have seq=\(state.seq) from=\(state.origin.prefix(4)))")
            return
        }
        apply(local)
        sendState(except: id)   // pass it on, so riders not directly linked to the sender get it too
    }

    private func updateSignals(now: Double) {
        var s: [String: Signal] = [:]
        for r in crew {
            guard connectedIDs.contains(r.id), let p = peers[r.id] else { s[r.id] = .poor; continue }
            let age = now - p.lastSeen
            // No answer to 6 pings in a row: the link is dead even if iOS hasn't said so yet.
            // Drop it now so reconnecting starts immediately.
            if age > 6, now - (lastDrop[r.id] ?? 0) > 6 {
                lastDrop[r.id] = now
                print("[HT] \(r.id.prefix(4)) silent for \(Int(age)) s, reconnecting")
                link.drop(r.id)
            }
            let rtt = p.samples.suffix(3).map(\.rtt).min() ?? 1
            s[r.id] = age < 3 && rtt < 0.1 ? .good : age < 6 && rtt < 0.4 ? .fair : .poor
        }
        if s != signals { signals = s }
    }

    // MARK: Heartbeat, progress, song end, drift

    private func tick() {
        let now = Clock.now()
        ticks += 1
        if ticks % 2 == 0 {                                     // every second
            audio.ensureSession()                               // voice and music never stay silent
            connectedIDs.forEach(ping)
            updateSignals(now: now)
        }

        let pos = state.position(at: now)
        let shown = (duration > 0 ? min(pos, duration) : pos).rounded()
        if !isYouTube || !state.playing, position != shown { position = shown }   // whole seconds
        guard state.playing, state.track != nil else { return }

        if isYouTube {
            // Read the player's time for the progress bar and for the next play/pause/jump.
            // This never moves the player.
            guard isForeground, ytPlaying else { return }
            let track = state.track
            youtube.currentTime { [weak self] t, at in
                MainActor.assumeIsolated {
                    guard let self, self.state.track == track else { return }
                    self.ytTime = (t, at)
                    let shown = (self.duration > 0 ? min(t, self.duration) : t).rounded()
                    if self.position != shown { self.position = shown }
                }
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
}

/// Per-rider clock and liveness.
private struct PeerClock {
    var lastSeen: Double
    var samples: [(rtt: Double, offset: Double)] = []
    var pending: PlaybackState?
    /// Their clock minus ours, from the lowest-latency recent ping.
    var offset: Double? { samples.min { $0.rtt < $1.rtt }?.offset }
}
