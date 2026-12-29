import Foundation
import MetricItems
import WidgetKit

/// Where the snapshot is: scripts/build-app.sh writes the path in the extension's
/// Info.plist, and allows the sandbox to read that folder and nothing else.
enum Source {
    static func snapshot() -> WidgetSnapshot? {
        (Bundle.main.object(forInfoDictionaryKey: "BarographSnapshot") as? String).flatMap(WidgetSnapshot.read)
    }
}

/// What one widget shows at one moment.
struct Moment: TimelineEntry {
    enum Content: Equatable {
        case waiting
        /// macOS gave no metric. Never another one in its place: that hides the problem.
        case unset
        case gone(String)
        case entry(WidgetSnapshot.Entry)
    }

    /// A widget gets new data at least once a minute. macOS may skip some.
    static let staleAfter: TimeInterval = 5 * 60

    let date: Date
    var written: Date?
    var trended: Date?
    let content: Content
    let range: WidgetRange
    let look: Look
    var isStale = false

    /// Now, then the moment when this data becomes old: no refresh is needed to look stale.
    static func timeline(_ snapshot: WidgetSnapshot?, name: String?, range: WidgetRange, look: Look, now: Date) -> [Moment] {
        guard let snapshot else { return [Moment(date: now, content: .waiting, range: range, look: look)] }
        let entry = snapshot.entries.first { $0.name == name }
        let content: Content = entry.map(Content.entry) ?? name.map(Content.gone) ?? .unset
        // The rows of a top list are read with the trends, not with the values.
        let isList = entry?.rows != nil
        let read = isList ? snapshot.trended : snapshot.written
        let old = read + staleAfter + (isList ? WidgetSchedule.interval : 0)
        let fresh = Moment(date: now, written: read, trended: snapshot.trended, content: content, range: range, look: look)
        let stale = Moment(date: max(now, old), written: read, trended: snapshot.trended, content: content,
                           range: range, look: look, isStale: true)
        return stale.date > now ? [fresh, stale] : [stale]
    }
}

@available(macOS 14, *)
struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Moment { .sample }

    /// The gallery shows made-up data: nobody chose to put the real one there.
    func snapshot(for intent: ShowMetric, in context: Context) async -> Moment {
        context.isPreview ? .sample : moments(intent)[0]
    }

    func timeline(for intent: ShowMetric, in context: Context) async -> Timeline<Moment> {
        // The app asks for a reload with each snapshot. An hour is only for when that is lost.
        Timeline(entries: moments(intent), policy: .after(.now + 3600))
    }

    private func moments(_ intent: ShowMetric) -> [Moment] {
        Moment.timeline(Source.snapshot(), name: intent.metric, range: WidgetRange(title: intent.range), look: Look(title: intent.style), now: .now)
    }
}

extension Moment {
    static var sample: Moment {
        let wave = (0..<WidgetRange.points).map { Optional(24 + 14 * sin(Double($0) / 7) + 5 * sin(Double($0) / 2.3)) }
        return Moment(date: .now, written: .now,
                      content: .entry(.init(name: "CPU", unit: .percent, dashboard: .overview, value: 31, trends: [.day: wave])),
                      range: .day, look: .sparkline)
    }
}
