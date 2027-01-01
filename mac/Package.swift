// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Gaugewell",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "Gaugewell", targets: ["GaugewellApp"])],
    targets: [
        .target(name: "UsageCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "GaugewellApp", dependencies: ["UsageCore"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
