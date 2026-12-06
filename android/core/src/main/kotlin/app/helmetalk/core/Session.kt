package app.helmetalk.core

import java.io.File
import kotlin.math.abs
import kotlin.math.roundToLong

/** A rider in your group. */
data class Rider(val id: String, val name: String, val emoji: String)

/** Link quality to a rider, from ping round-trip time and how recently they answered. */
enum class Signal { GOOD, FAIR, POOR }

/** Where the session runs: a single thread (Android: the main thread) plus the clock. */
interface Platform {
    /** Monotonic seconds (Android: elapsedRealtimeNanos / 1e9). */
    fun now(): Double
    fun post(block: () -> Unit)
    fun postDelayed(seconds: Double, block: () -> Unit)
}

/** Plays song files (Android: MediaPlayer). */
interface MusicOut {
    /** Loads the file if needed; returns its duration in seconds, or null if it can't be played. */
    fun prepare(file: File): Double?
    /** Plays from `from` seconds into the song, starting at clock time `at`. */
    fun play(from: Double, at: Double)
    fun stop()
    /** Where the song really is: (seconds into the song, clock time), or null if not playing. */
    fun position(): Pair<Double, Double>?
}

/** The songs on this phone (files whose name is the song id). */
interface SongStore {
    fun list(): List<String>
    fun file(name: String): File?
    /** Copies `src` in as `name`; must finish before returning (the source is deleted after). */
    fun add(src: File, name: String): Boolean
    fun remove(name: String)
}

/** Receives voice from riders (Android: jitter buffers + mixer). */
interface VoiceIn {
    fun receive(from: String, seq: Int, payload: ByteArray)
    fun reset(id: String?)
}

/**
 * One rider's ride: group, link quality, shared music and song hand-off.
 * The same rules as the iPhone app (docs/PROTOCOL.md). Every method runs on the platform thread,
 * except [sendVoice] (audio thread) and link callbacks (posted over).
 */
class Session(
    private val link: Link,
    private val platform: Platform,
    private val music: MusicOut,
    private val store: SongStore,
    private val voice: VoiceIn,
    initialCrew: List<Rider>,
    var riderName: String,
    var riderEmoji: String,
    private val log: (String) -> Unit = {},
) {
    // UI state (read on the platform thread; `onChange` fires after updates)
    var onChange: (() -> Unit)? = null
    var onCrewSaved: ((List<Rider>) -> Unit)? = null
    var crew: List<Rider> = initialCrew; private set
    var nearby: List<Nearby> = emptyList(); private set
    var connectedIDs: Set<String> = emptySet(); private set
    var signals: Map<String, Signal> = emptyMap(); private set
    var state = PlaybackState(); private set
    var songs: List<Song> = emptyList(); private set
    var position = 0.0; private set
    var duration = 0.0; private set
    var notice: String? = null; private set
    var active = false; private set
    var showLobby = false

    val online get() = connectedIDs.isNotEmpty()
    val myID get() = link.myID
    val title: String? get() {
        val t = state.track ?: return null
        return songs.firstOrNull { it.id == t }?.title ?: state.title ?: t.substringBeforeLast('.')
    }
    val queue get() = state.queue

    private class PeerClock(var lastSeen: Double) {
        val samples = ArrayList<Pair<Double, Double>>()   // (rtt, offset)
        var pending: PlaybackState? = null
        val offset: Double? get() = samples.minByOrNull { it.first }?.second
    }

    private val peers = HashMap<String, PeerClock>()
    private val lastDrop = HashMap<String, Double>()
    private val ready = HashSet<String>()
    private var receiving: Triple<String, Long, Long>? = null
    private val requested = HashSet<String>()
    private var lastResync = 0.0
    private var ticks = 0
    private var tickGen = 0
    private var driftStrikes = 0

    private val isLeader get() = connectedIDs.none { it < link.myID }
    fun nameOf(id: String) = crew.firstOrNull { it.id == id }?.name ?: "a rider"

    init {
        link.onConnection = { id, up -> platform.post { linkChanged(id, up) } }
        link.onData = { id, data -> receive(data, id) }
        link.onNearby = { list -> platform.post { nearbyChanged(list) } }
        link.onCrew = { ids -> platform.post { addToCrew(ids.toList()) } }
        link.onReceiving = { name, got, total -> platform.post { receiving = Triple(name, got, total); updateHandoffNotice(); changed() } }
        link.onResource = { name, file ->
            val ok = store.add(file, name)                       // synchronous: the file goes away after
            platform.post { receivedTrack(name, ok) }
        }
        refreshSongs()
    }

    // MARK: Start / stop

    fun startRide(openLobby: Boolean = true) {
        if (active) return
        active = true
        link.start(riderName, riderEmoji, crew.map { it.id }.toSet())
        showLobby = openLobby
        val gen = ++tickGen
        fun loop() { if (active && gen == tickGen) { tick(); platform.postDelayed(0.5) { loop() } } }
        platform.postDelayed(0.5) { loop() }
        changed()
    }

    fun stopRide() {
        if (!active) return
        active = false
        tickGen++
        link.stop()
        music.stop()
        voice.reset(null)
        connectedIDs = emptySet()
        peers.clear()
        signals = emptyMap()
        nearby = emptyList()
        requested.clear()
        showLobby = false
        state = PlaybackState(queue = state.queue)   // fresh; on the next start the group's state wins
        position = 0.0; duration = 0.0; notice = null
        changed()
    }

    fun rename(name: String) {
        val n = name.trim()
        if (n.isEmpty() || n == riderName) return
        riderName = n
        if (active) { link.update(riderName, riderEmoji); sendHello() }
        changed()
    }

    fun setEmoji(e: String) {
        val first = firstGrapheme(e.trim()) ?: return
        riderEmoji = first
        if (active) { link.update(riderName, riderEmoji); sendHello() }
        changed()
    }

    private fun sendHello(to: List<String>? = null) {
        if (!online) return
        link.send(Wire.encode(Control.Hello(link.myID, riderName, riderEmoji, crew.map { it.id })), to, reliable = true)
    }

    // MARK: Lobby and group

    fun connect(ids: List<String>) { addToCrew(ids); link.connect(ids) }

    fun forget(id: String) {
        crew = crew.filter { it.id != id }
        onCrewSaved?.invoke(crew)
        link.setCrew(crew.map { it.id }.toSet())
        changed()
    }

    private fun addToCrew(ids: List<String>) {
        var c = crew
        for (id in ids) {
            if (id == link.myID || c.any { it.id == id }) continue
            val n = nearby.firstOrNull { it.id == id }
            c = c + Rider(id, n?.name ?: "Rider", n?.emoji ?: "🙂")
        }
        if (c != crew) { crew = c; onCrewSaved?.invoke(crew) }
        link.setCrew(crew.map { it.id }.toSet())
        changed()
    }

    private fun nearbyChanged(list: List<Nearby>) {
        nearby = list.sortedBy { it.name.lowercase() }
        val updated = crew.map { r -> list.firstOrNull { it.id == r.id }?.let { r.copy(name = it.name, emoji = it.emoji) } ?: r }
        if (updated != crew) { crew = updated; onCrewSaved?.invoke(crew) }
        changed()
    }

    // MARK: Songs

    fun refreshSongs() {
        songs = store.list().map { Song(it, it.substringBeforeLast('.')) }
        changed()
    }

    fun remove(song: Song) { store.remove(song.id); refreshSongs() }

    // MARK: Music commands (any rider)

    fun togglePlay() {
        if (state.preparing) return   // the song starts by itself once every rider has it
        if (state.track == null) { songs.firstOrNull()?.let { play(it.id) }; return }
        commit(state.track, position = state.positionAt(platform.now()), playing = !state.playing)
    }

    fun seek(seconds: Double) {
        if (state.track == null || state.preparing) return
        val d = if (duration > 0) duration - 1 else seconds
        commit(state.track, position = maxOf(0.0, minOf(seconds, d)), playing = state.playing)
    }

    fun skip(by: Double) = seek(state.positionAt(platform.now()) + by)

    fun next() {
        val first = state.queue.firstOrNull()
        if (first != null) commit(first.id, first.title, 0.0, true, state.queue.drop(1), first.owner)
        else step(1)
    }

    fun previous() {
        if (state.positionAt(platform.now()) > 3 && !state.preparing) commit(state.track, position = 0.0, playing = state.playing)
        else step(-1)
    }

    fun play(id: String) = commit(id, position = 0.0, playing = true)

    fun playNow(song: Song) = commit(song.id, song.title, 0.0, true, state.queue.filter { it.id != song.id }, song.owner)

    fun playNext(song: Song) {
        if (state.track == null) { playNow(song); return }
        updateQueue(listOf(owned(song)) + state.queue.filter { it.id != song.id })
    }

    fun addToQueue(song: Song) {
        if (state.track == null) { playNow(song); return }
        if (state.queue.any { it.id == song.id }) return
        updateQueue(state.queue + owned(song))
    }

    fun removeFromQueue(index: Int) {
        if (index !in state.queue.indices) return
        updateQueue(state.queue.toMutableList().apply { removeAt(index) })
    }

    fun moveInQueue(from: Int, to: Int) {
        val q = state.queue.toMutableList()
        if (from !in q.indices || to !in q.indices) return
        q.add(to, q.removeAt(from))
        updateQueue(q)
    }

    private fun owned(song: Song) =
        if (song.owner == null && store.file(song.id) != null) song.copy(owner = link.myID) else song

    private fun updateQueue(q: List<Song>) {
        val s = state.copy(queue = q)
        if (s == state) return
        apply(s.copy(seq = state.seq + 1, origin = link.myID))
        sendState()
    }

    private fun step(delta: Int) {
        if (songs.isEmpty()) return
        val n = songs.size
        val i = state.track?.let { t -> songs.indexOfFirst { it.id == t }.takeIf { it >= 0 } }?.let { ((it + delta) % n + n) % n } ?: 0
        play(songs[i].id)
    }

    private fun commit(track: String?, title: String? = null, position: Double, playing: Boolean,
                       queue: List<Song>? = null, source: String? = null) {
        val newSong = track != state.track
        // A new song with others connected: hand it to everyone first, then start it together.
        val handoff = newSong && playing && online && track != null
        val lead = if (playing) (if (online) 0.4 else 0.05) else 0.0
        val t = title ?: track?.let { id -> songs.firstOrNull { it.id == id }?.title }
        val src = if (!newSong) state.source
                  else if (track != null && store.file(track) != null) link.myID
                  else source ?: state.queue.firstOrNull { it.id == track }?.owner
        val s = PlaybackState(track, t, if (handoff) 0.0 else position, platform.now() + lead,
            if (handoff) false else playing, state.seq + 1, link.myID, queue ?: state.queue, src, handoff)
        if (handoff) {
            ready.clear()
            val seq = s.seq
            // Don't wait forever for a rider whose download stalls: they join in when done.
            platform.postDelayed(90.0) { if (state.preparing && state.seq == seq) { log("hand-off timed out; starting"); startHandedOffSong() } }
        }
        apply(s)
        sendState()
        if (handoff) checkEveryoneReady()
    }

    // MARK: Song hand-off

    private fun checkEveryoneReady() {
        if (!state.preparing || state.origin != link.myID) return
        val t = state.track ?: return
        updateHandoffNotice()
        if (store.file(t) == null || !ready.containsAll(connectedIDs)) return
        startHandedOffSong()
    }

    private fun startHandedOffSong() {
        val s = state.copy(preparing = false, playing = true, position = 0.0,
            anchor = platform.now() + (if (online) 0.4 else 0.05), seq = state.seq + 1, origin = link.myID)
        apply(s)
        sendState()
    }

    private fun reportHave(track: String) {
        if (!state.preparing || state.track != track || store.file(track) == null) return
        if (state.origin == link.myID) checkEveryoneReady()
        else link.send(Wire.encode(Control.HaveTrack(track)), null, reliable = true)
    }

    private fun updateHandoffNotice() {
        val t = state.track ?: return
        val have = store.file(t) != null
        notice = when {
            !have -> if (!online) "This song isn't on this phone" else buildString {
                append("Getting the song from ${state.source?.let(::nameOf) ?: "your group"}…")
                receiving?.let { (n, got, total) -> if (n == t && total > 0 && got > 0) append(" ${(got * 100 / total)} %") }
            }
            state.preparing -> if (state.source == link.myID) {
                val total = connectedIDs.size
                if (state.origin == link.myID) "Sending the song to riders… ${connectedIDs.intersect(ready).size} of $total ready"
                else "Sending the song to riders…"
            } else "Waiting for everyone to get the song…"
            notice?.let { it.startsWith("Getting the song") || it.startsWith("Sending") || it.startsWith("Waiting for everyone") } == true -> null
            else -> notice
        }
    }

    // MARK: Applying state

    private fun apply(s: PlaybackState, force: Boolean = false) {
        val old = state
        val trackChanged = s.track != old.track
        state = s
        val now = platform.now()
        log("apply seq=${s.seq} from=${s.origin.take(4)} playing=${s.playing} preparing=${s.preparing} track=${s.track} force=$force")
        if (!force && s.track != null && !trackChanged && s.playing == old.playing && s.preparing == old.preparing &&
            abs(s.positionAt(now) - old.positionAt(now)) < 0.05) { changed(); return }   // only the queue changed
        lastResync = now
        if (trackChanged) { duration = 0.0; notice = null; driftStrikes = 0 }
        val track = s.track
        if (track == null) { music.stop(); changed(); return }
        applyLocal(track, s)
        changed()
    }

    private fun applyLocal(track: String, s: PlaybackState) {
        val file = store.file(track)
        if (file == null) { music.stop(); fetch(track); return }
        // Report having the file even if this phone can't play its format, so nobody waits for us.
        if (s.preparing) reportHave(track)
        val d = music.prepare(file)
        if (d == null || d <= 0) { music.stop(); notice = "Can't play this song"; return }
        notice = null
        duration = d
        updateHandoffNotice()
        if (s.playing) {
            val start = maxOf(s.anchor, platform.now() + 0.05)
            music.play(s.positionAt(start), start)
        } else {
            music.stop()
        }
        position = minOf(s.positionAt(platform.now()), d)
    }

    private fun fetch(track: String) {
        updateHandoffNotice()
        if (!online || !requested.add(track)) return
        val from = state.source?.takeIf { it in connectedIDs }
        link.send(Wire.encode(Control.NeedTrack(track)), from?.let { listOf(it) }, reliable = true)
    }

    private fun receivedTrack(name: String, ok: Boolean) {
        requested.remove(name)
        if (receiving?.first == name) receiving = null
        refreshSongs()
        if (state.track == name) { if (ok) apply(state, force = true) else { notice = "Couldn't receive the song"; changed() } }
    }

    /** Re-drives playback after the music player was rebuilt. */
    fun reapply() = apply(state, force = true)

    private fun sendState(to: List<String>? = null, except: String? = null) {
        if (state.seq <= 0) return
        val targets = (to ?: connectedIDs.toList()).filter { it != except }
        if (targets.isEmpty()) return
        link.send(Wire.encode(Control.State(state)), targets, reliable = true)
    }

    // MARK: Peer link

    private fun linkChanged(id: String, up: Boolean) {
        if (!active) return
        log("link ${id.take(4)} ${if (up) "connected" else "disconnected"}")
        if (up) {
            connectedIDs = connectedIDs + id
            peers[id] = PeerClock(platform.now())
            signals = signals + (id to Signal.FAIR)
            addToCrew(listOf(id))
            sendHello(listOf(id))
            for (i in 0 until 5) platform.postDelayed(0.1 * i) { ping(id) }
            updateHandoffNotice()
        } else {
            connectedIDs = connectedIDs - id
            peers.remove(id)
            signals = signals + (id to Signal.POOR)
            voice.reset(id)
            checkEveryoneReady()   // don't keep waiting for a rider who left
        }
        changed()
    }

    private fun ping(id: String) {
        if (id !in connectedIDs) return
        link.send(Wire.encode(Control.Ping(platform.now())), listOf(id), reliable = false)
    }

    /** Microphone frames (audio thread). */
    fun sendVoice(seq: Int, payload: ByteArray) {
        link.send(Wire.voice(seq, payload), null, reliable = false)
    }

    /** Link thread. Voice and ping replies stay off the platform thread. */
    private fun receive(data: ByteArray, id: String) {
        when (val p = Wire.decode(data) ?: return) {
            is Wire.Packet.Voice -> voice.receive(id, p.seq, p.payload)
            is Wire.Packet.Ctl -> when (val c = p.control) {
                is Control.Ping -> {
                    link.send(Wire.encode(Control.Pong(c.t0, platform.now())), listOf(id), reliable = false)
                    platform.post { peers[id]?.lastSeen = platform.now() }
                }
                is Control.Pong -> {
                    val t2 = platform.now()
                    platform.post { gotPong(id, t2 - c.t0, c.t1 - (c.t0 + t2) / 2) }
                }
                else -> platform.post { handle(c, id) }
            }
        }
    }

    private fun handle(c: Control, id: String) {
        peers[id]?.lastSeen = platform.now()
        when (c) {
            is Control.Hello -> {
                addToCrew(listOf(id) + (c.crew ?: emptyList()))
                crew = crew.map { if (it.id == id) it.copy(name = c.name, emoji = c.emoji ?: it.emoji) else it }
                onCrewSaved?.invoke(crew)
                changed()
            }
            is Control.State -> receivedState(c.state, id)
            is Control.NeedTrack -> {
                // Sent by the rider who has the song; if they're not linked to the asker, anyone who has it.
                val f = store.file(c.name) ?: return
                val src = state.source
                if (src == link.myID || src == null || src !in connectedIDs) link.sendFile(f, c.name, id)
            }
            is Control.HaveTrack -> if (state.preparing && state.track == c.name && state.origin == link.myID) {
                ready.add(id); checkEveryoneReady()
            }
            is Control.Ping, is Control.Pong -> {}
        }
    }

    private fun gotPong(id: String, rtt: Double, offset: Double) {
        val p = peers[id] ?: return
        if (rtt < 0 || rtt >= 2) return
        val first = p.samples.isEmpty()
        p.lastSeen = platform.now()
        p.samples.add(rtt to offset)
        if (p.samples.size > 10) p.samples.removeAt(0)
        val pending = p.pending
        p.pending = null
        if (pending != null) receivedState(pending, id)
        if (first) { log("clock offset to ${id.take(4)}: $offset s, rtt ${(rtt * 1000).roundToLong()} ms"); sendState(listOf(id)) }
    }

    private fun receivedState(remote: PlaybackState, id: String) {
        val p = peers[id]
        val off = p?.offset
        if (off == null) {
            if (p != null && (p.pending?.let { remote.isNewerThan(it) } != false)) p.pending = remote
            return
        }
        var local = remote.shifted(-off)                     // their clock → ours
        val now = platform.now()
        if (local.playing && local.anchor > now + 1) local = local.copy(anchor = now + 0.4)
        if (!local.isNewerThan(state)) return
        apply(local)
        sendState(except = id)   // pass it on to riders not linked to the sender
    }

    private fun updateSignals(now: Double) {
        val s = HashMap<String, Signal>()
        for (r in crew) {
            val p = peers[r.id]
            if (r.id !in connectedIDs || p == null) { s[r.id] = Signal.POOR; continue }
            val age = now - p.lastSeen
            if (age > 6 && now - (lastDrop[r.id] ?: 0.0) > 6) {
                lastDrop[r.id] = now
                log("${r.id.take(4)} silent for ${age.toInt()} s, reconnecting")
                link.drop(r.id)
            }
            val rtt = p.samples.takeLast(3).minOfOrNull { it.first } ?: 1.0
            s[r.id] = if (age < 3 && rtt < 0.1) Signal.GOOD else if (age < 6 && rtt < 0.4) Signal.FAIR else Signal.POOR
        }
        if (s != signals) signals = s
    }

    // MARK: Heartbeat, progress, song end, drift

    private fun tick() {
        val now = platform.now()
        ticks++
        if (ticks % 2 == 0) {
            connectedIDs.forEach { ping(it) }
            updateSignals(now)
        }
        val pos = state.positionAt(now)
        position = Math.round(if (duration > 0) minOf(pos, duration) else pos).toDouble()
        if (receiving != null || state.preparing) updateHandoffNotice()
        changed()
        if (!state.playing || state.track == null || duration <= 0) return
        if (pos >= duration - 0.05) {
            if (!online || isLeader || pos > duration + 3) next()
            return
        }
        if (!online || isLeader || now - lastResync <= 5) return
        val actual = music.position() ?: return
        lastResync = now
        if (abs(actual.first - state.positionAt(actual.second)) > 0.08) {
            driftStrikes++
            if (driftStrikes >= 2) { driftStrikes = 0; apply(state, force = true) }
        } else driftStrikes = 0
    }

    private fun changed() { onChange?.invoke() }

    private fun firstGrapheme(s: String): String? {
        if (s.isEmpty()) return null
        val it = java.text.BreakIterator.getCharacterInstance()
        it.setText(s)
        val end = it.next()
        return if (end == java.text.BreakIterator.DONE) s else s.substring(0, end)
    }
}
