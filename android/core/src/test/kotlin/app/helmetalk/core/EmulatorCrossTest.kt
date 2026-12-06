package app.helmetalk.core

import org.junit.Assume.assumeTrue
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Rides with the real Android app running in the emulator. Ports: `adb forward tcp:47821 tcp:47811`
 * and `adb emu redir add udp:47812:47812`. Run: ./gradlew :core:test --tests '*EmulatorCrossTest*' -Pht.emu=1 -Pht.song=…
 */
class EmulatorCrossTest {
    private val ride = RideTest()

    @Test fun macRiderAndAndroidAppRideTogether() {
        assumeTrue(System.getProperty("ht.emu") == "1")
        val songPath = System.getProperty("ht.song") ?: error("pass -Pht.song")
        // Gateway probe to the forwarded port: the "hotspot host" here is the emulator.
        val me = ride.Phone("MAC-TEST-RIDER", 47931, 47922, null, gateways = { listOf("127.0.0.1:47821") })
        try {
            me.platform.on { me.session.startRide() }
            val emu: (Nearby) -> Boolean = { it.name.startsWith("sdk_gphone") }
            ride.waitForPublic("Android app appears in the lobby", 30.0) { me.platform.on { me.session.nearby.any(emu) } }
            val android = me.platform.on { me.session.nearby.first(emu) }
            println("found Android rider ${android.name} ${android.emoji}")
            me.platform.on { me.session.connect(listOf(android.id)) }
            ride.waitForPublic("joined", 15.0) { me.platform.on { android.id in me.session.connectedIDs } }
            println("joined")
            ride.waitForPublic("live signal (pings answered)", 20.0) { me.platform.on { me.session.signals[android.id] } in setOf(Signal.GOOD, Signal.FAIR) }
            println("signal ${me.platform.on { me.session.signals[android.id] }}")
            ride.waitForPublic("voice frames from the Android mic", 10.0) { (me.voices.got[android.id] ?: 0) > 50 }
            println("voice from Android: ${me.voices.got[android.id]} frames")
            val src = File(songPath)
            src.copyTo(File(me.songs, src.name), overwrite = true)
            me.platform.on { me.session.refreshSongs(); me.session.playNow(Song(src.name, src.nameWithoutExtension)) }
            assertTrue(me.platform.on { me.session.state.preparing })
            ride.waitForPublic("Android got the song and the group started", 60.0) {
                me.platform.on { !me.session.state.preparing && me.session.state.playing }
            }
            println("playing together")
            Thread.sleep(4000)
            System.getProperty("ht.hold")?.toLongOrNull()?.let { Thread.sleep(it * 1000) }
        } finally {
            me.platform.on { me.session.stopRide() }
        }
    }
}
