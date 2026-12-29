import Foundation

/// The dashboards that a widget can open. The raw value is what `barograph open` takes.
package enum Dashboard: String, Codable, Sendable {
    case overview, processes, claude
}

/// Where a click on a widget leads. macOS hands the link to the menu bar app. Another
/// program can send one too, so it can only name a dashboard and a range of ours.
package struct WidgetLink: Equatable, Sendable {
    static let scheme = "barograph-widget"
    package let dashboard: Dashboard
    package let range: WidgetRange

    package init(_ dashboard: Dashboard, _ range: WidgetRange) { (self.dashboard, self.range) = (dashboard, range) }

    package init?(_ url: URL) {
        guard url.scheme == Self.scheme, let host = url.host, let dashboard = Dashboard(rawValue: host),
              url.pathComponents.count == 2, let range = WidgetRange(rawValue: url.lastPathComponent) else { return nil }
        self.init(dashboard, range)
    }

    package var url: URL { URL(string: "\(Self.scheme)://\(dashboard.rawValue)/\(range.rawValue)")! }
}
