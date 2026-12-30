// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClaudeManager",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "ClaudeManager", targets: ["ClaudeManagerApp"])],
    targets: [
        .target(name: "UsageCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "ClaudeManagerApp", dependencies: ["UsageCore"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
