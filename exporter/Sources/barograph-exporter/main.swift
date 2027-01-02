import BarographCore
import Darwin
import Foundation

let version = "0.4.1"

struct Options {
    var interval: Double = 10
    var pushURL = URL(string: "http://127.0.0.1:18428/api/v1/import/prometheus")!
    var pushUser = "barograph"
    var pushPasswordFile: String?
    var allowRemotePush = false
    var once = false
    var powermetrics = true

    static func parse(_ args: [String]) -> Options {
        var o = Options()
        var it = args.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--interval":
                guard let v = it.next().flatMap(Double.init), v >= 1, v <= 3600 else {
                    log("--interval needs a number of seconds from 1 to 3600"); exit(2)
                }
                o.interval = v
            case "--push-url":
                guard let v = it.next().flatMap(URL.init(string:)) else { log("--push-url needs a URL"); exit(2) }
                o.pushURL = v
            case "--push-user":
                guard let v = it.next(), !v.isEmpty, !v.contains(":") else { log("--push-user needs a name without ':'"); exit(2) }
                o.pushUser = v
            case "--push-password-file":
                guard let v = it.next() else { log("--push-password-file needs a path"); exit(2) }
                o.pushPasswordFile = v
            case "--allow-remote-push": o.allowRemotePush = true
            case "--once": o.once = true
            case "--no-powermetrics": o.powermetrics = false
            case "--version": print(version); exit(0)
            case "-h", "--help":
                print("""
                barograph-exporter \(version) — macOS metrics for VictoriaMetrics

                  --interval <seconds>   sampling interval (default 10)
                  --push-url <url>       Prometheus import endpoint
                                         (default http://127.0.0.1:18428/api/v1/import/prometheus)
                  --push-user <name>     basic-auth user (default barograph)
                  --push-password-file <path>
                                         basic-auth password, read from a file that only
                                         this user can read (never pass secrets as arguments)
                  --allow-remote-push    allow a push URL that is not on this Mac
                  --once                 take two samples 2s apart, print metrics, exit
                  --no-powermetrics      do not run powermetrics even as root
                """)
                exit(0)
            default:
                log("unknown argument \(a) (see --help)"); exit(2)
            }
        }
        return o
    }
}

// MARK: - Main loop

logName = "barograph-exporter"
let options = Options.parse(CommandLine.arguments)
let isRoot = geteuid() == 0
signal(SIGPIPE, SIG_IGN)

if let problem = validatePushURL(options.pushURL, allowRemote: options.allowRemotePush) {
    log(problem); exit(2)
}
var pushPassword: String?
if let path = options.pushPasswordFile {
    switch readSecretFile(path) {
    case .success(let s): pushPassword = s
    case .failure(let e): log("\(e)"); exit(2)
    }
}

let processes = ProcessCollector()
let system = SystemCollector()
let iokit = IOKitCollector()
let fans = FanCollector()
var power: PowerMetricsCollector?
if isRoot && options.powermetrics && !options.once {
    power = PowerMetricsCollector(intervalSeconds: options.interval)
    power?.start()
}

func sample() -> MetricSink {
    let started = Date()
    var sink = MetricSink(timestampMs: Int64(started.timeIntervalSince1970 * 1000))
    processes.collect(into: &sink)
    system.collect(into: &sink)
    iokit.collect(into: &sink)
    fans.collect(into: &sink)
    power?.collect(into: &sink)
    sink.add("exporter_running_as_root", isRoot ? 1 : 0)
    sink.add("exporter_info", 1, [("version", version)])
    sink.add("exporter_collect_seconds", Date().timeIntervalSince(started))
    return sink
}

if options.once {
    _ = sample()
    Thread.sleep(forTimeInterval: 2)
    print(sample().body, terminator: "")
    exit(0)
}

log("v\(version) starting: interval \(options.interval)s, root=\(isRoot), push=\(options.pushURL), auth=\(pushPassword == nil ? "none" : "basic")")
if !isRoot {
    log("not running as root: only this user's processes get resource metrics, and powermetrics is off")
}

let pusher = Pusher(url: options.pushURL, user: options.pushUser, password: pushPassword)
autoreleasepool { _ = sample() }   // establish the baseline for rates
while true {
    let tickStart = Date()
    let next = tickStart.addingTimeInterval(options.interval)
    // Align to the interval grid so timestamps line up with Telegraf's.
    let aligned = (next.timeIntervalSince1970 / options.interval).rounded(.down) * options.interval
    Thread.sleep(until: Date(timeIntervalSince1970: aligned))
    // A command-line program has no run loop to drain autoreleased Foundation
    // objects (IORegistry dictionaries, URLSession bookkeeping), so drain them
    // every cycle; without this the exporter grows by ~0.5 MB per sample.
    autoreleasepool {
        pusher.push(sample().body)
    }
}
