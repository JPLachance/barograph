import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Never follows redirects: a redirect could carry the password, or the
/// recorded process history, to another server.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The connection to barograph's VictoriaMetrics: who it talks to, and with which
/// password. Other modules can only query through it; Pusher alone writes.
package final class VictoriaMetrics: Sendable {
    private let url: URL
    private let session: URLSession
    private let authorization: String?
    private let timeout: TimeInterval?

    /// `timeout`: the most seconds a request may take, answer included, and
    /// VictoriaMetrics may work on a query. Without it, a request only fails after 10
    /// seconds of silence.
    package init(url: URL, user: String, password: String?, timeout: TimeInterval? = nil) {
        self.url = url
        self.timeout = timeout
        authorization = password.map { "Basic " + Data("\(user):\($0)".utf8).base64EncodedString() }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout ?? 10
        if let timeout { cfg.timeoutIntervalForResource = timeout }
        cfg.connectionProxyDictionary = [:]          // never send metrics through a system proxy
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        session = URLSession(configuration: cfg, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// The finite values of an instant query, one per series, or an error.
    /// A sample older than `lookback` seconds counts as missing (VictoriaMetrics
    /// allows 5 minutes by default).
    package func query(_ promql: String, lookback: Int? = nil) -> Result<[Double], PushError> {
        var parameters = ["query": promql]
        if let lookback { parameters["step"] = "\(lookback)s" }
        if let timeout { parameters["timeout"] = "\(timeout)s" }
        guard let target = endpoint("/api/v1/query", parameters) else { return .failure(PushError("bad URL")) }
        return exchange(nil, to: target).flatMap { data in
            guard let values = Self.values(in: data) else { return .failure(PushError("unexpected answer")) }
            return .success(values)
        }
    }

    /// The values in the answer to an instant query, or nil when it is not one.
    static func values(in answer: Data) -> [Double]? {
        guard let obj = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
              obj["status"] as? String == "success",
              let result = (obj["data"] as? [String: Any])?["result"] as? [[String: Any]] else { return nil }
        return result.compactMap { series in
            guard let sample = series["value"] as? [Any], sample.count == 2,
                  let text = sample[1] as? String, let value = Double(text), value.isFinite else { return nil }
            return value
        }
    }

    /// One series of an answer: the value of each label, and its samples in order of time.
    package struct Series: Sendable {
        package let labels: [String: String]
        package let samples: [(time: Double, value: Double)]
    }

    /// The finite values of an instant query, with their labels.
    package func series(_ promql: String) -> Result<[Series], PushError> {
        ask("/api/v1/query", ["query": promql])
    }

    /// The finite values of a query at each `step` seconds from `start` to `end`, both
    /// included. `nocache` keeps VictoriaMetrics from moving these times.
    package func series(_ promql: String, from start: Int, to end: Int, step: Int) -> Result<[Series], PushError> {
        ask("/api/v1/query_range", ["query": promql, "start": "\(start)", "end": "\(end)", "step": "\(step)s", "nocache": "1"])
    }

    private func ask(_ path: String, _ query: [String: String]) -> Result<[Series], PushError> {
        var parameters = query
        if let timeout { parameters["timeout"] = "\(timeout)s" }
        guard let target = endpoint(path, parameters) else { return .failure(PushError("bad URL")) }
        return exchange(nil, to: target).flatMap { data in
            guard let series = Self.series(in: data) else { return .failure(PushError("unexpected answer")) }
            return .success(series)
        }
    }

    /// The series in the answer to an instant or a range query, or nil when it is not one.
    static func series(in answer: Data) -> [Series]? {
        guard let obj = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
              obj["status"] as? String == "success",
              let result = (obj["data"] as? [String: Any])?["result"] as? [[String: Any]] else { return nil }
        return result.map { one in
            let raw = one["values"] as? [[Any]] ?? (one["value"] as? [Any]).map { [$0] } ?? []
            return Series(labels: one["metric"] as? [String: String] ?? [:], samples: raw.compactMap { sample in
                guard sample.count == 2, let time = (sample[0] as? NSNumber)?.doubleValue,
                      let text = sample[1] as? String, let value = Double(text), value.isFinite else { return nil }
                return (time, value)
            })
        }
    }

    /// Another path of the same server.
    func endpoint(_ path: String, _ parameters: [String: String]) -> URL? {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.path = path
        c.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" as it is, and servers read it as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }

    /// Sends a request (POST with a body, GET without) and returns the answer's
    /// body, or an error.
    func exchange(_ body: Data?, to target: URL? = nil) -> Result<Data, PushError> {
        var req = URLRequest(url: target ?? url)
        req.httpMethod = body == nil ? "GET" : "POST"
        if body != nil { req.setValue("text/plain", forHTTPHeaderField: "Content-Type") }
        if let authorization { req.setValue(authorization, forHTTPHeaderField: "Authorization") }
        req.httpBody = body

        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<Data, PushError> = .failure(PushError("no response"))
        session.dataTask(with: req) { data, resp, err in
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                result = .success(data ?? Data())
            } else {
                result = .failure(PushError(err?.localizedDescription ?? "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)"))
            }
            done.signal()
        }.resume()
        done.wait()
        return result
    }
}
