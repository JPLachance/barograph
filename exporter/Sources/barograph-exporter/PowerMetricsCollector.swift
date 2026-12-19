import BarographCore
import Foundation

/// Streams `powermetrics` (root only) and exposes the latest sample:
/// CPU / GPU / ANE power, per-cluster frequency and residency, thermal pressure.
///
/// Keys are flattened generically rather than hard-coded, because their exact
/// names vary between macOS versions and chips.
final class PowerMetricsCollector {
    private let lock = NSLock()
    private var latest: [String: Any]?
    private var latestAt = Date.distantPast
    private var process: Process?
    private let intervalMs: Int
    // Restart bookkeeping, guarded by `lock`.
    private var stopped = false
    private var failuresInARow = 0       // exits without a single sample since the last one
    private var sampledSinceStart = false

    /// ane_power exists only on Apple Silicon; powermetrics refuses the whole
    /// list (and exits at once) when it names a sampler the Mac does not have.
    static var samplers: String {
        #if arch(arm64)
        return "cpu_power,gpu_power,ane_power,thermal"
        #else
        return "cpu_power,gpu_power,thermal"
        #endif
    }

    /// Wait before restarting powermetrics: 30 s after it ran fine, doubling
    /// for each exit in a row without a sample, up to an hour. A powermetrics
    /// that can never run (unsupported sampler or Mac) then costs a few
    /// restarts and log lines a day, not one every 30 s forever.
    static func restartDelay(failuresInARow: Int) -> TimeInterval {
        let base: TimeInterval = 30, cap: TimeInterval = 3600
        return Swift.min(base * pow(2, Double(Swift.min(Swift.max(failuresInARow, 0), 16))), cap)
    }

    init(intervalSeconds: Double) {
        intervalMs = max(1000, Int(intervalSeconds * 1000))
    }

    func start() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/powermetrics")
        p.arguments = ["--samplers", Self.samplers,
                       "-i", String(intervalMs), "-f", "plist"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            guard let self else { return }
            self.lock.lock()
            if self.stopped { self.lock.unlock(); return }
            self.failuresInARow = self.sampledSinceStart ? 0 : self.failuresInARow + 1
            let delay = Self.restartDelay(failuresInARow: self.failuresInARow)
            self.lock.unlock()
            log("powermetrics exited (status \(proc.terminationStatus)); restarting in \(Int(delay))s")
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in self?.start() }
        }

        var buffer = Data()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            buffer.append(chunk)
            // A sample is a few tens of KB; never let a missing separator grow memory without bound.
            if buffer.count > 16 << 20 {
                log("powermetrics output has no sample separator after 16 MiB; discarding it")
                buffer.removeAll(keepingCapacity: false)
                return
            }
            // Samples are separated by NUL bytes.
            while let nul = buffer.firstIndex(of: 0) {
                let doc = Data(buffer[buffer.startIndex..<nul])
                buffer.removeSubrange(buffer.startIndex...nul)
                // Drain the Foundation objects created by parsing each sample.
                autoreleasepool {
                    if let plist = try? PropertyListSerialization.propertyList(from: doc, format: nil) as? [String: Any] {
                        self?.store(plist)
                    }
                }
            }
        }

        lock.lock()
        if stopped { lock.unlock(); return }
        sampledSinceStart = false
        lock.unlock()
        do {
            try p.run()
            process = p
            log("powermetrics started")
        } catch {
            log("could not start powermetrics: \(error)")
        }
    }

    func stop() {
        lock.lock(); stopped = true; lock.unlock()
        process?.terminate()
    }

    private func store(_ plist: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        latest = plist
        latestAt = Date()
        sampledSinceStart = true
        failuresInARow = 0
    }

    func collect(into sink: inout MetricSink) {
        lock.lock()
        let sample = latest
        let age = Date().timeIntervalSince(latestAt)
        lock.unlock()
        guard let s = sample, age < Double(intervalMs) / 1000 * 3 else { return }

        if let pressure = s["thermal_pressure"] as? String {
            let levels = ["Nominal": 0, "Fair": 1, "Moderate": 1, "Serious": 2, "Heavy": 2, "Critical": 3, "Trapping": 3, "Sleeping": 4]
            sink.add("thermal_pressure", levels[pressure] ?? -1, [("level", pressure)])
        }
        for section in ["processor", "gpu", "ane"] {
            if let dict = s[section] as? [String: Any] {
                flatten(dict, prefix: "powermetrics_\(section)", labels: [], depth: 0, into: &sink)
            }
        }
    }

    /// Lists exported as labelled series; any other list (e.g. per-frequency
    /// residency histograms such as dvfm_states) is skipped.
    private static let labelledLists = ["clusters": "cluster", "cpus": "cpu"]

    /// Raw nanosecond counters and per-interval energy duplicate the
    /// *_ratio and *_power values, so they are left out.
    private func isRedundant(_ key: String) -> Bool {
        key.hasSuffix("_ns") || key.hasSuffix("_energy") || key == "cpu"
    }

    private func flatten(_ dict: [String: Any], prefix: String, labels: [(String, String)], depth: Int, into sink: inout MetricSink) {
        for (key, value) in dict where !isRedundant(key) {
            let name = "\(prefix)_\(sanitize(key).lowercased())"
            if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                sink.add(name, n.doubleValue, labels)
            } else if depth < 2, let child = value as? [String: Any] {
                flatten(child, prefix: name, labels: labels, depth: depth + 1, into: &sink)
            } else if depth < 2, let labelName = Self.labelledLists[key], let items = value as? [[String: Any]] {
                // processor.clusters[] ("E-Cluster", "P0-Cluster", ...) and clusters[].cpus[]
                for (i, item) in items.enumerated() {
                    let id = (item["name"] as? String) ?? (item["cpu"] as? NSNumber)?.stringValue ?? String(i)
                    flatten(item, prefix: name, labels: labels + [(labelName, id)], depth: depth + 1, into: &sink)
                }
            }
        }
    }
}
