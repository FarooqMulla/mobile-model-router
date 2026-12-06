// swift-tools-version: 6.0
import PackageDescription

// Root manifest so the package can be added by URL with Swift Package Manager.
// The sources live in ios/; ios/Package.swift is kept for local development there.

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
            name: "MobileModelRouter",
            path: "ios/Sources/MobileModelRouter"
        ),
        .testTarget(
            name: "MobileModelRouterTests",
            dependencies: ["MobileModelRouter"],
            path: "ios/Tests/MobileModelRouterTests"
        )
    ]
)
