import BarographCore
import Darwin
import Foundation

/// macOS memory accounting (as Activity Monitor computes it), memory pressure,
/// swap, VM activity counters and thermal state. No root required.
struct SystemCollector {
    func collect(into sink: inout MetricSink) {
        collectMemory(into: &sink)
        collectSwap(into: &sink)
        collectPressure(into: &sink)
        sink.add("thermal_state", ProcessInfo.processInfo.thermalState.rawValue)
    }

    private func collectMemory(into sink: inout MetricSink) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return }

        let page = Double(vm_kernel_page_size)
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        let internalPages = Double(stats.internal_page_count)
        let purgeable = Double(stats.purgeable_count)
        let external = Double(stats.external_page_count)

        let app = max(0, internalPages - purgeable) * page
        let wired = Double(stats.wire_count) * page
        let compressed = Double(stats.compressor_page_count) * page
        let cached = (external + purgeable) * page
        let free = Double(stats.free_count) * page

        sink.add("memory_total_bytes", total)
        sink.add("memory_bytes", app, [("kind", "app")])
        sink.add("memory_bytes", wired, [("kind", "wired")])
        sink.add("memory_bytes", compressed, [("kind", "compressed")])
        sink.add("memory_bytes", cached, [("kind", "cached_files")])
        sink.add("memory_bytes", free, [("kind", "free")])
        // "Memory Used" in Activity Monitor.
        sink.add("memory_used_bytes", app + wired + compressed)
        // How much data the compressor holds, before compression.
        sink.add("memory_compressor_uncompressed_bytes", Double(stats.total_uncompressed_pages_in_compressor) * page)

        // Cumulative counters, in pages. Use rate() in queries.
        let counters: [(String, UInt64)] = [
            ("pageins", stats.pageins), ("pageouts", stats.pageouts),
            ("swapins", stats.swapins), ("swapouts", stats.swapouts),
            ("compressions", stats.compressions), ("decompressions", stats.decompressions),
            ("faults", stats.faults), ("cow_faults", stats.cow_faults), ("purges", UInt64(stats.purges)),
        ]
        for (name, value) in counters {
            sink.add("vm_\(name)_pages_total", value)
        }
        sink.add("vm_page_size_bytes", page)
    }

    private func collectSwap(into sink: inout MetricSink) {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else { return }
        sink.add("swap_total_bytes", swap.xsu_total)
        sink.add("swap_used_bytes", swap.xsu_used)
    }

    private func collectPressure(into sink: inout MetricSink) {
        // 1 = normal, 2 = warning, 4 = critical (kernel encoding).
        if let level = sysctlInt("kern.memorystatus_vm_pressure_level") {
            let normalized: Int
            switch level {
            case 4: normalized = 2
            case 2: normalized = 1
            default: normalized = 0
            }
            sink.add("memory_pressure", normalized)
        }
        // Percentage of memory the kernel considers available (Activity Monitor's pressure graph is ~100 - this).
        if let level = sysctlInt("kern.memorystatus_level") {
            sink.add("memory_available_percent", level)
        }
    }
}

func sysctlInt(_ name: String) -> Int64? {
    var value: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
    if size == MemoryLayout<Int32>.size {
        return Int64(Int32(truncatingIfNeeded: value))
    }
    return value
}
