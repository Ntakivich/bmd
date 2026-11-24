// swift-tools-version: 6.0
import PackageDescription

// The app's code. `scripts/build-app.sh` wraps the built executable into bmd.app
// (Info.plist, entitlements, resources); an Xcode project is only needed for App Store upload.
let package = Package(
    name: "bmd",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../Packages/BMDCore")],
    targets: [
        .executableTarget(name: "bmd", dependencies: ["BMDCore"], path: "Sources/bmd")
    ]
)
