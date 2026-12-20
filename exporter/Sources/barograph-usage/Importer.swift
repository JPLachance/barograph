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
    struct Checkpoint { let time: Double; let models: [String: Double]; let total: Double; let added: Double; let removed: Double }

    /// The time of the line being read: the clock of the import's metrics.
    var now: Double = 0
    /// When barograph started recording usage (tokens, cost, requests...) and
    /// what requests carried: the import counts each only before that.
    var usageBefore = Double.infinity
    var contextBefore = Double.infinity
    private(set) var requests: [String: [Request]] = [:]
    private(set) var checkpoints: [String: [Checkpoint]] = [:]
    private var projects: [String: String] = [:]
    private var requestCount = 0, checkpointCount = 0

    var totalRequests: Int { requestCount }

    func request(session: String, project: String, model: String, priced: Double) {
        guard priced > 0, priced.isFinite, requestCount < Self.maxRequests else { return }
        requestCount += 1
        requests[session, default: []].append(Request(time: now, model: model, priced: priced))
        projects[session] = project
    }

    func checkpoint(session: String, project: String, models: [String: Double], total: Double, added: Double, removed: Double) {
        guard checkpointCount < Self.maxCheckpoints else { return }
        checkpointCount += 1
        checkpoints[session, default: []].append(Checkpoint(time: now, models: models, total: total, added: added, removed: removed))
        projects[session] = project
    }

    /// Records each session's cost at the time of its requests: what Claude
    /// Code's totals grew by between two cost-state lines, for each model, is
    /// shared among that model's requests in between (main and subagents) by
    /// their price-weighted tokens, or lands at the cost-state line when none
    /// matches. Only shares before `usageBefore` are recorded (barograph has the
    /// rest). Returns each session's final totals, which the live reader
    /// continues from.
    func spreadCost(into usage: ClaudeUsage, seen: Double) -> [String: SessionReader.SessionCost] {
        var finals: [String: SessionReader.SessionCost] = [:]
        for session in checkpoints.keys.sorted() {
            let reqs = (requests[session] ?? []).enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
            let cps = checkpoints[session] ?? []
            let project = projects[session] ?? "none"
            var known = SessionReader.SessionCost(seen: seen)
            var i = 0
            for cp in cps {
                let start = i
                while i < reqs.count, reqs[i].time <= cp.time { i += 1 }
                let window = reqs[start..<i]
                var perModel = 0.0
                for (model, c) in cp.models.sorted(by: { $0.key < $1.key }) where c > known.models[model, default: 0] {
                    let delta = c - known.models[model, default: 0]
                    spread(delta, over: window.filter { $0.model == model }, at: cp.time, model: model,
                           session: session, project: project, usage: usage)
                    known.models[model] = c
                    perModel += delta
                }
                // Without a per-model breakdown, the total is counted under "unknown", as live.
                if cp.total > known.cost, perModel == 0, cp.models.isEmpty {
                    spread(cp.total - known.cost, over: window[...], at: cp.time, model: "unknown",
                           session: session, project: project, usage: usage)
                }
                known.cost = max(known.cost, cp.total)
                now = cp.time
                let record = cp.time < usageBefore
                if cp.added > known.added { if record { usage.lines(type: "added", model: nil, cp.added - known.added) }; known.added = cp.added }
                if cp.removed > known.removed { if record { usage.lines(type: "removed", model: nil, cp.removed - known.removed) }; known.removed = cp.removed }
            }
            finals[session] = known
        }
        return finals
    }

    private func spread(_ amount: Double, over window: ArraySlice<Request>, at fallback: Double, model: String,
                        session: String, project: String, usage: ClaudeUsage) {
        let weight = window.reduce(0) { $0 + $1.priced }
        guard weight > 0 else {
            now = fallback
            if fallback < usageBefore { usage.cost(Attribution(model: model), amount, session: session, project: project) }
            return
        }
        for r in window where r.time < usageBefore {
            now = r.time
            usage.cost(Attribution(model: model), amount * r.priced / weight, session: session, project: project)
        }
    }

    private func spread(_ amount: Double, over window: [Request], at fallback: Double, model: String,
                        session: String, project: String, usage: ClaudeUsage) {
        spread(amount, over: window[...], at: fallback, model: model, session: session, project: project, usage: usage)
    }
}

/// `barograph-usage --import` (run by `barograph claude enable` and
/// `barograph claude import`): reads Claude Code's past sessions and writes
/// what they cost at the times it happened, once per Mac.
///
/// - It reads every session file to its end and writes the live reader's state
///   there (the agent is stopped meanwhile), so the live reader goes on from
///   where the import ended and never catches up on past lines all at once.
/// - On a Mac that already records, it counts only what barograph has not:
///   usage (tokens, cost, requests, tools...) before the first sample of any
///   source, and what requests carried before its first such sample, whichever
///   source recorded them (the OpenTelemetry export, or the session files).
/// - Samples are written with VictoriaMetrics' import API at their own times,
///   and checked: the marker that stops a second import, and the live state,
///   are written only once every sample was accepted.
enum Importer {
    static let chunkBytes = 4 << 20

    struct Outcome { var files = 0, sessions = 0, requests = 0, series = 0, samples = 0; var first: Double?; var last: Double? }

    /// Returns the exit status.
    static func run(stateDir: String, claudeDir: String, pusher: Pusher, adminKey: String?, version: String,
                    now: Double = Date().timeIntervalSince1970) -> Int32 {
        let markerPath = stateDir + "/import.json"
        var st = stat()
        if lstat(markerPath, &st) == 0 {
            print("Past Claude Code sessions were already imported (\(markerPath)); nothing to do.")
            return 0
        }
        // What barograph already recorded, by the first sample of each.
        var cuts: [Double] = []
        for q in ["min(tfirst_over_time(barograph_claude_collector_info[3650d]))",
                  "min(tfirst_over_time(barograph_claude_context_requests_total[3650d]))"] {
            switch pusher.query(q) {
            case .success(let first): cuts.append(first ?? .infinity)
            case .failure(let e):
                log("import: cannot ask VictoriaMetrics what it already holds (\(e)); nothing imported, so nothing counts twice")
                return 1
            }
        }
        let shown = cuts.map { $0.isFinite ? ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: $0)) : "nothing yet" }
        log("import: barograph has usage from \(shown[0]), what requests carried from \(shown[1])")
        let outcome: Outcome
        let ok: Bool
        (outcome, ok) = importPast(claudeDir: claudeDir, statePath: stateDir + "/reader-state.json", usageBefore: cuts[0],
                                   contextBefore: cuts[1], version: version, now: now) {
            if let e = pusher.send($0) { log("import: VictoriaMetrics refused samples (\(e)); nothing was marked as imported"); return false }
            return true
        }
        guard ok else { return 1 }
        if let adminKey, let e = pusher.resetCache(authKey: adminKey) {
            log("import: could not reset VictoriaMetrics' query cache (\(e)); dashboards may show the import after a few minutes")
        }
        guard writeMarker(markerPath, outcome: outcome, now: now) else {
            log("import: could not write \(markerPath)"); return 1
        }
        let day = { (t: Double?) in t.map { String(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: $0)).prefix(10)) } ?? "-" }
        print("Imported \(outcome.requests) requests from \(outcome.sessions) sessions (\(outcome.files) files), "
              + "\(day(outcome.first)) to \(day(outcome.last)): \(outcome.samples) samples in \(outcome.series) series.")
        return 0
    }

    /// The import itself, writing through `send` (false stops it). Separate for tests.
    static func importPast(claudeDir: String, statePath: String, usageBefore: Double = .infinity, contextBefore: Double = .infinity,
                           version: String, now: Double, birthTime: ((stat) -> Double?)? = nil,
                           send: (String) -> Bool) -> (Outcome, Bool) {
        let log = ImportLog()
        log.usageBefore = usageBefore
        log.contextBefore = contextBefore
        let store = UsageStore()
        store.keepHistory()
        let usage = ClaudeUsage(store: store, clock: { log.now })
        let reader = SessionReader(claudeDir: claudeDir, statePath: statePath, usage: usage, clock: { log.now })
        reader.importing = log
        if let birthTime { reader.birthTime = birthTime }

        let files = reader.listFiles()
        let ends = reader.importFiles(files)
        let finals = log.spreadCost(into: usage, seen: now)

        var outcome = Outcome()
        outcome.files = ends.count
        outcome.sessions = Set(files.map { String($0.split(separator: "/")[1].prefix(36)) }).count
        outcome.requests = store.historySum("claude_api_requests_total")
        let minutes = store.historyMinutes()
        outcome.first = minutes.first.map { Double($0) * UsageStore.historyStep }
        outcome.last = minutes.last.map { Double($0) * UsageStore.historyStep }
        let written = store.writeHistory(chunkBytes: chunkBytes) { send($0.body) }
        outcome.series = written.series
        outcome.samples = written.samples
        guard written.ok else { return (outcome, false) }
        // The collector's own series, at each minute something happened, so reports see the time covered.
        var sink = MetricSink(timestampMs: 0)
        // Only before barograph recorded usage: after that, the source that recorded it is the one reports name.
        for m in minutes where Double(m) * UsageStore.historyStep < usageBefore {
            sink.add("claude_collector_info", 1, [("source", "sessions"), ("version", version)], timestampMs: m * Int64(UsageStore.historyStep * 1000))
            if sink.bytes >= chunkBytes {
                guard send(sink.body) else { return (outcome, false) }
                sink = MetricSink(timestampMs: 0)
            }
        }
        if !sink.lines.isEmpty, !send(sink.body) { return (outcome, false) }
        outcome.samples += minutes.count
        if !reader.adoptImport(files: ends, sessions: finals, at: now) { return (outcome, false) }
        return (outcome, true)
    }

    private static func writeMarker(_ path: String, outcome: Outcome, now: Double) -> Bool {
        let text = "{\"version\":1,\"imported\":\(Int(now)),\"requests\":\(outcome.requests),\"samples\":\(outcome.samples)}\n"
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let data = Array(text.utf8)
        return data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count
    }
}
