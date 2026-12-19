import BarographCore
import Foundation
import IOKit
import IOKit.ps

/// Disk I/O, GPU utilisation, battery and whole-system power, read from the
/// IORegistry. No root required.
struct IOKitCollector {
    func collect(into sink: inout MetricSink) {
        collectDisks(into: &sink)
        collectGPU(into: &sink)
        collectBattery(into: &sink)
    }

    // MARK: Disk I/O (IOBlockStorageDriver "Statistics")

    private func collectDisks(into sink: inout MetricSink) {
        forEachService("IOBlockStorageDriver") { driver in
            guard let props = properties(of: driver),
                  let stats = props["Statistics"] as? [String: Any] else { return }

            var device: String?
            var child: io_registry_entry_t = 0
            if IORegistryEntryGetChildEntry(driver, kIOServicePlane, &child) == KERN_SUCCESS {
                device = IORegistryEntryCreateCFProperty(child, "BSD Name" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String
                IOObjectRelease(child)
            }
            // Drivers without media (empty card readers etc.) have nothing useful to report.
            guard let device else { return }
            let labels = [("device", device)]
            let fields: [(String, String)] = [
                ("Bytes (Read)", "disk_read_bytes_total"),
                ("Bytes (Write)", "disk_written_bytes_total"),
                ("Operations (Read)", "disk_reads_total"),
                ("Operations (Write)", "disk_writes_total"),
                ("Total Time (Read)", "disk_read_time_ns_total"),
                ("Total Time (Write)", "disk_write_time_ns_total"),
                ("Errors (Read)", "disk_read_errors_total"),
                ("Errors (Write)", "disk_write_errors_total"),
            ]
            for (key, metric) in fields {
                if let v = (stats[key] as? NSNumber)?.doubleValue {
                    sink.add(metric, v, labels)
                }
            }
        }
    }

    // MARK: GPU (IOAccelerator "PerformanceStatistics")

    private func collectGPU(into sink: inout MetricSink) {
        var index = 0
        forEachService("IOAccelerator") { accel in
            defer { index += 1 }
            guard let props = properties(of: accel),
                  let perf = props["PerformanceStatistics"] as? [String: Any] else { return }
            let labels = [("gpu", String(index))]
            let fields: [(String, String)] = [
                ("Device Utilization %", "gpu_device_utilization_percent"),
                ("Renderer Utilization %", "gpu_renderer_utilization_percent"),
                ("Tiler Utilization %", "gpu_tiler_utilization_percent"),
                ("In use system memory", "gpu_memory_in_use_bytes"),
                ("Alloc system memory", "gpu_memory_allocated_bytes"),
            ]
            for (key, metric) in fields {
                if let v = (perf[key] as? NSNumber)?.doubleValue {
                    sink.add(metric, v, labels)
                }
            }
        }
    }

    // MARK: Battery and system power (AppleSmartBattery)

    private func collectBattery(into sink: inout MetricSink) {
        forEachService("AppleSmartBattery") { battery in
            guard let p = properties(of: battery) else { return }
            func num(_ k: String) -> Double? { (p[k] as? NSNumber)?.doubleValue }
            func signed(_ k: String) -> Double? {
                // Amperage is a signed value exposed as an unsigned 64-bit integer.
                (p[k] as? NSNumber).map { Double(Int64(bitPattern: $0.uint64Value)) }
            }

            sink.add("battery_present", 1)
            if let current = num("CurrentCapacity"),
               let v = Self.chargePercent(current: current, max: num("MaxCapacity")) {
                sink.add("battery_charge_percent", v)
            }
            if let v = num("CycleCount") { sink.add("battery_cycle_count", v) }
            if let v = p["ExternalConnected"] as? Bool { sink.add("power_adapter_connected", v ? 1 : 0) }
            if let v = p["IsCharging"] as? Bool { sink.add("battery_charging", v ? 1 : 0) }
            if let v = num("Temperature") { sink.add("battery_temperature_celsius", v / 100) }
            if let mv = num("Voltage"), let ma = signed("Amperage") {
                // Positive when charging, negative when discharging.
                sink.add("battery_power_watts", mv * ma / 1_000_000)
            }
            if let data = p["BatteryData"] as? [String: Any] {
                if let full = (data["FullChargeCapacity"] as? NSNumber)?.doubleValue,
                   let design = (data["DesignCapacity"] as? NSNumber)?.doubleValue, design > 0 {
                    sink.add("battery_health_percent", full / design * 100)
                }
            }
            if let telemetry = p["PowerTelemetryData"] as? [String: Any] {
                // Whole-machine power draw in milliwatts, as measured by the power controller.
                if let v = (telemetry["SystemLoad"] as? NSNumber)?.doubleValue {
                    sink.add("system_power_watts", v / 1000)
                }
                if let v = (telemetry["SystemPowerIn"] as? NSNumber)?.doubleValue {
                    sink.add("system_power_in_watts", v / 1000)
                }
            }
            if let adapter = p["AdapterDetails"] as? [String: Any],
               let watts = (adapter["Watts"] as? NSNumber)?.doubleValue {
                sink.add("power_adapter_rated_watts", watts)
            }
        }
    }

    /// Charge level in percent. Apple Silicon reports CurrentCapacity as a
    /// percentage (MaxCapacity = 100); Intel Macs report both in mAh, so the
    /// ratio is right on both. Nil when the unit cannot be known.
    static func chargePercent(current: Double, max: Double?) -> Double? {
        if let max, max > 0 { return Swift.min(Swift.max(current / max * 100, 0), 100) }
        return (0...100).contains(current) ? current : nil
    }

    // MARK: helpers

    private func forEachService(_ className: String, _ body: (io_registry_entry_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            body(entry)
            IOObjectRelease(entry)
        }
    }

    private func properties(of entry: io_registry_entry_t) -> [String: Any]? {
        var dict: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &dict, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return dict?.takeRetainedValue() as? [String: Any]
    }
}
