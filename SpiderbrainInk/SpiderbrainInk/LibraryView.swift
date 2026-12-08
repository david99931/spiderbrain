import SwiftUI
import SpiderbrainKit

/// The home screen: folders, then canvases, as a grid.
struct LibraryView: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        NavigationStack(path: $model.path) {
            LibraryGrid(model: model, folderId: nil)
                .navigationDestination(for: UUID.self) { folderId in
                    LibraryGrid(model: model, folderId: folderId)
                }
        }
    }
}

/// One level of the library: the top level, or the inside of a folder.
private struct LibraryGrid: View {
    @ObservedObject var model: LibraryModel
    let folderId: UUID?

    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 20)]

    private var folders: [LibraryFolder] {
        // One level of folders in the UI: none are shown inside a folder.
        folderId == nil ? model.folders(in: nil) : []
    }

    private var canvases: [LibraryCanvas] { model.canvases(in: folderId) }

    private var title: String {
        folderId.flatMap { model.folder($0)?.name } ?? "Spiderbrain"
    }

    var body: some View {
        ScrollView {
            if folders.isEmpty && canvases.isEmpty {
                emptyState
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                    ForEach(folders) { folder in
                        NavigationLink(value: folder.id) {
                            FolderTile(folder: folder, count: model.canvasCount(inFolder: folder.id))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { folderMenu(folder) }
                    }
                    ForEach(canvases) { canvas in
                        Button { model.open(canvas.id) } label: { CanvasTile(canvas: canvas) }
                            .buttonStyle(.plain)
                            .contextMenu { canvasMenu(canvas) }
                    }
                }
                .padding(24)
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.showingJoin = true } label: {
                    Label("Join Nearby", systemImage: "person.2.wave.2")
                }
                if folderId == nil {
                    Button { model.prompt = .newFolder } label: {
                        Label("New Folder", systemImage: "folder.badge.plus")
                    }
                }
                Button { model.newCanvas() } label: {
                    Label("New Canvas", systemImage: "square.and.pencil")
                }
            }
        }
        .modifier(LibraryPrompts(model: model))
        .sheet(isPresented: $model.showingJoin) { JoinNearbyView(model: model) }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(folderId == nil ? "No canvases yet" : "This folder is empty", systemImage: "scribble.variable")
        } description: {
            Text("A canvas is a space for one project: draw, write and connect ideas.")
        } actions: {
            Button("New Canvas") { model.newCanvas() }
                .buttonStyle(.borderedProminent)
            Button("Join a Nearby Canvas") { model.showingJoin = true }
        }
        .padding(.top, 80)
    }

    @ViewBuilder
    private func canvasMenu(_ canvas: LibraryCanvas) -> some View {
        Button { model.open(canvas.id) } label: { Label("Open", systemImage: "arrow.up.forward.square") }
        Button { model.prompt = .renameCanvas(canvas.id, current: canvas.title) } label: {
            Label("Rename", systemImage: "pencil")
        }
        Menu {
            Button { model.move(canvas: canvas.id, to: nil) } label: {
                Label("Library (no folder)", systemImage: canvas.folderId == nil ? "checkmark" : "tray")
            }
            .disabled(canvas.folderId == nil)
            if !model.allFolders.isEmpty { Divider() }
            ForEach(model.allFolders) { folder in
                Button { model.move(canvas: canvas.id, to: folder.id) } label: {
                    Label(folder.name, systemImage: canvas.folderId == folder.id ? "checkmark" : "folder")
                }
                .disabled(canvas.folderId == folder.id)
            }
        } label: {
            Label("Move to", systemImage: "folder")
        }
        Divider()
        Button(role: .destructive) { model.pendingDeletion = .canvas(canvas) } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func folderMenu(_ folder: LibraryFolder) -> some View {
        Button { model.prompt = .renameFolder(folder.id, current: folder.name) } label: {
            Label("Rename", systemImage: "pencil")
        }
        Divider()
        Button(role: .destructive) { model.askToDelete(folder: folder) } label: {
            Label("Delete Folder", systemImage: "trash")
        }
    }
}

// MARK: - Tiles

private struct CanvasTile: View {
    let canvas: LibraryCanvas

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(uiColor: .secondarySystemBackground))
                .overlay {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.tertiary)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08))
                }
                .overlay(alignment: .topTrailing) {
                    if canvas.isShared {
                        Image(systemName: "person.2.fill")
                            .font(.caption)
                            .padding(6)
                            .background(.thinMaterial, in: Capsule())
                            .padding(8)
                            .accessibilityLabel("Shared")
                    }
                }
                .aspectRatio(4 / 3, contentMode: .fit)
            Text(canvas.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text("Edited \(canvas.modified, format: .relative(presentation: .named))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

private struct FolderTile: View {
    let folder: LibraryFolder
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.accentColor.opacity(0.12))
                .overlay {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.accentColor)
                }
                .aspectRatio(4 / 3, contentMode: .fit)
            Text(folder.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(count == 1 ? "1 canvas" : "\(count) canvases")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Prompts

/// The name prompt, the delete confirmation and errors, shared by every level.
private struct LibraryPrompts: ViewModifier {
    @ObservedObject var model: LibraryModel
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .alert(
                model.prompt?.title ?? "",
                isPresented: Binding(get: { model.prompt != nil }, set: { if !$0 { model.prompt = nil } })
            ) {
                TextField("Name", text: $text)
                Button("Cancel", role: .cancel) { model.prompt = nil }
                Button("Save") {
                    if let prompt = model.prompt { model.submit(prompt, text: text) }
                    model.prompt = nil
                }
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .onChange(of: model.prompt?.id) { _, _ in text = model.prompt?.initialText ?? "" }
            .alert(
                deletionTitle,
                isPresented: Binding(
                    get: { model.pendingDeletion != nil },
                    set: { if !$0 { model.pendingDeletion = nil } }
                ),
                presenting: model.pendingDeletion
            ) { deletion in
                Button("Delete", role: .destructive) { model.confirm(deletion) }
                Button("Cancel", role: .cancel) {}
            } message: { deletion in
                switch deletion {
                case .canvas:
                    Text("It's removed from this device for good. This can't be undone.")
                case .folder(_, let count):
                    Text(count == 0
                         ? "The folder is empty."
                         : "Its \(count == 1 ? "canvas moves" : "\(count) canvases move") back to the library. Nothing is deleted but the folder.")
                }
            }
            .alert(
                "Something went wrong",
                isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
    }

    private var deletionTitle: String {
        switch model.pendingDeletion {
        case .canvas(let canvas): return "Delete \u{201C}\(canvas.title)\u{201D}?"
        case .folder(let folder, _): return "Delete folder \u{201C}\(folder.name)\u{201D}?"
        case nil: return ""
        }
    }
}
