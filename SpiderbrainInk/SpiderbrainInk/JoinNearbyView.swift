import SwiftUI
import SpiderbrainKit

/// Canvases shared by nearby devices, to join.
///
/// A device shows up here while it has a shared canvas open. Joining copies the
/// canvas into this library and opens it, linked.
struct JoinNearbyView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var nearby: [NearbyCanvas] = []
    @State private var browser: NearbyCanvasBrowser?
    @State private var joiner: CanvasJoiner?
    @State private var joiningId: String?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if nearby.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Looking for shared canvases…")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(nearby) { canvas in
                        Button { join(canvas) } label: { row(canvas) }
                            .disabled(joiningId != nil)
                    }
                } footer: {
                    Text("On the other device, open a canvas and tap Share. Both devices need to be on the same Wi-Fi, or near each other.")
                }
                if let failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Join a Nearby Canvas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .onAppear(perform: startBrowsing)
        .onDisappear {
            browser?.stop()
            joiner?.cancel()
        }
    }

    private func row(_ canvas: NearbyCanvas) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "scribble.variable")
                .font(.title3)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(canvas.title).font(.body.weight(.medium))
                Text("on \(canvas.deviceName)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if joiningId == canvas.id {
                ProgressView()
            } else if model.hasCanvas(canvas.canvasId) {
                Text("Open").font(.caption.weight(.semibold)).foregroundStyle(.tint)
            } else {
                Text("Join").font(.caption.weight(.semibold)).foregroundStyle(.tint)
            }
        }
        .contentShape(Rectangle())
    }

    private func startBrowsing() {
        let browser = NearbyCanvasBrowser(identity: .thisDevice)
        browser.onChange = { nearby = $0 }
        browser.start()
        self.browser = browser
    }

    private func join(_ canvas: NearbyCanvas) {
        failure = nil
        // Already here: just open it, and it links on opening.
        if model.hasCanvas(canvas.canvasId) {
            dismiss()
            model.open(canvas.canvasId)
            return
        }
        joiningId = canvas.id
        let joiner = CanvasJoiner(nearby: canvas, identity: .thisDevice)
        self.joiner = joiner
        joiner.start { result in
            joiningId = nil
            self.joiner = nil
            switch result {
            case .success(let joined):
                if model.addJoined(joined) {
                    dismiss()
                }
            case .failure(let error):
                failure = error.localizedDescription
            }
        }
    }
}
