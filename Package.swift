// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "swift-xz",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(name: "XZ", targets: ["XZ"]),
    ],
    targets: [
        .target(
            name: "XZ",
            path: "Sources/XZ"
        ),
        .testTarget(
            name: "XZTests",
            dependencies: ["XZ"],
            path: "Tests/XZTests"
        ),
    ]
)
