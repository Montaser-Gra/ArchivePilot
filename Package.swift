// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ArchivePilot",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ArchivePilot", targets: ["ArchivePilot"])],
    targets: [
        .executableTarget(
            name: "ArchivePilot",
            path: "Sources/ArchivePilot"
        )
    ]
)
