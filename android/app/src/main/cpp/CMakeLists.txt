cmake_minimum_required(VERSION 3.22.1)
project(helmetalk_native C)

# RNNoise (Xiph.Org, BSD-3) — the same noise-reduction network as the iPhone app.
add_library(rnnoise_jni SHARED
    rnnoise_jni.c
    rnnoise/denoise.c rnnoise/kiss_fft.c rnnoise/pitch.c rnnoise/celt_lpc.c
    rnnoise/rnn.c rnnoise/rnn_data.c rnnoise/rnn_reader.c)
target_include_directories(rnnoise_jni PRIVATE rnnoise)
target_compile_options(rnnoise_jni PRIVATE -O3 -Wno-unused-parameter)
target_link_libraries(rnnoise_jni m)
