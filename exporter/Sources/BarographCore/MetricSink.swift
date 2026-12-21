import Foundation

/// Collects samples in Prometheus text exposition format (with timestamps),
/// which VictoriaMetrics ingests on /api/v1/import/prometheus.
package struct MetricSink {
    package private(set) var lines: [String] = []
    package private(set) var bytes = 0
    package let timestampMs: Int64

    package init(timestampMs: Int64) {
        self.timestampMs = timestampMs
    }

    package mutating func add(_ name: String, _ value: Double, _ labels: [(String, String)] = []) {
        add(name, value, labels, timestampMs: timestampMs)
    }

    /// A sample at its own time (past samples imported at the time they happened).
    package mutating func add(_ name: String, _ value: Double, _ labels: [(String, String)], timestampMs: Int64) {
        guard value.isFinite else { return }
        var line = "barograph_" + sanitize(name)
        if !labels.isEmpty {
            line += "{"
            line += labels.map { "\(sanitize($0.0))=\"\(Self.escape($0.1))\"" }.joined(separator: ",")
            line += "}"
        }
        line += " " + format(value) + " " + String(timestampMs)
        lines.append(line)
        bytes += line.utf8.count + 1
    }

    package mutating func add<T: BinaryInteger>(_ name: String, _ value: T, _ labels: [(String, String)] = []) {
        add(name, Double(value), labels)
    }

    package var body: String { lines.joined(separator: "\n") + "\n" }

    private func format(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        return String(v)
    }

    /// Longest label value kept. Process paths and names come from other
    /// programs (and, as root, from other accounts), so they are untrusted.
    package static let maxLabelValueLength = 256

    /// Escapes a label value for the text format, after truncating it and
    /// replacing control characters (which could forge lines in logs or
    /// terminals that show the value).
    package static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(min(s.utf8.count, maxLabelValueLength))
        var kept = 0
        for c in s.unicodeScalars {
            if kept == maxLabelValueLength { out += "…"; break }
            kept += 1
            switch c {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case _ where c.value < 0x20 || c.value == 0x7F || (0x80...0x9F).contains(c.value)
                || c.value == 0x2028 || c.value == 0x2029:
                out += "?"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }
}

/// Turns arbitrary keys (e.g. from powermetrics / IORegistry) into valid metric names.
package func sanitize(_ s: String) -> String {
    var out = ""
    var lastUnderscore = false
    for scalar in s.unicodeScalars {
        let ok = (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z")
            || (scalar >= "0" && scalar <= "9") || scalar == "_"
        if ok {
            out.unicodeScalars.append(scalar)
            lastUnderscore = scalar == "_"
        } else if !lastUnderscore {
            out += "_"
            lastUnderscore = true
        }
    }
    while out.hasSuffix("_") { out.removeLast() }
    return out.isEmpty ? "unnamed" : out
}

/// "SystemLoad" -> "system_load", "Device Utilization %" -> "device_utilization"
package func snakeCase(_ s: String) -> String {
    var out = ""
    var prevLower = false
    for ch in s {
        if ch.isUppercase {
            if prevLower { out += "_" }
            out += ch.lowercased()
            prevLower = false
        } else {
            out.append(ch)
            prevLower = ch.isLowercase || ch.isNumber
        }
    }
    return sanitize(out).lowercased()
}
