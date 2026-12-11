// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "swift-tar",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(name: "Tar", targets: ["Tar"]),
    ],
    targets: [
        .target(
            name: "Tar",
            path: "Sources/Tar"
        ),
        .testTarget(
            name: "TarTests",
            dependencies: ["Tar"],
            path: "Tests/TarTests"
        ),
    ]
)
