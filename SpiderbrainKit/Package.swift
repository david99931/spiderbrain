// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpiderbrainKit",
    platforms: [
        .iOS(.v16),
        .macCatalyst(.v16),
        .macOS(.v13)
    ],
    products: [
        // Legacy target (keeping existing code working)
        .library(name: "SpiderbrainKit", targets: ["SpiderbrainKit"]),

        // New architecture targets (empty for now, will migrate incrementally)
        .library(name: "InkCore", targets: ["InkCore"]),
        .library(name: "InkRendering", targets: ["InkRendering"]),
        .library(name: "InkInput", targets: ["InkInput"]),
        .library(name: "InkSync", targets: ["InkSync"]),
        .library(name: "InkPersistence", targets: ["InkPersistence"]),
        .library(name: "InkPrompt", targets: ["InkPrompt"]),
        .library(name: "InkUI", targets: ["InkUI"])
    ],
    dependencies: [
        // The saved document is an Automerge CRDT: merges edits from several
        // devices, saves incrementally, and syncs late joiners. See M4 in the plan
        // and automerge-spike/SPIKE-RESULTS.md.
        .package(url: "https://github.com/automerge/automerge-swift", exact: "0.7.2")
    ],
    targets: [
        // MARK: - Legacy (existing working code, migrating out incrementally)
        // Re-exports InkCore so existing call sites keep compiling unchanged.
        .target(
            name: "SpiderbrainKit",
            dependencies: ["InkCore", "InkPrompt", "InkPersistence"],
            path: "Sources/SpiderbrainKit"
        ),

        // MARK: - New Clean Architecture (empty for now)

        // Domain - Pure Swift, Foundation only
        .target(
            name: "InkCore",
            dependencies: [],
            path: "Sources/InkCore"
        ),

        // Feature modules - depend only on InkCore
        .target(
            name: "InkRendering",
            dependencies: ["InkCore"],
            path: "Sources/InkRendering"
        ),

        .target(
            name: "InkInput",
            dependencies: ["InkCore"],
            path: "Sources/InkInput"
        ),

        .target(
            name: "InkSync",
            dependencies: ["InkCore"],
            path: "Sources/InkSync"
        ),

        .target(
            name: "InkPersistence",
            dependencies: [
                "InkCore",
                .product(name: "Automerge", package: "automerge-swift")
            ],
            path: "Sources/InkPersistence"
        ),

        // Talks to the Anthropic API. Separate from InkCore so the domain stays
        // free of networking; InkCore owns only the protocol.
        .target(
            name: "InkPrompt",
            dependencies: ["InkCore"],
            path: "Sources/InkPrompt"
        ),

        // Composition layer - depends on all features
        .target(
            name: "InkUI",
            dependencies: [
                "InkCore",
                "InkRendering",
                "InkInput",
                "InkSync",
                "InkPersistence"
            ],
            path: "Sources/InkUI"
        ),

        // MARK: - Tests
        // The geometry and domain tests all live in InkCoreTests now; the legacy
        // target holds only UIKit/Metal code, which needs a simulator to exercise.
        .testTarget(
            name: "InkCoreTests",
            dependencies: ["InkCore"]
        ),
        .testTarget(
            name: "InkPersistenceTests",
            dependencies: ["InkPersistence"]
        ),
        // Linking over real Bonjour on this machine: two devices played by one
        // process. Needs local network access.
        .testTarget(
            name: "LinkTests",
            dependencies: ["SpiderbrainKit"]
        )
    ]
)
