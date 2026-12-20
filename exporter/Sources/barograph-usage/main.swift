import BarographCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

// barograph-usage: records where Claude Code's tokens and money go, from one of
// two sources, chosen by `barograph claude enable` in <state-dir>/source:
//   otlp      Claude Code's OpenTelemetry export, received on 127.0.0.1
//   sessions  Claude Code's session files, read where a company already
//             collects that export (barograph then changes no Claude Code setting)
// With either source it also reads the session files for what each request
// carried (system prompt, tool definitions, history, tool results): sizes and
// tool names only.
// Without a source it stays idle. It runs as the user, never as root.

let version = "0.1.0"
logName = "barograph-usage"

struct Options {
    var pushURL = URL(string: "http://127.0.0.1:18428/api/v1/import/prometheus")!
    var pushUser = "barograph"
    var pushPasswordFile: String?
    var stateDir: String?
    var claudeDir = NSHomeDirectory() + "/.claude"
    var otlpPort: UInt16 = 14318
    var otlpTokenFile: String?
    var interval: Double = 15
    var source: String?
    var importPast = false
    var adminKeyFile: String?

    static func parse(_ args: [String]) -> Options {
        var o = Options()
        var it = args.dropFirst().makeIterator()
        func value(_ flag: String) -> String {
            guard let v = it.next(), !v.isEmpty else { log("\(flag) needs a value (see --help)"); exit(2) }
            return v
        }
        while let a = it.next() {
            switch a {
            case "--push-url":
                guard let u = URL(string: value(a)) else { log("--push-url needs a URL"); exit(2) }
                o.pushURL = u
            case "--push-user": o.pushUser = value(a)
            case "--push-password-file": o.pushPasswordFile = value(a)
            case "--state-dir": o.stateDir = value(a)
            case "--claude-dir": o.claudeDir = value(a)
            case "--otlp-port":
                guard let p = UInt16(value(a)), p > 1024 else { log("--otlp-port needs a port from 1025 to 65535"); exit(2) }
                o.otlpPort = p
            case "--otlp-token-file": o.otlpTokenFile = value(a)
            case "--interval":
                guard let v = Double(value(a)), v >= 1, v <= 3600 else { log("--interval needs 1 to 3600 seconds"); exit(2) }
                o.interval = v
            case "--source":
                o.source = value(a)
            case "--import": o.importPast = true
            case "--admin-key-file": o.adminKeyFile = value(a)
            case "--version": print(version); exit(0)
            case "-h", "--help":
                print("""
                barograph-usage \(version): where Claude Code's tokens and money go

                  --state-dir <dir>          source choice and reader offsets (required)
                  --source otlp|sessions     override <state-dir>/source
                  --otlp-port <port>         receiver port on 127.0.0.1 (default 14318)
                  --otlp-token-file <path>   token Claude Code must send (x-barograph-token)
                  --claude-dir <dir>         Claude Code's folder (default ~/.claude)
                  --push-url <url>           VictoriaMetrics import endpoint on this Mac
                  --push-user <name>         basic-auth user (default barograph)
                  --push-password-file <path>
                  --interval <seconds>       push interval (default 15)
                  --import                   write past sessions at the times they happened, once, then exit
                  --admin-key-file <path>    VictoriaMetrics' admin key, to reset its query cache after --import
                """)
                exit(0)
            default:
                log("unknown argument \(a) (see --help)"); exit(2)
            }
        }
        return o
    }
}

/// The source named in <state-dir>/source: a regular file holding otlp or sessions.
func chosenSource(_ stateDir: String) -> String? {
    var st = stat()
    let path = stateDir + "/source"
    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), st.st_size < 64,
          let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
    let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return ["otlp", "sessions"].contains(s) ? s : nil
}

let options = Options.parse(CommandLine.arguments)
signal(SIGPIPE, SIG_IGN)

// It reads one user's Claude Code files and listens for one user's Claude Code:
// as root it would do neither safely.
guard geteuid() != 0 else { log("refusing to run as root: run it as the user whose Claude Code it records"); exit(2) }
if let problem = validatePushURL(options.pushURL, allowRemote: false) { log(problem); exit(2) }
guard let stateDir = options.stateDir else { log("--state-dir is required"); exit(2) }

func secret(_ path: String?) -> String? {
    guard let path else { return nil }
    switch readSecretFile(path) {
    case .success(let s): return s
    case .failure(let e): log("\(e)"); exit(2)
    }
}

if options.importPast {
    let pusher = Pusher(url: options.pushURL, user: options.pushUser, password: secret(options.pushPasswordFile))
    exit(Importer.run(stateDir: stateDir, claudeDir: options.claudeDir, pusher: pusher,
                      adminKey: secret(options.adminKeyFile), version: version))
}

let usage = ClaudeUsage()
let source = options.source ?? chosenSource(stateDir)

guard let source else {
    log("v\(version) idle: no source chosen (run: barograph claude enable)")
    while true { sleep(3600) }
}

var pushPassword: String?
if let path = options.pushPasswordFile {
    switch readSecretFile(path) {
    case .success(let s): pushPassword = s
    case .failure(let e): log("\(e)"); exit(2)
    }
}

var reader: SessionReader?
switch source {
case "otlp":
    guard let tokenFile = options.otlpTokenFile else { log("--otlp-token-file is required for the otlp source"); exit(2) }
    let token: String
    switch readSecretFile(tokenFile) {
    case .success(let s): token = s
    case .failure(let e): log("\(e)"); exit(2)
    }
    let ingest = OTLPIngest(usage: usage, projects: Projects(root: options.claudeDir + "/projects"))
    let server = OTLPServer(
        port: options.otlpPort, token: token,
        handle: { path, body in
            do {
                if path == "/v1/metrics" { ingest.ingest(metrics: try OTLP.decodeMetrics(body)) }
                else { ingest.ingest(logs: try OTLP.decodeLogs(body)) }
                return 200
            } catch {
                return 400
            }
        },
        count: { reason in usage.store.add("claude_receiver_requests_total", [("result", reason)], 1, now: Date().timeIntervalSince1970) })
    do { try server.start() } catch { log("cannot listen: \(error)"); exit(1) }
    // The export says what requests cost, not what they carried: that comes from the session files.
    reader = SessionReader(claudeDir: options.claudeDir, statePath: stateDir + "/reader-state.json", usage: usage, mode: .contextOnly)
    log("v\(version) receiving Claude Code's OpenTelemetry export on 127.0.0.1:\(options.otlpPort); "
        + "reading what requests carried from \(options.claudeDir)/projects")
case "sessions":
    reader = SessionReader(claudeDir: options.claudeDir, statePath: stateDir + "/reader-state.json", usage: usage)
    log("v\(version) reading Claude Code's session files in \(options.claudeDir)/projects")
default:
    log("unknown source \(source)"); exit(2)
}

let pusher = Pusher(url: options.pushURL, user: options.pushUser, password: pushPassword)
while true {
    autoreleasepool {
        reader?.scan()
        let now = Date().timeIntervalSince1970
        var sink = MetricSink(timestampMs: Int64(now * 1000))
        usage.store.write(into: &sink, now: now)
        sink.add("claude_collector_info", 1, [("source", source), ("version", version)])
        pusher.push(sink.body)
    }
    Thread.sleep(forTimeInterval: options.interval)
}
