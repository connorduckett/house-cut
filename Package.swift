// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "HouseCut",
    platforms: [.macOS(.v26)],
    targets: [
        // MP3 encoder (LAME, LGPL). The static library is in Vendor/lame.
        .target(name: "CLame", path: "Sources/CLame", linkerSettings: [.unsafeFlags(["-L\(Context.packageDirectory)/Vendor/lame"]), .linkedLibrary("mp3lame")]),
        // Everything except the interface: project model, editing, rendering, AI tools, export.
        .target(name: "HouseCutKit", dependencies: ["CLame"], path: "Sources/HouseCutKit"),
        .executableTarget(name: "HouseCut", dependencies: ["HouseCutKit"], path: "Sources/HouseCut"),
        // End-to-end checks on generated media: `scripts/test.sh`
        .executableTarget(name: "Checks", dependencies: ["HouseCutKit"], path: "Sources/Checks"),
    ],
    swiftLanguageModes: [.v5]
)
