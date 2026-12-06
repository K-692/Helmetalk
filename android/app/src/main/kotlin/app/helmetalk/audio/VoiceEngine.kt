package app.helmetalk.audio

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import app.helmetalk.core.MuLaw
import app.helmetalk.core.VoiceIn
import kotlin.math.tanh

/**
 * Voice: mic → MicProcessor → µ-law 10 ms frames → `onMicFrame`;
 * every rider's frames → own adaptive jitter buffer (2–8 frames) → mixed → one AudioTrack.
 * Routing prefers a Bluetooth/wired headset; otherwise the loudspeaker with echo cancellation.
 */
class VoiceEngine(private val context: Context) : VoiceIn {
    companion object {
        const val RATE = 16000
        const val FRAME = 160
        private const val MAX_QUEUED = 15          // 150 ms: older voice is dropped
        private const val TAG = "HT"
    }

    var onMicFrame: ((Int, ByteArray) -> Unit)? = null
    @Volatile var micMuted = false
    @Volatile var voiceVolume = 0.8f
    @Volatile var noiseReduction = true

    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    @Volatile private var running = false
    private var capture: Thread? = null
    private var playback: Thread? = null
    private var echo: AcousticEchoCanceler? = null
    private val main = Handler(Looper.getMainLooper())

    private class Stream {
        val q = ArrayDeque<FloatArray>()
        var buffering = true
        var prebuffer = 2
        var lastSeq: Int? = null
        var underrunAt = 0L
        var lastChange = 0L
    }
    private val streams = HashMap<String, Stream>()   // guarded by `streams`

    // MARK: Start / stop

    fun start() {
        if (running) return
        running = true
        route()
        audio.registerAudioDeviceCallback(deviceCallback, main)
        startPlayback()
        startCapture()
    }

    fun stop() {
        if (!running) return
        running = false
        runCatching { audio.unregisterAudioDeviceCallback(deviceCallback) }
        capture?.join(500); playback?.join(500)
        capture = null; playback = null
        echo?.release(); echo = null
        synchronized(streams) { streams.clear() }
        if (Build.VERSION.SDK_INT >= 31) audio.clearCommunicationDevice()
        @Suppress("DEPRECATION")
        if (audio.isBluetoothScoOn) { audio.stopBluetoothSco(); audio.isBluetoothScoOn = false }
        @Suppress("DEPRECATION") run { audio.isSpeakerphoneOn = false }
        audio.mode = AudioManager.MODE_NORMAL
    }

    // MARK: Routing

    private val deviceCallback = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) { if (running) route() }
        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) { if (running) route() }
    }

    private val headsetTypes = setOf(
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_USB_HEADSET, 26 /* TYPE_BLE_HEADSET */)

    /** Headset if there is one (helmet Bluetooth, wired, USB), otherwise the loudspeaker. */
    @SuppressLint("MissingPermission")
    private fun route() {
        audio.mode = AudioManager.MODE_IN_COMMUNICATION
        var speaker = true
        if (Build.VERSION.SDK_INT >= 31) {
            val devices = audio.availableCommunicationDevices
            val headset = devices.firstOrNull { it.type == 26 } ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
                ?: devices.firstOrNull { it.type in headsetTypes }
            val target = headset ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
            if (target != null) runCatching { audio.setCommunicationDevice(target) }
            speaker = headset == null
        } else {
            val outs = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            @Suppress("DEPRECATION")
            when {
                outs.any { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO } -> {
                    audio.startBluetoothSco(); audio.isBluetoothScoOn = true; audio.isSpeakerphoneOn = false; speaker = false
                }
                outs.any { it.type in headsetTypes } -> { audio.isSpeakerphoneOn = false; speaker = false }
                else -> audio.isSpeakerphoneOn = true
            }
        }
        // Echo cancellation only matters when the phone's own speaker plays the voices.
        echo?.enabled = speaker
        Log.i(TAG, "route: ${if (speaker) "speaker" else "headset"}")
    }

    // MARK: Mic → network

    @SuppressLint("MissingPermission")
    private fun startCapture() {
        capture = Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val rec = try {
                AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, RATE, AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT, maxOf(min, FRAME * 2 * 4))
            } catch (e: Exception) { Log.e(TAG, "mic: $e"); return@Thread }
            if (rec.state != AudioRecord.STATE_INITIALIZED) { Log.e(TAG, "mic not available"); rec.release(); return@Thread }
            if (AcousticEchoCanceler.isAvailable()) {
                echo = AcousticEchoCanceler.create(rec.audioSessionId)
                main.post { route() }
            }
            val proc = MicProcessor()
            val pcm = ShortArray(FRAME)
            val f = FloatArray(FRAME)
            var seq = 0
            rec.startRecording()
            try {
                while (running) {
                    var got = 0
                    while (got < FRAME && running) {
                        val n = rec.read(pcm, got, FRAME - got)
                        if (n <= 0) { Thread.sleep(5); continue }
                        got += n
                    }
                    if (!running) break
                    if (micMuted) continue
                    for (i in 0 until FRAME) f[i] = pcm[i] / 32768f
                    proc.noiseReduction = noiseReduction
                    proc.process(f)
                    val bytes = ByteArray(FRAME) { MuLaw.encode(f[it]) }
                    onMicFrame?.invoke(seq++, bytes)
                }
            } finally {
                runCatching { rec.stop() }
                rec.release()
                proc.release()
            }
        }, "ht-mic").apply { start() }
    }

    // MARK: Network → speaker

    override fun receive(from: String, seq: Int, payload: ByteArray) {
        if (!running || payload.isEmpty()) return
        val g = voiceVolume
        val f = FloatArray(payload.size) { i ->
            val x = MuLaw.decodeTable[payload[i].toInt() and 0xFF] * g
            val m = kotlin.math.abs(x)
            if (m <= 0.8f) x else (if (x < 0) -1f else 1f) * (0.8f + 0.2f * tanh((m - 0.8f) / 0.2f))
        }
        synchronized(streams) {
            val s = streams.getOrPut(from) { Stream() }
            val last = s.lastSeq
            if (last != null && seq <= last && last - seq < 100) return   // late or duplicate
            s.lastSeq = seq
            if (s.q.size >= MAX_QUEUED) return                              // keep latency bounded
            val now = System.nanoTime()
            if (s.buffering && s.q.isEmpty() && s.underrunAt > 0 && now - s.underrunAt < 250_000_000L) {
                s.prebuffer = minOf(8, s.prebuffer + 1); s.lastChange = now   // network was late: buffer more
            }
            s.q.addLast(f)
        }
    }

    override fun reset(id: String?) {
        synchronized(streams) { if (id == null) streams.clear() else streams.remove(id) }
    }

    private fun startPlayback() {
        playback = Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            val min = AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val track = AudioTrack.Builder()
                .setAudioAttributes(AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setAudioFormat(AudioFormat.Builder().setSampleRate(RATE)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                .setBufferSizeInBytes(maxOf(min, FRAME * 2 * 3))
                .build()
            track.play()
            val mix = FloatArray(FRAME)
            val out = ShortArray(FRAME)
            try {
                while (running) {
                    java.util.Arrays.fill(mix, 0f)
                    val now = System.nanoTime()
                    synchronized(streams) {
                        for (s in streams.values) {
                            if (s.buffering) {
                                if (s.q.size >= s.prebuffer) { s.buffering = false; s.underrunAt = 0 } else continue
                            }
                            val frame = s.q.removeFirstOrNull()
                            if (frame == null) { s.buffering = true; s.underrunAt = now; continue }
                            for (i in 0 until minOf(FRAME, frame.size)) mix[i] += frame[i]
                            if (now - s.lastChange > 20_000_000_000L && s.prebuffer > 2) { s.prebuffer--; s.lastChange = now }
                        }
                    }
                    for (i in 0 until FRAME) {
                        val v = mix[i]
                        val m = kotlin.math.abs(v)
                        val lim = if (m <= 0.8f) v else (if (v < 0) -1f else 1f) * (0.8f + 0.2f * tanh((m - 0.8f) / 0.2f))
                        out[i] = (lim * 32767f).toInt().coerceIn(-32768, 32767).toShort()
                    }
                    track.write(out, 0, FRAME)   // blocks: paces the loop at 10 ms
                }
            } finally {
                runCatching { track.stop() }
                track.release()
            }
        }, "ht-voice-out").apply { start() }
    }
}
