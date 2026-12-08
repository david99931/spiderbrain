import SwiftUI
import SpiderbrainKit

/// The library as the UI sees it: what's listed, what's open, and any prompt
/// on screen.
///
/// Wraps `CanvasLibrary`, which is plain Swift and doesn't publish changes, and
/// reports every failure as a message rather than letting one slip by silently.
@MainActor
final class LibraryModel: ObservableObject {

    /// One library per launch. The app runs a single window (see Info.plist), so
    /// nothing else writes these files.
    let library: CanvasLibrary?
    let openFailure: String?

    /// Folders the user has navigated into. One level in the UI for now.
    @Published var path: [UUID] = []
    @Published var openCanvas: OpenCanvas?
    @Published var prompt: NamePrompt?
    @Published var pendingDeletion: Deletion?
    @Published var errorMessage: String?
    @Published var showingJoin = false

    struct OpenCanvas: Identifiable {
        let id: UUID
        let store: CanvasStore
        let link: LinkSession
    }

    enum NamePrompt: Identifiable {
        case newFolder
        case renameCanvas(UUID, current: String)
        case renameFolder(UUID, current: String)

        var id: String {
            switch self {
            case .newFolder: return "new-folder"
            case .renameCanvas(let id, _): return "canvas-\(id)"
            case .renameFolder(let id, _): return "folder-\(id)"
            }
        }

        var title: String {
            switch self {
            case .newFolder: return "New Folder"
            case .renameCanvas: return "Rename Canvas"
            case .renameFolder: return "Rename Folder"
            }
        }

        var initialText: String {
            switch self {
            case .newFolder: return ""
            case .renameCanvas(_, let current), .renameFolder(_, let current): return current
            }
        }
    }

    enum Deletion: Identifiable {
        case canvas(LibraryCanvas)
        case folder(LibraryFolder, containing: Int)

        var id: UUID {
            switch self {
            case .canvas(let c): return c.id
            case .folder(let f, _): return f.id
            }
        }
    }

    init() {
        do {
            library = try CanvasLibrary(root: CanvasLibrary.defaultRoot())
            openFailure = nil
        } catch {
            library = nil
            openFailure = "Couldn't open your library: \(error.localizedDescription)"
        }
    }

    var currentFolderId: UUID? { path.last }

    // MARK: - Reading

    func canvases(in folderId: UUID?) -> [LibraryCanvas] { library?.canvases(in: folderId) ?? [] }
    func folders(in parentId: UUID?) -> [LibraryFolder] { library?.folders(in: parentId) ?? [] }
    var allFolders: [LibraryFolder] { library?.folders(in: nil) ?? [] }
    func folder(_ id: UUID) -> LibraryFolder? { library?.folder(withId: id) }
    func canvasCount(inFolder id: UUID) -> Int { library?.canvasCount(inFolder: id) ?? 0 }

    // MARK: - Canvases

    /// Make a canvas in the folder being viewed, and open it straight away.
    func newCanvas() {
        guard let created = attempt({ try $0.createCanvas(title: "Untitled", in: currentFolderId) }) else { return }
        open(created.id)
    }

    func open(_ id: UUID) {
        guard let library else { return }
        do {
            let store = try library.open(id)
            let entry = library.canvas(withId: id)
            let link = LinkSession(
                store: store, title: entry?.title ?? "Untitled", isShared: entry?.isShared ?? false
            )
            link.onSharedChanged = { [weak self] shared in
                self?.attempt { try $0.setShared(canvas: id, shared) }
            }
            link.onRename = { [weak self] title in
                guard let self, self.attempt({ try $0.rename(canvas: id, to: title) }) != nil else { return nil }
                return self.library?.canvas(withId: id)?.title
            }
            openCanvas = OpenCanvas(id: id, store: store, link: link)
        } catch {
            errorMessage = "Couldn't open that canvas: \(error.localizedDescription)"
        }
    }

    func closeCanvas() {
        guard let open = openCanvas else { return }
        openCanvas = nil
        open.link.close()
        library?.close(open.id)
        objectWillChange.send()
    }

    // MARK: - Joining

    func hasCanvas(_ id: UUID) -> Bool { library?.canvas(withId: id) != nil }

    /// Add a canvas fetched from a nearby device to the folder being viewed, and
    /// open it. Returns whether that worked.
    func addJoined(_ joined: JoiningCanvas) -> Bool {
        guard let added = attempt({ try $0.addJoined(joined, in: currentFolderId) }) else { return false }
        open(added.id)
        return true
    }

    func move(canvas id: UUID, to folderId: UUID?) {
        attempt { try $0.move(canvas: id, to: folderId) }
    }

    // MARK: - Prompts

    func submit(_ prompt: NamePrompt, text: String) {
        switch prompt {
        case .newFolder:
            attempt { try $0.createFolder(named: text, in: nil) }
        case .renameCanvas(let id, _):
            attempt { try $0.rename(canvas: id, to: text) }
        case .renameFolder(let id, _):
            attempt { try $0.rename(folder: id, to: text) }
        }
    }

    func confirm(_ deletion: Deletion) {
        switch deletion {
        case .canvas(let canvas):
            attempt { try $0.delete(canvas: canvas.id) }
        case .folder(let folder, _):
            attempt { try $0.delete(folder: folder.id) }
            path.removeAll { $0 == folder.id }
        }
    }

    func askToDelete(folder: LibraryFolder) {
        pendingDeletion = .folder(folder, containing: canvasCount(inFolder: folder.id))
    }

    // MARK: - Helpers

    @discardableResult
    private func attempt<T>(_ body: (CanvasLibrary) throws -> T) -> T? {
        guard let library else {
            errorMessage = openFailure
            return nil
        }
        do {
            let result = try body(library)
            objectWillChange.send()
            return result
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
