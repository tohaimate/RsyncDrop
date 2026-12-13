// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "RsyncDrop",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "RsyncDrop",
            path: "Sources/RsyncDrop",
            swiftSettings: [.enableUpcomingFeature("BareSlashRegexLiterals")]
        ),
    ]
)
