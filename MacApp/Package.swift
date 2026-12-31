// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AndroidConnect",
    platforms: [.macOS(.v13)],
    targets: [
        // Everything that talks to the phone. No interface code, so it can be tested on its own.
        .target(name: "BridgeCore"),
        .executableTarget(name: "AndroidConnect", dependencies: ["BridgeCore"]),
        // Drives BridgeCore against a pretend phone: bash scripts/test_mac_link.sh
        .executableTarget(name: "LinkTest", dependencies: ["BridgeCore"]),
    ]
)
