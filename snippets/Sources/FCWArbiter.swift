import Foundation

// Forward collision warning: which source decides, and when the learned model runs. Foundation only (tested with
// swiftc in ios/tests/arbiter, no Core ML).
//
// Source (2/12/2026, the owner: "no TTC rules or the < 2 m distance in the FCW warning decision")
//  - learned: the selected learned collision model (Core ML, LearnedCollisionModel.swift / the two-frame model). Its risk
//    (0..1) for the window ending at a moment goes into FcwEvent.risk; the alert engine grades it with the model's own
//    fcw_risk_warning / fcw_risk_danger. It is the ONLY source of a collision warning.
// Arbitration
//  - learned model ready, switched on and its last result fresh (window end no older than maxAge): one learned event.
//  - otherwise (switched off, loading, failed, no result yet, result too old): NO collision event at all. There is no
//    rule fallback: the collision warning is unavailable and the driving UI says "Cảnh báo chưa hoạt động"
//    (`available` / AlertPipeline.Output.fcwAvailable). The TTC estimator is an engineer readout only.
// Class and bearing of a learned event come from the detector's lead (the model only says "risk"); without a lead
// the engine's fallback wording applies (car, ahead).

struct LearnedFcwConfig: Equatable {
    var enabled = true
    // A window at every 8 fps sample (14/11/2026; was 0.25 s): the model's risk differs a lot between the two halves of
    // the sample grid on some clips (00132: 0.94 at 3.13 s, 0.30 at 3.50 s), and with one window per 0.25 s which half
    // the phone saw depended on busy skips. A busy model still skips the slot.
    var intervalS = 0.125
    var maxAgeS = 1.0        // a result whose window ended longer ago than this is too old to decide on
    static let frameStep = 0.125 // 8 fps, as training (fcw_student.FPS)
    static let windowFrames = 16 // 2 s
}

enum LearnedModelState: String { case off, loading, ready, failed }
enum FcwSource: String { case learned, unavailable } // unavailable: no collision warning this frame (no rule fallback)

struct LearnedRisk: Equatable {
    let risk: Double
    let windowEnd: Double   // logic time (PipelineClock) of the newest frame in the window
}

struct FcwDecision {
    let source: FcwSource
    let reason: String                      // learned | off | loading | failed | no_result | stale
    let events: [(event: FcwEvent, source: String)] // source: learned (the only one)
    let risk: Double?                       // the learned risk used (nil when unavailable)
    let riskAge: Double?
    var note: String { source == .learned ? "Cảnh báo va chạm: mô hình học" : "Cảnh báo va chạm: không dùng được (\(reason))" }
    var noteVi: String { source == .learned ? "FCW: mô hình học" : "Cảnh báo va chạm chưa hoạt động (mô hình học: \(reason))" }
}

enum FcwArbiter {
    // The learned model's state alone decides whether the collision warning works: ready and switched on. (A missing or
    // stale result for a frame does not flip the driver's readiness pill; it only means no event this frame.)
    static func available(config: LearnedFcwConfig, state: LearnedModelState) -> Bool { config.enabled && state == .ready }
    // Warm-up: the driving UI says "Đang khởi động" (not "Cảnh báo chưa hoạt động") while the warning is only TRANSIENTLY
    // unable to fire: the model is still loading, or it is ready but has no fresh result yet (its first ~2 s window after a
    // drive / clip starts, or a stale result). A failed or switched-off model, or a held start gate, is NOT warming: the
    // pill keeps saying "Cảnh báo chưa hoạt động" because the warning cannot fire.
    static func warming(config: LearnedFcwConfig, state: LearnedModelState, reason: String) -> Bool {
        guard config.enabled else { return false }
        if state == .loading { return true }
        return available(config: config, state: state) && (reason == "no_result" || reason == "stale")
    }
    // Why the collision warning can or cannot fire right now (perf.log `GAPCAT_FCW avail=<0|1> why=<...>`, every 5 s while driving).
    // gate: the start gate holds (nothing runs until the car is on the road); loading: model loading or first window filling;
    // failed: the model failed to load / its self-check failed; disabled: switched off (driver or --learned-off); ok: can fire.
    static func why(config: LearnedFcwConfig, state: LearnedModelState, reason: String, gateHolding: Bool) -> String {
        if gateHolding { return "gate" }
        if !config.enabled || state == .off { return "disabled" }
        if state == .failed { return "failed" }
        if warming(config: config, state: state, reason: reason) { return "loading" }
        return "ok"
    }
    // A selected model that failed (not found, wrong input, self-check) is replaced by R3, the default, so the warning still
    // works; nil when there is nothing better to fall back to (R3 itself failed, or the model is not failed).
    static func fallback(selected: CollisionModelKind, state: LearnedModelState) -> CollisionModelKind? {
        state == .failed && selected != CollisionModelKind.defaultKind ? CollisionModelKind.defaultKind : nil
    }

    static func decide(now: Double, config: LearnedFcwConfig, state: LearnedModelState, latest: LearnedRisk?,
                       lead: (objectClass: String, bearing: String)?) -> FcwDecision {
        let reason: String
        if !config.enabled { reason = "off" }
        else if state != .ready { reason = state == .failed ? "failed" : state == .off ? "off" : "loading" }
        else if let l = latest, l.risk.isFinite {
            reason = now-l.windowEnd > config.maxAgeS || l.windowEnd > now+0.5 ? "stale" : "learned"
        } else { reason = "no_result" }
        guard reason == "learned", let l = latest else {
            return FcwDecision(source: .unavailable, reason: reason, events: [], risk: nil, riskAge: latest.map { now-$0.windowEnd })
        }
        let events: [(event: FcwEvent, source: String)] = [
            (FcwEvent(t: now, confidence: 1.0, risk: min(1, max(0, l.risk)), ttc: nil,
                      objectClass: lead?.objectClass ?? "car", bearing: lead?.bearing ?? "ahead"), "learned")]
        return FcwDecision(source: .learned, reason: reason, events: events, risk: l.risk, riskAge: now-l.windowEnd)
    }

    // The engine's grading of one FCW event (same rule as AlertPrioritiser.fcwSeverity), to say which source produced
    // a callout.
    static func severity(_ e: FcwEvent, _ c: AlertConfig) -> AlertSeverity? {
        var sev: AlertSeverity?
        if let ttc = e.ttc, ttc.isFinite, ttc > 0 { if ttc <= c.fcwTTCDanger { sev = .danger } else if ttc < c.fcwTTCWarning { sev = .warning } }
        if let r = e.risk, r.isFinite {
            let s: AlertSeverity? = r >= c.fcwRiskDanger ? .danger : r >= c.fcwRiskWarning ? .warning : nil
            if let s, sev == nil || s > sev! { sev = s }
        }
        return sev
    }
}

// Which frames go into the model's 8 fps buffer and when a window is run. Times are logic time (the camera clock live,
// PTS in replay), so the sampling is the same whatever the camera's or the file's real frame rate.
struct LearnedWindowScheduler {
    var config = LearnedFcwConfig()
    var windowFrames = LearnedFcwConfig.windowFrames // frames the model needs (8 or 16)
    private(set) var nextSlot: Double?
    private(set) var lastFrameT: Double?
    private(set) var lastRunT: Double?
    var prefill = false                // live/replay/library: run before the buffer is full (the app pads the window at the front)
    private(set) var buffered = 0          // frames in the 8 fps buffer (capped at windowFrames)
    private(set) var runs = 0, skipped = 0
    enum Run: Equatable { case run, skipBusy, notDue }

    init(config: LearnedFcwConfig = LearnedFcwConfig(), windowFrames: Int = LearnedFcwConfig.windowFrames) { self.config = config; self.windowFrames = windowFrames }

    // One camera frame at time t: true if it is the 8 fps sample for the current slot. A frame is taken when it is the
    // nearest one to the slot (no more than half a frame interval early). A gap of more than 2 slots restarts the
    // buffer (frames before the gap are not 0.125 s apart from what follows).
    mutating func offer(t: Double) -> Bool {
        let dt = lastFrameT.map { max(0.001, t-$0) } ?? 0.0
        defer { lastFrameT = t }
        if let last = lastFrameT, t <= last { return false } // time must move forward
        let step = LearnedFcwConfig.frameStep
        guard let slot = nextSlot else { nextSlot = t+step; buffered = 1; return true }
        if t-slot > 2*step { nextSlot = t+step; buffered = 1; lastRunT = nil; return true }
        guard t >= slot-min(dt, step)/2 else { return false }
        var n = slot+step
        while n <= t-step/2 { n += step }
        nextSlot = n
        buffered = min(windowFrames, buffered+1)
        return true
    }

    // After a frame was taken: run the model on the window ending at t? `busy`: a prediction is still running.
    mutating func due(t: Double, busy: Bool) -> Run {
        guard buffered >= (prefill ? 1 : windowFrames) else { return .notDue }
        if let last = lastRunT, t-last < config.intervalS-LearnedFcwConfig.frameStep/2 { return .notDue }
        if busy { skipped += 1; return .skipBusy } // this slot is lost; the next 8 fps slot tries again
        runs += 1; lastRunT = t
        return .run
    }

    mutating func reset() { nextSlot = nil; lastFrameT = nil; lastRunT = nil; buffered = 0 }
}
