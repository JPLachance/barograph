#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Reads Claude Code's session files (`~/.claude/projects/<project>/<session>.jsonl`
/// and their `subagents/` files). With the `sessions` source (Macs where a
/// company already collects Claude Code's telemetry) it records everything
/// from them: barograph then changes no Claude Code setting and runs side by
/// side with the company's collector. With the `otlp` source it records only
/// what the export does not carry: what each request was made of
/// (`ContextTracker`).
///
/// The files hold whole conversations, and any secret a tool printed. The reader
/// keeps only numbers (tokens, cost, durations, sizes) and names (model, tool,
/// project folder) from each line; it never logs, stores or sends any text.
/// It only opens regular files that belong to this user, never through a
/// symbolic link, and reads each line once: its offsets are saved, and files
/// that existed when it first ran are read from their end.
///
/// The format is not documented by Anthropic, so the reader is strict: a line it
/// cannot understand is counted (`claude_reader_lines_total{result="unexpected"}`)
/// and skipped, never guessed at; `barograph doctor` reports such lines.
final class SessionReader {
    static let maxLineBytes = 16 << 20
    static let maxReadsPerFilePerScan = 4
    static let maxFiles = 50_000
    static let maxRemembered = 50_000
    /// Lines older than this before a file was first seen are copies of earlier
    /// sessions (a forked session starts with its parent's history): skipped.
    static let copiedHistorySlack: Double = 300
    /// After a restart, a file being written is read again up to where the
    /// reader was, to rebuild what its requests carry (nothing is counted
    /// twice). Bigger files, or more per scan, are not.
    static let maxReplayBytes = 256 << 20
    static let maxReplayBytesPerScan = 512 << 20
    /// A bigger file is read again over its last part only: enough for the
    /// responses still being written and the tool calls still waiting for a
    /// result, so nothing is counted twice or missed (the context it rebuilds
    /// may be partial, and its requests say so).
    static let maxTailReplayBytes = 16 << 20

    enum Mode { case everything, contextOnly }

    let root: String
    let mode: Mode
    let tracker: ContextTracker
    private let statePath: String
    private let usage: ClaudeUsage
    private let projects: Projects
    private let clock: () -> Double
    private var state: ReaderState
    private var dirty = false
    private var firstScan = false   // no saved state: files that exist now are read from their end
    /// A live reader saved its state (an import hands over what it had not read).
    var hasLiveState: Bool { !firstScan }
    private var replayBudget = 0
    private let replayLimit: Int
    private let tailReplayBytes: Int

    /// Set while importing past sessions (`barograph claude import`).
    var importing: ImportLog? {
        // What the live reader had saved, before the import's reading changes the state.
        didSet { if importing != nil, liveBeforeImport == nil, !firstScan { liveBeforeImport = state } }
    }
    private var liveBeforeImport: ReaderState?
    /// When a file was created (copied history is older); nil where unknown. Tests replace it.
    var birthTime: (stat) -> Double? = SessionReader.birthTime
    private var importStart: String?
    /// Where the live reader takes over each file: the first line whose usage and
    /// makeup barograph had both recorded (or where the import stopped).
    private(set) var importHandover: [String: Int] = [:]

    // Not saved: needed only for the lines being read now.
    private var countedTokens: [String: [Double]] = [:]   // message id -> tokens already counted
    private var pendingTools: [String: (name: String, start: Double?)] = [:]

    struct FileState: Codable {
        var dev: String
        var ino: String
        var offset: Int
        var skipping = false          // inside a line longer than maxLineBytes
        var since: Double             // when barograph first saw the file
    }
    struct SessionCost: Codable {
        var cost: Double = 0
        var models: [String: Double] = [:]
        var added: Double = 0
        var removed: Double = 0
        var seen: Double
    }
    struct ReaderState: Codable {
        var version = 1
        var started: Double
        var files: [String: FileState] = [:]
        var sessions: [String: SessionCost] = [:]
    }

    init(claudeDir: String, statePath: String, usage: ClaudeUsage, mode: Mode = .everything, home: String = NSHomeDirectory(),
         clock: @escaping () -> Double = { Date().timeIntervalSince1970 },
         replayLimit: Int = SessionReader.maxReplayBytes, tailReplayBytes: Int = SessionReader.maxTailReplayBytes) {
        root = claudeDir + "/projects"
        self.replayLimit = min(replayLimit, Self.maxReplayBytes)
        self.tailReplayBytes = min(tailReplayBytes, Self.maxTailReplayBytes)
        self.mode = mode
        tracker = ContextTracker(usage: usage)
        self.statePath = statePath
        self.usage = usage
        self.clock = clock
        projects = Projects(root: root, home: home)
        if let data = FileManager.default.contents(atPath: statePath),
           let saved = try? JSONDecoder().decode(ReaderState.self, from: data), saved.version == 1 {
            state = saved
        } else {
            state = ReaderState(started: clock())
            dirty = true
            firstScan = true
        }
    }

    /// Reads what was appended since the last scan and saves the offsets.
    func scan() {
        let now = clock()
        let firstRun = firstScan
        firstScan = false
        replayBudget = Self.maxReplayBytesPerScan
        var seen = Set<String>()
        for rel in listFiles() {
            seen.insert(rel)
            read(rel, firstRun: firstRun, now: now)
        }
        for rel in state.files.keys where !seen.contains(rel) {
            state.files[rel] = nil
            tracker.forget(rel)
            dirty = true
        }
        tracker.trim(now: now)
        for (id, s) in state.sessions where now - s.seen > 40 * 86400 {
            state.sessions[id] = nil
            dirty = true
        }
        if dirty { save() }
    }

    /// Relative paths of the session files: `<project>/<session>.jsonl` and
    /// `<project>/<session>/subagents/<agent>.jsonl`.
    func listFiles() -> [String] {
        var out: [String] = []
        guard SessionReader.ownedDirectory(root) else { return out }
        for project in Projects.listDirectory(root).sorted() where Projects.isPlainDirectory(root + "/" + project) {
            for entry in Projects.listDirectory(root + "/" + project).sorted() {
                guard out.count < Self.maxFiles else { return out }
                if entry.hasSuffix(".jsonl") && !entry.contains(".orphaned-") {
                    out.append(project + "/" + entry)
                } else if Projects.isPlainDirectory(root + "/" + project + "/" + entry),
                          Projects.isPlainDirectory(root + "/" + project + "/" + entry + "/subagents") {
                    for f in Projects.listDirectory(root + "/" + project + "/" + entry + "/subagents").sorted()
                    where f.hasSuffix(".jsonl") && out.count < Self.maxFiles {
                        out.append(project + "/" + entry + "/subagents/" + f)
                    }
                }
            }
        }
        return out
    }

    /// The projects folder itself may be a link (dotfiles), but must belong to this user.
    static func ownedDirectory(_ path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR && st.st_uid == geteuid()
    }

    private func read(_ rel: String, firstRun: Bool, now: Double) {
        let fd = open(root + "/" + rel, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid() else { return }
        let size = Int(st.st_size)
        let dev = String(UInt64(truncatingIfNeeded: st.st_dev)), ino = String(UInt64(truncatingIfNeeded: st.st_ino))  // dev_t is signed on macOS

        var file: FileState
        if let known = state.files[rel], known.dev == dev, known.ino == ino, known.offset <= size {
            file = known
        } else if let known = state.files[rel] {
            // Replaced or truncated: read on from its end rather than count anything twice.
            state.files[rel] = FileState(dev: dev, ino: ino, offset: size, since: known.since)
            tracker.forget(rel)
            dirty = true
            return
        } else {
            // A file that existed when barograph started is read from its end;
            // a new one (a new session) from its start.
            let fromStart = !firstRun
            file = FileState(dev: dev, ino: ino, offset: fromStart ? 0 : size, since: now)
            if fromStart, mode == .everything { started(rel, now: now) }
            state.files[rel] = file
            dirty = true
        }

        if file.offset < size, file.offset > 0, !tracker.hasLedger(rel) {
            let from = file.offset <= replayLimit ? 0 : file.offset - tailReplayBytes
            // Over this scan's budget: the file waits for the next scan rather than
            // be read without what came before.
            guard file.offset - from <= replayBudget else { return }
            replayBudget -= file.offset - from
            replay(fd, rel: rel, from: from, upTo: file.offset, file: file)
        }

        var reads = 0
        while file.offset < size, reads < Self.maxReadsPerFilePerScan {
            reads += 1
            let want = min(size - file.offset, Self.maxLineBytes)
            var buffer = [UInt8](repeating: 0, count: want)
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, want, off_t(file.offset)) }
            guard n > 0 else { break }
            var pos = 0
            if file.skipping {
                guard let nl = buffer[0..<n].firstIndex(of: 10) else { file.offset += n; continue }
                pos = nl + 1
                file.skipping = false
                count("skipped_long")
            }
            while let nl = buffer[pos..<n].firstIndex(of: 10) {
                // Each line's parsed JSON is released before the next one (lines can be megabytes).
                if nl > pos { autoreleasepool { line(buffer[pos..<nl], rel: rel, file: file) } }
                pos = nl + 1
            }
            if n - pos >= Self.maxLineBytes {
                file.skipping = true
                pos = n
            }
            if pos == 0 { break }   // an incomplete last line: wait for the rest
            file.offset += pos
        }
        if file.offset != state.files[rel]?.offset || file.skipping != state.files[rel]?.skipping {
            state.files[rel] = file
            dirty = true
        }
    }

    /// Reads a file's lines from `start` up to `end` again, counting nothing. From
    /// the middle of a file, the first (partial) line is skipped.
    /// Whether the byte before `offset` ends a line.
    static func lineStartsAt(_ fd: Int32, _ offset: Int) -> Bool {
        var byte: UInt8 = 0
        return pread(fd, &byte, 1, off_t(offset - 1)) == 1 && byte == 10
    }

    private func replay(_ fd: Int32, rel: String, from start: Int, upTo end: Int, file: FileState) {
        var offset = start
        // Mid-file, skip to the next line, unless the start already is a line's start.
        var skipping = start > 0 && !Self.lineStartsAt(fd, start)
        while offset < end {
            let want = min(end - offset, Self.maxLineBytes)
            var buffer = [UInt8](repeating: 0, count: want)
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, want, off_t(offset)) }
            guard n > 0 else { return }
            var pos = 0
            if skipping {
                guard let nl = buffer[0..<n].firstIndex(of: 10) else { offset += n; continue }
                pos = nl + 1
                skipping = false
            }
            while let nl = buffer[pos..<n].firstIndex(of: 10) {
                if nl > pos { autoreleasepool { line(buffer[pos..<nl], rel: rel, file: file, replaying: true) } }
                pos = nl + 1
            }
            if pos == 0 || n - pos >= Self.maxLineBytes {
                skipping = true
                pos = n
            }
            offset += pos
        }
    }

    // MARK: - Lines

    private func started(_ rel: String, now: Double) {
        let parts = rel.split(separator: "/")
        if parts.count == 2 {
            let session = String(parts[1].dropLast(6))
            if state.sessions[session] == nil { state.sessions[session] = SessionCost(seen: now) }
            usage.sessionStarted(startType: "new")
        } else {
            usage.subagentRun(agent: nil, toolUses: nil, seconds: nil)
        }
    }

    private func count(_ result: String) {
        // The reader's own health is live only: an import would write it into times the live reader already covered.
        guard importing == nil else { return }
        usage.store.add("claude_reader_lines_total", [("result", result)], 1, now: clock())
    }

    private func line(_ bytes: ArraySlice<UInt8>, rel: String, file: FileState, replaying: Bool = false) {
        if !replaying { importing?.lineAt = nil }   // set below only from this line's own time
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [String: Any] else {
            return replaying ? () : count("unparsed")
        }
        let parts = rel.split(separator: "/")
        let subagent = parts.count > 2
        let project = projects.label(forFolder: String(parts[0]))
        let fileSession = subagent ? String(parts[1]) : String(parts[1].dropLast(6))
        let session = (obj["sessionId"] as? String) ?? fileSession
        let at = (obj["timestamp"] as? String).flatMap(Self.parseTime)
        if let log = importing, !replaying {
            log.lineAt = at
            if let at { log.now = at }
        }
        // The import ends at a fixed time: what comes after is the live reader's, from this line on.
        // Only a line's own time decides: one without a time would carry another file's.
        if let log = importing, !replaying, let at, at >= log.until { log.reachedUntil = true; return }
        // An import counts usage, and what requests carried, only from before barograph recorded each.
        let usageOn = importing.map { $0.now < $0.usageBefore } ?? true
        let contextOn = importing.map { $0.now < $0.contextBefore } ?? true
        let copied = at.map { $0 < file.since - Self.copiedHistorySlack } ?? false
        if let rel = importStart, !copied, at != nil {
            importStart = nil
            if usageOn { started(rel, now: clock()) }
        }
        // Copied history is part of what later requests carry: the ledger gets it, nothing is counted.
        let understood = tracker.line(obj, file: rel, subagent: subagent, session: session, project: project,
                                      emit: !copied && !replaying && contextOn, now: clock())
        let type = obj["type"] as? String
        if replaying {
            // What was counted before the restart, so a response's later lines and
            // the results of its tool calls still count once.
            if mode == .everything, !copied, type == "assistant" {
                _ = assistant(obj, session: session, project: project, subagent: subagent, at: at, counting: false)
            } else if mode == .everything, !copied, type == "user" {
                _ = user(obj, subagent: subagent, at: at, counting: false)
            }
            return
        }
        if !usageOn {
            // Already recorded: only what sharing a session's cost among its requests needs.
            if !copied, type == "assistant" { _ = assistant(obj, session: session, project: project, subagent: subagent, at: at, counting: false) }
            if type == "cost-state" { _ = costState(obj, session: session, project: project) }
            return
        }
        if copied { return count("ignored") }
        if ["attachment", "api-request", "api-request-shape"].contains(type) || mode == .contextOnly {
            let used = ["assistant", "user", "attachment", "api-request", "api-request-shape"].contains(type)
            return count(!understood ? "unexpected" : used ? "used" : "ignored")
        }

        switch type {
        case "assistant":
            count(assistant(obj, session: session, project: project, subagent: subagent, at: at) ? "used" : "unexpected")
        case "user":
            count(user(obj, subagent: subagent, at: at) ? "used" : "unexpected")
        case "system":
            if obj["subtype"] as? String == "compact_boundary", let meta = obj["compactMetadata"] as? [String: Any] {
                usage.compaction(trigger: meta["trigger"] as? String, before: Self.num(meta["preTokens"]), after: nil)
                count("used")
            } else {
                count("ignored")
            }
        case "cost-state":
            count(costState(obj, session: session, project: project) ? "used" : "unexpected")
        default:
            count("ignored")
        }
    }

    private func assistant(_ obj: [String: Any], session: String, project: String, subagent: Bool, at: Double?,
                           counting: Bool = true) -> Bool {
        guard let msg = obj["message"] as? [String: Any] else { return false }
        let raw = msg["model"] as? String
        let model = raw == "<synthetic>" ? "none" : UsageStore.clean(raw)
        if obj["isApiErrorMessage"] as? Bool == true {
            if counting { usage.apiError(model: model, status: Self.text(obj["apiErrorStatus"])) }
            return true
        }
        guard let u = msg["usage"] as? [String: Any], let id = (msg["id"] as? String) ?? (obj["requestId"] as? String) else {
            return false
        }
        if raw == "<synthetic>" { return true }   // written by Claude Code itself, no request
        let current = ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].map {
            Self.num(u[$0]) ?? 0
        }
        let a = Attribution(
            model: model,
            source: subagent || obj["isSidechain"] as? Bool == true ? "subagent" : "main",
            effort: UsageStore.clean(obj["perTurnEffort"] as? String),
            speed: UsageStore.clean(u["speed"] as? String, default: "normal"))
        // One response is written as several lines (one per content block), each
        // with the response's usage: count each response once, and only growth.
        let before = countedTokens[id]
        if before == nil {
            if countedTokens.count >= Self.maxRemembered { countedTokens.removeAll() }
            if counting { usage.apiRequest(model: model, source: a.source, outcome: "ok", seconds: nil, ttft: nil) }
        }
        let types = ["input", "output", "cacheRead", "cacheCreation"]
        // Price of each kind relative to an uncached input token (cache writes: 5-minute or 1-hour).
        let written = current[3]
        let hour = written > 0 ? min(1, ((u["cache_creation"] as? [String: Any]).flatMap { Self.num($0["ephemeral_1h_input_tokens"]) } ?? 0) / written) : 0
        let weights = [1, ContextTracker.outputWeight, 0.1, 1.25 + 0.75 * hour]
        var counted = before ?? [0, 0, 0, 0]
        var priced = 0.0
        for k in 0..<4 where current[k] > counted[k] {
            if counting { usage.tokens(a, type: types[k], current[k] - counted[k], session: session, project: project) }
            priced += (current[k] - counted[k]) * weights[k]
            counted[k] = current[k]
        }
        importing?.request(session: session, project: project, model: model, priced: priced)
        countedTokens[id] = counted
        for block in msg["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
            guard let toolId = block["id"] as? String else { continue }
            if pendingTools.count >= Self.maxRemembered { pendingTools.removeAll() }
            pendingTools[toolId] = (Self.toolName(block["name"] as? String), at)
        }
        return true
    }

    private func user(_ obj: [String: Any], subagent: Bool, at: Double?, counting: Bool = true) -> Bool {
        guard let msg = obj["message"] as? [String: Any] else { return false }
        let content = msg["content"]
        let blocks = content as? [[String: Any]] ?? []
        let results = blocks.filter { $0["type"] as? String == "tool_result" }
        for block in results {
            guard let id = block["tool_use_id"] as? String, let tool = pendingTools.removeValue(forKey: id), counting else { continue }
            let seconds = at.flatMap { end in tool.start.map { max(0, end - $0) } }
            usage.toolCall(tool: tool.name, ok: block["is_error"] as? Bool != true, seconds: seconds,
                           resultBytes: Self.size(block["content"]), inputBytes: nil)
        }
        let typed = content is String || (results.isEmpty && blocks.contains { $0["type"] as? String == "text" })
        if counting, typed, !subagent, obj["isSidechain"] as? Bool != true, obj["isMeta"] as? Bool != true,
           obj["isCompactSummary"] as? Bool != true, !Self.isCommandOutput(content) {
            usage.prompt()
        }
        return true
    }

    /// Claude Code's own running totals for a session: cost and lines changed.
    private func costState(_ obj: [String: Any], session: String, project: String) -> Bool {
        guard let total = Self.num(obj["totalCostUSD"]) else { return false }
        if let log = importing {
            var models: [String: Double] = [:]
            for (m, v) in obj["modelUsage"] as? [String: Any] ?? [:] {
                if let c = Self.num((v as? [String: Any])?["costUSD"]) { models[UsageStore.clean(m)] = c }
            }
            log.checkpoint(session: session, project: project, models: models, total: total,
                           added: Self.num(obj["totalLinesAdded"]) ?? 0, removed: Self.num(obj["totalLinesRemoved"]) ?? 0)
            return true
        }
        let now = clock()
        guard var known = state.sessions[session] else {
            // A session barograph did not see start: its totals include earlier
            // work, so they become the baseline and count nothing.
            var base = SessionCost(cost: total, seen: now)
            base.added = Self.num(obj["totalLinesAdded"]) ?? 0
            base.removed = Self.num(obj["totalLinesRemoved"]) ?? 0
            for (m, v) in obj["modelUsage"] as? [String: Any] ?? [:] {
                base.models[UsageStore.clean(m)] = Self.num((v as? [String: Any])?["costUSD"]) ?? 0
            }
            state.sessions[session] = base
            dirty = true
            return true
        }
        var perModel = 0.0
        for (m, v) in obj["modelUsage"] as? [String: Any] ?? [:] {
            let model = UsageStore.clean(m)
            guard let c = Self.num((v as? [String: Any])?["costUSD"]) else { continue }
            if c > known.models[model, default: 0] {
                usage.cost(Attribution(model: model), c - known.models[model, default: 0], session: session, project: project)
                perModel += c - known.models[model, default: 0]
                known.models[model] = c
            }
        }
        // Without a per-model breakdown, the total is counted under "unknown".
        if total > known.cost, perModel == 0 {
            usage.cost(Attribution(model: "unknown"), total - known.cost, session: session, project: project)
        }
        known.cost = max(known.cost, total)
        if let added = Self.num(obj["totalLinesAdded"]), added > known.added {
            usage.lines(type: "added", model: nil, added - known.added)
            known.added = added
        }
        if let removed = Self.num(obj["totalLinesRemoved"]), removed > known.removed {
            usage.lines(type: "removed", model: nil, removed - known.removed)
            known.removed = removed
        }
        known.seen = now
        state.sessions[session] = known
        dirty = true
        return true
    }

    // MARK: - Import

    /// Reads past session lines for `barograph claude import`, each at the time
    /// it was written (`importing.now`, which the clock returns), up to the
    /// import's end time (`importing.until`). Files are read in the order they
    /// were created, with the same checks as live reading; lines older than a
    /// file's creation are copied history and count nothing. Returns where each
    /// file's reading stopped (a line boundary: its end, or the first line from
    /// the end time on), where the live reader goes on.
    func importFiles(_ rels: [String]) -> [String: FileState] {
        guard importing != nil else { return [:] }
        var order: [(rel: String, birth: Double?)] = []
        for rel in rels {
            let fd = open(root + "/" + rel, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { continue }
            var st = stat()
            if fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid() {
                order.append((rel, birthTime(st)))
            }
            close(fd)
        }
        // A try after a failure reads only what the first try read.
        if let limits = importing?.limits { order.removeAll { limits[$0.rel] == nil } }
        order.sort { ($0.birth ?? 0, $0.rel) < ($1.birth ?? 0, $1.rel) }
        var ends: [String: FileState] = [:]
        for (rel, birth) in order {
            if let birth {
                importing?.now = birth
                usage.store.forgetIdle(now: birth)
                tracker.trim(now: birth)
            }
            if let end = importFile(rel, birth: birth) { ends[rel] = end }
            tracker.forget(rel)
        }
        importStart = nil
        return ends
    }

    private func importFile(_ rel: String, birth: Double?) -> FileState? {
        let fd = open(root + "/" + rel, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid() else { return nil }
        let size = min(Int(st.st_size), importing?.limits?[rel] ?? Int.max)
        var file = FileState(dev: String(UInt64(truncatingIfNeeded: st.st_dev)), ino: String(UInt64(truncatingIfNeeded: st.st_ino)),
                             offset: 0, since: birth ?? -Double.infinity)
        var handover: Int?
        importing?.pastHandover = false
        defer { importHandover[rel] = handover ?? file.offset }
        importStart = rel
        while file.offset < size {
            let want = min(size - file.offset, Self.maxLineBytes)
            var buffer = [UInt8](repeating: 0, count: want)
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, want, off_t(file.offset)) }
            guard n > 0 else { break }
            var pos = 0
            if file.skipping {
                guard let nl = buffer[0..<n].firstIndex(of: 10) else { file.offset += n; continue }
                pos = nl + 1
                file.skipping = false
                count("skipped_long")
            }
            while let nl = buffer[pos..<n].firstIndex(of: 10) {
                if nl > pos { autoreleasepool { line(buffer[pos..<nl], rel: rel, file: file) } }
                if importing?.reachedUntil == true {
                    importing?.reachedUntil = false
                    file.offset += pos   // the live reader reads this line and the rest
                    return file
                }
                if handover == nil, let log = importing, let at = log.lineAt, at >= log.handoverFrom {
                    handover = file.offset + pos
                    log.pastHandover = true
                }
                pos = nl + 1
            }
            if n - pos >= Self.maxLineBytes {
                file.skipping = true
                pos = n
            }
            if pos == 0 { break }   // an incomplete last line: the live reader reads it
            file.offset += pos
        }
        file.skipping = false
        return file
    }

    /// The live reader's state after an import: each file from where the import
    /// ended, each session's cost from Claude Code's totals the import reached.
    /// It replaces any earlier state (the agent is stopped meanwhile), so the
    /// live reader never catches up on past lines at the time it reads them.
    /// Sessions the import saw requests of but no cost totals yet start from 0
    /// (Claude Code's first totals are all new), unless the live reader already
    /// followed them; the live reader's other session totals are kept.
    func adoptImport(files: [String: FileState], sessions: [String: SessionCost], sessionsAtEnd: [String: SessionCost] = [:],
                     at now: Double) -> Bool {
        var atEnd: [String: SessionCost] = [:]   // sessions of files replaced since
        let previous = liveBeforeImport?.sessions ?? [:]
        let previousFiles = liveBeforeImport?.files ?? [:]
        state = ReaderState(started: now)
        for (rel, f) in files {
            // A file the live reader was reading: it goes on exactly where it was, as
            // after any restart (offset, copied-history time, its session totals below),
            // since the import counted only what came before barograph recorded.
            var f = f
            if let p = previousFiles[rel] {
                if p.dev == f.dev, p.ino == f.ino {
                    state.files[rel] = p
                    continue
                }
                // Replaced since (same path, another file): the live reader would have read
                // it on from its end, so it may have counted what it holds: from the import's
                // end, with its session's totals there.
                let parts = rel.split(separator: "/")
                if parts.count == 2, let end = sessionsAtEnd[String(parts[1].dropLast(6))] { atEnd[String(parts[1].dropLast(6))] = end }
            } else {
                // A file it did not know: from its first line barograph had not recorded
                // (where the import stopped counting), with the session totals the import had there.
                f.offset = importHandover[rel] ?? f.offset
            }
            // Lines older than the file are copied history; without its birth time, the
            // hand-over line's time (no later line is copied history then).
            if !f.since.isFinite { f.since = min(importing?.handoverFrom ?? now, now) }
            state.files[rel] = f
        }
        state.sessions = sessions.merging(previous) { _, live in live }.merging(atEnd) { _, end in end }
        dirty = true
        firstScan = false
        return save()
    }

    /// Whether the saved state is the one an import with this end time handed over.
    func handedOver(at until: Double) -> Bool { !firstScan && state.started == until }

    static func birthTime(_ st: stat) -> Double? {
        #if canImport(Darwin)
        return Double(st.st_birthtimespec.tv_sec) + Double(st.st_birthtimespec.tv_nsec) / 1e9
        #else
        return nil
        #endif
    }

    // MARK: - Helpers

    @discardableResult
    private func save() -> Bool {
        guard let data = try? JSONEncoder().encode(state) else { return false }
        let tmp = statePath + ".tmp"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let ok = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count
        close(fd)
        if ok, rename(tmp, statePath) == 0 { dirty = false; return true }
        unlink(tmp)
        return false
    }

    /// MCP tools are named mcp__<server>__<tool>; built-in tools by their name.
    static func toolName(_ name: String?) -> String {
        UsageStore.clean(name)
    }

    static func num(_ v: Any?) -> Double? {
        // JSON true and false are NSNumbers too; refuse those by their type, never with
        // `is Bool`, which also lets the numbers 0 and 1 through as Bool.
        if let n = v as? NSNumber, n.objCType.pointee != CChar(UInt8(ascii: "c")) {
            let d = n.doubleValue
            return d.isFinite && d >= 0 ? d : nil
        }
        if let s = v as? String { return ClaudeUsage.number(s) }
        return nil
    }

    static func text(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    /// Size in bytes of a tool result's text, without keeping the text.
    static func size(_ content: Any?) -> Double? {
        if let s = content as? String { return Double(s.utf8.count) }
        if let blocks = content as? [[String: Any]] {
            return Double(blocks.reduce(0) { $0 + (($1["text"] as? String)?.utf8.count ?? 0) })
        }
        return nil
    }

    /// Output of a local command (`!ls`, `/cost`) that Claude Code records as a user line.
    static func isCommandOutput(_ content: Any?) -> Bool {
        let text = (content as? String) ?? ((content as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return text.hasPrefix("<local-command") || text.hasPrefix("<bash-stdout") || text.hasPrefix("[Request interrupted")
    }

    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let whole = ISO8601DateFormatter()

    static func parseTime(_ s: String) -> Double? {
        (fractional.date(from: s) ?? whole.date(from: s))?.timeIntervalSince1970
    }
}
