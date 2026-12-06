package app.helmetalk.audio

import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.MediaTimestamp
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import app.helmetalk.core.MusicOut
import java.io.File

/**
 * Plays song files in sync with the group. Times are seconds on the shared monotonic clock
 * (System.nanoTime). The player is pre-positioned, then started at the agreed moment.
 */
class MusicPlayer(private val now: () -> Double) : MusicOut {
    private val thread = HandlerThread("ht-music").apply { start() }
    private val handler = Handler(thread.looper)
    private val lock = Object()
    private var player: MediaPlayer? = null
    private var loaded: String? = null
    private var duration = 0.0
    private var startToken = 0
    @Volatile var volume = 0.6f
        set(v) { field = v; runCatching { player?.setVolume(v, v) } }

    override fun prepare(file: File): Double? { synchronized(lock) {
        if (loaded == file.path && player != null) return duration
        player?.release()
        player = null; loaded = null
        return try {
            val p = MediaPlayer()
            p.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            p.setDataSource(file.path)
            p.prepare()
            p.setVolume(volume, volume)
            player = p; loaded = file.path
            duration = p.duration / 1000.0
            duration
        } catch (e: Exception) {
            Log.w("HT", "can't play ${file.name}: $e")
            null
        }
    } }

    override fun play(from: Double, at: Double) {
        val token = synchronized(lock) { ++startToken }
        val p = synchronized(lock) { player } ?: return
        handler.removeCallbacksAndMessages(null)
        handler.post {
            synchronized(lock) {
                if (token != startToken || player !== p) return@post
                runCatching { if (p.isPlaying) p.pause() }
                val wait = at - now()
                if (wait > 0.05) {
                    // Position now, start on time.
                    runCatching { p.seekTo((from * 1000).toLong(), MediaPlayer.SEEK_CLOSEST) }
                    handler.postDelayed({
                        synchronized(lock) {
                            if (token != startToken || player !== p) return@postDelayed
                            val late = maxOf(0.0, now() - at)
                            if (late > 0.08) runCatching { p.seekTo(((from + late) * 1000).toLong(), MediaPlayer.SEEK_CLOSEST) }
                            runCatching { p.start() }
                        }
                    }, (wait * 1000).toLong())
                } else {
                    val late = maxOf(0.0, now() - at)
                    runCatching { p.seekTo(((from + late + 0.03) * 1000).toLong(), MediaPlayer.SEEK_CLOSEST); p.start() }
                }
            }
        }
    }

    override fun stop() {
        synchronized(lock) { startToken++ }
        handler.removeCallbacksAndMessages(null)
        handler.post { synchronized(lock) { runCatching { if (player?.isPlaying == true) player?.pause() } } }
    }

    override fun position(): Pair<Double, Double>? { synchronized(lock) {
        val p = player ?: return null
        if (!runCatching { p.isPlaying }.getOrDefault(false)) return null
        val ts: MediaTimestamp? = runCatching { p.timestamp }.getOrNull()
        val t = now()
        if (ts != null && ts.mediaClockRate > 0f) {
            val pos = ts.anchorMediaTimeUs / 1e6 + (System.nanoTime() - ts.anchorSystemNanoTime) / 1e9 * ts.mediaClockRate
            return pos to t
        }
        return p.currentPosition / 1000.0 to t
    } }
}
