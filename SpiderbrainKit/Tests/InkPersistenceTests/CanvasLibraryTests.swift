import XCTest
import Automerge
@testable import InkCore
@testable import InkPersistence

final class CanvasLibraryTests: XCTestCase {

    private var root: URL!
    private let me = AuthorIdentity(id: UUID(), name: "Tester")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CanvasLibraryTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func library() throws -> CanvasLibrary {
        try CanvasLibrary(root: root, identity: me)
    }

    /// Open a canvas, draw a stroke, close it.
    private func draw(in library: CanvasLibrary, canvas id: UUID, seed: Int) throws {
        let store = try library.open(id)
        let snapshot = try store.load()
        let canvas = CanvasController()
        canvas.load(strokes: snapshot.strokes, nodes: snapshot.nodes, connections: snapshot.connections)
        canvas.onEffects = { store.record($0) }
        _ = canvas.addStroke(makeStroke(seed: seed, points: 10))
        library.close(id)
    }

    private func strokeCount(in library: CanvasLibrary, canvas id: UUID) throws -> Int {
        let store = try library.open(id)
        defer { library.close(id) }
        return try store.load().strokes.count
    }

    // MARK: - Canvases

    func testStartsEmpty() throws {
        let lib = try library()
        XCTAssertTrue(lib.canvases.isEmpty && lib.folders.isEmpty)
    }

    func testCanvasesAreSeparateAndSurviveReopening() throws {
        let lib = try library()
        let trip = try lib.createCanvas(title: "Trip")
        let work = try lib.createCanvas(title: "Work")
        try draw(in: lib, canvas: trip.id, seed: 1)
        try draw(in: lib, canvas: trip.id, seed: 2)
        try draw(in: lib, canvas: work.id, seed: 3)

        let reopened = try library()
        XCTAssertEqual(Set(reopened.canvases.map(\.title)), ["Trip", "Work"])
        XCTAssertEqual(try strokeCount(in: reopened, canvas: trip.id), 2)
        XCTAssertEqual(try strokeCount(in: reopened, canvas: work.id), 1)
    }

    func testTitleLivesInsideTheCanvas() throws {
        let lib = try library()
        let canvas = try lib.createCanvas(title: "Draft")
        try lib.rename(canvas: canvas.id, to: "  Final plan  ")

        XCTAssertEqual(lib.canvas(withId: canvas.id)?.title, "Final plan", "trimmed")
        let store = try lib.open(canvas.id)
        XCTAssertEqual(try store.document.title, "Final plan", "shared with anyone who has the canvas")
        XCTAssertEqual(try store.document.canvasId, canvas.id)
        lib.close(canvas.id)
    }

    func testRenamingAnOpenCanvasGoesThroughItsStore() throws {
        let lib = try library()
        let canvas = try lib.createCanvas(title: "A")
        _ = try lib.open(canvas.id)
        try lib.rename(canvas: canvas.id, to: "B")
        lib.close(canvas.id)
        XCTAssertEqual(try library().canvas(withId: canvas.id)?.title, "B")
    }

    func testEmptyNamesAreRejected() throws {
        let lib = try library()
        XCTAssertThrowsError(try lib.createCanvas(title: "   ")) { XCTAssertEqual($0 as? LibraryError, .emptyName) }
        XCTAssertThrowsError(try lib.createFolder(named: "")) { XCTAssertEqual($0 as? LibraryError, .emptyName) }
    }

    func testDeleteRemovesTheCanvasFromDisk() throws {
        let lib = try library()
        let canvas = try lib.createCanvas(title: "Gone")
        try lib.delete(canvas: canvas.id)
        XCTAssertNil(lib.canvas(withId: canvas.id))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("Canvases/\(canvas.id.uuidString)").path))
        XCTAssertTrue(try library().canvases.isEmpty)
    }

    func testModifiedOnlyMovesWhenSomethingChanged() throws {
        let lib = try library()
        let canvas = try lib.createCanvas(title: "C")
        let created = try XCTUnwrap(lib.canvas(withId: canvas.id)).modified

        _ = try lib.open(canvas.id)
        lib.close(canvas.id)
        XCTAssertEqual(lib.canvas(withId: canvas.id)?.modified, created, "just looking isn't a change")
        XCTAssertNotNil(lib.canvas(withId: canvas.id)?.lastOpened)

        Thread.sleep(forTimeInterval: 0.01)
        try draw(in: lib, canvas: canvas.id, seed: 1)
        XCTAssertGreaterThan(try XCTUnwrap(lib.canvas(withId: canvas.id)).modified, created)
    }

    // MARK: - Folders

    func testFilingCanvasesInFolders() throws {
        let lib = try library()
        let folder = try lib.createFolder(named: "Projects")
        let inside = try lib.createCanvas(title: "Inside", in: folder.id)
        let outside = try lib.createCanvas(title: "Outside")

        XCTAssertEqual(lib.canvases(in: folder.id).map(\.id), [inside.id])
        XCTAssertEqual(lib.canvases(in: nil).map(\.id), [outside.id])

        try lib.move(canvas: outside.id, to: folder.id)
        XCTAssertEqual(lib.canvasCount(inFolder: folder.id), 2)

        let reopened = try library()
        XCTAssertEqual(reopened.folders.map(\.name), ["Projects"])
        XCTAssertEqual(reopened.canvases(in: folder.id).count, 2, "folder placement survives")
    }

    func testDeletingAFolderKeepsItsContents() throws {
        let lib = try library()
        let outer = try lib.createFolder(named: "Outer")
        let inner = try lib.createFolder(named: "Inner", in: outer.id)
        let canvas = try lib.createCanvas(title: "Keep me", in: outer.id)

        try lib.delete(folder: outer.id)
        XCTAssertNotNil(lib.canvas(withId: canvas.id), "canvas not deleted")
        XCTAssertNil(lib.canvas(withId: canvas.id)?.folderId, "moved up a level")
        XCTAssertNil(lib.folder(withId: inner.id)?.parentId, "subfolder moved up too")
    }

    func testAFolderCantGoInsideItself() throws {
        let lib = try library()
        let a = try lib.createFolder(named: "A")
        let b = try lib.createFolder(named: "B", in: a.id)
        XCTAssertThrowsError(try lib.move(folder: a.id, to: b.id)) {
            XCTAssertEqual($0 as? LibraryError, .folderInsideItself)
        }
        XCTAssertThrowsError(try lib.move(folder: a.id, to: a.id))
    }

    func testFoldersSortByName() throws {
        let lib = try library()
        for name in ["beta", "Alpha", "item 10", "item 2"] { try lib.createFolder(named: name) }
        XCTAssertEqual(lib.folders(in: nil).map(\.name), ["Alpha", "beta", "item 2", "item 10"])
    }

    // MARK: - Repair and upgrade

    func testCanvasMissingFromTheIndexIsRecovered() throws {
        let lib = try library()
        let canvas = try lib.createCanvas(title: "Survivor")
        try FileManager.default.removeItem(at: root.appendingPathComponent("library.json"))

        let reopened = try library()
        XCTAssertEqual(reopened.canvas(withId: canvas.id)?.title, "Survivor")
    }

    func testTheM4CanvasMovesIntoTheLibrary() throws {
        // Lay out a canvas the way M4 saved it: format 1, in Canvases/Default.
        let legacy = root.appendingPathComponent("Canvases/Default", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let doc = Document()
        try doc.put(obj: .ROOT, key: "format", value: .Int(1))
        for key in ["members", "strokes", "nodes", "connections"] {
            _ = try doc.putObject(obj: .ROOT, key: key, ty: .Map)
        }
        guard case .Object(let strokes, _)? = try doc.get(obj: .ROOT, key: "strokes") else {
            return XCTFail("no strokes map")
        }
        let stroke = makeStroke(seed: 4, points: 12)
        try doc.put(obj: strokes, key: stroke.id.uuidString, value: .Bytes(StrokeCodec.encode(stroke, order: 0)))
        try doc.save().write(to: legacy.appendingPathComponent("canvas.automerge"))

        let lib = try library()
        XCTAssertEqual(lib.canvases.count, 1)
        let adopted = try XCTUnwrap(lib.canvases.first)
        XCTAssertEqual(adopted.title, "My Canvas")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path), "moved under its id")
        XCTAssertEqual(try strokeCount(in: lib, canvas: adopted.id), 1, "the drawing came with it")

        // And the upgrade stuck: same id after reopening.
        XCTAssertEqual(try library().canvases.first?.id, adopted.id)
    }
}
