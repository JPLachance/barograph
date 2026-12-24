import Foundation

package enum MetricUnit: String, Codable, Sendable {
    case number, percent, bytes, watts, usd
    case bytesPerSecond = "bytes/s"

    package func format(_ value: Double) -> String {
        switch self {
        case .number: return Self.short(value)
        // Padded with a figure space, as wide as a digit: neighbours in the menu
        // bar don't move when 9% becomes 10%.
        case .percent: return (abs(value) < 9.5 ? "\u{2007}" : "") + String(format: "%.0f%%", value)
        case .bytes: return Self.binary(value)
        case .bytesPerSecond: return Self.binary(value) + "/s"
        case .watts: return String(format: "%.1f W", value)
        case .usd: return String(format: "$%.2f", value)
        }
    }

    /// Powers of 1024, as in the dashboards.
    private static func binary(_ value: Double) -> String {
        let names = ["B", "KiB", "MiB", "GiB", "TiB"]
        var scaled = value, power = 0
        while abs(scaled) >= 999.5, power < names.count - 1 {
            scaled /= 1024
            power += 1
        }
        return (power == 0 ? String(format: "%.0f", scaled) : short(scaled)) + " " + names[power]
    }

    /// About three digits, so that the width stays the same.
    private static func short(_ value: Double) -> String {
        let decimals = abs(value) < 9.995 ? 2 : abs(value) < 99.95 ? 1 : 0
        return String(format: "%.\(decimals)f", value)
    }
}
