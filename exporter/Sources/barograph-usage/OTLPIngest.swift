import Foundation

/// Turns Claude Code's OpenTelemetry metrics and events into barograph's
/// metrics. Only allowlisted attributes are read; everything else in a request
/// (the e-mail address and account ids on every record, prompt text, tool
/// arguments, error messages, request ids) is dropped here and never stored.
final class OTLPIngest {
    let usage: ClaudeUsage
    let projects: Projects?

    /// Last value of each cumulative stream, to turn it into increments
    /// (Claude Code sends deltas by default; cumulative if a user asks for it).
    private var lastCumulative: [String: (start: UInt64, value: Double)] = [:]
    private let lock = NSLock()
    static let maxStreams = 20_000

    init(usage: ClaudeUsage, projects: Projects?) {
        self.usage = usage
        self.projects = projects
    }

    /// Requests from another program (not Claude Code) are ignored.
    static func isClaudeCode(_ resource: Attributes) -> Bool {
        (resource["service.name"] ?? "").hasPrefix("claude-code")
    }

    func ingest(metrics: [ResourceMetrics]) {
        for rm in metrics where Self.isClaudeCode(rm.resource) {
            for m in rm.sums where m.name.hasPrefix("claude_code.") {
                for p in m.points {
                    let v = m.cumulative ? increment(m.name, rm.resource, p) : p.value
                    record(metric: m.name, p.attributes, v)
                }
            }
        }
    }

    private func record(metric name: String, _ a: Attributes, _ v: Double) {
        switch name {
        case "claude_code.token.usage":
            usage.tokens(attribution(a), type: a["type"] ?? "none", v, session: a["session.id"], project: project(a))
        case "claude_code.cost.usage":
            usage.cost(attribution(a), v, session: a["session.id"], project: project(a))
        case "claude_code.session.count":
            usage.sessionStarted(startType: a["start_type"], v)
        case "claude_code.active_time.total":
            usage.activeSeconds(type: a["type"], v)
        case "claude_code.lines_of_code.count":
            usage.lines(type: a["type"], model: a["model"], v)
        case "claude_code.commit.count":
            usage.commits(v)
        case "claude_code.pull_request.count":
            usage.pullRequests(v)
        case "claude_code.code_edit_tool.decision":
            usage.editDecision(tool: a["tool_name"], decision: a["decision"], source: a["source"], language: a["language"], v)
        default:
            break
        }
    }

    private func project(_ a: Attributes) -> String {
        projects?.project(ofSession: a["session.id"]) ?? "unknown"
    }

    func attribution(_ a: Attributes) -> Attribution {
        Attribution(
            model: UsageStore.clean(a["model"]),
            source: UsageStore.clean(a["query_source"], default: "main"),
            agent: UsageStore.clean(a["agent.name"]),
            skill: UsageStore.clean(a["skill.name"]),
            plugin: UsageStore.clean(a["plugin.name"]),
            mcpServer: UsageStore.clean(a["mcp_server.name"]),
            mcpTool: UsageStore.clean(a["mcp_tool.name"]),
            effort: UsageStore.clean(a["effort"]),
            speed: UsageStore.clean(a["speed"], default: "normal"))
    }

    /// The increase of a cumulative point since the last one of its stream. A new
    /// stream, a new start time or a lower value (a restarted Claude Code) counts
    /// from zero.
    private func increment(_ name: String, _ resource: Attributes, _ p: NumberPoint) -> Double {
        let id = ([name] + resource.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                  + p.attributes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }).joined(separator: "\u{0}")
        lock.lock(); defer { lock.unlock() }
        let last = lastCumulative[id]
        if last == nil, lastCumulative.count >= Self.maxStreams { lastCumulative.removeAll() }
        lastCumulative[id] = (p.startTimeNanos, p.value)
        guard let last, last.start == p.startTimeNanos, p.value >= last.value else { return p.value }
        return p.value - last.value
    }

    func ingest(logs: [ResourceLogs]) {
        for rl in logs where Self.isClaudeCode(rl.resource) {
            for r in rl.records { record(event: r) }
        }
    }

    private func record(event r: LogRecord) {
        let a = r.attributes
        var name = a["event.name"] ?? r.eventName ?? r.body ?? ""
        if name.hasPrefix("claude_code.") { name.removeFirst("claude_code.".count) }
        let model = UsageStore.clean(a["model"])
        let ms = { (key: String) -> Double? in ClaudeUsage.number(a[key]).map { $0 / 1000 } }
        switch name {
        case "user_prompt":
            // Queued or follow-up deliveries of the same prompt are not new prompts.
            if a["delivery.mode"] == nil { usage.prompt() }
        case "api_request":
            usage.apiRequest(model: model, source: ClaudeUsage.sourceCategory(a["query_source"]),
                             outcome: a["request_status"] ?? "ok", seconds: ms("duration_ms"), ttft: ms("ttft_ms"))
        case "api_error":
            usage.apiError(model: model, status: a["status_code"])
        case "api_refusal":
            usage.apiRefusal(model: model)
        case "tool_result":
            usage.toolCall(tool: a["tool_name"], ok: a["success"]?.lowercased() == "true", seconds: ms("duration_ms"),
                           resultBytes: ClaudeUsage.number(a["tool_result_size_bytes"]),
                           inputBytes: ClaudeUsage.number(a["tool_input_size_bytes"]))
        case "tool_decision":
            usage.toolDecision(tool: a["tool_name"], decision: a["decision"], source: a["source"])
        case "compaction":
            usage.compaction(trigger: a["trigger"], before: ClaudeUsage.number(a["pre_tokens"]),
                             after: ClaudeUsage.number(a["post_tokens"]))
        case "subagent_completed":
            usage.subagentRun(agent: a["agent_type"], toolUses: ClaudeUsage.number(a["total_tool_uses"]), seconds: ms("duration_ms"))
        default:
            break   // every other event, and every other attribute, is dropped
        }
    }
}
