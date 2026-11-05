// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "DriveHarbor", platforms: [.macOS(.v13)],
    products: [.executable(name: "DriveHarbor", targets: ["DriveHarbor"])],
    targets: [
        .target(name: "HarborCore"),
        .executableTarget(name: "DriveHarbor", dependencies: ["HarborCore"]),
        .testTarget(name: "HarborCoreTests", dependencies: ["HarborCore"]),
        .testTarget(name: "DriveHarborTests", dependencies: ["DriveHarbor"])
    ]
)
