// swift-tools-version:5.9
import PackageDescription

// Policy: no third-party dependencies (see SECURITY.md). CI fails if any appear.
let package = Package(
    name: "barograph-exporter",
    platforms: [.macOS(.v13)],
    targets: [
        // Shared by both programs: the push to VictoriaMetrics, the password file, label escaping.
        .target(name: "BarographCore", path: "Sources/BarographCore"),
        .executableTarget(
            name: "barograph-exporter",
            dependencies: ["BarographCore"],
            path: "Sources/barograph-exporter",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        // Claude Code usage: an OTLP receiver on 127.0.0.1 or a session-file reader.
        // A user agent, never root.
        .executableTarget(
            name: "barograph-usage",
            dependencies: ["BarographCore"],
            path: "Sources/barograph-usage"
        ),
        // Which metrics to show and what they read, without any interface.
        .target(name: "MetricItems", dependencies: ["BarographCore"], path: "Sources/MetricItems"),
        // The menu bar view (AppKit). A user agent, never root.
        .executableTarget(
            name: "barograph-menubar",
            dependencies: ["BarographCore", "MetricItems"],
            path: "Sources/barograph-menubar"
        ),
        .testTarget(
            name: "barograph-exporterTests",
            dependencies: ["barograph-exporter", "BarographCore"],
            path: "Tests/barograph-exporterTests"
        ),
        .testTarget(
            name: "barograph-usageTests",
            dependencies: ["barograph-usage", "BarographCore"],
            path: "Tests/barograph-usageTests"
        ),
        .testTarget(
            name: "MetricItemsTests",
            dependencies: ["BarographCore", "MetricItems"],
            path: "Tests/MetricItemsTests"
        ),
    ]
)
