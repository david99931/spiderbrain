import XCTest
@testable import InkCore
@testable import InkPersistence

/// Linking without a network: two devices' canvases exchanging sync messages
/// directly, as the Bonjour link does over a connection.
final class CanvasSyncTests: XCTestCase {

    private var root: URL!
    private let host = AuthorIdentity(id: UUID(), name: "Host")
    private let guest = AuthorIdentity(id: UUID(), name: "Guest")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CanvasSyncTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    /// One side of a link: how it makes and takes sync messages.
    private struct Side {
        let make: (PeerSyncState) -> Data?
        let take: (Data, PeerSyncState) throws -> Void
    }

    private func side(_ store: CanvasStore) -> Side {
        Side(make: { store.syncMessage(for: $0) }, take: { _ = try store.receiveSyncMessage($0, from: $1) })
    }

    private func side(_ joining: JoiningCanvas) -> Side {
        Side(make: { joining.syncMessage(for: $0) }, take: { try joining.receiveSyncMessage($0, from: $1) })
    }

    /// Exchange messages until neither side has anything to send.
    private func sync(_ a: Side, _ b: Side, file: StaticString = #filePath, line: UInt = #line) throws {
        let aKnowsOfB = PeerSyncState(), bKnowsOfA = PeerSyncState()
        for _ in 0..<20 {
            let fromA = a.make(aKnowsOfB)
            if let fromA { try b.take(fromA, bKnowsOfA) }
            let fromB = b.make(bKnowsOfA)
            if let fromB { try a.take(fromB, aKnowsOfB) }
            if fromA == nil && fromB == nil { return }
        }
        XCTFail("sync didn't settle", file: file, line: line)
    }

    /// A canvas with a store attached, as the view runs it.
    private func editor(_ store: CanvasStore) throws -> CanvasController {
        let saved = try store.load()
        let canvas = CanvasController()
        canvas.load(strokes: saved.strokes, nodes: saved.nodes, connections: saved.connections)
        canvas.onEffects = { store.record($0) }
        return canvas
    }

    /// A closed loop, which the canvas turns into a node.
    private func loop(at x: Double) -> Stroke {
        let points = (0...32).map { i -> InkPoint in
            let angle = Double(i) / 32 * 2 * .pi
            return InkPoint(position: Vec2(x + 100 * cos(angle), 500 + 100 * sin(angle)), force: 0.5)
        }
        return Stroke(points: points, style: .pen)
    }

    /// Draw a loop and turn it into a node.
    private func addNode(_ canvas: CanvasController, at x: Double) {
        let stroke = loop(at: x)
        _ = canvas.addStroke(stroke)
        _ = canvas.convertStrokeToNode(strokeId: stroke.id)
    }

    private func store(_ name: String, _ identity: AuthorIdentity) throws -> CanvasStore {
        try CanvasStore(directory: root.appendingPathComponent(name), identity: identity)
    }

    // MARK: - Joining

    func testJoiningBringsTheWholeCanvasAcross() throws {
        let hostLibrary = try CanvasLibrary(root: root.appendingPathComponent("host"), identity: host)
        let shared = try hostLibrary.createCanvas(title: "Trip plan")
        let hostStore = try hostLibrary.open(shared.id)
        let hostCanvas = try editor(hostStore)
        _ = hostCanvas.addStroke(makeStroke(seed: 1, points: 20))
        addNode(hostCanvas, at: 2000)
        XCTAssertEqual(hostCanvas.nodes.count, 1)

        let joining = JoiningCanvas(canvasId: shared.id)
        XCTAssertFalse(joining.isReady)
        try sync(side(hostStore), side(joining))
        XCTAssertTrue(joining.isReady)
        XCTAssertEqual(joining.title, "Trip plan")

        let guestLibrary = try CanvasLibrary(root: root.appendingPathComponent("guest"), identity: guest)
        let added = try guestLibrary.addJoined(joining)
        XCTAssertEqual(added.id, shared.id, "same canvas, same id")
        XCTAssertEqual(added.title, "Trip plan")
        XCTAssertTrue(added.isShared)

        let guestStore = try guestLibrary.open(added.id)
        XCTAssertEqual(try guestStore.load(), try hostStore.currentSnapshot())
        XCTAssertEqual(try guestStore.document.members[guest.id], "Guest", "the guest joined the members list")
    }

    func testACanvasThatHasntArrivedCantBeAdded() throws {
        let library = try CanvasLibrary(root: root, identity: guest)
        XCTAssertThrowsError(try library.addJoined(JoiningCanvas(canvasId: UUID()))) {
            XCTAssertEqual($0 as? LibraryError, .canvasNotReceived)
        }
        XCTAssertTrue(library.canvases.isEmpty)
    }

    func testJoiningACanvasYouAlreadyHaveKeepsYourCopy() throws {
        let hostLibrary = try CanvasLibrary(root: root.appendingPathComponent("host"), identity: host)
        let shared = try hostLibrary.createCanvas(title: "Shared")
        let hostStore = try hostLibrary.open(shared.id)

        let guestLibrary = try CanvasLibrary(root: root.appendingPathComponent("guest"), identity: guest)
        let first = JoiningCanvas(canvasId: shared.id)
        try sync(side(hostStore), side(first))
        try guestLibrary.addJoined(first)
        try guestLibrary.move(canvas: shared.id, to: guestLibrary.createFolder(named: "Mine").id)

        let again = JoiningCanvas(canvasId: shared.id)
        try sync(side(hostStore), side(again))
        let entry = try guestLibrary.addJoined(again)
        XCTAssertEqual(guestLibrary.canvases.count, 1)
        XCTAssertNotNil(entry.folderId, "kept where the guest filed it")
    }

    func testJoiningTheWrongCanvasNeverBecomesReady() throws {
        let hostStore = try store("host", host)
        _ = try hostStore.load()
        let joining = JoiningCanvas(canvasId: UUID())   // not the host's canvas
        try sync(side(hostStore), side(joining))
        XCTAssertFalse(joining.isReady)
    }

    // MARK: - Editing apart, then together

    func testEditsMadeApartMergeWhenLinked() throws {
        let hostStore = try store("host", host)
        let hostCanvas = try editor(hostStore)
        addNode(hostCanvas, at: 2000)
        let nodeId = try XCTUnwrap(hostCanvas.nodes.first?.id)

        // The guest joins and takes a copy.
        let joining = JoiningCanvas(canvasId: try hostStore.document.canvasId)
        try sync(side(hostStore), side(joining))
        let guestLibrary = try CanvasLibrary(root: root.appendingPathComponent("guest"), identity: guest)
        let guestStore = try guestLibrary.open(guestLibrary.addJoined(joining).id)
        let guestCanvas = try editor(guestStore)

        // Apart: each draws, and they edit the same node in different ways.
        _ = hostCanvas.addStroke(makeStroke(seed: 2, points: 10))
        _ = hostCanvas.setText("Hello", onNodeId: nodeId, fittingBounds: hostCanvas.nodes[0].bounds)
        _ = guestCanvas.addStroke(makeStroke(seed: 3, points: 10))
        _ = guestCanvas.moveNode(id: nodeId, by: Vec2(100, 0))
        hostStore.flush(); guestStore.flush()

        // Together again.
        try sync(side(hostStore), side(guestStore))
        let onHost = try hostStore.currentSnapshot()
        let onGuest = try guestStore.currentSnapshot()
        XCTAssertEqual(onHost, onGuest, "both devices end up with the same canvas")
        XCTAssertEqual(onHost.strokes.count, 2, "both new strokes kept")
        XCTAssertEqual(hostCanvas.nodes.count, 1)
        let node = try XCTUnwrap(onHost.nodes.first { $0.id == nodeId })
        XCTAssertEqual(node.text, "Hello", "host's text kept")
        XCTAssertEqual(node.bounds.x, hostCanvas.nodes[0].bounds.x + 100, accuracy: 0.001, "guest's move kept")
    }

    func testMergedChangesAreSaved() throws {
        let hostStore = try store("host", host)
        let hostCanvas = try editor(hostStore)
        let joining = JoiningCanvas(canvasId: try hostStore.document.canvasId)
        try sync(side(hostStore), side(joining))
        let guestLibrary = try CanvasLibrary(root: root.appendingPathComponent("guest"), identity: guest)
        let id = try guestLibrary.addJoined(joining).id
        let guestStore = try guestLibrary.open(id)
        _ = try guestStore.load()

        _ = hostCanvas.addStroke(makeStroke(seed: 7, points: 15))
        try sync(side(hostStore), side(guestStore))
        guestStore.waitForWrites()

        // Reopen the guest's copy from disk, without compacting first.
        let reopened = try CanvasStore(directory: root.appendingPathComponent("guest/Canvases/\(id.uuidString)"),
                                       identity: guest)
        XCTAssertEqual(try reopened.load().strokes.count, 1, "the host's stroke reached the guest's disk")
    }

    func testReceivingNothingNewIsNotAChange() throws {
        let a = try store("a", host)
        _ = try a.load()
        let joining = JoiningCanvas(canvasId: try a.document.canvasId)
        try sync(side(a), side(joining))
        let library = try CanvasLibrary(root: root.appendingPathComponent("b"), identity: guest)
        let b = try library.open(library.addJoined(joining).id)
        _ = try b.load()

        try sync(side(a), side(b))     // b's "joined" commit goes over
        let written = b.changesWritten

        // In sync already: a fresh exchange changes nothing on b.
        let aKnowsOfB = PeerSyncState(), bKnowsOfA = PeerSyncState()
        var changed = false
        for _ in 0..<5 {
            if let m = a.syncMessage(for: aKnowsOfB) { changed = try b.receiveSyncMessage(m, from: bKnowsOfA) || changed }
            if let m = b.syncMessage(for: bKnowsOfA) { _ = try a.receiveSyncMessage(m, from: aKnowsOfB) }
        }
        XCTAssertFalse(changed)
        XCTAssertEqual(b.changesWritten, written)
    }

    func testLocalChangesAreAnnounced() throws {
        let store = try store("a", host)
        let canvas = try editor(store)
        var announced = 0
        store.onLocalChange = { announced += 1 }

        _ = canvas.addStroke(makeStroke(seed: 1, points: 5))
        XCTAssertEqual(announced, 1)

        // Moves are held briefly, and announced when written.
        addNode(canvas, at: 2000)
        XCTAssertEqual(canvas.nodes.count, 1)
        let before = announced
        _ = canvas.moveNode(id: canvas.nodes[0].id, by: Vec2(5, 5))
        XCTAssertEqual(announced, before, "held")
        store.flush()
        XCTAssertEqual(announced, before + 1)
    }
}
