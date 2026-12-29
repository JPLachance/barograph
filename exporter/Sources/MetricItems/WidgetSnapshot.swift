import Foundation

/// How far back a widget looks. The raw value is the name in the snapshot, in a
/// widget's link and in Grafana's time range.
package enum WidgetRange: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable {
    case sixHours = "6h", day = "24h", week = "7d", month = "30d"

    /// Points in a trend, whatever the range: about what a small widget can show.
    package static let points = 60

    package var seconds: Int {
        switch self {
        case .sixHours: return 6 * 3600
        case .day: return 24 * 3600
        case .week: return 7 * 24 * 3600
        case .month: return 30 * 24 * 3600
        }
    }

    /// Seconds from one point to the next.
    package var step: Int { seconds / Self.points }

    /// How often the query is evaluated inside one step: a long range asks less often.
    var resolution: String { seconds > 24 * 3600 ? "5m" : "1m" }

    package var title: String {
        switch self {
        case .sixHours: return "6 hours"
        case .day: return "24 hours"
        case .week: return "7 days"
        case .month: return "30 days"
        }
    }
}

/// What the widgets can show: a copy of a small part of the history, in one file
/// that the menu bar app replaces and the widgets only read.
package struct WidgetSnapshot: Codable, Equatable, Sendable {
    /// Raised when an older widget could misread the file.
    static let version = 1
    /// More than 20 items can need. A larger file is not ours.
    static let maxBytes = 1 << 20

    package struct Entry: Codable, Equatable, Sendable {
        /// What the widget shows, and what a placed widget remembers.
        package let name: String
        package let unit: MetricUnit
        package let dashboard: Dashboard
        /// The value when the snapshot was written, or nil without recent data.
        package var value: Double?
        /// Why the value could not be read.
        package var problem: String?
        /// The average of each step, oldest first; nil where nothing was recorded. A range
        /// that could not be read is not there.
        package var trends: [WidgetRange: [Double?]] = [:]
        /// The average of the whole range. Not the average of the steps: a step in which the
        /// Mac slept most of the time would count as much as a full one.
        package var averages: [WidgetRange: Double] = [:]
        /// For a top list instead of a metric: its rows, largest first.
        package var rows: [WidgetRange: [Row]]?

        package init(name: String, unit: MetricUnit, dashboard: Dashboard, value: Double? = nil,
                     problem: String? = nil, trends: [WidgetRange: [Double?]] = [:],
                     averages: [WidgetRange: Double] = [:], rows: [WidgetRange: [Row]]? = nil) {
            (self.name, self.unit, self.dashboard) = (name, unit, dashboard)
            (self.value, self.problem, self.trends, self.averages, self.rows) = (value, problem, trends, averages, rows)
        }

        mutating func show(_ reading: Reading) {
            (value, problem) = (nil, nil)
            switch reading {
            case .value(let new): value = new
            case .noData: break
            case .failed(let why): problem = why
            }
        }

        /// What a widget writes for the value: the same as the menu bar.
        var text: String { problem ?? value.map(unit.format) ?? "" }
    }

    package struct Row: Codable, Equatable, Sendable {
        package let name: String
        package let value: Double
        package init(name: String, value: Double) { (self.name, self.value) = (name, value) }
    }

    package var version = Self.version
    /// When the values were read.
    package let written: Date
    /// When the trends were read, which happens less often.
    package let trended: Date
    package let entries: [Entry]

    package init(written: Date, trended: Date? = nil, entries: [Entry]) {
        (self.written, self.trended, self.entries) = (written, trended ?? written, entries)
    }

    /// The same trends with newer values: `readings` are of the first entries, in their order.
    package func with(_ readings: [Reading], at now: Date) -> WidgetSnapshot {
        var entries = entries
        for (index, reading) in readings.enumerated() where entries.indices.contains(index) { entries[index].show(reading) }
        return WidgetSnapshot(written: now, trended: trended, entries: entries)
    }

    /// Whether a widget would look different. Drawing costs energy, so the same numbers are
    /// drawn again only once a minute, for the time under them.
    package func isNews(after last: WidgetSnapshot?) -> Bool {
        guard let last, last.trended == trended, written >= last.written, written.timeIntervalSince(last.written) < 60 else { return true }
        return entries.map(\.text) != last.entries.map(\.text)
    }

    /// A name of its own for each label. It survives a change of order, of query or of unit;
    /// only a second item with the same label gets a number.
    package static func names(_ labels: [String]) -> [String] {
        var used: Set<String> = [], given = Set(labels)   // a number never takes the label of another item
        return labels.map { label in
            var name = label, number = 2
            guard !used.insert(label).inserted else { return label }
            repeat { (name, number) = ("\(label) (\(number))", number + 1) } while !given.insert(name).inserted
            return name
        }
    }

    /// The snapshot in a file, or nil when there is none that this version can read.
    package static func read(_ path: String) -> WidgetSnapshot? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let snapshot = try? decoder.decode(Self.self, from: data), snapshot.version == version else { return nil }
        return snapshot
    }

    /// Replaces the file in one step: a widget never sees half of it.
    package func write(_ path: String) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(self).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

extension Item {
    var dashboard: Dashboard { self == .builtIn(.claude) ? .claude : .overview }
}
