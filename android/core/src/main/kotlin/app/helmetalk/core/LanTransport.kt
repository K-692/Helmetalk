package app.helmetalk.core

import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/** How a phone finds others (Android: NSD/DNS-SD). Calls `found` from any thread. */
interface Discovery {
    fun start(id: String, name: String, emoji: String, tcpPort: Int, found: (id: String, host: String, port: Int) -> Unit)
    fun update(name: String, emoji: String)
    fun stop()
}

/** Someone nearby who pressed Start (shown in the lobby). */
data class Nearby(val id: String, val name: String, val emoji: String)

/** The link the ride session talks through. Callbacks may arrive on any thread. */
interface Link {
    val myID: String
    var onConnection: ((String, Boolean) -> Unit)?
    var onData: ((String, ByteArray) -> Unit)?
    var onResource: ((String, File) -> Unit)?
    var onReceiving: ((String, Long, Long) -> Unit)?      // name, bytes so far, total
    var onNearby: ((List<Nearby>) -> Unit)?
    var onCrew: ((Set<String>) -> Unit)?
    fun start(name: String, emoji: String, crew: Set<String>)
    fun stop()
    fun update(name: String, emoji: String)
    fun connect(ids: List<String>)
    fun setCrew(ids: Set<String>)
    fun send(data: ByteArray, to: List<String>? = null, reliable: Boolean)
    fun sendFile(file: File, name: String, to: String)
    fun drop(id: String)
}

/**
 * Wi-Fi / hotspot link (docs/PROTOCOL.md), compatible with the iPhone app's LanTransport.
 * State is only touched on the single `loop` thread; sockets are read on their own threads.
 */
class LanTransport(
    override val myID: String,
    private val tempDir: File,
    private val discovery: Discovery? = null,
    private val gateways: () -> List<String> = { emptyList() },
    private val tcpPortWanted: Int = TCP_PORT,
    private val udpPortWanted: Int = UDP_PORT,
    private val log: (String) -> Unit = {},
) : Link {
    companion object {
        const val TCP_PORT = 47811
        const val UDP_PORT = 47812
        const val MAX_FRAME = 1 shl 20
        const val CHUNK = 64 * 1024
        const val HELLO: Byte = 0x10
        const val PEERS: Byte = 0x11
        const val JOIN: Byte = 0x12
        const val WIRE: Byte = 0x20
        const val FILE_START: Byte = 0x30
        const val FILE_DATA: Byte = 0x31
        const val FILE_END: Byte = 0x32
        fun now() = System.nanoTime() / 1e9
        fun clean(host: String): String {
            var h = host.removePrefix("/")
            h.indexOf('%').takeIf { it >= 0 }?.let { h = h.substring(0, it) }
            if (h.startsWith("::ffff:")) h = h.removePrefix("::ffff:")
            return h
        }
    }

    override var onConnection: ((String, Boolean) -> Unit)? = null
    override var onData: ((String, ByteArray) -> Unit)? = null
    override var onResource: ((String, File) -> Unit)? = null
    override var onReceiving: ((String, Long, Long) -> Unit)? = null
    override var onNearby: ((List<Nearby>) -> Unit)? = null
    override var onCrew: ((Set<String>) -> Unit)? = null

    private val loop: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "lan-loop").apply { isDaemon = true } }
    @Volatile private var running = false
    private var generation = 0
    private var name = "Rider"
    private var emoji = "🙂"
    private var crew = HashSet<String>()
    private var server: ServerSocket? = null
    private var udp: DatagramSocket? = null
    @Volatile var tcpPort = 0; private set
    @Volatile var udpPort = 0; private set
    private val conns = HashSet<Conn>()
    private val byID = HashMap<String, Conn>()
    private val joined = HashSet<String>()
    private val known = HashMap<String, Pair<String, Int>>()
    private val dialing = HashMap<String, Double>()
    /** Marks our UDP datagrams (announced in HELLO), so senders are known even behind one address. */
    private var token = newToken()
    private fun newToken() = (1..Int.MAX_VALUE).random()

    private inner class Conn(val socket: Socket, val outgoing: Boolean) {
        var id: String? = null
        var name = "Rider"
        var emoji = "🙂"
        var udpPort = 0
        var tcpPort = 0
        var token = 0
        /** When a UDP datagram last arrived from this rider (or when we joined). */
        var lastUdp = now()
        /** When they last sent voice/ping over TCP: they aren't getting our UDP. */
        var theyWantTcp = -100.0
        val host: String = clean(socket.inetAddress.hostAddress ?: "")
        val writer: ExecutorService = Executors.newSingleThreadExecutor { r -> Thread(r, "lan-write").apply { isDaemon = true } }
        var file: FileRx? = null
        @Volatile var closed = false
    }

    private class FileRx(val name: String, val size: Long, val file: File, val out: FileOutputStream) { var got = 0L }

    // MARK: Public

    override fun start(name: String, emoji: String, crew: Set<String>) = post {
        stopAll()
        running = true
        generation++
        token = newToken()
        this.name = name.take(40); this.emoji = emoji
        this.crew = HashSet(crew - myID)
        openServer()
        openUdp()
        discovery?.start(myID, this.name, emoji, tcpPort) { id, host, port ->
            post { if (running && id != myID && byID[id] == null) { known[id] = clean(host) to port; dial(clean(host), port) } }
        }
        val gen = generation
        loop.scheduleWithFixedDelay({ if (running && gen == generation) safely { redial() } }, 1, 2, TimeUnit.SECONDS)
    }

    override fun stop() = post { stopAll() }

    override fun update(name: String, emoji: String) = post {
        this.name = name.take(40); this.emoji = emoji
        if (!running) return@post
        discovery?.update(this.name, emoji)
        byID.values.forEach { sendHello(it) }
    }

    override fun connect(ids: List<String>) = post {
        crew.addAll(ids); crew.remove(myID)
        ids.forEach { id -> byID[id]?.let { join(it) } }
    }

    override fun setCrew(ids: Set<String>) = post { crew = HashSet(ids - myID); joinCrewMembers() }

    override fun send(data: ByteArray, to: List<String>?, reliable: Boolean) = post {
        for (id in to ?: joined.toList()) {
            if (id !in joined) continue
            val c = byID[id] ?: continue
            when {
                reliable -> frame(c, WIRE, data)
                // UDP isn't getting through from them (some hotspots block it): use the TCP link,
                // and keep probing UDP with control packets so we switch back when it works.
                now() - c.lastUdp > 3 || now() - c.theyWantTcp < 3 -> {
                    frame(c, WIRE, data); if (data.isNotEmpty() && data[0] == Wire.CONTROL) datagram(c, data)
                }
                else -> datagram(c, data)
            }
        }
    }

    override fun sendFile(file: File, name: String, to: String) = post {
        val c = byID[to] ?: return@post
        if (to !in joined || !file.isFile) return@post
        frame(c, FILE_START, Json.write(mapOf("name" to name, "size" to file.length())).toByteArray())
        c.writer.execute {
            try {
                FileInputStream(file).use { input ->
                    val buf = ByteArray(CHUNK)
                    while (!c.closed) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        writeFrame(c, FILE_DATA, buf.copyOf(n))
                    }
                }
                writeFrame(c, FILE_END, ByteArray(0))
            } catch (e: Exception) { closeSocket(c) }
        }
    }

    override fun drop(id: String) = post { byID[id]?.let { closeSocket(it) } }

    fun connectedIDs(): Set<String> = runOnLoop { HashSet(joined) }

    // MARK: Server sockets

    private fun openServer() {
        val s = try { ServerSocket().apply { reuseAddress = true; bind(InetSocketAddress(tcpPortWanted)) } }
                catch (e: Exception) { ServerSocket().apply { reuseAddress = true; bind(InetSocketAddress(0)) } }
        server = s
        tcpPort = s.localPort
        log("tcp listening on $tcpPort")
        val gen = generation
        Thread({
            while (running && gen == generation) {
                val sock = try { s.accept() } catch (e: Exception) { break }
                post { if (running && gen == generation) adopt(sock, outgoing = false) else sock.close() }
            }
        }, "lan-accept").apply { isDaemon = true }.start()
    }

    private fun openUdp() {
        val u = try { DatagramSocket(null).apply { reuseAddress = true; bind(InetSocketAddress(udpPortWanted)) } }
                catch (e: Exception) { DatagramSocket(0) }
        udp = u
        udpPort = u.localPort
        val gen = generation
        Thread({
            val buf = ByteArray(2048)
            while (running && gen == generation) {
                val p = DatagramPacket(buf, buf.size)
                try { u.receive(p) } catch (e: Exception) { break }
                if (p.length <= 6 || buf[0] != 0x48.toByte() || buf[1] != 0x54.toByte()) continue
                val tok = (buf[2].toInt() and 0xFF shl 24) or (buf[3].toInt() and 0xFF shl 16) or
                    (buf[4].toInt() and 0xFF shl 8) or (buf[5].toInt() and 0xFF)
                if (tok == 0) continue
                val data = buf.copyOfRange(6, p.length)
                post {
                    val c = byID.values.firstOrNull { it.token == tok } ?: return@post
                    c.lastUdp = now()
                    val id = c.id ?: return@post
                    if (id in joined) onData?.invoke(id, data)
                }
            }
        }, "lan-udp").apply { isDaemon = true }.start()
    }

    // MARK: Dialling

    private fun redial() {
        for ((id, a) in known.toMap()) if (byID[id] == null) dial(a.first, a.second)
        if (byID.isEmpty()) {
            for (g in gateways()) {
                val parts = g.split(':')
                if (parts.size == 2) dial(parts[0], parts[1].toIntOrNull() ?: TCP_PORT) else dial(g, TCP_PORT)
            }
        }
        publishNearby()
    }

    private fun dial(host: String, port: Int) {
        val key = "$host:$port"
        val t = now()
        if ((dialing[key] ?: -100.0) > t - 6) return
        dialing[key] = t
        val gen = generation
        Thread({
            try {
                val sock = Socket()
                sock.tcpNoDelay = true
                sock.keepAlive = true
                sock.connect(InetSocketAddress(host, port), 4000)
                post { if (running && gen == generation) adopt(sock, outgoing = true) else sock.close() }
            } catch (e: Exception) { /* nobody there; tried again later */ }
        }, "lan-dial").apply { isDaemon = true }.start()
    }

    // MARK: Connections

    private fun adopt(sock: Socket, outgoing: Boolean) {
        sock.tcpNoDelay = true
        sock.keepAlive = true
        val c = Conn(sock, outgoing)
        conns.add(c)
        sendHello(c)
        val gen = generation
        Thread({
            try {
                val input = DataInputStream(BufferedInputStream(sock.getInputStream(), 64 * 1024))
                while (!c.closed) {
                    val len = input.readInt()
                    if (len < 1 || len > MAX_FRAME) throw IllegalStateException("bad frame length $len")
                    val type = input.readByte()
                    val payload = ByteArray(len - 1)
                    input.readFully(payload)
                    post { if (gen == generation && !c.closed) safely { handleFrame(c, type, payload) } }
                }
            } catch (e: Exception) { /* closed or broken */ }
            post { closed(c) }
        }, "lan-read").apply { isDaemon = true }.start()
    }

    private fun closed(c: Conn) {
        closeSocket(c)
        if (!conns.remove(c)) return
        c.file?.let { runCatching { it.out.close() }; it.file.delete() }
        c.file = null
        val id = c.id ?: return
        if (byID[id] !== c) return
        byID.remove(id)
        if (joined.remove(id)) onConnection?.invoke(id, false)
        publishNearby()
        gossip()
    }

    private fun closeSocket(c: Conn) {
        if (c.closed) return
        c.closed = true
        runCatching { c.socket.close() }
        c.writer.shutdown()
    }

    private fun handleFrame(c: Conn, type: Byte, p: ByteArray) {
        when (type) {
            HELLO -> hello(c, Json.obj(String(p, Charsets.UTF_8)))
            PEERS -> {
                val peers = Json.obj(String(p, Charsets.UTF_8))["peers"].asList() ?: return
                for (e in peers) {
                    val m = e.asMap() ?: continue
                    val id = m["id"].asString() ?: continue
                    val ip = m["ip"].asString() ?: continue
                    val port = m["tcp"].asLong()?.toInt() ?: continue
                    if (id != myID && port > 0) known[id] = clean(ip) to port
                }
                redial()
            }
            JOIN -> {
                val id = c.id ?: return
                val theirs = (Json.obj(String(p, Charsets.UTF_8))["crew"].asList()?.mapNotNull { it.asString() } ?: emptyList())
                    .toSet() + id - myID
                if (!crew.containsAll(theirs)) { crew.addAll(theirs); onCrew?.invoke(HashSet(crew)) }
                markJoined(id)
                joinCrewMembers()   // their group may include riders we're linked to but haven't joined
            }
            WIRE -> {
                val id = c.id ?: return
                if (isUnreliableKind(p)) c.theyWantTcp = now()
                if (id in joined) onData?.invoke(id, p)
            }
            FILE_START -> {
                val m = Json.obj(String(p, Charsets.UTF_8))
                val n = m["name"].asString() ?: return
                val size = m["size"].asLong() ?: return
                c.file?.let { runCatching { it.out.close() }; it.file.delete() }
                tempDir.mkdirs()
                val f = File(tempDir, "ht-" + UUID.randomUUID())
                c.file = FileRx(n, size, f, FileOutputStream(f))
                onReceiving?.invoke(n, 0, size)
            }
            FILE_DATA -> {
                val f = c.file ?: return
                f.out.write(p)
                f.got += p.size
                onReceiving?.invoke(f.name, f.got, f.size)
            }
            FILE_END -> {
                val f = c.file ?: return
                c.file = null
                runCatching { f.out.close() }
                if (f.got == f.size) onResource?.invoke(f.name, f.file)   // handler copies it synchronously
                f.file.delete()
            }
            else -> {}   // unknown frame types are ignored
        }
    }

    private fun hello(c: Conn, m: Map<String, Any?>) {
        val id = m["id"].asString()
        if (id.isNullOrEmpty() || id == myID) { closeSocket(c); return }   // ourselves (gateway probe on the host)
        c.id = id
        c.name = m["n"].asString() ?: "Rider"
        c.emoji = m["e"].asString() ?: "🙂"
        c.udpPort = m["udp"].asLong()?.toInt() ?: 0
        c.tcpPort = m["tcp"].asLong()?.toInt() ?: 0
        c.token = m["tok"].asLong()?.toInt() ?: 0
        val old = byID[id]
        if (old != null && old !== c) {
            // Two connections to the same rider: keep the one dialled by the smaller id.
            val smaller = minOf(myID, id)
            fun dialer(x: Conn) = if (x.outgoing) myID else id
            if (!(dialer(c) == smaller && dialer(old) != smaller)) { closeSocket(c); return }
            byID[id] = c
            closeSocket(old)   // its close doesn't disconnect: byID already points to the new one
        } else {
            byID[id] = c
        }
        if (c.tcpPort > 0) known[id] = c.host to c.tcpPort
        publishNearby()
        gossip()
        if (id in crew) join(c)
    }

    private fun join(c: Conn) {
        val id = c.id ?: return
        frame(c, JOIN, Json.write(mapOf("crew" to (crew + myID).toList())).toByteArray())
        markJoined(id)
    }

    /** Joins every group member we're linked to but not yet joined with. */
    private fun joinCrewMembers() {
        for ((id, c) in byID) if (id in crew && id !in joined) join(c)
    }

    private fun markJoined(id: String) {
        if (!joined.add(id)) return
        byID[id]?.lastUdp = now()
        onConnection?.invoke(id, true)
        publishNearby()
    }

    private fun sendHello(c: Conn) {
        frame(c, HELLO, Json.write(linkedMapOf("v" to 1, "id" to myID, "n" to name, "e" to emoji,
            "udp" to udpPort, "tcp" to tcpPort, "tok" to token)).toByteArray(Charsets.UTF_8))
    }

    private fun gossip() {
        for (c in byID.values) {
            val list = byID.entries.filter { it.key != c.id }.mapNotNull { (id, o) ->
                val port = known[id]?.second ?: o.tcpPort
                if (port > 0) mapOf("id" to id, "ip" to o.host, "tcp" to port) else null
            }
            frame(c, PEERS, Json.write(mapOf("peers" to list)).toByteArray())
        }
    }

    private fun publishNearby() {
        onNearby?.invoke(byID.values.mapNotNull { c -> c.id?.let { Nearby(it, c.name, c.emoji) } })
    }

    private fun frame(c: Conn, type: Byte, payload: ByteArray) {
        if (c.closed) return
        c.writer.execute { try { writeFrame(c, type, payload) } catch (e: Exception) { closeSocket(c) } }
    }

    /** Writer thread only. */
    private fun writeFrame(c: Conn, type: Byte, payload: ByteArray) {
        val len = payload.size + 1
        val head = byteArrayOf((len ushr 24).toByte(), (len ushr 16).toByte(), (len ushr 8).toByte(), len.toByte(), type)
        val out = c.socket.getOutputStream()
        out.write(head + payload)
        out.flush()
    }

    private fun datagram(c: Conn, data: ByteArray) {
        val u = udp ?: return
        if (c.udpPort <= 0) return
        val d = ByteArray(data.size + 6)
        d[0] = 0x48; d[1] = 0x54
        d[2] = (token ushr 24).toByte(); d[3] = (token ushr 16).toByte(); d[4] = (token ushr 8).toByte(); d[5] = token.toByte()
        System.arraycopy(data, 0, d, 6, data.size)
        try { u.send(DatagramPacket(d, d.size, InetAddress.getByName(c.host), c.udpPort)) } catch (e: Exception) { }
    }

    // MARK: Helpers

    /** Voice, ping or pong: normally sent over UDP, so seeing one on TCP means our UDP isn't arriving. */
    private fun isUnreliableKind(p: ByteArray): Boolean {
        if (p.isEmpty()) return false
        if (p[0] == Wire.VOICE) return true
        if (p[0] != Wire.CONTROL || p.size < 8) return false
        val head = String(p, 1, minOf(10, p.size - 1), Charsets.UTF_8)
        return head.startsWith("{\"ping\"") || head.startsWith("{\"pong\"")
    }

    private fun stopAll() {
        running = false
        generation++
        discovery?.stop()
        runCatching { server?.close() }; server = null
        runCatching { udp?.close() }; udp = null
        val gone = HashSet(joined)
        joined.clear()
        conns.forEach { closeSocket(it) }
        conns.clear(); byID.clear(); dialing.clear()
        gone.forEach { onConnection?.invoke(it, false) }
        publishNearby()
    }

    private fun post(block: () -> Unit) { loop.execute { safely(block) } }

    private fun safely(block: () -> Unit) { try { block() } catch (e: Exception) { log("lan error: $e") } }

    private fun <T> runOnLoop(block: () -> T): T = loop.submit<T> { block() }.get()
}
