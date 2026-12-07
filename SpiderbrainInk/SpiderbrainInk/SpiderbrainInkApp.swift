import SwiftUI

@main
struct SpiderbrainInkApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .statusBarHidden()
        }
        .commands { CanvasMenuCommands() }
    }
}
