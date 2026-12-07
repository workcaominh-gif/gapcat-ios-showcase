import Foundation

// "Quỹ đạo": a geometric threat tracker over every tracked road user ahead (Foundation only, tested in
// ios/tests/threat). The owner (14/11/2026): trace all objects in front of us, see whether they are going toward us,
// toward our centre line and toward our car, working alongside the collision model.
//
// Input: the world tracker's (BEVWorld) tracks each frame: id, position (x m, + right; z m ahead, relative to our car).
// No new tracker: only a short history per id, kept here. Per object, from the last `window` s (robust straight-line
// fit of x(t) and z(t): least squares, then refit without the worst sample when it is far off), not two-frame
// differences:
//   vz, vx            relative velocity (vz < 0: closing)
//   toward us         vz <= -minClosing
//   toward centre     |x| shrinking (x * vx < 0, |vx| >= minLateral)
//   TTC               z / -vz (closing only)
//   lateral miss      how close its near side comes to our centre line before we reach it (straight-line path)
//   collision course  closing, TTC <= horizon, miss <= ego half width + margin
//   confidence        history span / window, lowered by the fit residual
// Ignored: under `minSamples` samples or `minSpan` s of history, implausible speeds. Hysteresis: a collision course must
// hold `raiseFrames` frames in a row to be raised and is cleared after `clearFrames` frames without it.
// Levels: TTC <= dangerTTC: DANGER, <= warningTTC: WARNING (engineer thresholds "traj.*").

struct ThreatConfig: Equatable {
    var enabled = false         // "Cảnh báo theo quỹ đạo": off by default (15/11/2026, the owner: start with the model's decision only)
    var window = 1.2            // s of history in the fit
    var minSpan = 0.5           // s of history before an object is judged
    var minSamples = 5
    var egoHalfWidth = 1.0      // m
    var margin = 0.3            // m
    var horizon = 4.0           // s: collision course only within this time
    var warningTTC = 2.0        // s
    var dangerTTC = 1.2         // s
    var minClosing = 0.5        // m/s
    var minLateral = 0.2        // m/s
    var maxSpeed = 60.0         // m/s: faster relative motion is a tracking error
    var maxLateralSpeed = 8.0   // m/s
    var raiseFrames = 3
    var clearFrames = 3
    var minConfidence = 0.5
    var agreeTTC = 1.5          // s: a closing object under it lets a confident learned alert through ("TTC đồng thuận"; was 3.0)
}

struct ThreatObservation {
    var id: Int
    var x: Double, z: Double    // m
    var halfWidth: Double       // m
    var objectClass: String     // for the callout (car, truck, motorbike, ...)
    var bearing: String         // ahead | left | right, from where it is now
}

struct Threat: Equatable {
    var id: Int
    var x: Double, z: Double
    var vx: Double, vz: Double
    var ttc: Double?            // s (closing only)
    var miss: Double?           // m, predicted lateral miss at arrival (0 = hits our centre line)
    var towardUs: Bool
    var towardCentre: Bool
    var course: Bool            // collision course, after hysteresis
    var level: AlertSeverity?   // set only on a collision course
    var confidence: Double
    var objectClass: String
    var bearing: String
    var halfWidth = 0.9
    // The next `seconds` of the straight-line path (relative to our car), for drawing.
    func path(seconds: Double = 2, steps: Int = 8) -> [(x: Double, z: Double)] {
        (0...steps).map { i in let t = seconds*Double(i)/Double(steps); return (x+vx*t, z+vz*t) }.filter { $0.z > 0.3 }
    }
}

struct TrajectoryTracker {
    var config = ThreatConfig()
    private var history: [Int: [(t: Double, x: Double, z: Double)]] = [:]
    private var onFrames: [Int: Int] = [:], offFrames: [Int: Int] = [:], raised: Set<Int> = []
    private var lastT: Double?

    init(config: ThreatConfig = ThreatConfig()) { self.config = config }
    mutating func reset() { history = [:]; onFrames = [:]; offFrames = [:]; raised = []; lastT = nil }

    // Least squares of v(t) = a + b t; refit without the worst sample if it is more than 3x the RMS residual.
    static func fit(_ t: [Double], _ v: [Double]) -> (slope: Double, value: Double, rms: Double)? {
        func ls(_ idx: [Int]) -> (Double, Double, Double)? {
            let n = Double(idx.count); guard n >= 3 else { return nil }
            let mt = idx.map { t[$0] }.reduce(0, +)/n, mv = idx.map { v[$0] }.reduce(0, +)/n
            let sxx = idx.map { (t[$0]-mt)*(t[$0]-mt) }.reduce(0, +); guard sxx > 1e-9 else { return nil }
            let b = idx.map { (t[$0]-mt)*(v[$0]-mv) }.reduce(0, +)/sxx, a = mv-b*mt
            let rms = sqrt(idx.map { pow(v[$0]-(a+b*t[$0]), 2) }.reduce(0, +)/n)
            return (a, b, rms)
        }
        var idx = Array(t.indices)
        guard var r = ls(idx) else { return nil }
        if let worst = idx.max(by: { abs(v[$0]-(r.0+r.1*t[$0])) < abs(v[$1]-(r.0+r.1*t[$1])) }),
           abs(v[worst]-(r.0+r.1*t[worst])) > 3*max(r.2, 0.05), idx.count > 4 {
            idx.removeAll { $0 == worst }
            if let r2 = ls(idx) { r = r2 }
        }
        let now = t.last!
        return (r.1, r.0+r.1*now, r.2)
    }

    // One frame: every tracked object ahead. Returns a judgement for each object with enough history.
    mutating func update(t: Double, objects: [ThreatObservation]) -> [Threat] {
        if let l = lastT, t < l { reset() } // time went backwards: a new run
        lastT = t
        let c = config
        var seen = Set<Int>()
        var out: [Threat] = []
        for o in objects where o.z > 0.3 && o.x.isFinite && o.z.isFinite {
            seen.insert(o.id)
            var h = history[o.id] ?? []
            h.append((t, o.x, o.z)); h.removeAll { t-$0.t > c.window }
            history[o.id] = h
            let span = h.last!.t-h.first!.t
            guard h.count >= c.minSamples, span >= c.minSpan,
                  let fx = Self.fit(h.map(\.t), h.map(\.x)), let fz = Self.fit(h.map(\.t), h.map(\.z)) else { continue }
            let vx = fx.slope, vz = fz.slope
            guard abs(vz) <= c.maxSpeed, abs(vx) <= c.maxLateralSpeed else { continue } // implausible: a tracking error
            let x = fx.value, z = fz.value
            let towardUs = vz <= -c.minClosing
            let towardCentre = x*vx < 0 && abs(vx) >= c.minLateral
            let ttc: Double? = towardUs ? max(0, z)/(-vz) : nil
            // Closest its near side comes to our centre line before we reach it (0 when its path crosses the line).
            let miss = ttc.map { tt -> Double in
                let xa = x+vx*tt
                return max(0, (x*xa <= 0 ? 0 : min(abs(x), abs(xa)))-o.halfWidth)
            }
            // Confidence: how full the window is, lowered when the fit is noisy (0.5 m RMS in z or 0.3 m in x halves it).
            let confidence = min(1, span/c.window)/(1+fz.rms/0.5+fx.rms/0.3)
            let courseNow = ttc.map { $0 <= c.horizon } == true && (miss ?? .infinity) <= c.egoHalfWidth+c.margin && confidence >= c.minConfidence
            if courseNow { onFrames[o.id, default: 0] += 1; offFrames[o.id] = 0 } else { offFrames[o.id, default: 0] += 1; onFrames[o.id] = 0 }
            if (onFrames[o.id] ?? 0) >= c.raiseFrames { raised.insert(o.id) }
            if (offFrames[o.id] ?? 0) >= c.clearFrames { raised.remove(o.id) }
            let course = raised.contains(o.id)
            var level: AlertSeverity?
            if course, let tt = ttc { level = tt <= c.dangerTTC ? .danger : tt <= c.warningTTC ? .warning : nil }
            out.append(Threat(id: o.id, x: x, z: z, vx: vx, vz: vz, ttc: ttc, miss: miss, towardUs: towardUs, towardCentre: towardCentre,
                              course: course, level: level, confidence: confidence, objectClass: o.objectClass, bearing: o.bearing,
                              halfWidth: o.halfWidth))
        }
        for id in history.keys where !seen.contains(id) { // gone: forget after the window
            if let last = history[id]?.last, t-last.t > c.window { history[id] = nil; onFrames[id] = nil; offFrames[id] = nil; raised.remove(id) }
        }
        return out
    }
}
