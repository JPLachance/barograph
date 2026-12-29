import Foundation

/// When to read the trends again. The values between come from the menu bar's own readings.
/// Read also while no widget is placed, so that a new widget has data at once.
package struct WidgetSchedule: Sendable {
    /// Seconds between two readings: less than a step of the shortest trend.
    package static let interval: TimeInterval = 5 * 60

    /// The last try, and how many failed since the last one that did not.
    private var tried: (at: Date, items: [Item])?
    private var failures = 0

    package init() {}

    /// At once for a new list, but only once: a list that fails waits like any other.
    package func isDue(_ items: [Item], now: Date) -> Bool {
        guard let tried, tried.items == items else { return true }
        // Also when the clock went back: a wrong clock must not stop the widgets.
        return now < tried.at || now.timeIntervalSince(tried.at) >= wait
    }

    package mutating func wrote(_ items: [Item], now: Date) { (tried, failures) = ((now, items), 0) }
    package mutating func failed(_ items: [Item], now: Date) { (tried, failures) = ((now, items), failures + 1) }

    /// After a failure: 15 seconds, then 30, and so on. At login, VictoriaMetrics may start last.
    private var wait: TimeInterval {
        failures == 0 ? Self.interval : min(Self.interval, 15 * pow(2, Double(min(failures, 10) - 1)))
    }
}
