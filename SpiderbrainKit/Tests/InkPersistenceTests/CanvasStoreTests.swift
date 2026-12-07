import XCTest
import Automerge
@testable import InkCore
@testable import InkPersistence

final class StrokeCodecTests: XCTestCase {

    func testRoundTripKeepsEverythingThatMatters() throws {
        let stroke = makeStroke(seed: 3, points: 50)
        let (decoded, order) = try StrokeCodec.decode(StrokeCodec.encode(stroke, order: 42))
        XCTAssertEqual(order, 42)
        XCTAssertEqual(decoded.id, stroke.id)
        XCTAssertEqual(decoded.style, stroke.style)
        XCTAssertEqual(decoded.points.map(\.position), stroke.points.map(\.position), "positions exact")
        XCTAssertEqual(decoded.points.map(\.timestamp), stroke.points.map(\.timestamp))
        for (a, b) in zip(decoded.points, stroke.points) {
            XCTAssertEqual(a.force, b.force, accuracy: 1e-6)
            XCTAssertEqual(a.altitude, b.altitude, accuracy: 1e-6)
        }
    }

    func testTruncatedDataIsRejectedNotCrashed() {
        let data = StrokeCodec.encode(makeStroke(seed: 1, points: 10), order: 0)
        XCTAssertThrowsError(try StrokeCodec.decode(data.prefix(data.count - 5)))
        XCTAssertThrowsError(try StrokeCodec.decode(Data()))
    }
}

final class CanvasStoreTests: XCTestCase {

    private var directory: URL!
    private let me = AuthorIdentity(id: UUID(), name: "Tester")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CanvasStoreTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A store wired to a canvas the way the app wires them.
    private func open() throws -> (CanvasStore, CanvasController) {
        let store = try CanvasStore(directory: directory, identity: me)
        store.coalescingDelay = 0.05
        let snapshot = try store.load()
        let canvas = CanvasController()
        canvas.load(strokes: snapshot.strokes, nodes: snapshot.nodes, connections: snapshot.connections)
        canvas.onEffects = { store.record($0) }
        return (store, canvas)
    }

    private func reopen(after store: CanvasStore) throws -> CanvasController {
        store.flush()
        store.waitForWrites()
        return try open().1
    }

    // MARK: - Basics

    func testNewCanvasStartsEmptyAndWritesAFile() throws {
        let (store, canvas) = try open()
        store.waitForWrites()
        XCTAssertTrue(canvas.strokes.isEmpty && canvas.nodes.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("canvas.automerge").path))
    }

    func testStrokesSurviveReopeningInDrawingOrder() throws {
        let (store, canvas) = try open()
        let strokes = (0..<5).map { makeStroke(seed: $0, points: 20) }
        for s in strokes { _ = canvas.addStroke(s) }
        _ = canvas.undoLastStroke()

        let reopened = try reopen(after: store)
        XCTAssertEqual(reopened.strokes.map(\.id), strokes.prefix(4).map(\.id))
        XCTAssertEqual(reopened.strokes.first?.points.map(\.position), strokes[0].points.map(\.position))
    }

    func testNodesTextAndConnectionsSurviveReopening() throws {
        let (store, canvas) = try open()
        let boundary = makeStroke(seed: 1, points: 30)
        let a = Node(strokes: [makeStroke(seed: 2, points: 10)],
                     bounds: Rect(x: 0, y: 0, width: 100, height: 80), boundaryStroke: boundary)
        let b = Node(strokes: [], bounds: Rect(x: 300, y: 0, width: 100, height: 80))
        _ = canvasExecute(canvas, .createNode(a, consumingStrokes: []))
        _ = canvasExecute(canvas, .createNode(b, consumingStrokes: []))
        _ = canvas.connect(from: a.id, to: b.id)
        _ = canvas.setText("Plan the trip", onNodeId: a.id)
        _ = canvas.addReply("Start with flights", answering: a.id, size: Vec2(120, 60))
        _ = canvas.applyRecognizedText(
            RecognizedText(text: "plan", confidence: 0.8, source: .vision(confidence: 0.8)), toNodeId: a.id)

        let reopened = try reopen(after: store)
        let ra = try XCTUnwrap(reopened.node(withId: a.id))
        XCTAssertEqual(ra.text, "Plan the trip")
        XCTAssertEqual(ra.bounds, a.bounds)
        XCTAssertEqual(ra.strokes.map(\.id), a.strokes.map(\.id))
        XCTAssertEqual(ra.boundaryStroke?.id, boundary.id)
        XCTAssertEqual(ra.recognizedText?.text, "plan")
        XCTAssertEqual(reopened.nodes.count, 3, "two nodes and the reply")
        XCTAssertEqual(reopened.connections.count, 2, "a→b and a→reply")
        XCTAssertEqual(reopened.nodes.map(\.id), canvas.nodes.map(\.id), "node order kept")
        XCTAssertEqual(Set(reopened.connections.map(\.id)), Set(canvas.connections.map(\.id)))
    }

    func testMovingANodeIsSavedOnceItSettles() throws {
        let (store, canvas) = try open()
        let node = Node(strokes: [makeStroke(seed: 5, points: 10)],
                        bounds: Rect(x: 0, y: 0, width: 50, height: 50))
        _ = canvasExecute(canvas, .createNode(node, consumingStrokes: []))
        store.waitForWrites()
        let changesBefore = store.document.doc.getHistory().count

        // Sixty frames of dragging.
        for _ in 0..<60 { _ = canvas.moveNode(id: node.id, by: Vec2(1, 0)) }
        let settled = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { settled.fulfill() }
        wait(for: [settled], timeout: 2)

        XCTAssertEqual(store.document.doc.getHistory().count, changesBefore + 1, "one change for the drag")
        let reopened = try reopen(after: store)
        XCTAssertEqual(reopened.node(withId: node.id)?.bounds.x, 60)
        XCTAssertEqual(reopened.node(withId: node.id)?.strokes.first?.points.first?.position,
                       canvas.node(withId: node.id)?.strokes.first?.points.first?.position)
    }

    func testDeleteRightAfterAMoveStaysDeleted() throws {
        let (store, canvas) = try open()
        let node = Node(strokes: [], bounds: Rect(x: 0, y: 0, width: 50, height: 50))
        _ = canvasExecute(canvas, .createNode(node, consumingStrokes: []))
        _ = canvas.moveNode(id: node.id, by: Vec2(5, 5))   // held for coalescing
        _ = canvas.deleteNode(id: node.id)                 // must flush the move first

        let reopened = try reopen(after: store)
        XCTAssertNil(reopened.node(withId: node.id))
    }

    func testClearSurvivesReopening() throws {
        let (store, canvas) = try open()
        _ = canvas.addStroke(makeStroke(seed: 1, points: 5))
        _ = canvasExecute(canvas, .createNode(
            Node(strokes: [], bounds: Rect(x: 0, y: 0, width: 5, height: 5)), consumingStrokes: []))
        _ = canvas.clear()

        let reopened = try reopen(after: store)
        XCTAssertTrue(reopened.strokes.isEmpty && reopened.nodes.isEmpty && reopened.connections.isEmpty)
    }

    func testCompactingKeepsEverythingAndEmptiesTheLog() throws {
        let (store, canvas) = try open()
        for i in 0..<20 { _ = canvas.addStroke(makeStroke(seed: i, points: 20)) }
        store.waitForWrites()
        let log = directory.appendingPathComponent("changes.log")
        XCTAssertGreaterThan(try Data(contentsOf: log).count, 0)

        try store.compact()
        XCTAssertEqual(try Data(contentsOf: log).count, 0)
        _ = canvas.addStroke(makeStroke(seed: 99, points: 20))   // logged after the save

        let reopened = try reopen(after: store)
        XCTAssertEqual(reopened.strokes.count, 21)
    }

    func testAuthorIsRecordedAsAMember() throws {
        let (store, _) = try open()
        XCTAssertEqual(try store.document.members[me.id], "Tester")
    }

    func testRejectsAFileThatIsNotACanvas() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let other = Document()
        try other.put(obj: .ROOT, key: "hello", value: .String("world"))
        try other.save().write(to: directory.appendingPathComponent("canvas.automerge"))
        XCTAssertThrowsError(try CanvasStore(directory: directory, identity: me))
    }

    // MARK: - Two devices (the reason for Automerge)

    func testOfflineEditsOnTwoDevicesMerge() throws {
        let (store, canvas) = try open()
        let node = Node(strokes: [], bounds: Rect(x: 0, y: 0, width: 100, height: 100), text: "plan the trip")
        _ = canvasExecute(canvas, .createNode(node, consumingStrokes: []))
        store.flush()

        // A second device receives a copy, then both edit while apart.
        let mac = try CanvasDocument(data: store.document.doc.save(), authorId: UUID(), authorName: "Mac")
        _ = try mac.snapshot()

        _ = canvas.setText("Q1: plan the trip", onNodeId: node.id)          // iPad: text
        _ = canvas.addStroke(makeStroke(seed: 7, points: 10))
        store.flush()

        var macNode = node
        macNode.bounds.x = 200                                                // Mac: moves it
        try mac.record([.nodeUpdated(macNode), .strokeAdded(makeStroke(seed: 8, points: 10))])
        mac.commit()

        try store.document.doc.merge(other: mac.doc)
        try mac.doc.merge(other: store.document.doc)
        let a = try store.document.snapshot(), b = try mac.snapshot()

        XCTAssertEqual(a, b, "both converge")
        XCTAssertEqual(a.nodes.first?.text, "Q1: plan the trip", "iPad's text kept")
        XCTAssertEqual(a.nodes.first?.bounds.x, 200, "Mac's move kept")
        XCTAssertEqual(a.strokes.count, 2, "strokes from both kept")
        XCTAssertEqual(try store.document.members.count, 2)
    }

    // MARK: - Helpers

    /// Run a command through the controller's executor, effects and all.
    private func canvasExecute(_ canvas: CanvasController, _ command: CanvasCommand) -> [CanvasEffect] {
        canvas.execute(command)
    }
}

func makeStroke(seed: Int, points: Int) -> Stroke {
    var x = Double(seed) * 40, y = 0.0
    let pts = (0..<points).map { i -> InkPoint in
        x += cos(Double(i + seed) * 0.3) * 2
        y += sin(Double(i * 2 + seed) * 0.2) * 2
        return InkPoint(position: Vec2(x, y), force: 0.4 + 0.01 * Double(i % 30),
                        altitude: 1.2, azimuth: 0.3, timestamp: Double(i) / 240)
    }
    return Stroke(points: pts, style: .pen)
}
