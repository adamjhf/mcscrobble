// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ScrobbleCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ScrobbleCore", targets: ["ScrobbleCore"]),
    ],
    targets: [
        .target(name: "ScrobbleCore"),
        .testTarget(name: "ScrobbleCoreTests", dependencies: ["ScrobbleCore"]),
    ]
)
