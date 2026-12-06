package app.helmetalk

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.compose.runtime.mutableIntStateOf
import androidx.core.content.ContextCompat
import app.helmetalk.audio.MusicPlayer
import app.helmetalk.audio.VoiceEngine
import app.helmetalk.core.LanTransport
import app.helmetalk.core.Platform
import app.helmetalk.core.Session
import java.io.File

/** Everything for one phone's ride, alive as long as the app process. UI reads it on the main thread. */
class Ride(private val context: Context) {
    val prefs = Prefs(context)
    val songs = SongDir(context)
    private val main = Handler(Looper.getMainLooper())

    /** Bumped after every change, so Compose redraws. */
    val version = mutableIntStateOf(0)

    private val platform = object : Platform {
        override fun now() = System.nanoTime() / 1e9
        override fun post(block: () -> Unit) { main.post(block) }
        override fun postDelayed(seconds: Double, block: () -> Unit) { main.postDelayed(block, (seconds * 1000).toLong()) }
    }

    val voice = VoiceEngine(context).apply {
        voiceVolume = prefs.voiceVolume
        noiseReduction = prefs.noiseReduction
    }
    val music = MusicPlayer { platform.now() }.apply { volume = prefs.musicVolume }
    private val link = LanTransport(
        prefs.riderID, File(context.cacheDir, "incoming"), NsdDiscovery(context),
        gateways = { NsdDiscovery.gateways(context) }, log = { Log.i("HT", it) })

    val session = Session(link, platform, music, songs, voice, prefs.crew, prefs.riderName, prefs.riderEmoji,
        log = { Log.i("HT", it) }).apply {
        onChange = { version.intValue++ }
        onCrewSaved = { prefs.crew = it }
    }

    init { voice.onMicFrame = { seq, bytes -> session.sendVoice(seq, bytes) } }

    var micDenied = false; private set
    var muted = false
        set(v) { field = v; voice.micMuted = v; version.intValue++ }
    var voiceVolume = prefs.voiceVolume
        set(v) { field = v; voice.voiceVolume = v; prefs.voiceVolume = v; version.intValue++ }
    var musicVolume = prefs.musicVolume
        set(v) { field = v; music.volume = v; prefs.musicVolume = v; version.intValue++ }
    var noiseReduction = prefs.noiseReduction
        set(v) { field = v; voice.noiseReduction = v; prefs.noiseReduction = v; version.intValue++ }

    fun hasMic() = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    /** Start: mic, voice, connection and music sync all begin, and keep running with the screen off. */
    fun start(openLobby: Boolean = true) {
        if (session.active) return
        micDenied = !hasMic()
        prefs.rideActive = true
        ContextCompat.startForegroundService(context, Intent(context, RideService::class.java))
        if (!micDenied) voice.start()
        session.startRide(openLobby)
        version.intValue++
    }

    /** Stop: closes everything. */
    fun stop() {
        if (!session.active) return
        prefs.rideActive = false
        session.stopRide()
        voice.stop()
        context.stopService(Intent(context, RideService::class.java))
        version.intValue++
    }

    fun rename(name: String) { session.rename(name); prefs.riderName = session.riderName }
    fun setEmoji(e: String) { session.setEmoji(e); prefs.riderEmoji = session.riderEmoji }

    fun importSongs(uris: List<Uri>): Int = songs.import(uris).also { session.refreshSongs() }

    /** Re-checks the song folder when the app comes back (files may have been copied in). */
    fun refresh() { session.refreshSongs() }
}
