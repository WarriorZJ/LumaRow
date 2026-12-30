// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LumaRow",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "LumaRow",
            path: "Sources/LumaRow"
        )
    ]
)
