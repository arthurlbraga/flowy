// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Flowy",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Flowy", targets: ["Flowy"]),
        .library(name: "FlowyCore", targets: ["FlowyCore"])
    ],
    targets: [
        .executableTarget(
            name: "Flowy",
            dependencies: ["FlowyCore"]
        ),
        .target(name: "FlowyCore"),
        .testTarget(
            name: "FlowyCoreTests",
            dependencies: ["FlowyCore"]
        )
    ]
)
