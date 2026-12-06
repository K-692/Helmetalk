import Foundation
import Network

/// Wi-Fi / hotspot link (docs/PROTOCOL.md): the same messages as the Apple link, over TCP + UDP,
/// so iPhones and Android phones on the same Wi-Fi (usually one rider's hotspot) can ride together.
/// All state lives on `queue`.
final class LanTransport: @unchecked Sendable {
    static let tcpPort: UInt16 = 47811
    static let udpPort: UInt16 = 47812
    static let serviceType = "_htlink._tcp"
    private static let maxFrame = 1 << 20
    private static let chunk = 64 * 1024

    let myID = RiderID.mine

    var onConnection: ((String, Bool) -> Void)?
    var onData: ((String, Data) -> Void)?
    var onResource: ((String, URL) -> Void)?
    var onReceiving: ((String, Progress) -> Void)?
    var onNearby: (([PeerLink.Nearby]) -> Void)?
    var onCrew: ((Set<String>) -> Void)?

    private let queue = DispatchQueue(label: "helmetalk.lan")
    private var running = false
    private var name = "Rider", emoji = "🙂"
    private var crew: Set<String> = []
    private var tcpListener: NWListener?
    private var udpListener: NWListener?
    private var browser: NWBrowser?
    private var myTCPPort: UInt16 = 0
    private var myUDPPort: UInt16 = 0
    private var conns: [ObjectIdentifier: Conn] = [:]
    private var byID: [String: Conn] = [:]              // handshake done, one per rider
    private var joined: Set<String> = []                // riders in the group right now
    private var known: [String: (host: String, port: UInt16)] = [:]   // where to redial
    private var dialing: [String: Double] = [:]         // host:port → when
    private var udpOut: [String: NWConnection] = [:]
    private var timer: DispatchSourceTimer?
    /// Marks our UDP datagrams (announced in HELLO), so senders are known even behind one address.
    private var token = UInt32.random(in: 1...UInt32(Int32.max))

    private final class Conn {
        let nw: NWConnection
        let outgoing: Bool
        var id: String?
        var name = "Rider", emoji = "🙂"
        var udpPort: UInt16 = 0
        var tcpPort: UInt16 = 0
        var token: UInt32 = 0
        /// When a UDP datagram last arrived from this rider (or when we joined).
        var lastUdp = Clock.now()
        /// When they last sent voice/ping over TCP: they aren't getting our UDP.
        var theyWantTcp: Double = -100
        var buffer = Data()
        var file: (name: String, size: Int64, url: URL, handle: FileHandle, progress: Progress)?
        init(_ nw: NWConnection, outgoing: Bool) { self.nw = nw; self.outgoing = outgoing }
        var host: String? {
            if case .hostPort(let h, _) = nw.currentPath?.remoteEndpoint ?? nw.endpoint { return LanTransport.clean(h) }
            return nil
        }
    }

    // MARK: Public (any thread)

    var connectedIDs: Set<String> { queue.sync { joined } }

    func start(name: String, emoji: String, crew: Set<String>) {
        queue.async { [self] in
            stopAll()
            running = true
            token = UInt32.random(in: 1...UInt32(Int32.max))
            self.name = String(name.prefix(40)); self.emoji = emoji
            self.crew = crew.subtracting([myID])
            startTCP(port: Self.tcpPort)
            startUDP(port: Self.udpPort)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 2)
            t.setEventHandler { [weak self] in self?.redial() }
            t.resume()
            timer = t
        }
    }

    func stop() { queue.async { [self] in stopAll() } }

    func update(name: String, emoji: String) {
        queue.async { [self] in
            self.name = String(name.prefix(40)); self.emoji = emoji
            guard running else { return }
            tcpListener?.service = service()
            for c in byID.values { sendHello(c) }
        }
    }

    func connect(_ ids: [String]) {
        queue.async { [self] in
            crew.formUnion(ids)
            crew.remove(myID)
            for id in ids { if let c = byID[id] { join(c) } }
        }
    }

    func setCrew(_ ids: Set<String>) { queue.async { [self] in crew = ids.subtracting([myID]); joinCrewMembers() } }

    func isConnected(_ id: String) -> Bool { queue.sync { joined.contains(id) } }

    func send(_ data: Data, to ids: [String], reliable: Bool) {
        queue.async { [self] in
            for id in ids where joined.contains(id) {
                guard let c = byID[id] else { continue }
                if reliable {
                    sendFrame(c, 0x20, data)
                } else if Clock.now() - c.lastUdp > 3 || Clock.now() - c.theyWantTcp < 3 {
                    // UDP isn't getting through from them (some hotspots block it): use the TCP link,
                    // and keep probing UDP with control packets so we switch back when it works.
                    sendFrame(c, 0x20, data)
                    if data.first == 2 { sendDatagram(id, data) }
                } else {
                    sendDatagram(id, data)
                }
            }
        }
    }

    func sendFile(_ url: URL, name: String, to id: String) {
        queue.async { [self] in
            guard let c = byID[id], joined.contains(id),
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value,
                  let h = try? FileHandle(forReadingFrom: url) else { return }
            sendFrame(c, 0x30, json(["name": name, "size": size]))
            pump(c, h)
        }
    }

    func drop(_ id: String) { queue.async { [self] in byID[id]?.nw.cancel() } }

    // MARK: Listeners and discovery

    private func service() -> NWListener.Service {
        var txt = NWTXTRecord()
        txt["id"] = myID; txt["n"] = name; txt["e"] = emoji; txt["v"] = "1"
        return NWListener.Service(name: String(myID.prefix(20)), type: Self.serviceType, domain: nil, txtRecord: txt)
    }

    private func startTCP(port: UInt16) {
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 5
        }
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!) else {
            if port != 0 { startTCP(port: 0) }
            return
        }
        l.service = service()
        l.newConnectionHandler = { [weak self] nw in self?.adopt(nw, outgoing: false) }
        l.stateUpdateHandler = { [weak self, weak l] st in
            guard let self, let l else { return }
            switch st {
            case .ready:
                self.myTCPPort = l.port?.rawValue ?? 0
                self.startBrowsing()
            case .failed:
                l.cancel()
                if self.tcpListener === l {
                    self.tcpListener = nil
                    // Port taken (or the network changed): try again on any free port.
                    self.queue.asyncAfter(deadline: .now() + 1) { if self.running { self.startTCP(port: 0) } }
                }
            default: break
            }
        }
        l.start(queue: queue)
        tcpListener = l
    }

    private func startUDP(port: UInt16) {
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!) else {
            if port != 0 { startUDP(port: 0) }
            return
        }
        l.newConnectionHandler = { [weak self] nw in
            guard let self else { return }
            nw.start(queue: self.queue)
            self.readDatagrams(nw)
        }
        l.stateUpdateHandler = { [weak self, weak l] st in
            guard let self, let l else { return }
            switch st {
            case .ready:
                self.myUDPPort = l.port?.rawValue ?? 0
                for c in self.byID.values { self.sendHello(c) }   // tell them the port
            case .failed:
                l.cancel()
                if self.udpListener === l {
                    self.udpListener = nil
                    self.queue.asyncAfter(deadline: .now() + 1) { if self.running { self.startUDP(port: 0) } }
                }
            default: break
            }
        }
        l.start(queue: queue)
        udpListener = l
    }

    private func startBrowsing() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            for r in results {
                guard case .bonjour(let txt) = r.metadata, let id = txt["id"], id != self.myID,
                      self.byID[id] == nil else { continue }
                self.dial(r.endpoint, key: "svc:\(id)")
            }
        }
        b.stateUpdateHandler = { [weak self, weak b] st in
            if case .failed = st, let self, let b, self.browser === b {
                b.cancel(); self.browser = nil
                self.queue.asyncAfter(deadline: .now() + 3) { if self.running { self.startBrowsing() } }
            }
        }
        b.start(queue: queue)
        browser = b
    }

    /// Every 2 s: redial riders we know the address of, and probe the hotspot host.
    private func redial() {
        guard running else { return }
        for (id, a) in known where byID[id] == nil {
            dial(.hostPort(host: NWEndpoint.Host(a.host), port: NWEndpoint.Port(rawValue: a.port)!), key: "\(a.host):\(a.port)")
        }
        if byID.isEmpty {
            for g in Self.gatewayGuesses() {
                dial(.hostPort(host: NWEndpoint.Host(g), port: NWEndpoint.Port(rawValue: Self.tcpPort)!), key: "\(g):\(Self.tcpPort)")
            }
        }
        publishNearby()
    }

    private func dial(_ endpoint: NWEndpoint, key: String) {
        let now = Clock.now()
        if let t = dialing[key], now - t < 6 { return }
        dialing[key] = now
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 5
            tcp.connectionTimeout = 4
        }
        adopt(NWConnection(to: endpoint, using: params), outgoing: true)
    }

    // MARK: TCP connections

    private func adopt(_ nw: NWConnection, outgoing: Bool) {
        let c = Conn(nw, outgoing: outgoing)
        conns[ObjectIdentifier(c)] = c
        nw.stateUpdateHandler = { [weak self, weak c] st in
            guard let self, let c else { return }
            switch st {
            case .ready:
                self.sendHello(c)
                self.read(c)
            case .failed, .cancelled:
                self.closed(c)
            case .waiting:
                c.nw.cancel()   // nobody there: give up, the redial loop tries again
            default: break
            }
        }
        nw.start(queue: queue)
    }

    private func closed(_ c: Conn) {
        guard conns.removeValue(forKey: ObjectIdentifier(c)) != nil else { return }
        if let f = c.file { try? f.handle.close(); try? FileManager.default.removeItem(at: f.url) }
        guard let id = c.id, byID[id] === c else { return }
        byID[id] = nil
        udpOut.removeValue(forKey: id)?.cancel()
        if joined.remove(id) != nil { onConnection?(id, false) }
        publishNearby()
        gossip()
    }

    private func read(_ c: Conn) {
        c.nw.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self, weak c] data, _, done, err in
            guard let self, let c else { return }
            if let data, !data.isEmpty {
                c.buffer.append(data)
                guard self.parseFrames(c) else { c.nw.cancel(); return }
            }
            if done || err != nil { c.nw.cancel(); return }
            self.read(c)
        }
    }

    /// Returns false on a protocol error.
    private func parseFrames(_ c: Conn) -> Bool {
        while c.buffer.count >= 5 {
            let b = c.buffer
            let start = b.startIndex
            let len = Int(b[start]) << 24 | Int(b[start + 1]) << 16 | Int(b[start + 2]) << 8 | Int(b[start + 3])
            guard len >= 1, len <= Self.maxFrame else { return false }
            guard b.count >= 4 + len else { return true }
            let type = b[start + 4]
            let payload = Data(b[(start + 5)..<(start + 4 + len)])
            c.buffer = Data(b[(start + 4 + len)...])
            handleFrame(c, type, payload)
        }
        return true
    }

    private func handleFrame(_ c: Conn, _ type: UInt8, _ p: Data) {
        switch type {
        case 0x10: hello(c, obj(p))
        case 0x11:
            guard let peers = obj(p)["peers"] as? [[String: Any]] else { return }
            for e in peers {
                guard let id = e["id"] as? String, id != myID, let ip = e["ip"] as? String,
                      let port = (e["tcp"] as? NSNumber)?.uint16Value, port > 0 else { continue }
                known[id] = (Self.clean(ip), port)
            }
            redial()
        case 0x12:
            guard let id = c.id else { return }
            let theirs = Set((obj(p)["crew"] as? [String]) ?? []).union([id]).subtracting([myID])
            let grown = crew.union(theirs)
            if grown != crew { crew = grown; onCrew?(crew) }
            markJoined(id)
            joinCrewMembers()   // their group may include riders we're linked to but haven't joined
        case 0x20:
            if Self.isUnreliableKind(p) { c.theyWantTcp = Clock.now() }
            if let id = c.id, joined.contains(id) { onData?(id, p) }
        case 0x30:
            let o = obj(p)
            guard let name = o["name"] as? String, let size = (o["size"] as? NSNumber)?.int64Value else { return }
            if let f = c.file { try? f.handle.close(); try? FileManager.default.removeItem(at: f.url) }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ht-\(UUID().uuidString)")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            let progress = Progress(totalUnitCount: max(size, 1))
            c.file = (name, size, url, h, progress)
            onReceiving?(name, progress)
        case 0x31:
            guard let f = c.file else { return }
            f.handle.write(p)
            f.progress.completedUnitCount += Int64(p.count)
        case 0x32:
            guard let f = c.file else { return }
            c.file = nil
            try? f.handle.close()
            if f.progress.completedUnitCount == f.size { onResource?(f.name, f.url) }   // copied synchronously
            try? FileManager.default.removeItem(at: f.url)
        default:
            break   // unknown frame types are ignored
        }
    }

    private func hello(_ c: Conn, _ o: [String: Any]) {
        guard let id = o["id"] as? String, !id.isEmpty else { c.nw.cancel(); return }
        if id == myID { c.nw.cancel(); return }   // dialled ourselves (gateway probe on the host)
        c.id = id
        c.name = (o["n"] as? String) ?? "Rider"
        c.emoji = (o["e"] as? String) ?? "🙂"
        c.udpPort = (o["udp"] as? NSNumber)?.uint16Value ?? 0
        c.tcpPort = (o["tcp"] as? NSNumber)?.uint16Value ?? 0
        c.token = (o["tok"] as? NSNumber)?.uint32Value ?? 0
        if let old = byID[id], old !== c {
            // Two connections to the same rider: keep the one dialled by the smaller id.
            let dialer: (Conn) -> String = { $0.outgoing ? self.myID : id }
            let keepNew = dialer(c) == min(myID, id) && dialer(old) != min(myID, id)
            if !keepNew { c.nw.cancel(); return }
            byID[id] = c
            old.nw.cancel()   // its close doesn't disconnect: byID already points to the new one
        } else {
            byID[id] = c
        }
        if let host = c.host, c.tcpPort > 0 { known[id] = (host, c.tcpPort) }
        udpOut.removeValue(forKey: id)?.cancel()
        publishNearby()
        gossip()
        if crew.contains(id) { join(c) }
    }

    private func join(_ c: Conn) {
        guard let id = c.id else { return }
        sendFrame(c, 0x12, json(["crew": Array(crew.union([myID]))]))
        markJoined(id)
    }

    /// Joins every group member we're linked to but not yet joined with.
    private func joinCrewMembers() {
        for (id, c) in byID where crew.contains(id) && !joined.contains(id) { join(c) }
    }

    private func markJoined(_ id: String) {
        guard joined.insert(id).inserted else { return }
        byID[id]?.lastUdp = Clock.now()
        onConnection?(id, true)
        publishNearby()
    }

    private func sendHello(_ c: Conn) {
        sendFrame(c, 0x10, json(["v": 1, "id": myID, "n": name, "e": emoji,
                                 "udp": Int(myUDPPort), "tcp": Int(myTCPPort), "tok": Int(token)]))
    }

    /// Tell everyone who else we're linked to, so a full mesh forms.
    private func gossip() {
        for c in byID.values {
            let list: [[String: Any]] = byID.compactMap { id, o in
                guard id != c.id, let h = o.host else { return nil }
                let port = known[id]?.port ?? o.tcpPort
                return port > 0 ? ["id": id, "ip": h, "tcp": Int(port)] : nil
            }
            sendFrame(c, 0x11, json(["peers": list]))
        }
    }

    private func publishNearby() {
        onNearby?(byID.values.compactMap { c in c.id.map { PeerLink.Nearby(id: $0, name: c.name, emoji: c.emoji) } })
    }

    private func sendFrame(_ c: Conn, _ type: UInt8, _ payload: Data, done: (() -> Void)? = nil) {
        var f = Data(capacity: 5 + payload.count)
        let len = UInt32(payload.count + 1)
        withUnsafeBytes(of: len.bigEndian) { f.append(contentsOf: $0) }
        f.append(type)
        f.append(payload)
        c.nw.send(content: f, completion: .contentProcessed { _ in done?() })
    }

    /// Sends a file in 64 KiB chunks, one after another, so memory stays small.
    private func pump(_ c: Conn, _ h: FileHandle) {
        guard conns[ObjectIdentifier(c)] != nil else { try? h.close(); return }
        let data = (try? h.read(upToCount: Self.chunk)) ?? Data()
        if data.isEmpty {
            try? h.close()
            sendFrame(c, 0x32, Data())
            return
        }
        sendFrame(c, 0x31, data) { [weak self] in self?.queue.async { self?.pump(c, h) } }
    }

    // MARK: UDP

    private func sendDatagram(_ id: String, _ data: Data) {
        guard let c = byID[id], c.udpPort > 0, let host = c.host else { return }
        let out: NWConnection
        if let o = udpOut[id] { out = o } else {
            out = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: c.udpPort)!, using: .udp)
            out.start(queue: queue)
            udpOut[id] = out
        }
        var d = Data([0x48, 0x54])
        withUnsafeBytes(of: token.bigEndian) { d.append(contentsOf: $0) }
        d.append(data)
        out.send(content: d, completion: .idempotent)
    }

    private func readDatagrams(_ nw: NWConnection) {
        nw.receiveMessage { [weak self] data, _, _, err in
            guard let self else { return }
            if let data, data.count > 6, data[data.startIndex] == 0x48, data[data.startIndex + 1] == 0x54 {
                let s = data.startIndex
                let tok = UInt32(data[s + 2]) << 24 | UInt32(data[s + 3]) << 16 | UInt32(data[s + 4]) << 8 | UInt32(data[s + 5])
                if tok != 0, let (id, c) = self.byID.first(where: { $0.value.token == tok }) {
                    c.lastUdp = Clock.now()
                    if self.joined.contains(id) { self.onData?(id, Data(data.dropFirst(6))) }
                }
            }
            if err == nil { self.readDatagrams(nw) } else { nw.cancel() }
        }
    }

    // MARK: Helpers

    /// Voice, ping or pong: normally sent over UDP, so seeing one on TCP means our UDP isn't arriving.
    static func isUnreliableKind(_ p: Data) -> Bool {
        guard let first = p.first else { return false }
        if first == 1 { return true }
        guard first == 2, p.count >= 8 else { return false }
        let head = String(decoding: p.dropFirst().prefix(9), as: UTF8.self)
        return head.hasPrefix("{\"ping\"") || head.hasPrefix("{\"pong\"")
    }

    private func stopAll() {
        running = false
        timer?.cancel(); timer = nil
        browser?.cancel(); browser = nil
        tcpListener?.cancel(); tcpListener = nil
        udpListener?.cancel(); udpListener = nil
        let gone = joined
        joined = []
        for c in conns.values { c.nw.cancel() }
        conns = [:]; byID = [:]; dialing = [:]
        udpOut.values.forEach { $0.cancel() }; udpOut = [:]
        for id in gone { onConnection?(id, false) }
        publishNearby()
    }

    private func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8) }
    private func obj(_ d: Data) -> [String: Any] { ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]) ?? [:] }

    static func clean(_ h: NWEndpoint.Host) -> String { clean("\(h)") }
    static func clean(_ s: String) -> String {
        var t = s
        if let i = t.firstIndex(of: "%") { t = String(t[..<i]) }        // drop "%en0"
        if t.hasPrefix("::ffff:") { t = String(t.dropFirst(7)) }          // IPv4-mapped IPv6
        return t
    }

    /// Likely hotspot hosts: iPhone hotspot (172.20.10.1) and x.y.z.1 of our own Wi-Fi address.
    static func gatewayGuesses() -> [String] {
        var mine: Set<String> = [], guesses: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            var p: UnsafeMutablePointer<ifaddrs>? = first
            while let a = p {
                if let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                    let ip = String(cString: host), ifname = String(cString: a.pointee.ifa_name)
                    mine.insert(ip)
                    if ifname.hasPrefix("en") || ifname.hasPrefix("bridge") {
                        let parts = ip.split(separator: ".")
                        if parts.count == 4, !ip.hasPrefix("169.254") { guesses.append("\(parts[0]).\(parts[1]).\(parts[2]).1") }
                    }
                }
                p = a.pointee.ifa_next
            }
            freeifaddrs(first)
        }
        guesses.append("172.20.10.1")
        var seen: Set<String> = []
        return guesses.filter { !mine.contains($0) && seen.insert($0).inserted }
    }
}
