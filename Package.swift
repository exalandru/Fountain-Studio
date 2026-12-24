// swift-tools-version: 6.0
import PackageDescription

// Pure SwiftPM, zero external dependencies. See docs/ARCHITECTURE.md.
// FountainCore holds everything testable without a window; the app is a facade over it.
let package = Package(
    name: "FountainStudio",
    defaultLocalization: "en",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "FountainCore", targets: ["FountainCore"]),
        .library(name: "FountainStore", targets: ["FountainStore"]),
        .library(name: "FountainAI", targets: ["FountainAI"]),
        .library(name: "FountainPDF", targets: ["FountainPDF"]),
        .library(name: "FountainEditor", targets: ["FountainEditor"]),
        .library(name: "FountainAppModel", targets: ["FountainAppModel"]),
        // The GUI product is NOT named `fountain`: that name is reserved for a future CLI.
        // The bundle executable is still called FountainStudio (see Makefile / Info.plist).
        .executable(name: "FountainStudioApp", targets: ["FountainStudio"]),
    ],
    targets: [
        .target(name: "FountainCore"),
        .target(name: "FountainStore", dependencies: ["FountainCore"]),
        .target(name: "FountainAI", dependencies: ["FountainCore"]),
        .target(name: "FountainPDF", dependencies: ["FountainCore"]),
        .target(name: "FountainEditor", dependencies: ["FountainCore"]),
        // GUI logic without SwiftUI; also owns the UI string catalog.
        .target(
            name: "FountainAppModel",
            dependencies: ["FountainCore"],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "FountainStudio",
            dependencies: [
                "FountainCore", "FountainStore", "FountainAI", "FountainPDF", "FountainEditor",
                "FountainAppModel",
            ],
            // PRIVACY.md and its French version are the repository's own files: the app shows them without a network.
            resources: [.copy("Resources/Fonts"), .copy("Resources/Providers"), .copy("../../PRIVACY.md"), .copy("../../PRIVACY.fr.md")]
        ),
        .testTarget(
            name: "FountainCoreTests",
            dependencies: ["FountainCore"],
            resources: [.copy("../Fixtures"), .copy("../Golden")]
        ),
        .testTarget(
            name: "FountainStoreTests",
            dependencies: ["FountainStore", "FountainCore"],
            resources: [.copy("../Fixtures")]
        ),
        .testTarget(
            name: "FountainAITests",
            dependencies: ["FountainAI", "FountainCore"],
            resources: [.copy("../Fixtures"), .copy("../Golden")]
        ),
        .testTarget(
            name: "FountainEditorTests",
            dependencies: ["FountainEditor", "FountainCore"]
        ),
        .testTarget(
            name: "FountainPDFTests",
            dependencies: ["FountainPDF", "FountainEditor", "FountainCore"]
        ),
        .testTarget(
            name: "FountainAppModelTests",
            dependencies: ["FountainAppModel", "FountainCore"],
            resources: [.copy("../Fixtures")]
        ),
        // NSDocument read / write / external edits: the app target itself, no window shown.
        .testTarget(
            name: "FountainStudioTests",
            dependencies: ["FountainStudio", "FountainAppModel", "FountainEditor", "FountainCore", "FountainStore", "FountainAI"],
            resources: [.copy("../Fixtures")]
        ),
    ]
)
