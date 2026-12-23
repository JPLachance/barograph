import Foundation
import Testing
@testable import barograph_usage

/// Session-file lines for one conversation, linked by uuid and parentUuid.
struct Conversation {
    var lines: [[String: Any]] = []
    var last: String?
    var n = 0

    mutating func link(_ line: [String: Any]) {
        n += 1
        var l = line
        let id = "uuid-\(n)"
        l["uuid"] = id
        l["parentUuid"] = last ?? NSNull()
        l["sessionId"] = "s1-aaaaaaaa"
        lines.append(l)
        last = id
    }

    mutating func shape(_ hash: String, system: String, tools: [[String: Any]]) {
        lines.append(["type": "api-request-shape", "shapeHash": hash, "shape": ["system": [["type": "text", "text": system]], "tools": tools]])
    }

    mutating func prompt(_ text: String) { link(["type": "user", "message": ["role": "user", "content": text]]) }

    mutating func request(_ id: String, shape: String?, read: Int, write: Int, write1h: Int = 0, input: Int, output: Int,
                          content: [[String: Any]]) {
        if let shape { lines.append(["type": "api-request", "id": id, "shapeHash": shape]) }
        link(["type": "assistant", "requestRef": id,
              "message": ["id": "msg_" + id, "model": "claude-opus-5-5", "role": "assistant", "content": content,
                          "usage": ["input_tokens": input, "output_tokens": output, "cache_read_input_tokens": read,
                                    "cache_creation_input_tokens": write,
                                    "cache_creation": ["ephemeral_1h_input_tokens": write1h, "ephemeral_5m_input_tokens": write - write1h]]]])
    }

    mutating func result(_ toolUseId: String, _ text: String) {
        link(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": toolUseId, "content": text]]]])
    }

    mutating func attachment(_ a: [String: Any], rendered: String) {
        link(["type": "attachment", "attachment": a, "rendered": [["content": rendered]], "renderedRole": "system"])
    }
}

func tool(_ name: String, _ description: String, deferred: Bool = false) -> [String: Any] {
    var t: [String: Any] = ["name": name, "description": description, "input_schema": ["type": "object"]]
    if deferred { t["defer_loading"] = true }
    return t
}

/// Sums every series of `name` whose labels include all of `matching`.
func total(_ usage: ClaudeUsage, _ name: String, _ matching: [(String, String)] = []) -> Double {
    usage.store.values(name).filter { labels, _ in
        matching.allSatisfy { m in labels.contains { $0 == m } }
    }.reduce(0) { $0 + $1.1 }
}

func feed(_ tracker: ContextTracker, _ c: Conversation, file: String = "p/s1-aaaaaaaa.jsonl", emit: Bool = true) {
    for l in c.lines {
        tracker.line(l, file: file, subagent: false, session: "s1-aaaaaaaa", project: "shop", emit: emit, now: 1_800_000_000)
    }
}

/// A conversation with a shape (system prompt, a built-in tool, a loaded and a
/// deferred MCP tool), a prompt, a Bash call and its result, and a second request.
func shopConversation() -> Conversation {
    var c = Conversation()
    c.shape("h1", system: String(repeating: "s", count: 2000),
            tools: [tool("Bash", String(repeating: "b", count: 800)), tool("mcp__shop__query", String(repeating: "q", count: 400)),
                    tool("mcp__shop__orders", String(repeating: "o", count: 4000), deferred: true)])
    c.prompt("deploy the shop with AKIAEXAMPLESECRET")
    c.request("r1", shape: "h1", read: 0, write: 1200, write1h: 1200, input: 10, output: 50,
              content: [["type": "tool_use", "id": "tu_1", "name": "Bash", "input": ["command": "cat .env"]]])
    c.result("tu_1", String(repeating: "DB_PASSWORD=hunter2\n", count: 100))
    c.request("r2", shape: "h1", read: 1200, write: 800, write1h: 800, input: 5, output: 20,
              content: [["type": "text", "text": "Done. The password is hunter2."]])
    return c
}

@Suite struct ContextMakeup {
    @Test func theSplitAddsUpToTheExactTokens() {
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), shopConversation())
        let input = usage.store.values("claude_request_tokens_total").filter { labels, _ in !labels.contains { $0 == ("kind", "output") } }
        let inputTotal: Double = input.reduce(0) { $0 + $1.1 }
        #expect(abs(inputTotal - 3215) < 0.01)
        #expect(abs(total(usage, "claude_request_tokens_total", [("kind", "output")]) - 70) < 0.01)
        for category in ["system_prompt", "tool_definitions", "mcp_tool_definitions", "your_messages", "claude_tool_calls", "tool_results"] {
            #expect(total(usage, "claude_request_tokens_total", [("category", category)]) > 0, "\(category)")
        }
        // The deferred tool costs nothing until found; the second request re-reads the first from the cache.
        #expect(total(usage, "claude_tool_tokens_total", [("tool", "mcp__shop__orders")]) == 0)
        #expect(total(usage, "claude_request_tokens_total", [("kind", "cache_rewrite")]) == 0)
        #expect(total(usage, "claude_context_requests_total", [("coverage", "full")]) == 2)
        #expect(total(usage, "claude_context_estimate_ratio_count") == 2)
    }

    @Test func eachToolsShareAndUsesAreRecorded() {
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), shopConversation())
        #expect(total(usage, "claude_tool_offered_total", [("tool", "Bash"), ("state", "loaded")]) == 2)
        #expect(total(usage, "claude_tool_offered_total", [("tool", "mcp__shop__orders"), ("server", "shop"), ("state", "deferred")]) == 2)
        #expect(total(usage, "claude_tool_uses_total", [("tool", "Bash"), ("server", "builtin")]) == 1)
        #expect(total(usage, "claude_tool_uses_total", [("tool", "mcp__shop__query")]) == 0)
        for part in ["definition", "call", "result"] {
            #expect(total(usage, "claude_tool_tokens_total", [("tool", "Bash"), ("part", part)]) > 0, "\(part)")
            #expect(total(usage, "claude_tool_priced_tokens_total", [("tool", "Bash"), ("part", part)]) > 0, "\(part)")
        }
        #expect(total(usage, "claude_tool_tokens_total", [("tool", "mcp__shop__query"), ("server", "shop"), ("part", "definition")]) > 0)
        // The tool result is in the second request only.
        let result = total(usage, "claude_tool_tokens_total", [("tool", "Bash"), ("part", "result")])
        #expect(result > 300 && result < 1000)
    }

    /// The same table as test_a_cache_read_is_priced_by_model in claude-report-test.py.
    @Test(arguments: [
        ("claude-opus-5-6", 0.05),
        ("claude-opus-5-5", 0.05),
        ("claude-opus-5-5[1m]", 0.05),
        ("anthropic/claude-opus-5.6", 0.05),
        ("claude-opus-4.8", 0.1),
        ("global.anthropic.claude-opus-5-6", 0.05),
        ("claude-sonnet-5-6", 0.05),
        ("claude-sonnet-5-5", 0.05),
        ("claude-opus-6", 0.05),
        ("claude-opus-5", 0.1),
        ("claude-opus-4-8", 0.1),
        ("claude-sonnet-4-20250514", 0.1),
        ("claude-sonnet-4-5@20250929", 0.1),
        ("claude-3-5-sonnet-20241022", 0.1),
        ("claude-fable-5-2", 0.025),
        ("claude-mythos-5-1", 0.025),
        ("claude-fable-5", 0.1),
        ("claude-haiku-5-5", 0.1),
        ("unknown", 0.1),
        ("", 0.1),
    ])
    func cacheReadsArePricedByModel(model: String, weight: Double) {
        #expect(ContextTracker.cacheReadWeight(model) == weight)
    }

    @Test func pricesFollowTheKindOfEachToken() {
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), shopConversation())
        // 1h cache writes cost 2, reads 0.05 on Opus 5.5, uncached input 1, output 5.
        let first: Double = 1200 * 2 + 10
        let second: Double = 1200 * 0.05 + 800 * 2 + 5
        let expected: Double = first + second + 70 * 5
        #expect(abs(total(usage, "claude_priced_tokens_total") - expected) < 0.01)
        #expect(abs(total(usage, "claude_priced_tokens_by_kind_total") - expected) < 0.01)
        #expect(abs(total(usage, "claude_priced_tokens_by_kind_total", [("kind", "output")]) - 350) < 0.01)
        #expect(total(usage, "claude_priced_tokens_total", [("size", "under_50k")]) > 0)
    }

    @Test func aCacheMissAfterABreakIsARewrite() {
        var c = shopConversation()
        c.prompt("and now?")
        c.request("r3", shape: "h1", read: 0, write: 2100, input: 5, output: 3, content: [["type": "text", "text": "ok"]])
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), c)
        #expect(total(usage, "claude_request_tokens_total", [("kind", "cache_rewrite")]) > 1500)
    }

    @Test func nothingButSizesAndNamesIsKept() {
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), shopConversation())
        let body = exposition(usage)
        for secret in ["hunter2", "AKIAEXAMPLESECRET", "deploy the shop", "cat .env", "uuid-", "r1", "msg_"] {
            #expect(!body.contains(secret), "\(secret)")
        }
    }

    @Test func aRequestWithoutItsToolListOrEarlierLinesSaysSo() {
        var c = Conversation()
        c.last = "uuid-from-before-barograph"
        c.prompt("hello")
        c.request("r1", shape: nil, read: 5000, write: 0, input: 10, output: 1, content: [["type": "text", "text": "hi"]])
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), c)
        #expect(total(usage, "claude_context_requests_total", [("coverage", "no_shape")]) == 1)
        #expect(total(usage, "claude_request_tokens_total", [("category", "not_in_session_files")]) > 4900)
        #expect(total(usage, "claude_context_estimate_ratio_count") == 0)
    }

    @Test func listsAndInstructionsAreSplitPerToolAndServer() {
        var c = Conversation()
        c.shape("h1", system: "sys", tools: [tool("Bash", "run")])
        c.attachment(["type": "deferred_tools_delta", "addedNames": ["mcp__shop__orders", "WebFetch"],
                      "addedLines": [String(repeating: "o", count: 300), String(repeating: "w", count: 100)]],
                     rendered: String(repeating: "x", count: 450))
        c.attachment(["type": "mcp_instructions_delta", "addedNames": ["shop"], "addedBlocks": [String(repeating: "i", count: 900)]],
                     rendered: String(repeating: "y", count: 1000))
        c.prompt("hi")
        c.request("r1", shape: "h1", read: 0, write: 1000, input: 0, output: 1, content: [["type": "text", "text": "ok"]])
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), c)
        let orders = total(usage, "claude_tool_tokens_total", [("tool", "mcp__shop__orders"), ("part", "listing")])
        let fetch = total(usage, "claude_tool_tokens_total", [("tool", "WebFetch"), ("server", "builtin"), ("part", "listing")])
        #expect(orders > 2.5 * fetch && fetch > 0)
        #expect(total(usage, "claude_tool_tokens_total", [("server", "shop"), ("part", "instructions")]) > orders)
        #expect(total(usage, "claude_request_tokens_total", [("category", "tool_skill_agent_lists")]) > 0)
    }

    @Test func instructionsJoinTheirServersTools() {
        var c = Conversation()
        c.shape("h1", system: "sys", tools: [tool("mcp__claude_ai_Gmail__search", "find mail"),
                                             tool("mcp__plugin_x_docs__read", "read docs")])
        c.attachment(["type": "mcp_instructions_delta", "addedNames": ["claude.ai Gmail", "plugin:x:docs"],
                      "addedBlocks": [String(repeating: "i", count: 400), String(repeating: "j", count: 400)]],
                     rendered: String(repeating: "y", count: 850))
        c.prompt("hi")
        c.request("r1", shape: "h1", read: 0, write: 1000, input: 0, output: 1, content: [["type": "text", "text": "ok"]])
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), c)
        #expect(total(usage, "claude_tool_tokens_total", [("server", "claude_ai_Gmail"), ("part", "instructions")]) > 0)
        #expect(total(usage, "claude_tool_tokens_total", [("server", "plugin_x_docs"), ("part", "instructions")]) > 0)
        #expect(total(usage, "claude_tool_tokens_total", [("server", "claude.ai Gmail")]) == 0)
        #expect(ToolNames.toolPrefixForm("claude.ai Google Drive") == "claude_ai_Google_Drive")
        #expect(ToolNames.toolPrefixForm("my-server_2") == "my-server_2")
        #expect(ToolNames.toolPrefixForm("café") == "caf_")
    }

    @Test func aCompactionStartsANewContext() {
        var c = shopConversation()
        c.last = nil
        c.link(["type": "system", "subtype": "compact_boundary", "compactMetadata": ["trigger": "auto", "preTokens": 2000]])
        c.link(["type": "user", "isCompactSummary": true, "message": ["role": "user", "content": "Summary of the work."]])
        c.request("r3", shape: "h1", read: 0, write: 1500, input: 5, output: 3, content: [["type": "text", "text": "ok"]])
        let usage = ClaudeUsage()
        let tracker = ContextTracker(usage: usage)
        feed(tracker, c)
        #expect(total(usage, "claude_request_tokens_total", [("category", "compaction_summary")]) > 0)
        // The Bash result from before the compaction is not in the third request.
        let before = ClaudeUsage()
        feed(ContextTracker(usage: before), shopConversation())
        #expect(abs(total(usage, "claude_tool_tokens_total", [("part", "result")])
                    - total(before, "claude_tool_tokens_total", [("part", "result")])) < 0.01)
    }

    @Test func aCompactionLinkedToTheConversationStillStartsANewContext() {
        var c = shopConversation()
        // Here the boundary names the last line as its parent (Claude Code writes none today).
        c.link(["type": "system", "subtype": "compact_boundary", "compactMetadata": ["trigger": "auto", "preTokens": 2000]])
        c.link(["type": "user", "isCompactSummary": true, "message": ["role": "user", "content": "Summary of the work."]])
        c.request("r3", shape: "h1", read: 0, write: 1500, input: 5, output: 3, content: [["type": "text", "text": "ok"]])
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), c)
        let before = ClaudeUsage()
        feed(ContextTracker(usage: before), shopConversation())
        #expect(abs(total(usage, "claude_tool_tokens_total", [("part", "result")])
                    - total(before, "claude_tool_tokens_total", [("part", "result")])) < 0.01)
    }

    @Test func catchingUpCountsNothing() {
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), shopConversation(), emit: false)
        #expect(usage.store.seriesCount == 0)
    }

    @Test func sessionContextIsAGauge() {
        let usage = ClaudeUsage()
        feed(ContextTracker(usage: usage), shopConversation())
        #expect(usage.store.value("claude_session_context_tokens", [("session", "s1-aaaaa"), ("project", "shop")]) == 2005)
    }

    @Test func jsonLengthsMatchWhatTheRatesWereFittedOn() {
        // Python: len(json.dumps({"a": [1, "x\n"], "b": True, "c": None, "d": "é😀"})) == 66
        let v: [String: Any] = ["a": [1, "x\n"] as [Any], "b": true, "c": NSNull(), "d": "é😀"]
        #expect(ContextTracker.jsonLength(v) == 66)
        #expect(ToolNames.server(of: "mcp__shop__orders") == "shop")
        #expect(ToolNames.server(of: "Bash") == "builtin")
    }
}

@Suite(.serialized) struct ContextFromSessionFiles {
    @Test func withTheOTLPSourceOnlyTheMakeupIsRecorded() {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = SessionReader(claudeDir: fake.claude, statePath: fake.statePath, usage: usage, mode: .contextOnly,
                                   home: fake.home, clock: { fake.now })
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", shopConversation().lines)
        reader.scan()
        #expect(total(usage, "claude_tokens_total") == 0)
        #expect(total(usage, "claude_tool_calls_total") == 0)
        #expect(total(usage, "claude_sessions_total") == 0)
        #expect(total(usage, "claude_context_requests_total", [("coverage", "full")]) == 2)
        #expect(total(usage, "claude_reader_lines_total", [("result", "unexpected")]) == 0)
    }

    @Test func afterARestartTheContextIsRebuiltFromTheFile() {
        let fake = FakeClaude()
        var c = shopConversation()
        let first = ClaudeUsage()
        var reader = fake.reader(first)
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", c.lines)
        reader.scan()
        let second = ClaudeUsage()
        reader = fake.reader(second)
        reader.scan()
        c.lines = []
        c.prompt("more")
        c.request("r3", shape: "h1", read: 2000, write: 20, input: 5, output: 3, content: [["type": "text", "text": "ok"]])
        fake.append("s1-aaaaaaaa.jsonl", c.lines)
        reader.scan()
        #expect(total(second, "claude_context_requests_total", [("coverage", "full")]) == 1)
        #expect(total(second, "claude_tool_tokens_total", [("tool", "Bash"), ("part", "result")]) > 0)
        #expect(total(second, "claude_tokens_total", [("type", "cacheRead")]) == 2000)   // the earlier requests are not counted again
    }
}

/// The fixture barograph tune's test reads too (scripts/tests/fixtures/tune-context.jsonl):
/// both must price one MCP server's list entries and instructions, and another's
/// loaded definition, the same way. If this changes, change claude-tune-test.py too.
@Suite struct SharedWithTune {
    @Test func tuneAndTheTrackerPriceTheFixtureAlike() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("../scripts/tests/fixtures/tune-context.jsonl")
        let text = try String(contentsOf: url, encoding: .utf8)
        let usage = ClaudeUsage()
        let tracker = ContextTracker(usage: usage)
        for line in text.split(separator: "\n") {
            let obj = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            tracker.line(obj, file: "p/s1-aaaaaaaa.jsonl", subagent: false, session: "s1-aaaaaaaa", project: "shop",
                         emit: true, now: 1_800_000_000)
        }
        func priced(_ server: String, _ parts: [String]) -> Double {
            parts.reduce(0) { $0 + total(usage, "claude_tool_priced_tokens_total", [("server", server), ("part", $1)]) }
        }
        #expect(abs(priced("docs", ["listing", "instructions"]) - 1531.1616) < 0.01)
        #expect(abs(priced("shop", ["definition"]) - 644.3940) < 0.01)
    }
}
