#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import BarographCore
import Foundation

/// What an import needs beyond the metrics: the time of the line being read,
/// and per session its requests and Claude Code's running cost totals, so that
/// each session's cost lands on its requests (cost-state lines carry no time).
/// Numbers, models and session ids only, in memory, bounded.
final class ImportLog {
    static let maxRequests = 2_000_000
    static let maxCheckpoints = 200_000

    struct Request { let time: Double; let model: String; let priced: Double }
    struct Checkpoint {
        let time: Double; let models: [String: Double]; let total: Double; let added: Double; let removed: Double
        var afterHandover = false   // read past its file's hand-over line: the live reader counts it
    }

    /// The time of the line being read: the clock of the import's metrics.
    var now: Double = 0
    /// The import's end: lines from then on are left to the live reader.
    var until = Double.infinity
    var reachedUntil = false
    /// From then on barograph had recorded both usage and what requests carried.
    var recordedFrom: Double { max(usageBefore, contextBefore) }
    /// Where the live reader takes over a file it was not reading, and each
    /// session's cost: from `recordedFrom` if it had a state (such a file appeared
    /// after its last scan, so it read none of it), else from the end time (what it
    /// read is unknown, so it reads nothing past again).
    var handoverFrom = Double.infinity
    /// The time the line being read carries; nil for lines without one (cost-state
    /// lines), whose time is the line before's, possibly in another file.
    var lineAt: Double?
    /// The file being read is past its hand-over line.
    var pastHandover = false
    /// On a try after a failure, how far the first try read each file.
    var limits: [String: Int]?
    /// When barograph started recording usage (tokens, cost, requests...) and
    /// what requests carried: the import counts each only before that.
    var usageBefore = Double.infinity
    var contextBefore = Double.infinity
    private(set) var requests: [String: [Request]] = [:]
    private(set) var checkpoints: [String: [Checkpoint]] = [:]
    private var projects: [String: String] = [:]
    private var requestCount = 0, checkpointCount = 0
    var checkpointLimit = ImportLog.maxCheckpoints

    var totalRequests: Int { requestCount }

    func request(session: String, project: String, model: String, priced: Double) {
        guard priced > 0, priced.isFinite, requestCount < Self.maxRequests else { return }
        requestCount += 1
        requests[session, default: []].append(Request(time: now, model: model, priced: priced))
        projects[session] = project
    }

    func checkpoint(session: String, project: String, models: [String: Double], total: Double, added: Double, removed: Double) {
        let cp = Checkpoint(time: now, models: models, total: total, added: added, removed: removed, afterHandover: pastHandover)
        projects[session] = project
        // Past the limit, a session's latest totals replace its last kept ones: what
        // they grew by is shared over a longer stretch, and the live reader still
        // goes on from Claude Code's final totals.
        if checkpointCount >= checkpointLimit, let last = checkpoints[session]?.indices.last {
            checkpoints[session]![last] = cp
            return
        }
        checkpointCount += 1   // past the limit only a session's first: bounded by the number of files
        checkpoints[session, default: []].append(cp)
    }

    /// Records each session's cost at the time of its requests: what Claude
    /// Code's totals grew by between two cost-state lines, for each model, is
    /// shared among that model's requests in between (main and subagents) by
    /// their price-weighted tokens, or lands at the cost-state line when none
    /// matches. Only shares before `usageBefore` are recorded (barograph has the
    /// rest). Cost-state lines past their file's hand-over line are the live
    /// reader's: it reads them from there and counts what they grew by. Returns,
    /// for every session it read, Claude Code's totals at the hand-over (zero if
    /// none) and at the import's end.
    func spreadCost(into usage: ClaudeUsage, seen: Double)
        -> (atHandover: [String: SessionReader.SessionCost], atEnd: [String: SessionReader.SessionCost]) {
        var finals: [String: SessionReader.SessionCost] = [:]
        var ends: [String: SessionReader.SessionCost] = [:]
        var shares: [Share] = []
        for session in Set(checkpoints.keys).union(requests.keys).sorted() {
            let reqs = (requests[session] ?? []).enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
            let cps = checkpoints[session] ?? []
            let project = projects[session] ?? "none"
            var known = SessionReader.SessionCost(seen: seen)
            var atEnd = known
            var i = 0
            for cp in cps {
                atEnd.cost = max(atEnd.cost, cp.total)
                atEnd.added = max(atEnd.added, cp.added)
                atEnd.removed = max(atEnd.removed, cp.removed)
                for (model, c) in cp.models { atEnd.models[model] = max(atEnd.models[model, default: 0], c) }
                if cp.afterHandover { continue }
                let start = i
                while i < reqs.count, reqs[i].time <= cp.time { i += 1 }
                let window = reqs[start..<i]
                var perModel = 0.0
                for (model, c) in cp.models.sorted(by: { $0.key < $1.key }) where c > known.models[model, default: 0] {
                    let delta = c - known.models[model, default: 0]
                    spread(delta, over: window.filter { $0.model == model }[...], at: cp.time, model: model,
                           session: session, project: project, into: &shares)
                    known.models[model] = c
                    perModel += delta
                }
                // Total growth no model accounts for is counted under "unknown", as live.
                if cp.total > known.cost, perModel == 0 {
                    spread(cp.total - known.cost, over: window, at: cp.time, model: "unknown",
                           session: session, project: project, into: &shares)
                }
                known.cost = max(known.cost, cp.total)
                if cp.time < usageBefore {
                    if cp.added > known.added { shares.append(Share(time: cp.time, kind: .added, amount: cp.added - known.added)) }
                    if cp.removed > known.removed { shares.append(Share(time: cp.time, kind: .removed, amount: cp.removed - known.removed)) }
                }
                known.added = max(known.added, cp.added)
                known.removed = max(known.removed, cp.removed)
            }
            finals[session] = known
            ends[session] = atEnd
        }
        // In time order, freeing idle series as time goes on, as the live reader
        // does: otherwise a long history's sessions would fill the series limit.
        var freed = -Double.infinity
        for share in shares.enumerated().sorted(by: { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }).map(\.element) {
            now = share.time
            if now - freed >= 300 { usage.store.forgetIdle(now: now); freed = now }
            switch share.kind {
            case .cost: usage.cost(Attribution(model: share.model), share.amount, session: share.session, project: share.project)
            case .added: usage.lines(type: "added", model: nil, share.amount)
            case .removed: usage.lines(type: "removed", model: nil, share.amount)
            }
        }
        return (finals, ends)
    }

    private struct Share {
        enum Kind { case cost, added, removed }
        var time: Double
        var kind: Kind
        var amount: Double
        var model = "", session = "", project = ""
    }

    private func spread(_ amount: Double, over window: ArraySlice<Request>, at fallback: Double, model: String,
                        session: String, project: String, into shares: inout [Share]) {
        let weight = window.reduce(0) { $0 + $1.priced }
        guard weight > 0 else {
            if fallback < usageBefore {
                shares.append(Share(time: fallback, kind: .cost, amount: amount, model: model, session: session, project: project))
            }
            return
        }
        for r in window where r.time < usageBefore {
            shares.append(Share(time: r.time, kind: .cost, amount: amount * r.priced / weight, model: model, session: session, project: project))
        }
    }
}

/// `barograph-usage --import` (run by `barograph claude enable` and
/// `barograph claude import`): reads Claude Code's past sessions and writes
/// what they cost at the times it happened, once per Mac.
///
/// - It reads every session file up to a fixed end time and hands the live
///   reader its state there (the agent is stopped meanwhile), so the live reader
///   goes on from that line, and never catches up on past lines all at once.
/// - On a Mac that already records, it counts only what barograph has not:
///   usage (tokens, cost, requests, tools...) before the first sample of any
///   source, and what requests carried before its first such sample, whichever
///   source recorded them (the OpenTelemetry export, or the session files).
/// - Samples are written with VictoriaMetrics' import API at their own times.
///   Before anything is sent, the end time and both cut-offs are kept in
///   `import-pending.json`, and each piece VictoriaMetrics accepts is counted
///   there: an import that stopped half-way computes the same samples again on
///   the next try and sends only the pieces not yet accepted. `import.json`
///   marks it done.
enum Importer {
    static let chunkBytes = 4 << 20
    /// The largest progress file read back: room for the read limit of every file
    /// the reader lists (50,000, up to about 1 KiB each) and a fingerprint per piece.
    static let maxPendingBytes = 64 << 20

    struct Outcome { var files = 0, sessions = 0, requests = 0, series = 0, samples = 0; var first: Double?; var last: Double?; var gaveUp = false }

    /// What an import fixed before sending anything, and how far it got.
    struct Pending: Codable, Equatable {
        var until: Double
        var usageBefore: Double?      // nil: barograph had recorded nothing yet
        var contextBefore: Double?
        var adopted = false           // the live reader's state was handed over
        var sent = 0                  // pieces VictoriaMetrics accepted
        var digests: [String]? = []   // what each accepted piece held, to see if the files changed since
        var ends: [String: Int]?      // how far the first try read each file: later tries read the same
        var handoverFrom: Double?     // where the first try handed over: later tries compute the same pieces
    }

    /// A short fingerprint of a piece (FNV-1a): whether a try computed the same piece again.
    static func digest(_ body: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in body.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    /// Returns the exit status.
    static func run(stateDir: String, claudeDir: String, pusher: Pusher, adminKey: String?, version: String,
                    now: Double = Date().timeIntervalSince1970) -> Int32 {
        let markerPath = stateDir + "/import.json"
        let pendingPath = stateDir + "/import-pending.json"
        var st = stat()
        if lstat(markerPath, &st) == 0 {
            print("Past Claude Code sessions were already imported (\(markerPath)); nothing to do.")
            return 0
        }
        var pending: Pending
        // An empty progress file was claimed but never written (see writeFile): nothing was sent.
        if lstat(pendingPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), st.st_size == 0 {
            unlink(pendingPath)
        }
        if lstat(pendingPath, &st) == 0 {
            // An import that stopped half-way: the same end and cut-offs, so the same samples.
            guard let p = readPending(pendingPath) else {
                // Not knowing what was sent, sending more could count it twice: give up for good, and say so.
                log("import: cannot read \(pendingPath); the import stops here, and history it had not sent yet stays out")
                // Without the marker, the progress file is what stops a fresh import from sending it all again.
                if writeMarker(markerPath, outcome: Outcome(gaveUp: true), now: now) { unlink(pendingPath) }
                return 1
            }
            pending = p
            log("import: going on with the import that stopped after \(p.sent) pieces")
        } else {
            // What barograph already recorded, by the first sample of each.
            var cuts: [Double?] = []
            for q in ["min(tfirst_over_time(barograph_claude_collector_info[3650d]))",
                      "min(tfirst_over_time(barograph_claude_context_requests_total[3650d]))"] {
                switch pusher.query(q) {
                case .success(let first): cuts.append(first)
                case .failure(let e):
                    log("import: cannot ask VictoriaMetrics what it already holds (\(e)); nothing imported, so nothing counts twice")
                    return 1
                }
            }
            pending = Pending(until: now, usageBefore: cuts[0], contextBefore: cuts[1])
            guard writeFile(pendingPath, pending, create: true) else {
                log("import: could not write \(pendingPath); nothing imported"); return 1
            }
        }
        let shown = [pending.usageBefore, pending.contextBefore].map {
            $0.map { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: $0)) } ?? "nothing yet"
        }
        log("import: barograph has usage from \(shown[0]), what requests carried from \(shown[1])")
        let (outcome, ok) = importPast(claudeDir: claudeDir, statePath: stateDir + "/reader-state.json", pending: &pending,
                                       version: version, progress: { writeFile(pendingPath, $0, create: false) }) {
            if let e = pusher.send($0) { log("import: VictoriaMetrics refused samples (\(e)); barograph claude import goes on from there"); return false }
            return true
        }
        if outcome.gaveUp {
            // The files changed since the first try: what was sent stays, and no later try can add to it safely.
            guard writeMarker(markerPath, outcome: outcome, now: now) else { log("import: could not write \(markerPath)"); return 1 }
            unlink(pendingPath)
            print("Imported part of your past Claude Code sessions: the session files changed before the rest could be sent, so it stays out.")
            return 0
        }
        guard ok else {
            // Nothing was sent before the hand-over: the next try starts afresh, with cut-offs that count what the agent recorded meanwhile.
            if !pending.adopted { unlink(pendingPath) }
            return 1
        }
        if let adminKey, let e = pusher.resetCache(authKey: adminKey) {
            log("import: could not reset VictoriaMetrics' query cache (\(e)); dashboards may show the import after a few minutes")
        }
        guard writeMarker(markerPath, outcome: outcome, now: now) else {
            log("import: could not write \(markerPath)"); return 1
        }
        unlink(pendingPath)
        let day = { (t: Double?) in t.map { String(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: $0)).prefix(10)) } ?? "-" }
        print("Imported \(outcome.requests) requests from \(outcome.sessions) sessions (\(outcome.files) files), "
              + "\(day(outcome.first)) to \(day(outcome.last)): \(outcome.samples) samples in \(outcome.series) series.")
        return 0
    }

    /// The import itself, writing through `send` (false stops it). `progress`
    /// keeps how far it got before each next step (false stops it). Separate for tests.
    static func importPast(claudeDir: String, statePath: String, pending: inout Pending, version: String,
                           birthTime: ((stat) -> Double?)? = nil, historyLimit: Int = UsageStore.maxHistoryPoints,
                           checkpointLimit: Int = ImportLog.maxCheckpoints, chunkBytes: Int = Importer.chunkBytes,
                           progress: (Pending) -> Bool = { _ in true }, send: (String) -> Bool) -> (Outcome, Bool) {
        let log = ImportLog()
        log.until = pending.until
        log.limits = pending.ends
        log.usageBefore = min(pending.usageBefore ?? .infinity, pending.until)
        log.contextBefore = min(pending.contextBefore ?? .infinity, pending.until)
        log.checkpointLimit = checkpointLimit
        let store = UsageStore()
        store.keepHistory(limit: historyLimit)
        let usage = ClaudeUsage(store: store, clock: { log.now })
        let reader = SessionReader(claudeDir: claudeDir, statePath: statePath, usage: usage, clock: { log.now })
        reader.importing = log
        if let birthTime { reader.birthTime = birthTime }
        // Fixed on the first try: a later one finds the state the first handed over.
        log.handoverFrom = pending.handoverFrom ?? (reader.hasLiveState ? min(log.recordedFrom, log.until) : log.until)
        pending.handoverFrom = log.handoverFrom
        // Handed over on an earlier try, even if that try could not note it.
        if reader.handedOver(at: pending.until) { pending.adopted = true }

        let files = reader.listFiles()
        let ends = reader.importFiles(files)
        if pending.ends == nil {
            // Kept before the hand-over: a try after it must read no further than this one.
            pending.ends = ends.mapValues(\.offset)
            guard progress(pending) else { return (Outcome(), false) }
        }
        let (atHandover, atEnd) = log.spreadCost(into: usage, seen: pending.until)

        var outcome = Outcome()
        outcome.files = ends.count
        outcome.sessions = Set(files.map { String($0.split(separator: "/")[1].prefix(36)) }).count
        outcome.requests = store.historySum("claude_api_requests_total")
        let minutes = store.historyMinutes()
        outcome.first = minutes.first.map { Double($0) * UsageStore.historyStep }
        outcome.last = minutes.last.map { Double($0) * UsageStore.historyStep }

        // The live reader goes on from the end time before anything is sent, so
        // that an agent started after a failed try counts from there, not twice.
        if !pending.adopted {
            guard reader.adoptImport(files: ends, sessions: atHandover, sessionsAtEnd: atEnd, at: pending.until) else { return (outcome, false) }
            pending.adopted = true
            guard progress(pending) else { return (outcome, false) }
        }
        // Pieces come out the same on every try (same files, end time and cut-offs):
        // those VictoriaMetrics already accepted are skipped.
        var piece = 0
        func deliver(_ body: String) -> Bool {
            defer { piece += 1 }
            if piece < pending.sent {
                // Accepted on an earlier try: skip it, but only if it came out the same.
                // Otherwise the session files changed meanwhile, and the rest would not fit what was sent.
                guard let kept = pending.digests, piece < kept.count, kept[piece] == digest(body) else {
                    BarographCore.log("import: the session files changed since the import stopped, so the rest cannot be sent without counting some work twice; what was sent stays")
                    outcome.gaveUp = true
                    return false
                }
                return true
            }
            guard send(body) else { return false }
            pending.sent = piece + 1
            pending.digests = (pending.digests ?? []) + [digest(body)]
            return progress(pending)
        }
        let written = store.writeHistory(chunkBytes: chunkBytes) { deliver($0.body) }
        outcome.series = written.series
        outcome.samples = written.samples
        guard written.ok else { return (outcome, false) }
        // The collector's own series, at each minute something happened, so reports see the time covered.
        var sink = MetricSink(timestampMs: 0)
        // Only before barograph recorded usage: after that, the source that recorded it is the one reports name.
        for m in minutes where Double(m) * UsageStore.historyStep < log.usageBefore {
            sink.add("claude_collector_info", 1, [("source", "sessions"), ("version", version)], timestampMs: m * Int64(UsageStore.historyStep * 1000))
            if sink.bytes >= chunkBytes {
                guard deliver(sink.body) else { return (outcome, false) }
                sink = MetricSink(timestampMs: 0)
            }
        }
        if !sink.lines.isEmpty, !deliver(sink.body) { return (outcome, false) }
        outcome.samples += minutes.count
        return (outcome, true)
    }

    static func readPending(_ path: String) -> Pending? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), st.st_size < maxPendingBytes else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(st.st_size))
        guard read(fd, &buffer, buffer.count) == buffer.count,
              let p = try? JSONDecoder().decode(Pending.self, from: Data(buffer)), p.until.isFinite, p.sent >= 0 else { return nil }
        return p
    }

    /// Writes `pending` through a temporary file: the first time linked into place (never over
    /// a file already there), later renamed over it; never through a link.
    private static func writeFile(_ path: String, _ pending: Pending, create: Bool) -> Bool {
        // Never more than a later try reads back: that would stop the import for good.
        guard let data = try? JSONEncoder().encode(pending), data.count < maxPendingBytes else { return false }
        // Always through a temporary file: a write that fails half-way never leaves a
        // progress file that cannot be read, which would stop the import for good.
        let tmp = path + ".tmp"
        // A fresh file each time: one left by a crash may be a second name of the progress file.
        _ = unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let ok = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count
        close(fd)
        // The first write never replaces a file already there (link() fails then, even on a link); later ones do.
        if ok, (create ? link(tmp, path) : rename(tmp, path)) == 0 {
            if create { unlink(tmp) }
            return true
        }
        // A disk without hard links (exFAT): claim the name with O_EXCL, then rename over it.
        // A crash in between leaves an empty file, which `run` knows held nothing.
        if ok, create, errno != EEXIST {
            let claim = open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if claim >= 0 {
                close(claim)
                if rename(tmp, path) == 0 { return true }
                unlink(path)
            }
        }
        unlink(tmp)
        return false
    }

    private static func writeMarker(_ path: String, outcome: Outcome, now: Double) -> Bool {
        let text = "{\"version\":1,\"imported\":\(Int(now)),\"requests\":\(outcome.requests),\"samples\":\(outcome.samples),\"complete\":\(!outcome.gaveUp)}\n"
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let data = Array(text.utf8)
        return data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count
    }
}
