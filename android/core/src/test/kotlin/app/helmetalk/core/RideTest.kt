package app.helmetalk.core

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Two (or three) complete rides over real sockets on this computer. */
class RideTest {
    private val cleanup = CopyOnWriteArrayList<() -> Unit>()
    @After fun tearDown() { cleanup.forEach { runCatching { it() } } }

    private fun waitFor(what: String, seconds: Double = 10.0, ok: () -> Boolean) {
        val end = System.nanoTime() + (seconds * 1e9).toLong()
        while (System.nanoTime() < end) { if (ok()) return; Thread.sleep(20) }
        throw AssertionError("timed out waiting for: $what")
    }

    fun waitForPublic(what: String, seconds: Double, ok: () -> Boolean) = waitFor(what, seconds, ok)

    class TestPlatform : Platform {
        val exec = Executors.newSingleThreadScheduledExecutor()
        override fun now() = System.nanoTime() / 1e9
        override fun post(block: () -> Unit) { exec.execute(block) }
        override fun postDelayed(seconds: Double, block: () -> Unit) { exec.schedule(block, (seconds * 1000).toLong(), TimeUnit.MILLISECONDS) }
        fun <T> on(block: () -> T): T = exec.submit<T> { block() }.get()
    }

    class FakeMusic(val p: Platform) : MusicOut {
        @Volatile var playingFrom: Pair<Double, Double>? = null
        override fun prepare(file: File) = 200.0
        override fun play(from: Double, at: Double) { playingFrom = from to at }
        override fun stop() { playingFrom = null }
        override fun position() = playingFrom?.let { (from, at) -> from + maxOf(0.0, p.now() - at) to p.now() }
    }

    class DirStore(val dir: File) : SongStore {
        override fun list() = dir.listFiles()?.map { it.name }?.sorted() ?: emptyList()
        override fun file(name: String) = File(dir, name).takeIf { it.isFile }
        override fun add(src: File, name: String) = runCatching { src.copyTo(File(dir, name), overwrite = true); true }.getOrDefault(false)
        override fun remove(name: String) { File(dir, name).delete() }
    }

    class Voices : VoiceIn {
        val got = ConcurrentHashMap<String, Int>()
        override fun receive(from: String, seq: Int, payload: ByteArray) { got.merge(from, 1, Int::plus) }
        override fun reset(id: String?) {}
    }

    inner class Phone(val id: String, tcp: Int, udp: Int, discovery: Discovery?, gateways: () -> List<String> = { emptyList() }) {
        val dir: File = Files.createTempDirectory("ht-$id").toFile()
        val platform = TestPlatform()
        val music = FakeMusic(platform)
        val voices = Voices()
        val link = LanTransport(id, File(dir, "tmp"), discovery, gateways, tcpPortWanted = tcp, udpPortWanted = udp,
            log = { println("[$id] $it") })
        val songs = File(dir, "songs").apply { mkdirs() }
        val session = Session(link, platform, music, DirStore(songs), voices, emptyList(), "Rider $id", "😎")
        init { cleanup.add { platform.on { session.stopRide() }; platform.exec.shutdownNow(); dir.deleteRecursively() } }
    }

    /** Discovery stand-in: every phone "finds" the others on 127.0.0.1. */
    class Registry {
        val entries = ConcurrentHashMap<String, Int>()
        val listeners = CopyOnWriteArrayList<(String, String, Int) -> Unit>()
        fun discovery() = object : Discovery {
            override fun start(id: String, name: String, emoji: String, tcpPort: Int, found: (String, String, Int) -> Unit) {
                listeners.add(found)
                entries.forEach { (oid, port) -> found(oid, "127.0.0.1", port) }
                entries[id] = tcpPort
                listeners.forEach { it(id, "127.0.0.1", tcpPort) }
            }
            override fun update(name: String, emoji: String) {}
            override fun stop() {}
        }
    }

    @Test fun lobbyConnectVoiceAndSyncedPlayback() {
        val reg = Registry()
        // Different ports per phone, since they share one computer.
        val a = Phone("A", 0, 0, reg.discovery())
        val b = Phone("B", 0, 0, reg.discovery())
        a.platform.on { a.session.startRide() }
        b.platform.on { b.session.startRide() }

        waitFor("lobby shows each other") {
            a.platform.on { a.session.nearby.any { it.id == "B" } } && b.platform.on { b.session.nearby.any { it.id == "A" } }
        }
        assertTrue(a.platform.on { a.session.connectedIDs.isEmpty() })   // seen, not yet joined

        a.platform.on { a.session.connect(listOf("B")) }
        waitFor("joined both ways") {
            a.platform.on { "B" in a.session.connectedIDs } && b.platform.on { "A" in b.session.connectedIDs }
        }
        assertTrue(b.platform.on { b.session.crew.any { it.id == "A" && it.name == "Rider A" } })

        // Voice over UDP.
        repeat(20) { a.session.sendVoice(it, ByteArray(160) { 0x7F }) }
        waitFor("voice arrives") { (b.voices.got["A"] ?: 0) >= 15 }

        // Clock offsets need a ping first.
        waitFor("signals measured") { a.platform.on { a.session.signals["B"] } == Signal.GOOD }

        // B has no songs; A plays its song: hand-off, then both play together.
        File(a.songs, "Song.mp3").writeBytes(ByteArray(300_000) { (it % 251).toByte() })
        a.platform.on { a.session.refreshSongs(); a.session.playNow(Song("Song.mp3", "Song")) }
        assertTrue("A waits while B gets the song", a.platform.on { a.session.state.preparing && a.music.playingFrom == null })
        waitFor("B received the file") { File(b.songs, "Song.mp3").length() == 300_000L }
        waitFor("both playing") { a.music.playingFrom != null && b.music.playingFrom != null }
        assertEquals(false, b.platform.on { b.session.state.preparing })

        // B pauses; A follows. B resumes; A follows.
        Thread.sleep(500)
        b.platform.on { b.session.togglePlay() }
        waitFor("A paused") { a.music.playingFrom == null }
        b.platform.on { b.session.togglePlay() }
        waitFor("A resumed") { a.music.playingFrom != null }
        val pa = a.music.position()!!.first
        val pb = b.music.position()!!.first
        assertTrue("positions in sync (a=$pa b=$pb)", abs(pa - pb) < 0.15)
    }

    @Test fun rejoinsAutomaticallyAfterDrop() {
        val reg = Registry()
        val a = Phone("A", 0, 0, reg.discovery())
        val b = Phone("B", 0, 0, reg.discovery())
        a.platform.on { a.session.startRide() }
        b.platform.on { b.session.startRide() }
        waitFor("lobby") { a.platform.on { a.session.nearby.any { it.id == "B" } } }
        a.platform.on { a.session.connect(listOf("B")) }
        waitFor("joined") { b.platform.on { "A" in b.session.connectedIDs } }
        a.link.drop("B")
        waitFor("dropped") { a.platform.on { "B" !in a.session.connectedIDs } }
        waitFor("rejoined by itself", 15.0) {
            a.platform.on { "B" in a.session.connectedIDs } && b.platform.on { "A" in b.session.connectedIDs }
        }
    }

    @Test fun threeRidersMeshAndHandOffWaitsForAll() {
        val reg = Registry()
        val a = Phone("A", 0, 0, reg.discovery())
        val b = Phone("B", 0, 0, reg.discovery())
        val c = Phone("C", 0, 0, reg.discovery())
        listOf(a, b, c).forEach { p -> p.platform.on { p.session.startRide() } }
        waitFor("lobby has everyone") { a.platform.on { a.session.nearby.size == 2 } }
        a.platform.on { a.session.connect(listOf("B", "C")) }
        waitFor("everyone joined everyone") {
            listOf(a, b, c).all { p -> p.platform.on { p.session.connectedIDs.size == 2 } }
        }
        waitFor("clocks") { listOf(a, b, c).all { p -> p.platform.on { p.session.signals.values.all { it == Signal.GOOD } } } }
        File(b.songs, "Big.mp3").writeBytes(ByteArray(2_000_000) { it.toByte() })
        b.platform.on { b.session.refreshSongs(); b.session.playNow(Song("Big.mp3", "Big")) }
        waitFor("everyone playing", 20.0) { listOf(a, b, c).all { it.music.playingFrom != null } }
        assertEquals(2_000_000L, File(a.songs, "Big.mp3").length())
        assertEquals(2_000_000L, File(c.songs, "Big.mp3").length())
    }

    private fun abs(x: Double) = Math.abs(x)
}
