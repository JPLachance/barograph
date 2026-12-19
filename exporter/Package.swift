// swift-tools-version:5.9
import PackageDescription

// Policy: no third-party dependencies (see SECURITY.md). CI fails if any appear.
let package = Package(
    name: "barograph-exporter",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "barograph-exporter",
            path: "Sources/barograph-exporter",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .testTarget(
            name: "barograph-exporterTests",
            dependencies: ["barograph-exporter"],
            path: "Tests/barograph-exporterTests"
        ),
    ]
)
