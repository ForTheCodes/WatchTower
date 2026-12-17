// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WatchTower",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "WatchTower",
            path: "Sources/WatchTower"
        )
    ]
)
