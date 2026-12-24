/// The words of the menu bar and its menu.
extension Metric {
    /// Short, for the menu bar: "CPU 38%", "CPU –" without data, "CPU ⚠" on a failure.
    package func title(_ reading: Reading) -> String {
        switch reading {
        case .value(let value): return "\(label) \(unit.format(value))"
        case .noData: return "\(label) –"
        case .failed: return "\(label) ⚠"
        }
    }

    /// In full, for a line of the menu.
    package func detail(_ reading: Reading, dayAverage: Reading? = nil) -> String {
        switch reading {
        case .noData: return "\(label): no recent data"
        case .failed(let why): return "\(label): \(why)"
        case .value:
            guard case .value(let average)? = dayAverage else { return title(reading) }
            return "\(title(reading))  (24-hour average \(unit.format(average)))"
        }
    }
}
