// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WattBar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "wattbar", targets: ["wattbar"]),
        .executable(name: "WattBarApp", targets: ["WattBarApp"]),
    ],
    targets: [
        // Devices, storage and energy math, shared by the CLI and the app.
        .target(name: "WattCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "wattbar", dependencies: ["WattCore"]),
        .executableTarget(name: "WattBarApp", dependencies: ["WattCore"]),
        .testTarget(name: "WattCoreTests", dependencies: ["WattCore"]),
    ]
)
