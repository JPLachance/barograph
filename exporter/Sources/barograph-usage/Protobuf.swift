import Foundation

/// A protobuf decoder for the few OTLP messages barograph reads, written by hand
/// to keep the no-dependency rule. Its input comes from the network (any program
/// that holds the token), so every length is checked against what is left, a
/// varint is at most 10 bytes, groups are refused, and nothing recurses: the
/// decoder only descends into the fixed OTLP message structure, and nested
/// values (arrays, key-value lists) are skipped, never parsed. A request may hold
/// at most `OTLP.maxItems` decoded items (see `DecodeBudget`).
struct ProtoError: Error, Equatable {
    let reason: String
}

/// How many items (resources, metrics, points, records, attributes) one request
/// may decode into. An empty submessage is 2 bytes on the wire but a struct of a
/// hundred bytes or more once decoded, so without this cap a body under the size
/// limit could still take hundreds of megabytes.
final class DecodeBudget {
    private(set) var left: Int
    init(_ items: Int) { left = items }
    func take() throws {
        left -= 1
        guard left >= 0 else { throw ProtoError(reason: "too many items in one request") }
    }
}

struct ProtoReader {
    private let bytes: [UInt8]
    private var i: Int
    private let end: Int
    /// Shared by every reader of one request, so the cap covers the whole body.
    private let budget: DecodeBudget

    init(_ bytes: [UInt8], _ range: Range<Int>? = nil, budget: DecodeBudget = DecodeBudget(OTLP.maxItems)) {
        self.bytes = bytes
        i = range?.lowerBound ?? 0
        end = range?.upperBound ?? bytes.count
        self.budget = budget
    }

    /// Counts one decoded item against the request's budget.
    func take() throws { try budget.take() }

    var atEnd: Bool { i >= end }

    /// The next field number and wire type, or nil at the end of the message.
    mutating func next() throws -> (field: UInt64, wire: UInt8)? {
        guard i < end else { return nil }
        let key = try varint()
        let wire = UInt8(key & 7)
        let field = key >> 3
        guard field > 0 else { throw ProtoError(reason: "field number 0") }
        return (field, wire)
    }

    mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard i < end else { throw ProtoError(reason: "truncated varint") }
            let b = bytes[i]
            i += 1
            if shift == 63 && b > 1 { throw ProtoError(reason: "varint overflow") }
            result |= UInt64(b & 0x7F) << shift
            if b < 0x80 { return result }
            shift += 7
            guard shift <= 63 else { throw ProtoError(reason: "varint too long") }
        }
    }

    mutating func fixed64() throws -> UInt64 {
        guard end - i >= 8 else { throw ProtoError(reason: "truncated fixed64") }
        var v: UInt64 = 0
        for k in 0..<8 { v |= UInt64(bytes[i + k]) << (8 * UInt64(k)) }
        i += 8
        return v
    }

    mutating func fixed32() throws -> UInt32 {
        guard end - i >= 4 else { throw ProtoError(reason: "truncated fixed32") }
        var v: UInt32 = 0
        for k in 0..<4 { v |= UInt32(bytes[i + k]) << (8 * UInt32(k)) }
        i += 4
        return v
    }

    /// The range of a length-delimited field's content, inside this message.
    mutating func lengthDelimited() throws -> Range<Int> {
        let n = try varint()
        guard n <= UInt64(end - i) else { throw ProtoError(reason: "length past the end") }
        let r = i..<(i + Int(n))
        i += Int(n)
        return r
    }

    mutating func skip(_ wire: UInt8) throws {
        switch wire {
        case 0: _ = try varint()
        case 1: _ = try fixed64()
        case 2: _ = try lengthDelimited()
        case 5: _ = try fixed32()
        default: throw ProtoError(reason: "unsupported wire type \(wire)")
        }
    }

    func sub(_ r: Range<Int>) -> ProtoReader { ProtoReader(bytes, r, budget: budget) }

    func string(_ r: Range<Int>) -> String { String(decoding: bytes[r], as: UTF8.self) }
}

// MARK: - The OTLP messages barograph reads

/// Scalar attribute values only, as text; arrays, maps and bytes are left out.
typealias Attributes = [String: String]

struct NumberPoint: Equatable {
    var attributes: Attributes = [:]
    var startTimeNanos: UInt64 = 0
    var value: Double = 0
}

struct SumMetric: Equatable {
    var name = ""
    var cumulative = false
    var points: [NumberPoint] = []
}

struct ResourceMetrics: Equatable {
    var resource: Attributes = [:]
    var sums: [SumMetric] = []
}

struct LogRecord: Equatable {
    var body: String?
    var eventName: String?
    var attributes: Attributes = [:]
}

struct ResourceLogs: Equatable {
    var resource: Attributes = [:]
    var records: [LogRecord] = []
}

enum OTLP {
    /// Longest attribute value kept while decoding; labels are cut shorter later.
    static let maxValueLength = 256

    /// Most items one request may decode into. Claude Code sends at most a few
    /// thousand (a log batch is up to 512 records of about 30 attributes each).
    static let maxItems = 100_000

    /// ExportMetricsServiceRequest: only Sum metrics (Claude Code's counters).
    static func decodeMetrics(_ bytes: [UInt8]) throws -> [ResourceMetrics] {
        var out: [ResourceMetrics] = []
        var r = ProtoReader(bytes)
        while let (f, w) = try r.next() {
            guard f == 1, w == 2 else { try r.skip(w); continue }
            out.append(try resourceMetrics(r.sub(try r.lengthDelimited())))
        }
        return out
    }

    /// ExportLogsServiceRequest: Claude Code's events.
    static func decodeLogs(_ bytes: [UInt8]) throws -> [ResourceLogs] {
        var out: [ResourceLogs] = []
        var r = ProtoReader(bytes)
        while let (f, w) = try r.next() {
            guard f == 1, w == 2 else { try r.skip(w); continue }
            out.append(try resourceLogs(r.sub(try r.lengthDelimited())))
        }
        return out
    }

    private static func resourceMetrics(_ m: ProtoReader) throws -> ResourceMetrics {
        var m = m, out = ResourceMetrics()
        try m.take()
        while let (f, w) = try m.next() {
            switch (f, w) {
            case (1, 2): out.resource = try resource(m.sub(try m.lengthDelimited()))
            case (2, 2):   // ScopeMetrics
                var s = m.sub(try m.lengthDelimited())
                while let (f2, w2) = try s.next() {
                    if f2 == 2, w2 == 2 {
                        if let sum = try metric(s.sub(try s.lengthDelimited())) { out.sums.append(sum) }
                    } else { try s.skip(w2) }
                }
            default: try m.skip(w)
            }
        }
        return out
    }

    /// A Metric, if it is a Sum; other kinds (gauges, histograms) are skipped.
    private static func metric(_ m: ProtoReader) throws -> SumMetric? {
        var m = m, out = SumMetric(), isSum = false
        try m.take()
        while let (f, w) = try m.next() {
            switch (f, w) {
            case (1, 2): out.name = clip(m.string(try m.lengthDelimited()))
            case (7, 2):
                isSum = true
                var s = m.sub(try m.lengthDelimited())
                while let (f2, w2) = try s.next() {
                    switch (f2, w2) {
                    case (1, 2): out.points.append(try numberPoint(s.sub(try s.lengthDelimited())))
                    case (2, 0): out.cumulative = try s.varint() == 2   // AGGREGATION_TEMPORALITY_CUMULATIVE
                    default: try s.skip(w2)
                    }
                }
            default: try m.skip(w)
            }
        }
        return isSum ? out : nil
    }

    private static func numberPoint(_ p: ProtoReader) throws -> NumberPoint {
        var p = p, out = NumberPoint()
        try p.take()
        while let (f, w) = try p.next() {
            switch (f, w) {
            case (7, 2): try keyValue(p.sub(try p.lengthDelimited()), into: &out.attributes)
            case (2, 1): out.startTimeNanos = try p.fixed64()
            case (4, 1): out.value = Double(bitPattern: try p.fixed64())
            case (6, 1): out.value = Double(Int64(bitPattern: try p.fixed64()))
            default: try p.skip(w)
            }
        }
        return out
    }

    private static func resourceLogs(_ m: ProtoReader) throws -> ResourceLogs {
        var m = m, out = ResourceLogs()
        try m.take()
        while let (f, w) = try m.next() {
            switch (f, w) {
            case (1, 2): out.resource = try resource(m.sub(try m.lengthDelimited()))
            case (2, 2):   // ScopeLogs
                var s = m.sub(try m.lengthDelimited())
                while let (f2, w2) = try s.next() {
                    if f2 == 2, w2 == 2 {
                        out.records.append(try logRecord(s.sub(try s.lengthDelimited())))
                    } else { try s.skip(w2) }
                }
            default: try m.skip(w)
            }
        }
        return out
    }

    private static func logRecord(_ r: ProtoReader) throws -> LogRecord {
        var r = r, out = LogRecord()
        try r.take()
        while let (f, w) = try r.next() {
            switch (f, w) {
            case (5, 2): out.body = try anyValue(r.sub(try r.lengthDelimited()))
            case (6, 2): try keyValue(r.sub(try r.lengthDelimited()), into: &out.attributes)
            case (12, 2): out.eventName = clip(r.string(try r.lengthDelimited()))
            default: try r.skip(w)
            }
        }
        return out
    }

    private static func resource(_ r: ProtoReader) throws -> Attributes {
        var r = r, out = Attributes()
        while let (f, w) = try r.next() {
            if f == 1, w == 2 { try keyValue(r.sub(try r.lengthDelimited()), into: &out) } else { try r.skip(w) }
        }
        return out
    }

    private static func keyValue(_ kv: ProtoReader, into attributes: inout Attributes) throws {
        var kv = kv, key: String?, value: String?
        try kv.take()
        while let (f, w) = try kv.next() {
            switch (f, w) {
            case (1, 2): key = clip(kv.string(try kv.lengthDelimited()))
            case (2, 2): value = try anyValue(kv.sub(try kv.lengthDelimited()))
            default: try kv.skip(w)
            }
        }
        if let key, let value { attributes[key] = value }
    }

    /// AnyValue as text: strings, booleans, integers and doubles. Arrays, maps and
    /// bytes give nil (skipped without being parsed).
    private static func anyValue(_ v: ProtoReader) throws -> String? {
        var v = v, out: String?
        while let (f, w) = try v.next() {
            switch (f, w) {
            case (1, 2): out = clip(v.string(try v.lengthDelimited()))
            case (2, 0): out = try v.varint() != 0 ? "true" : "false"
            case (3, 0): out = String(Int64(bitPattern: try v.varint()))
            case (4, 1): out = number(Double(bitPattern: try v.fixed64()))
            default: try v.skip(w)
            }
        }
        return out
    }

    static func number(_ d: Double) -> String {
        if d.isFinite, d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return String(d)
    }

    private static func clip(_ s: String) -> String {
        s.count <= maxValueLength ? s : String(s.prefix(maxValueLength))
    }
}
