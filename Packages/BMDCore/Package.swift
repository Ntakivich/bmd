// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BMDCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BMDCore", targets: ["BMDCore"]),
        .executable(name: "bmd-scan", targets: ["bmd-scan"]),
    ],
    targets: [
        .target(name: "BMDCore", resources: [.process("Resources")]),
        .executableTarget(name: "bmd-scan", dependencies: ["BMDCore"]),
        .executableTarget(name: "bmd-watch", dependencies: ["BMDCore"]),
        .testTarget(name: "BMDCoreTests", dependencies: ["BMDCore"]),
    ]
)
