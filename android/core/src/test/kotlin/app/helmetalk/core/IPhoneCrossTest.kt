package app.helmetalk.core

import org.junit.Assume.assumeTrue
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Talks to the real iPhone app running in the iOS Simulator on this Mac (its Wi-Fi link listens on
 * 127.0.0.1:47811). Run with: ./gradlew :core:test --tests '*IPhoneCrossTest*' -Pht.ios=1 -Pht.song=/path/song.m4a
 */
class IPhoneCrossTest {
    private val ride = RideTest()

    @Test fun androidCoreAndIPhoneAppRideTogether() {
        assumeTrue(System.getProperty("ht.ios") == "1")
        val songPath = System.getProperty("ht.song") ?: error("pass -Pht.song")
        val me = ride.Phone("ANDROID-CROSS-TEST", 47811, 47912, null,
            gateways = { System.getProperty("ht.peer")?.let { listOf(it) } ?: emptyList() })
        try {
            me.platform.on { me.session.startRide() }
            ride.waitForPublic("iPhone app appears in the lobby", 60.0) { me.platform.on { me.session.nearby.isNotEmpty() } }
            val iphone = me.platform.on { me.session.nearby.first() }
            println("found iPhone rider ${iphone.name} ${iphone.emoji} (${iphone.id.take(8)})")

            me.platform.on { me.session.connect(listOf(iphone.id)) }
            ride.waitForPublic("joined", 15.0) { me.platform.on { iphone.id in me.session.connectedIDs } }
            println("joined")
            ride.waitForPublic("pings answered (live signal)", 15.0) {
                me.platform.on { me.session.signals[iphone.id] } in setOf(Signal.GOOD, Signal.FAIR)
            }
            println("signal ${me.platform.on { me.session.signals[iphone.id] }}")
            ride.waitForPublic("iPhone's hello updates its name", 10.0) {
                me.platform.on { me.session.crew.any { it.id == iphone.id && it.name == iphone.name } }
            }

            // Voice both ways: send 2 s of tone; the iPhone app sends its mic frames too.
            Thread {
                for (i in 0 until 200) {
                    me.session.sendVoice(i, ByteArray(160) { k -> MuLaw.encode(0.3f * kotlin.math.sin(k / 8.0).toFloat()) })
                    Thread.sleep(10)
                }
            }.start()
            ride.waitForPublic("voice frames arrive from the iPhone", 10.0) { (me.voices.got[iphone.id] ?: 0) > 50 }
            println("voice from iPhone: ${me.voices.got[iphone.id]} frames")

            // Song hand-off: the iPhone doesn't have it; it must fetch it, report it, then both play.
            val src = File(songPath)
            src.copyTo(File(me.songs, src.name), overwrite = true)
            me.platform.on { me.session.refreshSongs(); me.session.playNow(Song(src.name, src.nameWithoutExtension)) }
            assertTrue(me.platform.on { me.session.state.preparing })
            println("hand-off started, waiting for the iPhone to get the song…")
            ride.waitForPublic("iPhone got the song and the group started", 60.0) {
                me.platform.on { !me.session.state.preparing && me.session.state.playing } && me.music.playingFrom != null
            }
            println("playing together")
            Thread.sleep(3000)
            me.platform.on { me.session.togglePlay() }   // pause from Android
            Thread.sleep(2000)
            me.platform.on { me.session.togglePlay() }   // resume from Android
            Thread.sleep(3000)
            println("done: state seq=${me.platform.on { me.session.state.seq }}")
        } finally {
            me.platform.on { me.session.stopRide() }
        }
    }
}
