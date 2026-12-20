#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// What the receiver accepts, decided from the request line and headers alone,
/// before any of the body is read. Every rule is a defence (threat-model
/// section 8):
/// - POST only, and no CORS headers ever, so a web page cannot read an answer;
/// - Host must name 127.0.0.1 or localhost on this port (DNS rebinding);
/// - Content-Type must be application/x-protobuf, which a web page can only
///   send after a CORS preflight that is refused (no-cors form posts);
/// - the token, compared in constant time (other local accounts and programs);
/// - a Content-Length of at most 4 MiB, no chunked or compressed bodies.
enum OTLPRequestCheck {
    static let maxBodyBytes = 4 << 20
    static let maxHeaderBytes = 16 << 10
    static let maxHeaders = 64
    static let tokenHeader = "x-barograph-token"
    static let paths: Set<String> = ["/v1/metrics", "/v1/logs"]

    struct Head: Equatable {
        var method = ""
        var path = ""
        var headers: [String: String] = [:]   // lowercase names
    }

    enum Verdict: Equatable {
        case accept(path: String, length: Int)
        case reject(status: Int, reason: String)
    }

    /// Parses the bytes before the blank line. nil if malformed, or if a header
    /// appears twice (two Host or Content-Length headers would be ambiguous).
    static func parseHead(_ bytes: ArraySlice<UInt8>) -> Head? {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2] == "HTTP/1.1" || requestLine[2] == "HTTP/1.0" else { return nil }
        var head = Head(method: String(requestLine[0]), path: String(requestLine[1]))
        guard lines.count <= maxHeaders else { return nil }
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].lowercased()
            guard !name.isEmpty, !name.contains(" "), !name.contains("\t") else { return nil }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard head.headers[name] == nil else { return nil }
            head.headers[name] = value
        }
        return head
    }

    static func check(_ head: Head, port: UInt16, token: String) -> Verdict {
        guard head.method == "POST" else { return .reject(status: 405, reason: "bad_method") }
        let host = (head.headers["host"] ?? "").lowercased()
        guard host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else {
            return .reject(status: 421, reason: "bad_host")
        }
        guard paths.contains(head.path) else { return .reject(status: 404, reason: "bad_path") }
        let type = (head.headers["content-type"] ?? "").split(separator: ";").first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard type == "application/x-protobuf" else { return .reject(status: 415, reason: "bad_type") }
        guard constantTimeEqual(head.headers[tokenHeader] ?? "", token) else {
            return .reject(status: 401, reason: "bad_token")
        }
        guard head.headers["transfer-encoding"] == nil else { return .reject(status: 411, reason: "no_length") }
        if let enc = head.headers["content-encoding"], enc.lowercased() != "identity" {
            return .reject(status: 415, reason: "compressed")
        }
        guard let lengthText = head.headers["content-length"], let length = Int(lengthText), length >= 0 else {
            return .reject(status: 411, reason: "no_length")
        }
        guard length <= maxBodyBytes else { return .reject(status: 413, reason: "too_large") }
        return .accept(path: head.path, length: length)
    }

    /// Compares every byte whatever the first difference, so the time taken
    /// says nothing about how much of a guess was right.
    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count, !y.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}

/// A minimal HTTP/1.1 server for OTLP on 127.0.0.1 only: one request per
/// connection, bounded headers, body and time, and at most `maxConnections`
/// at once.
final class OTLPServer {
    let port: UInt16
    private let token: String
    private let handle: (_ path: String, _ body: [UInt8]) -> Int   // returns the HTTP status
    private let count: (_ reason: String) -> Void
    private var listener: Int32 = -1
    private let slots: DispatchSemaphore
    static let maxConnections = 16
    static let timeoutSeconds = 10

    init(port: UInt16, token: String, handle: @escaping (String, [UInt8]) -> Int, count: @escaping (String) -> Void) {
        self.port = port
        self.token = token
        self.handle = handle
        self.count = count
        slots = DispatchSemaphore(value: Self.maxConnections)
    }

    /// Binds 127.0.0.1:port and serves on a background thread.
    func start() throws {
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw ProtoError(reason: "socket: \(errno)") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        // Loopback only, never a configurable address: nothing off this Mac can connect.
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            let e = errno
            close(fd)
            throw ProtoError(reason: e == EADDRINUSE ? "127.0.0.1:\(port) is already in use" : "bind: \(e)")
        }
        guard listen(fd, 32) == 0 else { close(fd); throw ProtoError(reason: "listen: \(errno)") }
        listener = fd
        Thread { [self] in acceptLoop() }.start()
    }

    private func acceptLoop() {
        while true {
            let conn = accept(listener, nil, nil)
            if conn < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                usleep(100_000)
                continue
            }
            guard slots.wait(timeout: .now()) == .success else {
                count("busy")
                close(conn)
                continue
            }
            DispatchQueue.global().async { [self] in
                serve(conn)
                close(conn)
                slots.signal()
            }
        }
    }

    private func serve(_ fd: Int32) {
        var tv = timeval(tv_sec: Self.timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        #if canImport(Darwin)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        let deadline = Date().addingTimeInterval(Double(Self.timeoutSeconds))

        // Headers: up to the blank line, at most maxHeaderBytes.
        var buffer: [UInt8] = []
        var headEnd: Int?
        var chunk = [UInt8](repeating: 0, count: 16 << 10)
        while headEnd == nil {
            guard Date() < deadline, buffer.count < OTLPRequestCheck.maxHeaderBytes else { return reply(fd, 431, "bad_head") }
            let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return }
            buffer.append(contentsOf: chunk[0..<n])
            headEnd = Self.blankLine(in: buffer)
        }
        guard let end = headEnd, let head = OTLPRequestCheck.parseHead(buffer[0..<end]) else {
            return reply(fd, 400, "bad_head")
        }
        switch OTLPRequestCheck.check(head, port: port, token: token) {
        case let .reject(status, reason):
            reply(fd, status, reason)
        case let .accept(path, length):
            var body = Array(buffer[(end + 4)...].prefix(length))
            body.reserveCapacity(length)
            while body.count < length {
                guard Date() < deadline else { return reply(fd, 408, "slow") }
                let want = min(chunk.count, length - body.count)
                let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, want, 0) }
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return }
                body.append(contentsOf: chunk[0..<n])
            }
            let status = handle(path, body)
            reply(fd, status, status == 200 ? "ok" : "bad_body")
        }
    }

    /// Answers with an empty body and no CORS headers, then closes.
    private func reply(_ fd: Int32, _ status: Int, _ reason: String) {
        count(reason)
        let text: String
        switch status {
        case 200: text = "OK"
        case 400: text = "Bad Request"
        case 401: text = "Unauthorized"
        case 404: text = "Not Found"
        case 405: text = "Method Not Allowed"
        case 408: text = "Request Timeout"
        case 411: text = "Length Required"
        case 413: text = "Content Too Large"
        case 415: text = "Unsupported Media Type"
        case 421: text = "Misdirected Request"
        case 431: text = "Request Header Fields Too Large"
        default: text = "Error"
        }
        let response = "HTTP/1.1 \(status) \(text)\r\nContent-Type: application/x-protobuf\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        let bytes = Array(response.utf8)
        var sent = 0
        while sent < bytes.count {
            #if canImport(Glibc)
            let n = bytes.withUnsafeBytes { send(fd, $0.baseAddress! + sent, $0.count - sent, Int32(MSG_NOSIGNAL)) }
            #else
            let n = bytes.withUnsafeBytes { send(fd, $0.baseAddress! + sent, $0.count - sent, 0) }
            #endif
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return }
            sent += n
        }
    }

    static func blankLine(in b: [UInt8]) -> Int? {
        guard b.count >= 4 else { return nil }
        for i in 0...(b.count - 4) where b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10 {
            return i
        }
        return nil
    }
}
