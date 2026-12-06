import Accelerate

/// Removes wind, engine and road noise from the rider's voice before it's sent.
///
/// 16 kHz mono, 10 ms in → 10 ms out (adds 10 ms of delay):
/// 1. High-pass at 150 Hz: wind rumble and engine drone live mostly below speech.
/// 2. Spectral noise suppression: a 20 ms FFT with 50 % overlap. Background noise is
///    learned continuously from the quietest moments in each frequency band, and each
///    band is turned down by how much of it is noise (decision-directed Wiener filter).
///    Bands are never cut below -18 dB, so the voice stays natural and nothing "warbles".
final class NoiseReducer {
    static let hop = 160                       // 10 ms
    private static let size = 320              // 20 ms window
    private static let bins = size / 2 + 1     // 161 bands of 50 Hz
    private static let floorGain: Float = 0.125   // -18 dB at most
    private static let lowCutBin = 3              // below 150 Hz: always at the floor
    private static let noiseRise: Float = 1.004   // noise estimate may rise ~1.7 dB/s

    private let fwd: vDSP_DFT_Setup
    private let inv: vDSP_DFT_Setup
    private var window = [Float](repeating: 0, count: size)
    private var history = [Float](repeating: 0, count: size)
    private var overlap = [Float](repeating: 0, count: hop)
    private var re = [Float](repeating: 0, count: size)
    private var im = [Float](repeating: 0, count: size)
    private var outRe = [Float](repeating: 0, count: size)
    private var outIm = [Float](repeating: 0, count: size)
    private var smooth = [Float](repeating: 0, count: bins)
    private var noise = [Float](repeating: 0, count: bins)
    private var prevGain = [Float](repeating: 1, count: bins)
    private var prevPost = [Float](repeating: 1, count: bins)
    private var frames = 0

    // High-pass biquad (Butterworth, 150 Hz at 16 kHz).
    private let b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    private var z1: Float = 0, z2: Float = 0

    init() {
        fwd = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.size), .FORWARD)!
        inv = vDSP_DFT_zop_CreateSetup(fwd, vDSP_Length(Self.size), .INVERSE)!
        // Square-root periodic Hann: analysis × synthesis sums to 1 at 50 % overlap.
        for i in 0..<Self.size {
            window[i] = sqrtf(0.5 - 0.5 * cosf(2 * .pi * Float(i) / Float(Self.size)))
        }
        let w0 = 2 * Double.pi * 150 / AudioEngine.voiceRate
        let alpha = sin(w0) / (2 * 0.7071)
        let a0 = 1 + alpha
        b0 = Float((1 + cos(w0)) / 2 / a0)
        b1 = Float(-(1 + cos(w0)) / a0)
        b2 = b0
        a1 = Float(-2 * cos(w0) / a0)
        a2 = Float((1 - alpha) / a0)
    }

    deinit {
        vDSP_DFT_DestroySetup(fwd)
        vDSP_DFT_DestroySetup(inv)
    }

    /// Cleans one 10 ms frame in place (`hop` samples). Runs on the audio thread: no allocations.
    func process(_ x: UnsafeMutablePointer<Float>) {
        let n = Self.size, h = Self.hop

        // 1. High-pass (transposed direct form II).
        for i in 0..<h {
            let v = x[i]
            let y = b0 * v + z1
            z1 = b1 * v - a1 * y + z2
            z2 = b2 * v - a2 * y
            x[i] = y
        }

        // 2. Slide the 20 ms window and transform.
        history.withUnsafeMutableBufferPointer { hist in
            for i in 0..<h { hist[i] = hist[i + h] }
            for i in 0..<h { hist[h + i] = x[i] }
            for i in 0..<n { re[i] = hist[i] * window[i] }
        }
        for i in 0..<n { im[i] = 0 }
        vDSP_DFT_Execute(fwd, re, im, &outRe, &outIm)

        // 3. Per band: track the noise floor and turn noise down.
        frames += 1
        for k in 0..<Self.bins {
            let p = outRe[k] * outRe[k] + outIm[k] * outIm[k]
            smooth[k] = frames == 1 ? p : 0.7 * smooth[k] + 0.3 * p
            if frames <= 10 {
                noise[k] = frames == 1 ? smooth[k] : min(noise[k], smooth[k])   // learn quickly at start
            } else {
                noise[k] = smooth[k] < noise[k] ? smooth[k] : noise[k] * Self.noiseRise
            }
            let post = p / max(noise[k], 1e-9)
            let prio = 0.98 * prevGain[k] * prevGain[k] * prevPost[k] + 0.02 * max(post - 1, 0)
            var g = prio / (1 + prio)
            if k < Self.lowCutBin { g = 0 }
            g = max(g, Self.floorGain)
            prevGain[k] = g
            prevPost[k] = post
            outRe[k] *= g; outIm[k] *= g
            if k > 0 && k < n / 2 { outRe[n - k] *= g; outIm[n - k] *= g }   // mirrored half
        }

        // 4. Back to samples, window again and overlap-add.
        vDSP_DFT_Execute(inv, outRe, outIm, &re, &im)
        let scale = 1 / Float(n)
        for i in 0..<h { x[i] = overlap[i] + re[i] * scale * window[i] }
        for i in 0..<h { overlap[i] = re[h + i] * scale * window[h + i] }
    }
}
