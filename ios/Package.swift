// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MobileModelRouter",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MobileModelRouter",
            targets: ["MobileModelRouter"]
        )
    ],
    targets: [
        .target(
            name: "MobileModelRouter"
        ),
        .testTarget(
            name: "MobileModelRouterTests",
            dependencies: ["MobileModelRouter"]
        )
    ]
)
