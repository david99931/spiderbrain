import SwiftUI

@main
struct SpiderbrainInkApp: App {
    var body: some Scene {
        WindowGroup {
            AppRootView()
                .statusBarHidden()
        }
        .commands {
            LibraryMenuCommands()
            CanvasMenuCommands()
        }
    }
}

/// The library, or the canvas opened from it.
struct AppRootView: View {
    @StateObject private var model = LibraryModel()

    var body: some View {
        Group {
            if let open = model.openCanvas {
                ContentView(store: open.store, title: open.title, onClose: { model.closeCanvas() })
                    .id(open.id)   // a fresh canvas view per canvas, never reused
            } else {
                LibraryView(model: model)
            }
        }
        .focusedSceneValue(\.libraryMenuActions, LibraryMenuActions(
            newCanvas: { model.closeCanvas(); model.newCanvas() },
            newFolder: model.openCanvas == nil ? { model.prompt = .newFolder } : nil,
            backToLibrary: model.openCanvas != nil ? { model.closeCanvas() } : nil
        ))
        .alert("Couldn't open your library", isPresented: .constant(model.openFailure != nil)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.openFailure ?? "")
        }
    }
}
