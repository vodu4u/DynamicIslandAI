// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AIIsland",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "AIIsland",
            path: "Sources/AIIsland",
            swiftSettings: [.defaultIsolation(MainActor.self)]
        )
    ]
)
