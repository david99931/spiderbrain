import Foundation
import Network
import InkPersistence

/// This device's identity on the local network.
public struct LinkIdentity: Equatable {
    /// Stable per device. Also decides who dials whom: see `CanvasLink`.
    public let peerId: UUID
    public let deviceName: String

    public init(peerId: UUID, deviceName: String) {
        self.peerId = peerId
        self.deviceName = deviceName
    }
}

/// Keeps one open canvas linked with every nearby device that has it open too.
///
/// While running, the device announces the canvas over Bonjour and looks for
/// others announcing the same canvas id. Each pair of devices makes one
/// connection: the device with the lower peer id dials, the other answers, so
/// two devices that find each other at once don't connect twice.
///
/// Over a connection the two sides run Automerge sync until each has every
/// change the other has, then send changes as they're made. Edits made while
/// apart merge the same way when the devices meet again.
///
/// Main thread only.
public final class CanvasLink {

    public let canvasId: UUID
    private let store: CanvasStore
    private let identity: LinkIdentity
    private var title: String

    /// The canvas changed because of a peer's edits: redraw it.
    public var onRemoteChange: (() -> Void)?
    /// The devices connected right now, by name.
    public var onPeersChanged: (([String]) -> Void)?

    private var listener: NWListener?
    private var browser: NWBrowser?
    private var peers: [UUID: Peer] = [:]
    /// Connections not yet past the hello, so they aren't peers yet.
    private var pending: [ObjectIdentifier: LinkConnection] = [:]
    /// Devices found announcing this canvas, for dialling and redialling.
    private var announced: [UUID: NWEndpoint] = [:]
    private var running = false
    /// Devices being dialled, so a busy browser doesn't dial one twice.
    private var dialling: Set<UUID> = []

    private final class Peer {
        let id: UUID
        let name: String
        let connection: LinkConnection
        let sync = PeerSyncState()
        init(id: UUID, name: String, connection: LinkConnection) {
            self.id = id
            self.name = name
            self.connection = connection
        }
    }

    public init(store: CanvasStore, title: String, identity: LinkIdentity) throws {
        self.store = store
        self.canvasId = try store.document.canvasId
        self.title = title
        self.identity = identity
    }

    deinit {
        listener?.cancel()
        browser?.cancel()
    }

    public var connectedDevices: [String] { peers.values.map(\.name).sorted() }

    // MARK: - Running

    public func start() throws {
        guard !running else { return }
        running = true
        store.onLocalChange = { [weak self] in self?.sendToAll() }

        let listener = try NWListener(using: LinkService.parameters())
        listener.service = service()
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.restartListenerLater() }
        }
        listener.start(queue: .main)
        self.listener = listener

        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: LinkService.type, domain: nil),
            using: LinkService.parameters()
        )
        browser.browseResultsChangedHandler = { [weak self] results, _ in self?.found(results) }
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stop() {
        guard running else { return }
        running = false
        store.onLocalChange = nil
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        for connection in pending.values { connection.cancel() }
        pending.removeAll()
        let current = Array(peers.values)
        peers.removeAll()
        for peer in current { peer.connection.cancel() }
        announced.removeAll()
        onPeersChanged?([])
    }

    /// Announce the new title, so devices browsing to join see it.
    public func updateTitle(_ title: String) {
        self.title = title
        listener?.service = service()
    }

    // MARK: - Finding each other

    private func service() -> NWListener.Service {
        // The service name only has to be unique; people see the title and device.
        NWListener.Service(
            name: identity.peerId.uuidString,
            type: LinkService.type,
            txtRecord: NearbyCanvas.txtRecord(canvasId: canvasId, title: title, identity: identity)
        )
    }

    private func found(_ results: Set<NWBrowser.Result>) {
        announced.removeAll()
        for result in results {
            guard let nearby = NearbyCanvas(result), nearby.canvasId == canvasId,
                  nearby.peerId != identity.peerId else { continue }
            announced[nearby.peerId] = result.endpoint
        }
        dialAnnounced()
    }

    /// Dial every device announcing this canvas that it's this device's turn to dial.
    private func dialAnnounced() {
        guard running else { return }
        for (peerId, endpoint) in announced where shouldDial(peerId) {
            guard peers[peerId] == nil, !dialling.contains(peerId) else { continue }
            dial(peerId, at: endpoint)
        }
    }

    private func shouldDial(_ peerId: UUID) -> Bool {
        identity.peerId.uuidString < peerId.uuidString
    }

    private func dial(_ peerId: UUID, at endpoint: NWEndpoint) {
        dialling.insert(peerId)
        let connection = LinkConnection(to: endpoint)
        let key = ObjectIdentifier(connection)
        pending[key] = connection
        connection.onReady = { [weak self, weak connection] in
            guard let self, let connection else { return }
            connection.sendHello(self.hello)
        }
        connection.onFrame = { [weak self, weak connection] kind, data in
            guard let self, let connection else { return }
            self.handshake(kind, data, on: connection)
        }
        connection.onClosed = { [weak self] _ in
            guard let self else { return }
            self.pending[key] = nil
            self.dialling.remove(peerId)
            self.redialLater()
        }
        connection.start()
    }

    private func accept(_ nwConnection: NWConnection) {
        let connection = LinkConnection(incoming: nwConnection)
        let key = ObjectIdentifier(connection)
        pending[key] = connection
        connection.onFrame = { [weak self, weak connection] kind, data in
            guard let self, let connection else { return }
            self.handshake(kind, data, on: connection)
        }
        connection.onClosed = { [weak self] _ in self?.pending[key] = nil }
        connection.start()
    }

    private var hello: LinkHello {
        LinkHello(peer: identity.peerId, canvas: canvasId, device: identity.deviceName)
    }

    /// The first frame on a connection must be a hello for this canvas.
    private func handshake(_ kind: UInt8, _ data: Data, on connection: LinkConnection) {
        let key = ObjectIdentifier(connection)
        guard kind == LinkFrame.hello,
              let theirs = try? JSONDecoder().decode(LinkHello.self, from: data),
              theirs.version == LinkService.protocolVersion,
              theirs.canvas == canvasId,
              theirs.peer != identity.peerId
        else {
            pending[key] = nil
            connection.cancel()
            return
        }
        pending[key] = nil
        dialling.remove(theirs.peer)
        // Whoever dialled said hello on connecting; whoever answers says it back.
        if !connection.isOutgoing { connection.sendHello(hello) }
        adopt(connection, as: theirs)
    }

    private func adopt(_ connection: LinkConnection, as hello: LinkHello) {
        // A newer connection replaces an older one: the old one is likely dead,
        // after a network change, and just hasn't noticed yet.
        if let old = peers[hello.peer] {
            old.connection.onClosed = nil
            old.connection.cancel()
        }
        let peer = Peer(id: hello.peer, name: hello.device, connection: connection)
        peers[hello.peer] = peer

        connection.onFrame = { [weak self, weak peer] kind, data in
            guard let self, let peer, kind == LinkFrame.sync else { return }
            self.receive(data, from: peer)
        }
        connection.onClosed = { [weak self, weak peer] _ in
            guard let self, let peer, self.peers[peer.id] === peer else { return }
            self.peers[peer.id] = nil
            self.onPeersChanged?(self.connectedDevices)
            self.redialLater()
        }
        onPeersChanged?(connectedDevices)
        send(to: peer)
    }

    // MARK: - Syncing

    private func receive(_ message: Data, from peer: Peer) {
        do {
            let changed = try store.receiveSyncMessage(message, from: peer.sync)
            if changed {
                onRemoteChange?()
                sendToAll()           // pass it on to anyone else linked
            } else {
                send(to: peer)
            }
        } catch {
            // A message this device can't read: drop the connection, and start
            // afresh with a clean sync state when it reconnects.
            print("⚠️ Link: bad sync message from \(peer.name): \(error)")
            peer.connection.cancel()
        }
    }

    private func send(to peer: Peer) {
        if let message = store.syncMessage(for: peer.sync) {
            peer.connection.send(LinkFrame.sync, message)
        }
    }

    private func sendToAll() {
        for peer in peers.values { send(to: peer) }
    }

    // MARK: - Recovering

    private var redialScheduled = false

    private func redialLater() {
        guard running, !redialScheduled else { return }
        redialScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.redialScheduled = false
            self?.dialAnnounced()
        }
    }

    private func restartListenerLater() {
        listener?.cancel()
        listener = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.running, self.listener == nil,
                  let listener = try? NWListener(using: LinkService.parameters()) else { return }
            listener.service = self.service()
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: .main)
            self.listener = listener
        }
    }
}
