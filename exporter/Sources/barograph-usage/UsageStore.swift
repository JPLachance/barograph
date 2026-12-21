import BarographCore
import Foundation

/// Cumulative counters and histograms, kept in memory and pushed to
/// VictoriaMetrics as Prometheus counters. A restart starts them from zero,
/// which `increase()` reads as a counter reset, as for any exporter.
///
/// Every label value comes from Claude Code, or from files any program running
/// as the user can write, so the store is bounded: at most
/// `maxSeriesPerFamily` label sets per metric (the rest are counted under
/// `_other`), at most `maxNewSessionsPerDay` session ids a day, and label
/// values cut to `maxLabelLength` characters with control characters replaced.
/// A series that has not changed for `idleSeconds` is forgotten, so its slot
/// frees up; if it comes back it starts from zero again, which reads as a reset.
///
/// A new series is written as 0 once before its value. VictoriaMetrics'
/// `increase()` ignores a series' first sample when it is large, and most
/// series are new (each session, model and tool makes its own), so without the
/// 0 the dashboard would drop most of a short session's tokens and cost.
final class UsageStore {
    static let maxSeriesPerFamily = 2000
    static let maxNewSessionsPerDay = 200
    static let maxLabelLength = 128
    static let idleSeconds: Double = 24 * 3600

    private struct Key: Hashable {
        let name: String
        let labels: [String]   // label names and values, alternating, in the caller's order
    }
    private struct Series {
        var value: Double
        var changed: Double
        var written = false   // false until the 0 that starts it has been written
    }

    /// A gauge is written while it keeps changing, and for this long after.
    static let gaugeSeconds: Double = 15 * 60

    private let lock = NSLock()
    private var series: [Key: Series] = [:]
    private var gauges: [Key: (value: Double, changed: Double)] = [:]
    private var familySize: [String: Int] = [:]
    private var sessionDay = ""
    private var sessionsToday: Set<String> = []
    private(set) var foldedSamples: Double = 0

    // MARK: History (importing past sessions)

    /// While past sessions are imported, every change is also kept by minute, so
    /// that each series can be written at the times its value changed rather
    /// than all at once. Bounded: past `maxHistoryPoints`, a change joins the
    /// series' kept minute nearest before it (else the first after it), so the
    /// totals stay exact and only the times coarsen; a series seen for the first
    /// time still gets its one minute (series are bounded by `maxSeriesPerFamily`);
    /// a gauge's slot takes the value of the latest change it has seen.
    static let historyStep: Double = 60
    static let maxHistoryPoints = 6_000_000
    private struct Trace {
        var minutes: [Int64] = []
        var values: [Double] = []   // counters: change in that minute; gauges: last value
        var gauge = false
        var at: [Double] = []   // gauges: the time of each kept value (files come in any order, so the latest wins)
    }
    private var history: [Key: Trace]?
    private var historyPoints = 0
    private var historyLimit = UsageStore.maxHistoryPoints
    private(set) var historyCoarsened = 0

    /// Starts keeping every change by minute (`writeHistory`).
    func keepHistory(limit: Int = UsageStore.maxHistoryPoints) {
        lock.lock(); defer { lock.unlock() }
        history = [:]
        historyLimit = min(limit, Self.maxHistoryPoints)
    }

    private func traceLocked(_ key: Key, _ value: Double, now: Double, gauge: Bool) {
        guard history != nil else { return }
        let minute = Int64((now / Self.historyStep).rounded(.down))
        var t = history![key] ?? Trace(gauge: gauge)
        // A gauge's value replaces a kept one only if it is newer, to the second:
        // files come in any order, so an older value can arrive after a newer one.
        func keep(_ i: Int) {
            if !gauge { t.values[i] += value } else if now >= t.at[i] { t.values[i] = value; t.at[i] = now }
        }
        if let last = t.minutes.last, last == minute {
            keep(t.minutes.count - 1)
        } else if historyPoints < historyLimit || t.minutes.isEmpty {
            t.minutes.append(minute)
            t.values.append(value)
            if gauge { t.at.append(now) }
            historyPoints += 1
        } else {
            // Past the limit (files come in any order, so search the series' minutes).
            historyCoarsened += 1
            keep(Self.nearestSlot(t.minutes, minute))
        }
        history![key] = t
    }

    /// Where a change past the limit goes: the latest kept minute at or before
    /// it, else the earliest kept minute.
    static func nearestSlot(_ minutes: [Int64], _ minute: Int64) -> Int {
        var before: Int?, first = 0
        for (i, m) in minutes.enumerated() {
            if m <= minute, before.map({ m > minutes[$0] }) ?? true { before = i }
            if m < minutes[first] { first = i }
        }
        return before ?? first
    }

    /// Writes the kept history, one series after another: for a counter a 0 the
    /// minute before its first change, then its running total at each minute it
    /// changed, preceded by the total before it when the minute before had none
    /// (so `increase()` over any window finds the value the change started
    /// from); for a gauge its value at each minute. `flush` receives the samples
    /// in pieces of about `chunkBytes` and returns false to stop.
    @discardableResult
    func writeHistory(chunkBytes: Int, _ flush: (MetricSink) -> Bool) -> (series: Int, samples: Int, ok: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard let history else { return (0, 0, true) }
        let step = Int64(Self.historyStep * 1000)
        var sink = MetricSink(timestampMs: 0)
        var series = 0, samples = 0
        for (key, t) in history.sorted(by: { $0.key.name == $1.key.name ? $0.key.labels.lexicographicallyPrecedes($1.key.labels) : $0.key.name < $1.key.name }) {
            var pairs: [(String, String)] = []
            var it = key.labels.makeIterator()
            while let k = it.next(), let v = it.next() { pairs.append((k, v)) }
            // Files are read one after another, so a series' minutes come out of order.
            // A gauge's minute seen twice keeps its latest value (by time, not by order of reading).
            var merged: [(Int64, Double)] = []
            let order = t.minutes.indices.sorted { (t.minutes[$0], t.gauge ? t.at[$0] : 0, $0) < (t.minutes[$1], t.gauge ? t.at[$1] : 0, $1) }
            for (m, v) in order.map({ (t.minutes[$0], t.values[$0]) }) {
                if let last = merged.last, last.0 == m {
                    merged[merged.count - 1].1 = t.gauge ? v : last.1 + v
                } else {
                    merged.append((m, v))
                }
            }
            series += 1
            var total = 0.0
            var previous: Int64?
            for (m, v) in merged {
                let ms = m * step
                if t.gauge {
                    sink.add(key.name, v, pairs, timestampMs: ms)
                    samples += 1
                    continue
                }
                if previous != m - 1 {
                    sink.add(key.name, total, pairs, timestampMs: ms - step)
                    samples += 1
                }
                total += v
                sink.add(key.name, total, pairs, timestampMs: ms)
                samples += 1
                previous = m
            }
            // Back to 0 just after the last change: the live counter that follows
            // starts again from 0, and without this VictoriaMetrics would count
            // only what it grew past the imported total.
            if !t.gauge, let last = previous {
                sink.add(key.name, 0, pairs, timestampMs: last * step + 1)
                samples += 1
            }
            if sink.bytes >= chunkBytes {
                guard flush(sink) else { return (series, samples, false) }
                sink = MetricSink(timestampMs: 0)
            }
        }
        if !sink.lines.isEmpty, !flush(sink) { return (series, samples, false) }
        return (series, samples, true)
    }

    /// The minutes at which anything changed (for the collector's own series).
    func historyMinutes() -> [Int64] {
        lock.lock(); defer { lock.unlock() }
        var all = Set<Int64>()
        for t in (history ?? [:]).values { all.formUnion(t.minutes) }
        return all.sorted()
    }

    /// The kept history's total over every series of a counter.
    func historySum(_ name: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return Int((history ?? [:]).filter { $0.key.name == name }.reduce(0) { $0 + $1.value.values.reduce(0, +) })
    }

    /// Final totals of the kept history, by metric and labels (tests).
    func historyTotal(_ name: String, _ labels: [(String, String)]) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let t = history?[Key(name: name, labels: Self.flatten(labels))] else { return nil }
        return t.gauge ? t.values.last : t.values.reduce(0, +)
    }

    /// Adds `value` (ignored unless finite and positive) to the counter `name`.
    func add(_ name: String, _ labels: [(String, String)], _ value: Double?, now: Double) {
        guard let value, value.isFinite, value > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        touchLocked(name, labels, value, now: now)
    }

    /// Records `value` in the histogram `name` (cumulative `le` buckets, `_sum`, `_count`).
    func observe(_ name: String, _ labels: [(String, String)], _ value: Double?, buckets: [Double], now: Double) {
        guard let value, value.isFinite, value >= 0 else { return }
        lock.lock(); defer { lock.unlock() }
        // Every bucket of the label set exists from the first observation, so
        // histogram_quantile() sees complete histograms.
        for b in buckets {
            touchLocked(name + "_bucket", labels + [("le", OTLP.number(b))], value <= b ? 1 : 0, now: now)
        }
        touchLocked(name + "_bucket", labels + [("le", "+Inf")], 1, now: now)
        touchLocked(name + "_sum", labels, value, now: now)
        touchLocked(name + "_count", labels, 1, now: now)
    }

    /// Sets the gauge `name` (written until it has not changed for `gaugeSeconds`).
    func set(_ name: String, _ labels: [(String, String)], _ value: Double, now: Double) {
        guard value.isFinite, value >= 0 else { return }
        lock.lock(); defer { lock.unlock() }
        var key = Key(name: name, labels: Self.flatten(labels))
        defer { traceLocked(key, value, now: now, gauge: true) }
        if gauges[key] == nil, familySize[name, default: 0] >= Self.maxSeriesPerFamily {
            key = Key(name: name, labels: Self.flatten(labels.map { ($0.0, "_other") }))
            foldedSamples += 1
        }
        if gauges[key] == nil { familySize[name, default: 0] += 1 }
        gauges[key] = (value, now)
    }

    /// The label to use for a session: its first eight characters, or `_other`
    /// once `maxNewSessionsPerDay` different sessions were seen this UTC day.
    func admitSession(_ id: String, now: Double) -> String {
        let short = Self.clean(String(id.prefix(8)))
        let day = String(Int(now / 86400))
        lock.lock(); defer { lock.unlock() }
        if day != sessionDay { sessionDay = day; sessionsToday = [] }
        if sessionsToday.contains(short) { return short }
        guard sessionsToday.count < Self.maxNewSessionsPerDay else { return "_other" }
        sessionsToday.insert(short)
        return short
    }

    /// Writes every series (each name gets barograph_'s prefix) and forgets idle ones.
    func write(into sink: inout MetricSink, now: Double) {
        lock.lock(); defer { lock.unlock() }
        forgetIdleLocked(now: now)
        for (key, s) in series.sorted(by: { $0.key.name < $1.key.name }) {
            var pairs: [(String, String)] = []
            var it = key.labels.makeIterator()
            while let k = it.next(), let v = it.next() { pairs.append((k, v)) }
            sink.add(key.name, s.written ? s.value : 0, pairs)
        }
        for key in series.keys { series[key]!.written = true }
        for (key, g) in gauges.sorted(by: { $0.key.name < $1.key.name }) {
            if now - g.changed > Self.gaugeSeconds {
                gauges[key] = nil
                familySize[key.name, default: 1] -= 1
                continue
            }
            var pairs: [(String, String)] = []
            var it = key.labels.makeIterator()
            while let k = it.next(), let v = it.next() { pairs.append((k, v)) }
            sink.add(key.name, g.value, pairs)
        }
        sink.add("claude_series_folded_total", foldedSamples)
    }

    /// Forgets series idle for `idleSeconds` before `now`, freeing their slots.
    func forgetIdle(now: Double) {
        lock.lock(); defer { lock.unlock() }
        forgetIdleLocked(now: now)
    }

    private func forgetIdleLocked(now: Double) {
        for (key, s) in series where now - s.changed > Self.idleSeconds {
            series[key] = nil
            familySize[key.name, default: 1] -= 1
        }
        // Gauges too (an import never calls write, so their slots must free here as well).
        for (key, g) in gauges where now - g.changed > Self.gaugeSeconds {
            gauges[key] = nil
            familySize[key.name, default: 1] -= 1
        }
    }

    var seriesCount: Int {
        lock.lock(); defer { lock.unlock() }
        return series.count + gauges.count
    }

    func value(_ name: String, _ labels: [(String, String)]) -> Double? {
        lock.lock(); defer { lock.unlock() }
        let key = Key(name: name, labels: Self.flatten(labels))
        return series[key]?.value ?? gauges[key]?.value
    }

    /// Every series of `name`, as label sets and values (tests).
    func values(_ name: String) -> [([(String, String)], Double)] {
        lock.lock(); defer { lock.unlock() }
        func pairs(_ key: Key) -> [(String, String)] {
            var out: [(String, String)] = []
            var it = key.labels.makeIterator()
            while let k = it.next(), let v = it.next() { out.append((k, v)) }
            return out
        }
        return series.filter { $0.key.name == name }.map { (pairs($0.key), $0.value.value) }
            + gauges.filter { $0.key.name == name }.map { (pairs($0.key), $0.value.value) }
    }

    // MARK: - Private

    private func touchLocked(_ name: String, _ labels: [(String, String)], _ value: Double, now: Double) {
        var key = Key(name: name, labels: Self.flatten(labels))
        if series[key] == nil {
            if familySize[name, default: 0] >= Self.maxSeriesPerFamily {
                key = Key(name: name, labels: Self.flatten(labels.map { ($0.0, $0.0 == "le" ? $0.1 : "_other") }))
                foldedSamples += 1
            }
            if series[key] == nil {
                series[key] = Series(value: 0, changed: now)
                familySize[name, default: 0] += 1
            }
        }
        series[key]!.value += value
        series[key]!.changed = now
        traceLocked(key, value, now: now, gauge: false)
    }

    private static func flatten(_ labels: [(String, String)]) -> [String] {
        var out: [String] = []
        out.reserveCapacity(labels.count * 2)
        for (k, v) in labels { out.append(k); out.append(clean(v)) }
        return out
    }

    /// A label value: at most maxLabelLength characters, control characters
    /// replaced, never empty.
    static func clean(_ s: String?, default fallback: String = "none") -> String {
        guard let s, !s.isEmpty else { return fallback }
        var out = ""
        var n = 0
        for c in s.unicodeScalars {
            if n == maxLabelLength { break }
            n += 1
            if c.value < 0x20 || c.value == 0x7F || (0x80...0x9F).contains(c.value) || c.value == 0x2028 || c.value == 0x2029 {
                out += "_"
            } else {
                out.unicodeScalars.append(c)
            }
        }
        return out
    }
}
