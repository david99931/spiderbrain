import XCTest
@testable import SpiderbrainKit

/// Two devices, played by one process, linking a canvas over real Bonjour.
///
/// Everything in linking runs on the main queue, and XCTest's waits spin the
/// main run loop, so callbacks arrive while a test waits.
final class CanvasLinkTests: XCTestCase {

    private var root: URL!
    private let host = AuthorIdentity(id: UUID(), name: "Host")
    private let guest = AuthorIdentity(id: UUID(), name: "Guest")
    private var links: [CanvasLink] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CanvasLinkTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        links.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: root)
    }

    private func linkIdentity(_ author: AuthorIdentity) -> LinkIdentity {
        LinkIdentity(peerId: author.id, deviceName: author.name)
    }

    private func editor(_ store: CanvasStore) throws -> CanvasController {
        let saved = try store.load()
        let canvas = CanvasController()
        canvas.load(strokes: saved.strokes, nodes: saved.nodes, connections: saved.connections)
        canvas.onEffects = { store.record($0) }
        return canvas
    }

    private func stroke(_ seed: Double) -> Stroke {
        let points = (0..<12).map { i in
            InkPoint(position: Vec2(seed * 50 + Double(i) * 3, Double(i) * 2), force: 0.5)
        }
        return Stroke(points: points, style: .pen)
    }

    private func strokes(_ store: CanvasStore) -> Int {
        (try? store.currentSnapshot().strokes.count) ?? -1
    }

    /// Wait until `condition` holds, polling the run loop.
    private func waitUntil(
        _ what: String, timeout: TimeInterval = 20,
        file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }

    func testShareJoinAndEditLiveBothWays() throws {
        // The host shares a canvas with a stroke on it.
        let hostLibrary = try CanvasLibrary(root: root.appendingPathComponent("host"), identity: host)
        let canvas = try hostLibrary.createCanvas(title: "Linked test")
        let hostStore = try hostLibrary.open(canvas.id)
        let hostCanvas = try editor(hostStore)
        _ = hostCanvas.addStroke(stroke(1))

        let hostLink = try CanvasLink(store: hostStore, title: "Linked test", identity: linkIdentity(host))
        links.append(hostLink)
        try hostLink.start()

        // The guest finds it.
        let browser = NearbyCanvasBrowser(identity: linkIdentity(guest))
        var found: NearbyCanvas?
        browser.onChange = { list in found = list.first { $0.canvasId == canvas.id } }
        browser.start()
        defer { browser.stop() }
        waitUntil("the guest to see the shared canvas") { found != nil }
        let nearby = try XCTUnwrap(found)
        XCTAssertEqual(nearby.title, "Linked test")
        XCTAssertEqual(nearby.deviceName, "Host")

        // ...and joins it.
        var joined: Result<JoiningCanvas, Error>?
        let joiner = CanvasJoiner(nearby: nearby, identity: linkIdentity(guest))
        joiner.start { joined = $0 }
        waitUntil("the canvas to arrive") { joined != nil }
        let joining = try XCTUnwrap(joined).get()

        let guestLibrary = try CanvasLibrary(root: root.appendingPathComponent("guest"), identity: guest)
        let entry = try guestLibrary.addJoined(joining)
        let guestStore = try guestLibrary.open(entry.id)
        let guestCanvas = try editor(guestStore)
        XCTAssertEqual(guestCanvas.strokes.count, 1, "the host's drawing came across")

        // The guest opens it linked; the two find each other.
        let guestLink = try CanvasLink(store: guestStore, title: entry.title, identity: linkIdentity(guest))
        links.append(guestLink)
        var guestChanges = 0, hostChanges = 0
        guestLink.onRemoteChange = { guestChanges += 1 }
        hostLink.onRemoteChange = { hostChanges += 1 }
        try guestLink.start()
        waitUntil("the devices to link") {
            hostLink.connectedDevices == ["Guest"] && guestLink.connectedDevices == ["Host"]
        }

        // Live, host to guest.
        let before = guestChanges
        _ = hostCanvas.addStroke(stroke(2))
        waitUntil("the host's stroke to reach the guest") {
            guestChanges > before && strokes(guestStore) == 2
        }

        // Live, guest to host.
        _ = guestCanvas.addStroke(stroke(3))
        waitUntil("the guest's stroke to reach the host") {
            strokes(hostStore) == 3
        }
        XCTAssertGreaterThan(hostChanges, 0)
        XCTAssertEqual(try hostStore.currentSnapshot(), try guestStore.currentSnapshot())
    }

    func testEditsMadeWhileApartMergeOnReconnect() throws {
        let hostLibrary = try CanvasLibrary(root: root.appendingPathComponent("host"), identity: host)
        let canvas = try hostLibrary.createCanvas(title: "Apart")
        let hostStore = try hostLibrary.open(canvas.id)
        let hostCanvas = try editor(hostStore)
        let hostLink = try CanvasLink(store: hostStore, title: "Apart", identity: linkIdentity(host))
        links.append(hostLink)
        try hostLink.start()

        // Join directly, without browsing.
        let browser = NearbyCanvasBrowser(identity: linkIdentity(guest))
        var found: NearbyCanvas?
        browser.onChange = { list in found = list.first { $0.canvasId == canvas.id } }
        browser.start()
        waitUntil("the shared canvas") { found != nil }
        browser.stop()
        var joined: Result<JoiningCanvas, Error>?
        let joiner = CanvasJoiner(nearby: try XCTUnwrap(found), identity: linkIdentity(guest))
        joiner.start { joined = $0 }
        waitUntil("the canvas to arrive") { joined != nil }
        let guestLibrary = try CanvasLibrary(root: root.appendingPathComponent("guest"), identity: guest)
        let guestStore = try guestLibrary.open(guestLibrary.addJoined(try XCTUnwrap(joined).get()).id)
        let guestCanvas = try editor(guestStore)

        // Apart: the guest isn't linked; both draw.
        _ = hostCanvas.addStroke(stroke(1))
        _ = guestCanvas.addStroke(stroke(2))
        _ = guestCanvas.addStroke(stroke(3))

        // Together.
        let guestLink = try CanvasLink(store: guestStore, title: "Apart", identity: linkIdentity(guest))
        links.append(guestLink)
        try guestLink.start()
        waitUntil("both to hold all three strokes") {
            strokes(hostStore) == 3
                && strokes(guestStore) == 3
        }
    }

    func testADeviceWithADifferentCanvasIsntLinked() throws {
        let a = try CanvasLibrary(root: root.appendingPathComponent("a"), identity: host)
        let b = try CanvasLibrary(root: root.appendingPathComponent("b"), identity: guest)
        let storeA = try a.open(a.createCanvas(title: "One").id)
        let storeB = try b.open(b.createCanvas(title: "Two").id)
        let linkA = try CanvasLink(store: storeA, title: "One", identity: linkIdentity(host))
        let linkB = try CanvasLink(store: storeB, title: "Two", identity: linkIdentity(guest))
        links += [linkA, linkB]
        try linkA.start()
        try linkB.start()

        RunLoop.main.run(until: Date().addingTimeInterval(3))
        XCTAssertTrue(linkA.connectedDevices.isEmpty)
        XCTAssertTrue(linkB.connectedDevices.isEmpty)
    }
}
