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
        for (key, s) in series where now - s.changed > Self.idleSeconds {
            series[key] = nil
            familySize[key.name, default: 1] -= 1
        }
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
