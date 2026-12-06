package app.helmetalk.audio

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Cleans one 10 ms frame (160 samples, 16 kHz) of the rider's mic before it's sent —
 * the same chain as the iPhone app:
 *  1. 150 Hz high-pass (wind rumble, engine drone),
 *  2. between words, sudden bangs (claps, knocks) held to ~+10 dB over the background,
 *  3. RNNoise neural noise suppression (at 48 kHz: ×3 up, cleaned, back down),
 *  4. automatic gain: quiet speech lifted, loud speech turned down, peaks never above 0.9.
 * Audio thread only; no allocations per frame.
 */
class MicProcessor {
    var noiseReduction = true

    private val rnn = Rnnoise.create()
    private val up = FloatArray(480)
    private val cleaned = FloatArray(480)
    private var last = 0f

    // High-pass biquad (Butterworth, 150 Hz at 16 kHz)
    private val b0: Float; private val b1: Float; private val b2: Float; private val a1: Float; private val a2: Float
    private var z1 = 0f; private var z2 = 0f

    // Clap catcher
    private var fastEnv = 0f; private var slowEnv = 0f; private var clampGain = 1f; private var speechAvg = 0f

    // Automatic gain
    private var gain = 1.5f

    init {
        val w0 = 2 * PI * 150 / 16000
        val alpha = sin(w0) / (2 * 0.7071)
        val a0 = 1 + alpha
        b0 = ((1 + cos(w0)) / 2 / a0).toFloat(); b1 = (-(1 + cos(w0)) / a0).toFloat(); b2 = b0
        a1 = (-2 * cos(w0) / a0).toFloat(); a2 = ((1 - alpha) / a0).toFloat()
    }

    fun release() = Rnnoise.destroy(rnn)

    fun process(x: FloatArray) {
        if (noiseReduction) {
            for (i in 0 until 160) {
                val v = x[i]
                val y = b0 * v + z1
                z1 = b1 * v - a1 * y + z2
                z2 = b2 * v - a2 * y
                x[i] = y
            }
            denoise(x)
        }
        level(x)
    }

    private fun denoise(x: FloatArray) {
        val talking = speechAvg > 0.5f
        for (i in 0 until 160) {
            val m = abs(x[i])
            fastEnv = if (m > fastEnv) m else fastEnv * 0.95f
            slowEnv += (m - slowEnv) * (if (m > slowEnv) 0.0012f else 0.0004f)
            var want = 1f
            if (!talking && fastEnv > 3 * slowEnv + 0.003f) want = (3 * slowEnv + 0.003f) / fastEnv
            clampGain = if (want < clampGain) want else clampGain + (want - clampGain) * 0.003f
            x[i] *= clampGain
        }
        for (i in 0 until 160) {
            val a = if (i == 0) last else x[i - 1]
            val b = x[i]
            up[3 * i] = (a + (b - a) / 3) * 32768f
            up[3 * i + 1] = (a + 2 * (b - a) / 3) * 32768f
            up[3 * i + 2] = b * 32768f
        }
        last = x[159]
        val speech = Rnnoise.process(rnn, up, cleaned)
        speechAvg += (speech - speechAvg) * (if (speech > speechAvg) 0.5f else 0.1f)
        for (i in 0 until 160) x[i] = cleaned[3 * i + 2] / 32768f
    }

    private fun level(f: FloatArray) {
        var sum = 0f; var peak = 0f
        for (v in f) { sum += v * v; peak = maxOf(peak, abs(v)) }
        val rms = sqrt(sum / f.size)
        if (rms > 0.006f) {
            val want = minOf(3f, maxOf(0.5f, 0.12f / rms))
            gain += (want - gain) * (if (want < gain) 0.5f else 0.04f)
        }
        var g = gain
        if (peak * g > 0.9f) { g = 0.9f / peak; gain = minOf(gain, g) }
        for (i in f.indices) f[i] *= g
    }
}
