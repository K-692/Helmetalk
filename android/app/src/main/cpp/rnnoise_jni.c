// JNI bridge to RNNoise: one denoiser per handle, 480-sample (10 ms at 48 kHz) frames.
#include <jni.h>
#include <stdint.h>
#include "rnnoise.h"

JNIEXPORT jlong JNICALL
Java_app_helmetalk_audio_Rnnoise_create(JNIEnv *env, jclass cls) {
    return (jlong)(intptr_t)rnnoise_create(NULL);
}

JNIEXPORT void JNICALL
Java_app_helmetalk_audio_Rnnoise_destroy(JNIEnv *env, jclass cls, jlong h) {
    if (h) rnnoise_destroy((DenoiseState *)(intptr_t)h);
}

// in/out: 480 floats scaled like 16-bit audio. Returns the speech probability (0…1).
JNIEXPORT jfloat JNICALL
Java_app_helmetalk_audio_Rnnoise_process(JNIEnv *env, jclass cls, jlong h, jfloatArray in, jfloatArray out) {
    if (!h) return 0;
    float buf_in[480], buf_out[480];
    (*env)->GetFloatArrayRegion(env, in, 0, 480, buf_in);
    float vad = rnnoise_process_frame((DenoiseState *)(intptr_t)h, buf_out, buf_in);
    (*env)->SetFloatArrayRegion(env, out, 0, 480, buf_out);
    return vad;
}
