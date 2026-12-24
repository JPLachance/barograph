import BarographCore

/// What a metric is right now. Three different things to see: a missing or stale
/// value, and a failure, never look like a zero.
package enum Reading: Equatable, Sendable {
    case value(Double)
    case noData
    case failed(String)
}

/// Asks VictoriaMetrics for metrics that are one number each.
package struct MetricReader: Sendable {
    package typealias Query = @Sendable (String) -> Result<[Double], PushError>
    private let query: Query

    package init(query: @escaping Query) { self.query = query }

    package func current(_ metric: Metric) -> Reading { read(metric.query) }

    /// What is usual: the average over the last day.
    package func dayAverage(_ metric: Metric) -> Reading {
        read("avg_over_time((\(metric.query)\n)[24h:5m])")
    }

    /// Two series are enough to know that a query is not one number, however many it
    /// has. The line break ends a comment the query may finish with.
    private func read(_ promql: String) -> Reading {
        switch query("limitk(2, (\(promql)\n))") {
        case .failure(let error): return .failed(error.description)
        case .success(let values):
            guard let value = values.first else { return .noData }
            return values.count == 1 ? .value(value) : .failed("several series: use sum(), max() or a label filter")
        }
    }
}
