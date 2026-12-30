// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Keymote",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "KeymoteDotMatrix", targets: ["KeymoteDotMatrix"]),
        .library(name: "SriVibeCore", targets: ["SriVibeCore"]),
        .executable(name: "Keymote", targets: ["SriVibe"])
    ],
    targets: [
        .target(name: "KeymoteASR"),
        .target(name: "SriVibeCore", dependencies: ["KeymoteASR"]),
        .target(name: "KeymoteDotMatrix"),
        .executableTarget(name: "SriVibe", dependencies: ["SriVibeCore", "KeymoteDotMatrix", "KeymoteASR"]),
        .testTarget(name: "KeymoteASRTests", dependencies: ["KeymoteASR"]),
        .testTarget(name: "SriVibeCoreTests", dependencies: ["SriVibeCore"]),
        .testTarget(name: "SriVibeTests", dependencies: ["SriVibe", "KeymoteDotMatrix"])
    ]
)
