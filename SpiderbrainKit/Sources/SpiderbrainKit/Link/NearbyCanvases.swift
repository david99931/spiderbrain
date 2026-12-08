import Foundation
import Network
import InkPersistence

/// A canvas another device nearby has open and linked.
public struct NearbyCanvas: Identifiable, Hashable {
    public var id: String { "\(peerId.uuidString)/\(canvasId.uuidString)" }
    public let canvasId: UUID
    public let title: String
    public let deviceName: String
    public let peerId: UUID
    let endpoint: NWEndpoint

    /// Read an announcement. Nil if it isn't a canvas this build can link with.
    init?(_ result: NWBrowser.Result) {
        guard case .bonjour(let txt) = result.metadata,
              txt["v"] == LinkService.protocolVersion,
              let canvas = txt["canvas"].flatMap(UUID.init(uuidString:)),
              let peer = txt["peer"].flatMap(UUID.init(uuidString:))
        else { return nil }
        canvasId = canvas
        peerId = peer
        title = txt["title"] ?? "Untitled"
        deviceName = txt["device"] ?? "Another device"
        endpoint = result.endpoint
    }

    static func txtRecord(canvasId: UUID, title: String, identity: LinkIdentity) -> NWTXTRecord {
        // Each TXT entry holds at most 255 bytes, key included.
        NWTXTRecord([
            "v": LinkService.protocolVersion,
            "canvas": canvasId.uuidString,
            "peer": identity.peerId.uuidString,
            "title": String(title.prefix(80)),
            "device": String(identity.deviceName.prefix(60)),
        ])
    }
}

/// Lists the linked canvases open on nearby devices, for joining.
///
/// Main thread only.
public final class NearbyCanvasBrowser {

    private let identity: LinkIdentity
    private var browser: NWBrowser?

    /// The canvases nearby, sorted by title. Never includes this device's own.
    public var onChange: (([NearbyCanvas]) -> Void)?

    public init(identity: LinkIdentity) {
        self.identity = identity
    }

    deinit { browser?.cancel() }

    public func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: LinkService.type, domain: nil),
            using: LinkService.parameters()
        )
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            // One entry per device and canvas: a device reachable over two
            // interfaces is announced twice.
            var unique: [String: NearbyCanvas] = [:]
            for case let nearby? in results.map(NearbyCanvas.init) where nearby.peerId != self.identity.peerId {
                unique[nearby.id] = nearby
            }
            self.onChange?(unique.values.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            })
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }
}

/// Fetches a copy of a nearby canvas, ready to add to the library.
///
/// Connects to the device showing it, says which canvas it wants, and runs
/// Automerge sync into an empty document until the canvas has arrived. Content
/// still on its way comes across when the canvas is opened, linked.
///
/// Main thread only.
public final class CanvasJoiner {

    public enum Failure: LocalizedError {
        case timedOut
        case disconnected

        public var errorDescription: String? {
            switch self {
            case .timedOut: return "The other device didn't respond. Check it still has the canvas open."
            case .disconnected: return "The connection to the other device was lost."
            }
        }
    }

    private let nearby: NearbyCanvas
    private let identity: LinkIdentity
    private let joining: JoiningCanvas
    private let sync = PeerSyncState()
    private var connection: LinkConnection?
    private var completion: ((Result<JoiningCanvas, Error>) -> Void)?

    public init(nearby: NearbyCanvas, identity: LinkIdentity) {
        self.nearby = nearby
        self.identity = identity
        self.joining = JoiningCanvas(canvasId: nearby.canvasId)
    }

    public func start(timeout: TimeInterval = 20, completion: @escaping (Result<JoiningCanvas, Error>) -> Void) {
        self.completion = completion
        let connection = LinkConnection(to: nearby.endpoint)
        self.connection = connection

        connection.onReady = { [weak self, weak connection] in
            guard let self, let connection else { return }
            connection.sendHello(LinkHello(
                peer: self.identity.peerId, canvas: self.nearby.canvasId, device: self.identity.deviceName
            ))
        }
        connection.onFrame = { [weak self] kind, data in
            self?.handle(kind, data)
        }
        connection.onClosed = { [weak self] error in
            self?.finish(.failure(error ?? Failure.disconnected))
        }
        connection.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(.failure(Failure.timedOut))
        }
    }

    public func cancel() {
        completion = nil
        connection?.cancel()
        connection = nil
    }

    private func handle(_ kind: UInt8, _ data: Data) {
        switch kind {
        case LinkFrame.hello:
            // The other device accepted: start asking for the canvas.
            send()
        case LinkFrame.sync:
            do {
                try joining.receiveSyncMessage(data, from: sync)
            } catch {
                return finish(.failure(error))
            }
            send()
            if joining.isReady { finish(.success(joining)) }
        default:
            break
        }
    }

    private func send() {
        if let message = joining.syncMessage(for: sync) {
            connection?.send(LinkFrame.sync, message)
        }
    }

    private func finish(_ result: Result<JoiningCanvas, Error>) {
        guard let completion else { return }
        self.completion = nil
        // Let the last message go out before closing.
        let connection = self.connection
        self.connection = nil
        connection?.onClosed = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { connection?.cancel() }
        completion(result)
    }
}
