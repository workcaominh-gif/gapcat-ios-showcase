import Foundation

// Turns what the app already measures into alert-engine events. Foundation only (tested in ios/tests/callouts).
//  - FCW from the lead: the existing time-to-collision rule (TTCEstimator on the chosen car's box growth) with its
//    class and bearing, so the callout says who and where ("Xe máy, bên phải, giảm tốc.").
//  - FCW from crossings: a pedestrian or two-wheeler track (world tracker, Minimal layer) moving sideways into our
//    path whose arrival in our corridor comes no later than it reaches our bumper. A simple kinematic heuristic,
//    not validated on collision footage.
//  - The learned collision model (VideoMAE student, Core ML, LearnedCollisionModel.swift) is the FCW source when it
//    is ready; FcwArbiter (FCWArbiter.swift) decides between it and the two rules above, which are the fallback.
//  - LDW frame from LaneModel's centre fit; following gap; sign events come from LimitTracker.

struct TrackSnapshot {
    let kind: Int          // BDD100K class: 0 person, 1 rider, 2 car, 3 truck, 4 bus, 5 train, 6 motorbike, 7 bicycle
    let x: Double, z: Double         // metres, x to the right, z ahead
    let vx: Double, vz: Double       // relative to us, m/s
    let halfWidth: Double
    let confidence: Double
    let chosen: Bool
    let settled: Bool                // matched often enough for its velocity to mean something
}

enum AlertSources {
    static func objectClass(_ classID: Int) -> String {
        switch classID { case 0: "pedestrian"; case 1, 6, 7: "motorbike"; case 3: "truck"; case 4: "bus"; default: "car" }
    }
    // Box centre across the picture, 0 (left) … 1 (right), with the app's existing thresholds (WarningPhrase.side).
    static func bearing(x01: Double?) -> String { guard let x = x01 else { return "ahead" }; return x < 0.4 ? "left" : x > 0.6 ? "right" : "ahead" }

    static func lead(t: Double, classID: Int, x01: Double, ttc: Double?, confidence: Double) -> FcwEvent? {
        guard let ttc, ttc.isFinite, ttc > 0 else { return nil }
        return FcwEvent(t: t, confidence: confidence, risk: nil, ttc: ttc, objectClass: objectClass(classID), bearing: bearing(x01: x01))
    }

    static let corridorHalfWidth = 1.0, minLateralSpeed = 0.5, minClosing = 0.5, maxRange = 30.0

    // Pedestrians and two-wheelers cutting into our path. The event's TTC is the time it reaches our bumper.
    static func crossings(t: Double, tracks: [TrackSnapshot], warnTTC: Double) -> [FcwEvent] {
        var out: [FcwEvent] = []
        for v in tracks where [0, 1, 6, 7].contains(v.kind) && !v.chosen && v.settled && v.z > 1 && v.z < maxRange {
            let gap = abs(v.x)-corridorHalfWidth-v.halfWidth
            guard gap > 0 else { continue }                       // already in our path: the lead's rule covers it
            let lateral = v.x > 0 ? -v.vx : v.vx                   // speed toward our centreline
            let closing = -v.vz
            guard lateral >= minLateralSpeed, closing >= minClosing else { continue }
            let tIn = gap/lateral, tReach = v.z/closing
            guard tIn <= tReach+0.5, tReach < warnTTC else { continue }
            out.append(FcwEvent(t: t, confidence: v.confidence, risk: nil, ttc: tReach, objectClass: v.kind == 0 ? "pedestrian" : "motorbike",
                                bearing: v.x < 0 ? "left" : "right"))
        }
        return out
    }

    // LaneModel slot votes: > 0 dashed, < 0 solid, 0 unknown.
    static func dashed(_ votes: Double?) -> Bool? { guard let v = votes, v != 0 else { return nil }; return v > 0 }

    static func laneFrame(t: Double, valid: Bool, c0: Double, width: Double, leftScore: Double, rightScore: Double,
                          leftSeen: Double, rightSeen: Double, leftVotes: Double?, rightVotes: Double?, hold: Double = 1.0) -> LaneFrame {
        guard valid else { return LaneFrame(t: t, leftM: nil, rightM: nil, confidence: 0) }
        return LaneFrame.fromCentreFit(t: t, c0: c0, width: width, confidence: min(1, max(0, min(leftScore, rightScore))),
                                       leftMarked: t-leftSeen <= hold, rightMarked: t-rightSeen <= hold,
                                       leftDashed: dashed(leftVotes), rightDashed: dashed(rightVotes))
    }
}
