/// An entry of the items file: the name of a built-in metric, or a metric of your own.
package enum Item: Codable, Equatable, Sendable {
    case builtIn(BuiltIn)
    case custom(Metric)

    package var metric: Metric {
        switch self {
        case .builtIn(let builtIn): return builtIn.metric
        case .custom(let metric): return metric
        }
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let name = try? container.decode(String.self) {
            guard let builtIn = BuiltIn(rawValue: name) else {
                throw ItemsError("\"\(name)\" is not a built-in metric (\(BuiltIn.allCases.map(\.rawValue).joined(separator: ", ")))")
            }
            self = .builtIn(builtIn)
        } else {
            self = .custom(try container.decode(Metric.self))
        }
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .builtIn(let builtIn): try container.encode(builtIn)
        case .custom(let metric): try container.encode(metric)
        }
    }
}
