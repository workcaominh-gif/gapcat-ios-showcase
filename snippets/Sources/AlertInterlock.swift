import Foundation

// Deterministic safety check applied to every callout before it is spoken or shown (port of edge/alerts/interlock.py),
// and the alert engine (edge/alerts/engine.py): health gate -> prioritiser -> composer -> interlock. Foundation only.
// 1. Advisory only: a known alert kind, a severity and a short text that neither is nor names a control command nor
//    claims the car acts by itself. The allowed "phanh" is the imperative to the driver in "Va chạm ..., phanh" and the
//    nothing else ("Phanh mạnh hơn." was removed with the band policy, 14/11/2026, and is refused again).
// 2. Operating-context lock: stale frames, frame gaps, a model error or low confidence make the pipeline DEGRADED:
//    nothing is spoken, and the state is reported (never silently skipped).

enum PipelineStatus: String { case ok, degraded }

enum InterlockReason: String, CaseIterable {
    case ok
    case degradedModelError = "degraded_model_error", degradedStaleFrame = "degraded_stale_frame"
    case degradedFrameGap = "degraded_frame_gap", degradedLowConfidence = "degraded_low_confidence"
    case badType = "bad_type", unknownField = "unknown_field", actuatorField = "actuator_field", unknownKind = "unknown_kind"
    case badSeverity = "bad_severity", emptyText = "empty_text", tooLong = "too_long", hasDigits = "has_digits"
    case selfActionClaim = "self_action_claim", controlCommand = "control_command", notAKnownTemplate = "not_a_known_template"
}

struct PipelineHealth: Equatable {
    var frameAge = 0.0       // now minus the newest frame's timestamp
    var frameGap = 0.0       // time between this frame and the previous one
    var modelError: String? = nil
    var confidence = 1.0
}

struct InterlockVerdict: Equatable {
    let allowed: Bool
    let reason: InterlockReason
    var status: PipelineStatus = .ok
    var detail = ""
}

struct AlertInterlock {
    var config: AlertConfig
    private(set) var denials: [String: Int] = [:]
    private(set) var checked = 0, allowed = 0
    var degradedFrames = 0

    init(config: AlertConfig = AlertConfig()) { self.config = config }

    static let allowedFields: Set<String> = ["kind", "severity", "text", "t", "template_id", "covers", "folded"]
    private static let actuatorStems = ["steer", "brak", "throttl", "accel", "torque", "pedal", "actuat", "cmd", "command", "ctrl", "control",
                                        "overrid", "engag", "setpoint", "decel", "wheel", "aeb", "lka", "servo", "motor", "pwm", "gas", "inject"]
    private static let actuatorTokens: Set<String> = ["can", "acc", "esc", "abs"]
    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let selfAction = re(
        #"\b(?:xe|he thong|adas|phan mem|may tinh|thiet bi|tro ly|cam bien|toi|chung toi)\s+(?:se|dang|da|tu|can thiep|kich hoat)\b"#
        + #"|\btu\s+(?:dong|phanh|lai|dung|giam|tang|ham|dieu|danh|be|can)\b"#
        + #"|\b(?:se|dang|da)\s+(?:tu\s+)?(?:phanh|ham|danh lai|be lai|lai xe|dung xe|dung lai|giam toc|tang toc|can thiep"#
        + #"|kich hoat|dieu khien|kiem soat|tiep quan)\b"#
        + #"|\btiep quan\b|\bnhan quyen\b"#
        + #"|\b(?:will|going to|is going to|has|have)\s+(?:brake|steer|stop|slow|take|apply|intervene|engage|accelerate)\b"#
        + #"|\b(?:automatic|automatically|autonomous|autopilot|auto)\b|\btaking control\b|\btake control\b|\bi will\b|\bwe will\b"#)
    private static let controlCommand = re(
        #"\b(?:steer|steering|brake|braking|throttle|accelerat\w*|actuat\w*|torque|pedal|override|engage|apply|intervene)\b"#
        + #"|\b(?:danh lai|be lai|dieu khien|kich hoat|can thiep|vo lang|chan ga|tang ga|nha ga|da ga|ep ga|ga)\b"#
        + #"|\bphanh\b|\bham\b"#)
    // The allowed "phanh": "Va chạm …, phanh" only.
    private static let advisoryBrake = re(#"\bva cham (?:phia truoc|ben trai|ben phai) phanh\b"#)
    private static let nonAlnum = re(#"[^a-z0-9]+"#)

    // Lower-case ASCII skeleton: no diacritics, no zero-width or control characters, no punctuation.
    static func foldText(_ text: String) -> String {
        var s = text.precomposedStringWithCompatibilityMapping
        s = String(String.UnicodeScalarView(s.unicodeScalars.filter { u in
            let c = u.properties.generalCategory
            return ![.format, .control, .surrogate, .privateUse].contains(c) || u == " " || u == "\t"
        }))
        s = s.lowercased().replacingOccurrences(of: "đ", with: "d")
        s = String(String.UnicodeScalarView(s.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark }))
        s = nonAlnum.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func keyIsActuator(_ key: String) -> Bool {
        let spaced = re("([a-z])([A-Z])").stringByReplacingMatches(in: key, range: NSRange(key.startIndex..., in: key), withTemplate: "$1_$2")
        let tokens = spaced.lowercased().split(whereSeparator: { !($0.isASCII && $0.isLetter) }).map(String.init)
        return tokens.contains { actuatorTokens.contains($0) || actuatorStems.contains(where: $0.hasPrefix) }
    }

    static func scanKeys(_ value: Any) -> String? {
        if let d = value as? [String: Any] {
            for k in d.keys.sorted() { if keyIsActuator(k) { return k }; if let hit = scanKeys(d[k]!) { return hit } }
        } else if let a = value as? [Any] {
            for v in a { if let hit = scanKeys(v) { return hit } }
        }
        return nil
    }

    private static func first(_ r: NSRegularExpression, _ s: String) -> String? {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).flatMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    func checkHealth(_ h: PipelineHealth?) -> InterlockVerdict {
        guard let h else { return InterlockVerdict(allowed: true, reason: .ok) }
        let c = config
        if let e = h.modelError, !e.isEmpty { return InterlockVerdict(allowed: false, reason: .degradedModelError, status: .degraded, detail: e) }
        if h.frameAge > c.staleFrame { return InterlockVerdict(allowed: false, reason: .degradedStaleFrame, status: .degraded, detail: String(format: "%.2fs old", h.frameAge)) }
        if h.frameGap > c.maxFrameGap { return InterlockVerdict(allowed: false, reason: .degradedFrameGap, status: .degraded, detail: String(format: "%.2fs gap", h.frameGap)) }
        if h.confidence < c.minPipelineConfidence { return InterlockVerdict(allowed: false, reason: .degradedLowConfidence, status: .degraded, detail: String(format: "%.2f", h.confidence)) }
        return InterlockVerdict(allowed: true, reason: .ok)
    }

    mutating func check(_ callout: Callout, health: PipelineHealth? = nil) -> InterlockVerdict {
        check(fields: ["kind": callout.kind.rawValue, "severity": callout.severity.rawValue, "text": callout.text], health: health)
    }

    // Any output as a field map (what a learned callout model would hand over).
    mutating func check(fields: [String: Any], health: PipelineHealth? = nil) -> InterlockVerdict {
        checked += 1
        let v = judge(fields, health)
        if v.allowed { allowed += 1 } else {
            denials[v.reason.rawValue, default: 0] += 1
            if v.status == .degraded { degradedFrames += 1 }
        }
        return v
    }

    mutating func countDegraded(_ v: InterlockVerdict) { degradedFrames += 1; denials[v.reason.rawValue, default: 0] += 1 }

    private func judge(_ fields: [String: Any], _ health: PipelineHealth?) -> InterlockVerdict {
        let h = checkHealth(health)
        if !h.allowed { return h }
        func deny(_ r: InterlockReason, _ d: String = "") -> InterlockVerdict { InterlockVerdict(allowed: false, reason: r, detail: d) }
        if let hit = Self.scanKeys(fields) { return deny(.actuatorField, hit) }
        let extra = Set(fields.keys).subtracting(Self.allowedFields).sorted()
        if !extra.isEmpty { return deny(.unknownField, extra.joined(separator: ",")) }
        guard let kind = fields["kind"] as? String, AlertKind(rawValue: kind) != nil else { return deny(.unknownKind, "\(fields["kind"] ?? "nil")") }
        guard let sevN = fields["severity"] as? NSNumber, CFGetTypeID(sevN) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(sevN), AlertSeverity(rawValue: sevN.intValue) != nil else { return deny(.badSeverity) }
        guard let text = fields["text"] as? String else { return deny(.badType, "text") }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return deny(.emptyText) }
        let words = text.split(whereSeparator: { $0.isWhitespace }).count
        if text.unicodeScalars.count > config.maxTextChars || words > config.maxTextWords { return deny(.tooLong, "\(text.unicodeScalars.count) chars") }
        if text.unicodeScalars.contains(where: { $0.properties.generalCategory == .decimalNumber }) { return deny(.hasDigits) }
        let folded = Self.foldText(text)
        if let m = Self.first(Self.selfAction, folded) { return deny(.selfActionClaim, m) }
        let scanned = Self.advisoryBrake.stringByReplacingMatches(in: folded, range: NSRange(folded.startIndex..., in: folded), withTemplate: " ")
        if let m = Self.first(Self.controlCommand, scanned) { return deny(.controlCommand, m) }
        if config.strictTemplates && !AlertTemplates.isKnownSentence(text) { return deny(.notAKnownTemplate) }
        return InterlockVerdict(allowed: true, reason: .ok)
    }
}

struct EngineOutput {
    let t: Double
    let status: PipelineStatus
    let verdict: InterlockVerdict?   // the interlock's decision on the callout, or the degraded reason
    let callout: Callout?            // set only if the interlock allowed it
    let step: StepResult?            // nil while degraded
    var rejected: Callout? = nil
    var statusChanged = false
}

// Health gate -> prioritiser -> composer -> interlock, for one stream of frames.
struct AlertEngine {
    private(set) var config: AlertConfig
    var prioritiser: AlertPrioritiser
    var interlock: AlertInterlock
    private var lastT: Double?
    private(set) var status = PipelineStatus.ok

    init(config: AlertConfig = AlertConfig()) {
        let c = (try? config.validated()) ?? AlertConfig()
        self.config = c; prioritiser = AlertPrioritiser(config: c); interlock = AlertInterlock(config: c)
    }

    mutating func process(t: Double, events: [AlertEvent], health: PipelineHealth? = nil, speedKmh: Double? = nil) -> EngineOutput {
        let h = health ?? PipelineHealth(frameGap: lastT.map { t-$0 } ?? 0)
        lastT = t
        let hv = interlock.checkHealth(h)
        let changed = hv.status != status
        status = hv.status
        if !hv.allowed {
            prioritiser.resetTracks()
            interlock.countDegraded(hv)
            return EngineOutput(t: t, status: .degraded, verdict: hv, callout: nil, step: nil, statusChanged: changed)
        }
        guard let step = prioritiser.step(t: t, events: events, speedKmh: speedKmh) else {
            return EngineOutput(t: t, status: .ok, verdict: nil, callout: nil, step: nil, statusChanged: changed)
        }
        guard let callout = step.callout else { return EngineOutput(t: t, status: .ok, verdict: nil, callout: nil, step: step, statusChanged: changed) }
        let v = interlock.check(callout, health: h)
        if v.allowed { return EngineOutput(t: t, status: .ok, verdict: v, callout: callout, step: step, statusChanged: changed) }
        return EngineOutput(t: t, status: v.status, verdict: v, callout: nil, step: step, rejected: callout, statusChanged: changed)
    }
}
