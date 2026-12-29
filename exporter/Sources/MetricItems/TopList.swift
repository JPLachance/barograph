/// The apps that use the most of something. Names of apps show what a person does, so
/// these are in the snapshot only after BAROGRAPH_WIDGETS=names.
package enum TopList: CaseIterable, Sendable {
    case cpu, memory, energy

    static let rows = 5
    /// Longer ranges would read every sample of every process: too much work for a widget.
    package static let ranges: [WidgetRange] = [.sixHours, .day]

    package var title: String {
        switch self {
        case .cpu: return "Top CPU"
        case .memory: return "Top memory"
        case .energy: return "Top energy"
        }
    }

    var unit: MetricUnit {
        switch self {
        case .cpu: return .percent
        case .memory: return .bytes
        case .energy: return .watts
        }
    }

    private var metric: String {
        switch self {
        case .cpu: return "barograph_process_cpu_percent"
        case .memory: return "barograph_process_footprint_bytes"
        case .energy: return "barograph_process_energy_watts"
        }
    }

    /// The average over all the time that barograph recorded. avg_over_time() alone would
    /// put an app that ran for one busy minute above one that worked all day.
    func query(_ range: WidgetRange) -> String {
        "topk(\(Self.rows), sum by (app) (sum_over_time(\(metric)[\(range.rawValue)]))"
            + " / scalar(max(count_over_time(barograph_memory_used_bytes[\(range.rawValue)]))))"
    }
}
