#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
@testable import barograph_usage

/// The samples an import sent, as (timestamp in seconds, value), for one metric
/// and the labels given (others ignored), in time order.
private func samples(_ bodies: [String], _ name: String, _ labels: [String: String]) -> [(Double, Double)] {
    var out: [(Double, Double)] = []
    for body in bodies {
        for line in body.split(separator: "\n") where line.hasPrefix("barograph_" + name + "{") || line.hasPrefix("barograph_" + name + " ") {
            guard labels.allSatisfy({ line.contains("\($0.key)=\"\($0.value)\"") }) else { continue }
            let parts = line.split(separator: " ")
            guard parts.count >= 3, let v = Double(parts[parts.count - 2]), let ms = Double(parts[parts.count - 1]) else { continue }
            out.append((ms / 1000, v))
        }
    }
    return out.sorted { $0.0 < $1.0 }
}

/// A line with its place in the conversation tree (what the context tracker follows).
private func linked(_ line: [String: Any], _ uuid: String, after parent: String?) -> [String: Any] {
    var l = line
    l["uuid"] = uuid
    if let parent { l["parentUuid"] = parent }
    return l
}

private func minute(_ t: Double) -> Double { (t / 60).rounded(.down) * 60 }

private func costState(_ models: [String: Double]) -> [String: Any] {
    ["type": "cost-state", "sessionId": "s1-aaaaaaaa", "totalCostUSD": models.values.reduce(0, +),
     "modelUsage": models.mapValues { ["costUSD": $0] }]
}

@Suite(.serialized) struct ImportPastSessions {
    @Test func eachLineLandsAtItsOwnTime() {
        let fake = FakeClaude()
        let t0 = fake.now
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5)])
        fake.now += 2 * 86400
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_2", output: 7)])
        var bodies: [String] = []
        let (outcome, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, version: "test",
                                                now: fake.now + 600) { bodies.append($0); return true }
        #expect(ok)
        #expect(outcome.requests == 2)
        let out = samples(bodies, "claude_tokens_total", ["type": "output", "model": "claude-opus-5-5"])
        // A 0 before the first change, the total before each later change, then the new total.
        #expect(out.map(\.0) == [minute(t0) - 60, minute(t0), minute(fake.now) - 60, minute(fake.now)])
        #expect(out.map(\.1) == [0, 5, 5, 12])
        // The collector's own series covers the minutes something happened.
        #expect(samples(bodies, "claude_collector_info", ["source": "sessions"]).map(\.0) == [minute(t0), minute(fake.now)])
    }

    @Test func theLiveReaderGoesOnFromWhereTheImportEnded() {
        let fake = FakeClaude()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5), costState(["claude-opus-5-5": 1.25])])
        let (_, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, version: "test",
                                          now: fake.now + 60) { _ in true }
        #expect(ok)
        fake.now += 120
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_2", output: 7), costState(["claude-opus-5-5": 1.75])])
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        reader.scan()
        // Only what came after the import: no line counted twice, no cost lost or doubled.
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 7)
        #expect(usage.store.value("claude_cost_usd_total", opus) == 0.5)
    }

    @Test func onlyWhatBarographHasNotRecordedIsImported() {
        let fake = FakeClaude()
        let t0 = fake.now
        fake.append("s1-aaaaaaaa.jsonl", [linked(fake.assistant(id: "msg_1", output: 10), "u1", after: nil)])
        fake.now += 100   // the OpenTelemetry export already has this one
        fake.append("s1-aaaaaaaa.jsonl", [linked(fake.assistant(id: "msg_2", output: 10), "u2", after: "u1")])
        fake.now += 100   // and the live reader what it carried
        fake.append("s1-aaaaaaaa.jsonl", [linked(fake.assistant(id: "msg_3", output: 10), "u3", after: "u2"),
                                          costState(["claude-opus-5-5": 2.25])])
        var bodies: [String] = []
        let (_, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, usageBefore: t0 + 50,
                                          contextBefore: t0 + 150, version: "test", now: fake.now + 60) { bodies.append($0); return true }
        #expect(ok)
        #expect(samples(bodies, "claude_tokens_total", ["type": "output"]).last?.1 == 10)
        #expect(samples(bodies, "claude_api_requests_total", [:]).last?.1 == 1)
        // The session's cost is shared among all three requests; only the first one's share is new.
        #expect(samples(bodies, "claude_cost_usd_total", ["model": "claude-opus-5-5"]).last?.1 == 0.75)
        // Reports name the source that recorded usage, not the import, once barograph recorded it.
        #expect(samples(bodies, "claude_collector_info", [:]).allSatisfy { $0.0 < t0 + 50 })
        let context = samples(bodies, "claude_context_requests_total", [:])
        #expect(context.last?.1 == 2)
        #expect(context.allSatisfy { $0.0 < t0 + 150 })
        // The live reader continues Claude Code's totals from the end of the file.
        let usage = ClaudeUsage()
        let reader = fake.reader(usage)
        fake.append("s1-aaaaaaaa.jsonl", [costState(["claude-opus-5-5": 2.5])])
        reader.scan()
        #expect(usage.store.value("claude_cost_usd_total", opus) == 0.25)
    }

    @Test func aStaleLiveStateIsReplaced() {
        let fake = FakeClaude()
        fake.append("s1-aaaaaaaa.jsonl", [linked(fake.assistant(id: "msg_1", output: 5), "u1", after: nil)])
        // A state saved long ago, before most of the file was written.
        let folder = (fake.project as NSString).lastPathComponent
        var stale = SessionReader.ReaderState(started: fake.now - 86400)
        stale.files[folder + "/s1-aaaaaaaa.jsonl"] = .init(dev: "0", ino: "0", offset: 0, since: fake.now - 86400)
        FileManager.default.createFile(atPath: fake.statePath, contents: try! JSONEncoder().encode(stale))
        let (_, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, version: "test", now: fake.now + 60) { _ in true }
        #expect(ok)
        // The live reader starts at the end: nothing past is counted again at the time it reads it.
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == nil)
        #expect(usage.store.values("claude_context_requests_total").isEmpty)
    }

    @Test func costLandsOnItsRequestsByPrice() {
        let fake = FakeClaude()
        let t0 = fake.now
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", input: 0, output: 10)])
        fake.now += 3600
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_2", input: 0, output: 30),
                                          costState(["claude-opus-5-5": 2.5, "claude-haiku-5-5": 1.5])])
        var bodies: [String] = []
        _ = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, version: "test",
                                now: fake.now + 60) { bodies.append($0); return true }
        let opusCost = samples(bodies, "claude_cost_usd_total", ["model": "claude-opus-5-5"]).filter { $0.1 > 0 }
        #expect(opusCost.map(\.0) == [minute(t0), minute(fake.now) - 60, minute(fake.now)])
        #expect(opusCost.map(\.1) == [0.625, 0.625, 2.5])   // output tokens 10 and 30
        // No haiku request in the files (Claude Code's own small calls): at the cost-state line.
        let haiku = samples(bodies, "claude_cost_usd_total", ["model": "claude-haiku-5-5"])
        #expect(haiku.last?.0 == minute(fake.now))
        #expect(haiku.last?.1 == 1.5)
    }

    @Test func copiedHistoryCountsNothing() {
        let fake = FakeClaude()
        let parentTime = fake.now
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_copied", output: 999)])
        fake.now += 86400
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_new", output: 5)])
        var bodies: [String] = []
        _ = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, version: "test",
                                now: fake.now + 60, birthTime: { _ in parentTime + 3600 }) { bodies.append($0); return true }
        #expect(samples(bodies, "claude_tokens_total", ["type": "output"]).last?.1 == 5)
    }

    @Test func aRefusedPushLeavesNoState() {
        let fake = FakeClaude()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5)])
        let (_, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, version: "test",
                                          now: fake.now + 60) { _ in false }
        #expect(!ok)
        #expect(!FileManager.default.fileExists(atPath: fake.statePath))
    }

    @Test func historyIsWrittenOncePerChangedMinute() {
        let store = UsageStore()
        store.keepHistory()
        store.add("x_total", [("k", "v")], 2, now: 600)
        store.add("x_total", [("k", "v")], 1, now: 610)   // same minute
        store.add("x_total", [("k", "v")], 3, now: 660)
        store.add("x_total", [("k", "v")], 4, now: 900)
        store.set("g", [("k", "v")], 7, now: 600)
        store.set("g", [("k", "v")], 9, now: 630)
        var bodies: [String] = []
        let written = store.writeHistory(chunkBytes: 1 << 20) { bodies.append($0.body); return true }
        #expect(written.series == 2)
        #expect(samples(bodies, "x_total", [:]).map { [$0.0, $0.1] } == [[540, 0], [600, 3], [660, 6], [840, 6], [900, 10]])
        #expect(samples(bodies, "g", [:]).map { [$0.0, $0.1] } == [[600, 9]])
    }
}
