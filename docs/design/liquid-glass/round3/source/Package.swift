// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "Mock", platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "Mock", path: "Sources/Mock",
        linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("CoreAudio"), .linkedFramework("CoreWLAN")])])
