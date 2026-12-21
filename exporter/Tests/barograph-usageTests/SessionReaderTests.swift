#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
@testable import barograph_usage

/// A fake ~/.claude with one project, in a temporary folder.
final class FakeClaude {
    let home: String
    let claude: String
    let project: String
    let statePath: String
    var now: Double = 1_800_000_000

    init() {
        home = NSTemporaryDirectory() + "barograph-reader-\(UUID().uuidString)"
        claude = home + "/.claude"
        project = claude + "/projects/" + Projects.folderName(forPath: home) + "-Projects-shop"
        statePath = home + "/reader-state.json"
        try? FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(atPath: home) }

    func reader(_ usage: ClaudeUsage) -> SessionReader {
        SessionReader(claudeDir: claude, statePath: statePath, usage: usage, home: home, clock: { [unowned self] in now })
    }

    func append(_ file: String, _ lines: [[String: Any]]) {
        let path = project + "/" + file
        if !FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            _ = FileManager.default.createFile(atPath: path, contents: nil)
        }
        let h = FileHandle(forWritingAtPath: path)!
        h.seekToEndOfFile()
        for l in lines { h.write(try! JSONSerialization.data(withJSONObject: l) + Data([10])) }
        h.closeFile()
    }

    func appendRaw(_ file: String, _ text: String) {
        let h = FileHandle(forWritingAtPath: project + "/" + file)!
        h.seekToEndOfFile()
        h.write(Data(text.utf8))
        h.closeFile()
    }

    var stamp: String { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: now)) }

    func assistant(id: String, model: String = "claude-opus-5-5", input: Int = 10, output: Int, cacheRead: Int = 0,
                   tool: (id: String, name: String)? = nil, sidechain: Bool = false) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": "Here is the AWS key you asked for: AKIAEXAMPLESECRET"]]
        if let tool { content.append(["type": "tool_use", "id": tool.id, "name": tool.name, "input": ["command": "cat .env"]]) }
        return ["type": "assistant", "sessionId": "s1-aaaaaaaa", "timestamp": stamp, "isSidechain": sidechain,
                "requestId": "req_" + id,
                "message": ["id": id, "model": model, "role": "assistant", "content": content,
                            "usage": ["input_tokens": input, "output_tokens": output, "cache_read_input_tokens": cacheRead,
                                      "cache_creation_input_tokens": 0]]]
    }

    func toolResult(_ id: String, error: Bool = false) -> [String: Any] {
        ["type": "user", "sessionId": "s1-aaaaaaaa", "timestamp": stamp,
         "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "is_error": error,
                                                  "content": "DB_PASSWORD=hunter2"]]]]
    }

    func prompt(_ text: String) -> [String: Any] {
        ["type": "user", "sessionId": "s1-aaaaaaaa", "timestamp": stamp, "message": ["role": "user", "content": text]]
    }
}

let opus: [(String, String)] = [("model", "claude-opus-5-5"), ("source", "main"), ("agent", "none"), ("skill", "none"),
                                ("plugin", "none"), ("mcp_server", "none"), ("mcp_tool", "none"), ("effort", "none"),
                                ("speed", "normal")]

@Suite(.serialized) struct SessionFiles {
    @Test func filesThatExistedAtFirstRunAreReadFromTheirEnd() {
        let fake = FakeClaude()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_old", output: 999)])
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == nil)
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_new", output: 5)])
        reader.scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 5)
    }

    @Test func countsOfOneAreCountedAndTrueIsNoNumber() throws {
        // Swift lets the JSON numbers 0 and 1 pass as Bool: a parser that refuses Bool that way drops them.
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(#"{"one":1,"zero":0,"oneD":1.0,"yes":true,"no":false}"#.utf8)) as? [String: Any])
        #expect(SessionReader.num(obj["one"]) == 1)
        #expect(SessionReader.num(obj["zero"]) == 0)
        #expect(SessionReader.num(obj["oneD"]) == 1)
        #expect(SessionReader.num(obj["yes"]) == nil)
        #expect(SessionReader.num(obj["no"]) == nil)
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", input: 1, output: 1)])
        reader.scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "input")]) == 1)
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 1)
    }

    @Test func aResponseWrittenAsSeveralLinesCountsOnce() {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()   // first run: nothing yet
        fake.append("s1-aaaaaaaa.jsonl", [
            fake.assistant(id: "msg_1", output: 3, cacheRead: 100),
            fake.assistant(id: "msg_1", output: 40, cacheRead: 100),   // same response, final usage
            fake.assistant(id: "msg_2", output: 7),
        ])
        reader.scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 47)
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "cacheRead")]) == 100)
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "input")]) == 20)
        #expect(usage.store.value("claude_api_requests_total", [("model", "claude-opus-5-5"), ("source", "main"), ("outcome", "ok")]) == 2)
        #expect(usage.store.value("claude_session_tokens_total",
                                  [("model", "claude-opus-5-5"), ("type", "output"), ("session", "s1-aaaaa"), ("project", "Projects-shop")]) == 47)
        #expect(usage.store.value("claude_sessions_total", [("start_type", "new")]) == 1)
    }

    @Test func toolCallsPromptsAndErrors() {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", [fake.prompt("deploy the shop"), fake.assistant(id: "msg_1", output: 1, tool: ("tu_1", "Bash"))])
        fake.now += 3
        fake.append("s1-aaaaaaaa.jsonl", [
            fake.toolResult("tu_1", error: true),
            fake.prompt("<local-command-stdout>total 0</local-command-stdout>"),
            ["type": "assistant", "sessionId": "s1-aaaaaaaa", "timestamp": fake.stamp, "isApiErrorMessage": true, "apiErrorStatus": 529,
             "message": ["id": "msg_err", "model": "claude-opus-5-5", "content": [["type": "text", "text": "API Error: overloaded"]]]],
        ])
        reader.scan()
        #expect(usage.store.value("claude_prompts_total", []) == 1)
        #expect(usage.store.value("claude_tool_calls_total", [("tool", "Bash"), ("outcome", "error")]) == 1)
        #expect(usage.store.value("claude_tool_seconds_sum", [("tool", "Bash")]) == 3)
        #expect(usage.store.value("claude_tool_result_bytes_total", [("tool", "Bash")]) == 19)  // "DB_PASSWORD=hunter2"
        #expect(usage.store.value("claude_api_errors_total", [("model", "claude-opus-5-5"), ("status", "529")]) == 1)
        let body = exposition(usage)
        for secret in ["hunter2", "AKIAEXAMPLESECRET", "deploy the shop", "cat .env", "overloaded"] { #expect(!body.contains(secret)) }
    }

    @Test func subagentFilesCountAsSubagentWork() {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        fake.append("s1-aaaaaaaa/subagents/agent-1.jsonl", [fake.assistant(id: "msg_sub", output: 8)])
        reader.scan()
        var sub = opus
        sub[1] = ("source", "subagent")
        #expect(usage.store.value("claude_tokens_total", sub + [("type", "output")]) == 8)
        #expect(usage.store.value("claude_subagent_runs_total", [("agent", "none")]) == 1)
    }

    @Test func costComesFromClaudeCodesOwnTotals() {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        func cost(_ total: Double, _ opusCost: Double, _ added: Int) -> [String: Any] {
            ["type": "cost-state", "sessionId": "s1-aaaaaaaa", "totalCostUSD": total, "totalLinesAdded": added, "totalLinesRemoved": 0,
             "modelUsage": ["claude-opus-5-5": ["costUSD": opusCost, "inputTokens": 1]]]
        }
        fake.append("s1-aaaaaaaa.jsonl", [cost(1.25, 1.25, 10)])
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", [cost(2.0, 2.0, 30), cost(2.0, 2.0, 30)])
        reader.scan()
        #expect(usage.store.value("claude_cost_usd_total", [("model", "claude-opus-5-5"), ("source", "main"), ("agent", "none"),
                                                            ("skill", "none"), ("plugin", "none"), ("mcp_server", "none"),
                                                            ("mcp_tool", "none"), ("effort", "none"), ("speed", "normal")]) == 2.0)
        #expect(usage.store.value("claude_lines_total", [("type", "added"), ("model", "none")]) == 30)
    }

    @Test func aSessionSeenMidwayOnlySetsABaseline() {
        let fake = FakeClaude()
        fake.append("s1-aaaaaaaa.jsonl", [fake.prompt("old")])
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()   // existed at first run
        fake.append("s1-aaaaaaaa.jsonl", [["type": "cost-state", "sessionId": "s1-aaaaaaaa", "totalCostUSD": 50.0]])
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", [["type": "cost-state", "sessionId": "s1-aaaaaaaa", "totalCostUSD": 50.5]])
        reader.scan()
        let unknown: [(String, String)] = [("model", "unknown")] + opus.dropFirst()
        #expect(usage.store.value("claude_cost_usd_total", unknown) == 0.5)
    }

    @Test func offsetsSurviveARestart() {
        let fake = FakeClaude()
        let first = ClaudeUsage()
        var reader = fake.reader(first)
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5)])
        reader.scan()
        let second = ClaudeUsage()
        reader = fake.reader(second)
        reader.scan()
        #expect(second.store.value("claude_tokens_total", opus + [("type", "output")]) == nil)
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_2", output: 6)])
        reader.scan()
        #expect(second.store.value("claude_tokens_total", opus + [("type", "output")]) == 6)
    }

    @Test func aResponseSplitByARestartCountsOnce() {
        let fake = FakeClaude()
        var reader = fake.reader(ClaudeUsage())
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5, tool: ("tu_1", "Bash"))])
        reader.scan()
        let second = ClaudeUsage()
        reader = fake.reader(second)
        reader.scan()
        // The rest of the same response, and its tool's result, are written after the restart.
        fake.now += 2
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 7), fake.toolResult("tu_1")])
        reader.scan()
        #expect(second.store.value("claude_tokens_total", opus + [("type", "output")]) == 2)
        #expect(second.store.value("claude_tokens_total", opus + [("type", "input")]) == nil)
        #expect(second.store.value("claude_tool_calls_total", [("tool", "Bash"), ("outcome", "ok")]) == 1)
    }

    @Test func aBigFileSplitByARestartStillCountsOnce() {
        let fake = FakeClaude()
        var reader = fake.reader(ClaudeUsage())
        reader.scan()
        let filler = (0..<6).map { i -> [String: Any] in
            ["type": "user", "timestamp": fake.stamp, "uuid": "u\(i)",
             "message": ["role": "user", "content": String(repeating: "x", count: 1000)]]
        }
        fake.append("s1-aaaaaaaa.jsonl", filler + [fake.assistant(id: "msg_1", output: 5, tool: ("tu_1", "Bash"))])
        reader.scan()
        // Too big to read again whole: only its last 2,000 bytes are, which start
        // inside a filler line and still hold the open response and tool call.
        let second = ClaudeUsage()
        reader = SessionReader(claudeDir: fake.claude, statePath: fake.statePath, usage: second, home: fake.home,
                               clock: { fake.now }, replayLimit: 3000, tailReplayBytes: 2000)
        reader.scan()
        fake.now += 2
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 7), fake.toolResult("tu_1")])
        reader.scan()
        #expect(second.store.value("claude_tokens_total", opus + [("type", "output")]) == 2)
        #expect(second.store.value("claude_tool_calls_total", [("tool", "Bash"), ("outcome", "ok")]) == 1)
        #expect(second.store.value("claude_reader_lines_total", [("result", "unexpected")]) == nil)
    }

    @Test func aTailReplayStartingExactlyAtALineKeepsThatLine() {
        let fake = FakeClaude()
        var reader = fake.reader(ClaudeUsage())
        reader.scan()
        let path = fake.project + "/s1-aaaaaaaa.jsonl"
        let size = { (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0 }
        fake.append("s1-aaaaaaaa.jsonl", [["type": "user", "timestamp": fake.stamp, "uuid": "u0",
                                           "message": ["role": "user", "content": String(repeating: "x", count: 4000)]]])
        let before = size()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5, tool: ("tu_1", "Bash"))])
        reader.scan()
        // The tail to read again is exactly the response's line.
        let second = ClaudeUsage()
        reader = SessionReader(claudeDir: fake.claude, statePath: fake.statePath, usage: second, home: fake.home,
                               clock: { fake.now }, replayLimit: 3000, tailReplayBytes: size() - before)
        reader.scan()
        fake.now += 2
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 7), fake.toolResult("tu_1")])
        reader.scan()
        #expect(second.store.value("claude_tokens_total", opus + [("type", "output")]) == 2)
        #expect(second.store.value("claude_tool_calls_total", [("tool", "Bash"), ("outcome", "ok")]) == 1)
    }

    @Test func anIncompleteLineWaitsForTheRest() {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", [])
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: fake.assistant(id: "msg_1", output: 9)), as: UTF8.self)
        fake.appendRaw("s1-aaaaaaaa.jsonl", String(line.prefix(40)))
        reader.scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == nil)
        fake.appendRaw("s1-aaaaaaaa.jsonl", String(line.dropFirst(40)) + "\n")
        reader.scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 9)
    }

    @Test func copiedHistoryIsNotCountedAgain() {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        let old = fake.assistant(id: "msg_parent", output: 500)   // written a day before the fork
        fake.now += 86400
        fake.append("s2-bbbbbbbb.jsonl", [old, fake.assistant(id: "msg_fork", output: 2)])
        reader.scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 2)
    }

    @Test func linksAndOtherFilesAreNotRead() throws {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        let outside = fake.home + "/outside.jsonl"
        _ = FileManager.default.createFile(atPath: outside, contents: try JSONSerialization.data(withJSONObject: fake.assistant(id: "x", output: 77)) + Data([10]))
        symlink(outside, fake.project + "/linked.jsonl")
        symlink(fake.home, fake.claude + "/projects/linked-project")
        reader.scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == nil)
        #expect(!reader.listFiles().contains { $0.hasPrefix("linked-project") })
    }

    @Test func unknownLinesAreCountedNotGuessed() {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", [["type": "assistant", "message": ["content": "no usage here"]], ["type": "future-thing"]])
        fake.appendRaw("s1-aaaaaaaa.jsonl", "{not json\n")
        reader.scan()
        #expect(usage.store.value("claude_reader_lines_total", [("result", "unexpected")]) == 1)
        #expect(usage.store.value("claude_reader_lines_total", [("result", "ignored")]) == 1)
        #expect(usage.store.value("claude_reader_lines_total", [("result", "unparsed")]) == 1)
    }

    @Test func aHugeLineIsSkipped() {
        let fake = FakeClaude()
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        fake.append("s1-aaaaaaaa.jsonl", [])
        fake.appendRaw("s1-aaaaaaaa.jsonl", String(repeating: "x", count: SessionReader.maxLineBytes + 10) + "\n")
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_after", output: 4)])
        reader.scan()
        reader.scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 4)
        #expect(usage.store.value("claude_reader_lines_total", [("result", "skipped_long")]) == 1)
    }

    @Test func projectLabelsDropTheHomeFolder() {
        let p = Projects(root: "/x", home: "/Users/jane.doe")
        #expect(p.label(forFolder: "-Users-jane-doe-Projects-shop") == "Projects-shop")
        #expect(p.label(forFolder: "-Users-jane-doe") == "home")
        #expect(p.label(forFolder: "-opt-work") == "-opt-work")
    }
}
