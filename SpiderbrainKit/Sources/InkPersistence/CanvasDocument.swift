import Foundation
import Automerge
import InkCore

/// A canvas stored as an Automerge document: the saved, mergeable copy.
///
/// The command executor stays the one place that validates and applies changes.
/// This document *records* the effects it reports (see `record(_:)`), and on
/// launch the canvas is rebuilt from it (see `snapshot()`). In CQRS terms, the
/// document is the durable write model and the executor's arrays are the read
/// model the renderer draws from.
///
/// Layout:
///
///     ROOT
///     ├─ format       Int   schema version
///     ├─ id           String  permanent canvas id: what linking syncs by
///     ├─ title        String  shared: renaming renames it for everyone
///     ├─ members      Map   authorId → display name  (multi-user seam)
///     ├─ strokes      Map   strokeId → Bytes (StrokeCodec, carries drawing order)
///     ├─ nodes        Map   nodeId → Map
///     │                 ├─ order         Int
///     │                 ├─ x, y, w, h    F64
///     │                 ├─ style         Bytes (JSON)
///     │                 ├─ strokes       Map strokeId → Bytes
///     │                 ├─ boundary      Bytes, optional
///     │                 ├─ recognized    Bytes (JSON), optional
///     │                 └─ text          Text   character-level merge
///     └─ connections  Map   connectionId → Map { from, to: String }
///
/// Maps have no order, so drawing order is stored explicitly: an increasing number
/// per stroke and per node, ties broken by id. Two devices can pick the same number
/// while apart; both still sort the same way, which is all z-order needs.
public final class CanvasDocument {

    /// 2 added `id` and `title`. Version 1 canvases are upgraded on open.
    public static let formatVersion: Int64 = 2

    public let doc: Document

    /// Who is making changes. Recorded on every commit: the "author" half of the
    /// site-plus-author seam. Automerge's actor id is the "site" half.
    public let authorId: UUID

    /// The last version of each node written to the document, to diff against.
    private var writtenNodes: [UUID: Node] = [:]
    private var nextOrder: UInt64 = 0

    public struct Corrupt: Error, Equatable {
        public let reason: String
    }

    /// Start a brand-new canvas.
    ///
    /// Only the device that *creates* a canvas may call this. A device receiving an
    /// existing canvas must load or sync it instead: if two devices each create the
    /// top-level maps, merging keeps one set and silently hides the other's content.
    public init(
        newCanvasBy authorId: UUID,
        authorName: String,
        id: UUID = UUID(),
        title: String = "Untitled"
    ) throws {
        self.doc = Document()
        self.authorId = authorId
        try doc.put(obj: .ROOT, key: "format", value: .Int(Self.formatVersion))
        try doc.put(obj: .ROOT, key: "id", value: .String(id.uuidString))
        try doc.put(obj: .ROOT, key: "title", value: .String(title))
        for key in ["members", "strokes", "nodes", "connections"] {
            _ = try doc.putObject(obj: .ROOT, key: key, ty: .Map)
        }
        try doc.put(obj: map("members"), key: authorId.uuidString, value: .String(authorName))
        commit("create canvas")
    }

    /// Open a saved canvas.
    ///
    /// - Parameters:
    ///   - data: a full save, optionally followed by appended change chunks.
    public init(data: Data, authorId: UUID, authorName: String) throws {
        self.doc = try Document(data)
        self.authorId = authorId
        guard case .Scalar(.Int(let format))? = try doc.get(obj: .ROOT, key: "format") else {
            throw Corrupt(reason: "not a Spiderbrain canvas")
        }
        guard format <= Self.formatVersion else {
            throw Corrupt(reason: "saved by a newer version of Spiderbrain (format \(format))")
        }
        if format < 2 {
            // Version 1 canvases predate the library and were never shared, so
            // giving one an id here can't conflict with another device's copy.
            try doc.put(obj: .ROOT, key: "id", value: .String(UUID().uuidString))
            try doc.put(obj: .ROOT, key: "title", value: .String("My Canvas"))
            try doc.put(obj: .ROOT, key: "format", value: .Int(Self.formatVersion))
            commit("upgrade to format 2")
        }
        guard (try? canvasId) != nil else { throw Corrupt(reason: "canvas has no id") }
        // Join the members list if this author is new to the canvas.
        let members = try map("members")
        if try doc.get(obj: members, key: authorId.uuidString) == nil {
            try doc.put(obj: members, key: authorId.uuidString, value: .String(authorName))
            commit("join canvas")
        }
    }

    // MARK: - Identity

    /// The canvas's permanent id, the same on every device that has a copy.
    public var canvasId: UUID {
        get throws {
            guard case .Scalar(.String(let raw))? = try doc.get(obj: .ROOT, key: "id"),
                  let id = UUID(uuidString: raw) else { throw Corrupt(reason: "canvas has no id") }
            return id
        }
    }

    public var title: String {
        get throws {
            if case .Scalar(.String(let title))? = try doc.get(obj: .ROOT, key: "title") { return title }
            return "Untitled"
        }
    }

    /// Rename the canvas. Does not commit; call `commit` after.
    public func setTitle(_ title: String) throws {
        try doc.put(obj: .ROOT, key: "title", value: .String(title))
    }

    // MARK: - Reading

    public struct Snapshot: Equatable {
        public var strokes: [Stroke]
        public var nodes: [Node]
        public var connections: [Connection]
    }

    /// Everything in the document, in drawing order, ready to hand to the canvas.
    ///
    /// Also primes the diff cache and the order counter, so call it once after
    /// opening, before recording.
    public func snapshot() throws -> Snapshot {
        var strokes: [(UInt64, Stroke)] = []
        for (_, value) in try doc.mapEntries(obj: map("strokes")) {
            guard case .Scalar(.Bytes(let data)) = value else { continue }
            let (stroke, order) = try StrokeCodec.decode(data)
            strokes.append((order, stroke))
        }

        var nodes: [(UInt64, Node)] = []
        for (key, value) in try doc.mapEntries(obj: map("nodes")) {
            guard case .Object(let obj, _) = value, let id = UUID(uuidString: key) else { continue }
            nodes.append(try readNode(id: id, obj: obj))
        }

        var connections: [Connection] = []
        for (key, value) in try doc.mapEntries(obj: map("connections")) {
            guard case .Object(let obj, _) = value,
                  let id = UUID(uuidString: key),
                  case .Scalar(.String(let from))? = try doc.get(obj: obj, key: "from"),
                  case .Scalar(.String(let to))? = try doc.get(obj: obj, key: "to"),
                  let fromId = UUID(uuidString: from),
                  let toId = UUID(uuidString: to)
            else { continue }
            connections.append(Connection(id: id, from: fromId, to: toId))
        }
        connections.sort { $0.id.uuidString < $1.id.uuidString }

        let byOrder = { (a: (UInt64, UUID), b: (UInt64, UUID)) in
            a.0 != b.0 ? a.0 < b.0 : a.1.uuidString < b.1.uuidString
        }
        strokes.sort { byOrder(($0.0, $0.1.id), ($1.0, $1.1.id)) }
        nodes.sort { byOrder(($0.0, $0.1.id), ($1.0, $1.1.id)) }

        writtenNodes = Dictionary(uniqueKeysWithValues: nodes.map { ($0.1.id, $0.1) })
        nextOrder = max(strokes.map(\.0).max() ?? 0, nodes.map(\.0).max() ?? 0) + 1

        return Snapshot(strokes: strokes.map(\.1), nodes: nodes.map(\.1), connections: connections)
    }

    public var members: [UUID: String] {
        get throws {
            var result: [UUID: String] = [:]
            for (key, value) in try doc.mapEntries(obj: map("members")) {
                if let id = UUID(uuidString: key), case .Scalar(.String(let name)) = value {
                    result[id] = name
                }
            }
            return result
        }
    }

    // MARK: - Recording

    /// Write what the executor changed. Does not commit; call `commit` after.
    public func record(_ effects: [CanvasEffect]) throws {
        for effect in effects {
            switch effect {
            case .strokeAdded(let stroke):
                try doc.put(
                    obj: map("strokes"),
                    key: stroke.id.uuidString,
                    value: .Bytes(StrokeCodec.encode(stroke, order: takeOrder()))
                )

            case .strokesRemoved(let ids):
                let strokes = try map("strokes")
                for id in ids { try doc.delete(obj: strokes, key: id.uuidString) }

            case .nodeCreated(let node):
                try writeNewNode(node)

            case .nodeUpdated(let node):
                try updateNode(node)

            case .nodesRemoved(let ids):
                let nodes = try map("nodes")
                for id in ids {
                    try doc.delete(obj: nodes, key: id.uuidString)
                    writtenNodes[id] = nil
                }

            case .connectionAdded(let connection):
                let obj = try doc.putObject(
                    obj: map("connections"), key: connection.id.uuidString, ty: .Map
                )
                try doc.put(obj: obj, key: "from", value: .String(connection.from.uuidString))
                try doc.put(obj: obj, key: "to", value: .String(connection.to.uuidString))

            case .connectionsRemoved(let ids):
                let connections = try map("connections")
                for id in ids { try doc.delete(obj: connections, key: id.uuidString) }

            case .canvasCleared:
                // Delete entries rather than replacing the maps: a replaced map is a
                // new object, and a peer's concurrent additions to the old one would
                // vanish on merge instead of surviving the clear.
                for key in ["strokes", "nodes", "connections"] {
                    let obj = try map(key)
                    for entry in doc.keys(obj: obj) { try doc.delete(obj: obj, key: entry) }
                }
                writtenNodes.removeAll()
            }
        }
    }

    /// Close the current batch of changes as one commit, attributed to the author.
    public func commit(_ message: String? = nil) {
        let author = "author=\(authorId.uuidString)"
        doc.commitWith(message: message.map { "\($0); \(author)" } ?? author)
    }

    // MARK: - Nodes

    private func writeNewNode(_ node: Node) throws {
        let obj = try doc.putObject(obj: map("nodes"), key: node.id.uuidString, ty: .Map)
        try doc.put(obj: obj, key: "order", value: .Int(Int64(takeOrder())))
        try writeFrame(node.bounds, into: obj)
        try doc.put(obj: obj, key: "style", value: .Bytes(JSONEncoder().encode(node.style)))
        let strokes = try doc.putObject(obj: obj, key: "strokes", ty: .Map)
        for (index, stroke) in node.strokes.enumerated() {
            try doc.put(obj: strokes, key: stroke.id.uuidString,
                        value: .Bytes(StrokeCodec.encode(stroke, order: UInt64(index))))
        }
        try writeBoundary(node.boundaryStroke, into: obj)
        try writeRecognized(node.recognizedText, into: obj)
        let text = try doc.putObject(obj: obj, key: "text", ty: .Text)
        if let value = node.text, !value.isEmpty { try doc.updateText(obj: text, value: value) }
        writtenNodes[node.id] = node
    }

    /// Write only what changed since the node was last written.
    ///
    /// Field by field rather than replacing the node, so a peer's concurrent edit
    /// to a different field (text on one device, a move on the other) survives.
    private func updateNode(_ node: Node) throws {
        guard let previous = writtenNodes[node.id],
              case .Object(let obj, _)? = try doc.get(obj: map("nodes"), key: node.id.uuidString)
        else {
            // Never written, or deleted underneath us: write it whole.
            try writeNewNode(node)
            return
        }

        if node.bounds != previous.bounds { try writeFrame(node.bounds, into: obj) }
        if node.style != previous.style {
            try doc.put(obj: obj, key: "style", value: .Bytes(JSONEncoder().encode(node.style)))
        }
        if node.strokes != previous.strokes {
            try writeStrokeChanges(from: previous.strokes, to: node.strokes, in: obj)
        }
        if node.boundaryStroke != previous.boundaryStroke {
            try writeBoundary(node.boundaryStroke, into: obj)
        }
        if node.recognizedText != previous.recognizedText {
            try writeRecognized(node.recognizedText, into: obj)
        }
        if node.text != previous.text, case .Object(let text, _)? = try doc.get(obj: obj, key: "text") {
            // updateText diffs, so it becomes the minimal insertions and deletions.
            try doc.updateText(obj: text, value: node.text ?? "")
        }
        writtenNodes[node.id] = node
    }

    private func writeStrokeChanges(from old: [Stroke], to new: [Stroke], in nodeObj: ObjId) throws {
        guard case .Object(let strokes, _)? = try doc.get(obj: nodeObj, key: "strokes") else {
            throw Corrupt(reason: "node without a strokes map")
        }
        let oldById = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newIds = Set(new.map(\.id))
        for stroke in old where !newIds.contains(stroke.id) {
            try doc.delete(obj: strokes, key: stroke.id.uuidString)
        }
        for (index, stroke) in new.enumerated() where oldById[stroke.id] != stroke {
            try doc.put(obj: strokes, key: stroke.id.uuidString,
                        value: .Bytes(StrokeCodec.encode(stroke, order: UInt64(index))))
        }
    }

    private func readNode(id: UUID, obj: ObjId) throws -> (UInt64, Node) {
        var order: UInt64 = 0
        if case .Scalar(.Int(let value))? = try doc.get(obj: obj, key: "order") {
            order = UInt64(max(0, value))
        }

        var strokes: [(UInt64, Stroke)] = []
        if case .Object(let map, _)? = try doc.get(obj: obj, key: "strokes") {
            for (_, value) in try doc.mapEntries(obj: map) {
                if case .Scalar(.Bytes(let data)) = value {
                    let (stroke, index) = try StrokeCodec.decode(data)
                    strokes.append((index, stroke))
                }
            }
        }
        strokes.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.id.uuidString < $1.1.id.uuidString }

        var style = NodeStyle.default
        if let data = try bytes(obj, "style") { style = try JSONDecoder().decode(NodeStyle.self, from: data) }

        var node = Node(id: id, strokes: strokes.map(\.1), bounds: try readFrame(obj), style: style)
        if let data = try bytes(obj, "boundary") { node.boundaryStroke = try StrokeCodec.decode(data).stroke }
        if let data = try bytes(obj, "recognized") {
            node.recognizedText = try JSONDecoder().decode(RecognizedText.self, from: data)
        }
        if case .Object(let text, _)? = try doc.get(obj: obj, key: "text") {
            let value = try doc.text(obj: text)
            node.text = value.isEmpty ? nil : value
        }
        return (order, node)
    }

    // MARK: - Fields

    private func writeFrame(_ frame: Rect, into obj: ObjId) throws {
        try doc.put(obj: obj, key: "x", value: .F64(frame.x))
        try doc.put(obj: obj, key: "y", value: .F64(frame.y))
        try doc.put(obj: obj, key: "w", value: .F64(frame.width))
        try doc.put(obj: obj, key: "h", value: .F64(frame.height))
    }

    private func readFrame(_ obj: ObjId) throws -> Rect {
        func value(_ key: String) throws -> Double {
            if case .Scalar(.F64(let v))? = try doc.get(obj: obj, key: key) { return v }
            throw Corrupt(reason: "node missing \(key)")
        }
        return Rect(x: try value("x"), y: try value("y"), width: try value("w"), height: try value("h"))
    }

    private func writeBoundary(_ stroke: Stroke?, into obj: ObjId) throws {
        if let stroke {
            try doc.put(obj: obj, key: "boundary", value: .Bytes(StrokeCodec.encode(stroke, order: 0)))
        } else if try doc.get(obj: obj, key: "boundary") != nil {
            try doc.delete(obj: obj, key: "boundary")
        }
    }

    private func writeRecognized(_ recognized: RecognizedText?, into obj: ObjId) throws {
        if let recognized {
            try doc.put(obj: obj, key: "recognized", value: .Bytes(JSONEncoder().encode(recognized)))
        } else if try doc.get(obj: obj, key: "recognized") != nil {
            try doc.delete(obj: obj, key: "recognized")
        }
    }

    private func bytes(_ obj: ObjId, _ key: String) throws -> Data? {
        if case .Scalar(.Bytes(let data))? = try doc.get(obj: obj, key: key) { return data }
        return nil
    }

    private func map(_ key: String) throws -> ObjId {
        guard case .Object(let id, .Map)? = try doc.get(obj: .ROOT, key: key) else {
            throw Corrupt(reason: "missing \(key)")
        }
        return id
    }

    private func takeOrder() -> UInt64 {
        defer { nextOrder += 1 }
        return nextOrder
    }
}
