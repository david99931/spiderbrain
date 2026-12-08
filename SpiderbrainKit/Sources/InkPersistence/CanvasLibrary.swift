import Foundation

/// A folder in the library. Personal to this device: on a shared canvas, each
/// person files it wherever they like.
///
/// `parentId` allows nesting. The UI shows one level for now; the model doesn't
/// need to change when it shows more.
public struct LibraryFolder: Codable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var parentId: UUID?
    public let created: Date
}

/// A canvas as the library lists it.
///
/// `title` is a cached copy for listing quickly: the real title lives inside the
/// canvas, where it's shared. Everything else here is personal to this device.
public struct LibraryCanvas: Codable, Identifiable, Equatable {
    public let id: UUID
    public var title: String
    public var folderId: UUID?
    public let created: Date
    public var modified: Date
    public var lastOpened: Date?
    /// Linked with other devices. Optional so indexes from before linking load.
    public var shared: Bool? = nil

    public var isShared: Bool { shared ?? false }
}

public enum LibraryError: Error, Equatable, LocalizedError {
    case emptyName
    case unknownCanvas
    case unknownFolder
    case folderInsideItself
    case canvasNotReceived

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "A name can't be empty."
        case .unknownCanvas: return "That canvas no longer exists."
        case .unknownFolder: return "That folder no longer exists."
        case .folderInsideItself: return "A folder can't go inside itself."
        case .canvasNotReceived: return "The canvas hasn't arrived from the other device yet."
        }
    }
}

/// Every canvas on this device, and the folders they're filed in.
///
/// On disk, under `root`:
///
///     library.json            folders, and per-canvas folder, dates and title cache
///     Canvases/<canvas id>/   one CanvasStore each
///
/// The canvases folder is the truth about which canvases exist; `library.json` is
/// only how this device organises them. If the two disagree (a crash between
/// writing a canvas and writing the index, say), opening the library repairs the
/// index from the folders rather than losing a canvas.
///
/// Main thread only.
public final class CanvasLibrary {

    public let root: URL
    public private(set) var folders: [LibraryFolder] = []
    public private(set) var canvases: [LibraryCanvas] = []

    private let identity: AuthorIdentity
    private var openStores: [UUID: CanvasStore] = [:]

    private var canvasesDirectory: URL { root.appendingPathComponent("Canvases", isDirectory: true) }
    private var indexURL: URL { root.appendingPathComponent("library.json") }

    private struct Index: Codable {
        var version = 1
        var folders: [LibraryFolder]
        var canvases: [LibraryCanvas]
    }

    // MARK: - Opening

    public init(root: URL, identity: AuthorIdentity = .current) throws {
        self.root = root
        self.identity = identity
        try FileManager.default.createDirectory(at: canvasesDirectory, withIntermediateDirectories: true)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: indexURL),
           let index = try? decoder.decode(Index.self, from: data) {
            folders = index.folders
            canvases = index.canvases
        }
        try adoptLegacyCanvas()
        try reconcileWithDisk()
        try saveIndex()
    }

    public static func defaultRoot() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Spiderbrain", isDirectory: true)
    }

    // MARK: - Listing

    /// Canvases filed directly in a folder (`nil` for the top level), most
    /// recently changed first.
    public func canvases(in folderId: UUID?) -> [LibraryCanvas] {
        canvases.filter { $0.folderId == folderId }.sorted { $0.modified > $1.modified }
    }

    /// Folders directly inside a folder (`nil` for the top level), by name.
    public func folders(in parentId: UUID?) -> [LibraryFolder] {
        folders.filter { $0.parentId == parentId }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func canvas(withId id: UUID) -> LibraryCanvas? { canvases.first { $0.id == id } }
    public func folder(withId id: UUID) -> LibraryFolder? { folders.first { $0.id == id } }

    /// How many canvases a folder holds, counting its subfolders.
    public func canvasCount(inFolder id: UUID) -> Int {
        let inside = folders(in: id).map { canvasCount(inFolder: $0.id) }.reduce(0, +)
        return canvases(in: id).count + inside
    }

    // MARK: - Canvases

    @discardableResult
    public func createCanvas(title: String = "Untitled", in folderId: UUID? = nil) throws -> LibraryCanvas {
        let name = try validName(title)
        if let folderId, folder(withId: folderId) == nil { throw LibraryError.unknownFolder }

        let id = UUID()
        let store = try CanvasStore(
            directory: directory(for: id), identity: identity, newCanvasId: id, newTitle: name
        )
        _ = try store.load()          // writes the first full save
        store.waitForWrites()

        let now = Date()
        let entry = LibraryCanvas(
            id: id, title: name, folderId: folderId, created: now, modified: now, lastOpened: nil
        )
        canvases.append(entry)
        try saveIndex()
        return entry
    }

    /// Open a canvas for editing. Returns the same store if it's already open.
    public func open(_ id: UUID) throws -> CanvasStore {
        guard let index = canvases.firstIndex(where: { $0.id == id }) else { throw LibraryError.unknownCanvas }
        if let store = openStores[id] { return store }

        let store = try CanvasStore(directory: directory(for: id), identity: identity)
        openStores[id] = store
        canvases[index].lastOpened = Date()
        try saveIndex()
        return store
    }

    /// Finish with a canvas: write it in full and note whether it changed.
    public func close(_ id: UUID) {
        guard let store = openStores.removeValue(forKey: id) else { return }
        try? store.compact()
        store.waitForWrites()
        if let index = canvases.firstIndex(where: { $0.id == id }) {
            if store.changesWritten > 0 { canvases[index].modified = Date() }
            if let title = try? store.document.title { canvases[index].title = title }
        }
        try? saveIndex()
    }

    /// Rename a canvas. The title lives inside the canvas, so on a shared canvas
    /// this renames it for everyone.
    public func rename(canvas id: UUID, to title: String) throws {
        let name = try validName(title)
        guard let index = canvases.firstIndex(where: { $0.id == id }) else { throw LibraryError.unknownCanvas }

        if let store = openStores[id] {
            store.setTitle(name)
        } else {
            let store = try CanvasStore(directory: directory(for: id), identity: identity)
            _ = try store.load()
            store.setTitle(name)
            store.waitForWrites()
        }
        canvases[index].title = name
        canvases[index].modified = Date()
        try saveIndex()
    }

    /// Delete a canvas from this device, for good.
    public func delete(canvas id: UUID) throws {
        guard canvases.contains(where: { $0.id == id }) else { throw LibraryError.unknownCanvas }
        if let store = openStores.removeValue(forKey: id) { store.waitForWrites() }
        try? FileManager.default.removeItem(at: directory(for: id))
        canvases.removeAll { $0.id == id }
        try saveIndex()
    }

    /// Mark a canvas as linked, so it connects to nearby devices whenever it's
    /// open. Turning it off only stops this device linking; copies elsewhere stay.
    public func setShared(canvas id: UUID, _ shared: Bool) throws {
        guard let index = canvases.firstIndex(where: { $0.id == id }) else { throw LibraryError.unknownCanvas }
        canvases[index].shared = shared
        try saveIndex()
    }

    /// Add a canvas received from another device.
    ///
    /// If this device already has it, nothing is copied: the existing canvas is
    /// returned, and syncing it once it's open brings it up to date.
    @discardableResult
    public func addJoined(_ joining: JoiningCanvas, in folderId: UUID? = nil) throws -> LibraryCanvas {
        guard joining.isReady else { throw LibraryError.canvasNotReceived }
        let id = joining.canvasId
        if let index = canvases.firstIndex(where: { $0.id == id }) {
            canvases[index].shared = true
            try saveIndex()
            return canvases[index]
        }
        if let folderId, folder(withId: folderId) == nil { throw LibraryError.unknownFolder }

        let dir = directory(for: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try joining.save().write(to: dir.appendingPathComponent("canvas.automerge"), options: .atomic)
        let store = try CanvasStore(directory: dir, identity: identity)
        _ = try store.load()
        try store.compact()       // keep this author joining the members list
        store.waitForWrites()

        let now = Date()
        let entry = LibraryCanvas(
            id: id, title: (try? store.document.title) ?? "Shared canvas", folderId: folderId,
            created: now, modified: now, lastOpened: nil, shared: true
        )
        canvases.append(entry)
        try saveIndex()
        return entry
    }

    /// File a canvas in a folder, or at the top level with `nil`.
    public func move(canvas id: UUID, to folderId: UUID?) throws {
        guard let index = canvases.firstIndex(where: { $0.id == id }) else { throw LibraryError.unknownCanvas }
        if let folderId, folder(withId: folderId) == nil { throw LibraryError.unknownFolder }
        canvases[index].folderId = folderId
        try saveIndex()
    }

    // MARK: - Folders

    @discardableResult
    public func createFolder(named name: String, in parentId: UUID? = nil) throws -> LibraryFolder {
        let valid = try validName(name)
        if let parentId, folder(withId: parentId) == nil { throw LibraryError.unknownFolder }
        let folder = LibraryFolder(id: UUID(), name: valid, parentId: parentId, created: Date())
        folders.append(folder)
        try saveIndex()
        return folder
    }

    public func rename(folder id: UUID, to name: String) throws {
        let valid = try validName(name)
        guard let index = folders.firstIndex(where: { $0.id == id }) else { throw LibraryError.unknownFolder }
        folders[index].name = valid
        try saveIndex()
    }

    /// Move a folder inside another, or to the top level with `nil`.
    public func move(folder id: UUID, to parentId: UUID?) throws {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { throw LibraryError.unknownFolder }
        if let parentId {
            guard folder(withId: parentId) != nil else { throw LibraryError.unknownFolder }
            // Walk up from the destination: reaching the folder itself means a cycle.
            var cursor: UUID? = parentId
            while let current = cursor {
                if current == id { throw LibraryError.folderInsideItself }
                cursor = folder(withId: current)?.parentId
            }
        }
        folders[index].parentId = parentId
        try saveIndex()
    }

    /// Delete a folder. Nothing inside it is deleted: its canvases and subfolders
    /// move up to where the folder was.
    public func delete(folder id: UUID) throws {
        guard let doomed = folder(withId: id) else { throw LibraryError.unknownFolder }
        for i in canvases.indices where canvases[i].folderId == id {
            canvases[i].folderId = doomed.parentId
        }
        for i in folders.indices where folders[i].parentId == id {
            folders[i].parentId = doomed.parentId
        }
        folders.removeAll { $0.id == id }
        try saveIndex()
    }

    // MARK: - Keeping the index honest

    private func directory(for id: UUID) -> URL {
        canvasesDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.emptyName }
        return trimmed
    }

    /// Bring the single canvas from before the library (M4) in, under its own id.
    private func adoptLegacyCanvas() throws {
        let legacy = canvasesDirectory.appendingPathComponent("Default", isDirectory: true)
        guard FileManager.default.fileExists(atPath: legacy.path) else { return }

        let store = try CanvasStore(directory: legacy, identity: identity)
        _ = try store.load()
        try store.compact()           // persist the format upgrade, which assigned the id
        let id = try store.document.canvasId
        store.waitForWrites()
        try FileManager.default.moveItem(at: legacy, to: directory(for: id))
    }

    /// Add canvases found on disk but missing from the index; drop index entries
    /// whose canvas is gone; drop folder references to folders that are gone.
    private func reconcileWithDisk() throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: canvasesDirectory.path)) ?? []
        let onDisk = Set(names.compactMap(UUID.init(uuidString:)))

        canvases.removeAll { !onDisk.contains($0.id) }

        let known = Set(canvases.map(\.id))
        for id in onDisk.subtracting(known) {
            let title = (try? CanvasStore(directory: directory(for: id), identity: identity).document.title)
                ?? "Recovered canvas"
            let now = Date()
            canvases.append(LibraryCanvas(
                id: id, title: title, folderId: nil, created: now, modified: now, lastOpened: nil
            ))
        }

        let folderIds = Set(folders.map(\.id))
        for i in canvases.indices where canvases[i].folderId.map({ !folderIds.contains($0) }) ?? false {
            canvases[i].folderId = nil
        }
        for i in folders.indices where folders[i].parentId.map({ !folderIds.contains($0) }) ?? false {
            folders[i].parentId = nil
        }
    }

    private func saveIndex() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(Index(folders: folders, canvases: canvases))
        try data.write(to: indexURL, options: .atomic)
    }
}
