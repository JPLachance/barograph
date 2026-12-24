import BarographCore
import Foundation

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
    private let patience: TimeInterval

    /// `patience`: seconds after which the metrics still to read are failures, so that
    /// a server that hangs can't leave old values on screen.
    package init(patience: TimeInterval = 3, query: @escaping Query) {
        self.patience = patience
        self.query = query
    }

    package func current(_ metrics: [Metric]) -> [Reading] { read(metrics.map(\.query)) }

    /// What is usual: the averages over the last day.
    package func dayAverages(_ metrics: [Metric]) -> [Reading] {
        read(metrics.map { "avg_over_time((\($0.query)\n)[24h:5m])" })
    }

    private func read(_ queries: [String]) -> [Reading] {
        let deadline = Date() + patience
        return queries.map { Date() < deadline ? read($0) : .failed("VictoriaMetrics is slow to answer") }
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
