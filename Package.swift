// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "tellyou",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "tellyou", path: "Sources/tellyou")
    ]
)
