// Shared by barograph's programs: the push to VictoriaMetrics, the password file
// and the logging. Moved unchanged from the exporter's main.swift.
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The name each log line starts with; each program sets its own.
nonisolated(unsafe) package var logName = "barograph"

package func log(_ message: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write("\(ts) \(logName): \(message)\n".data(using: .utf8)!)
}

/// Checks that the push target keeps the data on this Mac, unless explicitly allowed.
package func validatePushURL(_ url: URL, allowRemote: Bool) -> String? {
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
package func readSecretFile(_ path: String) -> Result<String, SecretFileError> {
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

package struct PushError: Error, CustomStringConvertible {
    package let description: String
    package init(_ description: String) { self.description = description }
}

package enum SecretFileError: Error, CustomStringConvertible {
    case unreadable(String), notRegular(String), wrongOwner(String), tooOpen(String)
    package var description: String {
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
package final class Pusher {
    private let url: URL
    private var pending: [Data] = []
    private var pendingBytes = 0
    private let maxPendingBytes = 64 << 20        // ~2 hours at default settings
    private let maxRequestBytes = 4 << 20
    private let maxRequestsPerTick = 8
    private let session: URLSession
    private let authorization: String?
    private var failing = false

    package init(url: URL, user: String, password: String?) {
        self.url = url
        authorization = password.map { "Basic " + Data("\(user):\($0)".utf8).base64EncodedString() }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.connectionProxyDictionary = [:]          // never send metrics through a system proxy
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        session = URLSession(configuration: cfg, delegate: NoRedirects(), delegateQueue: nil)
    }

    package func push(_ body: String) {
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

    /// Sends one body now, without buffering. Returns nil once VictoriaMetrics
    /// accepted it, or an error description (imports must know).
    package func send(_ body: String) -> String? {
        post(Data(body.utf8))
    }

    /// The value of an instant query to the same VictoriaMetrics (nil when the
    /// query has no result), or an error.
    package func query(_ promql: String) -> Result<Double?, PushError> {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return .failure(PushError("bad URL")) }
        c.path = "/api/v1/query"
        c.queryItems = [URLQueryItem(name: "query", value: promql)]
        guard let target = c.url else { return .failure(PushError("bad URL")) }
        let (data, error) = exchange(nil, to: target)
        if let error { return .failure(PushError(error)) }
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["status"] as? String == "success", let result = (obj["data"] as? [String: Any])?["result"] as? [[String: Any]] else {
            return .failure(PushError("unexpected answer"))
        }
        guard let value = result.first?["value"] as? [Any], value.count == 2,
              let text = value[1] as? String, let v = Double(text), v.isFinite else { return .success(nil) }
        return .success(v)
    }

    /// Asks VictoriaMetrics to drop its cache of query results, after samples
    /// were written in the past (it caches results for older time ranges).
    /// `authKey` comes from a file and only travels in this request. It is the
    /// cache reset's own key, never the admin key: whatever listens there gets it.
    package func resetCache(authKey: String) -> String? {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "bad URL" }
        c.path = "/internal/resetRollupResultCache"
        c.queryItems = [URLQueryItem(name: "authKey", value: authKey)]
        guard let reset = c.url else { return "bad URL" }
        return post(Data(), to: reset)   // VictoriaMetrics answers 405 to a GET here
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
    private func post(_ body: Data?, to target: URL? = nil) -> String? {
        exchange(body, to: target).1
    }

    /// Sends a request (POST with a body, GET without) and returns the answer's
    /// body on success, or an error description.
    private func exchange(_ body: Data?, to target: URL? = nil) -> (Data?, String?) {
        var req = URLRequest(url: target ?? url)
        req.httpMethod = body == nil ? "GET" : "POST"
        if body != nil { req.setValue("text/plain", forHTTPHeaderField: "Content-Type") }
        if let authorization { req.setValue(authorization, forHTTPHeaderField: "Authorization") }
        req.httpBody = body

        let done = DispatchSemaphore(value: 0)
        var result: String? = "no response"
        var answer: Data?
        session.dataTask(with: req) { data, resp, err in
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                result = nil
                answer = data
            } else {
                result = err?.localizedDescription ?? "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)"
            }
            done.signal()
        }.resume()
        done.wait()
        return (answer, result)
    }
}

