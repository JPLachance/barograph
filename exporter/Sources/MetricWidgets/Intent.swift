import AppIntents
import MetricItems

// What "Edit Widget" offers. Xcode describes these types to macOS in a file that it
// generates; without Xcode, config/widget/Metadata.appintents is that file.
// IntentTests fails when the two disagree.
//
// Each setting is plain text, on purpose. macOS looks up an AppEntity or an AppEnum through
// a service that refuses an app without an Apple Team ID, and the widget then gets no
// setting at all. scripts/tests/widget-settings.swift checks that the settings arrive.

@available(macOS 14, *)
package struct ShowMetric: WidgetConfigurationIntent {
    package static let title: LocalizedStringResource = "Show a metric"

    @Parameter(title: "Metric", inputOptions: nil, optionsProvider: Metrics()) package var metric: String?
    @Parameter(title: "Range", inputOptions: nil, optionsProvider: Ranges()) package var range: String?
    @Parameter(title: "Style", inputOptions: nil, optionsProvider: Styles()) package var style: String?

    package init() {}
}

/// The names in the shared list, then the top lists.
@available(macOS 14, *)
struct Metrics: DynamicOptionsProvider {
    func results() async -> [String] { Self.all() }
    func defaultResult() async -> String? { Self.all().first }

    /// The default items until the first snapshot exists.
    static func all(_ snapshot: WidgetSnapshot? = Source.snapshot()) -> [String] {
        snapshot?.entries.map(\.name) ?? WidgetSnapshot.names(ItemsFile.defaults.map(\.metric.label))
    }
}

@available(macOS 14, *)
struct Ranges: DynamicOptionsProvider {
    func results() async -> [String] { WidgetRange.allCases.map(\.title) }
    func defaultResult() async -> String? { WidgetRange.usual.title }
}

@available(macOS 14, *)
struct Styles: DynamicOptionsProvider {
    func results() async -> [String] { Look.allCases.map(\.rawValue) }
    func defaultResult() async -> String? { Look.sparkline.rawValue }
}

extension WidgetRange {
    static let usual = WidgetRange.day
    init(title: String?) { self = Self.allCases.first { $0.title == title } ?? .usual }
}

enum Look: String, CaseIterable {
    case sparkline = "Value and trend", chart = "Chart", usual = "Value and average"

    init(title: String?) { self = title.flatMap(Look.init) ?? .sparkline }
}
