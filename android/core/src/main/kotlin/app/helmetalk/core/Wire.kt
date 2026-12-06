package app.helmetalk.core

/** A song: an audio file on a phone. `id` is the file name. `owner` = rider whose phone has the file. */
data class Song(val id: String, val title: String, val artist: String? = null, val owner: String? = null) {
    fun toJson(): Map<String, Any?> = linkedMapOf<String, Any?>("id" to id, "title" to title).apply {
        if (artist != null) put("artist", artist)
        if (owner != null) put("owner", owner)
    }

    companion object {
        fun from(m: Map<String, Any?>): Song? {
            val id = m["id"].asString() ?: return null
            return Song(id, m["title"].asString() ?: id, m["artist"].asString(), m["owner"].asString())
        }
    }
}

/**
 * Shared music state (docs/PROTOCOL.md › PlaybackState). `anchor` is on the clock of the phone
 * holding it; the receiver converts with its measured offset to the sender.
 */
data class PlaybackState(
    val track: String? = null,
    val title: String? = null,
    val position: Double = 0.0,
    val anchor: Double = 0.0,
    val playing: Boolean = false,
    val seq: Long = 0,
    val origin: String = "",
    val queue: List<Song> = emptyList(),
    val source: String? = null,
    val preparing: Boolean = false,
) {
    fun positionAt(t: Double): Double = if (playing) position + maxOf(0.0, t - anchor) else position

    /** Last change wins: higher sequence, then the larger origin id. */
    fun isNewerThan(o: PlaybackState): Boolean = if (seq != o.seq) seq > o.seq else origin > o.origin

    fun shifted(d: Double) = copy(anchor = anchor + d)

    fun toJson(): Map<String, Any?> = linkedMapOf<String, Any?>().apply {
        if (track != null) put("track", track)
        if (title != null) put("title", title)
        put("position", position)
        put("anchor", anchor)
        put("playing", playing)
        put("seq", seq)
        put("origin", origin)
        put("queue", queue.map { it.toJson() })
        if (source != null) put("source", source)
        put("preparing", preparing)
    }

    companion object {
        fun from(m: Map<String, Any?>) = PlaybackState(
            track = m["track"].asString(),
            title = m["title"].asString(),
            position = m["position"].asDouble() ?: 0.0,
            anchor = m["anchor"].asDouble() ?: 0.0,
            playing = m["playing"].asBool() ?: false,
            seq = m["seq"].asLong() ?: 0,
            origin = m["origin"].asString() ?: "",
            queue = m["queue"].asList()?.mapNotNull { it.asMap()?.let(Song::from) } ?: emptyList(),
            source = m["source"].asString(),
            preparing = m["preparing"].asBool() ?: false,
        )
    }
}

/** Control messages, JSON-compatible with the iPhone app (Swift's enum coding). */
sealed class Control {
    data class Hello(val id: String, val name: String, val emoji: String? = null, val crew: List<String>? = null) : Control()
    data class Ping(val t0: Double) : Control()
    data class Pong(val t0: Double, val t1: Double) : Control()
    data class State(val state: PlaybackState) : Control()
    data class NeedTrack(val name: String) : Control()
    data class HaveTrack(val name: String) : Control()

    fun toJson(): String = Json.write(
        when (this) {
            is Hello -> mapOf("hello" to linkedMapOf<String, Any?>("id" to id, "name" to name).apply {
                if (emoji != null) put("emoji", emoji)
                if (crew != null) put("crew", crew)
            })
            is Ping -> mapOf("ping" to mapOf("t0" to t0))
            is Pong -> mapOf("pong" to mapOf("t0" to t0, "t1" to t1))
            is State -> mapOf("state" to mapOf("_0" to state.toJson()))
            is NeedTrack -> mapOf("needTrack" to mapOf("_0" to name))
            is HaveTrack -> mapOf("haveTrack" to mapOf("_0" to name))
        }
    )

    companion object {
        /** Returns null for unknown or malformed messages (newer app versions may add some). */
        fun fromJson(text: String): Control? {
          return try {
            val m = Json.obj(text)
            val (key, body) = m.entries.firstOrNull() ?: return null
            val b = body.asMap() ?: return null
            when (key) {
                "hello" -> Hello(b["id"].asString() ?: return null, b["name"].asString() ?: "Rider",
                    b["emoji"].asString(), b["crew"].asList()?.mapNotNull { it.asString() })
                "ping" -> Ping(b["t0"].asDouble() ?: return null)
                "pong" -> Pong(b["t0"].asDouble() ?: return null, b["t1"].asDouble() ?: return null)
                "state" -> State(PlaybackState.from(b["_0"].asMap() ?: return null))
                "needTrack" -> NeedTrack(b["_0"].asString() ?: return null)
                "haveTrack" -> HaveTrack(b["_0"].asString() ?: return null)
                else -> null
            }
          } catch (e: Exception) { null }
        }
    }
}

/** Wire packets: identical on every link and platform. */
object Wire {
    const val VOICE: Byte = 1
    const val CONTROL: Byte = 2

    sealed class Packet {
        class Voice(val seq: Int, val payload: ByteArray) : Packet()
        class Ctl(val control: Control) : Packet()
    }

    fun encode(c: Control): ByteArray = byteArrayOf(CONTROL) + c.toJson().toByteArray(Charsets.UTF_8)

    fun voice(seq: Int, payload: ByteArray): ByteArray {
        val d = ByteArray(5 + payload.size)
        d[0] = VOICE
        d[1] = (seq ushr 24).toByte(); d[2] = (seq ushr 16).toByte(); d[3] = (seq ushr 8).toByte(); d[4] = seq.toByte()
        System.arraycopy(payload, 0, d, 5, payload.size)
        return d
    }

    fun decode(d: ByteArray): Packet? {
        if (d.isEmpty()) return null
        return when (d[0]) {
            VOICE -> {
                if (d.size <= 5) return null
                val seq = (d[1].toInt() and 0xFF shl 24) or (d[2].toInt() and 0xFF shl 16) or
                    (d[3].toInt() and 0xFF shl 8) or (d[4].toInt() and 0xFF)
                Packet.Voice(seq, d.copyOfRange(5, d.size))
            }
            CONTROL -> Control.fromJson(String(d, 1, d.size - 1, Charsets.UTF_8))?.let { Packet.Ctl(it) }
            else -> null
        }
    }
}

/** G.711 µ-law, bit-identical to the iPhone app. */
object MuLaw {
    fun encode(x: Float): Byte {
        var s = (x.coerceIn(-1f, 1f) * 32767f).toInt()
        val sign = if (s < 0) 0x80 else 0
        if (s < 0) s = -s
        s = minOf(s, 32635) + 0x84
        var exp = 7
        var mask = 0x4000
        while (exp > 0 && (s and mask) == 0) { exp--; mask = mask shr 1 }
        val mantissa = (s shr (exp + 3)) and 0x0F
        return (sign or (exp shl 4) or mantissa).inv().toByte()
    }

    val decodeTable = FloatArray(256) { i ->
        val u = i.inv() and 0xFF
        val exp = (u shr 4) and 7
        val s = ((((u and 0x0F) shl 3) + 0x84) shl exp) - 0x84
        (if (u and 0x80 != 0) -s else s) / 32768f
    }
}
