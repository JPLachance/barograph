import Foundation

/// Decides which label keys get series of their own, so that attacker-chosen
/// names cannot create series faster than VictoriaMetrics accepts them.
///
/// Any account can start processes with any name, and every new
/// (process, app, user) key becomes about 9 new series. A cap per sample is not
/// enough: fewer than `maxKeys` processes that take fresh names every sample
/// would still create thousands of series every interval, reach
/// `-storage.maxHourlySeries=100000` within minutes, and make VictoriaMetrics
/// drop every new series, real ones included, for the rest of the hour.
///
/// So a key seen within the last `ttl` keeps its series; a key not seen
/// recently needs one token, and tokens refill at `newKeysPerHour` up to
/// `burst`. The first sample may admit up to `maxKeys` keys (what is already
/// running). Keys that are refused are folded into `_other` by the caller.
///
/// Worst case in one hour, with the defaults: 3,000 keys at start, then
/// 1,000 (burst) + 1,000 (refill) new ones, about 5,000 keys × 9 ≈ 45,000
/// series: well under the 100,000 hourly limit.
struct KeyAdmission<Key: Hashable> {
    let maxKeys: Int
    let newKeysPerHour: Double
    let burst: Double
    let ttl: Double

    private(set) var tokens: Double
    private var lastSeen: [Key: Double] = [:]
    private var lastRefill: Double?

    init(maxKeys: Int, newKeysPerHour: Double = 1000, burst: Double = 1000, ttl: Double = 3600) {
        self.maxKeys = maxKeys
        self.newKeysPerHour = newKeysPerHour
        self.burst = burst
        self.ttl = ttl
        tokens = Double(maxKeys)   // the first sample admits what is already running
    }

    /// Number of keys currently remembered (bounded by admissions within `ttl`).
    var rememberedCount: Int { lastSeen.count }

    /// Returns the keys that keep their own series. `ranked` lists every key of
    /// this sample, most important first; `now` is a monotonic time in seconds.
    /// At most `maxKeys - 1` keys are admitted when some must be folded, so the
    /// caller's `_other` key keeps the total at `maxKeys` or below.
    mutating func admit(_ ranked: [Key], now: Double) -> Set<Key> {
        if let last = lastRefill, now > last, tokens < burst {
            tokens = min(burst, tokens + (now - last) * newKeysPerHour / 3600)
        }
        lastRefill = now
        lastSeen = lastSeen.filter { now - $0.value < ttl }

        // If every key fits, none is folded and no `_other` is needed. Otherwise
        // one slot is kept for `_other`. (When a key is refused for lack of
        // tokens, fewer than ranked.count <= maxKeys are admitted, so there is
        // room for `_other` too.)
        let limit = ranked.count <= maxKeys ? ranked.count : maxKeys - 1
        var admitted = Set<Key>()
        for key in ranked where admitted.count < limit {
            if lastSeen[key] != nil {
                admitted.insert(key)
            } else if tokens >= 1 {
                tokens -= 1
                admitted.insert(key)
            }
        }
        for key in admitted { lastSeen[key] = now }
        return admitted
    }
}
