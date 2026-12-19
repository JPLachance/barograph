import Darwin
import Foundation

let version = "0.1.0"

func log(_ message: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write("\(ts) barograph-exporter: \(message)\n".data(using: .utf8)!)
}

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

/// Checks that the push target keeps the data on this Mac, unless explicitly allowed.
func validatePushURL(_ url: URL, allowRemote: Bool) -> String? {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
        return "push URL must be http or https"
    }
    guard url.user == nil, url.password == nil else {
        return "push URL must not contain credentials; use --push-password-file"
    }
    guard let host = url.host?.lowercased() else { return "push URL has no host" }
    // Only names that are always loopback. A *.localhost name is "this computer"
    // in browsers (RFC 6761), but outside them it is not guaranteed: VPN and
    // DNS-filtering tools can answer it with another address.
    let loopback = host == "127.0.0.1" || host == "::1" || host == "[::1]" || host == "localhost"
    if !loopback && !allowRemote {
        return "push URL \(host) is not on this Mac; pass --allow-remote-push to send metrics elsewhere"
    }
    return nil
}

/// Reads a secret from a regular file that belongs to the effective user and
/// that no other account can read. Returns the secret or an error description.
///
/// The file is opened once, without following a symlink (O_NOFOLLOW) and
/// without blocking on a FIFO (O_NONBLOCK); every check is then made with
/// fstat on that descriptor and the content is read from it, so the file
/// cannot be swapped between the checks and the read.
func readSecretFile(_ path: String) -> Result<String, SecretFileError> {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return .failure(errno == ELOOP ? .notRegular(path) : .unreadable(path)) }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0 else { return .failure(.unreadable(path)) }
    guard (st.st_mode & S_IFMT) == S_IFREG else { return .failure(.notRegular(path)) }
    guard st.st_uid == geteuid() else { return .failure(.wrongOwner(path)) }
    guard (st.st_mode & 0o077) == 0 else { return .failure(.tooOpen(path)) }
    guard st.st_size > 0, st.st_size <= 4096 else { return .failure(.unreadable(path)) }

    var buffer = [UInt8](repeating: 0, count: 4097)
    var count = 0
    while count < buffer.count {
        let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress! + count, $0.count - count) }
        if n < 0, errno == EINTR { continue }
        guard n >= 0 else { return .failure(.unreadable(path)) }
        if n == 0 { break }
        count += n
    }
    guard count > 0, count <= 4096,
          let text = String(bytes: buffer[..<count], encoding: .utf8) else { return .failure(.unreadable(path)) }
    let secret = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !secret.isEmpty, !secret.contains(where: { $0.isNewline }) else { return .failure(.unreadable(path)) }
    return .success(secret)
}

enum SecretFileError: Error, CustomStringConvertible {
    case unreadable(String), notRegular(String), wrongOwner(String), tooOpen(String)
    var description: String {
        switch self {
        case .unreadable(let p): return "cannot read a secret from \(p)"
        case .notRegular(let p): return "\(p) must be a regular file, not a link"
        case .wrongOwner(let p): return "\(p) must belong to the user running the exporter"
        case .tooOpen(let p): return "\(p) must not be readable by other accounts (chmod 600)"
        }
    }
}

/// Never follows redirects: a redirect could carry the password, or the
/// recorded process history, to another server.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Pushes batches to VictoriaMetrics. While VictoriaMetrics is unreachable,
/// unsent batches are kept in memory (bounded by bytes, oldest dropped first)
/// and drained in small requests once it is back, so short outages and
/// restarts leave no gaps.
final class Pusher {
    private let url: URL
    private var pending: [Data] = []
    private var pendingBytes = 0
    private let maxPendingBytes = 64 << 20        // ~2 hours at default settings
    private let maxRequestBytes = 4 << 20
    private let maxRequestsPerTick = 8
    private let session: URLSession
    private let authorization: String?
    private var failing = false

    init(url: URL, user: String, password: String?) {
        self.url = url
        authorization = password.map { "Basic " + Data("\(user):\($0)".utf8).base64EncodedString() }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.connectionProxyDictionary = [:]          // never send metrics through a system proxy
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        session = URLSession(configuration: cfg, delegate: NoRedirects(), delegateQueue: nil)
    }

    func push(_ body: String) {
        enqueue(Data(body.utf8))
        for _ in 0..<maxRequestsPerTick {
            guard !pending.isEmpty else { break }
            // Oldest first, up to maxRequestBytes (always at least one batch).
            var count = 0, size = 0
            while count < pending.count, count == 0 || size + pending[count].count <= maxRequestBytes {
                size += pending[count].count
                count += 1
            }
            var body = Data(capacity: size)
            pending.prefix(count).forEach { body.append($0) }

            if let error = post(body) {
                if !failing {
                    log("push failed (\(error)); buffering in memory")
                    failing = true
                }
                return
            }
            pending.removeFirst(count)
            pendingBytes -= size
        }
        if failing && pending.isEmpty {
            log("push recovered; backlog delivered")
            failing = false
        }
    }

    private func enqueue(_ data: Data) {
        pending.append(data)
        pendingBytes += data.count
        var dropped = 0
        while pendingBytes > maxPendingBytes, pending.count > 1 {
            pendingBytes -= pending.removeFirst().count
            dropped += 1
        }
        if dropped > 0 { log("buffer full; dropped \(dropped) oldest batch(es)") }
    }

    /// Returns nil on success, or an error description.
    private func post(_ body: Data) -> String? {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        if let authorization { req.setValue(authorization, forHTTPHeaderField: "Authorization") }
        req.httpBody = body

        let done = DispatchSemaphore(value: 0)
        var result: String? = "no response"
        session.dataTask(with: req) { _, resp, err in
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                result = nil
            } else {
                result = err?.localizedDescription ?? "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)"
            }
            done.signal()
        }.resume()
        done.wait()
        return result
    }
}

// MARK: - Main loop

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
