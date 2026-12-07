import Foundation

// The alert core's vocabulary, thresholds and Vietnamese template composer: a line-by-line port of the Python
// reference in edge/alerts (events.py, config.py, templates.py). Foundation only, so it compiles with swiftc in
// ios/tests/alerts. Nothing here can act on the vehicle: the output is a sentence to speak and show.
// Behaviour parity with Python is checked against vectors generated from the reference (ios/tests/alerts/).

enum AlertSeverity: Int, Comparable, CaseIterable {
    case advisory = 1, warning = 2, danger = 3
    static func < (a: AlertSeverity, b: AlertSeverity) -> Bool { a.rawValue < b.rawValue }
    var name: String { switch self { case .advisory: "advisory"; case .warning: "warning"; case .danger: "danger" } }
}

// The only alert kinds that exist, in fixed priority order (collision > lane departure > over limit > sign).
enum AlertKind: String, CaseIterable {
    case collision, laneDeparture = "lane_departure", overLimit = "over_limit", signInfo = "sign_info"
    var rank: Int { Self.allCases.firstIndex(of: self)! }
}

enum AlertVocabulary {
    static let objectClasses = ["car", "motorbike", "pedestrian", "truck", "bus"]
    static let bearings = ["left", "ahead", "right"]
    static let sides = ["left", "right"]
}

struct FcwEvent { var t: Double; var confidence: Double; var risk: Double? = nil; var ttc: Double? = nil; var objectClass = "car"; var bearing = "ahead" }
struct LdwEvent { var t: Double; var confidence: Double; var side: String; var offset: Double; var indicatorOn = false; var indicatorUnknown = false }
struct SpeedSignEvent { var t: Double; var confidence: Double; var limitKmh: Int; var speedKmh: Double? = nil }

enum AlertEvent {
    case fcw(FcwEvent), ldw(LdwEvent), sign(SpeedSignEvent)
    var t: Double { switch self { case .fcw(let e): e.t; case .ldw(let e): e.t; case .sign(let e): e.t } }
    // The speed an event carries (SpeedSignEvent), used when the frame has no speed.
    var speedKmh: Double? { switch self { case .sign(let e): e.speedKmh; default: nil } }
}

// MARK: - Thresholds (edge/alerts/config.py)

struct AlertConfigError: Error, CustomStringConvertible { let description: String }

struct AlertConfig: Equatable {
    var enabled: [String: Bool] = Dictionary(uniqueKeysWithValues: AlertKind.allCases.map { ($0.rawValue, true) })
    var minEventConfidence = 0.4
    var persist: [String: Double] = ["collision": 0.3, "lane_departure": 0.5, "over_limit": 2.0, "sign_info": 0.5]
    var dropoutTolerance = 0.3
    var cooldown: [String: Double] = ["collision": 3.0, "lane_departure": 5.0, "over_limit": 20.0, "sign_info": 5.0]
    var cooldownBypassOnEscalation = true
    var repeatSameSeverityAfter: Double? = nil
    var maxCalloutsPerMinute = 6
    var capExemptDanger = true
    var mergeMaxWords = 8
    var standstillKmh = 3.0
    var fcwMinSpeedKmh = 10.0 // build 910 behaviour restored (owner 5/12/2026): collision WARNING held below this speed and at standstill; danger always passes
    var ldwMinSpeedKmh = 30.0
    var fcwTTCWarning = 2.5
    var fcwTTCDanger = 1.2
    var fcwRiskWarning = 0.5
    var fcwRiskDanger = 0.8
    var ldwOffsetWarning = 0.4
    var ldwUnknownIndicatorExtra = 0.2
    var overspeedMarginKmh = 5.0
    var overspeedDangerKmh = 20.0
    var maxTextChars = 80
    var maxTextWords = 12
    var strictTemplates = true
    var staleFrame = 0.5
    var maxFrameGap = 0.5
    var minPipelineConfidence = 0.3

    static let kindNames = AlertKind.allCases.map(\.rawValue)

    func isEnabled(_ k: AlertKind) -> Bool { enabled[k.rawValue] ?? true }
    func persistS(_ k: AlertKind) -> Double { persist[k.rawValue] ?? 0 }
    func cooldownS(_ k: AlertKind) -> Double { cooldown[k.rawValue] ?? 0 }

    @discardableResult func validated() throws -> AlertConfig {
        func fail(_ s: String) -> AlertConfigError { AlertConfigError(description: s) }
        for (name, keys) in [("enabled", Set(enabled.keys)), ("persist_s", Set(persist.keys)), ("cooldown_s", Set(cooldown.keys))] where keys != Set(Self.kindNames) {
            throw fail("\(name) must have exactly the keys \(Self.kindNames)")
        }
        for (name, table) in [("persist_s", persist), ("cooldown_s", cooldown)] where table.values.contains(where: { !$0.isFinite || $0 < 0 }) {
            throw fail("\(name) values must be numbers >= 0")
        }
        for (name, v) in [("min_event_confidence", minEventConfidence), ("fcw_risk_warning", fcwRiskWarning), ("fcw_risk_danger", fcwRiskDanger),
                          ("min_pipeline_confidence", minPipelineConfidence)] where !(v.isFinite && 0...1 ~= v) {
            throw fail("\(name) must be between 0 and 1")
        }
        if fcwRiskDanger < fcwRiskWarning { throw fail("fcw_risk_danger must be >= fcw_risk_warning") }
        if fcwTTCDanger > fcwTTCWarning { throw fail("fcw_ttc_danger_s must be <= fcw_ttc_warning_s") }
        if !(1.0...5.0 ~= fcwTTCWarning) { throw fail("fcw_ttc_warning_s must be within 1.0..5.0 (the app's slider range)") }
        let positive: [(String, Double)] = [("dropout_tolerance_s", dropoutTolerance), ("standstill_kmh", standstillKmh), ("ldw_min_speed_kmh", ldwMinSpeedKmh),
            ("ldw_offset_warning_m", ldwOffsetWarning), ("ldw_unknown_indicator_extra_m", ldwUnknownIndicatorExtra),
            ("overspeed_margin_kmh", overspeedMarginKmh), ("overspeed_danger_kmh", overspeedDangerKmh),
            ("stale_frame_s", staleFrame), ("max_frame_gap_s", maxFrameGap), ("fcw_ttc_danger_s", fcwTTCDanger)]
        for (name, v) in positive where !(v.isFinite && v >= 0) { throw fail("\(name) must be a number >= 0") }
        for (name, v) in [("max_callouts_per_minute", maxCalloutsPerMinute), ("merge_max_words", mergeMaxWords), ("max_text_chars", maxTextChars), ("max_text_words", maxTextWords)] where v < 1 {
            throw fail("\(name) must be an integer >= 1")
        }
        if let r = repeatSameSeverityAfter, !(r.isFinite && r > 0) { throw fail("repeat_same_severity_after_s must be null or > 0") }
        return self
    }

    // The JSON form, with the Python field names (edge/alerts/config.py), so a file works on both.
    var json: [String: Any] {
        ["enabled": enabled, "min_event_confidence": minEventConfidence, "persist_s": persist, "dropout_tolerance_s": dropoutTolerance,
         "cooldown_s": cooldown, "cooldown_bypass_on_escalation": cooldownBypassOnEscalation,
         "repeat_same_severity_after_s": repeatSameSeverityAfter.map { $0 as Any } ?? NSNull(),
         "max_callouts_per_minute": maxCalloutsPerMinute, "cap_exempt_danger": capExemptDanger, "merge_max_words": mergeMaxWords,
         "standstill_kmh": standstillKmh, "ldw_min_speed_kmh": ldwMinSpeedKmh, "fcw_ttc_warning_s": fcwTTCWarning, "fcw_ttc_danger_s": fcwTTCDanger,
         "fcw_risk_warning": fcwRiskWarning, "fcw_risk_danger": fcwRiskDanger,
         "ldw_offset_warning_m": ldwOffsetWarning, "ldw_unknown_indicator_extra_m": ldwUnknownIndicatorExtra,
         "overspeed_margin_kmh": overspeedMarginKmh, "overspeed_danger_kmh": overspeedDangerKmh,
         "max_text_chars": maxTextChars, "max_text_words": maxTextWords, "strict_templates": strictTemplates,
         "stale_frame_s": staleFrame, "max_frame_gap_s": maxFrameGap, "min_pipeline_confidence": minPipelineConfidence]
    }

    // Any subset of the keys; per-kind tables may be partial. Unknown keys and bad values are rejected, never ignored.
    static func from(json: [String: Any]) throws -> AlertConfig {
        var c = AlertConfig()
        let known = Set(c.json.keys)
        let unknown = Set(json.keys).subtracting(known).sorted()
        if !unknown.isEmpty { throw AlertConfigError(description: "unknown config keys: \(unknown)") }
        func num(_ k: String) throws -> Double {
            guard let n = json[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { throw AlertConfigError(description: "\(k) must be a number") }
            return n.doubleValue
        }
        func int(_ k: String) throws -> Int {
            let v = try num(k); guard v == v.rounded(), abs(v) < 1e9 else { throw AlertConfigError(description: "\(k) must be an integer") }; return Int(v)
        }
        func bool(_ k: String) throws -> Bool {
            guard let n = json[k] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw AlertConfigError(description: "\(k) must be true/false") }
            return n.boolValue
        }
        func table<T>(_ k: String, _ current: [String: T], _ cast: (Any) -> T?) throws -> [String: T] {
            guard var d = json[k] as? [String: Any] else { throw AlertConfigError(description: "\(k) must be an object") }
            d["too_close"] = nil // the "Quá gần" kind was removed 5/12/2026: a saved file still has its row; dropped
            let bad = Set(d.keys).subtracting(kindNames).sorted()
            if !bad.isEmpty { throw AlertConfigError(description: "\(k) has unknown alert kinds: \(bad)") }
            var out = current
            for (key, v) in d { guard let x = cast(v) else { throw AlertConfigError(description: "\(k).\(key) has a bad value") }; out[key] = x }
            return out
        }
        for k in json.keys {
            switch k {
            case "enabled": c.enabled = try table(k, c.enabled) { ($0 as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil } }
            case "persist_s": c.persist = try table(k, c.persist) { ($0 as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue } }
            case "cooldown_s": c.cooldown = try table(k, c.cooldown) { ($0 as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue } }
            case "min_event_confidence": c.minEventConfidence = try num(k)
            case "dropout_tolerance_s": c.dropoutTolerance = try num(k)
            case "cooldown_bypass_on_escalation": c.cooldownBypassOnEscalation = try bool(k)
            case "repeat_same_severity_after_s": c.repeatSameSeverityAfter = json[k] is NSNull ? nil : try num(k)
            case "max_callouts_per_minute": c.maxCalloutsPerMinute = try int(k)
            case "cap_exempt_danger": c.capExemptDanger = try bool(k)
            case "merge_max_words": c.mergeMaxWords = try int(k)
            case "standstill_kmh": c.standstillKmh = try num(k)
            case "ldw_min_speed_kmh": c.ldwMinSpeedKmh = try num(k)
            case "fcw_ttc_warning_s": c.fcwTTCWarning = try num(k)
            case "fcw_ttc_danger_s": c.fcwTTCDanger = try num(k)
            case "fcw_risk_warning": c.fcwRiskWarning = try num(k)
            case "fcw_risk_danger": c.fcwRiskDanger = try num(k)
            case "fcw_min_speed_kmh", "close_gap_m", "gap_danger_ratio": break // removed 5/12/2026: old saved files still carry them; ignored
            case "ldw_offset_warning_m": c.ldwOffsetWarning = try num(k)
            case "ldw_unknown_indicator_extra_m": c.ldwUnknownIndicatorExtra = try num(k)
            case "overspeed_margin_kmh": c.overspeedMarginKmh = try num(k)
            case "overspeed_danger_kmh": c.overspeedDangerKmh = try num(k)
            case "max_text_chars": c.maxTextChars = try int(k)
            case "max_text_words": c.maxTextWords = try int(k)
            case "strict_templates": c.strictTemplates = try bool(k)
            case "stale_frame_s": c.staleFrame = try num(k)
            case "max_frame_gap_s": c.maxFrameGap = try num(k)
            case "min_pipeline_confidence": c.minPipelineConfidence = try num(k)
            default: break
            }
        }
        return try c.validated()
    }
}

// MARK: - Templates (edge/alerts/templates.py)

struct Alert {
    let kind: AlertKind
    let severity: AlertSeverity
    let t: Double
    var subject = ""            // LDW side, sign limit: a change of subject is a new episode ("" = none).
    var objectClass = "car", bearing = "ahead", side = "left"
    var limitKmh = 0
    var speedKmh = 0.0
}

struct Callout: Equatable {
    let t: Double
    let kind: AlertKind
    let severity: AlertSeverity
    let text: String
    let templateID: String
    var folded: [AlertKind] = []
    // The spoken pieces: the primary sentence (or its parts for an over-limit callout) then each folded fragment.
    // Audio is a whole pre-rendered sentence when there is one piece-set with a recording, else the pieces in order.
    var segments: [String] = []
    var words: Int { AlertTemplates.wordCount(text) }
}

enum AlertTemplates {
    static let place = ["ahead": "phía trước", "left": "bên trái", "right": "bên phải"]
    static let objectVi = ["car": "Ô tô", "motorbike": "Xe máy", "pedestrian": "Người đi bộ", "truck": "Xe tải", "bus": "Xe buýt"]
    static let sideVi = ["left": "trái", "right": "phải"]
    static let standardLimits = [30, 40, 50, 60, 70, 80, 90, 100, 110, 120]
    static let readerLimits = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120] // Every limit the sign reader can return.
    // Over-limit callouts say the speed; audio covers 0...199 km/h, so the phone never says a number without a recording.
    static let spokenSpeedRange = 0...199
    private static let digits = ["không", "một", "hai", "ba", "bốn", "năm", "sáu", "bảy", "tám", "chín"]

    // 0...999 as spoken Vietnamese: 25 hai mươi lăm, 62 sáu mươi hai, 105 một trăm linh năm, 110 một trăm mười.
    static func numberVi(_ n: Int) -> String {
        precondition(0...999 ~= n, "number out of range for a callout: \(n)")
        let hundreds = n/100, rest = n%100, tens = rest/10, units = rest%10
        var w: [String] = []
        if hundreds > 0 { w += [digits[hundreds], "trăm"] }
        if tens == 0 {
            if units > 0 { if hundreds > 0 { w.append("linh") }; w.append(digits[units]) }
            else if hundreds == 0 { w.append(digits[0]) }
        } else if tens == 1 {
            w.append("mười")
            if units > 0 { w.append(units == 5 ? "lăm" : digits[units]) }
        } else {
            w += [digits[tens], "mươi"]
            switch units { case 0: break; case 1: w.append("mốt"); case 4: w.append("tư"); case 5: w.append("lăm"); default: w.append(digits[units]) }
        }
        return w.joined(separator: " ")
    }

    static func nfc(_ s: String) -> String { s.precomposedStringWithCanonicalMapping }

    static func wordCount(_ text: String) -> Int {
        var count = 0, inWord = false
        for u in text.unicodeScalars {
            let p = u.properties
            let isWord = p.isAlphabetic || p.numericType != nil || p.generalCategory == .nonspacingMark || p.generalCategory == .spacingMark
            if isWord && !inWord { count += 1 }
            inWord = isWord
        }
        return count
    }

    // Python rounds half to even.
    static func pyRound(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }
    static func clampSpeed(_ v: Double) -> Int { min(max(pyRound(v), spokenSpeedRange.lowerBound), spokenSpeedRange.upperBound) }

    // (template id, sentence, spoken pieces without their final punctuation).
    static func render(_ a: Alert) -> (id: String, text: String, segments: [String]) {
        switch a.kind {
        case .collision:
            let b = place[a.bearing] != nil ? a.bearing : "ahead"
            if a.severity >= .danger { let s = "Va chạm \(place[b]!), phanh"; return ("collision_danger_\(b)", nfc(s+"."), [nfc(s)]) }
            let o = objectVi[a.objectClass] != nil ? a.objectClass : "car"
            let s = "\(objectVi[o]!), \(place[b]!), giảm tốc"
            return ("collision_\(o)_\(b)", nfc(s+"."), [nfc(s)])
        case .laneDeparture:
            let s = "Lệch làn \(sideVi[a.side] ?? "trái")"
            return ("ldw_\(a.side)", nfc(s+"."), [nfc(s)])
        case .overLimit:
            let first = "Giới hạn \(numberVi(a.limitKmh))", second = "đang \(numberVi(clampSpeed(a.speedKmh)))"
            return ("over_limit", nfc("\(first), \(second)."), [nfc(first), nfc(second)])
        case .signInfo:
            let s = "Giới hạn \(numberVi(a.limitKmh))"
            return ("sign_\(a.limitKmh)", nfc(s+"."), [nfc(s)])
        }
    }

    // Short lower-case form used when the alert is folded into another sentence.
    static func fragment(_ a: Alert) -> String {
        switch a.kind {
        case .collision: return nfc(a.bearing == "ahead" || place[a.bearing] == nil ? "va chạm phía trước" : "va chạm \(place[a.bearing]!)")
        case .laneDeparture: return nfc("lệch làn \(sideVi[a.side] ?? "trái")")
        case .overLimit: return nfc("quá tốc độ")
        case .signInfo: return nfc("giới hạn \(numberVi(a.limitKmh))")
        }
    }

    // Sentence for `primary`; each of `others` (in order) is folded in only while the total stays within `maxWords`.
    static func compose(_ primary: Alert, _ others: [Alert] = [], maxWords: Int = 8) -> Callout {
        let r = render(primary)
        var text = r.text, segments = r.segments
        var folded: [AlertKind] = []
        for a in others where a.kind != primary.kind && !folded.contains(a.kind) {
            let f = fragment(a)
            let candidate = String(text.dropLast()) + ", " + f + "."
            if wordCount(candidate) <= maxWords { text = candidate; folded.append(a.kind); segments.append(f) }
        }
        return Callout(t: primary.t, kind: primary.kind, severity: primary.severity, text: text, templateID: r.id, folded: folded, segments: segments)
    }

    // Every primary alert the composer can be asked for (the template table; over-limit at one example speed).
    static func templateAlerts() -> [Alert] {
        var out: [Alert] = []
        for b in AlertVocabulary.bearings { out.append(Alert(kind: .collision, severity: .danger, t: 0, bearing: b)) }
        for o in AlertVocabulary.objectClasses { for b in AlertVocabulary.bearings { out.append(Alert(kind: .collision, severity: .warning, t: 0, objectClass: o, bearing: b)) } }
        for s in AlertVocabulary.sides { out.append(Alert(kind: .laneDeparture, severity: .warning, t: 0, side: s)) }
        out.append(Alert(kind: .overLimit, severity: .warning, t: 0, limitKmh: 50, speedKmh: 62))
        for l in readerLimits { out.append(Alert(kind: .signInfo, severity: .advisory, t: 0, limitKmh: l)) }
        return out
    }

    // The recordings a callout is played from (ios/CalloutAudio/manifest.json keys): the whole sentence when it is a
    // single piece, else each piece ending in "," and the last in ".". render_callout_audio.py renders all of them.
    static func audioPieces(_ c: Callout) -> [String] {
        if c.segments.count <= 1 { return [c.text] }
        return c.segments.enumerated().map { i, s in s + (i == c.segments.count-1 ? "." : ",") }
    }

    // MARK: recognition (is_known_sentence)
    private static let sentenceRegex: NSRegularExpression = {
        let nums = (0...999).map(numberVi).sorted { $0.count > $1.count }.joined(separator: "|")
        let places = place.values.joined(separator: "|"), objs = objectVi.values.joined(separator: "|")
        let primary = ["Va chạm (?:\(places)), phanh", "(?:\(objs)), (?:\(places)), giảm tốc",
                        "Lệch làn (?:trái|phải)", "Giới hạn (?:\(nums)), đang (?:\(nums))", "Giới hạn (?:\(nums))"]
        let frags = ["va chạm (?:\(places))", "lệch làn (?:trái|phải)", "quá tốc độ", "giới hạn (?:\(nums))"]
        return try! NSRegularExpression(pattern: nfc("^(?:\(primary.joined(separator: "|")))(?:, (?:\(frags.joined(separator: "|"))))*\\.\\z"))
    }()
    static func isKnownSentence(_ text: String) -> Bool {
        let s = nfc(text)
        return sentenceRegex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
}
