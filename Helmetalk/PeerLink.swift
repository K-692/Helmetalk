import Foundation

/// Stable rider id per install, so riders recognise each other after a restart.
enum RiderID {
    static let mine: String = {
        if let id = UserDefaults.standard.string(forKey: "riderID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "riderID")
        return id
    }()
}

/// The app's single link to the other riders, built from two transports that run together:
/// - MultipeerTransport: Apple peer-to-peer, iPhone ↔ iPhone, no setup.
/// - LanTransport: Wi-Fi / hotspot (docs/PROTOCOL.md), iPhone ↔ Android and any mix.
/// A rider is connected if either transport reaches them; messages go over Wi-Fi when it
/// reaches them, otherwise over the Apple link. Callbacks arrive on a background queue.
final class PeerLink: @unchecked Sendable {
    struct Nearby: Equatable, Identifiable { let id: String; var name: String; var emoji: String }

    let myID = RiderID.mine

    var onConnection: ((String, Bool) -> Void)?
    var onData: ((String, Data) -> Void)?
    var onResource: ((String, URL) -> Void)?
    var onReceiving: ((String, Progress) -> Void)?
    var onNearby: (([Nearby]) -> Void)?
    var onCrew: ((Set<String>) -> Void)?

    private let mc = MultipeerTransport()
    private let lan = LanTransport()
    private let queue = DispatchQueue(label: "helmetalk.link")
    private let lock = NSLock()
    private var mcUp: Set<String> = []
    private var lanUp: Set<String> = []
    private var mcNearby: [Nearby] = []
    private var lanNearby: [Nearby] = []

    init() {
        mc.onConnection = { [weak self] id, up in self?.changed(id, up: up, lan: false) }
        lan.onConnection = { [weak self] id, up in self?.changed(id, up: up, lan: true) }
        mc.onData = { [weak self] id, d in self?.onData?(id, d) }
        lan.onData = { [weak self] id, d in self?.onData?(id, d) }
        mc.onResource = { [weak self] n, u in self?.onResource?(n, u) }
        lan.onResource = { [weak self] n, u in self?.onResource?(n, u) }
        mc.onReceiving = { [weak self] n, p in self?.onReceiving?(n, p) }
        lan.onReceiving = { [weak self] n, p in self?.onReceiving?(n, p) }
        mc.onNearby = { [weak self] l in self?.nearby(l, lan: false) }
        lan.onNearby = { [weak self] l in self?.nearby(l, lan: true) }
        mc.onCrew = { [weak self] c in self?.lan.setCrew(c); self?.onCrew?(c) }
        lan.onCrew = { [weak self] c in self?.mc.setCrew(c); self?.onCrew?(c) }
    }

    func start(name: String, emoji: String, crew: Set<String>) {
        mc.start(name: name, emoji: emoji, crew: crew)
        lan.start(name: name, emoji: emoji, crew: crew)
    }

    func stop() { mc.stop(); lan.stop() }

    func update(name: String, emoji: String) {
        mc.update(name: name, emoji: emoji)
        lan.update(name: name, emoji: emoji)
    }

    func connect(_ ids: [String]) { mc.connect(ids); lan.connect(ids) }

    func setCrew(_ ids: Set<String>) { mc.setCrew(ids); lan.setCrew(ids) }

    /// Sends to the given riders (or everyone connected), each over its best transport.
    func send(_ data: Data?, to ids: [String]? = nil, reliable: Bool) {
        guard let data else { return }
        let (viaLan, viaMC) = route(ids)
        if !viaLan.isEmpty { lan.send(data, to: viaLan, reliable: reliable) }
        if !viaMC.isEmpty { mc.send(data, to: viaMC, reliable: reliable) }
    }

    func sendFile(_ url: URL, name: String, to id: String) {
        let onLan = lock.withLock { lanUp.contains(id) }
        if onLan { lan.sendFile(url, name: name, to: id) } else { mc.sendFile(url, name: name, to: id) }
    }

    /// The heartbeat found this rider silent: drop both links so they reconnect fresh.
    func drop(_ id: String) { mc.drop(id); lan.drop(id) }

    // MARK: Private

    private func route(_ ids: [String]?) -> ([String], [String]) {
        lock.withLock {
            let all = ids ?? Array(mcUp.union(lanUp))
            var viaLan: [String] = [], viaMC: [String] = []
            for id in all {
                if lanUp.contains(id) { viaLan.append(id) } else if mcUp.contains(id) { viaMC.append(id) }
            }
            return (viaLan, viaMC)
        }
    }

    private func changed(_ id: String, up: Bool, lan isLan: Bool) {
        queue.async { [self] in
            let (was, now): (Bool, Bool) = lock.withLock {
                let was = mcUp.contains(id) || lanUp.contains(id)
                if isLan { if up { lanUp.insert(id) } else { lanUp.remove(id) } }
                else { if up { mcUp.insert(id) } else { mcUp.remove(id) } }
                return (was, mcUp.contains(id) || lanUp.contains(id))
            }
            if was != now { onConnection?(id, now) }
        }
    }

    private func nearby(_ list: [Nearby], lan isLan: Bool) {
        queue.async { [self] in
            if isLan { lanNearby = list } else { mcNearby = list }
            var merged: [String: Nearby] = [:]
            for n in mcNearby { merged[n.id] = n }
            for n in lanNearby { merged[n.id] = n }   // same rider on both: one entry
            onNearby?(merged.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
    }
}
