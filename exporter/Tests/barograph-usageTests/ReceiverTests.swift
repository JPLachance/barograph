import BarographCore
import Foundation
import Testing
@testable import barograph_usage

// MARK: - A small protobuf writer for test messages

struct PB {
    var bytes: [UInt8] = []

    mutating func varint(_ v: UInt64) {
        var v = v
        while v >= 0x80 { bytes.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        bytes.append(UInt8(v))
    }
    mutating func tag(_ field: UInt64, _ wire: UInt64) { varint(field << 3 | wire) }
    mutating func message(_ field: UInt64, _ m: PB) { tag(field, 2); varint(UInt64(m.bytes.count)); bytes += m.bytes }
    mutating func string(_ field: UInt64, _ s: String) { tag(field, 2); varint(UInt64(s.utf8.count)); bytes += Array(s.utf8) }
    mutating func fixed64(_ field: UInt64, _ v: UInt64) {
        tag(field, 1)
        for k in 0..<8 { bytes.append(UInt8((v >> (8 * UInt64(k))) & 0xFF)) }
    }
    mutating func double(_ field: UInt64, _ d: Double) { fixed64(field, d.bitPattern) }
    mutating func int(_ field: UInt64, _ v: UInt64) { tag(field, 0); varint(v) }

    static func kv(_ key: String, _ value: String) -> PB {
        var any = PB(); any.string(1, value)
        var kv = PB(); kv.string(1, key); kv.message(2, any)
        return kv
    }
    static func kvInt(_ key: String, _ value: UInt64) -> PB {
        var any = PB(); any.int(3, value)
        var kv = PB(); kv.string(1, key); kv.message(2, any)
        return kv
    }
    static func resource(_ service: String) -> PB {
        var r = PB(); r.message(1, kv("service.name", service)); r.message(1, kv("host.name", "secret-host"))
        return r
    }

    /// An ExportMetricsServiceRequest with one Sum metric.
    static func metrics(_ name: String, _ points: [(attrs: [(String, String)], value: Double, start: UInt64)],
                        cumulative: Bool = false, service: String = "claude-code") -> [UInt8] {
        var sum = PB()
        for p in points {
            var dp = PB()
            for (k, v) in p.attrs { dp.message(7, kv(k, v)) }
            dp.fixed64(2, p.start)
            dp.double(4, p.value)
            sum.message(1, dp)
        }
        sum.int(2, cumulative ? 2 : 1)
        var metric = PB(); metric.string(1, name); metric.message(7, sum)
        var scope = PB(); scope.message(2, metric)
        var rm = PB(); rm.message(1, resource(service)); rm.message(2, scope)
        var req = PB(); req.message(1, rm)
        return req.bytes
    }

    /// An ExportLogsServiceRequest with one event per entry.
    static func logs(_ events: [[(String, String)]], service: String = "claude-code") -> [UInt8] {
        var scope = PB()
        for attrs in events {
            var rec = PB()
            var body = PB(); body.string(1, "claude_code." + (attrs.first { $0.0 == "event.name" }?.1 ?? ""))
            rec.message(5, body)
            for (k, v) in attrs { rec.message(6, kv(k, v)) }
            scope.message(2, rec)
        }
        var rl = PB(); rl.message(1, resource(service)); rl.message(2, scope)
        var req = PB(); req.message(1, rl)
        return req.bytes
    }
}

/// Values that are on every Claude Code record and must never be stored.
let personal: [(String, String)] = [
    ("user.email", "jane@example.com"), ("user.account_uuid", "acct-1234-uuid"), ("organization.id", "org-5678"),
    ("user.id", "anon-9999"), ("prompt.id", "prompt-abcd"), ("terminal.type", "iTerm.app"),
]

/// What the second push sends: the first one writes every new series as 0.
func exposition(_ usage: ClaudeUsage) -> String {
    var first = MetricSink(timestampMs: 1)
    usage.store.write(into: &first, now: Date().timeIntervalSince1970)
    var sink = MetricSink(timestampMs: 2)
    usage.store.write(into: &sink, now: Date().timeIntervalSince1970)
    return sink.body
}

// MARK: - Protobuf decoding (input from any program that holds the token)

@Suite struct ProtobufDecoding {
    @Test func decodesAClaudeCodeCounter() throws {
        let body = PB.metrics("claude_code.token.usage", [([("model", "m1"), ("type", "input")], 42, 7)])
        let rm = try OTLP.decodeMetrics(body)
        #expect(rm.count == 1)
        #expect(rm[0].resource["service.name"] == "claude-code")
        #expect(rm[0].sums[0].name == "claude_code.token.usage")
        #expect(rm[0].sums[0].cumulative == false)
        #expect(rm[0].sums[0].points[0].value == 42)
        #expect(rm[0].sums[0].points[0].startTimeNanos == 7)
        #expect(rm[0].sums[0].points[0].attributes["model"] == "m1")
    }

    @Test func decodesIntegersAsText() throws {
        var rec = PB(); rec.message(6, PB.kvInt("status_code", 429))
        var scope = PB(); scope.message(2, rec)
        var rl = PB(); rl.message(2, scope)
        var req = PB(); req.message(1, rl)
        #expect(try OTLP.decodeLogs(req.bytes)[0].records[0].attributes["status_code"] == "429")
    }

    @Test func emptyRequestIsValid() throws {
        #expect(try OTLP.decodeMetrics([]).isEmpty)
        #expect(try OTLP.decodeLogs([]).isEmpty)
    }

    @Test(arguments: [
        [0x0A, 0x05, 0x01],                     // length past the end
        [0x0A],                                 // missing length
        [0x0B],                                 // start group (wire type 3)
        [0x08] + [UInt8](repeating: 0xFF, count: 11),   // varint longer than 10 bytes
        [0x00, 0x00],                           // field number 0
        [0x09, 0x01, 0x02],                     // truncated fixed64
    ] as [[UInt8]])
    func malformedInputIsRefused(_ bytes: [UInt8]) {
        #expect(throws: ProtoError.self) { try OTLP.decodeMetrics(bytes) }
    }

    @Test func randomBytesNeverCrash() {
        var rng = SystemRandomNumberGenerator()
        let seed = PB.metrics("claude_code.cost.usage", [([("model", "m")], 1.5, 1)])
        for _ in 0..<3000 {
            var b = seed
            for _ in 0..<Int.random(in: 1...6, using: &rng) {
                b[Int.random(in: 0..<b.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
            }
            if Bool.random(using: &rng) { b = Array(b.prefix(Int.random(in: 0..<b.count, using: &rng))) }
            _ = try? OTLP.decodeMetrics(b)
            _ = try? OTLP.decodeLogs(b)
        }
    }

    /// Repeated empty submessages (2 bytes each) decode into structs a hundred
    /// times larger, so each request has a budget of decoded items.
    @Test func aRequestWithTooManyItemsIsRefused() throws {
        func empties(_ tag: UInt8, _ n: Int) -> PB {
            var m = PB()
            for _ in 0..<n { m.bytes += [tag, 0x00] }
            return m
        }
        func metrics(points: Int) -> [UInt8] {
            var metric = PB(); metric.string(1, "claude_code.token.usage"); metric.message(7, empties(0x0A, points))
            var scope = PB(); scope.message(2, metric)
            var rm = PB(); rm.message(2, scope)
            var req = PB(); req.message(1, rm)
            return req.bytes
        }
        let tooMany = ProtoError(reason: "too many items in one request")
        // One resource, one metric and the points.
        #expect(try OTLP.decodeMetrics(metrics(points: OTLP.maxItems - 2))[0].sums[0].points.count == OTLP.maxItems - 2)
        #expect(throws: tooMany) { try OTLP.decodeMetrics(metrics(points: OTLP.maxItems - 1)) }

        // Attributes count too, and the budget covers the whole request.
        var rec = PB(); rec.bytes = empties(0x32, OTLP.maxItems / 2).bytes
        var scope = PB(); scope.message(2, rec)
        var rl = PB(); rl.message(2, scope)
        var one = PB(); one.message(1, rl)
        #expect(try OTLP.decodeLogs(one.bytes)[0].records.count == 1)
        var two = one; two.message(1, rl)
        #expect(throws: tooMany) { try OTLP.decodeLogs(two.bytes) }

        // The next request starts with a full budget.
        #expect(try OTLP.decodeMetrics(PB.metrics("claude_code.token.usage", [([("model", "m")], 1, 1)])).count == 1)
    }

    @Test func longValuesAreCut() throws {
        let body = PB.metrics("claude_code.token.usage", [([("model", String(repeating: "x", count: 100_000))], 1, 1)])
        let v = try OTLP.decodeMetrics(body)[0].sums[0].points[0].attributes["model"]!
        #expect(v.count == OTLP.maxValueLength)
    }
}

// MARK: - Request checks (web pages, other accounts, other programs)

@Suite struct RequestChecks {
    let port: UInt16 = 14318
    let token = String(repeating: "0123456789abcdef", count: 3)  // built at run time, so secret scanners see no literal

    func head(_ headers: [String: String], method: String = "POST", path: String = "/v1/metrics") -> OTLPRequestCheck.Head {
        OTLPRequestCheck.Head(method: method, path: path, headers: headers)
    }
    var good: [String: String] {
        ["host": "127.0.0.1:14318", "content-type": "application/x-protobuf", "x-barograph-token": token, "content-length": "10"]
    }
    func with(_ k: String, _ v: String?) -> [String: String] { var h = good; h[k] = v; return h }

    @Test func aValidRequestIsAccepted() {
        #expect(OTLPRequestCheck.check(head(good), port: port, token: token) == .accept(path: "/v1/metrics", length: 10))
        #expect(OTLPRequestCheck.check(head(with("host", "LOCALHOST:14318"), path: "/v1/logs"), port: port, token: token)
                == .accept(path: "/v1/logs", length: 10))
        #expect(OTLPRequestCheck.check(head(with("content-type", "application/x-protobuf; charset=binary")), port: port, token: token)
                == .accept(path: "/v1/metrics", length: 10))
    }

    @Test(arguments: ["GET", "OPTIONS", "PUT", "HEAD"])
    func onlyPostIsAnswered(_ m: String) {
        #expect(OTLPRequestCheck.check(head(good, method: m), port: port, token: token) == .reject(status: 405, reason: "bad_method"))
    }

    @Test(arguments: ["evil.example:14318", "127.0.0.1", "127.0.0.1:1", "mac.localhost:14318", "localhost.evil:14318", "", "[::1]:14318"])
    func foreignHostsAreRefused(_ host: String) {
        #expect(OTLPRequestCheck.check(head(with("host", host)), port: port, token: token) == .reject(status: 421, reason: "bad_host"))
    }

    @Test(arguments: ["text/plain", "application/x-www-form-urlencoded", "multipart/form-data", "application/json", ""])
    func formPostsAreRefused(_ type: String) {
        #expect(OTLPRequestCheck.check(head(with("content-type", type)), port: port, token: token) == .reject(status: 415, reason: "bad_type"))
    }

    @Test(arguments: [nil, "", "wrong", "0123456789abcdef0123456789abcdef0123456789abcde", "0123456789abcdef0123456789abcdef0123456789abcdefX"])
    func aWrongTokenIsRefused(_ t: String?) {
        #expect(OTLPRequestCheck.check(head(with("x-barograph-token", t)), port: port, token: token) == .reject(status: 401, reason: "bad_token"))
    }

    @Test func anEmptyConfiguredTokenMatchesNothing() {
        #expect(!OTLPRequestCheck.constantTimeEqual("", ""))
    }

    @Test func bodiesAreBounded() {
        #expect(OTLPRequestCheck.check(head(with("content-length", nil)), port: port, token: token) == .reject(status: 411, reason: "no_length"))
        #expect(OTLPRequestCheck.check(head(with("content-length", "-1")), port: port, token: token) == .reject(status: 411, reason: "no_length"))
        #expect(OTLPRequestCheck.check(head(with("content-length", String(4 << 20 + 1))), port: port, token: token)
                == .reject(status: 413, reason: "too_large"))
        #expect(OTLPRequestCheck.check(head(with("transfer-encoding", "chunked")), port: port, token: token)
                == .reject(status: 411, reason: "no_length"))
        #expect(OTLPRequestCheck.check(head(with("content-encoding", "gzip")), port: port, token: token)
                == .reject(status: 415, reason: "compressed"))
    }

    @Test func unknownPathsAreRefused() {
        #expect(OTLPRequestCheck.check(head(good, path: "/v1/traces"), port: port, token: token) == .reject(status: 404, reason: "bad_path"))
    }

    @Test func headersParse() {
        let raw = "POST /v1/logs HTTP/1.1\r\nHost: 127.0.0.1:14318\r\nContent-Type: application/x-protobuf\r\nContent-Length: 3"
        let h = OTLPRequestCheck.parseHead(ArraySlice(raw.utf8))
        #expect(h?.path == "/v1/logs")
        #expect(h?.headers["content-length"] == "3")
    }

    @Test(arguments: [
        "POST /v1/logs HTTP/1.1\r\nHost: 127.0.0.1:14318\r\nHost: evil.example\r\n",           // two Host headers
        "POST /v1/logs HTTP/1.1\r\nContent-Length: 3\r\ncontent-length: 900000000\r\n",        // two lengths
        "POST /v1/logs\r\nHost: 127.0.0.1:14318\r\n",                                          // no version
        "POST /v1/logs HTTP/1.1\r\nno colon here\r\n",
        "POST /v1/logs HTTP/1.1\r\nBad Name: x\r\n",
    ])
    func ambiguousHeadersAreRefused(_ raw: String) {
        #expect(OTLPRequestCheck.parseHead(ArraySlice(raw.utf8)) == nil)
    }
}

// MARK: - What is kept, what is dropped

@Suite struct Ingestion {
    func ingest(_ body: [UInt8], logs: Bool = false) throws -> ClaudeUsage {
        let usage = ClaudeUsage()
        let ingest = OTLPIngest(usage: usage, projects: nil)
        if logs { ingest.ingest(logs: try OTLP.decodeLogs(body)) } else { ingest.ingest(metrics: try OTLP.decodeMetrics(body)) }
        return usage
    }

    @Test func tokensKeepTheirAttributionAndNothingPersonal() throws {
        let attrs = personal + [("model", "claude-opus-5-5"), ("type", "cacheRead"), ("query_source", "subagent"),
                                ("agent.name", "Explore"), ("mcp_server.name", "github"), ("session.id", "1234567890abcdef")]
        let usage = try ingest(PB.metrics("claude_code.token.usage", [(attrs, 1000, 1)]))
        let labels: [(String, String)] = [("model", "claude-opus-5-5"), ("source", "subagent"), ("agent", "Explore"),
                                          ("skill", "none"), ("plugin", "none"), ("mcp_server", "github"), ("mcp_tool", "none"),
                                          ("effort", "none"), ("speed", "normal"), ("type", "cacheRead")]
        #expect(usage.store.value("claude_tokens_total", labels) == 1000)
        #expect(usage.store.value("claude_session_tokens_total",
                                  [("model", "claude-opus-5-5"), ("type", "cacheRead"), ("session", "12345678"), ("project", "unknown")]) == 1000)
        let body = exposition(usage)
        for (_, v) in personal { #expect(!body.contains(v)) }
        #expect(!body.contains("secret-host"))
        #expect(!body.contains("1234567890abcdef"))   // only the first 8 characters of a session id
    }

    @Test func cumulativeStreamsBecomeIncrements() throws {
        let usage = ClaudeUsage()
        let ingest = OTLPIngest(usage: usage, projects: nil)
        let a = [("model", "m"), ("type", "output")]
        for (v, start) in [(10.0, UInt64(1)), (15, 1), (15, 1), (4, 2)] {   // the last one: Claude Code restarted
            ingest.ingest(metrics: try OTLP.decodeMetrics(PB.metrics("claude_code.token.usage", [(a, v, start)], cumulative: true)))
        }
        let labels: [(String, String)] = [("model", "m"), ("source", "main"), ("agent", "none"), ("skill", "none"), ("plugin", "none"),
                                          ("mcp_server", "none"), ("mcp_tool", "none"), ("effort", "none"), ("speed", "normal"), ("type", "output")]
        #expect(usage.store.value("claude_tokens_total", labels) == 19)
    }

    @Test func otherProgramsAreIgnored() throws {
        let usage = try ingest(PB.metrics("claude_code.token.usage", [([("model", "m")], 5, 1)], service: "evil-app"))
        #expect(usage.store.seriesCount == 0)
    }

    @Test func eventsKeepNumbersOnly() throws {
        let events: [[(String, String)]] = [
            personal + [("event.name", "user_prompt"), ("prompt", "my secret plan"), ("prompt_length", "14")],
            personal + [("event.name", "api_request"), ("model", "m"), ("duration_ms", "2500"), ("ttft_ms", "400"),
                        ("query_source", "repl_main_thread"), ("cost_usd", "0.5")],
            personal + [("event.name", "api_error"), ("model", "m"), ("status_code", "529"), ("error", "Overloaded: details")],
            personal + [("event.name", "tool_result"), ("tool_name", "Bash"), ("success", "false"), ("duration_ms", "1200"),
                        ("tool_result_size_bytes", "2048"), ("tool_parameters", "{\"command\":\"cat ~/.aws/credentials\"}")],
            personal + [("event.name", "compaction"), ("trigger", "auto"), ("pre_tokens", "150000"), ("post_tokens", "9000")],
            personal + [("event.name", "subagent_completed"), ("agent_type", "Explore"), ("total_tool_uses", "12"), ("duration_ms", "60000")],
        ]
        let usage = try ingest(PB.logs(events), logs: true)
        #expect(usage.store.value("claude_prompts_total", []) == 1)
        #expect(usage.store.value("claude_api_requests_total", [("model", "m"), ("source", "main"), ("outcome", "ok")]) == 1)
        #expect(usage.store.value("claude_api_request_seconds_sum", [("model", "m")]) == 2.5)
        #expect(usage.store.value("claude_api_request_seconds_bucket", [("model", "m"), ("le", "5")]) == 1)
        #expect(usage.store.value("claude_api_request_seconds_bucket", [("model", "m"), ("le", "2")]) == 0)
        #expect(usage.store.value("claude_api_errors_total", [("model", "m"), ("status", "529")]) == 1)
        #expect(usage.store.value("claude_tool_calls_total", [("tool", "Bash"), ("outcome", "error")]) == 1)
        #expect(usage.store.value("claude_tool_result_bytes_total", [("tool", "Bash")]) == 2048)
        #expect(usage.store.value("claude_compaction_tokens_total", [("trigger", "auto"), ("phase", "before")]) == 150_000)
        #expect(usage.store.value("claude_subagent_seconds_total", [("agent", "Explore")]) == 60)
        let body = exposition(usage)
        for secret in ["my secret plan", "credentials", "Overloaded", "jane@example.com", "prompt-abcd"] {
            #expect(!body.contains(secret))
        }
    }

    @Test(arguments: [("repl_main_thread", "main"), ("agent:custom", "subagent"), ("auxiliary", "auxiliary"),
                      ("plugin_model_complete", "plugin_model_complete"), ("verify_api_key", "check"), ("anything else", "other")])
    func querySourcesAreBounded(_ pair: (String, String)) {
        #expect(ClaudeUsage.sourceCategory(pair.0) == pair.1)
    }
}

// MARK: - Bounds

@Suite struct Bounds {
    @Test func familiesAreCapped() {
        let store = UsageStore()
        for i in 0..<(UsageStore.maxSeriesPerFamily + 500) { store.add("claude_tokens_total", [("model", "m\(i)")], 1, now: 0) }
        #expect(store.seriesCount <= UsageStore.maxSeriesPerFamily + 1)
        #expect(store.value("claude_tokens_total", [("model", "_other")]) == 500)
    }

    @Test func newSessionsAreCappedPerDay() {
        let store = UsageStore()
        for i in 0..<UsageStore.maxNewSessionsPerDay { #expect(store.admitSession(String(format: "%08d", i), now: 10) != "_other") }
        #expect(store.admitSession("ffffffff", now: 10) == "_other")
        #expect(store.admitSession("00000001", now: 10) == "00000001")   // already admitted today
        #expect(store.admitSession("ffffffff", now: 10 + 86400) == "ffffffff")   // a new day
    }

    @Test func newSeriesStartAtZero() {
        // VictoriaMetrics' increase() drops a series' first sample when it is
        // large: a new series is written as 0 once, then with its value.
        let store = UsageStore()
        store.add("claude_prompts_total", [("model", "m")], 5, now: 0)
        var first = MetricSink(timestampMs: 1)
        store.write(into: &first, now: 1)
        #expect(first.body.contains("barograph_claude_prompts_total{model=\"m\"} 0 "))
        store.add("claude_prompts_total", [("model", "m")], 2, now: 2)
        store.add("claude_prompts_total", [("model", "n")], 3, now: 2)
        var second = MetricSink(timestampMs: 2)
        store.write(into: &second, now: 3)
        #expect(second.body.contains("barograph_claude_prompts_total{model=\"m\"} 7 "))
        #expect(second.body.contains("barograph_claude_prompts_total{model=\"n\"} 0 "))
        var third = MetricSink(timestampMs: 3)
        store.write(into: &third, now: 4)
        #expect(third.body.contains("barograph_claude_prompts_total{model=\"n\"} 3 "))
    }

    @Test func idleSeriesAreForgotten() {
        let store = UsageStore()
        store.add("claude_prompts_total", [], 1, now: 0)
        var sink = MetricSink(timestampMs: 1)
        store.write(into: &sink, now: UsageStore.idleSeconds + 1)
        #expect(store.seriesCount == 0)
    }

    @Test func labelsAreCleaned() {
        #expect(UsageStore.clean("a\nb\u{1B}c\u{2028}") == "a_b_c_")
        #expect(UsageStore.clean(String(repeating: "x", count: 1000)).count == UsageStore.maxLabelLength)
        #expect(UsageStore.clean("") == "none")
        #expect(UsageStore.clean(nil, default: "main") == "main")
    }

    @Test func invalidValuesAreIgnored() {
        let store = UsageStore()
        for v in [Double.nan, .infinity, -5, 0] { store.add("x", [], v, now: 0) }
        store.add("x", [], nil, now: 0)
        #expect(store.seriesCount == 0)
    }
}
