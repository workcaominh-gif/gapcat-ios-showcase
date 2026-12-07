import Foundation

// Rule-based alarm gate (docs: ios/ALARM_GATE.md). The learned collision model's risk alone fires too many false alarms;
// this gate also uses what the app already knows: ego speed, distance / closing speed / TTC of the nearest object in or near
// the ego path. Foundation-only and deterministic (time comes in with the input), so it is unit-tested in ios/tests/alarmgate.
// It only ever LOWERS the learned model's level (or adds the geometric emergency); it never controls the car.
// Optional input: what the 3-D map says about our corridor (WorldCorridor.swift). It can veto a model alarm when the
// corridor is clear far enough, or let a model danger through when something close in the corridor is coming closer.

// Every tunable value, named. Defaults are the owner's initial values (28/11/2026).
struct AlarmGateConfig: Equatable {
    var slowSpeed = 2.5            // m/s (~9 km/h): below it no model alarm unless TTC < slowTTC          (rule 1)
    var slowTTC = 1.0              // s
    var warnRange = 40.0           // m: warn needs an object in/near the path within this range ...       (rule 2)
    var warnTTC = 4.0              // s: ... or a TTC below this
    var holdEvaluations = 2        // evaluations a candidate level must persist ...                       (rule 2)
    var holdSeconds = 0.4          // s: ... and at least this long (the learned risk updates a few times a second)
    var dangerTTC = 2.5            // s: danger needs TTC below this ...                                    (rule 3)
    var headwaySeconds = 1.0       // s: ... or distance < headwaySeconds * ego speed, with closing > 0
    var emergencyTTC = 1.2         // s: geometric emergency (any risk) with an in-path object ...
    var emergencySpeed = 5.0       // m/s: ... and ego speed above this
    var cooldownSeconds = 3.0      // s: same level is not repeated this long after an alarm ended         (rule 4)
    var releaseSeconds = 0.5       // s: a candidate may drop out this long without ending the alarm (anti-flicker)
    var closingWindow = 1.0        // s: distance history used for the closing speed
    var closingMinSpan = 0.3       // s: shortest history span that gives a closing speed
    var nearPathMargin = 1.5       // m: an object this far beside the corridor edge still counts as "near the path"
    var emergencyRisk = 1.0        // risk reported for the emergency event
    var worldMaxAge = 1.2          // s: an older 3-D map is ignored (the gate then decides without it)
    var worldMinMaps = 2           // maps that must agree before the map may veto
    var worldVetoDistance = 10.0   // m: veto needs the corridor clear to max(this, ...                      (rule 6)
    var worldVetoSeconds = 2.5     // s: ... this x ego speed); unknown speed needs the whole map range
    var worldSeenFrom = 5.0        // m: nearer is under the camera's view
    var worldMinSeen = 0.5         // share of that stretch the model must have put something in (road counts)
    var worldConfirmRange = 10.0   // m: blocked this close ...                                              (rule 7)
    var worldConfirmClosing = 1.5  // m/s: ... and coming closer at least this fast lets a model danger through
}

enum AlarmGateLevel: Int, Comparable {
    case none = 0, warn = 1, danger = 2
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

struct AlarmGateObject: Equatable {
    var id: Int
    var distance: Double           // m ahead
    var lateral: Double            // m, + right of the predicted path centre
    var inPath: Bool               // in the ego corridor (or a confirmed cut-in)
    var closingHint: Double?       // m/s from the world tracker (> 0 closing), used when the distance history is too short
}

struct AlarmGateInput {
    var t: Double
    var risk: Double?              // learned risk now (nil: the learned model is not in use this frame)
    var warnThreshold: Double
    var dangerThreshold: Double
    var egoSpeed: Double?          // m/s (GPS); nil: unknown, treated as moving
    var object: AlarmGateObject?   // nearest object ahead in / near the path
    var pathKnown: Bool            // false: no path / object data this frame -> fallback (rule 5)
    var world: WorldAhead? = nil   // the 3-D map of our corridor (nil: off or not available)
}

struct AlarmGateDecision: Equatable {
    var level: AlarmGateLevel      // what may alarm now
    var raw: AlarmGateLevel        // what the learned risk alone asked for
    var reason: String
    var ttc: Double?, closing: Double?, distance: Double?
    var emergency = false
    var world: String? = nil       // what the 3-D map said to a model alarm (AlarmGate.mapVeto), nil: not asked
    var allowed: Bool { level != .none }
}

struct AlarmGate {
    var config = AlarmGateConfig()
    private var hist: [(t: Double, d: Double)] = []
    private var histID: Int?
    private var candSince: Double?, candCount = 0, candLevel = AlarmGateLevel.none
    private var active = AlarmGateLevel.none, lastCandT = -Double.infinity
    private var endedT = -Double.infinity, endedLevel = AlarmGateLevel.none

    init(config: AlarmGateConfig = AlarmGateConfig()) { self.config = config }

    mutating func reset() {
        hist = []; histID = nil; candSince = nil; candCount = 0; candLevel = .none
        active = .none; lastCandT = -.infinity; endedT = -.infinity; endedLevel = .none
    }

    // Closing speed (m/s, > 0 closing) from the distance history, else the tracker's hint.
    private mutating func closingSpeed(_ o: AlarmGateObject, t: Double) -> Double? {
        if histID != o.id { hist = []; histID = o.id }
        hist.append((t, o.distance))
        hist.removeAll { t-$0.t > config.closingWindow }
        if let first = hist.first, t-first.t >= config.closingMinSpan { return (first.d-o.distance)/(t-first.t) }
        return o.closingHint
    }

    // Rule 6. "clear": the map vetoes. Every other answer leaves the alarm alone and says why: whenever the map cannot
    // be trusted for this distance the gate behaves as if there were no map.
    static func mapVeto(_ w: WorldAhead, now: Double, speed: Double?, trackerTTC: Double?, inPath: Bool,
                        config c: AlarmGateConfig) -> String {
        if now-w.time > c.worldMaxAge || w.time-now > 0.5 { return "stale" }
        if !w.reliable { return "camera_unsure" }
        if inPath, let k = trackerTTC, k < c.dangerTTC { return "tracker_close" } // independent evidence of a collision course
        let need = speed.map { max(c.worldVetoDistance, $0*c.worldVetoSeconds) } ?? WorldRows.range
        if need > WorldRows.range+1e-9 { return "beyond_range" }
        if w.clear < need-1e-9 { return "blocked" }
        if w.maps < c.worldMinMaps { return "few_maps" }
        if w.seenShare(from: c.worldSeenFrom, to: need) < c.worldMinSeen { return "unseen" }
        return "clear"
    }

    // Rule 7: something close in the corridor and coming closer.
    static func mapConfirms(_ w: WorldAhead, now: Double, config c: AlarmGateConfig) -> Bool {
        guard now-w.time <= c.worldMaxAge, w.time-now <= 0.5, w.reliable else { return false }
        guard let n = w.nearest, let k = w.closing else { return false }
        return n <= c.worldConfirmRange && k >= c.worldConfirmClosing
    }

    mutating func evaluate(_ i: AlarmGateInput) -> AlarmGateDecision {
        let c = config
        var raw = AlarmGateLevel.none
        if let r = i.risk { raw = r >= i.dangerThreshold ? .danger : r >= i.warnThreshold ? .warn : .none }

        var closing: Double?, ttc: Double?
        if let o = i.object {
            closing = closingSpeed(o, t: i.t)
            if let k = closing, k > 0.05 { ttc = o.distance/k }
        } else { hist = []; histID = nil }
        let v = i.egoSpeed
        var d = AlarmGateDecision(level: .none, raw: raw, reason: "", ttc: ttc, closing: closing, distance: i.object?.distance)

        // Candidate level before the hold / cooldown, with the reason it stands.
        var cand = AlarmGateLevel.none, why = "below_warn"
        let emergency = ttc.map { $0 < c.emergencyTTC } == true && i.object?.inPath == true && (v ?? 0) > c.emergencySpeed
        if emergency {
            cand = .danger; why = "geometric_emergency"; d.emergency = true
        } else if raw != .none {
            if let v, v < c.slowSpeed, !(ttc.map { $0 < c.slowTTC } ?? false) {
                why = "slow_speed"                                                        // rule 1 (also in the fallback)
            } else if !i.pathKnown && i.object == nil {
                cand = raw; why = "fallback_no_path"                                      // rule 5
            } else if let o = i.object {
                let near = o.distance <= c.warnRange || (ttc.map { $0 < c.warnTTC } ?? false)
                if !near { why = "object_far" }
                else if raw == .danger {
                    let dangerous = (ttc.map { $0 < c.dangerTTC } ?? false) ||
                        (v.map { o.distance < c.headwaySeconds*$0 } == true && (closing ?? 0) > 0)
                    if dangerous { cand = .danger; why = "danger_ok" } else { cand = .warn; why = "danger_downgraded" }
                } else { cand = .warn; why = "warn_ok" }
            } else { cand = raw; why = "no_object_unverified" }                          // nothing near the path is NOT "clear": unknown != clear (review 1/12, item 5); only the map's positive evidence may veto below
        }

        // The 3-D map (rules 6 and 7). Never against the geometric emergency; rule 1 still holds.
        if let w = i.world, !emergency, raw != .none, why != "slow_speed" {
            if raw == .danger, cand < .danger, Self.mapConfirms(w, now: i.t, config: c) {
                cand = .danger; why = "world_confirm"; d.world = "confirm"
            } else if cand != .none {
                let said = Self.mapVeto(w, now: i.t, speed: v, trackerTTC: ttc, inPath: i.object?.inPath == true, config: c)
                d.world = said
                if said == "clear" { cand = .none; why = "world_clear" }
            }
        }

        // Hold (rule 2): the candidate must persist for holdEvaluations evaluations and holdSeconds; the emergency is immediate.
        let kept = cand != .none && !emergency
        if cand == .none {
            if i.t-lastCandT > c.releaseSeconds { candSince = nil; candCount = 0; candLevel = .none }
        } else {
            if candSince == nil { candSince = i.t; candCount = 0 }
            candCount += 1; candLevel = cand; lastCandT = i.t
        }
        var out = cand
        if kept, candCount < c.holdEvaluations || i.t-(candSince ?? i.t) < c.holdSeconds-1e-9 { out = .none; why = "hold:"+why }
        // Release hysteresis: a short dropout does not end a running alarm.
        if out == .none, active != .none, i.t-lastCandT <= c.releaseSeconds, candLevel != .none, cand == .none { out = candLevel; why = "release_hold" }

        // Cooldown (rule 4): a new alarm of the same (or lower) level right after one ended is blocked; escalation to danger is not.
        if out > active {
            let escalation = out == .danger && active == .warn
            if !escalation, i.t-endedT < c.cooldownSeconds, out <= endedLevel { out = .none; why = "cooldown" }
        }
        if out == .none, active != .none { endedT = i.t; endedLevel = active }
        active = out
        d.level = out; d.reason = why
        return d
    }
}

// The settings switch "Lọc cảnh báo theo tốc độ & khoảng cách" (default ON). The toggle row belongs to the settings view.
enum AlarmGateSettings {
    static let key = "alarmGateEnabled"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) == nil ? true : UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

// The settings switch "Dùng bản đồ 3D để lọc cảnh báo" (default OFF since 1/12/2026: Tesla plan phase A, review item 5).
// It only acts while the gate above is on. While it is off and a map happens to be running, the pipeline still logs what the
// map WOULD have vetoed / confirmed (`shadow=` in Documents/WorldMap/gate.log) without changing any alarm.
enum WorldGateSettings {
    static let key = "worldGateEnabled"
    static let defaultEnabled = false
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) == nil ? defaultEnabled : UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

// The settings switch "Kết hợp TTC với cảnh báo va chạm" (default OFF). ON: a learned collision alert passes only when an object in
// the path has a short TTC (AlertPipeline); a model danger with no tracked object still passes. Read once per frame.
enum FcwTTCSettings {
    static let key = "fcwTTCCombine"
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    /// How the TTC and the model cooperate when the switch is ON: `and` = both must agree (default), `or` = either one warns.
    enum Mode: String { case and, or }
    static let modeKey = "fcw.ttc.mode"
    static var mode: Mode {
        get { Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .and }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }
}

// Ring buffer of the last decisions (for the drive review): suppressed or allowed, with the reason.
final class AlarmGateLog {
    static let shared = AlarmGateLog()
    struct Entry { let t: Double; let risk: Double?; let raw: AlarmGateLevel; let level: AlarmGateLevel; let reason: String
                   let speed: Double?, distance: Double?, ttc: Double?
                   var world: String? = nil                      // what the 3-D map said (nil: not asked)
                   var withoutMap: AlarmGateLevel? = nil         // the level the same gate gives without the map
                   var mapNearest: Double? = nil, mapClosing: Double? = nil, mapAge: Double? = nil }
    private let lock = NSLock()
    private var ring: [Entry] = []
    static let capacity = 400
    func add(_ e: Entry) {
        lock.lock(); defer { lock.unlock() }
        ring.append(e); if ring.count > Self.capacity { ring.removeFirst(ring.count-Self.capacity) }
    }
    var entries: [Entry] { lock.lock(); defer { lock.unlock() }; return ring }
}

extension AlarmGateObject {
    // The nearest tracked object ahead that is in the corridor, a cut-in / pending candidate, or beside it by less than
    // nearPathMargin (needs AEBGate.swift's PathObject and InPathGate.Status).
    static func nearest(_ objects: [PathObject], status: [Int: InPathGate.Status], corridorWidth: Double,
                        config: AlarmGateConfig, centre: ((Double) -> Double)?) -> AlarmGateObject? {
        var best: AlarmGateObject?
        for o in objects where o.z > 0.5 {
            let s = status[o.id]
            let lateral = o.x-(centre?(o.z) ?? 0)
            let near = abs(lateral)-o.halfWidth <= corridorWidth/2+config.nearPathMargin
            guard near || s == .pending || InPathGate.mayAlert(s) else { continue }
            if best == nil || o.z < best!.distance {
                best = AlarmGateObject(id: o.id, distance: o.z, lateral: lateral, inPath: InPathGate.mayAlert(s),
                                       closingHint: o.vz < 0 ? -o.vz : nil)
            }
        }
        return best
    }
}
