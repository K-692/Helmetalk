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

/// Glue between the peer link, the audio engine and the UI.
/// Music sync: every phone holds the same PlaybackState (converted to its own clock
/// using a ping-estimated offset per rider) and plays the song itself to match it.
/// The newest change from anyone wins and is passed on, so the whole group follows it.
/// Songs are audio files on the phones; a rider who doesn't have one receives it automatically.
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
    /// Wind and road noise removed from your mic before the others hear it.
    var noiseReduction = UserDefaults.standard.object(forKey: "noiseReduction") as? Bool ?? true {
        didSet { audio.noiseReduction = noiseReduction; UserDefaults.standard.set(noiseReduction, forKey: "noiseReduction") }
    }
    var musicVolume = UserDefaults.standard.object(forKey: "musicVolume") as? Double ?? 0.6 {
        didSet { audio.musicVolume = Float(musicVolume); UserDefaults.standard.set(musicVolume, forKey: "musicVolume") }
    }
    private(set) var songs: [Song] = []
    private(set) var state = PlaybackState()
    var riderEmoji = UserDefaults.standard.string(forKey: "riderEmoji") ?? "🏍️"
    var position: Double = 0
    var duration: Double = 0
    var notice: String?

    var title: String? {
        guard let t = state.track else { return nil }
        return songs.first { $0.id == t }?.title ?? state.title ?? (t as NSString).deletingPathExtension
    }

    // MARK: Internals
    let link = PeerLink()
    let audio = AudioEngine()
    @ObservationIgnored private var peers: [String: PeerClock] = [:]
    @ObservationIgnored private var lastDrop: [String: Double] = [:]
    /// Song hand-off (on the phone that started the song): riders who confirmed they have it.
    @ObservationIgnored private var ready: Set<String> = []
    @ObservationIgnored private var receiving: (name: String, progress: Progress)?
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private var lastResync: Double = 0
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var driftStrikes = 0


    /// The connected phone with the smallest id moves the group to the next song.
    private var isLeader: Bool { !connectedIDs.contains { $0 < link.myID } }
    func name(of id: String) -> String { crew.first { $0.id == id }?.name ?? "a rider" }

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        refreshSongs()

        audio.voiceVolume = Float(voiceVolume)
        audio.musicVolume = Float(musicVolume)
        audio.noiseReduction = noiseReduction
        audio.onMicFrame = { [link] seq, bytes in link.send(Wire.voice(seq: seq, payload: bytes), reliable: false) }
        audio.onRebuilt = { [weak self] in MainActor.assumeIsolated { self?.reapplyLocal() } }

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
        link.onReceiving = { [weak self] name, progress in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receiving = (name, progress); self?.updateHandoffNotice() } }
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
        link.stop()
        audio.stop()
        connectedIDs = []
        peers = [:]
        signals = [:]
        nearby = []
        requested.removeAll()
        showLobby = false
        // Fresh local state (keeps the queue); on the next start the other rider's state wins.
        state = PlaybackState(queue: state.queue)
        position = 0
        duration = 0
        notice = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func becameActive() {
        refreshSongs()
        if active {
            audio.restartIfNeeded()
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
        songs = Library.tracks().map { Song(id: $0, title: ($0 as NSString).deletingPathExtension) }
    }

    func importFiles(_ urls: [URL]) {
        for u in urls { Library.add(u) }
        refreshSongs()
    }

    /// Removes the song file from this iPhone (the other riders keep theirs).
    func remove(_ song: Song) {
        Library.remove(song.id)
        refreshSongs()
    }

    // MARK: Music commands (either phone)

    func togglePlay() {
        guard !state.preparing else { return }   // the song starts by itself once every rider has it
        guard state.track != nil else {
            if let first = songs.first { play(first.id) }
            return
        }
        commit(track: state.track, position: state.position(at: Clock.now()), playing: !state.playing)
    }

    /// Jump to a point in the song (forward or back). Both phones follow.
    func seek(to seconds: Double) {
        guard state.track != nil, !state.preparing else { return }
        let d = duration > 0 ? duration - 1 : seconds
        commit(track: state.track, position: max(0, min(seconds, d)), playing: state.playing)
    }

    func skip(by seconds: Double) { seek(to: state.position(at: Clock.now()) + seconds) }

    var queue: [Song] { state.queue }

    /// Next song: the front of the shared queue, otherwise the next song in the list.
    func next() {
        if let first = state.queue.first {
            commit(track: first.id, title: first.title, position: 0, playing: true,
                   queue: Array(state.queue.dropFirst()), source: first.owner)
        } else {
            step(+1)
        }
    }

    func previous() {
        if state.position(at: Clock.now()) > 3, !state.preparing {
            commit(track: state.track, position: 0, playing: state.playing)
        } else {
            step(-1)
        }
    }

    func play(_ id: String) { commit(track: id, position: 0, playing: true) }

    func playNow(_ song: Song) {
        commit(track: song.id, title: song.title, position: 0, playing: true,
               queue: state.queue.filter { $0.id != song.id }, source: song.owner)
    }

    func playNext(_ song: Song) {
        guard state.track != nil else { playNow(song); return }
        updateQueue([owned(song)] + state.queue.filter { $0.id != song.id })
    }

    func addToQueue(_ song: Song) {
        guard state.track != nil else { playNow(song); return }
        guard !state.queue.contains(where: { $0.id == song.id }) else { return }
        updateQueue(state.queue + [owned(song)])
    }

    /// Songs queued from this phone remember that this phone has the file.
    private func owned(_ song: Song) -> Song {
        var s = song
        if s.owner == nil, Library.url(for: s.id) != nil { s.owner = link.myID }
        return s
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

    /// Changes the shared queue on every phone; playback is untouched.
    private func updateShared(_ change: (inout PlaybackState) -> Void) {
        var s = state
        change(&s)
        guard s != state else { return }
        s.seq += 1
        s.origin = link.myID
        apply(s)
        sendState()
    }

    private func step(_ delta: Int) {
        guard !songs.isEmpty else { return }
        let n = songs.count
        let i = state.track.flatMap { t in songs.firstIndex { $0.id == t } }.map { (($0 + delta) % n + n) % n } ?? 0
        play(songs[i].id)
    }

    private func commit(track: String?, title: String? = nil, position: Double, playing: Bool,
                        queue: [Song]? = nil, source: String? = nil) {
        let newSong = track != state.track
        // A new song with others connected: hand it to everyone first, then start it together.
        let handoff = newSong && playing && online && track != nil
        // Start a little in the future so the other phones receive it in time.
        let lead = playing ? (online ? 0.4 : 0.05) : 0
        let title = title ?? track.flatMap { t in songs.first { $0.id == t }?.title }
        let src: String? = {
            guard newSong else { return state.source }
            if let t = track, Library.url(for: t) != nil { return link.myID }
            return source ?? state.queue.first { $0.id == track }?.owner
        }()
        let s = PlaybackState(track: track, title: title, position: handoff ? 0 : position, anchor: Clock.now() + lead,
                              playing: handoff ? false : playing, seq: state.seq + 1, origin: link.myID,
                              queue: queue ?? state.queue, source: src, preparing: handoff)
        if handoff {
            ready = []
            let seq = s.seq
            // Don't wait forever for a rider whose download stalls: they join in when done.
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.state.preparing, self.state.seq == seq else { return }
                    print("[HT] hand-off timed out; starting")
                    self.startHandedOffSong()
                }
            }
        }
        apply(s)
        sendState()
        if handoff { checkEveryoneReady() }
    }

    // MARK: Song hand-off

    /// On the phone that started the song: once every connected rider (and this phone) has
    /// the file, start it on all phones at the same moment.
    private func checkEveryoneReady() {
        guard state.preparing, state.origin == link.myID, let t = state.track else { return }
        let missing = connectedIDs.subtracting(ready)
        updateHandoffNotice()
        guard Library.url(for: t) != nil || !Library.canStore(t), missing.isEmpty else { return }   // unplayable here: don't hold others up
        startHandedOffSong()
    }

    private func startHandedOffSong() {
        var s = state
        s.preparing = false
        s.playing = true
        s.position = 0
        s.anchor = Clock.now() + (online ? 0.4 : 0.05)
        s.seq += 1
        s.origin = link.myID
        apply(s)
        sendState()
    }

    /// Tells the starter this phone has the song (or now has it).
    private func reportHave(_ track: String) {
        guard state.preparing, state.track == track, Library.url(for: track) != nil else { return }
        if state.origin == link.myID { checkEveryoneReady() }
        else { link.send(Wire.encode(.haveTrack(track)), reliable: true) }   // everyone: the starter may be relayed
    }

    /// "Sending the song…" on the phone that has it, "Getting the song from X… 40 %" on phones
    /// downloading it, "Waiting for everyone…" on phones that already have it.
    private func updateHandoffNotice() {
        guard let t = state.track else { return }
        let have = Library.url(for: t) != nil
        if !have {
            guard online else { notice = "This song isn't on this phone"; return }
            var text = "Getting the song from \(state.source.map(name(of:)) ?? "your group")…"
            if let r = receiving, r.name == t, r.progress.fractionCompleted > 0 {
                text += " \(Int(r.progress.fractionCompleted * 100)) %"
            }
            notice = text
        } else if state.preparing {
            if state.source == link.myID {
                let total = connectedIDs.count
                let done = state.origin == link.myID ? connectedIDs.intersection(ready).count : nil
                notice = "Sending the song to riders…" + (done.map { " \($0) of \(total) ready" } ?? "")
            } else {
                notice = "Waiting for everyone to get the song…"
            }
        } else if notice?.hasPrefix("Getting the song") == true || notice?.hasPrefix("Sending") == true
                    || notice?.hasPrefix("Waiting for everyone") == true {
            notice = nil
        }
    }

    // MARK: Applying state

    /// `force` re-drives playback even if the timeline is unchanged (rebuilds, drift, returning to foreground).
    private func apply(_ s: PlaybackState, force: Bool = false) {
        let old = state
        let trackChanged = s.track != old.track
        state = s
        let now = Clock.now()
        print("[HT] apply seq=\(s.seq) from=\(s.origin.prefix(4)) mine=\(s.origin == link.myID) playing=\(s.playing) pos=\(String(format: "%.1f", s.position(at: now))) track=\(s.track ?? "-") force=\(force)")
        // Nothing a rider did changed playback (only the queue, or a reconnect repeating the same
        // state): leave the player alone.
        if !force, s.track != nil, !trackChanged, s.playing == old.playing,
           abs(s.position(at: now) - old.position(at: now)) < 0.05 { return }
        lastResync = Clock.now()
        if trackChanged { duration = 0; notice = nil; driftStrikes = 0 }
        guard let track = s.track else { audio.stopMusic(); return }
        applyLocal(track, s)
    }

    private func applyLocal(_ track: String, _ s: PlaybackState) {
        guard Library.canStore(track) else {
            // e.g. an Ogg/Opus file from an Android phone: tell the group not to wait for us.
            audio.stopMusic()
            notice = "This song's format can't play on iPhone"
            if s.preparing, s.origin != link.myID { link.send(Wire.encode(.haveTrack(track)), reliable: true) }
            return
        }
        guard let url = Library.url(for: track) else {
            audio.stopMusic(); fetch(track); return
        }
        // Report having the file even if this phone can't play its format, so nobody waits for us.
        if s.preparing { reportHave(track) }
        guard let d = audio.prepare(url), d > 0 else {
            audio.stopMusic(); notice = "Can't play this song"; return
        }
        notice = nil
        duration = d
        updateHandoffNotice()
        if s.playing {
            let start = max(s.anchor, Clock.now() + 0.05)
            audio.playMusic(from: s.position(at: start), at: start)
        } else {
            audio.stopMusic()
        }
        position = min(s.position(at: Clock.now()), d)
    }

    private func reapplyLocal() { apply(state, force: true) }

    /// A song file that isn't on this phone: ask the rider who has it (or everyone).
    private func fetch(_ track: String) {
        updateHandoffNotice()
        guard online, requested.insert(track).inserted else { return }
        let from = state.source.flatMap { connectedIDs.contains($0) ? $0 : nil }
        link.send(Wire.encode(.needTrack(track)), to: from.map { [$0] }, reliable: true)
    }

    private func receivedTrack(_ name: String, ok: Bool) {
        requested.remove(name)
        if receiving?.name == name { receiving = nil }
        refreshSongs()
        if state.track == name { ok ? apply(state, force: true) : (notice = "Couldn't receive the song") }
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
        print("[HT] link \(id.prefix(4)) \(up ? "connected" : "disconnected") at \(String(format: "%.2f", Clock.now()))")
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
            checkEveryoneReady()   // don't keep waiting for a rider who left
        }
        if up { updateHandoffNotice() }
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
            // Sent by the rider who has the song; if they're not linked to the asker, anyone who has it.
            guard let url = Library.url(for: name) else { break }
            if state.source == link.myID || state.source == nil || !connectedIDs.contains(state.source ?? "") {
                link.sendFile(url, name: name, to: id)
            }
        case .haveTrack(let name):
            if state.preparing, state.track == name, state.origin == link.myID {
                ready.insert(id)
                checkEveryoneReady()
            }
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
        if position != shown { position = shown }   // whole seconds: fewer screen updates
        if receiving != nil || state.preparing { updateHandoffNotice() }   // live download progress
        guard state.playing, state.track != nil else { return }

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
