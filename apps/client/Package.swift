// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Keymote",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "KeymoteDownloads", targets: ["KeymoteDownloads"]),
        .library(name: "KeymoteDotMatrix", targets: ["KeymoteDotMatrix"]),
        .library(name: "SriVibeCore", targets: ["SriVibeCore"]),
        .executable(name: "Keymote", targets: ["SriVibe"])
    ],
    targets: [
        .target(name: "KeymoteDownloads"),
        .target(name: "KeymoteASR", dependencies: ["KeymoteDownloads"]),
        .target(name: "SriVibeCore", dependencies: ["KeymoteASR"]),
        .target(name: "KeymoteDotMatrix"),
        .executableTarget(name: "SriVibe", dependencies: ["SriVibeCore", "KeymoteDotMatrix", "KeymoteASR", "KeymoteDownloads"]),
        .testTarget(name: "KeymoteDownloadsTests", dependencies: ["KeymoteDownloads", "KeymoteASR"]),
        .testTarget(name: "KeymoteASRTests", dependencies: ["KeymoteASR"]),
        .testTarget(name: "SriVibeCoreTests", dependencies: ["SriVibeCore"]),
        .testTarget(name: "SriVibeTests", dependencies: ["SriVibe", "KeymoteDotMatrix"])
    ]
)
