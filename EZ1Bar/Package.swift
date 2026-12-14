// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EZ1Bar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "EZ1Bar", path: "Sources", linkerSettings: [.linkedLibrary("sqlite3")])
    ]
)
