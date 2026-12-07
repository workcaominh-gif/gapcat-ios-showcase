import Foundation

// "Ngưỡng cảnh báo" (Settings, every role, 16/11/2026): the warning values a driver may change, the SAME stored values
// the engineer screen edits (ThresholdSet keys; one source of truth). Foundation only, tested in ios/tests/arbiter.
// Per collision model, keyed by the model's identifier string (CollisionModelKind.rawValue): "video16" (the shared engine
// pair alerts.fcw_risk_*, also the fallback for an unknown id) and one pair per shipped model (video16_vn, _jepa, _version_a_plus_vn, _version_r3).
enum UserThresholds {
    static func modelKeys(_ id: String) -> (warn: String, danger: String) {
        switch id {
        case "video16_vn", "student_vn", "video16_vn_culprit": ("learned.student_vn_warn", "learned.student_vn_danger") // CollisionModelKind.video16VN; the culprit-heat kd_vn (5/12/2026) shares kd_vn's pair
        case "video16_jepa", "student_jepa": ("learned.student_jepa_warn", "learned.student_jepa_danger") // CollisionModelKind.video16JEPA
        case "video16_version_a_plus_vn", "student_version_a_plus_vn": ("learned.student_version_a_plus_vn_warn", "learned.student_version_a_plus_vn_danger") // .video16VersionAPlusVN
        case "video16_version_r3", "student_version_r3": ("learned.student_version_r3_warn", "learned.student_version_r3_danger") // .video16VersionR3
        default: ("alerts.fcw_risk_warning", "alerts.fcw_risk_danger") // video16
        }
    }
    static let modelIDs = ["video16", "video16_vn", "video16_jepa", "video16_version_a_plus_vn", "video16_version_r3"]
    static let gateKey = "driver.gate_accel_mps2"
    static let ruleKeys = ["aeb.warn_mps2", "aeb.danger_mps2", "aeb.side_ttc_s", "alerts.fcw_ttc_warning_s", "alerts.fcw_ttc_danger_s"] // shown when "Kết hợp luật TTC" is on
    // Every key the section can change (all models), for "Khôi phục mặc định".
    static var allKeys: [String] { modelIDs.flatMap { [modelKeys($0).warn, modelKeys($0).danger] }+[gateKey]+ruleKeys }

    static func defaultValue(_ key: String) -> Double? { ThresholdSet().flat[key] }
    static func isModified(_ set: ThresholdSet, _ key: String) -> Bool {
        guard let v = set.flat[key], let d = defaultValue(key) else { return false }
        return abs(v-d) > 1e-9
    }
    // The whole section back to its defaults (every model), everything else untouched.
    static func resetAll(_ set: ThresholdSet) throws -> ThresholdSet {
        try set.applying(Dictionary(uniqueKeysWithValues: allKeys.compactMap { k in defaultValue(k).map { (k, $0) } }))
    }
    static func reset(_ set: ThresholdSet, key: String) throws -> ThresholdSet {
        guard let d = defaultValue(key) else { return set }
        // A model's warning and danger reset together when needed to keep danger >= warning.
        if let pair = modelIDs.map(modelKeys).first(where: { $0.warn == key || $0.danger == key }) {
            var ch = [key: d]
            let other = key == pair.warn ? pair.danger : pair.warn
            if let ov = set.flat[other], key == pair.warn ? ov < d : ov > d { ch[other] = defaultValue(other) }
            return try set.applying(ch)
        }
        if key == "aeb.warn_mps2" || key == "aeb.danger_mps2" {
            var ch = [key: d]
            let other = key == "aeb.warn_mps2" ? "aeb.danger_mps2" : "aeb.warn_mps2"
            if let ov = set.flat[other], key == "aeb.warn_mps2" ? ov <= d : ov >= d { ch[other] = defaultValue(other) }
            return try set.applying(ch)
        }
        if key == "alerts.fcw_ttc_warning_s" || key == "alerts.fcw_ttc_danger_s" { // keep danger <= warning
            var ch = [key: d]
            let other = key == "alerts.fcw_ttc_warning_s" ? "alerts.fcw_ttc_danger_s" : "alerts.fcw_ttc_warning_s"
            if let ov = set.flat[other], key == "alerts.fcw_ttc_warning_s" ? ov > d : ov < d { ch[other] = defaultValue(other) }
            return try set.applying(ch)
        }
        return try set.applying([key: d])
    }
}
