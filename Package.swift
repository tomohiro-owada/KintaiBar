// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KintaiBar",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "KintaiBar",
            path: "Sources/KintaiBar"
        )
    ]
)
