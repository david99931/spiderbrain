import Foundation
import Automerge
import InkCore

/// Saves a canvas to disk as you work, and opens it again on launch.
///
/// A canvas is a folder holding two files:
///
/// - `canvas.automerge`: a full save of the document.
/// - `changes.log`: every change since that save, appended as it happens.
///
/// Appending a change takes well under a millisecond and writes only the change,
/// a few KB for a stroke. A full save of a large canvas can take seconds, so it
/// only happens in `compact()`: when the app goes to the background, and on open
/// once the log has grown. Opening reads the save and replays the log.
///
/// Crash safety: the full save is written atomically, and only then is the log
/// emptied. A crash in between leaves changes in the log that are already in the
/// save; replaying them is harmless, because Automerge ignores changes it has.
///
/// Main thread only. File writes go to a background queue in order.
public final class CanvasStore {

    public let directory: URL
    public let document: CanvasDocument

    /// The most recent failure to save, for the UI to surface. Saving keeps
    /// trying on later changes.
    public private(set) var lastError: Error?

    /// Moves and resizes arrive every frame; writing each one would bloat the
    /// document's history. They're held here, latest version per node, and
    /// written once the node has been still for `coalescingDelay`.
    private var pendingNodeUpdates: [UUID: Node] = [:]
    private var pendingOrder: [UUID] = []
    private var flushWork: DispatchWorkItem?
    public var coalescingDelay: TimeInterval = 0.4

    private let io = DispatchQueue(label: "spiderbrain.canvas-store.io")
    private var baseURL: URL { directory.appendingPathComponent("canvas.automerge") }
    private var logURL: URL { directory.appendingPathComponent("changes.log") }

    /// Compact on open once the log is bigger than this.
    public static let compactionThreshold = 4 * 1024 * 1024

    // MARK: - Opening

    /// Open the canvas in `directory`, or start a new one there if it's empty.
    ///
    /// - Parameters:
    ///   - newCanvasId: the id to give the canvas if one is created here.
    ///   - newTitle: likewise its title.
    public init(
        directory: URL,
        identity: AuthorIdentity = .current,
        newCanvasId: UUID = UUID(),
        newTitle: String = "Untitled"
    ) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let fm = FileManager.default
        if fm.fileExists(atPath: directory.appendingPathComponent("canvas.automerge").path) {
            var data = try Data(contentsOf: directory.appendingPathComponent("canvas.automerge"))
            let log = directory.appendingPathComponent("changes.log")
            if fm.fileExists(atPath: log.path) {
                // A save followed by change chunks is itself a valid document.
                data.append(try Data(contentsOf: log))
            }
            document = try CanvasDocument(data: data, authorId: identity.id, authorName: identity.name)
        } else {
            document = try CanvasDocument(
                newCanvasBy: identity.id, authorName: identity.name, id: newCanvasId, title: newTitle
            )
        }
    }

    /// Read the canvas for display, and write anything opening produced.
    public func load() throws -> CanvasDocument.Snapshot {
        let snapshot = try document.snapshot()
        let logSize = (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size] as? Int) ?? 0
        if logSize > Self.compactionThreshold || !FileManager.default.fileExists(atPath: baseURL.path) {
            try compact()
        } else {
            appendNewChanges()   // e.g. this author joining the members list
        }
        return snapshot
    }

    // MARK: - Recording

    /// Save what the canvas just changed. Hook this to `CanvasController.onEffects`.
    public func record(_ effects: [CanvasEffect]) {
        var immediate: [CanvasEffect] = []
        for effect in effects {
            if case .nodeUpdated(let node) = effect {
                if pendingNodeUpdates[node.id] == nil { pendingOrder.append(node.id) }
                pendingNodeUpdates[node.id] = node
            } else {
                immediate.append(effect)
            }
        }

        if immediate.isEmpty {
            scheduleFlush()
        } else {
            // Anything else goes in order after the updates before it, so an update
            // followed by a delete can't be written as a delete followed by an update.
            write(pendingEffects() + immediate)
        }
    }

    /// Called after this device's own changes reach the document: a linked
    /// canvas uses it to send them to peers.
    public var onLocalChange: (() -> Void)?

    // MARK: - Syncing

    /// The next Automerge sync message for one peer, or nil if that peer is
    /// up to date as far as `peer` knows. Each peer needs its own `PeerSyncState`.
    public func syncMessage(for peer: PeerSyncState) -> Data? {
        document.doc.generateSyncMessage(state: peer.state)
    }

    /// Merge a peer's sync message, and save what it brought.
    ///
    /// - Returns: whether the canvas changed, so the view knows to redraw.
    public func receiveSyncMessage(_ message: Data, from peer: PeerSyncState) throws -> Bool {
        flush()   // anything still held goes in first, so it merges like any other edit
        let before = document.doc.heads()
        try document.doc.receiveSyncMessage(state: peer.state, message: message)
        guard document.doc.heads() != before else { return false }
        appendNewChanges()
        changesWritten += 1
        return true
    }

    /// The canvas as it stands now, merged changes included.
    public func currentSnapshot() throws -> CanvasDocument.Snapshot {
        flush()
        return try document.snapshot()
    }

    /// How many batches of changes this store has written since it was opened.
    /// The library uses it to tell whether a canvas was modified.
    public private(set) var changesWritten = 0

    /// Rename the canvas, saved immediately.
    public func setTitle(_ title: String) {
        flush()
        do {
            try document.setTitle(title)
            document.commit("rename")
            appendNewChanges()
            changesWritten += 1
            onLocalChange?()
        } catch {
            lastError = error
        }
    }

    /// Write anything still being held. Call before compacting or quitting.
    public func flush() {
        let effects = pendingEffects()
        guard !effects.isEmpty else { return }
        write(effects)
    }

    /// Rewrite the full save and empty the log.
    public func compact() throws {
        flush()
        let data = document.doc.save()
        _ = document.doc.encodeNewChanges()   // everything is in the save now
        let base = baseURL, log = logURL
        var failure: Error?
        io.sync {
            do {
                try data.write(to: base, options: .atomic)
                try Data().write(to: log, options: .atomic)
            } catch {
                failure = error
            }
        }
        if let failure { lastError = failure; throw failure }
    }

    /// Wait until every write so far has reached the disk. For tests.
    public func waitForWrites() {
        io.sync {}
    }

    // MARK: - Internals

    private func pendingEffects() -> [CanvasEffect] {
        flushWork?.cancel()
        flushWork = nil
        let effects = pendingOrder.compactMap { pendingNodeUpdates[$0] }.map(CanvasEffect.nodeUpdated)
        pendingNodeUpdates.removeAll()
        pendingOrder.removeAll()
        return effects
    }

    private func scheduleFlush() {
        flushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        flushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + coalescingDelay, execute: work)
    }

    private func write(_ effects: [CanvasEffect]) {
        do {
            try document.record(effects)
            document.commit()
            appendNewChanges()
            changesWritten += 1
            onLocalChange?()
        } catch {
            lastError = error
        }
    }

    private func appendNewChanges() {
        let chunk = document.doc.encodeNewChanges()
        guard !chunk.isEmpty else { return }
        let log = logURL
        io.async { [weak self] in
            do {
                if let handle = try? FileHandle(forWritingTo: log) {
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: chunk)
                } else {
                    try chunk.write(to: log)
                }
            } catch {
                DispatchQueue.main.async { self?.lastError = error }
            }
        }
    }
}

/// The person making changes on this device.
///
/// A random id kept in this device's settings, plus a display name. There are no
/// accounts yet: when there are, this is what they replace.
public struct AuthorIdentity: Equatable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    public static var current: AuthorIdentity {
        let defaults = UserDefaults.standard
        let key = "spiderbrain.authorId"
        let id: UUID
        if let stored = defaults.string(forKey: key), let parsed = UUID(uuidString: stored) {
            id = parsed
        } else {
            id = UUID()
            defaults.set(id.uuidString, forKey: key)
        }
        return AuthorIdentity(id: id, name: "Me")
    }
}
