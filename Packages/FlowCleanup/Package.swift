// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FlowCleanup",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "FlowCleanup", targets: ["FlowCleanup"]),
    ],
    targets: [
        .target(name: "FlowCleanup"),
        .testTarget(name: "FlowCleanupTests", dependencies: ["FlowCleanup"]),
    ]
)
