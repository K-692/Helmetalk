package app.helmetalk.audio

/** RNNoise (Xiph.Org, BSD-3) through JNI: 480-sample frames at 48 kHz, scaled like 16-bit audio. */
object Rnnoise {
    init { System.loadLibrary("rnnoise_jni") }
    @JvmStatic external fun create(): Long
    @JvmStatic external fun destroy(handle: Long)
    /** Returns the probability that the frame is speech (0…1). */
    @JvmStatic external fun process(handle: Long, input: FloatArray, output: FloatArray): Float
}
