/// One number to show: how to ask VictoriaMetrics for it, and how to write it.
package struct Metric: Codable, Equatable, Sendable {
    package let label: String
    package let query: String
    package let unit: MetricUnit

    package init(label: String, query: String, unit: MetricUnit) {
        self.label = label
        self.query = query
        self.unit = unit
    }
}
