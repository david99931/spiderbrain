import Foundation
import Automerge

/// A canvas on its way from another device, before it's in the library.
///
/// Starts as an empty document and fills in by Automerge sync. It must start
/// empty: if it created the canvas's top-level maps itself, merging would keep
/// one set of maps and hide everything in the other. See `CanvasDocument`.
public final class JoiningCanvas {

    /// The canvas being asked for, from the other device's announcement.
    public let canvasId: UUID
    private let doc = Document()

    public init(canvasId: UUID) {
        self.canvasId = canvasId
    }

    public func syncMessage(for peer: PeerSyncState) -> Data? {
        doc.generateSyncMessage(state: peer.state)
    }

    public func receiveSyncMessage(_ message: Data, from peer: PeerSyncState) throws {
        try doc.receiveSyncMessage(state: peer.state, message: message)
    }

    /// The canvas has arrived: it's the one asked for, and its structure is here.
    ///
    /// Its content may still be arriving. That's fine: once it's open, syncing
    /// continues and brings in the rest.
    public var isReady: Bool {
        guard case .Scalar(.String(let raw))? = try? doc.get(obj: .ROOT, key: "id"),
              UUID(uuidString: raw) == canvasId else { return false }
        return ["strokes", "nodes", "connections", "members"].allSatisfy { key in
            if case .Object(_, .Map)? = try? doc.get(obj: .ROOT, key: key) { return true }
            return false
        }
    }

    public var title: String? {
        if case .Scalar(.String(let title))? = try? doc.get(obj: .ROOT, key: "title") { return title }
        return nil
    }

    func save() -> Data { doc.save() }
}

/// What one connected peer is known to have, so sync sends only what it lacks.
///
/// One per peer per connection. Wraps Automerge's `SyncState` so the app and the
/// network layer don't depend on Automerge directly.
public final class PeerSyncState {
    let state = SyncState()
    public init() {}
}
