import SwiftUI
import SpiderbrainKit

/// Linking for the canvas that's open: whether it's shared, who's connected,
/// and the title, which a linked device can change.
///
/// A shared canvas links whenever it's open, with no button to press: edits made
/// while apart merge as soon as two devices with it open find each other.
@MainActor
final class LinkSession: ObservableObject {

    @Published private(set) var isShared: Bool
    @Published private(set) var devices: [String] = []
    @Published private(set) var title: String
    @Published private(set) var failure: String?

    /// Show a linked device's edits. Set by the canvas view.
    var onRemoteChange: (() -> Void)?
    /// Save the shared flag. Set by the library.
    var onSharedChanged: ((Bool) -> Void)?
    /// Rename the canvas in the library, returning the name it was saved as, or
    /// nil if it couldn't be. Set by the library.
    var onRename: ((String) -> String?)?

    private let store: CanvasStore
    private var link: CanvasLink?

    init(store: CanvasStore, title: String, isShared: Bool) {
        self.store = store
        self.title = title
        self.isShared = isShared
        if isShared { startLink() }
    }

    func setShared(_ shared: Bool) {
        guard shared != isShared else { return }
        isShared = shared
        onSharedChanged?(shared)
        if shared { startLink() } else { stopLink() }
    }

    /// Rename the canvas. On a shared canvas this renames it for everyone linked.
    func rename(_ newTitle: String) {
        guard let saved = onRename?(newTitle), saved != title else { return }
        title = saved
        link?.updateTitle(saved)
    }

    /// Stop linking, for closing the canvas. The canvas stays shared.
    func close() {
        stopLink()
    }

    private func startLink() {
        guard link == nil else { return }
        do {
            let link = try CanvasLink(store: store, title: title, identity: .thisDevice)
            link.onPeersChanged = { [weak self] in self?.devices = $0 }
            link.onRemoteChange = { [weak self] in self?.remoteChanged() }
            try link.start()
            self.link = link
            failure = nil
        } catch {
            failure = "Couldn't link this canvas: \(error.localizedDescription)"
        }
    }

    private func stopLink() {
        link?.stop()
        link = nil
        devices = []
    }

    private func remoteChanged() {
        if let latest = try? store.document.title, latest != title {
            title = latest
            link?.updateTitle(latest)
        }
        onRemoteChange?()
    }
}

extension LinkIdentity {
    /// This device: its author id, and a name people will recognise.
    static var thisDevice: LinkIdentity {
        LinkIdentity(peerId: AuthorIdentity.current.id, deviceName: deviceName)
    }

    private static var deviceName: String {
        #if targetEnvironment(macCatalyst)
        // "Davids-MacBook-Pro.local" → "Davids MacBook Pro"
        var name = ProcessInfo.processInfo.hostName
        if name.hasSuffix(".local") { name.removeLast(".local".count) }
        return name.replacingOccurrences(of: "-", with: " ")
        #else
        return UIDevice.current.name
        #endif
    }
}
