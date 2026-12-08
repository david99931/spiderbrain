import SwiftUI
import SpiderbrainKit

/// What the menu bar can do to the canvas, published by `ContentView`.
///
/// The menus are declared on the app's scene, but the state they act on lives in
/// `ContentView`. The view hands this over as a focused scene value, so the menus
/// always act on the window in front, and grey out when there is no window.
struct CanvasMenuActions {
    var mode: Binding<MetalInkView.InteractionMode>
    var hasSelection: Bool
    var isEditingText: Bool
    var isSidebarShown: Bool
    var isShared: Bool

    var undo: () -> Void
    var redo: () -> Void
    var deleteSelection: () -> Void
    var clearCanvas: () -> Void
    var toggleSidebar: () -> Void
    var toggleShared: () -> Void
}

private struct CanvasMenuActionsKey: FocusedValueKey {
    typealias Value = CanvasMenuActions
}

extension FocusedValues {
    var canvasMenuActions: CanvasMenuActions? {
        get { self[CanvasMenuActionsKey.self] }
        set { self[CanvasMenuActionsKey.self] = newValue }
    }
}

/// The menu bar on the Mac. On an iPad with a keyboard the same commands appear
/// when you hold ⌘, and in the menu bar on iPadOS versions that have one.
struct CanvasMenuCommands: Commands {
    @FocusedValue(\.canvasMenuActions) private var actions

    var body: some Commands {
        // Edit menu: replace the stock Undo/Redo, so ⌘Z undoes typing while a
        // node's text is being edited and undoes the last stroke otherwise.
        CommandGroup(replacing: .undoRedo) {
            Button(actions?.isEditingText == true ? "Undo Typing" : "Undo Stroke") {
                actions?.undo()
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(actions == nil)

            Button("Redo Typing") { actions?.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(actions?.isEditingText != true)
        }

        CommandMenu("Canvas") {
            if let mode = actions?.mode {
                Picker("Mode", selection: mode) {
                    Text("Draw").tag(MetalInkView.InteractionMode.draw)
                        .keyboardShortcut("1", modifiers: .command)
                    Text("Select").tag(MetalInkView.InteractionMode.select)
                        .keyboardShortcut("2", modifiers: .command)
                }
                .pickerStyle(.inline)
            }

            Divider()

            // Disabled while typing, so ⌘⌫ falls through to the text view and
            // deletes text instead of the node being typed into.
            Button("Delete Selection") { actions?.deleteSelection() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(actions?.hasSelection != true || actions?.isEditingText == true)

            // No shortcut on purpose: Clear can't be undone yet.
            Button("Clear Canvas") { actions?.clearCanvas() }
                .disabled(actions == nil)

            Divider()

            Button(actions?.isShared == true ? "Stop Sharing" : "Share with Nearby Devices") {
                actions?.toggleShared()
            }
            .disabled(actions == nil)
        }

        CommandGroup(before: .toolbar) {
            Button(actions?.isSidebarShown == true ? "Hide Sidebar" : "Show Sidebar") {
                actions?.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .disabled(actions == nil)
        }
    }
}

// MARK: - Library

/// What the File menu can do, published by `AppRootView`. A nil action greys
/// its item out: New Folder only applies in the library, Back to Library only
/// in a canvas.
struct LibraryMenuActions {
    var newCanvas: () -> Void
    var newFolder: (() -> Void)?
    var backToLibrary: (() -> Void)?
}

private struct LibraryMenuActionsKey: FocusedValueKey {
    typealias Value = LibraryMenuActions
}

extension FocusedValues {
    var libraryMenuActions: LibraryMenuActions? {
        get { self[LibraryMenuActionsKey.self] }
        set { self[LibraryMenuActionsKey.self] = newValue }
    }
}

struct LibraryMenuCommands: Commands {
    @FocusedValue(\.libraryMenuActions) private var actions

    var body: some Commands {
        // Replaces the stock New Window: the app runs one window, and ⌘N means a
        // new canvas, as in every document app.
        CommandGroup(replacing: .newItem) {
            Button("New Canvas") { actions?.newCanvas() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(actions == nil)

            Button("New Folder") { actions?.newFolder?() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(actions?.newFolder == nil)

            Divider()

            Button("Back to Library") { actions?.backToLibrary?() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(actions?.backToLibrary == nil)
        }
    }
}
