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

/// A first import ending at `now`, with the cut-offs given.
@discardableResult
private func runImport(_ fake: FakeClaude, usageBefore: Double? = nil, contextBefore: Double? = nil, now: Double,
                       birthTime: ((stat) -> Double?)? = nil, historyLimit: Int = UsageStore.maxHistoryPoints,
                       checkpointLimit: Int = ImportLog.maxCheckpoints, send: (String) -> Bool) -> (Importer.Outcome, Bool) {
    var pending = Importer.Pending(until: now, usageBefore: usageBefore, contextBefore: contextBefore)
    return Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                               birthTime: birthTime, historyLimit: historyLimit, checkpointLimit: checkpointLimit, send: send)
}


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
        let (outcome, ok) = runImport(fake, now: fake.now + 600) { bodies.append($0); return true }
        #expect(ok)
        #expect(outcome.requests == 2)
        let out = samples(bodies, "claude_tokens_total", ["type": "output", "model": "claude-opus-5-5"])
        // A 0 before the first change, the total before each later change, then the new total.
        // Then back to 0 just after the last change, where the live counter starts from 0.
        #expect(out.map(\.0) == [minute(t0) - 60, minute(t0), minute(fake.now) - 60, minute(fake.now), minute(fake.now) + 0.001])
        #expect(out.map(\.1) == [0, 5, 5, 12, 0])
        // The collector's own series covers the minutes something happened.
        #expect(samples(bodies, "claude_collector_info", ["source": "sessions"]).map(\.0) == [minute(t0), minute(fake.now)])
    }

    @Test func theLiveReaderGoesOnFromWhereTheImportEnded() {
        let fake = FakeClaude()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5), costState(["claude-opus-5-5": 1.25])])
        let (_, ok) = runImport(fake, now: fake.now + 60) { _ in true }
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
        let (_, ok) = runImport(fake, usageBefore: t0 + 50, contextBefore: t0 + 150, now: fake.now + 60) { bodies.append($0); return true }
        #expect(ok)
        #expect(samples(bodies, "claude_tokens_total", ["type": "output"]).last(where: { $0.1 > 0 })?.1 == 10)
        #expect(samples(bodies, "claude_api_requests_total", [:]).last(where: { $0.1 > 0 })?.1 == 1)
        // The session's cost is shared among all three requests; only the first one's share is new.
        #expect(samples(bodies, "claude_cost_usd_total", ["model": "claude-opus-5-5"]).last(where: { $0.1 > 0 })?.1 == 0.75)
        // Reports name the source that recorded usage, not the import, once barograph recorded it.
        #expect(samples(bodies, "claude_collector_info", [:]).allSatisfy { $0.0 < t0 + 50 })
        let context = samples(bodies, "claude_context_requests_total", [:])
        #expect(context.last(where: { $0.1 > 0 })?.1 == 2)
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
        let (_, ok) = runImport(fake, now: fake.now + 60) { _ in true }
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
        _ = runImport(fake, now: fake.now + 60) { bodies.append($0); return true }
        let opusCost = samples(bodies, "claude_cost_usd_total", ["model": "claude-opus-5-5"]).filter { $0.1 > 0 }
        #expect(opusCost.map(\.0) == [minute(t0), minute(fake.now) - 60, minute(fake.now)])
        #expect(opusCost.map(\.1) == [0.625, 0.625, 2.5])   // output tokens 10 and 30
        // No haiku request in the files (Claude Code's own small calls): at the cost-state line.
        let haiku = samples(bodies, "claude_cost_usd_total", ["model": "claude-haiku-5-5"])
        #expect(haiku.last(where: { $0.1 > 0 })?.0 == minute(fake.now))
        #expect(haiku.last(where: { $0.1 > 0 })?.1 == 1.5)
    }

    @Test func copiedHistoryCountsNothing() {
        let fake = FakeClaude()
        let parentTime = fake.now
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_copied", output: 999)])
        fake.now += 86400
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_new", output: 5)])
        var bodies: [String] = []
        _ = runImport(fake, now: fake.now + 60, birthTime: { _ in parentTime + 3600 }) { bodies.append($0); return true }
        #expect(samples(bodies, "claude_tokens_total", ["type": "output"]).last(where: { $0.1 > 0 })?.1 == 5)
    }

    @Test func aStoppedImportGoesOnWithoutSendingAnythingTwice() {
        let fake = FakeClaude()
        for i in 0..<40 {
            fake.append("s\(i % 4)-aaaaaaaa.jsonl", [fake.assistant(id: "msg_\(i)", output: i + 1)])
            fake.now += 600
        }
        let until = fake.now + 60
        var full: [String] = []
        var pending = Importer.Pending(until: until, usageBefore: nil, contextBefore: nil)
        _ = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath + ".full", pending: &pending, version: "test",
                                chunkBytes: 2000) { full.append($0); return true }
        #expect(full.count > 3)

        // The first try: VictoriaMetrics accepts two pieces, then fails.
        pending = Importer.Pending(until: until, usageBefore: nil, contextBefore: nil)
        var accepted: [String] = []
        var saved: [Importer.Pending] = []
        let (_, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                                          chunkBytes: 2000, progress: { saved.append($0); return true }) {
            guard accepted.count < 2 else { return false }
            accepted.append($0); return true
        }
        #expect(!ok)
        #expect(pending.adopted && pending.sent == 2)
        #expect(saved.last == pending)
        // The live reader was handed its state before anything was sent; it records meanwhile.
        fake.now = until + 60
        fake.append("s0-aaaaaaaa.jsonl", [fake.assistant(id: "msg_live", output: 1000)])
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 1000)
        let live = FileManager.default.contents(atPath: fake.statePath)

        // The next try sends the rest only, and leaves the live reader's state alone.
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_later", output: 77)])
        let (_, ok2) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                                           chunkBytes: 2000) { accepted.append($0); return true }
        #expect(ok2)
        #expect(accepted == full)
        #expect(FileManager.default.contents(atPath: fake.statePath) == live)
    }

    @Test func aStoppedImportWhoseFilesChangedSendsNothingMore() {
        let fake = FakeClaude()
        for i in 0..<40 {
            fake.append("s\(i % 4)-aaaaaaaa.jsonl", [fake.assistant(id: "msg_\(i)", output: i + 1)])
            fake.now += 600
        }
        var pending = Importer.Pending(until: fake.now + 60, usageBefore: nil, contextBefore: nil)
        var accepted = 0
        let (_, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                                          chunkBytes: 2000) { _ in accepted += 1; return accepted <= 2 }
        #expect(!ok && pending.sent == 2)
        // Claude Code deleted an old session file before the next try.
        #expect((try? FileManager.default.removeItem(atPath: fake.project + "/s1-aaaaaaaa.jsonl")) != nil)
        var sent: [String] = []
        let (_, ok2) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                                           chunkBytes: 2000) { sent.append($0); return true }
        #expect(!ok2)
        #expect(sent.isEmpty)
    }

    @Test func onAMacThatRecordsTheLiveReaderGoesOnWithAllItHadNotRead() {
        let fake = FakeClaude()
        let t0 = fake.now
        let live = ClaudeUsage()
        let agent = fake.reader(live)
        agent.scan()   // first run, before the session
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5), costState(["claude-opus-5-5": 1.0])])
        fake.now += 60
        agent.scan()   // counts msg_1 and its $1
        fake.now += 600   // the agent fell 10 minutes behind, then was stopped for the import
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_2", output: 7), costState(["claude-opus-5-5": 1.5])])
        // A session that started after the agent's last scan.
        var other = fake.assistant(id: "msg_3", output: 3)
        other["sessionId"] = "s2-bbbbbbbb"
        var otherCost = costState(["claude-opus-5-5": 0.25])
        otherCost["sessionId"] = "s2-bbbbbbbb"
        fake.append("s2-bbbbbbbb.jsonl", [other, otherCost])
        // barograph records usage and makeup since before t0: the import counts nothing.
        var bodies: [String] = []
        let (_, ok) = runImport(fake, usageBefore: t0 - 100, contextBefore: t0 - 100, now: fake.now + 30) { bodies.append($0); return true }
        #expect(ok)
        #expect(samples(bodies, "claude_tokens_total", [:]).allSatisfy { $0.1 == 0 })
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 10)
        #expect(usage.store.value("claude_cost_usd_total", opus) == 0.75)
    }

    @Test func aLineWithoutATimeTakesNoTimeFromAnotherFile() {
        let fake = FakeClaude()
        let until = fake.now + 60
        fake.append("a-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5)])
        fake.now += 120   // after the end time: the import stops file a here
        fake.append("a-aaaaaaaa.jsonl", [fake.assistant(id: "msg_late", output: 100)])
        fake.now -= 100
        fake.append("b-aaaaaaaa.jsonl", [["type": "summary", "summary": "a title"], fake.assistant(id: "msg_2", output: 7)])
        var bodies: [String] = []
        let (_, ok) = runImport(fake, now: until, birthTime: { _ in nil }) { bodies.append($0); return true }
        #expect(ok)
        #expect(samples(bodies, "claude_tokens_total", ["type": "output"]).last(where: { $0.1 > 0 })?.1 == 12)
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 100)
    }

    @Test func theReadLimitsAreKeptBeforeTheHandOver() {
        let fake = FakeClaude()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5)])
        var pending = Importer.Pending(until: fake.now + 60, usageBefore: nil, contextBefore: nil)
        var kept: [Importer.Pending] = []
        let (_, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                                          progress: { kept.append($0); return false }) { _ in true }
        #expect(!ok)
        #expect(kept.count == 1 && kept[0].ends != nil && !kept[0].adopted)
        #expect(!FileManager.default.fileExists(atPath: fake.statePath))   // nothing handed over
    }

    @Test func aRetryReadsOnlyWhatTheFirstTryRead() {
        let fake = FakeClaude()
        for i in 0..<40 {
            fake.append("s\(i % 4)-aaaaaaaa.jsonl", [fake.assistant(id: "msg_\(i)", output: i + 1)])
            fake.now += 600
        }
        // A line being written when the first try ran: incomplete then, complete on the retry.
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: fake.assistant(id: "msg_half", output: 500)), as: UTF8.self)
        fake.appendRaw("s0-aaaaaaaa.jsonl", String(line.prefix(30)))
        var pending = Importer.Pending(until: fake.now + 60, usageBefore: nil, contextBefore: nil)
        var accepted: [String] = []
        let (_, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                                          chunkBytes: 2000) { body in guard accepted.count < 2 else { return false }; accepted.append(body); return true }
        #expect(!ok)
        fake.appendRaw("s0-aaaaaaaa.jsonl", String(line.dropFirst(30)) + "\n")
        let (outcome, ok2) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                                                 chunkBytes: 2000) { accepted.append($0); return true }
        #expect(ok2 && !outcome.gaveUp)
        #expect(samples(accepted, "claude_tokens_total", ["type": "output"]).last(where: { $0.1 > 0 })?.1 == 820)   // 1 + ... + 40
        // The live reader counts the line once.
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 500)
    }

    @Test func costNoModelAccountsForIsCountedAsUnknownAsLive() {
        let fake = FakeClaude()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 10), costState(["claude-opus-5-5": 1.0])])
        fake.now += 60
        var grown = costState(["claude-opus-5-5": 1.0])
        grown["totalCostUSD"] = 1.25
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_2", output: 10), grown])
        var bodies: [String] = []
        _ = runImport(fake, now: fake.now + 60) { bodies.append($0); return true }
        #expect(samples(bodies, "claude_cost_usd_total", ["model": "unknown"]).last(where: { $0.1 > 0 })?.1 == 0.25)
    }

    @Test func aLongHistoryKeepsEachSessionsCostAndSize() {
        let log = ImportLog()
        let store = UsageStore()
        store.keepHistory()
        let usage = ClaudeUsage(store: store, clock: { log.now })
        for i in 0..<2100 {
            let session = String(format: "%08d", i) + "-aaaa"
            log.now = 1_800_000_000 + Double(i) * 90_000   // a day and more apart
            log.request(session: session, project: "p", model: "m", priced: 10)
            log.checkpoint(session: session, project: "p", models: ["m": 1], total: 1, added: 0, removed: 0)
            store.forgetIdle(now: log.now)
            store.set("claude_session_context_tokens", [("session", String(session.prefix(8))), ("project", "p")], 5, now: log.now)
        }
        _ = log.spreadCost(into: usage, seen: log.now)
        #expect(store.historyTotal("claude_session_cost_usd_total", [("model", "m"), ("session", "00002099"), ("project", "p")]) == 1)
        #expect(store.historyTotal("claude_session_context_tokens", [("session", "00002099"), ("project", "p")]) == 5)
        #expect(store.historyTotal("claude_session_cost_usd_total", [("model", "m"), ("session", "_other"), ("project", "_other")]) == nil)
    }

    @Test func pastTheHistoryLimitTotalsStayAndTimesStayClose() {
        let store = UsageStore()
        store.keepHistory(limit: 2)
        store.add("x_total", [("k", "v")], 1, now: 600)
        store.add("x_total", [("k", "v")], 1, now: 1200)
        store.add("y_total", [("k", "v")], 1, now: 900)    // a series first seen past the limit
        store.add("x_total", [("k", "v")], 1, now: 1000)   // joins 600, the kept minute before it
        store.add("x_total", [("k", "v")], 1, now: 300)    // nothing kept before it: joins the first
        store.set("g", [("k", "v")], 7, now: 600)
        store.set("g", [("k", "v")], 9, now: 700)          // a gauge's slot takes the newer value
        store.set("g", [("k", "v")], 5, now: 650)          // but not an older one read later
        var bodies: [String] = []
        store.writeHistory(chunkBytes: 1 << 20) { bodies.append($0.body); return true }
        #expect(samples(bodies, "x_total", [:]).map { [$0.0, $0.1] } == [[540, 0], [600, 3], [1140, 3], [1200, 4], [1200.001, 0]])
        #expect(samples(bodies, "y_total", [:]).map { [$0.0, $0.1] } == [[840, 0], [900, 1], [900.001, 0]])
        #expect(samples(bodies, "g", [:]).map { [$0.0, $0.1] } == [[600, 9]])
        #expect(store.historyCoarsened == 3)   // the gauge read late lands in its own minute
    }

    @Test func aGaugeKeepsItsLatestValueWhateverTheOrderOfReading() {
        let store = UsageStore()
        store.keepHistory()
        store.set("h", [("k", "v")], 5, now: 650)
        store.set("h", [("k", "v")], 3, now: 620)   // older, same minute, read later
        store.set("j", [("k", "v")], 5, now: 630)
        store.set("j", [("k", "v")], 1, now: 720)
        store.set("j", [("k", "v")], 3, now: 610)   // older, a minute already kept but not the last
        var bodies: [String] = []
        store.writeHistory(chunkBytes: 1 << 20) { bodies.append($0.body); return true }
        #expect(samples(bodies, "h", [:]).map { [$0.0, $0.1] } == [[600, 5]])
        #expect(samples(bodies, "j", [:]).map { [$0.0, $0.1] } == [[600, 5], [720, 1]])
    }

    @Test func aSessionTheLiveReaderNeverTrackedGoesOnFromTheImportsTotals() {
        let fake = FakeClaude()
        let t0 = fake.now
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5), costState(["claude-opus-5-5": 30])])
        fake.now += 100
        let agent = fake.reader(ClaudeUsage())
        agent.scan()   // first run: the file is read from its end, its session not tracked
        fake.now += 60
        var bodies: [String] = []
        let (_, ok) = runImport(fake, usageBefore: t0 + 100, contextBefore: t0 + 100, now: fake.now) { bodies.append($0); return true }
        #expect(ok)
        #expect(samples(bodies, "claude_cost_usd_total", ["model": "claude-opus-5-5"]).last(where: { $0.1 > 0 })?.1 == 30)
        fake.append("s1-aaaaaaaa.jsonl", [costState(["claude-opus-5-5": 30.5])])   // resumed
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_cost_usd_total", opus) == 0.5)
    }

    @Test func aFileReplacedSinceTheLiveReaderReadItIsNotReadAgain() {
        let fake = FakeClaude()
        let t0 = fake.now
        let agent = fake.reader(ClaudeUsage())
        agent.scan()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5)])
        fake.now += 60
        agent.scan()   // counted msg_1
        // Rewritten with the same content as another file (a restore, an atomic rewrite).
        let path = fake.project + "/s1-aaaaaaaa.jsonl"
        let copy = path + ".new"
        #expect((try? FileManager.default.copyItem(atPath: path, toPath: copy)) != nil)
        #expect(rename(copy, path) == 0)
        let (_, ok) = runImport(fake, usageBefore: t0 - 100, contextBefore: t0 - 100, now: fake.now + 30) { _ in true }
        #expect(ok)
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == nil)
    }

    @Test func anUnreadableLineTakesNoTimeFromAnotherFile() {
        let fake = FakeClaude()
        let t0 = fake.now
        fake.reader(ClaudeUsage()).scan()   // a live reader with a state
        fake.now += 100   // recorded from here on
        fake.append("a-aaaaaaaa.jsonl", [fake.assistant(id: "msg_a", output: 3)])
        fake.now = t0
        _ = FileManager.default.createFile(atPath: fake.project + "/b-aaaaaaaa.jsonl", contents: nil)
        fake.appendRaw("b-aaaaaaaa.jsonl", "{\"type\": \"assistant\", cut\n")
        fake.append("b-aaaaaaaa.jsonl", [fake.assistant(id: "msg_old", output: 7)])
        var bodies: [String] = []
        let (_, ok) = runImport(fake, usageBefore: t0 + 50, contextBefore: t0 + 50, now: t0 + 200, birthTime: { _ in nil }) {
            bodies.append($0); return true
        }
        #expect(ok)
        #expect(samples(bodies, "claude_tokens_total", ["type": "output"]).last(where: { $0.1 > 0 })?.1 == 7)
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 3)
    }

    @Test func costPastTheHandOverLineIsTheLiveReadersAlone() {
        let fake = FakeClaude()
        let t0 = fake.now
        fake.reader(ClaudeUsage()).scan()   // a live reader with a state; the file below is new to it
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_0", output: 10), costState(["claude-opus-5-5": 1.0])])
        fake.now += 10
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_a", output: 10)])   // before barograph recorded
        fake.now += 90   // recorded from t0 + 50: the hand-over line
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_b", output: 10), costState(["claude-opus-5-5": 2.0])])
        var bodies: [String] = []
        let (_, ok) = runImport(fake, usageBefore: t0 + 50, contextBefore: t0 + 50, now: fake.now + 60) { bodies.append($0); return true }
        #expect(ok)
        #expect(samples(bodies, "claude_cost_usd_total", ["model": "claude-opus-5-5"]).last(where: { $0.1 > 0 })?.1 == 1)
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_cost_usd_total", opus) == 1)
    }

    @Test func aReplacedFileGoesOnFromItsSessionsTotalsAtTheEnd() {
        let fake = FakeClaude()
        let t0 = fake.now
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_0", output: 10), costState(["claude-opus-5-5": 1.0])])
        fake.now += 5
        fake.reader(ClaudeUsage()).scan()   // first run: read from its end, the session not tracked
        fake.now += 95
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 10), costState(["claude-opus-5-5": 2.0])])
        let path = fake.project + "/s1-aaaaaaaa.jsonl"
        #expect((try? FileManager.default.copyItem(atPath: path, toPath: path + ".new")) != nil)
        #expect(rename(path + ".new", path) == 0)
        let (_, ok) = runImport(fake, usageBefore: t0 + 50, contextBefore: t0 + 50, now: fake.now + 60) { _ in true }
        #expect(ok)
        fake.append("s1-aaaaaaaa.jsonl", [costState(["claude-opus-5-5": 3.0])])
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_cost_usd_total", opus) == 1)
    }

    @Test func aRetryHandsOverWhereTheFirstTryDid() {
        let fake = FakeClaude()
        let t0 = fake.now
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_0", output: 10)])
        fake.now += 100   // past the cut-off; no live reader state (disabled, then enabled again)
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 10), costState(["claude-opus-5-5": 2.0])])
        var pending = Importer.Pending(until: fake.now + 60, usageBefore: t0 + 50, contextBefore: t0 + 50)
        var accepted: [String] = []
        let (_, ok) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                                          chunkBytes: 200) { body in guard accepted.isEmpty else { return false }; accepted.append(body); return true }
        #expect(!ok && pending.adopted && pending.sent == 1)
        let (outcome, ok2) = Importer.importPast(claudeDir: fake.claude, statePath: fake.statePath, pending: &pending, version: "test",
                                                 chunkBytes: 200) { accepted.append($0); return true }
        #expect(ok2 && !outcome.gaveUp)
        // msg_0's share of the cost, as the first try computed it.
        #expect(samples(accepted, "claude_cost_usd_total", ["model": "claude-opus-5-5"]).last(where: { $0.1 > 0 })?.1 == 1)
    }

    @Test func aReplacedFileGoesOnFromItsSessionsTotalsAtTheEndEvenIfTracked() {
        let fake = FakeClaude()
        let t0 = fake.now
        let agent = fake.reader(ClaudeUsage())
        agent.scan()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_0", output: 10), costState(["claude-opus-5-5": 1.0])])
        fake.now += 5
        agent.scan()   // tracks the session at $1
        fake.now += 95
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 10), costState(["claude-opus-5-5": 2.0])])
        let path = fake.project + "/s1-aaaaaaaa.jsonl"
        #expect((try? FileManager.default.copyItem(atPath: path, toPath: path + ".new")) != nil)
        #expect(rename(path + ".new", path) == 0)
        let (_, ok) = runImport(fake, usageBefore: t0 - 50, contextBefore: t0 - 50, now: fake.now + 60) { _ in true }
        #expect(ok)
        fake.append("s1-aaaaaaaa.jsonl", [costState(["claude-opus-5-5": 3.0])])
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_cost_usd_total", opus) == 1)
    }

    @Test func pastTheCostLimitTheLiveReaderGoesOnFromTheFinalTotals() {
        let fake = FakeClaude()
        for (i, total) in [1.0, 2.0, 3.0].enumerated() {
            fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_\(i)", output: 10), costState(["claude-opus-5-5": total])])
            fake.now += 600
        }
        var bodies: [String] = []
        let (_, ok) = runImport(fake, now: fake.now, checkpointLimit: 1) { bodies.append($0); return true }
        #expect(ok)
        #expect(samples(bodies, "claude_cost_usd_total", ["model": "claude-opus-5-5"]).last(where: { $0.1 > 0 })?.1 == 3)
        fake.append("s1-aaaaaaaa.jsonl", [costState(["claude-opus-5-5": 3.5])])
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_cost_usd_total", opus) == 0.5)
    }

    @Test func theImportStopsAtItsEndTimeAndTheLiveReaderReadsTheRest() {
        let fake = FakeClaude()
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_1", output: 5)])
        let until = fake.now + 60
        fake.now += 120   // written while the import ran
        fake.append("s1-aaaaaaaa.jsonl", [fake.assistant(id: "msg_2", output: 7), costState(["claude-opus-5-5": 1.5])])
        var bodies: [String] = []
        let (_, ok) = runImport(fake, now: until) { bodies.append($0); return true }
        #expect(ok)
        #expect(samples(bodies, "claude_tokens_total", ["type": "output"]).last(where: { $0.1 > 0 })?.1 == 5)
        let usage = ClaudeUsage()
        fake.reader(usage).scan()
        #expect(usage.store.value("claude_tokens_total", opus + [("type", "output")]) == 7)
        #expect(usage.store.value("claude_cost_usd_total", opus) == 1.5)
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
        #expect(samples(bodies, "x_total", [:]).map { [$0.0, $0.1] } == [[540, 0], [600, 3], [660, 6], [840, 6], [900, 10], [900.001, 0]])
        #expect(samples(bodies, "g", [:]).map { [$0.0, $0.1] } == [[600, 9]])
    }
}
