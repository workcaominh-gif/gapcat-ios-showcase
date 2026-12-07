import Foundation

// Speed-limit signs: the reader's classes (port of edge/signs/labels.py) and the speed limit in force from per-frame
// reads (port of edge/signs/temporal.py). Foundation only. A single frame's read is never announced: a limit is
// confirmed only after `nConsistent` confident reads of the same value inside `window`, with a majority of the
// confident reads. It stays in force until another limit or an end sign is confirmed, or `hold` passes.

enum SignLabels {
    static let limits = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120]
    // The reader's 14 outputs, in this order (the model's softmax index).
    static let classes = ["other"] + limits.map(String.init) + ["end"]
    static let other = 0
    static let end = classes.count-1
    static func limit(of name: String) -> Int? { name.allSatisfy(\.isNumber) && !name.isEmpty ? Int(name) : nil }
}

// One read of one sign crop. "unknown" means no reader is available (never a made-up number).
struct SignRead: Equatable {
    let label: String
    let probability: Double
    static let unknown = SignRead(label: "unknown", probability: 0)
}

struct LimitConfig: Equatable {
    var nConsistent = 3
    var window = 2.0
    var minConf = 0.6
    var majority = 2.0/3.0
    var hold = 600.0
    var cooldown = 3.0
    var json: [String: Any] {
        ["n_consistent": nConsistent, "window_s": window, "min_conf": minConf, "majority": majority, "hold_s": hold, "cooldown_s": cooldown]
    }
}

struct SignDecision {
    let t: Double
    let inForce: Int?
    var announced: Int? = nil
    var ended = false
    var candidate: String? = nil
    var event: SpeedSignEvent? = nil
    var votes: [String: Int] = [:]
}

struct LimitTracker {
    let c: LimitConfig
    private var reads: [(t: Double, name: String, p: Double)] = []
    private(set) var limit: Int?
    private var since: Double?
    private var confirmed: (name: String, t: Double)?
    private var conf = 0.0

    init(config: LimitConfig = LimitConfig()) { c = config }
    mutating func reset() { self = LimitTracker(config: c) }

    // reads: (reader class, probability) of every sign read in this frame; "other" and "unknown" are ignored.
    mutating func update(t: Double, reads frameReads: [SignRead], speedKmh: Double? = nil) -> SignDecision {
        for r in frameReads where r.label != "other" && r.label != "unknown" && r.probability >= c.minConf { reads.append((t, r.label, r.probability)) }
        reads = reads.filter { t-$0.t <= c.window }
        if limit != nil, let s = since, t-s > c.hold { limit = nil; since = nil }
        var votes: [String: Int] = [:]
        var order: [String] = [] // First-seen order breaks ties like Python's max over an insertion-ordered dict.
        for r in reads { if votes[r.name] == nil { order.append(r.name) }; votes[r.name, default: 0] += 1 }
        let total = votes.values.reduce(0, +)
        var lead: String?
        for name in order where lead == nil || votes[name]! > votes[lead!]! { lead = name }
        var announced: Int?, ended = false
        if let lead, Double(votes[lead]!) >= Double(c.nConsistent), Double(votes[lead]!) >= c.majority*Double(total) {
            let recent = confirmed.map { $0.name == lead && t-$0.t < c.cooldown } ?? false
            if !recent {
                let value = SignLabels.limit(of: lead)
                let probs = reads.filter { $0.name == lead }.map(\.p)
                if lead == "end" {
                    if limit != nil { ended = true }
                    limit = nil; since = nil
                } else if value != limit {
                    limit = value; since = t; announced = value
                    conf = probs.reduce(0, +)/Double(probs.count)
                } else { since = t }
                confirmed = (lead, t)
            }
        }
        var event: SpeedSignEvent?
        if let limit { event = SpeedSignEvent(t: t, confidence: Double(String(format: "%.3f", conf)) ?? conf, limitKmh: limit, speedKmh: speedKmh) }
        return SignDecision(t: t, inForce: limit, announced: announced, ended: ended, candidate: lead, event: event, votes: votes)
    }
}
