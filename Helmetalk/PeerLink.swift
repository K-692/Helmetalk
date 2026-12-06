import MultipeerConnectivity
import Network

/// Group link over MultipeerConnectivity (up to 8 phones, every phone talks to every phone).
///
/// - Every phone advertises and browses while Helmetalk is started, so everyone who pressed
///   Start shows up in everyone's lobby (`onNearby`).
/// - The rider picks people in the lobby; they become the *crew*. Crew lists are shared,
///   so the whole group knows each other.
/// - A crew member that drops out (distance) is invited again as soon as they're seen,
///   so riders rejoin by themselves. Only the phone with the smaller id re-invites,
///   so two phones never cross invitations; the other one steps in if that doesn't work.
final class PeerLink: NSObject, @unchecked Sendable {
    static let serviceType = "helmetalk"
    static let maxPeers = 7   // plus this phone

    struct Nearby: Equatable, Identifiable { let id: String; var name: String; var emoji: String }

    /// Stable per install, so riders recognise each other after a restart.
    let myID: String = {
        if let id = UserDefaults.standard.string(forKey: "riderID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "riderID")
        return id
    }()

    // Callbacks arrive on the link's queue.
    var onConnection: ((String, Bool) -> Void)?       // rider id, connected
    var onData: ((String, Data) -> Void)?             // rider id, data
    var onResource: ((String, URL) -> Void)?
    var onReceiving: ((String, Progress) -> Void)?    // song name, transfer progress
    var onNearby: (([Nearby]) -> Void)?
    var onCrew: ((Set<String>) -> Void)?              // crew grew through someone else's invite

    private let queue = DispatchQueue(label: "helmetalk.peerlink")
    private let lock = NSLock()
    private var peerID: MCPeerID?
    private var _session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var info: [String: String] = [:]
    private var nearby: [String: (peer: MCPeerID, info: Nearby)] = [:]
    private var crew: Set<String> = []
    private var invitedAt: [String: Double] = [:]
    private var lostSince: [String: Double] = [:]
    private var timer: DispatchSourceTimer?
    private var pathMonitor: NWPathMonitor?
    private var lastPath: String?

    private var session: MCSession? {
        get { lock.lock(); defer { lock.unlock() }; return _session }
        set { lock.lock(); _session = newValue; lock.unlock() }
    }

    /// Rider ids currently connected.
    var connectedIDs: [String] { session?.connectedPeers.map(\.displayName) ?? [] }

    func start(name: String, emoji: String, crew: Set<String>) {
        queue.async { [self] in
            stopAll()
            self.crew = crew
            let pid = MCPeerID(displayName: myID)    // the id is the peer name; names travel separately
            peerID = pid
            newSession()
            info = ["id": myID, "n": String(name.prefix(40)), "e": emoji]
            startAdvertising()
            let br = MCNearbyServiceBrowser(peer: pid, serviceType: Self.serviceType)
            br.delegate = self
            br.startBrowsingForPeers()
            browser = br
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1.5)
            t.setEventHandler { [weak self] in self?.reconnectCrew() }
            t.resume()
            timer = t
            // Wi-Fi, Bluetooth or mobile data switched off/on: discovery stops silently when the
            // radios change, so restart it (existing connections are left alone).
            let m = NWPathMonitor()
            m.pathUpdateHandler = { [weak self] path in
                let sig = "\(path.status)|" + path.availableInterfaces.map { "\($0.type)" }.sorted().joined(separator: ",")
                self?.queue.async {
                    guard let self, self.peerID != nil, sig != self.lastPath else { return }
                    let first = self.lastPath == nil
                    self.lastPath = sig
                    if !first {
                        print("[HT] network changed (\(sig)): restarting discovery")
                        self.restartDiscovery()
                    }
                }
            }
            m.start(queue: queue)
            pathMonitor = m
        }
    }

    func stop() {
        queue.async { [self] in
            stopAll()
            peerID = nil
        }
    }

    /// New name or emoji: re-advertise so lobbies show it.
    func update(name: String, emoji: String) {
        queue.async { [self] in
            guard peerID != nil else { return }
            info = ["id": myID, "n": String(name.prefix(40)), "e": emoji]
            advertiser?.stopAdvertisingPeer()
            startAdvertising()
        }
    }

    /// Lobby "Connect": invite these riders now and keep them in the crew.
    func connect(_ ids: [String]) {
        queue.async { [self] in
            crew.formUnion(ids)
            for id in ids { invite(id, force: true) }
        }
    }

    func setCrew(_ ids: Set<String>) { queue.async { [self] in crew = ids.subtracting([myID]) } }

    /// Sends to the given riders, or to everyone connected.
    func send(_ data: Data?, to ids: [String]? = nil, reliable: Bool) {
        guard let data, let s = session else { return }
        let peers = ids.map { want in s.connectedPeers.filter { want.contains($0.displayName) } } ?? s.connectedPeers
        guard !peers.isEmpty else { return }
        try? s.send(data, toPeers: peers, with: reliable ? .reliable : .unreliable)
    }

    func sendFile(_ url: URL, name: String, to id: String) {
        guard let s = session, let peer = s.connectedPeers.first(where: { $0.displayName == id }) else { return }
        s.sendResource(at: url, withName: name, toPeer: peer) { _ in }
    }

    // MARK: - Private (on `queue`)

    private func startAdvertising() {
        guard let pid = peerID else { return }
        let adv = MCNearbyServiceAdvertiser(peer: pid, discoveryInfo: info, serviceType: Self.serviceType)
        adv.delegate = self
        adv.startAdvertisingPeer()
        advertiser = adv
    }

    private func stopAll() {
        timer?.cancel(); timer = nil
        pathMonitor?.cancel(); pathMonitor = nil; lastPath = nil
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.delegate = nil
        session?.disconnect()
        advertiser = nil; browser = nil; session = nil
        nearby = [:]; invitedAt = [:]; lostSince = [:]
        publishNearby()
    }

    private func newSession() {
        guard let peerID else { return }
        session?.delegate = nil
        session?.disconnect()
        // Unencrypted (the owner's choice): skipping the DTLS handshake makes connecting and
        // reconnecting close to instant. Data only travels between nearby phones.
        let s = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .none)
        s.delegate = self
        session = s
    }

    private func isConnected(_ id: String) -> Bool {
        session?.connectedPeers.contains { $0.displayName == id } ?? false
    }

    private func invite(_ id: String, force: Bool = false) {
        guard let s = session, let browser, let found = nearby[id], !isConnected(id),
              s.connectedPeers.count < Self.maxPeers else { return }
        let now = Clock.now()
        if !force, let t = invitedAt[id], now - t < 6 { return }   // an invitation is still pending
        invitedAt[id] = now
        let context = try? JSONEncoder().encode(Array(crew.union([myID])))
        print("[HT] invite \(id.prefix(4)) at \(String(format: "%.2f", Clock.now()))")
        browser.invitePeer(found.peer, to: s, withContext: context, timeout: 6)
    }

    /// Crew members in range but not connected get invited again, every few seconds,
    /// until they're back. The smaller id invites first; after 4 s both phones try.
    private func reconnectCrew() {
        let now = Clock.now()
        for id in crew where !isConnected(id) {
            if lostSince[id] == nil { lostSince[id] = now }
            guard nearby[id] != nil else { continue }
            if myID < id || now - (lostSince[id] ?? now) > 4 { invite(id) }
        }
        // Not seen for a while: refresh discovery (iOS doesn't always report a peer again).
        // Someone in the group is missing for a while: refresh discovery on both sides of the
        // radio (iOS doesn't always report a peer again after radios or range changed).
        if crew.contains(where: { !isConnected($0) && now - (lostSince[$0] ?? now) > 6 }),
           now - lastBrowseRestart > 8 {
            restartDiscovery()
        }
    }

    private var lastBrowseRestart: Double = 0

    private func restartDiscovery() {
        lastBrowseRestart = Clock.now()
        advertiser?.stopAdvertisingPeer()
        advertiser?.startAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        browser?.startBrowsingForPeers()
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.reconnectCrew() }
    }

    /// The heartbeat says this rider stopped answering: drop the dead link now
    /// instead of waiting ~30 s for iOS to notice, so reconnecting starts at once.
    func drop(_ id: String) {
        queue.async { [self] in
            guard let s = session, let peer = s.connectedPeers.first(where: { $0.displayName == id }) else { return }
            s.cancelConnectPeer(peer)
        }
    }

    private func publishNearby() {
        onNearby?(nearby.values.map(\.info).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }
}

extension PeerLink: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peer: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        queue.async { [self] in
            guard browser === self.browser, let id = info?["id"], id != myID else { return }
            if nearby[id] == nil { print("[HT] found \(id.prefix(4)) at \(String(format: "%.2f", Clock.now()))") }
            nearby[id] = (peer, Nearby(id: id, name: info?["n"] ?? "Rider", emoji: info?["e"] ?? "🙂"))
            publishNearby()
            if crew.contains(id), myID < id { invite(id) }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peer: MCPeerID) {
        queue.async { [self] in
            guard browser === self.browser else { return }
            let gone = nearby.filter { $0.value.peer == peer }.map(\.key)
            gone.forEach { nearby[$0] = nil }
            if !gone.isEmpty { publishNearby() }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, browser === self.browser else { return }
            browser.startBrowsingForPeers()
        }
    }
}

extension PeerLink: MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peer: MCPeerID,
                    withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        queue.async { [self] in
            guard var s = session else { invitationHandler(false, nil); return }
            // They think we're disconnected while we still list them: our side is stale.
            // With just the two of us, start a clean session so the invite can't fail.
            if s.connectedPeers.contains(where: { $0.displayName == peer.displayName }), s.connectedPeers.count == 1 {
                onConnection?(peer.displayName, false)
                newSession()
                guard let fresh = session else { invitationHandler(false, nil); return }
                s = fresh
            }
            guard s.connectedPeers.count < Self.maxPeers else { invitationHandler(false, nil); return }
            // Someone picked us in their lobby (or is re-inviting their crew): join, and learn their crew.
            let theirs = context.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [peer.displayName]
            let grown = crew.union(theirs).union([peer.displayName]).subtracting([myID])
            if grown != crew { crew = grown; onCrew?(crew) }
            invitationHandler(true, s)
        }
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, advertiser === self.advertiser else { return }
            advertiser.startAdvertisingPeer()
        }
    }
}

extension PeerLink: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        queue.async { [self] in
            guard session === self.session else { return }
            let id = peerID.displayName
            switch state {
            case .connecting:
                print("[HT] connecting \(id.prefix(4)) at \(String(format: "%.2f", Clock.now()))")
            case .connected:
                invitedAt[id] = nil
                lostSince[id] = nil
                onConnection?(id, true)
            case .notConnected:
                invitedAt[id] = nil
                onConnection?(id, false)
                // A session nobody is left in can get stuck; start clean for the next invite.
                if session.connectedPeers.isEmpty { newSession() }
                // Reconnect right away (and again every 1.5 s) instead of waiting.
                if crew.contains(id) {
                    lostSince[id] = Clock.now()
                    queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.reconnectCrew() }
                }
            default:
                break
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        onData?(peerID.displayName, data)
    }

    func session(_ session: MCSession, didFinishReceivingResourceWithName name: String, fromPeer peerID: MCPeerID,
                 at localURL: URL?, withError error: Error?) {
        // The temp file is removed after this returns, so the handler copies it synchronously.
        guard error == nil, let localURL else { return }
        onResource?(name, localURL)
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {
        onReceiving?(resourceName, progress)
    }
}
