import MetricItems
import SwiftUI
import WidgetKit

package enum WidgetKind {
    package static let metric = "dev.barograph.metric"
}

@available(macOS 14, *)
struct MetricWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetKind.metric, intent: ShowMetric.self, provider: Provider()) { Sized(moment: $0) }
            .configurationDisplayName("Trend")
            .description("The last hours or days of a metric that barograph records.")
            .contentMarginsDisabled()   // MomentView has its own: see there
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@available(macOS 14, *)
private struct Sized: View {
    @Environment(\.widgetFamily) private var family
    let moment: Moment

    var body: some View {
        MomentView(moment: moment, family: family).containerBackground(.fill.tertiary, for: .widget)
    }
}

@available(macOS 14, *)
package struct Widgets: WidgetBundle {
    package init() {}
    package var body: some Widget { MetricWidget() }
}
