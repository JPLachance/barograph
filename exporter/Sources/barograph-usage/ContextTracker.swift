import Foundation

/// What each Claude Code request was made of, from the session files: how much
/// of it was Claude Code's system prompt, tool definitions, lists of tools and
/// skills, memory files, your messages, Claude's replies and thinking, tool
/// results, and so on, and what each part cost.
///
/// Claude Code writes, next to the conversation, the system prompt and tool
/// definitions of each request (`api-request-shape` lines) and which of them a
/// request used (`api-request` lines). The conversation itself is a tree of
/// lines (`uuid`, `parentUuid`): the context of a request is the chain of lines
/// from its parent back to the start or to the last compaction.
///
/// Only sizes are kept: each line becomes a few (category, tool, size) parts
/// and the text is dropped at once. Tool and MCP server names are kept, as in
/// barograph's other tool metrics; nothing else from a line is.
///
/// The request's own token counts are exact. How they split between the parts
/// is estimated from the size of each part (tokens per character measured on
/// real sessions), then scaled so the parts add up to the exact count.
/// `claude_context_estimate_ratio` records how close the estimate was before
/// scaling, so the dashboard can say how far to trust the split.
final class ContextTracker {
    enum Category: Int, CaseIterable {
        case systemPrompt, toolsBuiltin, toolsMCP, listings, memory, reminders, files, skills,
             userText, assistantText, thinking, toolCalls, toolResults, images, compactSummary, other, unattributed

        var label: String {
            switch self {
            case .systemPrompt: return "system_prompt"
            case .toolsBuiltin: return "tool_definitions"
            case .toolsMCP: return "mcp_tool_definitions"
            case .listings: return "tool_skill_agent_lists"
            case .memory: return "memory_files"
            case .reminders: return "reminders"
            case .files: return "attached_files"
            case .skills: return "skills"
            case .userText: return "your_messages"
            case .assistantText: return "claude_replies"
            case .thinking: return "claude_thinking"
            case .toolCalls: return "claude_tool_calls"
            case .toolResults: return "tool_results"
            case .images: return "images"
            case .compactSummary: return "compaction_summary"
            case .other: return "other"
            case .unattributed: return "not_in_session_files"
            }
        }
        static let count = allCases.count
    }

    // Tokens per character, fitted on real sessions (tool definitions and the
    // system prompt are denser JSON than conversation text). A thinking block's
    // signature is about as long as the thinking it carries, which is billed
    // even when Claude Code keeps no text for it. An image costs up to ~1,600
    // tokens; its size is not in the files.
    static let fixedTokensPerChar = 0.43
    static let historyTokensPerChar = 0.39
    static let signatureTokensPerChar = 0.37
    static let imageTokens = 1500.0

    // Price of each kind of input token relative to an uncached one, and of an
    // output token: the same ratios for every current Claude model, except cache
    // reads (cacheReadWeight).
    static let weights: [String: Double] = ["input": 1, "cache_write_5m": 1.25, "cache_write_1h": 2]
    static let outputWeight = 5.0

    /// What a cache read costs relative to an uncached input token (list prices,
    /// read 2026-12-22): a tenth, except on Opus and Sonnet 5.5 and later, and Fable
    /// and Mythos 5.1 and later. A version newer than this table is taken to keep its
    /// family's latest ratio. claude_report.py's cache_read_weight is the same table.
    static func cacheReadWeight(_ model: String) -> Double {
        let parts = model.split(whereSeparator: { $0 == "-" || $0 == "." })
        guard let i = parts.firstIndex(where: { ["opus", "sonnet", "fable", "mythos"].contains($0) }) else { return 0.1 }
        func number(_ k: Int) -> Int? {
            guard k < parts.count else { return nil }
            let digits = parts[k].prefix(while: { $0.isASCII && $0.isNumber })
            return (1...2).contains(digits.count) ? Int(digits) : nil   // longer: a date
        }
        guard let major = number(i + 1) else { return 0.1 }
        let minor = number(i + 2) ?? 0
        if parts[i] == "opus" || parts[i] == "sonnet" { return (major, minor) >= (5, 5) ? 0.05 : 0.1 }
        return (major, minor) >= (5, 1) ? 0.025 : 0.1
    }

    static let maxNodesPerFile = 100_000
    static let maxNodes = 300_000
    static let maxMemosPerFile = 256
    static let maxShapes = 64
    static let maxToolsPerShape = 4096
    static let maxPerFileMaps = 20_000
    static let maxKeyBytes = 128   // ids and hashes from session files longer than this are not kept
    static let idleFileSeconds: Double = 24 * 3600

    struct Part {
        var category: UInt8
        var tool: UInt16      // 0 unless a tool result
        var chars: Float      // history-equivalent characters
    }
    struct Node {
        var parent: UInt64    // 0: start of the context
        var isRequest = false
        var parts: [Part] = []
    }
    /// The context of one request: history-equivalent characters per category,
    /// and per tool within a category (keyed category << 16 | tool).
    struct Sums {
        var cats = [Double](repeating: 0, count: Category.count)
        var tools: [UInt32: Double] = [:]
        var complete = true
        mutating func add(_ parts: [Part]) {
            for p in parts {
                cats[Int(p.category)] += Double(p.chars)
                if p.tool != 0 { tools[UInt32(p.category) << 16 | UInt32(p.tool), default: 0] += Double(p.chars) }
            }
        }
        mutating func add(_ o: Sums) {
            for i in 0..<cats.count { cats[i] += o.cats[i] }
            for (k, v) in o.tools { tools[k, default: 0] += v }
            complete = complete && o.complete
        }
        var total: Double { cats.reduce(0, +) }
    }
    struct Shape {
        var systemChars: Double
        var tools: [(tool: UInt16, chars: Double, deferred: Bool)]
    }
    /// A response written as several lines: what was already recorded.
    struct Response {
        var model: String
        var source: String
        var size: String
        var outputTokens: Double = 0
        var outputChars = [Double](repeating: 0, count: 3)    // replies, thinking, tool calls
        var outputRecorded = [Double](repeating: 0, count: 3)
    }
    final class FileLedger {
        var nodes: [UInt64: Node] = [:]
        var memos: [UInt64: Sums] = [:]
        var totals: [UInt64: Double] = [:]   // each remembered request's cached input tokens
        var memoOrder: [UInt64] = []
        var requestShapes: [String: String] = [:]
        var responses: [String: Response] = [:]
        var toolUses: [String: UInt16] = [:]
        var lastActive: Double
        init(now: Double) { lastActive = now }
    }

    let usage: ClaudeUsage
    private var files: [String: FileLedger] = [:]
    /// Everything kept across all ledgers (lines, remembered requests, request
    /// shapes, responses, tool uses), bounded by `maxNodes` as a whole.
    private var entryCount = 0
    private var shapes: [String: Shape] = [:]
    private var definitionChars: [UInt16: Double] = [:]   // latest shape's size of each tool, for tool search results
    let tools = ToolNames()

    init(usage: ClaudeUsage) { self.usage = usage }

    func hasLedger(_ file: String) -> Bool { files[file] != nil }

    func forget(_ file: String) {
        if let f = files.removeValue(forKey: file) { entryCount -= Self.entries(f) }
    }

    private static func entries(_ f: FileLedger) -> Int {
        f.nodes.count + f.memos.count + f.totals.count + f.requestShapes.count + f.responses.count + f.toolUses.count
    }

    /// Drops the ledgers of files not written to for a day, then the least
    /// recently written ones while too much is kept.
    func trim(now: Double) {
        for (name, f) in files where now - f.lastActive > Self.idleFileSeconds { forget(name) }
        evict(keeping: nil)
    }

    /// Drops the least recently written ledgers (but `keeping`) while more than
    /// `maxNodes` entries are kept in all.
    private func evict(keeping: FileLedger?) {
        while entryCount > Self.maxNodes,
              let oldest = files.filter({ $0.value !== keeping }).min(by: { $0.value.lastActive < $1.value.lastActive })?.key {
            forget(oldest)
        }
    }

    /// Counts a new entry in `f`, and makes room if needed.
    private func kept(_ n: Int = 1, in f: FileLedger) {
        entryCount += n
        if entryCount > Self.maxNodes { evict(keeping: f) }
    }

    /// Empties one of a ledger's maps when it is full.
    private func full<V>(_ map: inout [String: V]) {
        if map.count >= Self.maxPerFileMaps { entryCount -= map.count; map.removeAll() }
    }

    private static func fits(_ key: String) -> Bool { key.utf8.count <= maxKeyBytes }

    private func ledger(_ file: String, now: Double) -> FileLedger {
        if let f = files[file] { return f }
        let f = FileLedger(now: now)
        files[file] = f
        return f
    }

    // MARK: - Lines

    /// Records one session-file line. `emit` is false while catching up on a
    /// file's earlier lines (after a restart, or a session's copied history):
    /// the ledger is rebuilt, nothing is counted. Returns false for a line it
    /// expected to understand and could not.
    @discardableResult
    func line(_ obj: [String: Any], file: String, subagent: Bool, session: String, project: String,
              emit: Bool, now: Double) -> Bool {
        let type = obj["type"] as? String
        if type == "api-request-shape" { return shape(obj) }
        let f = ledger(file, now: now)
        f.lastActive = now
        if type == "api-request" {
            guard let id = obj["id"] as? String, let hash = obj["shapeHash"] as? String,
                  Self.fits(id), Self.fits(hash) else { return false }
            full(&f.requestShapes)
            if f.requestShapes.updateValue(hash, forKey: id) == nil { kept(in: f) }
            return true
        }
        guard let uuid = obj["uuid"] as? String else { return true }
        let id = Self.hash(uuid)
        let parent = (obj["parentUuid"] as? String).map(Self.hash) ?? 0
        switch type {
        case "assistant":
            return assistant(obj, f: f, id: id, parent: parent, subagent: subagent, session: session, project: project, emit: emit)
        case "user":
            add(Node(parent: parent, parts: userParts(obj, f: f)), id, to: f)
        case "attachment":
            add(Node(parent: parent, parts: attachmentParts(obj)), id, to: f)
        case "system" where obj["subtype"] as? String == "compact_boundary":
            add(Node(parent: 0), id, to: f)   // a compaction starts a new context, whatever its parent
        default:
            add(Node(parent: parent), id, to: f)   // links the chain, adds nothing to the request
        }
        return true
    }

    private func add(_ node: Node, _ id: UInt64, to f: FileLedger) {
        if f.nodes[id] == nil {
            if f.nodes.count >= Self.maxNodesPerFile {
                entryCount -= f.nodes.count + f.memos.count + f.totals.count
                f.nodes.removeAll()
                f.memos.removeAll()
                f.totals.removeAll()
                f.memoOrder.removeAll()
            }
            f.nodes[id] = node
            kept(in: f)
            return
        }
        f.nodes[id] = node
    }

    private func shape(_ obj: [String: Any]) -> Bool {
        guard let hash = obj["shapeHash"] as? String, Self.fits(hash), let s = obj["shape"] as? [String: Any] else { return false }
        if shapes[hash] != nil { return true }
        let system = (s["system"] as? [[String: Any]] ?? []).reduce(0.0) { $0 + Self.textLength($1["text"] as? String) }
        var defs: [(UInt16, Double, Bool)] = []
        for t in (s["tools"] as? [[String: Any]] ?? []).prefix(Self.maxToolsPerShape) {
            guard let name = t["name"] as? String else { continue }
            let index = tools.index(name)
            let chars = Self.jsonLength(t)
            defs.append((index, chars, t["defer_loading"] as? Bool == true))
            definitionChars[index] = chars
        }
        if shapes.count >= Self.maxShapes { shapes.removeAll() }
        shapes[hash] = Shape(systemChars: system, tools: defs)
        return true
    }

    private func userParts(_ obj: [String: Any], f: FileLedger) -> [Part] {
        guard let msg = obj["message"] as? [String: Any] else { return [] }
        let meta = obj["isMeta"] as? Bool == true
        let summary = obj["isCompactSummary"] as? Bool == true
        var parts: [Part] = []
        func text(_ s: String) {
            let c: Category = summary ? .compactSummary
                : s.hasPrefix("<system-reminder>") || s.hasPrefix("\n<system-reminder>") ? .reminders
                : meta ? (s.hasPrefix("Base directory for this skill") ? .skills : .reminders)
                : .userText
            parts.append(Part(category: UInt8(c.rawValue), tool: 0, chars: Float(Self.textLength(s))))
        }
        if let s = msg["content"] as? String { text(s); return parts }
        for b in msg["content"] as? [[String: Any]] ?? [] {
            switch b["type"] as? String {
            case "text":
                text(b["text"] as? String ?? "")
            case "tool_result":
                let tool = (b["tool_use_id"] as? String).flatMap { f.toolUses[$0] } ?? tools.index("unknown")
                var chars = 0.0
                if let s = b["content"] as? String {
                    chars = Self.textLength(s)
                } else {
                    for z in b["content"] as? [[String: Any]] ?? [] {
                        switch z["type"] as? String {
                        case "text": chars += Self.textLength(z["text"] as? String)
                        case "image": parts.append(Self.image)
                        case "tool_reference":
                            // A tool search result: the API puts the found tool's full definition here.
                            let found = (z["tool_name"] as? String).map { tools.index($0) }
                            chars += (found.flatMap { definitionChars[$0] } ?? 300) * Self.fixedTokensPerChar / Self.historyTokensPerChar
                        default: chars += Self.jsonLength(z)
                        }
                    }
                }
                parts.append(Part(category: UInt8(Category.toolResults.rawValue), tool: tool, chars: Float(chars)))
            case "image":
                parts.append(Self.image)
            default:
                parts.append(Part(category: UInt8(Category.other.rawValue), tool: 0, chars: Float(Self.jsonLength(b))))
            }
        }
        return parts
    }

    private static let image = Part(category: UInt8(Category.images.rawValue), tool: 0,
                                    chars: Float(imageTokens / historyTokensPerChar))

    /// Attachments are context Claude Code adds to a request: lists, memory
    /// files, reminders, files, queued messages. Their rendered size counts.
    /// The list of tools found on demand and MCP servers' instructions are
    /// split per tool and per server, by the size of each one's entry.
    private func attachmentParts(_ obj: [String: Any]) -> [Part] {
        let a = obj["attachment"] as? [String: Any] ?? [:]
        let type = a["type"] as? String ?? ""
        let chars = (obj["rendered"] as? [[String: Any]] ?? []).reduce(0.0) { sum, r in
            if let s = r["content"] as? String { return sum + Self.textLength(s) }
            return sum + (r["content"].map(Self.jsonLength) ?? 0)
        }
        guard chars > 0 else { return [] }
        let category = Self.attachmentCategory(type)
        var entries: [(Category, UInt16, Double)] = []
        switch type {
        case "deferred_tools_delta":
            let names = a["addedNames"] as? [Any] ?? [], lines = a["addedLines"] as? [Any] ?? []
            for (name, line) in zip(names, lines) {
                guard let name = name as? String else { continue }
                entries.append((.listings, tools.index(name), Self.textLength(line as? String) + 1))
            }
            for d in a["surfacedDefinitions"] as? [[String: Any]] ?? [] {
                guard let name = d["name"] as? String else { continue }
                let tool = tools.index(name)
                entries.append((tools.server(tool) == "builtin" ? .toolsBuiltin : .toolsMCP, tool,
                                Self.jsonLength(d["definition"] ?? "") + Self.textLength(d["listing"] as? String)))
            }
        case "mcp_instructions_delta":
            let names = a["addedNames"] as? [Any] ?? [], blocks = a["addedBlocks"] as? [Any] ?? []
            for (name, block) in zip(names, blocks) {
                guard let name = name as? String else { continue }
                entries.append((.listings, tools.instructions(of: name), Self.textLength(block as? String)))
            }
        default:
            break
        }
        let named = entries.reduce(0) { $0 + $1.2 }
        guard named > 0 else { return [Part(category: UInt8(category.rawValue), tool: 0, chars: Float(chars))] }
        // The rendered text is what was sent: each entry gets its share of it,
        // the rest (headers, wording) stays with the list.
        let scale = min(1, chars / named)
        var parts = entries.map { Part(category: UInt8($0.0.rawValue), tool: $0.1, chars: Float($0.2 * scale)) }
        if chars > named { parts.append(Part(category: UInt8(category.rawValue), tool: 0, chars: Float(chars - named))) }
        return parts
    }

    static func attachmentCategory(_ type: String) -> Category {
        switch type {
        case "deferred_tools_delta", "deferred_tools_record", "skill_listing", "agent_listing_delta",
             "mcp_instructions_delta", "advisor_tool":
            return .listings
        case "instructions", "nested_memory": return .memory
        case "file", "edited_text_file", "compact_file_reference", "edited_image_file", "pdf_reference": return .files
        case "invoked_skills", "skill_mention": return .skills
        case "queued_command": return .userText
        default: return .reminders
        }
    }

    // MARK: - Requests

    private func assistant(_ obj: [String: Any], f: FileLedger, id: UInt64, parent: UInt64, subagent: Bool,
                           session: String, project: String, emit: Bool) -> Bool {
        guard let msg = obj["message"] as? [String: Any] else { return false }
        var parts: [Part] = []
        var out = [Double](repeating: 0, count: 3)
        for b in msg["content"] as? [[String: Any]] ?? [] {
            switch b["type"] as? String {
            case "text":
                let c = Self.textLength(b["text"] as? String)
                parts.append(Part(category: UInt8(Category.assistantText.rawValue), tool: 0, chars: Float(c)))
                out[0] += c
            case "thinking", "redacted_thinking":
                let c = max(Self.textLength(b["thinking"] as? String),
                            Self.textLength((b["signature"] ?? b["data"]) as? String) * Self.signatureTokensPerChar / Self.historyTokensPerChar)
                parts.append(Part(category: UInt8(Category.thinking.rawValue), tool: 0, chars: Float(c)))
                out[1] += c
            case "tool_use":
                let name = b["name"] as? String
                let c = Self.textLength(name) + Self.jsonLength(b["input"] ?? "")
                let tool = tools.index(name ?? "unknown")
                parts.append(Part(category: UInt8(Category.toolCalls.rawValue), tool: tool, chars: Float(c)))
                out[2] += c
                if let useId = b["id"] as? String, Self.fits(useId) {
                    full(&f.toolUses)
                    if f.toolUses.updateValue(tool, forKey: useId) == nil { kept(in: f) }
                }
                if emit { usage.toolUse(tool: tools.name(tool), server: tools.server(tool)) }
            default:
                parts.append(Part(category: UInt8(Category.other.rawValue), tool: 0, chars: Float(Self.jsonLength(b))))
            }
        }
        let raw = msg["model"] as? String
        guard let u = msg["usage"] as? [String: Any], raw != "<synthetic>", obj["isApiErrorMessage"] as? Bool != true,
              let key = (obj["requestRef"] as? String) ?? (msg["id"] as? String), Self.fits(key) else {
            add(Node(parent: parent, parts: parts), id, to: f)
            return true
        }
        if var r = f.responses[key] {
            // Another line of a response already seen: only its output grows.
            add(Node(parent: parent, parts: parts), id, to: f)
            for i in 0..<3 { r.outputChars[i] += out[i] }
            recordOutput(&r, tokens: SessionReader.num(u["output_tokens"]) ?? 0, emit: emit)
            f.responses[key] = r
            return true
        }

        // A new request: its context is the chain of lines before this one.
        let context = walk(from: parent, in: f)
        add(Node(parent: parent, isRequest: true, parts: parts), id, to: f)
        if f.memos.updateValue(context.all, forKey: id) == nil { kept(in: f) }
        f.memoOrder.append(id)
        if f.memoOrder.count > Self.maxMemosPerFile {
            let old = f.memoOrder.removeFirst()
            if f.memos.removeValue(forKey: old) != nil { entryCount -= 1 }
            if f.totals.removeValue(forKey: old) != nil { entryCount -= 1 }
        }

        let n = { (k: String) in SessionReader.num(u[k]) ?? 0 }
        let read = n("cache_read_input_tokens"), written = n("cache_creation_input_tokens"), input = n("input_tokens")
        let split = u["cache_creation"] as? [String: Any]
        let w1h = min(written, split.flatMap { SessionReader.num($0["ephemeral_1h_input_tokens"]) } ?? 0)
        let total = read + written + input
        if f.totals.updateValue(read + written, forKey: id) == nil { kept(in: f) }   // what the cache held after it
        let model = UsageStore.clean(raw)
        let source = subagent || obj["isSidechain"] as? Bool == true ? "subagent" : "main"
        var r = Response(model: model, source: source, size: Self.sizeBand(total))
        full(&f.responses)
        if emit, total > 0 {
            let shape = f.requestShapes[key].flatMap { shapes[$0] }
            record(context: context, shape: shape, tokens: (read, w1h, written - w1h, input), response: r)
            if source == "main" { usage.sessionContext(session: session, project: project, tokens: total) }
        }
        r.outputChars = out
        recordOutput(&r, tokens: n("output_tokens"), emit: emit)
        if f.responses.updateValue(r, forKey: key) == nil { kept(in: f) }
        return true
    }

    private func recordOutput(_ r: inout Response, tokens: Double, emit: Bool) {
        guard tokens > r.outputTokens else { return }
        r.outputTokens = tokens
        let chars = r.outputChars.reduce(0, +)
        let names = ["claude_replies", "claude_thinking", "claude_tool_calls"]
        for i in 0..<3 {
            let share = chars > 0 ? tokens * r.outputChars[i] / chars : (i == 0 ? tokens : 0)
            if emit, share > r.outputRecorded[i] {
                usage.pricedTokens(category: "output_" + names[i], model: r.model, source: r.source, size: r.size,
                                   (share - r.outputRecorded[i]) * Self.outputWeight)
                usage.pricedTokens(kind: "output", model: r.model, source: r.source, (share - r.outputRecorded[i]) * Self.outputWeight)
                usage.requestTokens(category: "output_" + names[i], kind: "output", model: r.model, source: r.source,
                                    share - r.outputRecorded[i])
            }
            r.outputRecorded[i] = max(r.outputRecorded[i], share)
        }
    }

    /// The context of a request whose parent line is `start`: the lines since
    /// the previous request (`newer`), and that request's own context (`older`).
    struct Context {
        var newer = Sums()
        var older = Sums()
        var first = true   // no earlier request in this context
        var previousTotal: Double?   // the cached input tokens of the request before, if remembered
        var all: Sums { var s = older; s.add(newer); return s }
    }

    private func walk(from start: UInt64, in f: FileLedger) -> Context {
        var c = Context()
        var q = start
        var steps = 0
        while q != 0 {
            steps += 1
            guard let node = f.nodes[q], steps <= Self.maxNodesPerFile else {
                c.newer.complete = false
                break
            }
            if c.first { c.newer.add(node.parts) } else { c.older.add(node.parts) }
            if node.isRequest {
                if c.first { c.previousTotal = f.totals[q] }
                c.first = false
                if let memo = f.memos[q] {
                    c.older.add(memo)
                    break
                }
            }
            q = node.parent
        }
        return c
    }

    /// Splits a request's exact input tokens between its parts, in the order
    /// the API reads them (tools, system prompt, older messages, newer ones),
    /// so that the cached prefix and the newly written part land where they
    /// were. Cache writes of what the request before already sent (the cache
    /// had expired, or the tools or model changed) are `cache_rewrite`.
    private func record(context: Context, shape: Shape?, tokens: (read: Double, w1h: Double, w5m: Double, input: Double),
                        response r: Response) {
        struct Segment { var category: Category; var tool: UInt16; var estimate: Double }
        var segments: [Segment] = []
        let complete = context.newer.complete && context.older.complete
        var fixed = 0.0
        if let shape {
            for t in shape.tools {
                usage.toolOffered(tool: tools.name(t.tool), server: tools.server(t.tool), state: t.deferred ? "deferred" : "loaded")
                guard !t.deferred else { continue }
                let e = t.chars * Self.fixedTokensPerChar
                segments.append(Segment(category: tools.server(t.tool) == "builtin" ? .toolsBuiltin : .toolsMCP,
                                        tool: t.tool, estimate: e))
                fixed += e
            }
            segments.append(Segment(category: .systemPrompt, tool: 0, estimate: shape.systemChars * Self.fixedTokensPerChar))
            fixed += shape.systemChars * Self.fixedTokensPerChar
        }
        let gapIndex = segments.count   // where unseen context goes: before the messages
        for sums in [context.older, context.newer] {
            var perTool: [Int: [(UInt16, Double)]] = [:]
            for (key, chars) in sums.tools { perTool[Int(key >> 16), default: []].append((UInt16(key & 0xFFFF), chars)) }
            for c in Category.allCases where sums.cats[c.rawValue] > 0 {
                var untracked = sums.cats[c.rawValue]
                for (tool, chars) in (perTool[c.rawValue] ?? []).sorted(by: { $0.0 < $1.0 }) {
                    segments.append(Segment(category: c, tool: tool, estimate: chars * Self.historyTokensPerChar))
                    untracked -= chars
                }
                if untracked > 0.5 {
                    segments.append(Segment(category: c, tool: 0, estimate: untracked * Self.historyTokensPerChar))
                }
            }
        }
        let total = tokens.read + tokens.w1h + tokens.w5m + tokens.input
        let estimate = segments.reduce(0) { $0 + $1.estimate }
        let coverage = shape == nil ? "no_shape" : complete ? "full" : "partial"
        var scale = 1.0
        if coverage == "full", estimate > 0 {
            usage.contextEstimate(ratio: estimate / total)
            scale = total / estimate
        } else if estimate > total {
            scale = total / estimate
        } else if total - estimate > 0 {
            segments.insert(Segment(category: .unattributed, tool: 0, estimate: total - estimate),
                            at: shape == nil ? 0 : gapIndex)
        }
        usage.contextRequest(model: r.model, source: r.source, size: r.size, coverage: coverage)

        // Kinds by position: cache reads, then 1-hour writes, then 5-minute
        // writes (the first of them rewrites), then uncached input.
        let writes = tokens.w1h + tokens.w5m
        let rewrite = max(0, min(writes, (context.previousTotal ?? 0) - tokens.read))
        var bounds: [(String, Double, Double)] = [("cache_read", Self.cacheReadWeight(r.model), tokens.read)]
        for (ttl, size, start) in [("cache_write_1h", tokens.w1h, 0.0), ("cache_write_5m", tokens.w5m, tokens.w1h)] {
            let again = max(0, min(size, rewrite - start))
            bounds.append(("cache_rewrite", Self.weights[ttl]!, again))
            bounds.append(("cache_write", Self.weights[ttl]!, size - again))
        }
        bounds.append(("input", Self.weights["input"]!, tokens.input))
        var tokensBy: [String: Double] = [:], pricedBy: [String: Double] = [:], pricedByKind: [String: Double] = [:]
        var toolTokens: [String: Double] = [:], toolPriced: [String: Double] = [:]
        var position = 0.0
        for s in segments {
            let length = s.estimate * (s.category == .unattributed ? 1 : scale)
            var start = position, kindStart = 0.0
            let end = position + length
            var priced = 0.0, counted = 0.0
            for (label, weight, size) in bounds {
                let overlap = max(0, min(end, kindStart + size) - max(start, kindStart))
                if overlap > 0 {
                    tokensBy[s.category.label + "\u{0}" + label, default: 0] += overlap
                    pricedByKind[label, default: 0] += overlap * weight
                    priced += overlap * weight
                    counted += overlap
                    start += overlap
                }
                kindStart += size
            }
            position = end
            pricedBy[s.category.label, default: 0] += priced
            if s.tool != 0 {
                let part = Self.toolPart(s.category, isInstructions: tools.name(s.tool) == ToolNames.instructionsName)
                let key = String(s.tool) + "\u{0}" + part
                toolTokens[key, default: 0] += counted
                toolPriced[key, default: 0] += priced
            }
        }
        for (key, v) in tokensBy {
            let k = key.split(separator: "\u{0}", maxSplits: 1).map(String.init)
            usage.requestTokens(category: k[0], kind: k[1], model: r.model, source: r.source, v)
        }
        for (category, v) in pricedBy {
            usage.pricedTokens(category: category, model: r.model, source: r.source, size: r.size, v)
        }
        for (kind, v) in pricedByKind {
            usage.pricedTokens(kind: kind, model: r.model, source: r.source, v)
        }
        for (key, v) in toolTokens {
            let k = key.split(separator: "\u{0}", maxSplits: 1).map(String.init)
            guard let tool = UInt16(k[0]) else { continue }
            usage.toolContext(tool: tools.name(tool), server: tools.server(tool), part: k[1], tokens: v, priced: toolPriced[key] ?? 0)
        }
    }

    /// What a tool's share of a request is: its definition, its entry in the
    /// list of tools found on demand, an MCP server's instructions, Claude's
    /// calls to it, or its results.
    static func toolPart(_ c: Category, isInstructions: Bool) -> String {
        switch c {
        case .toolsBuiltin, .toolsMCP: return "definition"
        case .listings: return isInstructions ? "instructions" : "listing"
        case .toolCalls: return "call"
        case .toolResults: return "result"
        default: return "other"
        }
    }

    static func sizeBand(_ tokens: Double) -> String {
        tokens < 50_000 ? "under_50k" : tokens < 100_000 ? "50k_100k" : tokens < 200_000 ? "100k_200k" : "over_200k"
    }

    // MARK: - Sizes

    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return h == 0 ? 1 : h
    }

    static func textLength(_ s: String?) -> Double {
        guard let s else { return 0 }
        return Double(s.unicodeScalars.count)
    }

    /// The length of a value written as JSON with ", " and ": " separators and
    /// non-ASCII characters escaped: what the per-character rates were fitted on.
    static func jsonLength(_ v: Any) -> Double { jsonLength(v, depth: 0) }

    private static func jsonLength(_ v: Any, depth: Int) -> Double {
        guard depth < 64 else { return 0 }
        switch v {
        case let s as String:
            return quotedLength(s)
        case let a as [Any]:
            return 2 + a.reduce(0) { $0 + jsonLength($1, depth: depth + 1) } + Double(max(0, a.count - 1)) * 2
        case let d as [String: Any]:
            return 2 + d.reduce(0) { $0 + quotedLength($1.key) + 2 + jsonLength($1.value, depth: depth + 1) }
                + Double(max(0, d.count - 1)) * 2
        case let b as Bool:
            return b ? 4 : 5
        case let n as NSNumber:
            return Double(n.stringValue.count)
        default:
            return 4   // null
        }
    }

    private static func quotedLength(_ s: String) -> Double {
        var n = 2
        for c in s.unicodeScalars {
            switch c.value {
            case 0x22, 0x5C, 0x08, 0x09, 0x0A, 0x0C, 0x0D: n += 2
            case 0..<0x20: n += 6
            case 0x20..<0x80: n += 1
            case 0x80...0xFFFF: n += 6
            default: n += 12
            }
        }
        return Double(n)
    }
}

/// Tool names seen in requests, numbered so the ledger stays small. MCP tools
/// are named `mcp__<server>__<tool>`; every other tool is built in.
final class ToolNames {
    static let maxNames = 4000
    private var names: [String] = ["_other"]
    private var servers: [String] = ["none"]
    private var byName: [String: UInt16] = [:]

    func index(_ raw: String) -> UInt16 {
        let name = UsageStore.clean(raw)
        if let i = byName[name] { return i }
        guard names.count < Self.maxNames else { return 0 }
        let i = UInt16(names.count)
        names.append(name)
        servers.append(Self.server(of: name))
        byName[name] = i
        return i
    }

    static let instructionsName = "_server_instructions"

    /// An MCP server's own entry, for its instructions. Instructions name the
    /// server as configured ("claude.ai Gmail", "plugin:x:docs"); its tools carry
    /// Claude Code's form of that name, so the entry takes that form too.
    func instructions(of server: String) -> UInt16 {
        let name = UsageStore.clean(Self.toolPrefixForm(server))
        let key = "\u{1}" + name
        if let i = byName[key] { return i }
        guard names.count < Self.maxNames else { return 0 }
        let i = UInt16(names.count)
        names.append(Self.instructionsName)
        servers.append(name)
        byName[key] = i
        return i
    }

    /// A server name as Claude Code writes it in `mcp__<server>__<tool>`: every
    /// character other than a letter, digit, "_" or "-" becomes "_".
    static func toolPrefixForm(_ server: String) -> String {
        String(String.UnicodeScalarView(server.unicodeScalars.map { c in
            c.isASCII && (CharacterSet.alphanumerics.contains(c) || c == "_" || c == "-") ? c : "_"
        }))
    }

    func name(_ i: UInt16) -> String { Int(i) < names.count ? names[Int(i)] : "_other" }
    func server(_ i: UInt16) -> String { Int(i) < servers.count ? servers[Int(i)] : "none" }

    static func server(of name: String) -> String {
        guard name.hasPrefix("mcp__") else { return "builtin" }
        let rest = name.dropFirst(5)
        guard let end = rest.range(of: "__") else { return UsageStore.clean(String(rest)) }
        return UsageStore.clean(String(rest[rest.startIndex..<end.lowerBound]))
    }
}
