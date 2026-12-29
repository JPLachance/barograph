import BarographCore
import Foundation

/// Reads from VictoriaMetrics all that the widgets can show.
package struct SnapshotBuilder: Sendable {
    package typealias Series = VictoriaMetrics.Series
    package typealias Query = @Sendable (String) -> Result<[Series], PushError>
    package typealias RangeQuery = @Sendable (_ promql: String, _ start: Int, _ end: Int, _ step: Int) -> Result<[Series], PushError>

    private let reader: MetricReader
    private let query: Query
    private let rangeQuery: RangeQuery
    private let patience: TimeInterval
    private let lookback: Int

    /// `patience`: seconds after which nothing more is asked. `lookback`: seconds after
    /// which a value is no longer recent.
    package init(reader: MetricReader, lookback: Int, patience: TimeInterval = 60, query: @escaping Query, rangeQuery: @escaping RangeQuery) {
        (self.reader, self.lookback, self.patience, self.query, self.rangeQuery) = (reader, lookback, patience, query, rangeQuery)
    }

    /// The snapshot, or nil unless barograph records right now: VictoriaMetrics is down, or
    /// the Mac just woke. The last snapshot is then worth more, and it shows its age.
    package func build(_ items: [Item], names: Bool, now: Date = Date()) -> WidgetSnapshot? {
        guard isRecording else { return nil }
        let deadline = Date() + patience
        let readings = reader.current(items.map(\.metric))

        let lists = names ? TopList.allCases : []
        let titles = WidgetSnapshot.names(items.map(\.metric.label) + lists.map(\.title))

        var entries = zip(zip(items, titles), readings).map { pair, reading in
            let (item, name) = pair
            var entry = WidgetSnapshot.Entry(name: name, unit: item.metric.unit, dashboard: item.dashboard)
            entry.show(reading)
            for range in WidgetRange.allCases where Date() < deadline {
                entry.trends[range] = trend(item.metric, range, now)
                if Date() < deadline { entry.averages[range] = average(item.metric, range) }
            }
            return entry
        }
        for (list, name) in zip(lists, titles.dropFirst(items.count)) {
            var rows: [WidgetRange: [WidgetSnapshot.Row]] = [:]
            for range in TopList.ranges where Date() < deadline { rows[range] = top(list, range) }
            entries.append(.init(name: name, unit: list.unit, dashboard: .processes, rows: rows))
        }
        return WidgetSnapshot(written: now, entries: entries)
    }

    /// Two recent measurements: a speed, such as the network's, needs both.
    private var isRecording: Bool {
        guard case .success(let series) = query("count_over_time(barograph_memory_used_bytes[\(lookback)s]) >= 2") else { return false }
        return !series.isEmpty
    }

    /// The average of each step, or nil when it could not be read or is not one series.
    private func trend(_ metric: Metric, _ range: WidgetRange, _ now: Date) -> [Double?]? {
        let end = Int(now.timeIntervalSince1970), start = end - range.seconds + range.step
        let averages = "avg_over_time((\(metric.query)\n)[\(range.step)s:\(range.resolution)])"
        guard case .success(let series) = rangeQuery("limitk(2, (\(averages)\n))", start, end, range.step),
              series.count <= 1 else { return nil }
        var points = [Double?](repeating: nil, count: WidgetRange.points)
        for sample in series.first?.samples ?? [] {
            let index = Int(((sample.time - Double(start)) / Double(range.step)).rounded())
            if points.indices.contains(index) { points[index] = sample.value }
        }
        return points
    }

    private func average(_ metric: Metric, _ range: WidgetRange) -> Double? {
        let average = "avg_over_time((\(metric.query)\n)[\(range.rawValue):\(range.resolution)])"
        guard case .success(let series) = query("limitk(2, (\(average)\n))"), series.count == 1 else { return nil }
        return series[0].samples.last?.value
    }

    private func top(_ list: TopList, _ range: WidgetRange) -> [WidgetSnapshot.Row]? {
        guard case .success(let series) = query(list.query(range)) else { return nil }
        let rows = series.compactMap { one in
            one.samples.last.map { WidgetSnapshot.Row(name: one.labels["app"] ?? "unknown", value: $0.value) }
        }
        return Array(rows.sorted { $0.value > $1.value }.prefix(TopList.rows))
    }
}
