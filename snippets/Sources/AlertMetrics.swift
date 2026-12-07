import Foundation

// Session counters for the engineer's metrics screen and the replay summary. Foundation only.
// Latencies keep every sample of the session (a few bytes each) so p50/p95 are exact, not estimated.
struct LatencyStats {
    private(set) var samples: [Double] = []
    mutating func add(_ ms: Double) { if ms.isFinite && ms >= 0 { samples.append(ms) } }
    var count: Int { samples.count }
    // Nearest-rank percentile (p in 0...100); nil without samples.
    func percentile(_ p: Double) -> Double? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let rank = Int((p/100*Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count)-1]
    }
    var json: [String: Any] {
        ["count": count, "p50": percentile(50).map { ($0*100).rounded()/100 } ?? NSNull(), "p95": percentile(95).map { ($0*100).rounded()/100 } ?? NSNull()]
    }
}

struct AlertMetrics {
    var stages: [String: LatencyStats] = [:]   // detection, lane, signs, alerts, total
    var alertsRaised = 0                       // alerts that passed the gates (per frame, per kind)
    var calloutsAllowed = 0                    // callouts the interlock allowed (to be spoken and shown)
    var calloutsSpoken = 0                     // reached the speaker (Piper file or fallback voice)
    var spokenFallback = 0                     // spoken with the system voice because a recording was missing
    var suppressed: [String: Int] = [:]        // reason -> count (prioritiser)
    var interlockDenials: [String: Int] = [:]  // reason -> count, degraded reasons included
    var degradedFrames = 0
    var degradedSeconds = 0.0
    var frameErrors = 0                        // model errors and other per-frame failures (pipeline kept running)
    var staleFrames = 0
    var ldwOnsets = 0, signConfirmations = 0, signReads = 0, signBoxes = 0
    var fcwFrames: [String: Int] = [:]         // frames per FCW source (learned | rule)
    var fcwEvents: [String: Int] = [:]         // graded FCW events per source (learned | rule | rule_ttc_danger)
    var fcwCallouts: [String: Int] = [:]       // collision callouts per producing source
    var gateBlocked: [String: Int] = [:]
    var fcwCalloutsByClause: [String: Int] = [:] // collision callouts the learned model produced, by the gate clause that opened       // learned FCW frames at alert level held back by the acceleration gate, by reason

    mutating func time(_ stage: String, _ ms: Double) { stages[stage, default: LatencyStats()].add(ms) }

    mutating func record(_ out: EngineOutput, frameSeconds: Double) {
        if let step = out.step {
            alertsRaised += step.alerts.count
            for s in step.suppressed { suppressed[s.reason.rawValue, default: 0] += 1 }
        }
        if out.status == .degraded { degradedFrames += 1; degradedSeconds += max(0, frameSeconds) }
        if let v = out.verdict, !v.allowed { interlockDenials[v.reason.rawValue, default: 0] += 1 }
        if out.callout != nil { calloutsAllowed += 1 }
    }

    var json: [String: Any] {
        ["stagesMs": stages.mapValues(\.json), "alertsRaised": alertsRaised, "calloutsAllowed": calloutsAllowed, "calloutsSpoken": calloutsSpoken,
         "spokenFallback": spokenFallback, "suppressed": suppressed, "interlockDenials": interlockDenials, "degradedFrames": degradedFrames,
         "degradedSeconds": (degradedSeconds*100).rounded()/100, "frameErrors": frameErrors, "staleFrames": staleFrames,
         "ldwOnsets": ldwOnsets, "signConfirmations": signConfirmations, "signReads": signReads, "signBoxes": signBoxes,
         "fcwFramesBySource": fcwFrames, "fcwEventsBySource": fcwEvents, "fcwCalloutsBySource": fcwCallouts,
         "learnedGate": ["blockedFrames": gateBlocked, "calloutsByClause": fcwCalloutsByClause]]
    }
}
