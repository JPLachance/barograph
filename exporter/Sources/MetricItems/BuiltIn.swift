/// The metrics to pick from without writing a query. The raw value is the name in
/// the items file.
package enum BuiltIn: String, CaseIterable, Codable, Sendable {
    case cpu, memory, pressure, swap, gpu, power, battery, disk, download, upload, claude

    package var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "Memory used"
        case .pressure: return "Memory pressure"
        case .swap: return "Swap used"
        case .gpu: return "GPU"
        case .power: return "System power (laptops)"
        case .battery: return "Battery charge"
        case .disk: return "Free disk space"
        case .download: return "Network, received"
        case .upload: return "Network, sent"
        case .claude: return "Claude Code spend, last 24 hours (needs barograph claude enable)"
        }
    }

    package var metric: Metric {
        switch self {
        case .cpu:
            return Metric(label: "CPU", query: #"cpu_usage_active{cpu="cpu-total"}"#, unit: .percent)
        case .memory:
            return Metric(label: "Mem", query: "100 * barograph_memory_used_bytes / barograph_memory_total_bytes", unit: .percent)
        case .pressure:
            return Metric(label: "Pressure", query: "100 - barograph_memory_available_percent", unit: .percent)
        case .swap:
            return Metric(label: "Swap", query: "barograph_swap_used_bytes", unit: .bytes)
        case .gpu:
            return Metric(label: "GPU", query: "max(barograph_gpu_device_utilization_percent)", unit: .percent)
        case .power:
            return Metric(label: "Power", query: "barograph_system_power_watts", unit: .watts)
        case .battery:
            return Metric(label: "Battery", query: "barograph_battery_charge_percent", unit: .percent)
        case .disk:
            return Metric(label: "Free", query: #"disk_free{path="/"}"#, unit: .bytes)
        case .download:
            return Metric(label: "↓", query: #"sum(rate(net_bytes_recv{interface=~"en.*"}[1m]))"#, unit: .bytesPerSecond)
        case .upload:
            return Metric(label: "↑", query: #"sum(rate(net_bytes_sent{interface=~"en.*"}[1m]))"#, unit: .bytesPerSecond)
        case .claude:
            return Metric(label: "Claude", query: "sum(increase(barograph_claude_cost_usd_total[24h]))", unit: .usd)
        }
    }
}
