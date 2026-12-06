import AVFoundation

/// Monotonic clock in seconds, on the same base as AVAudioTime host time.
enum Clock {
    static func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
    static func hostTime(_ seconds: Double) -> UInt64 { AVAudioTime.hostTime(forSeconds: max(0, seconds)) }
}

/// Shared music state. `anchor` is a time on the local clock; `position` is the
/// track position (seconds) at that moment.
struct PlaybackState: Codable, Equatable {
    var track: String?
    var title: String?
    var position: Double = 0
    var anchor: Double = 0
    var playing = false
    var seq = 0
    var origin = ""
    var queue: [Song] = []
    /// Rider whose phone has the song file and sends it to the others.
    var source: String?
    /// A new song is being handed to every rider; it starts for everyone once all have it.
    var preparing = false

    init(track: String? = nil, title: String? = nil, position: Double = 0, anchor: Double = 0, playing: Bool = false,
         seq: Int = 0, origin: String = "", queue: [Song] = [], source: String? = nil, preparing: Bool = false) {
        self.track = track; self.title = title; self.position = position; self.anchor = anchor
        self.playing = playing; self.seq = seq; self.origin = origin; self.queue = queue
        self.source = source; self.preparing = preparing
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        track = try c.decodeIfPresent(String.self, forKey: .track)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        position = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
        anchor = try c.decodeIfPresent(Double.self, forKey: .anchor) ?? 0
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
        seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        queue = try c.decodeIfPresent([Song].self, forKey: .queue) ?? []
        source = try c.decodeIfPresent(String.self, forKey: .source)
        preparing = try c.decodeIfPresent(Bool.self, forKey: .preparing) ?? false
    }

    func position(at t: Double) -> Double { playing ? position + max(0, t - anchor) : position }

    /// Last change wins: higher sequence, then origin id as a tiebreak.
    func isNewer(than o: PlaybackState) -> Bool { seq != o.seq ? seq > o.seq : origin > o.origin }

    func shifted(by d: Double) -> PlaybackState { var s = self; s.anchor += d; return s }
}

enum Control: Codable {
    case hello(id: String, name: String, emoji: String?, crew: [String]?)
    case ping(t0: Double)
    case pong(t0: Double, t1: Double)
    case state(PlaybackState)
    case needTrack(String)
    /// "I have this song file now" (sent to whoever started the song).
    case haveTrack(String)
}

/// Packet framing: 1 tag byte, then either [UInt32 seq][µ-law samples] or JSON.
enum Wire {
    private static let voiceTag: UInt8 = 1
    private static let controlTag: UInt8 = 2

    enum Packet {
        case voice(UInt32, [UInt8])
        case control(Control)
    }

    static func encode(_ c: Control) -> Data? {
        guard let json = try? JSONEncoder().encode(c) else { return nil }
        var d = Data([controlTag])
        d.append(json)
        return d
    }

    static func voice(seq: UInt32, payload: [UInt8]) -> Data {
        var d = Data(capacity: 5 + payload.count)
        d.append(voiceTag)
        withUnsafeBytes(of: seq.bigEndian) { d.append(contentsOf: $0) }
        d.append(contentsOf: payload)
        return d
    }

    static func decode(_ d: Data) -> Packet? {
        guard let tag = d.first else { return nil }
        let body = d.dropFirst()
        switch tag {
        case voiceTag:
            guard body.count > 4 else { return nil }
            let seq = body.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            return .voice(seq, Array(body.dropFirst(4)))
        case controlTag:
            return (try? JSONDecoder().decode(Control.self, from: body)).map { .control($0) }
        default:
            return nil
        }
    }
}

/// G.711 µ-law: halves voice bandwidth with negligible CPU and no codec state.
enum MuLaw {
    static func encode(_ x: Float) -> UInt8 {
        var s = Int32(max(-1, min(1, x)) * 32767)
        let sign: Int32 = s < 0 ? 0x80 : 0
        if s < 0 { s = -s }
        s = min(s, 32635) + 0x84
        var exp: Int32 = 7
        var mask: Int32 = 0x4000
        while exp > 0 && (s & mask) == 0 { exp -= 1; mask >>= 1 }
        let mantissa = (s >> (exp + 3)) & 0x0F
        return UInt8(truncatingIfNeeded: ~(sign | (exp << 4) | mantissa))
    }

    static let decodeTable: [Float] = (0..<256).map { i in
        let u = Int32(~UInt8(i))
        let exp = (u >> 4) & 7
        let s = (((u & 0x0F) << 3) + 0x84) << exp - 0x84
        return Float(u & 0x80 != 0 ? -s : s) / 32768
    }
}
