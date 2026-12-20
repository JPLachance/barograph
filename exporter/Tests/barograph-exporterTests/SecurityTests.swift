import Foundation
import Testing
@testable import BarographCore
@testable import barograph_exporter

/// Process names and paths come from other programs, and from other accounts
/// when the exporter runs as root: they are attacker-controlled input.
@Suite struct LabelEscaping {
    @Test func quotesAndBackslashesAreEscaped() {
        #expect(MetricSink.escape(#"a"b\c"#) == #"a\"b\\c"#)
    }

    @Test func newlinesCannotForgeSamples() {
        var sink = MetricSink(timestampMs: 1)
        sink.add("process_count", 1, [("process", "evil\nbarograph_memory_used_bytes 0 1")])
        #expect(sink.body.split(separator: "\n").count == 1)
        #expect(!sink.body.contains("\nbarograph_memory_used_bytes"))
    }

    @Test(arguments: ["\r", "\n", "\u{0}", "\u{1F}", "\u{7F}", "\u{80}", "\u{85}", "\u{9F}", "\u{2028}", "\u{2029}"])
    func controlCharactersAreReplaced(_ c: String) {
        #expect(MetricSink.escape("a\(c)b") == "a?b")
    }

    @Test func escapeSequencesLoseTheirEscapeCharacter() {
        #expect(MetricSink.escape("a\u{1B}[2Jb") == "a?[2Jb")
    }

    @Test(arguments: ["é", "日本", "\u{A0}", "\u{2027}", "\u{202A}"])
    func printableTextIsKept(_ c: String) {
        #expect(MetricSink.escape("a\(c)b") == "a\(c)b")
    }

    @Test func longValuesAreTruncated() {
        let v = MetricSink.escape(String(repeating: "x", count: 10_000))
        #expect(v.count == MetricSink.maxLabelValueLength + 1)   // plus the ellipsis
    }

    @Test func metricAndLabelNamesAreSanitized() {
        #expect(sanitize("a{b=\"c\"} 1") == "a_b_c_1")
        #expect(sanitize("") == "unnamed")
    }

    @Test func nonFiniteValuesAreDropped() {
        var sink = MetricSink(timestampMs: 1)
        sink.add("x", Double.nan)
        sink.add("y", Double.infinity)
        #expect(sink.lines.isEmpty)
    }
}

@Suite struct PushTarget {
    @Test(arguments: [
        "http://127.0.0.1:18428/api/v1/import/prometheus",
        "http://localhost:1/x", "http://LOCALHOST:1/x", "http://[::1]:1/x",
    ])
    func loopbackIsAccepted(_ s: String) {
        #expect(validatePushURL(URL(string: s)!, allowRemote: false) == nil)
    }

    @Test(arguments: [
        "http://example.com/x", "http://127.0.0.1.example.com/x", "http://10.0.0.1/x",
        "file:///etc/passwd", "ftp://127.0.0.1/x", "http://user:pw@127.0.0.1/x",
        // *.localhost is loopback only in browsers; macOS's resolver may ask DNS.
        "http://mac.localhost:1/x", "http://evil.example.localhost/x", "http://localhost.example.com/x",
    ])
    func everythingElseIsRefused(_ s: String) {
        #expect(validatePushURL(URL(string: s)!, allowRemote: false) != nil)
    }

    @Test func remoteNeedsExplicitOptIn() {
        #expect(validatePushURL(URL(string: "https://example.com/x")!, allowRemote: true) == nil)
    }
}

@Suite struct SecretFiles {
    func tempFile(_ content: String, mode: mode_t) throws -> String {
        let path = NSTemporaryDirectory() + "barograph-test-\(UUID().uuidString)"
        try content.write(toFile: path, atomically: false, encoding: .utf8)
        chmod(path, mode)
        return path
    }

    @Test func privateFileIsRead() throws {
        let p = try tempFile("s3cret\n", mode: 0o600)
        defer { unlink(p) }
        #expect(try readSecretFile(p).get() == "s3cret")
    }

    @Test func groupOrWorldReadableIsRefused() throws {
        let p = try tempFile("s3cret", mode: 0o644)
        defer { unlink(p) }
        #expect(throws: SecretFileError.self) { try readSecretFile(p).get() }
    }

    @Test func symlinkIsRefused() throws {
        let target = try tempFile("s3cret", mode: 0o600)
        let link = target + "-link"
        symlink(target, link)
        defer { unlink(target); unlink(link) }
        #expect(throws: SecretFileError.self) { try readSecretFile(link).get() }
    }

    @Test func symlinkIsRefusedAsNotRegular() throws {
        let target = try tempFile("s3cret", mode: 0o600)
        let link = target + "-link"
        symlink(target, link)
        defer { unlink(target); unlink(link) }
        guard case .failure(.notRegular) = readSecretFile(link) else {
            Issue.record("a symlink must be refused as not a regular file"); return
        }
    }

    @Test func fifoIsRefusedWithoutBlocking() throws {
        let path = NSTemporaryDirectory() + "barograph-test-\(UUID().uuidString)"
        #expect(mkfifo(path, 0o600) == 0)
        defer { unlink(path) }
        guard case .failure(.notRegular) = readSecretFile(path) else {
            Issue.record("a FIFO must be refused as not a regular file"); return
        }
    }

    @Test func directoryIsRefused() throws {
        let path = NSTemporaryDirectory() + "barograph-test-\(UUID().uuidString)"
        #expect(mkdir(path, 0o700) == 0)
        defer { rmdir(path) }
        #expect(throws: SecretFileError.self) { try readSecretFile(path).get() }
    }

    @Test func emptyAndOversizedAreRefused() throws {
        let empty = try tempFile("", mode: 0o600)
        let big = try tempFile(String(repeating: "x", count: 4097), mode: 0o600)
        defer { unlink(empty); unlink(big) }
        #expect(throws: SecretFileError.self) { try readSecretFile(empty).get() }
        #expect(throws: SecretFileError.self) { try readSecretFile(big).get() }
    }

    @Test func largestAllowedFileIsReadWhole() throws {
        let secret = String(repeating: "x", count: 4095)
        let p = try tempFile(secret + "\n", mode: 0o600)
        defer { unlink(p) }
        #expect(try readSecretFile(p).get() == secret)
    }

    @Test func multiLineIsRefused() throws {
        let p = try tempFile("a\nb", mode: 0o600)
        defer { unlink(p) }
        #expect(throws: SecretFileError.self) { try readSecretFile(p).get() }
    }
}

/// Process names are attacker-chosen; new names must not create series faster
/// than VictoriaMetrics' hourly series limit allows.
@Suite struct SeriesAdmission {
    func names(_ prefix: String, _ n: Int) -> [String] { (0..<n).map { "\(prefix)\($0)" } }

    @Test func firstSampleAdmitsEverythingRunning() {
        var a = KeyAdmission<String>(maxKeys: 3000)
        let keys = names("p", 500)
        #expect(a.admit(keys, now: 0) == Set(keys))
    }

    @Test func knownKeysKeepTheirSeriesDuringAFlood() {
        var a = KeyAdmission<String>(maxKeys: 3000)
        let keys = names("p", 500)
        _ = a.admit(keys, now: 0)
        for t in 1...360 {
            let got = a.admit(names("x\(t)-", 2000) + keys, now: Double(t) * 10)   // flood ranked first
            #expect(Set(keys).isSubset(of: got))
        }
    }

    @Test func freshNamesEverySampleAreRateLimited() {
        var a = KeyAdmission<String>(maxKeys: 3000)
        _ = a.admit(names("boot", 300), now: 0)
        var newSeriesKeys = 0
        // One hour of 2,000 fresh names every 10 s.
        for t in 1...360 { newSeriesKeys += a.admit(names("r\(t)-", 2000), now: Double(t) * 10).count }
        #expect(newSeriesKeys <= 2700 + 1000 + 1001)   // leftover start tokens + burst + one hour of refill
        #expect(newSeriesKeys * 9 + 300 * 9 < 100_000)
    }

    @Test func perSampleCapLeavesRoomForOther() {
        var a = KeyAdmission<String>(maxKeys: 100)
        #expect(a.admit(names("p", 150), now: 0).count == 99)
        var b = KeyAdmission<String>(maxKeys: 100)
        #expect(b.admit(names("p", 100), now: 0).count == 100)
    }

    @Test func heaviestKeysWinWhenTokensRunOut() {
        var a = KeyAdmission<String>(maxKeys: 10)
        _ = a.admit(names("p", 10), now: 0)             // uses all 10 start tokens
        let admitted = a.admit(["new-heavy", "new-light"], now: 3.6 * 1.5)   // refills 1.5 tokens (1000/h)
        #expect(admitted == ["new-heavy"])
    }

    @Test func forgottenKeysExpire() {
        var a = KeyAdmission<String>(maxKeys: 3000)
        _ = a.admit(names("p", 100), now: 0)
        _ = a.admit(["q"], now: 3601)
        #expect(a.rememberedCount == 1)
    }
}
