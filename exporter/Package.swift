// swift-tools-version:5.9
import PackageDescription

// Policy: no third-party dependencies (see SECURITY.md). CI fails if any appear.
var targets: [Target] = [
    // Shared by our programs: the push to VictoriaMetrics, the password file, label escaping.
    .target(name: "BarographCore", path: "Sources/BarographCore"),
    // Claude Code usage: an OTLP receiver on 127.0.0.1 or a session-file reader.
    // A user agent, never root.
    .executableTarget(
        name: "barograph-usage",
        dependencies: ["BarographCore"],
        path: "Sources/barograph-usage"
    ),
    // Which metrics to show and what they read, without any interface.
    .target(name: "MetricItems", dependencies: ["BarographCore"], path: "Sources/MetricItems"),
    // What to ask the controller of the fans, and what its answers mean, without the connection to it.
    .target(name: "Fans", path: "Sources/Fans"),
    .testTarget(name: "FansTests", dependencies: ["Fans"], path: "Tests/FansTests"),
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

// These need macOS's own frameworks. Linux builds and tests the rest (scripts/tests/linux-swift.sh).
#if os(macOS)
targets += [
    .executableTarget(
        name: "barograph-exporter",
        dependencies: ["BarographCore", "Fans"],
        path: "Sources/barograph-exporter",
        linkerSettings: [.linkedFramework("IOKit")]
    ),
    // The menu bar view (AppKit). A user agent, never root.
    .executableTarget(
        name: "barograph-menubar",
        dependencies: ["BarographCore", "MetricItems"],
        path: "Sources/barograph-menubar"
    ),
    // The desktop widgets (WidgetKit): what they show, then the extension, which macOS
    // starts in a sandbox. Xcode gives an extension the same entry point.
    .target(name: "MetricWidgets", dependencies: ["MetricItems"], path: "Sources/MetricWidgets"),
    .executableTarget(
        name: "barograph-widget",
        dependencies: ["MetricWidgets"],
        path: "Sources/barograph-widget",
        linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
    ),
    .testTarget(
        name: "MetricWidgetsTests",
        dependencies: ["MetricItems", "MetricWidgets"],
        path: "Tests/MetricWidgetsTests"
    ),
    .testTarget(
        name: "barograph-exporterTests",
        dependencies: ["barograph-exporter", "BarographCore", "Fans"],
        path: "Tests/barograph-exporterTests"
    ),
]
#endif

let package = Package(name: "barograph-exporter", platforms: [.macOS(.v13)], targets: targets)
