import AVFoundation

/// One AVAudioEngine for everything:
///   mic → 16 kHz µ-law frames (20 ms) → `onMicFrame`
///   received voice → jitter buffer → voice player node   (Rider volume)
///   local song file → music player node                   (Music volume)
/// Voice processing is on, so the mic has echo cancellation against our own output.
/// On any route/config change, interruption or media reset the whole engine is rebuilt.
final class AudioEngine: @unchecked Sendable {
    static let voiceRate = 16_000.0
    static let frameSamples = 320                // 20 ms
    private static let jitterPackets = 4         // ~80 ms before playback starts
    private static let maxQueued = 0.3           // drop voice beyond 300 ms of backlog

    var onMicFrame: ((UInt32, [UInt8]) -> Void)?  // audio thread
    var onRebuilt: (() -> Void)?                  // main thread
    var micMuted = false

    private(set) var isRunning = false
    private(set) var musicDuration: Double = 0

    var voiceVolume: Float = 0.8 { didSet { voicePlayer?.volume = voiceVolume } }
    var musicVolume: Float = 0.6 { didSet { musicPlayer?.volume = musicVolume } }

    private let voiceFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: voiceRate,
                                            channels: 1, interleaved: false)!
    private var engine: AVAudioEngine?
    private var voicePlayer: AVAudioPlayerNode?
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
    private var jitter: [AVAudioPCMBuffer] = []
    private var queuedFrames = 0
    private var buffering = true
    private var lastSeq: UInt32?
    private var generation = 0
    private var voiceTarget: AVAudioPlayerNode?

    // MARK: Lifecycle (main thread)

    private var enabled = false

    func start() {
        enabled = true
        configureSession()
        installSessionObservers()
        build()
    }

    func restartIfNeeded() {
        if enabled, engine?.isRunning != true { recover() }
    }

    /// Releases the mic and the audio session so the phone is back to normal.
    func stop() {
        enabled = false
        rebuildWork?.cancel()
        teardown()
        voiceQueue.sync { resetVoiceLocked(target: nil) }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func configureSession() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .default,
                           options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers])
        try? s.setPreferredIOBufferDuration(0.01)
        try? s.setActive(true)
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
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.recover()   // headset connected/disconnected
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
                if (try? e.start()) != nil { voicePlayer?.play(); isRunning = true; onRebuilt?() }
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
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        engine = nil
        musicPlayer = nil
        voicePlayer = nil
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
        print("[HT] build vp=\(vp) out=\(route.outputs.map(\.portType.rawValue)) in=\(route.inputs.map(\.portType.rawValue)) category=\(AVAudioSession.sharedInstance().category.rawValue)")
        if volumeObservation == nil {
            volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .new]) { s, _ in
                print("[HT] phone volume=\(s.outputVolume)")
            }
        }
        #endif
        if vp, #available(iOS 17, macOS 14, *) {
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }

        let voice = AVAudioPlayerNode()
        let music = AVAudioPlayerNode()
        e.attach(voice)
        e.attach(music)
        e.connect(voice, to: e.mainMixerNode, format: voiceFormat)
        e.connect(music, to: e.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        voice.volume = voiceVolume
        music.volume = musicVolume

        installMicTap(on: input)

        e.prepare()
        do {
            try e.start()
            voice.play()
            isRunning = true
        } catch {
            isRunning = false
        }
        engine = e
        voicePlayer = voice
        musicPlayer = music
        voiceQueue.sync { resetVoiceLocked(target: voice) }

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self] _ in
            self?.recover()
        }
        lastBuild = Clock.now()
        onRebuilt?()
    }

    // MARK: Mic → network

    private func installMicTap(on input: AVAudioInputNode) {
        let inFormat = input.outputFormat(forBus: 0)
        tapFormat = (inFormat.sampleRate, inFormat.channelCount)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inFormat, to: voiceFormat) else { return }
        let outFormat = voiceFormat
        let ratio = Self.voiceRate / inFormat.sampleRate
        var pending: [Float] = []
        var seq: UInt32 = 0

        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            guard let self, let send = self.onMicFrame else { return }
            if self.micMuted { pending.removeAll(); return }

            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, let ch = out.floatChannelData?[0] else { return }
            pending.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))

            while pending.count >= Self.frameSamples {
                let frame = pending.prefix(Self.frameSamples).map(MuLaw.encode)
                pending.removeFirst(Self.frameSamples)
                send(seq, frame)
                seq &+= 1
            }
        }
    }

    // MARK: Network → speaker (any thread)

    func receiveVoice(seq: UInt32, payload: [UInt8]) {
        voiceQueue.async { [self] in
            guard let player = voiceTarget, isRunning, !payload.isEmpty else { return }
            if let last = lastSeq, seq <= last, last - seq < 50 { return }   // late or duplicate
            lastSeq = seq
            if Double(queuedFrames) > Self.voiceRate * Self.maxQueued { return } // keep latency bounded

            guard let buf = AVAudioPCMBuffer(pcmFormat: voiceFormat, frameCapacity: AVAudioFrameCount(payload.count)),
                  let ch = buf.floatChannelData?[0] else { return }
            buf.frameLength = AVAudioFrameCount(payload.count)
            for (i, b) in payload.enumerated() { ch[i] = MuLaw.decodeTable[Int(b)] }

            jitter.append(buf)
            if buffering {
                guard jitter.count >= Self.jitterPackets else { return }
                buffering = false
            }
            for b in jitter { schedule(b, on: player) }
            jitter.removeAll()
        }
    }

    func resetVoice() {
        voiceQueue.async { [self] in resetVoiceLocked(target: voiceTarget) }
    }

    private func resetVoiceLocked(target: AVAudioPlayerNode?) {
        generation += 1
        voiceTarget = target
        jitter.removeAll()
        queuedFrames = 0
        buffering = true
        lastSeq = nil
    }

    private func schedule(_ buf: AVAudioPCMBuffer, on player: AVAudioPlayerNode) {
        let n = Int(buf.frameLength)
        let gen = generation
        queuedFrames += n
        player.scheduleBuffer(buf) { [weak self] in
            guard let self else { return }
            self.voiceQueue.async {
                guard gen == self.generation else { return }
                self.queuedFrames = max(0, self.queuedFrames - n)
                if self.queuedFrames == 0 { self.buffering = true }   // underrun: re-fill before playing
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
