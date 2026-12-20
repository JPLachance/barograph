#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Finds the project a Claude Code session ran in from the names of the files in
/// `~/.claude/projects/<project>/<session>.jsonl`. It lists names only and never
/// opens a file. Used by the OpenTelemetry source, whose metrics carry the
/// session id but not the folder.
final class Projects {
    private let root: String
    private let homePrefix: String
    private let lock = NSLock()
    private var bySession: [String: String] = [:]
    private var lastScan: Double = -.infinity
    private let rescanAfter: Double
    static let maxRemembered = 20_000

    init(root: String, home: String = NSHomeDirectory(), rescanAfter: Double = 30) {
        self.root = root
        self.homePrefix = Projects.folderName(forPath: home)
        self.rescanAfter = rescanAfter
    }

    func project(ofSession session: String?, now: Double = Date().timeIntervalSince1970) -> String {
        guard let session, !session.isEmpty else { return "unknown" }
        lock.lock(); defer { lock.unlock() }
        if let p = bySession[session] { return p }
        // A session not seen yet: list the folders again, at most every rescanAfter seconds.
        if now - lastScan >= rescanAfter {
            lastScan = now
            scan()
        }
        return bySession[session] ?? "unknown"
    }

    private func scan() {
        var found: [String: String] = [:]
        for dir in Projects.listDirectory(root) where Projects.isPlainDirectory(root + "/" + dir) {
            let label = label(forFolder: dir)
            for file in Projects.listDirectory(root + "/" + dir) where file.hasSuffix(".jsonl") && !file.contains(".orphaned-") {
                found[String(file.dropLast(6))] = label
                if found.count >= Projects.maxRemembered { break }
            }
            if found.count >= Projects.maxRemembered { break }
        }
        bySession = found
    }

    /// The label for a project folder: its name without the home folder's
    /// prefix ("-Users-me-Projects-x" becomes "Projects-x"), "home" for the
    /// home folder itself.
    func label(forFolder dir: String) -> String {
        var name = dir
        if name == homePrefix { return "home" }
        if name.hasPrefix(homePrefix + "-") { name = String(name.dropFirst(homePrefix.count + 1)) }
        return UsageStore.clean(name, default: "unknown")
    }

    /// Claude Code's folder name for a path: every character that is not a
    /// letter or a digit becomes "-".
    static func folderName(forPath path: String) -> String {
        String(path.unicodeScalars.map { c -> Character in
            (c.properties.isAlphabetic || ("0"..."9").contains(c)) && c.isASCII ? Character(c) : "-"
        })
    }

    static func listDirectory(_ path: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    }

    /// A directory that is not a symbolic link and belongs to this user.
    static func isPlainDirectory(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR && st.st_uid == geteuid()
    }
}
