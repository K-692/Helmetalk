import AVFoundation

/// One AVAudioEngine for everything:
///   mic → sink node (every IO cycle, ~5 ms) → 16 kHz µ-law frames (10 ms) → `onMicFrame`
///   each rider's voice → own adaptive jitter buffer (from 20 ms) → own player node (Rider volume)
///   local song file → music player node                   (Music volume)
/// Voice processing is on, so the mic has echo cancellation against our own output.
/// On any route/config change, interruption or media reset the whole engine is rebuilt.
final class AudioEngine: @unchecked Sendable {
    static let voiceRate = 16_000.0
    static let frameSamples = 160                // 10 ms per packet
    private static let maxQueued = 0.15          // drop voice beyond 150 ms of backlog

    var onMicFrame: ((UInt32, [UInt8]) -> Void)?  // audio thread
    var onRebuilt: (() -> Void)?                  // main thread
    var micMuted = false

    private(set) var isRunning = false
    private(set) var musicDuration: Double = 0

    var voiceVolume: Float = 0.8 { didSet { updateVoiceGain() } }
    /// While YouTube plays, the Music slider is the phone volume; raise the voice by the
    /// same amount so the rider's voice stays at the same loudness.
    var keepVoiceSteady = false { didSet { updateVoiceGain() } }
    private var systemVolume: Float = 1
    var musicVolume: Float = 0.6 { didSet { musicPlayer?.volume = musicVolume } }

    private let voiceFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: voiceRate,
                                            channels: 1, interleaved: false)!
    private var engine: AVAudioEngine?
    /// One player node per talking rider (MultipeerConnectivity allows 8 phones per group).
    private var voicePool: [AVAudioPlayerNode] = []
    static let maxRiders = 8
    private var musicPlayer: AVAudioPlayerNode?
    private var musicFile: AVAudioFile?
    private var musicURL: URL?
    private var segmentStart: Double = 0
    private var configObserver: NSObjectProtocol?
    private var rebuildWork: DispatchWorkItem?
    private var sessionObserversInstalled = false
    private var lastBuild: Double = 0
    private var voiceProcessingOn = false
    private var volumeObservation: NSKeyValueObservation?
    private var tapFormat: (rate: Double, channels: AVAudioChannelCount) = (0, 0)

    // Voice receive state (only touched on voiceQueue).
    private let voiceQueue = DispatchQueue(label: "helmetalk.voice")
    private var streams: [String: VoiceStream] = [:]
    private var players: [AVAudioPlayerNode] = []   // voiceQueue's copy of the pool
    private var voiceGain: Float = 0.8
    private let sendQueue = DispatchQueue(label: "helmetalk.send", qos: .userInteractive)

    // MARK: Lifecycle (main thread)

    private var enabled = false

    func start() {
        enabled = true
        configureSession()
        installSessionObservers()
        build()
    }

    /// Makes sure our audio setup is in place and the engine runs (cheap when all is fine).
    /// The YouTube web player shares the app's audio session and can switch it to playback-only
    /// or deactivate it when a video pauses; that would silence voice and music until fixed.
    func ensureSession() {
        guard enabled else { return }
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        if s.category != .playAndRecord {
            print("[HT] audio session was changed to \(s.category.rawValue); restoring")
            configureSession()
        }
        #endif
        if engine?.isRunning != true { recover() }
    }

    func restartIfNeeded() {
        if enabled, engine?.isRunning != true { recover() }
    }

    /// Releases the mic and the audio session so the phone is back to normal.
    func stop() {
        enabled = false
        rebuildWork?.cancel()
        teardown()
        voiceQueue.sync { resetVoiceLocked(players: []) }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func configureSession() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers]
        if s.category != .playAndRecord || s.mode != .default || s.categoryOptions != options {
            try? s.setCategory(.playAndRecord, mode: .default, options: options)
        }
        try? s.setPreferredIOBufferDuration(0.005)   // ~5 ms audio cycles: lowest practical latency
        try? s.setActive(true)
        // Mic level is handled by automatic gain in MicPacketizer; the hardware gain stays at its default.
        #endif
    }

    private func installSessionObservers() {
        #if os(iOS)
        guard !sessionObserversInstalled else { return }
        sessionObserversInstalled = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.ended.rawValue { self?.recover() }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if raw == AVAudioSession.RouteChangeReason.categoryChange.rawValue {
                self?.ensureSession()   // the YouTube web player changed the audio setup: put ours back
            } else {
                self?.recover()         // headset connected/disconnected
            }
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRebuild()
        }
        #endif
    }

    /// Called on engine configuration changes and after interruptions.
    /// Restarting is cheap and doesn't disturb other audio (like YouTube); a full
    /// rebuild only happens when the mic format really changed (e.g. a headset was connected).
    private func recover() {
        guard enabled else { return }
        guard let e = engine else { scheduleRebuild(); return }
        if wantsVoiceProcessing() != voiceProcessingOn { scheduleRebuild(); return }
        let f = e.inputNode.outputFormat(forBus: 0)
        let sameInput = f.sampleRate == tapFormat.rate && f.channelCount == tapFormat.channels
        if sameInput {
            if !e.isRunning {
                configureSession()
                if (try? e.start()) != nil { voicePool.forEach { $0.play() }; isRunning = true; onRebuilt?() }
                else { scheduleRebuild() }
            }
            return
        }
        scheduleRebuild()
    }

    private func scheduleRebuild() {
        rebuildWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard self?.enabled == true else { return }
            self?.configureSession()
            self?.build()
        }
        rebuildWork = work
        // Never rebuild more than once every 3 s, so a noisy route can't cause a restart loop.
        let wait = max(0.4, 3 - (Clock.now() - lastBuild))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func teardown() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        configObserver = nil
        if let e = engine {
            e.stop()
        }
        engine = nil
        musicPlayer = nil
        voicePool = []
        voiceQueue.sync { resetVoiceLocked(players: []) }
        musicFile = nil
        musicURL = nil
        isRunning = false
    }

    private func build() {
        teardown()
        let e = AVAudioEngine()
        let input = e.inputNode
        // Echo cancellation is only needed when sound comes out of the phone itself. With a
        // headset it stays off: better music quality, no ducking, and one shared media volume,
        // so the phone's volume (and the Music slider) also controls YouTube.
        let vp = wantsVoiceProcessing()
        try? input.setVoiceProcessingEnabled(vp)
        voiceProcessingOn = vp
        #if os(iOS)
        let route = AVAudioSession.sharedInstance().currentRoute
        print("[HT] build vp=\(vp) out=\(route.outputs.map(\.portType.rawValue)) in=\(route.inputs.map(\.portType.rawValue)) io=\(AVAudioSession.sharedInstance().ioBufferDuration)")
        if volumeObservation == nil {
            volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .new]) { [weak self] s, _ in
                let v = s.outputVolume
                DispatchQueue.main.async { self?.systemVolume = v; self?.updateVoiceGain() }
            }
        }
        #endif
        if vp, #available(iOS 17, macOS 14, *) {
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }

        let pool = (0..<Self.maxRiders - 1).map { _ in AVAudioPlayerNode() }
        let music = AVAudioPlayerNode()
        for v in pool {
            e.attach(v)
            e.connect(v, to: e.mainMixerNode, format: voiceFormat)
            v.volume = 1   // loudness is applied as gain while decoding (can go above 1)
        }
        e.attach(music)
        e.connect(music, to: e.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        music.volume = musicVolume

        installMicSink(on: e)

        e.prepare()
        do {
            try e.start()
            pool.forEach { $0.play() }
            isRunning = true
        } catch {
            isRunning = false
        }
        engine = e
        voicePool = pool
        musicPlayer = music
        voiceQueue.sync { resetVoiceLocked(players: pool) }
        updateVoiceGain()

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self] _ in
            self?.recover()
        }
        lastBuild = Clock.now()
        onRebuilt?()
    }

    // MARK: Mic → network

    /// The sink node is called on every audio IO cycle (~5 ms), unlike a tap (often ~100 ms chunks).
    private func installMicSink(on e: AVAudioEngine) {
        let input = e.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        tapFormat = (inFormat.sampleRate, inFormat.channelCount)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0,
              inFormat.commonFormat == .pcmFormatFloat32 else { return }
        let packer = MicPacketizer(inputRate: inFormat.sampleRate, frame: Self.frameSamples)
        let sink = AVAudioSinkNode { [weak self] _, frameCount, list in
            guard let self, let send = self.onMicFrame, !self.micMuted else { return noErr }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            guard let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            packer.process(data, count: Int(frameCount)) { seq, frame in
                self.sendQueue.async { send(seq, frame) }   // never block the audio thread on the network
            }
            return noErr
        }
        e.attach(sink)
        e.connect(input, to: sink, format: inFormat)
    }

    // MARK: Network → speaker (any thread)

    /// `from` identifies the rider; each rider gets their own jitter buffer and player.
    func receiveVoice(from rider: String, seq: UInt32, payload: [UInt8]) {
        voiceQueue.async { [self] in
            guard isRunning, !payload.isEmpty, let v = stream(for: rider) else { return }
            if let last = v.lastSeq, seq <= last, last - seq < 100 { return }   // late or duplicate
            v.lastSeq = seq
            let now = Clock.now()
            v.lastHeard = now
            if Double(v.queuedFrames) > Self.voiceRate * Self.maxQueued { return } // keep latency bounded

            guard let buf = AVAudioPCMBuffer(pcmFormat: voiceFormat, frameCapacity: AVAudioFrameCount(payload.count)),
                  let ch = buf.floatChannelData?[0] else { return }
            buf.frameLength = AVAudioFrameCount(payload.count)
            let g = voiceGain
            for (i, b) in payload.enumerated() {
                let x = MuLaw.decodeTable[Int(b)] * g
                let m = abs(x)                                   // limiter: only peaks are rounded off
                ch[i] = m <= 0.8 ? x : (x < 0 ? -1 : 1) * (0.8 + 0.2 * tanhf((m - 0.8) / 0.2))
            }

            v.jitter.append(buf)
            if v.buffering {
                // A short gap means the network was late (not a muted mic): buffer a bit more.
                if v.jitter.count == 1, v.underrunAt > 0, now - v.underrunAt < 0.25 {
                    v.prebuffer = min(8, v.prebuffer + 1); v.lastPrebufferChange = now
                }
                guard v.jitter.count >= v.prebuffer else { return }
                v.buffering = false
                v.underrunAt = 0
            }
            if now - v.lastPrebufferChange > 20, v.prebuffer > 2 {   // network calm again: tighten
                v.prebuffer -= 1; v.lastPrebufferChange = now
            }
            for b in v.jitter { schedule(b, on: v) }
            v.jitter.removeAll()
        }
    }

    /// Forget one rider's stream (they left), or everyone's.
    func resetVoice(_ rider: String? = nil) {
        voiceQueue.async { [self] in
            if let rider { streams[rider]?.alive = false; streams[rider] = nil }
            else { resetVoiceLocked(players: players) }
        }
    }

    private func resetVoiceLocked(players: [AVAudioPlayerNode]) {
        streams.values.forEach { $0.alive = false }
        streams = [:]
        self.players = players
    }

    private func stream(for rider: String) -> VoiceStream? {
        if let v = streams[rider] { return v }
        let used = Set(streams.values.map { ObjectIdentifier($0.player) })
        var player = players.first { !used.contains(ObjectIdentifier($0)) }
        if player == nil, let (key, old) = streams.min(by: { $0.value.lastHeard < $1.value.lastHeard }),
           Clock.now() - old.lastHeard > 2 {
            old.alive = false
            streams[key] = nil
            player = old.player
        }
        guard let player else { return nil }
        let v = VoiceStream(player: player)
        streams[rider] = v
        return v
    }

    private func schedule(_ buf: AVAudioPCMBuffer, on v: VoiceStream) {
        let n = Int(buf.frameLength)
        v.queuedFrames += n
        v.player.scheduleBuffer(buf) { [weak self, weak v] in
            guard let self else { return }
            self.voiceQueue.async {
                guard let v, v.alive else { return }
                v.queuedFrames = max(0, v.queuedFrames - n)
                if v.queuedFrames == 0 {                      // underrun: re-fill before playing
                    v.buffering = true
                    v.underrunAt = Clock.now()
                }
            }
        }
    }

    // MARK: Music (main thread)

    /// Loads the file if needed and returns its duration, or nil if it can't be played.
    func prepare(_ url: URL) -> Double? {
        guard let e = engine, let player = musicPlayer else { return nil }
        if musicURL == url, musicFile != nil { return musicDuration }
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        player.stop()
        e.disconnectNodeOutput(player)
        e.connect(player, to: e.mainMixerNode, format: file.processingFormat)
        musicFile = file
        musicURL = url
        musicDuration = Double(file.length) / file.processingFormat.sampleRate
        return musicDuration
    }

    /// Plays the prepared song so that track position `position` is heard at local time `time`.
    func playMusic(from position: Double, at time: Double) {
        guard isRunning, let player = musicPlayer, let file = musicFile else { return }
        player.stop()
        var pos = position, start = time
        let earliest = Clock.now() + 0.03 + outputLatency
        if start < earliest { pos += earliest - start; start = earliest }

        let rate = file.processingFormat.sampleRate
        let frame = AVAudioFramePosition(max(0, pos) * rate)
        guard frame < file.length else { return }
        player.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(file.length - frame), at: nil)
        segmentStart = Double(frame) / rate
        player.play(at: AVAudioTime(hostTime: Clock.hostTime(start - outputLatency)))
    }

    func stopMusic() { musicPlayer?.stop() }

    /// The track position actually being heard, and the local time it is heard at.
    func musicPosition() -> (position: Double, at: Double)? {
        guard let player = musicPlayer, player.isPlaying,
              let nodeTime = player.lastRenderTime, nodeTime.isHostTimeValid,
              let t = player.playerTime(forNodeTime: nodeTime), t.sampleTime >= 0, t.sampleRate > 0 else { return nil }
        return (segmentStart + Double(t.sampleTime) / t.sampleRate,
                AVAudioTime.seconds(forHostTime: nodeTime.hostTime) + outputLatency)
    }

    private func updateVoiceGain() {
        let steady = keepVoiceSteady && !voiceProcessingOn
        let g = steady ? min(4, voiceVolume / max(systemVolume, 0.05)) : voiceVolume
        voiceQueue.async { self.voiceGain = g }
    }

    private func wantsVoiceProcessing() -> Bool {
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        return outputs.isEmpty || outputs.contains { $0 == .builtInSpeaker || $0 == .builtInReceiver }
        #else
        return true
        #endif
    }

    private var outputLatency: Double {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        return s.outputLatency + s.ioBufferDuration
        #else
        return 0
        #endif
    }
}

/// Mic samples → 16 kHz mono → fixed-size µ-law frames. Runs on the audio thread:
/// no locks; buffers are reserved up front.
private final class MicPacketizer {
    private let step: Double            // input samples per output sample
    private let frame: Int
    private let lowpass: Float
    private var x: Double = 0           // read position; -1 means the previous buffer's last sample
    private var prev: Float = 0
    private var filterState: Float = 0
    private var scratch = [Float](repeating: 0, count: 4096)
    private var out: [Float] = []
    private var seq: UInt32 = 0

    init(inputRate: Double, frame: Int) {
        step = inputRate / AudioEngine.voiceRate
        self.frame = frame
        // One-pole low-pass near 7 kHz against aliasing when downsampling.
        lowpass = Float(1 - exp(-2 * Double.pi * 7000 / inputRate))
        out.reserveCapacity(frame * 4)
    }

    // Automatic gain: quiet speech is lifted towards a steady level, loud speech is turned
    // down before it can clip, so the voice is clear and never distorts.
    private static let targetRMS: Float = 0.12    // about -18 dBFS
    private static let noiseFloor: Float = 0.006  // below this it's background: don't lift it
    private static let maxGain: Float = 3         // +9.5 dB at most
    private static let minGain: Float = 0.5
    private static let ceiling: Float = 0.9
    private var gain: Float = 1.5

    /// Applies automatic gain to one 10 ms frame. Peaks never exceed `ceiling`.
    private func level(_ f: inout ArraySlice<Float>) {
        var sum: Float = 0, peak: Float = 0
        for v in f { sum += v * v; peak = max(peak, abs(v)) }
        let rms = (sum / Float(max(f.count, 1))).squareRoot()
        if rms > Self.noiseFloor {
            let want = min(Self.maxGain, max(Self.minGain, Self.targetRMS / rms))
            // Turn down quickly (no clipping), turn up slowly (no pumping).
            gain += (want - gain) * (want < gain ? 0.5 : 0.04)
        }
        var g = gain
        if peak * g > Self.ceiling { g = Self.ceiling / peak; gain = min(gain, g) }   // hard guarantee
        for i in f.indices { f[i] *= g }
    }

    func process(_ p: UnsafePointer<Float>, count n: Int, emit: (UInt32, [UInt8]) -> Void) {
        guard n > 0 else { return }
        if scratch.count < n { scratch = [Float](repeating: 0, count: n) }
        var f = filterState
        for i in 0..<n { f += lowpass * (p[i] - f); scratch[i] = f }
        filterState = f

        var pos = x
        while pos < Double(n - 1) {
            let i0 = Int(pos.rounded(.down))
            let frac = Float(pos - Double(i0))
            let a = i0 < 0 ? prev : scratch[i0]
            let b = scratch[i0 + 1]
            out.append(a + (b - a) * frac)
            pos += step
            if out.count >= frame {
                var bytes = [UInt8](repeating: 0, count: frame)
                var f = out[0..<frame]
                level(&f)
                for (k, v) in f.enumerated() { bytes[k] = MuLaw.encode(v) }
                out.removeFirst(frame)
                emit(seq, bytes)
                seq &+= 1
            }
        }
        x = pos - Double(n)
        prev = scratch[n - 1]
    }
}

/// One rider's incoming voice (only touched on the voice queue).
private final class VoiceStream {
    let player: AVAudioPlayerNode
    var jitter: [AVAudioPCMBuffer] = []
    var queuedFrames = 0
    var buffering = true
    var lastSeq: UInt32?
    var prebuffer = 2                    // packets (10 ms each) to collect before playing
    var underrunAt: Double = 0
    var lastPrebufferChange: Double = 0
    var lastHeard: Double = 0
    var alive = true
    init(player: AVAudioPlayerNode) { self.player = player }
}
