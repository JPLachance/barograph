import Foundation

/// Who and what a request's tokens and cost are attributed to, as Claude Code
/// reports it. Every field becomes a label, so each is a bounded name, never
/// free text.
struct Attribution {
    var model = "none"
    var source = "main"       // main, subagent, auxiliary, ...
    var agent = "none"        // subagent type
    var skill = "none"
    var plugin = "none"
    var mcpServer = "none"
    var mcpTool = "none"
    var effort = "none"
    var speed = "normal"

    var labels: [(String, String)] {
        [("model", model), ("source", source), ("agent", agent), ("skill", skill), ("plugin", plugin),
         ("mcp_server", mcpServer), ("mcp_tool", mcpTool), ("effort", effort), ("speed", speed)]
    }
}

/// The metrics barograph records about Claude Code. Both sources, Claude Code's
/// OpenTelemetry export and its session files, record through these methods,
/// so the dashboard reads the same names whichever source a Mac uses.
///
/// No label holds an e-mail address, an account or organization id, prompt or
/// response text, tool arguments or commands, or a request or prompt id.
/// Sessions are labelled by the first eight characters of their id, projects by
/// their folder name. Skills, plugins, agents and MCP servers keep the names the
/// user gave them.
final class ClaudeUsage {
    let store: UsageStore
    private let clock: () -> Double

    static let apiBuckets: [Double] = [0.5, 1, 2, 5, 10, 20, 30, 60, 120, 300]
    static let ttftBuckets: [Double] = [0.25, 0.5, 1, 2, 4, 8, 16, 32]
    static let toolBuckets: [Double] = [0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60, 300]

    init(store: UsageStore = UsageStore(), clock: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.store = store
        self.clock = clock
    }

    private func add(_ name: String, _ labels: [(String, String)], _ v: Double?) {
        store.add(name, labels, v, now: clock())
    }

    private func observe(_ name: String, _ labels: [(String, String)], _ v: Double?, _ buckets: [Double]) {
        store.observe(name, labels, v, buckets: buckets, now: clock())
    }

    /// `type`: input, output, cacheRead or cacheCreation.
    func tokens(_ a: Attribution, type: String, _ value: Double?, session: String?, project: String) {
        let type = UsageStore.clean(type)
        add("claude_tokens_total", a.labels + [("type", type)], value)
        perSession("claude_session_tokens_total", [("model", a.model), ("type", type)], value, session, project)
    }

    /// Claude Code's own cost estimate, in US dollars.
    func cost(_ a: Attribution, _ value: Double?, session: String?, project: String) {
        add("claude_cost_usd_total", a.labels, value)
        perSession("claude_session_cost_usd_total", [("model", a.model)], value, session, project)
    }

    private func perSession(_ name: String, _ labels: [(String, String)], _ value: Double?, _ session: String?, _ project: String) {
        guard let session, !session.isEmpty, let value, value > 0 else { return }
        let short = store.admitSession(session, now: clock())
        add(name, labels + [("session", short), ("project", project)], value)
    }

    func sessionStarted(startType: String?, _ v: Double? = 1) { add("claude_sessions_total", [("start_type", UsageStore.clean(startType))], v) }
    func activeSeconds(type: String?, _ v: Double?) { add("claude_active_seconds_total", [("type", UsageStore.clean(type))], v) }
    func lines(type: String?, model: String?, _ v: Double?) {
        add("claude_lines_total", [("type", UsageStore.clean(type)), ("model", UsageStore.clean(model))], v)
    }
    func commits(_ v: Double?) { add("claude_commits_total", [], v) }
    func pullRequests(_ v: Double?) { add("claude_pull_requests_total", [], v) }
    func editDecision(tool: String?, decision: String?, source: String?, language: String?, _ v: Double?) {
        add("claude_edit_decisions_total", [("tool", UsageStore.clean(tool)), ("decision", UsageStore.clean(decision)),
                                            ("source", UsageStore.clean(source)), ("language", UsageStore.clean(language))], v)
    }

    func prompt() { add("claude_prompts_total", [], 1) }

    func apiRequest(model: String, source: String, outcome: String, seconds: Double?, ttft: Double?) {
        add("claude_api_requests_total", [("model", model), ("source", source), ("outcome", UsageStore.clean(outcome))], 1)
        observe("claude_api_request_seconds", [("model", model)], seconds, Self.apiBuckets)
        observe("claude_api_ttft_seconds", [("model", model)], ttft, Self.ttftBuckets)
    }

    func apiError(model: String, status: String?) {
        add("claude_api_errors_total", [("model", model), ("status", UsageStore.clean(status, default: "network"))], 1)
    }

    func apiRefusal(model: String) { add("claude_api_refusals_total", [("model", model)], 1) }

    func toolCall(tool: String?, ok: Bool, seconds: Double?, resultBytes: Double?, inputBytes: Double?) {
        let tool = UsageStore.clean(tool)
        add("claude_tool_calls_total", [("tool", tool), ("outcome", ok ? "ok" : "error")], 1)
        observe("claude_tool_seconds", [("tool", tool)], seconds, Self.toolBuckets)
        add("claude_tool_result_bytes_total", [("tool", tool)], resultBytes)
        add("claude_tool_input_bytes_total", [("tool", tool)], inputBytes)
    }

    func toolDecision(tool: String?, decision: String?, source: String?) {
        add("claude_tool_decisions_total", [("tool", UsageStore.clean(tool)), ("decision", UsageStore.clean(decision)),
                                            ("source", UsageStore.clean(source))], 1)
    }

    func compaction(trigger: String?, before: Double?, after: Double?) {
        let trigger = UsageStore.clean(trigger)
        add("claude_compactions_total", [("trigger", trigger)], 1)
        add("claude_compaction_tokens_total", [("trigger", trigger), ("phase", "before")], before)
        add("claude_compaction_tokens_total", [("trigger", trigger), ("phase", "after")], after)
    }

    func subagentRun(agent: String?, toolUses: Double?, seconds: Double?) {
        let agent = UsageStore.clean(agent)
        add("claude_subagent_runs_total", [("agent", agent)], 1)
        add("claude_subagent_tool_uses_total", [("agent", agent)], toolUses)
        add("claude_subagent_seconds_total", [("agent", agent)], seconds)
    }

    // MARK: - What requests were made of (session files, with either source)

    static let estimateBuckets: [Double] = [0.5, 0.67, 0.8, 0.9, 0.95, 1.05, 1.1, 1.25, 1.5, 2]

    /// A request's tokens by what they carried (`category`) and how they were
    /// billed (`kind`: cache_read, cache_write, cache_rewrite, input, output).
    func requestTokens(category: String, kind: String, model: String, source: String, _ v: Double) {
        add("claude_request_tokens_total", [("category", category), ("kind", kind), ("model", model), ("source", source)], v)
    }

    /// The same tokens weighted by price, in uncached-input tokens of the
    /// request's model (cache reads 0.1, 0.05 or 0.025, cache writes 1.25 or 2, output 5).
    /// `size` is the request's context size band.
    func pricedTokens(category: String, model: String, source: String, size: String, _ v: Double) {
        add("claude_priced_tokens_total", [("category", category), ("model", model), ("source", source), ("size", size)], v)
    }

    /// The same priced tokens by how they were billed (cache_read, cache_write,
    /// cache_rewrite, input, output).
    func pricedTokens(kind: String, model: String, source: String, _ v: Double) {
        add("claude_priced_tokens_by_kind_total", [("kind", kind), ("model", model), ("source", source)], v)
    }

    /// One tool's (or MCP server's) share of requests: `part` is definition,
    /// listing, instructions, call or result.
    func toolContext(tool: String, server: String, part: String, tokens: Double, priced: Double) {
        let labels = [("tool", tool), ("server", server), ("part", part)]
        add("claude_tool_tokens_total", labels, tokens)
        add("claude_tool_priced_tokens_total", labels, priced)
    }

    /// A tool was offered to Claude in a request: `state` loaded (its
    /// definition was sent) or deferred (found on demand).
    func toolOffered(tool: String, server: String, state: String) {
        add("claude_tool_offered_total", [("tool", tool), ("server", server), ("state", state)], 1)
    }

    func toolUse(tool: String, server: String) {
        add("claude_tool_uses_total", [("tool", tool), ("server", server)], 1)
    }

    /// `coverage`: full (everything the request carried is in the session
    /// files), partial (earlier lines missing), no_shape (no tool list).
    func contextRequest(model: String, source: String, size: String, coverage: String) {
        add("claude_context_requests_total", [("model", model), ("source", source), ("size", size), ("coverage", coverage)], 1)
    }

    /// Estimated size of a request's parts over its exact size, before scaling.
    func contextEstimate(ratio: Double) {
        observe("claude_context_estimate_ratio", [], ratio, Self.estimateBuckets)
    }

    /// How big the latest request of a session was: the context it carried.
    func sessionContext(session: String, project: String, tokens: Double) {
        guard !session.isEmpty else { return }
        let short = store.admitSession(session, now: clock())
        store.set("claude_session_context_tokens", [("session", short), ("project", project)], tokens, now: clock())
    }

    /// Bounds a free-form query source to a few categories.
    static func sourceCategory(_ q: String?) -> String {
        let q = q ?? ""
        if q.isEmpty || q == "main" || q == "sdk" || q.hasPrefix("repl_main_thread") { return "main" }
        if q == "subagent" || q.hasPrefix("agent") { return "subagent" }
        if q == "compact" { return "compact" }
        if q == "auxiliary" || q.hasPrefix("plugin_model_") { return UsageStore.clean(q) }
        if ["model_validation", "quota_check", "verify_api_key"].contains(q) { return "check" }
        return "other"
    }

    /// A number Claude Code sent as a number or as text.
    static func number(_ s: String?) -> Double? {
        guard let s, let d = Double(s), d.isFinite else { return nil }
        return d
    }
}
