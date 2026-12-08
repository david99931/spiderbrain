import Foundation
import Network

/// The wire format between two devices linking a canvas.
///
/// Every message is a frame: a 4-byte big-endian length, then one byte saying
/// what it is, then the payload. A connection opens with each side sending a
/// `hello` naming the canvas it wants; after that, only Automerge sync messages.
enum LinkFrame {
    static let hello: UInt8 = 1
    static let sync: UInt8 = 2

    /// A frame bigger than this is treated as a broken connection, not allocated.
    static let maxLength = 512 * 1024 * 1024
}

/// Bonjour details shared by every part of linking.
enum LinkService {
    static let type = "_spiderbrain._tcp"
    /// Bumped when the wire format changes, so old and new builds ignore each other
    /// rather than misreading each other's messages.
    static let protocolVersion = "2"

    static func parameters() -> NWParameters {
        let parameters = NWParameters.tcp
        // Also over peer-to-peer Wi-Fi, so two devices link without a shared network.
        parameters.includePeerToPeer = true
        return parameters
    }
}

/// The first message each side sends: who it is and which canvas it's here for.
struct LinkHello: Codable {
    var version: String = LinkService.protocolVersion
    let peer: UUID
    let canvas: UUID
    let device: String
}

/// A TCP connection carrying framed messages. Main thread only: every callback
/// arrives on the main queue.
final class LinkConnection {

    let connection: NWConnection
    /// This side dialled, so it speaks first: the hello goes out on connecting.
    let isOutgoing: Bool
    var onReady: (() -> Void)?
    var onFrame: ((UInt8, Data) -> Void)?
    /// Called once, when the connection fails or is cancelled.
    var onClosed: ((Error?) -> Void)?

    private var closed = false

    /// A connection another device made to this one.
    init(incoming connection: NWConnection) {
        self.connection = connection
        self.isOutgoing = false
    }

    /// Dial another device.
    init(to endpoint: NWEndpoint) {
        self.connection = NWConnection(to: endpoint, using: LinkService.parameters())
        self.isOutgoing = true
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onReady?()
                self.receiveFrame()
            case .failed(let error):
                self.close(error)
            case .cancelled:
                self.close(nil)
            default:
                break
            }
        }
        connection.start(queue: .main)
    }

    func send(_ kind: UInt8, _ payload: Data) {
        guard !closed else { return }
        var header = Data(count: 5)
        let length = UInt32(payload.count + 1).bigEndian
        withUnsafeBytes(of: length) { header.replaceSubrange(0..<4, with: $0) }
        header[4] = kind
        connection.send(content: header + payload, completion: .contentProcessed { [weak self] error in
            if let error { self?.close(error) }
        })
    }

    func sendHello(_ hello: LinkHello) {
        guard let data = try? JSONEncoder().encode(hello) else { return }
        send(LinkFrame.hello, data)
    }

    func cancel() {
        connection.cancel()
        close(nil)
    }

    private func close(_ error: Error?) {
        guard !closed else { return }
        closed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClosed?(error)
        onClosed = nil
        onFrame = nil
        onReady = nil
    }

    private func receiveFrame() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            guard let data, data.count == 4, error == nil else { return self.close(error) }
            let length = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
            guard length >= 1, length <= LinkFrame.maxLength else { return self.close(nil) }

            self.connection.receive(minimumIncompleteLength: length, maximumLength: length) {
                [weak self] body, _, _, error in
                guard let self, !self.closed else { return }
                guard let body, body.count == length, error == nil else { return self.close(error) }
                let kind = body[body.startIndex]
                self.onFrame?(kind, body.dropFirst())
                if !self.closed { self.receiveFrame() }
            }
            if isComplete && data.isEmpty { self.close(nil) }
        }
    }
}
