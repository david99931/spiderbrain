import SwiftUI
import PencilKit
import SpiderbrainKit

/// M1's whole job: draw on both surfaces and decide whether the custom renderer
/// holds up against PencilKit. Switch between them mid-sentence - the difference,
/// if there is one, shows up in the pen-to-ink gap, not in a screenshot.
struct ContentView: View {
    /// The canvas being edited, opened from the library.
    let store: CanvasStore
    /// Sharing, and the title, which a linked device can change.
    @ObservedObject var link: LinkSession
    /// Back to the library. The library writes the canvas out in full on close.
    let onClose: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var interactionMode: MetalInkView.InteractionMode = .draw
    @State private var stats = MetalInkView.HUDStats()
    @State private var clearToken = 0
    @State private var undoToken = 0
    @State private var redoToken = 0
    /// Whether a node's text is being typed into, so the menus can step aside.
    @State private var isEditingText = false
    /// Renaming the canvas in place, from its title in the toolbar.
    @State private var isRenaming = false
    @State private var renameText = ""
    @FocusState private var renameFocused: Bool

    // M2 prototype: Auto-detection and sidebar state
    // Stroke and node identities, not array positions: these are held across user
    // interaction, and the underlying arrays can change while a shape sits queued.
    @State private var queuedStrokeIds: [UUID] = []
    @State private var shapesWithNodes: [(strokeId: UUID, nodeIds: [UUID])] = []
    @State private var sidebarExpanded = false
    @State private var convertNodeToken = 0
    @State private var convertStrokeId: UUID? = nil
    @State private var absorbNodeToken = 0
    @State private var absorbStrokeId: UUID? = nil
    @State private var existingNodes: [Node] = []
    @State private var refreshTrigger = 0
    @State private var detectNodeId: UUID? = nil
    @State private var detectToken = 0
    @State private var deleteNodeId: UUID? = nil
    @State private var deleteToken = 0
    @State private var selectedNodeId: UUID? = nil
    @State private var selectedConnectionId: UUID? = nil
    @State private var deleteConnectionToken = 0
    @State private var recognizeNodeId: UUID? = nil
    @State private var recognizeToken = 0
    @State private var showingFullText = false
    @State private var fullTextToShow: String = ""
    @State private var correctionNodeData: CorrectionNodeData?
    @State private var editingTextNode: TextEditingNode?
    @State private var setTextToken = 0
    @State private var pendingText: (nodeId: UUID, text: String, fitting: Rect)? = nil
    @State private var showingMLTraining = false

    /// The most recent reply, shown under the toolbar.
    ///
    /// TEMPORARY: replies belong in a node of their own, connected to the node
    /// that asked. This line exists only to prove the per-node round trip works.
    @State private var latestReply: String? = nil

    /// Nodes with a request in flight, for the spinner and to stop double-firing.
    @State private var promptingNodeIds: Set<UUID> = []

    /// A reply waiting to be placed on the canvas.
    @State private var pendingReply: (sourceId: UUID, text: String, size: Vec2)? = nil
    @State private var addReplyToken = 0

    /// In-flight requests by node, so a second tap can cancel the first.
    @State private var promptTasks: [UUID: Task<Void, Never>] = [:]

    /// A node whose text is being edited in the sheet.
    struct TextEditingNode: Identifiable {
        let id: UUID
        let existingText: String
    }

    struct CorrectionNodeData: Identifiable {
        let id: UUID
        let recognized: RecognizedText
        let strokes: [Stroke]
        let bounds: Rect
    }

    var body: some View {
        // Debug logging - uncomment if needed
        // let _ = print("🟣 VIEW BODY: existingNodes has \(existingNodes.count) nodes, refreshTrigger: \(refreshTrigger)")
        // let _ = existingNodes.first.map { print("🟣 VIEW BODY: first node has \($0.strokes.count) strokes") }

        ZStack(alignment: .topLeading) {
            Group {
                    MetalInkCanvas(
                        interactionMode: interactionMode,
                        clearToken: clearToken,
                        undoToken: undoToken,
                        redoToken: redoToken,
                        convertNodeToken: convertNodeToken,
                        convertStrokeId: convertStrokeId,
                        absorbNodeToken: absorbNodeToken,
                        absorbStrokeId: absorbStrokeId,
                        detectNodeId: detectNodeId,
                        detectToken: detectToken,
                        deleteNodeId: deleteNodeId,
                        deleteToken: deleteToken,
                        selectedConnectionId: selectedConnectionId,
                        deleteConnectionToken: deleteConnectionToken,
                        recognizeNodeId: recognizeNodeId,
                        recognizeToken: recognizeToken,
                        pendingText: pendingText,
                        setTextToken: setTextToken,
                        pendingReply: pendingReply,
                        addReplyToken: addReplyToken,
                        link: link,
                        store: store,
                        onSaveError: { message in latestReply = message },
                        onStats: { stats = $0 },
                        onNodesUpdate: { _ in
                            // Not used - onNodesChanged handles updates
                        },
                        onNodesChanged: { nodes in
                            // Debug logging - uncomment if needed
                            // print("🔴 onNodesChanged called with \(nodes.count) nodes")
                            // if let first = nodes.first {
                            //     print("🔴 First node has \(first.strokes.count) strokes")
                            // }

                            // Deep copy each node with explicit stroke array copy
                            let nodesCopy = nodes.map { node in
                                Node(
                                    id: node.id,
                                    strokes: node.strokes.map { $0 },  // Explicit stroke copy
                                    bounds: node.bounds,
                                    style: node.style,
                                    boundaryStroke: node.boundaryStroke,
                                    recognizedText: node.recognizedText,
                                    text: node.text
                                )
                            }

                            // Debug logging - uncomment if needed
                            // print("🔴 Copy made with \(nodesCopy.count) nodes")
                            // if let first = nodesCopy.first {
                            //     print("🔴 Copy first node has \(first.strokes.count) strokes")
                            // }

                            DispatchQueue.main.async {
                                // Debug logging - uncomment if needed
                                // print("🔴 [ASYNC] Updating existingNodes")
                                // print("🔴 [ASYNC] BEFORE: existingNodes first node has \(existingNodes.first?.strokes.count ?? -1) strokes")
                                // if let first = nodesCopy.first {
                                //     print("🔴 [ASYNC] nodesCopy first node has \(first.strokes.count) strokes")
                                //     print("🔴 [ASYNC] nodesCopy first node ID: \(first.id)")
                                //     print("🔴 [ASYNC] nodesCopy first node strokes: \(first.strokes.map { $0.id })")
                                // }

                                // CRITICAL: Clear first to break any SwiftUI references to old node data
                                existingNodes = []
                                existingNodes = nodesCopy
                                refreshTrigger += 1

                                // Debug logging - uncomment if needed
                                // print("🔴 [ASYNC] refreshTrigger now: \(refreshTrigger)")
                                // print("🔴 [ASYNC] AFTER: existingNodes first node has \(existingNodes.first?.strokes.count ?? -1) strokes")
                                // if let first = existingNodes.first {
                                //     print("🔴 [ASYNC] AFTER: existingNodes first node strokes: \(first.strokes.map { $0.id })")
                                // }
                            }
                        },
                        onClosedShapeDetected: { strokeId in
                            // Add to queue if not already there
                            if !queuedStrokeIds.contains(strokeId) {
                                queuedStrokeIds.append(strokeId)
                            }
                        },
                        onClosedShapeWithNodes: { strokeId, nodeIds in
                            // Add to shapes with nodes queue
                            shapesWithNodes.append((strokeId: strokeId, nodeIds: nodeIds))
                        },
                        onNodeSelected: { nodeId in
                            selectedNodeId = nodeId
                        },
                        onConnectionSelected: { connectionId in
                            selectedConnectionId = connectionId
                        },
                        onExpandSelection: { nodeId, selected, fullText in
                            expandSelection(nodeId: nodeId, selected: selected, fullText: fullText)
                        },
                        onTextEditingChanged: { editing in
                            isEditingText = editing
                        }
                    )
                    .id("metal")
            }
            .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                controls
                Spacer()
            }

            // M2 prototype: Slide-out sidebar from left edge
            HStack(spacing: 0) {
                sidebar
                Spacer()
            }
        }
        .focusedSceneValue(\.canvasMenuActions, menuActions)
        // Each change is already on disk within a moment of being made. Leaving the
        // app rewrites the file in full, so the next launch opens quickly.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { compactSavedCanvas() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            compactSavedCanvas()
        }
    }

    /// Everything the menu bar can do, handed to `CanvasMenuCommands`.
    private var menuActions: CanvasMenuActions {
        CanvasMenuActions(
            mode: $interactionMode,
            // While the name is being typed, ⌘Z and ⌘⌫ mustn't reach the canvas.
            hasSelection: !isRenaming && (selectedNodeId != nil || selectedConnectionId != nil),
            isEditingText: isEditingText,
            isSidebarShown: sidebarExpanded,
            isShared: link.isShared,
            undo: { if !isRenaming { undoToken += 1 } },
            redo: { redoToken += 1 },
            deleteSelection: { deleteSelection() },
            clearCanvas: { clearToken += 1 },
            toggleSidebar: {
                withAnimation(.easeInOut(duration: 0.25)) { sidebarExpanded.toggle() }
            },
            toggleShared: { link.setShared(!link.isShared) }
        )
    }

    /// Share this canvas with nearby devices, or see who it's linked with.
    @ViewBuilder
    private var shareControl: some View {
        if link.isShared {
            Menu {
                if link.devices.isEmpty {
                    Text("Shared · waiting for nearby devices")
                } else {
                    Section("Linked with") {
                        ForEach(link.devices, id: \.self) { Text($0) }
                    }
                }
                if let failure = link.failure { Text(failure) }
                Divider()
                Button(role: .destructive) { link.setShared(false) } label: {
                    Label("Stop Sharing on This Device", systemImage: "person.2.slash")
                }
            } label: {
                Label(
                    link.devices.isEmpty ? "Shared" : "\(link.devices.count) linked",
                    systemImage: link.devices.isEmpty ? "person.2" : "person.2.fill"
                )
                .foregroundStyle(link.devices.isEmpty ? Color.secondary : Color.green)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .hoverHighlight()
            .help("Shared with nearby devices")
        } else {
            Button { link.setShared(true) } label: {
                Label("Share", systemImage: "person.badge.plus")
            }
            .buttonStyle(ToolbarButtonStyle())
            .help("Share this canvas with nearby devices")
        }
    }

    /// The canvas name. Double-click or double-tap it to rename; Return or
    /// clicking away saves, Escape puts the old name back.
    @ViewBuilder
    private var canvasTitle: some View {
        if isRenaming {
            TextField("Canvas name", text: $renameText)
                .font(.headline)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 140, maxWidth: 260)
                .focused($renameFocused)
                .submitLabel(.done)
                .onSubmit(finishRenaming)
                .onKeyPress(.escape) {
                    cancelRenaming()
                    return .handled
                }
                .onChange(of: renameFocused) { _, focused in
                    if !focused { finishRenaming() }
                }
        } else {
            Text(link.title)
                .font(.headline)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .hoverHighlight(cornerRadius: 6)
                .onTapGesture(count: 2, perform: startRenaming)
                .help("Double-click to rename")
        }
    }

    private func startRenaming() {
        renameText = link.title
        isRenaming = true
        renameFocused = true
    }

    private func finishRenaming() {
        guard isRenaming else { return }
        isRenaming = false
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty name keeps the old one rather than raising an error.
        if !name.isEmpty { link.rename(name) }
    }

    private func cancelRenaming() {
        isRenaming = false
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                Button(action: onClose) {
                    Label("Library", systemImage: "square.grid.2x2")
                }
                .buttonStyle(ToolbarButtonStyle())
                .help("Back to the library (⇧⌘L)")

                canvasTitle

                shareControl

                // Draw or select. An explicit mode rather than a gesture: on a Mac
                // a click is claimed as the start of a stroke before any tap
                // recognizer runs, so drawing and selecting cannot share one.
                Picker("Mode", selection: $interactionMode) {
                    Image(systemName: "pencil.tip").tag(MetalInkView.InteractionMode.draw)
                    Image(systemName: "cursorarrow").tag(MetalInkView.InteractionMode.select)
                }
                .pickerStyle(.segmented)
                .frame(width: 100)

                Spacer()

                // Keyboard shortcuts live in the menu bar (CanvasMenuCommands),
                // not on these buttons, so each is defined exactly once.
                Group {
                    if selectedNodeId != nil || selectedConnectionId != nil {
                        Button("Delete", role: .destructive) { deleteSelection() }
                    }
                    Button("Undo") { undoToken += 1 }
                    Button("Clear") { clearToken += 1 }
                }
                .buttonStyle(ToolbarButtonStyle())

            }

            if let result = latestReply {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
            }

            HStack(spacing: 18) {
                stat("fps", String(format: "%.0f", stats.displayFPS))
                stat("cpu", String(format: "%.2f ms", stats.cpuFrameMilliseconds))
                stat("strokes", "\(stats.strokeCount)")
                stat("samples", "\(stats.liveSamples)")
                stat("predicted", "\(stats.predictedSamples)")
                stat("corrections", "\(stats.estimateCorrections)")
                stat("verts", "\(stats.liveVertices + stats.committedVertices)")
                Spacer()
            }
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.tertiary)
            Text(value).foregroundStyle(.primary)
        }
    }

    private var sidebar: some View {
        HStack(spacing: 0) {
            // Expanded sidebar content
            if sidebarExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    // Sidebar header
                    HStack {
                        Text("Tools")
                            .font(.headline)
                            .fontWeight(.semibold)

                        Spacer()
                    }
                    .padding(16)

                    Divider()

                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            // Node queue section
                            if !queuedStrokeIds.isEmpty {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Text("Detected Shapes")
                                            .font(.subheadline)
                                            .fontWeight(.medium)

                                        Spacer()

                                        Text("\(queuedStrokeIds.count)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Color.secondary.opacity(0.2))
                                            .clipShape(Capsule())
                                    }

                                    // List of queued nodes
                                    ForEach(Array(queuedStrokeIds.enumerated()), id: \.element) { index, strokeId in
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text("Shape \(index + 1)")
                                                    .font(.caption)
                                                    .fontWeight(.medium)
                                            }

                                            Spacer()

                                            Button("Create") {
                                                convertStrokeId = strokeId
                                                convertNodeToken += 1
                                                queuedStrokeIds.removeAll { $0 == strokeId }
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .controlSize(.small)
                                            .hoverHighlight(cornerRadius: 6)

                                            Button(action: {
                                                queuedStrokeIds.removeAll { $0 == strokeId }
                                            }) {
                                                Image(systemName: "xmark")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .hoverHighlight(cornerRadius: 6)
                                        }
                                        .padding(.vertical, 8)
                                        .padding(.horizontal, 12)
                                        .background(Color.secondary.opacity(0.1))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }

                                }
                                .padding(16)

                                Divider()
                            }

                            // Shapes with nodes inside - absorb option
                            if !shapesWithNodes.isEmpty {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Text("Shapes with Nodes")
                                            .font(.subheadline)
                                            .fontWeight(.medium)

                                        Spacer()

                                        Text("\(shapesWithNodes.count)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Color.secondary.opacity(0.2))
                                            .clipShape(Capsule())
                                    }

                                    // List of shapes with nodes
                                    ForEach(Array(shapesWithNodes.enumerated()), id: \.offset) { index, shape in
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text("Shape \(index + 1)")
                                                    .font(.caption)
                                                    .fontWeight(.medium)
                                                Text("\(shape.nodeIds.count) node\(shape.nodeIds.count == 1 ? "" : "s") inside")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }

                                            Spacer()

                                            Button("Absorb") {
                                                absorbStrokeId = shape.strokeId
                                                absorbNodeToken += 1
                                                shapesWithNodes.remove(at: index)
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .controlSize(.small)
                                            .hoverHighlight(cornerRadius: 6)

                                            Button("Create Empty") {
                                                convertStrokeId = shape.strokeId
                                                convertNodeToken += 1
                                                shapesWithNodes.remove(at: index)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .hoverHighlight(cornerRadius: 6)

                                            Button(action: {
                                                shapesWithNodes.remove(at: index)
                                            }) {
                                                Image(systemName: "xmark")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .hoverHighlight(cornerRadius: 6)
                                        }
                                        .padding(.vertical, 8)
                                        .padding(.horizontal, 12)
                                        .background(Color.orange.opacity(0.1))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                                .padding(16)

                                Divider()
                            }

                            // Selected connection - delete option
                            if selectedConnectionId != nil {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Connection Selected")
                                        .font(.subheadline)
                                        .fontWeight(.medium)

                                    HStack(spacing: 12) {
                                        Button("Delete") {
                                            deleteConnectionToken += 1
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.red)
                                        .controlSize(.small)

                                        Button("Cancel") {
                                            selectedConnectionId = nil
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .hoverHighlight(cornerRadius: 6)
                                    }
                                }
                                .padding(16)
                                .background(Color.orange.opacity(0.1))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .padding(.horizontal, 16)
                                .padding(.top, 8)

                                Divider()
                            }

                            // Existing nodes list
                            if !existingNodes.isEmpty {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Text("Nodes")
                                            .font(.subheadline)
                                            .fontWeight(.medium)

                                        Spacer()

                                        Text("\(existingNodes.count)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Color.secondary.opacity(0.2))
                                            .clipShape(Capsule())
                                    }

                                    // List of existing nodes
                                    // Combine refreshTrigger with index to force refresh when contents change
                                    ForEach(Array(existingNodes.enumerated()), id: \.offset) { index, node in
                                        // Debug logging - uncomment if needed
                                        // let _ = print("🔵 Rendering node \(index): \(node.strokes.count) strokes, refreshTrigger: \(refreshTrigger)")

                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text("Node \(index + 1)")
                                                    .font(.caption)
                                                    .fontWeight(.medium)

                                                Text("\(node.strokes.count) stroke\(node.strokes.count == 1 ? "" : "s")")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .id("\(node.id)-\(node.strokes.count)-\(refreshTrigger)")

                                                // Show recognized text if available
                                                if let recognized = node.recognizedText {
                                                    Button(action: {
                                                        correctionNodeData = CorrectionNodeData(
                                                            id: node.id,
                                                            recognized: recognized,
                                                            strokes: node.strokes,
                                                            bounds: node.bounds
                                                        )
                                                    }) {
                                                        HStack(spacing: 4) {
                                                            Image(systemName: sourceIcon(for: recognized.source))
                                                                .font(.caption2)
                                                                .foregroundStyle(.green)

                                                            Text("\"\(recognized.text)\"")
                                                                .font(.caption)
                                                                .foregroundStyle(.primary)
                                                                .lineLimit(1)

                                                            Text("\(Int(recognized.confidence * 100))%")
                                                                .font(.caption2)
                                                                .foregroundStyle(.secondary)
                                                        }
                                                    }
                                                    .buttonStyle(.plain)
                                                    .padding(.top, 2)
                                                }
                                            }

                                            Spacer()

                                            VStack(spacing: 4) {
                                                // Type text into this node
                                                // Ask the model about this node
                                                Button(action: {
                                                    promptNode(node)
                                                }) {
                                                    if promptingNodeIds.contains(node.id) {
                                                        ProgressView()
                                                            .controlSize(.mini)
                                                    } else {
                                                        Image(systemName: "sparkles")
                                                            .font(.caption)
                                                            .foregroundStyle(.orange)
                                                    }
                                                }
                                                .buttonStyle(.bordered)
                                                .controlSize(.small)
                                                .hoverHighlight(cornerRadius: 6)
                                                .disabled(node.promptText == nil)

                                                Button(action: {
                                                    editingTextNode = TextEditingNode(
                                                        id: node.id,
                                                        existingText: node.text ?? ""
                                                    )
                                                }) {
                                                    Image(systemName: "keyboard")
                                                        .font(.caption)
                                                        .foregroundStyle(.purple)
                                                }
                                                .buttonStyle(.bordered)
                                                .controlSize(.small)
                                                .hoverHighlight(cornerRadius: 6)

                                                // Text recognition button
                                                Button(action: {
                                                    recognizeNodeId = node.id
                                                    recognizeToken += 1
                                                }) {
                                                    Image(systemName: "text.viewfinder")
                                                        .font(.caption)
                                                        .foregroundStyle(.green)
                                                }
                                                .buttonStyle(.bordered)
                                                .controlSize(.small)
                                                .hoverHighlight(cornerRadius: 6)

                                                // Detect button (absorb strokes)
                                                Button(action: {
                                                    detectNodeId = node.id
                                                    detectToken += 1
                                                }) {
                                                    Image(systemName: "eye.fill")
                                                        .font(.caption)
                                                        .foregroundStyle(.blue)
                                                }
                                                .buttonStyle(.bordered)
                                                .controlSize(.small)
                                                .hoverHighlight(cornerRadius: 6)

                                                // Delete button
                                                Button(action: {
                                                    deleteNodeId = node.id
                                                    deleteToken += 1
                                                }) {
                                                    Image(systemName: "trash")
                                                        .font(.caption2)
                                                        .foregroundStyle(.red)
                                                }
                                                .buttonStyle(.bordered)
                                                .controlSize(.small)
                                                .hoverHighlight(cornerRadius: 6)
                                            }
                                        }
                                        .padding(.vertical, 8)
                                        .padding(.horizontal, 12)
                                        .background(node.id == selectedNodeId ? Color.orange.opacity(0.3) : Color.secondary.opacity(0.1))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                                .padding(16)
                                .id(refreshTrigger)  // Force refresh when nodes change

                                Divider()
                            }

                            // Tools Section
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Tools")
                                    .font(.subheadline)
                                    .fontWeight(.medium)

                                // ML Training
                                Button(action: {
                                    showingMLTraining = true
                                }) {
                                    HStack {
                                        Image(systemName: "brain.head.profile")
                                            .font(.caption)
                                            .foregroundStyle(.blue)

                                        Text("Train Custom Model")
                                            .font(.caption)

                                        Spacer()

                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 8)
                                    .padding(.horizontal, 12)
                                    .background(Color.secondary.opacity(0.1))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .hoverHighlight()

                            }
                            .padding(16)
                        }
                    }
                }
                .frame(width: 280)
                .background(.regularMaterial)
                .transition(.move(edge: .leading))
            }

            // Hamburger menu button (always visible)
            VStack {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        sidebarExpanded.toggle()
                    }
                }) {
                    VStack(spacing: 0) {
                        Image(systemName: "line.3.horizontal")
                            .font(.title3)
                            .foregroundStyle(.primary)
                            .padding(12)

                        // Badge for queued items or existing nodes
                        let totalCount = queuedStrokeIds.count + existingNodes.count
                        if totalCount > 0 {
                            Text("\(totalCount)")
                                .font(.caption2)
                                .fontWeight(.bold)
                                .foregroundStyle(.white)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(Color.blue)
                                .clipShape(Circle())
                                .offset(y: -8)
                        }
                    }
                    .frame(minWidth: 48, minHeight: 48)
                    // The whole square is clickable, not only the three bars.
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .hoverHighlight()
                .background(.regularMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.1), radius: 4)
                .help(sidebarExpanded ? "Hide the sidebar (⌃⌘S)" : "Show the sidebar (⌃⌘S)")

                Spacer()
            }
            .padding(.leading, sidebarExpanded ? 0 : 8)
            .padding(.top, 120)
        }
        .alert("Recognized Text", isPresented: $showingFullText) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(fullTextToShow)
        }
        .sheet(item: $correctionNodeData) { data in
            TextCorrectionSheet(
                recognizedText: data.recognized,
                nodeId: data.id,
                nodeStrokes: data.strokes,
                nodeBounds: data.bounds,
                onCorrect: { correctedText in
                    handleCorrection(
                        nodeId: data.id,
                        recognized: data.recognized,
                        correctedText: correctedText,
                        strokes: data.strokes,
                        bounds: data.bounds
                    )
                }
            )
        }
        .sheet(item: $editingTextNode) { editing in
            NodeTextEditor(
                initialText: editing.existingText,
                onCommit: { text in
                    pendingText = (
                        nodeId: editing.id,
                        text: text,
                        fitting: NodeTextMeasurer.boundsFitting(text)
                    )
                    setTextToken += 1
                    editingTextNode = nil
                },
                onCancel: { editingTextNode = nil }
            )
        }
        .sheet(isPresented: $showingMLTraining) {
            MLTrainingView()
        }
    }

    // MARK: - Helper Functions

    private func compactSavedCanvas() {
        do { try store.compact() } catch { print("❌ Couldn't compact the saved canvas: \(error)") }
    }

    /// Delete whatever is selected on the canvas: a connection if one is, else a node.
    /// Connections win because selecting one always clears the node selection.
    private func deleteSelection() {
        if selectedConnectionId != nil {
            deleteConnectionToken += 1
        } else if let nodeId = selectedNodeId {
            deleteNodeId = nodeId
            deleteToken += 1
            selectedNodeId = nil
        }
    }

    /// Get icon for recognition source
    private func sourceIcon(for source: RecognizedText.RecognitionSourceData) -> String {
        switch source {
        case .vision:
            return "eye.fill"
        case .customModel:
            return "brain.head.profile"
        case .correctionHistory:
            return "checkmark.circle.fill"
        }
    }

    /// Handle a correction from the user
    private func handleCorrection(
        nodeId: UUID,
        recognized: RecognizedText,
        correctedText: String,
        strokes: [Stroke],
        bounds: Rect
    ) {
        // Render strokes to image for training data
        let strokeImage = StrokeImageRenderer.render(
            strokes: strokes,
            bounds: bounds
        )

        // Create correction sample
        let sample = CorrectionSample(
            nodeId: nodeId,
            visionResult: recognized.text,
            visionConfidence: recognized.confidence,
            userCorrection: correctedText,
            strokeImage: strokeImage,
            strokeCount: strokes.count,
            boundsWidth: bounds.width,
            boundsHeight: bounds.height
        )

        // Store correction
        let storage = CorrectionStorageManager()
        storage.addCorrection(sample)

        // Update the node's recognized text to show the correction
        updateNodeWithCorrection(nodeId: nodeId, correctedText: correctedText)

        print("✅ Saved correction: \"\(recognized.text)\" → \"\(correctedText)\"")
    }

    /// Update a node's recognized text with the user's correction
    private func updateNodeWithCorrection(nodeId: UUID, correctedText: String) {
        guard let index = existingNodes.firstIndex(where: { $0.id == nodeId }) else { return }

        // Create new recognized text with correction source
        let correctedRecognition = RecognizedText(
            text: correctedText,
            confidence: 1.0, // User correction is 100% confident
            source: .correctionHistory(matchConfidence: 1.0)
        )

        // Update the node
        existingNodes[index].recognizedText = correctedRecognition
        refreshTrigger += 1
    }

    // MARK: - Prompts

    /// Ask the model about a node's full contents.
    private func promptNode(_ node: Node) {
        guard let prompt = node.promptText else { return }
        sendPrompt(PromptRequest(context: prompt), from: node.id)
    }

    /// Ask the model about the part of a node the user highlighted.
    private func expandSelection(nodeId: UUID, selected: String, fullText: String) {
        sendPrompt(
            PromptRequest(context: fullText, focus: selected),
            from: nodeId
        )
    }

    /// Fire a request and place the reply as a node linked back to the source.
    private func sendPrompt(_ request: PromptRequest, from nodeId: UUID) {
        guard let apiKey = Secrets.anthropicAPIKey else {
            latestReply = "No API key — check Secrets.plist is in the bundle."
            return
        }
        // A second tap replaces the first request rather than racing it.
        promptTasks[nodeId]?.cancel()

        promptingNodeIds.insert(nodeId)
        latestReply = "Asking…"

        promptTasks[nodeId] = Task {
            let service = AnthropicPromptService(apiKey: apiKey)
            do {
                let reply = try await service.complete(request)
                guard !Task.isCancelled else { return }

                let fitted = NodeTextMeasurer.boundsFitting(reply)
                pendingReply = (
                    sourceId: nodeId,
                    text: reply,
                    size: Vec2(fitted.width, fitted.height)
                )
                addReplyToken += 1
                latestReply = nil
            } catch is CancellationError {
                // Superseded by a newer request; say nothing.
            } catch {
                guard !Task.isCancelled else { return }
                latestReply = error.localizedDescription
            }

            promptingNodeIds.remove(nodeId)
            promptTasks[nodeId] = nil
        }
    }

}

// MARK: - Bridges

private struct MetalInkCanvas: UIViewRepresentable {
    var interactionMode: MetalInkView.InteractionMode
    var clearToken: Int
    var undoToken: Int
    var redoToken: Int
    var convertNodeToken: Int
    var convertStrokeId: UUID?
    var absorbNodeToken: Int
    var absorbStrokeId: UUID?
    var detectNodeId: UUID?
    var detectToken: Int
    var deleteNodeId: UUID?
    var deleteToken: Int
    var selectedConnectionId: UUID?
    var deleteConnectionToken: Int
    var recognizeNodeId: UUID?
    var recognizeToken: Int
    var pendingText: (nodeId: UUID, text: String, fitting: Rect)?
    var setTextToken: Int
    var pendingReply: (sourceId: UUID, text: String, size: Vec2)?
    var addReplyToken: Int
    var link: LinkSession
    var store: CanvasStore?
    var onSaveError: (String) -> Void
    var onStats: (MetalInkView.HUDStats) -> Void
    var onNodesUpdate: ([Node]) -> Void
    var onNodesChanged: (([Node]) -> Void)?
    var onClosedShapeDetected: ((UUID) -> Void)?
    var onClosedShapeWithNodes: ((UUID, [UUID]) -> Void)?
    var onNodeSelected: ((UUID?) -> Void)?
    var onConnectionSelected: ((UUID?) -> Void)?
    var onExpandSelection: ((UUID, String, String) -> Void)?
    var onTextEditingChanged: ((Bool) -> Void)?

    func makeUIView(context: Context) -> MetalInkView {
        guard let view = MetalInkView(frame: .zero) else {
            fatalError("Metal is unavailable. Run on a device, not the simulator.")
        }
        view.onStatsUpdate = onStats
        view.onClosedShapeDetected = onClosedShapeDetected
        view.onClosedShapeWithNodes = onClosedShapeWithNodes
        view.onNodesChanged = onNodesChanged
        view.onNodeSelected = onNodeSelected
        view.onConnectionSelected = onConnectionSelected

        view.onExpandSelection = onExpandSelection

        // A linked device's edits are merged into the store; the view redraws.
        link.onRemoteChange = { [weak view] in view?.showLinkedChanges() }

        // Open the saved canvas. If that fails the app still works, unsaved,
        // and says so rather than silently losing the user's work later.
        if let store {
            do {
                try view.attach(store)
            } catch {
                let message = "Saving is off — couldn't read the saved canvas: \(error.localizedDescription)"
                DispatchQueue.main.async { onSaveError(message) }
            }
        }

        context.coordinator.lastClear = clearToken
        context.coordinator.lastUndo = undoToken
        context.coordinator.lastRedo = redoToken
        context.coordinator.lastConvertNode = convertNodeToken
        context.coordinator.lastDetect = detectToken
        context.coordinator.lastDelete = deleteToken
        context.coordinator.lastRecognize = recognizeToken
        context.coordinator.lastSetText = setTextToken
        context.coordinator.lastAddReply = addReplyToken
        return view
    }

    func updateUIView(_ view: MetalInkView, context: Context) {
        view.interactionMode = interactionMode
        view.onClosedShapeDetected = onClosedShapeDetected
        view.onNodeSelected = onNodeSelected
        // Rebound every update: a closure captured once in `makeUIView` closes
        // over the initial view struct, so its `@State` writes land on a stale copy.
        view.onExpandSelection = onExpandSelection
        view.onTextEditingChanged = onTextEditingChanged

        if context.coordinator.lastClear != clearToken {
            context.coordinator.lastClear = clearToken
            view.clear()
        }
        if context.coordinator.lastUndo != undoToken {
            context.coordinator.lastUndo = undoToken
            // Undoes typing if a node's text is being edited, else the last stroke.
            view.undo()
        }
        if context.coordinator.lastRedo != redoToken {
            context.coordinator.lastRedo = redoToken
            view.redo()
        }
        if context.coordinator.lastConvertNode != convertNodeToken,
           let strokeId = convertStrokeId {
            context.coordinator.lastConvertNode = convertNodeToken
            view.convertStrokeToNode(strokeId: strokeId)
        }

        // Handle detect strokes (one-time absorb)
        if context.coordinator.lastDetect != detectToken,
           let nodeId = detectNodeId {
            context.coordinator.lastDetect = detectToken
            view.detectStrokesInNode(nodeId: nodeId)
        }

        // Handle node deletion
        if context.coordinator.lastDelete != deleteToken,
           let nodeId = deleteNodeId {
            context.coordinator.lastDelete = deleteToken
            view.deleteNode(id: nodeId)
        }

        // Handle connection deletion
        if context.coordinator.lastDeleteConnection != deleteConnectionToken,
           let connectionId = selectedConnectionId {
            context.coordinator.lastDeleteConnection = deleteConnectionToken
            view.removeConnection(id: connectionId)
            context.coordinator.shouldClearConnectionSelection = true
        }

        // Handle absorb nodes (from draw mode)
        if context.coordinator.lastAbsorbNode != absorbNodeToken,
           let strokeId = absorbStrokeId {
            context.coordinator.lastAbsorbNode = absorbNodeToken
            view.convertStrokeToNodeWithAbsorb(strokeId: strokeId)
        }

        // Place a model reply as its own node
        if context.coordinator.lastAddReply != addReplyToken,
           let reply = pendingReply {
            context.coordinator.lastAddReply = addReplyToken
            view.addReply(reply.text, answering: reply.sourceId, size: reply.size)
        }

        // Handle typed text
        if context.coordinator.lastSetText != setTextToken,
           let pending = pendingText {
            context.coordinator.lastSetText = setTextToken
            view.setNodeText(pending.text, onNodeId: pending.nodeId, fittingBounds: pending.fitting)
        }

        // Handle text recognition
        if context.coordinator.lastRecognize != recognizeToken,
           let nodeId = recognizeNodeId {
            context.coordinator.lastRecognize = recognizeToken
            Task {
                await view.recognizeTextInNode(nodeId: nodeId)
            }
        }

        // Clear connection selection if requested
        if context.coordinator.shouldClearConnectionSelection {
            context.coordinator.shouldClearConnectionSelection = false
            DispatchQueue.main.async {
                onConnectionSelected?(nil)
            }
        }

        // Update nodes list
        onNodesUpdate(view.allNodes)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastClear = 0
        var lastUndo = 0
        var lastRedo = 0
        var lastConvertNode = 0
        var lastAbsorbNode = 0
        var lastDetect = 0
        var lastDelete = 0
        var lastDeleteConnection = 0
        var lastRecognize = 0
        var lastSetText = 0
        var lastAddReply = 0
        var shouldClearConnectionSelection = false
    }
}
