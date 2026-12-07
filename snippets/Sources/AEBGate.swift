import Foundation

// Fewer false collision alerts in dense traffic, the way production AEB does it (docs/research/AEB_FALSE_ALERTS.md,
// sections 1.1, 2.1, 3.1, 3.3, 5 rec. 2 and 3). Foundation only, tested in ios/tests/aeb.
//
// A. In-path-only targets (InPathGate). Our path corridor is one car width plus margin (default 2.2 m: half width
//    0.9 m + 0.2 m each side, our own choice), centred on our lane centre when the lanes are confident (curving with
//    them), else straight ahead. Only an object in the corridor may raise a collision alert (lead-TTC rule, trajectory
//    source, the learned gate's clause C). An object whose middle is in the corridor is in path at once (motorbikes:
//    after `confirm` s); an object overlapping the edge counts as a cut-in only after it has overlapped for `confirm` s
//    (default 0.4 s, from the report's 300–500 ms) while moving toward our centre. Objects beside us (adjacent lane,
//    parked at the kerb, oncoming) never trigger, however fast they close.
// B. Required deceleration instead of raw TTC (RequiredDecel). After a reaction time tr (default 1.2 s: Euro NCAP's
//    robot driver brakes 1.2 s after the FCW) the gap is d_r = d − v_rel·tr − standstill; the constant deceleration
//    our car needs so the gap never closes:
//      lead moving at constant speed (or stopped):  a = v_rel² / (2·d_r)
//      lead braking at b (known, > 0):              the lead stops after vL²/(2b); if it stops before we match its
//                                                   speed, a = v² / (2·(d_r + vL²/(2b)))
//    d_r ≤ 0: unavoidable at any deceleration (danger). Warning when a ≥ 3.5 m/s² (about 0.36 g; the report's CAMP
//    range 0.3–0.4 g, our choice inside it), danger when a ≥ 6.0 m/s² (above R152's 5.0 m/s² emergency-braking demand;
//    our choice). Driver response: a WARNING (never a danger) is suppressed while our measured deceleration is at least
//    the required one, or harder than 2.5 m/s² for 0.3 s (our choices, after the report's 3.3: do not warn a driver who
//    is already braking). Low-speed quiet: below 10 km/h (R152's lower bound) no warning; a danger only for a stopped
//    object in the corridor closer than 4 m (our choice).

struct AEBConfig: Equatable {
    var inPathOn = true           // engineer: "Chỉ cảnh báo vật trong đường đi (A)"
    var decelOn = true            // engineer: "Cảnh báo theo mức phanh cần (B)"
    var corridorWidth = 2.2       // m, total
    var confirm = 0.4             // s, cut-in / motorbike confirmation
    var minInward = 0.2           // m/s toward our centre for a cut-in
    var reaction = 1.2            // s
    var standstill = 1.0          // m kept at standstill (our choice)
    var warnDecel = 3.5           // m/s^2
    var dangerDecel = 6.0         // m/s^2
    var brakingSuppress = -2.5    // m/s^2: our deceleration harder than this (sustained) suppresses a warning
    var brakingHold = 0.3         // s
    var quietSpeedKmh = 10.0      // below it: no warning
    var quietDangerRange = 4.0    // m: below quiet speed, a danger only for a stopped object this close
    // Side impact (16/11/2026): the one exception to A, for the trajectory source only. An object outside the corridor
    // may alert when it is on a confirmed collision course (TrajectoryThreat: its path enters our car body + margin,
    // raised after 3 frames) with time to impact <= sideTTC ("TTC va chạm ngang"), moving toward us sideways at
    // >= sideLateral and closer than sideRange. Parked cars, parallel traffic and motorbikes riding beside us have
    // little sideways speed toward us and never pass.
    var sideTTC = 1.0             // s
    var sideLateral = 0.9         // m/s toward us (16/11/2026: 0.5 let vehicles being passed 2 m to the side through; their
                                  // tracked sideways drift was 0.5–0.8 m/s, the crossing car of nexar-00546 1.0–1.3 m/s)
    var sideRange = 15.0          // m
}

enum SideImpact {
    // course: the trajectory tracker's confirmed collision course; ttc: its time to impact; x, vx: lateral position and
    // speed (m, m/s, + right); z: range (m).
    static func allowed(course: Bool, ttc: Double?, x: Double, vx: Double, z: Double, config c: AEBConfig) -> Bool {
        guard course, let t = ttc, t > 0, t <= c.sideTTC, z <= c.sideRange else { return false }
        return x*vx < 0 && abs(vx) >= c.sideLateral // moving toward our centreline
    }
}

struct PathObject {
    var id: Int
    var x: Double, z: Double      // m (x + right of our centreline, z ahead)
    var vx: Double, vz: Double    // m/s relative (vz < 0: closing)
    var halfWidth: Double
    var motorbike: Bool
}

struct InPathGate {
    var config = AEBConfig()
    private var overlapSince: [Int: Double] = [:], insideSince: [Int: Double] = [:]
    private var lastT: Double?
    mutating func reset() { overlapSince = [:]; insideSince = [:]; lastT = nil }

    enum Status: String { case inPath = "in_path", cutIn = "cut_in", pending, beside, oncoming }

    // One frame. `centre(z)`: x of our path's centre at distance z. Returns each object's status; only inPath and cutIn
    // may alert.
    mutating func update(t: Double, objects: [PathObject], centre: (Double) -> Double) -> [Int: Status] {
        if let l = lastT, t < l { reset() }
        lastT = t
        let half = config.corridorWidth/2
        var out: [Int: Status] = [:]
        var seen = Set<Int>()
        for o in objects {
            seen.insert(o.id)
            let c = centre(o.z), off = o.x-c
            let middleIn = abs(off) <= half
            let overlap = min(o.x+o.halfWidth, c+half)-max(o.x-o.halfWidth, c-half) > 0
            let inward = off > 0 ? -o.vx : o.vx // toward our centre
            if overlap { overlapSince[o.id] = overlapSince[o.id] ?? t } else { overlapSince[o.id] = nil }
            if middleIn { insideSince[o.id] = insideSince[o.id] ?? t } else { insideSince[o.id] = nil }
            let overlapFor = overlapSince[o.id].map { t-$0 } ?? 0, insideFor = insideSince[o.id].map { t-$0 } ?? 0
            if middleIn {
                // In path. A motorbike only after it has stayed in the corridor for `confirm` (they weave).
                out[o.id] = !o.motorbike || insideFor >= config.confirm ? .inPath : .pending
            } else if overlap {
                // A cut-in: overlapping for `confirm` while moving toward our centre. A motorbike whose middle stays
                // beside us never triggers.
                if o.motorbike { out[o.id] = .beside }
                else { out[o.id] = overlapFor >= config.confirm && inward >= config.minInward ? .cutIn : .pending }
            } else { out[o.id] = .beside }
        }
        for id in Array(overlapSince.keys) where !seen.contains(id) { overlapSince[id] = nil }
        for id in Array(insideSince.keys) where !seen.contains(id) { insideSince[id] = nil }
        return out
    }
    static func mayAlert(_ s: Status?) -> Bool { s == .inPath || s == .cutIn }
}

enum RequiredDecel {
    // v: our speed (m/s); closing: relative closing speed (m/s, > 0 closing); d: gap (m); leadBraking: the lead's
    // deceleration (m/s^2, > 0) when known. Returns the deceleration needed (m/s^2), .infinity when unavoidable, 0 when
    // not closing.
    static func needed(v: Double, closing: Double, gap d: Double, reaction tr: Double, standstill: Double, leadBraking b: Double? = nil) -> Double {
        guard closing > 0 else { return 0 }
        let dr = d-closing*tr-standstill
        guard dr > 0 else { return .infinity }
        let vL = max(0, v-closing)
        if let b, b > 0.1, vL > 0 {
            // The lead stops after vL²/(2b); compare with matching its speed.
            let stopDist = vL*vL/(2*b)
            let aStop = v*v/(2*(dr+stopDist))
            return max(closing*closing/(2*dr), aStop)
        }
        return closing*closing/(2*dr)
    }
}

// The decision for one in-path target, with driver-response suppression and the low-speed quiet mode.
struct DecelDecider {
    var config = AEBConfig()
    private var brakingSince: Double?
    mutating func reset() { brakingSince = nil }
    enum Outcome: String { case none, warning, danger, suppressedBraking = "suppressed_braking", quietLowSpeed = "quiet_low_speed" }

    // ownAccel: our measured acceleration (m/s^2, nil when unknown).
    mutating func decide(t: Double, speedKmh: Double?, closing: Double, gap: Double, ownAccel: Double?, leadBraking: Double? = nil) -> (outcome: Outcome, needed: Double) {
        let c = config
        if let a = ownAccel, a <= c.brakingSuppress { brakingSince = brakingSince ?? t } else { brakingSince = nil }
        let v = (speedKmh ?? 0)/3.6
        let need = RequiredDecel.needed(v: max(v, closing), closing: closing, gap: gap, reaction: c.reaction, standstill: c.standstill, leadBraking: leadBraking)
        var level: Outcome = need >= c.dangerDecel ? .danger : need >= c.warnDecel ? .warning : .none
        if let s = speedKmh, s < c.quietSpeedKmh {
            let stopped = abs(closing-v) < 0.5 // the object's own speed ≈ 0
            if level == .warning { return (.quietLowSpeed, need) }
            if level == .danger && !(stopped && gap < c.quietDangerRange) { return (.quietLowSpeed, need) }
        }
        if level == .warning, let a = ownAccel {
            let braking = -a
            if braking >= need || (brakingSince.map { t-$0 >= c.brakingHold } ?? false) { level = .suppressedBraking }
        }
        return (level, need)
    }
}
