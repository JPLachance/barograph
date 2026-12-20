import BarographCore
import Darwin
import Foundation

/// Per-process metrics from libproc, aggregated by (process name, app, user).
///
/// Uses `proc_pid_rusage`, which gives the numbers Activity Monitor shows:
/// physical footprint (the "Memory" column), CPU time, disk I/O, billed energy,
/// wakeups and page-ins. Rates are computed here from per-PID deltas, so short
/// bursts are attributed correctly and PID churn does not create counter resets.
///
/// Without root, only the current user's processes can be read; others are
/// still counted (barograph_process_count) but have no resource metrics.
final class ProcessCollector {
    private struct Sample {
        let start: UInt64      // mach absolute time the process started (detects PID reuse)
        let cpu: UInt64        // user+system, mach time units
        let diskRead: UInt64
        let diskWrite: UInt64
        let energy: UInt64     // nanojoules
        let wakeups: UInt64
        let pageins: UInt64
    }

    struct Identity {
        let start: UInt64
        /// The kernel's short name (p_comm / pbi_name). exec() keeps the PID and
        /// start time but changes this, so it tells a wrapper from what it became.
        let shortName: String
        let process: String
        let app: String
        let user: String
    }

    private struct Key: Hashable {
        let process: String
        let app: String
        let user: String
    }

    private struct Agg {
        var count = 0
        var readable = 0
        var threads = 0
        var footprint: UInt64 = 0
        var cpuPercent = 0.0
        var diskRead = 0.0
        var diskWrite = 0.0
        var watts = 0.0
        var wakeups = 0.0
        var pageins = 0.0
    }

    private var previous: [pid_t: Sample] = [:]
    private var previousAbs: UInt64 = 0
    private var identities: [pid_t: Identity] = [:]
    private var admission: KeyAdmission<Key>
    private var userNames: [uid_t: String] = [:]
    private let timebase: mach_timebase_info_data_t

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        timebase = tb
        admission = KeyAdmission<Key>(maxKeys: Self.maxProcessKeys)
    }

    private func machToNs(_ t: UInt64) -> Double {
        Double(t) * Double(timebase.numer) / Double(timebase.denom)
    }

    func collect(into sink: inout MetricSink) {
        let nowAbs = mach_absolute_time()
        let haveBaseline = previousAbs != 0
        let elapsedNs = haveBaseline ? machToNs(nowAbs &- previousAbs) : 0

        var current: [pid_t: Sample] = [:]
        var liveIdentities: [pid_t: Identity] = [:]
        var aggs: [Key: Agg] = [:]
        var unreadable = 0

        let (pids, notScanned) = listPids()
        if notScanned > 0 { sink.add("exporter_processes_not_scanned", notScanned) }
        for pid in pids {
            guard let ident = identity(for: pid) else { continue }   // exited mid-scan
            liveIdentities[pid] = ident
            let key = Key(process: ident.process, app: ident.app, user: ident.user)
            var agg = aggs[key] ?? Agg()
            agg.count += 1

            guard let ri = rusage(pid) else {
                unreadable += 1
                aggs[key] = agg
                continue
            }
            agg.readable += 1
            agg.footprint += ri.ri_phys_footprint
            agg.threads += threadCount(pid)

            let s = Sample(
                start: ri.ri_proc_start_abstime,
                cpu: ri.ri_user_time &+ ri.ri_system_time,
                diskRead: ri.ri_diskio_bytesread,
                diskWrite: ri.ri_diskio_byteswritten,
                energy: ri.ri_billed_energy,
                wakeups: ri.ri_pkg_idle_wkups &+ ri.ri_interrupt_wkups,
                pageins: ri.ri_pageins
            )
            current[pid] = s

            if haveBaseline, elapsedNs > 0 {
                // Baseline: the previous sample of the same process, or zero if
                // the process was born after the previous scan.
                var base: Sample?
                if let p = previous[pid], p.start == s.start {
                    base = p
                } else if s.start >= previousAbs {
                    base = Sample(start: s.start, cpu: 0, diskRead: 0, diskWrite: 0, energy: 0, wakeups: 0, pageins: 0)
                }
                if let b = base {
                    let seconds = elapsedNs / 1e9
                    agg.cpuPercent += machToNs(delta(s.cpu, b.cpu)) / elapsedNs * 100
                    agg.diskRead += Double(delta(s.diskRead, b.diskRead)) / seconds
                    agg.diskWrite += Double(delta(s.diskWrite, b.diskWrite)) / seconds
                    agg.watts += Double(delta(s.energy, b.energy)) / elapsedNs   // nJ/ns == W
                    agg.wakeups += Double(delta(s.wakeups, b.wakeups)) / seconds
                    agg.pageins += Double(delta(s.pageins, b.pageins)) / seconds
                }
            }
            aggs[key] = agg
        }

        // Any account can start processes with any name, and each new name is a
        // new series. Keep at most maxProcessKeys names a sample (the
        // heaviest), admit names not seen recently at a bounded rate (see
        // KeyAdmission), and fold the rest into "_other", so a flood of random
        // names can neither fill the disk nor exhaust VictoriaMetrics' hourly
        // series limit.
        let folded: Int
        (aggs, folded) = Self.fold(aggs, admission: &admission, now: machToNs(nowAbs) / 1e9)
        if folded > 0 { sink.add("exporter_process_keys_folded", folded) }

        for (k, a) in aggs {
            let labels = [("process", k.process), ("app", k.app), ("user", k.user)]
            sink.add("process_count", a.count, labels)
            guard a.readable > 0 else { continue }
            sink.add("process_footprint_bytes", a.footprint, labels)
            sink.add("process_threads", a.threads, labels)
            if haveBaseline {
                sink.add("process_cpu_percent", a.cpuPercent, labels)
                sink.add("process_disk_read_bytes_per_second", a.diskRead, labels)
                sink.add("process_disk_write_bytes_per_second", a.diskWrite, labels)
                sink.add("process_energy_watts", a.watts, labels)
                sink.add("process_wakeups_per_second", a.wakeups, labels)
                sink.add("process_pageins_per_second", a.pageins, labels)
            }
        }
        sink.add("exporter_processes_seen", liveIdentities.count)
        sink.add("exporter_processes_unreadable", unreadable)

        previous = current
        previousAbs = nowAbs
        identities = liveIdentities
    }

    private func delta(_ a: UInt64, _ b: UInt64) -> UInt64 { a >= b ? a - b : 0 }

    /// Distinct (process, app, user) combinations exported per sample; a busy
    /// Mac has a few hundred.
    static let maxProcessKeys = 3000

    /// Processes read per sample. Every one costs work and memory before the
    /// key limit above applies, and one account may run 10,666 processes
    /// (kern.maxprocperuid on a current Mac), so this bounds that work itself. A
    /// busy Mac runs about a thousand. Beyond the cap the newest processes are
    /// left out (a flood is new; what was already running stays measured) and
    /// counted in exporter_processes_not_scanned.
    static let maxScannedPids = 4096

    /// Ranks keys by memory, CPU and process count, keeps those `admission`
    /// admits, and merges the rest into one "_other" key. Returns the result and
    /// the number of keys folded.
    private static func fold(_ aggs: [Key: Agg], admission: inout KeyAdmission<Key>, now: Double) -> ([Key: Agg], Int) {
        let ranked = aggs.sorted { l, r in
            (l.value.footprint, l.value.cpuPercent, l.value.count) > (r.value.footprint, r.value.cpuPercent, r.value.count)
        }
        let admitted = admission.admit(ranked.map(\.key), now: now)
        if admitted.count == aggs.count { return (aggs, 0) }

        let otherKey = Key(process: "_other", app: "_other", user: "_other")
        var out: [Key: Agg] = [:]
        var other = Agg()
        for (k, a) in ranked {
            if admitted.contains(k) && k != otherKey { out[k] = a; continue }
            other.count += a.count
            other.readable += a.readable
            other.threads += a.threads
            other.footprint += a.footprint
            other.cpuPercent += a.cpuPercent
            other.diskRead += a.diskRead
            other.diskWrite += a.diskWrite
            other.watts += a.watts
            other.wakeups += a.wakeups
            other.pageins += a.pageins
        }
        out[otherKey] = other
        return (out, aggs.count - admitted.count)
    }

    // MARK: - libproc helpers

    /// The PIDs to read this sample (at most maxScannedPids) and how many were left out.
    /// proc_listallpids lists live processes newest first, down to the kernel
    /// (pid 0), then zombies (exited, not yet reaped by their parent). Zombies
    /// have nothing to read, and any account can make thousands, so they are
    /// dropped before the cap; the oldest live processes are kept.
    private func listPids() -> ([pid_t], Int) {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return ([], 0) }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 256)
        let n = pids.withUnsafeMutableBufferPointer { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<pid_t>.size))
        }
        guard n > 0 else { return ([], 0) }
        let listed = pids.prefix(Int(n))
        let live = listed.firstIndex(of: 0).map { listed[...$0] } ?? listed
        let kept = min(live.count, Self.maxScannedPids)
        return (Array(live.suffix(kept)), live.count - kept)
    }

    private func rusage(_ pid: pid_t) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return rc == 0 ? info : nil
    }

    private func threadCount(_ pid: pid_t) -> Int {
        var ti = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let rc = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, size)
        return rc == size ? Int(ti.pti_threadnum) : 0
    }

    private func identity(for pid: pid_t) -> Identity? {
        var start: UInt64
        var uid: uid_t
        var shortName: String

        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size {
            start = UInt64(bsd.pbi_start_tvsec) &* 1_000_000 &+ UInt64(bsd.pbi_start_tvusec)
            uid = bsd.pbi_uid
            shortName = cString(bsd.pbi_name)
            if shortName.isEmpty { shortName = cString(bsd.pbi_comm) }
        } else {
            // Without root, libproc refuses other users' processes, but the
            // kern.proc sysctl (what `ps` uses) still gives name, owner and start time.
            var kp = kinfo_proc()
            var len = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, 4, &kp, &len, nil, 0) == 0, len > 0 else { return nil }
            let tv = kp.kp_proc.p_un.__p_starttime
            start = UInt64(tv.tv_sec) &* 1_000_000 &+ UInt64(tv.tv_usec)
            uid = kp.kp_eproc.e_ucred.cr_uid
            shortName = cString(kp.kp_proc.p_comm)
        }

        if let cached = identities[pid], Self.isStillValid(cached, start: start, shortName: shortName) { return cached }

        let path = pidPath(pid)
        var name = path.map(processName(fromPath:)) ?? ""
        if name.isEmpty { name = shortName }
        if name.isEmpty { name = "pid-unknown" }

        let app = path.flatMap(appName(fromPath:)) ?? name
        return Identity(start: start, shortName: shortName, process: name, app: app, user: userName(uid))
    }

    /// What the last scan recorded for <pid> (for tests).
    func cachedIdentity(for pid: pid_t) -> Identity? { identities[pid] }

    /// A cached identity holds while the PID is the same process (same start
    /// time: not reused) running the same program (same short name: no exec()
    /// since, e.g. a shell script that ends in `exec java ...`).
    static func isStillValid(_ cached: Identity, start: UInt64, shortName: String) -> Bool {
        cached.start == start && cached.shortName == shortName
    }

    /// Basename of the executable; if that is just a version number
    /// (e.g. ".../versions/2.1.3"), use the nearest meaningful parent instead.
    private func processName(fromPath path: String) -> String {
        var components = path.split(separator: "/").map(String.init)
        while let last = components.last {
            let isVersionLike = !last.isEmpty && last.allSatisfy { $0.isNumber || $0 == "." || $0 == "-" }
            if isVersionLike || last == "versions" || last == "bin" {
                components.removeLast()
            } else {
                return last
            }
        }
        return (path as NSString).lastPathComponent
    }

    private func pidPath(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    /// The outermost `.app` bundle in the path, so helper processes
    /// (e.g. "Google Chrome Helper (Renderer)") roll up to their parent app.
    private func appName(fromPath path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        let prefix = path[..<r.lowerBound]
        guard let slash = prefix.lastIndex(of: "/") else { return String(prefix) }
        return String(prefix[prefix.index(after: slash)...])
    }

    private func userName(_ uid: uid_t) -> String {
        if let n = userNames[uid] { return n }
        var name = String(uid)
        if let pw = getpwuid(uid), let cname = pw.pointee.pw_name {
            name = String(cString: cname)
        }
        userNames[uid] = name
        return name
    }
}

/// Decodes a fixed-size C char tuple, stopping at the first NUL (or the end).
func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        let bytes = raw.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
}
