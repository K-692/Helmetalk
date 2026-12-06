package app.helmetalk.core

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Fixtures printed by the iPhone app's own encoder (Swift JSONEncoder, sorted keys). */
class WireTest {
    private val swiftHello = """{"hello":{"crew":["B2"],"emoji":"😎","id":"A1","name":"Krish"}}"""
    private val swiftHelloMin = """{"hello":{"id":"A1","name":"Krish"}}"""
    private val swiftPing = """{"ping":{"t0":12.5}}"""
    private val swiftPong = """{"pong":{"t0":12.5,"t1":99.25}}"""
    private val swiftState = """{"state":{"_0":{"anchor":1000.25,"origin":"A1","playing":true,"position":12.5,"preparing":false,"queue":[{"id":"Tum Hi Ho.mp3","owner":"A1","title":"Tum Hi Ho"}],"seq":7,"source":"A1","title":"Tum Hi Ho","track":"Tum Hi Ho.mp3"}}}"""
    private val swiftStateMin = """{"state":{"_0":{"anchor":1000.25,"origin":"A1","playing":true,"position":12.5,"preparing":false,"queue":[],"seq":7,"track":"Tum Hi Ho.mp3"}}}"""
    private val swiftNeed = """{"needTrack":{"_0":"Tum Hi Ho.mp3"}}"""
    private val swiftHave = """{"haveTrack":{"_0":"Tum Hi Ho.mp3"}}"""

    private val fullState = PlaybackState("Tum Hi Ho.mp3", "Tum Hi Ho", 12.5, 1000.25, true, 7, "A1",
        listOf(Song("Tum Hi Ho.mp3", "Tum Hi Ho", owner = "A1")), "A1", false)

    @Test fun decodesEveryIPhoneMessage() {
        assertEquals(Control.Hello("A1", "Krish", "😎", listOf("B2")), Control.fromJson(swiftHello))
        assertEquals(Control.Hello("A1", "Krish", null, null), Control.fromJson(swiftHelloMin))
        assertEquals(Control.Ping(12.5), Control.fromJson(swiftPing))
        assertEquals(Control.Pong(12.5, 99.25), Control.fromJson(swiftPong))
        assertEquals(Control.State(fullState), Control.fromJson(swiftState))
        assertEquals(Control.State(PlaybackState("Tum Hi Ho.mp3", null, 12.5, 1000.25, true, 7, "A1")), Control.fromJson(swiftStateMin))
        assertEquals(Control.NeedTrack("Tum Hi Ho.mp3"), Control.fromJson(swiftNeed))
        assertEquals(Control.HaveTrack("Tum Hi Ho.mp3"), Control.fromJson(swiftHave))
    }

    @Test fun encodesTheSameJsonAsTheIPhone() {
        // Same keys and values (key order doesn't matter to JSON decoders).
        val pairs = listOf(
            Control.Hello("A1", "Krish", "😎", listOf("B2")) to swiftHello,
            Control.Hello("A1", "Krish") to swiftHelloMin,
            Control.Ping(12.5) to swiftPing,
            Control.Pong(12.5, 99.25) to swiftPong,
            Control.State(fullState) to swiftState,
            Control.NeedTrack("Tum Hi Ho.mp3") to swiftNeed,
            Control.HaveTrack("Tum Hi Ho.mp3") to swiftHave,
        )
        for ((c, swift) in pairs) assertEquals(Json.parse(swift), Json.parse(c.toJson()))
    }

    @Test fun integersStayIntegers() {
        // Swift decodes `seq` as Int: it must not be written as 7.0
        assertTrue(Control.State(fullState).toJson().contains("\"seq\":7,"))
        assertTrue(Json.write(mapOf("p" to 0.0)) == """{"p":0}""")
    }

    @Test fun voicePacketMatchesIPhoneBytes() {
        val d = Wire.voice(258, byteArrayOf(0xFF.toByte(), 0x7F, 0x00))
        assertEquals("0100000102ff7f00", d.joinToString("") { "%02x".format(it) })
        val p = Wire.decode(d) as Wire.Packet.Voice
        assertEquals(258, p.seq)
        assertArrayEquals(byteArrayOf(0xFF.toByte(), 0x7F, 0x00), p.payload)
    }

    @Test fun muLawMatchesIPhone() {
        assertEquals(143, MuLaw.encode(0.5f).toInt() and 0xFF)
        assertEquals(31, MuLaw.encode(-0.25f).toInt() and 0xFF)
        assertEquals(255, MuLaw.encode(0f).toInt() and 0xFF)
        val first = MuLaw.decodeTable.take(4).map { "%.6f".format(it) }
        assertEquals(listOf("-0.980347", "-0.949097", "-0.917847", "-0.886597"), first)
    }

    @Test fun unknownOrBrokenMessagesAreIgnored() {
        assertNull(Control.fromJson("""{"somethingNew":{"x":1}}"""))
        assertNull(Control.fromJson("not json"))
        assertNull(Wire.decode(byteArrayOf(9, 9)))
    }

    @Test fun jsonHandlesEscapesAndUnicode() {
        val s = "Quote \" backslash \\ newline \n emoji 🏍️ tab \t"
        assertEquals(s, Json.parse(Json.write(s)))
        assertEquals("😎", Json.parse("\"\\ud83d\\ude0e\""))
    }

    @Test fun lastChangeWins() {
        val a = PlaybackState(seq = 5, origin = "A")
        assertTrue(a.copy(seq = 6).isNewerThan(a))
        assertTrue(a.copy(origin = "B").isNewerThan(a))
        assertEquals(15.0, PlaybackState(position = 10.0, anchor = 100.0, playing = true).positionAt(105.0), 1e-9)
    }
}
