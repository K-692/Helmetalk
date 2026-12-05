import MultipeerConnectivity

/// One-to-one MultipeerConnectivity link that reconnects by itself.
/// Both phones advertise and browse; only the phone with the smaller id invites,
/// so the two never cross invitations.
final class PeerLink: NSObject, @unchecked Sendable {
    static let serviceType = "helmetalk"

    let myID = UUID().uuidString

    // Callbacks arrive on a background queue.
    var onConnection: ((Bool, String?) -> Void)?
    var onData: ((Data) -> Void)?
    var onResource: ((String, URL) -> Void)?

    private let queue = DispatchQueue(label: "helmetalk.peerlink")
    private let lock = NSLock()
    private var peerID: MCPeerID?
    private var _session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?

    private var session: MCSession? {
        get { lock.lock(); defer { lock.unlock() }; return _session }
        set { lock.lock(); _session = newValue; lock.unlock() }
    }

    func start(name: String) {
        queue.async { [self] in
            stopAll()
            let display = String(decoding: name.utf8.prefix(60), as: UTF8.self)
            let pid = MCPeerID(displayName: display.isEmpty ? "Rider" : display)
            peerID = pid
            newSession()
            let adv = MCNearbyServiceAdvertiser(peer: pid, discoveryInfo: ["id": myID], serviceType: Self.serviceType)
            adv.delegate = self
            adv.startAdvertisingPeer()
            advertiser = adv
            let br = MCNearbyServiceBrowser(peer: pid, serviceType: Self.serviceType)
            br.delegate = self
            br.startBrowsingForPeers()
            browser = br
        }
    }

    func stop() {
        queue.async { [self] in
            stopAll()
            peerID = nil
        }
    }

    func send(_ data: Data?, reliable: Bool) {
        guard let data, let s = session, !s.connectedPeers.isEmpty else { return }
        try? s.send(data, toPeers: s.connectedPeers, with: reliable ? .reliable : .unreliable)
    }

    func sendFile(_ url: URL, name: String) {
        guard let s = session, let peer = s.connectedPeers.first else { return }
        s.sendResource(at: url, withName: name, toPeer: peer) { _ in }
    }

    // MARK: - Private (on `queue`)

    private func stopAll() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.delegate = nil
        session?.disconnect()
        advertiser = nil; browser = nil; session = nil
    }

    private func newSession() {
        guard let peerID else { return }
        session?.delegate = nil
        session?.disconnect()
        let s = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        s.delegate = self
        session = s
    }

    /// A fresh session and a fresh browse is the most reliable way back from any failure.
    private func reset() {
        newSession()
        browser?.stopBrowsingForPeers()
        browser?.startBrowsingForPeers()
    }
}

extension PeerLink: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peer: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        queue.async { [self] in
            guard browser === self.browser, let s = session, s.connectedPeers.isEmpty,
                  let theirs = info?["id"], myID < theirs else { return }
            browser.invitePeer(peer, to: s, withContext: nil, timeout: 10)
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peer: MCPeerID) {}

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
            // Two riders only: refuse anyone else once connected.
            guard let s = session, s.connectedPeers.isEmpty else { invitationHandler(false, nil); return }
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
            switch state {
            case .connected:
                onConnection?(true, peerID.displayName)
            case .notConnected:
                guard session.connectedPeers.isEmpty else { return }
                onConnection?(false, nil)
                reset()
            default:
                break
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        onData?(data)
    }

    func session(_ session: MCSession, didFinishReceivingResourceWithName name: String, fromPeer peerID: MCPeerID,
                 at localURL: URL?, withError error: Error?) {
        // The temp file is removed after this returns, so the handler copies it synchronously.
        guard error == nil, let localURL else { return }
        onResource?(name, localURL)
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
}
