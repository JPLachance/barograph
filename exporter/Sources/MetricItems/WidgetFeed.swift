import Foundation

/// Joins the last trends with the last readings of the menu bar: what the widgets show next.
package struct WidgetFeed: Sendable {
    private var history: (items: [Item], snapshot: WidgetSnapshot)?
    private var latest: (items: [Item], readings: [Reading], at: Date)?
    /// What the widgets show now.
    private var published: WidgetSnapshot?

    package init() {}

    package mutating func trended(_ items: [Item], _ snapshot: WidgetSnapshot) { history = (items, snapshot) }
    package mutating func read(_ items: [Item], _ readings: [Reading], at now: Date) { latest = (items, readings, now) }

    /// The next snapshot, or nil when the widgets would look the same. Also nil when the trends
    /// and the readings are of different lists: the list can change while the trends are read.
    package mutating func next() -> WidgetSnapshot? {
        guard let history, let latest, history.items == latest.items else { return nil }
        let snapshot = history.snapshot.with(latest.readings, at: latest.at)
        guard snapshot.isNews(after: published) else { return nil }
        published = snapshot
        return snapshot
    }
}
