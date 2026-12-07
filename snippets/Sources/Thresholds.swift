import Foundation

// Every threshold the ADAS engineer may change on the phone: the alert core (edge/alerts/config.py), lane departure
// (edge/ldw/departure.py) and the sign tracker (edge/signs/temporal.py), as one flat key -> number table with a safe
// range per key. Foundation only. A change is a pending diff the engineer must confirm (human in the loop); the
// interlock's own text rules (length, word count, strict templates) are not editable.

struct ThresholdField {
    enum Kind { case number, integer, toggle }
    let key: String
    let label: String
    let group: String
    let range: ClosedRange<Double>
    let step: Double
    var kind = Kind.number
    var unit = ""
}

struct ThresholdChange: Equatable { let key: String; let old: Double; let new: Double }

struct ThresholdError: Error, CustomStringConvertible { let description: String }

struct ThresholdSet: Equatable {
    var alerts = ThresholdSet.defaultAlerts
    var ldw: LdwConfig = { var c = LdwConfig(); c.warnUnsignalledLaneChange = true; return c }() // app: warn an unsignalled lane change once
    var signs = LimitConfig()
    var learned = LearnedFcwConfig()
    var driverResponse = DriverResponseConfig() // the learned alert's acceleration gate (DriverResponse.swift)
    var traj = ThreatConfig()                   // "quỹ đạo": the geometric threat tracker (TrajectoryThreat.swift)
    var aeb = AEBConfig()                       // in-path targets and the required-deceleration trigger (AEBGate.swift)
    var studentVNWarn = 0.90, studentVNDanger = ThresholdSet.learnedRiskDanger // "student_vn" (added by another branch)
    // "student_jepa" (vn_jepa_h3n.pt, 20/11/2026): eval/results/fcw/vn_compare_jepa_h3n.json, warn 0.90 matches the
    // phone model's false alarms on normal VN clips (22% vs 21%) and warns ~0.37 s earlier on crashes.
    var studentJEPAWarn = 0.90, studentJEPADanger = 0.95
    // "student_version_a_plus_vn" (version A+ fine-tuned on Nexar + Vietnamese): calibrated 28/11/2026 on the VN val+test clips
    // (0.9 h of normal driving, smoothed risk): 0.96 / 0.98 give 48 / 30 false alerts per hour vs 71 / 41 for "tinh chỉnh VN" at
    // 0.90 / 0.971, with crash recall 82% / 76% and near-miss recall 59% / 49% (eval/results/fcw/calib_2026-11-28.md).
    // The old default 0.90 / 0.971 is migrated in from(json:).
    var studentVersionAPlusVNWarn = 0.96, studentVersionAPlusVNDanger = 0.98
    // "student_version_r3" (R3, 30/11/2026): calibrated on VN val normal driving (eval/results/fcw/kdvn_badas_2026-11-30/calib_r3.json).
    var studentVersionR3Warn = 0.55, studentVersionR3Danger = 0.95 // danger 0.984 -> 0.95 (1/12/2026, recalibrated on VN val with replay v2: eval/results/fcw/kdvn_badas_r3b_2026-12-01/recalib_dev.md; 0.984 never fired on a crash). Old: warn 0.55 (30/11): near-misses peak ~0.57 by design, so warn must sit below that; VN val 87 FA/h vs kd_vn 174 at its 0.90

    // The learned collision model's published operating points (webui/data/clips.js, thresholds.student_kd, official
    // Nexar test, 1,344 clips): warn = the risk that catches 80 % of collisions, danger = the risk only 5 % of normal
    // clips reach. The Python alert core's own defaults (0.5 / 0.8, AlertConfig()) stay as they are for parity.
    // Warning: the owner's confidence bar (14/11/2026) "Ngưỡng tin cậy cảnh báo" 0.90 (it was the 80 %-recall point
    // 0.6998); danger stays the published 0.971.
    static let learnedRiskWarning = 0.90, learnedRiskDanger = 0.9710154145956036
    static let oldLearnedRiskWarning = 0.6998477816581726
    static let defaultAlerts: AlertConfig = { var a = AlertConfig(); a.fcwRiskWarning = learnedRiskWarning; a.fcwRiskDanger = learnedRiskDanger
        return a }()

    private static let kindVi: [String: String] = ["collision": "va chạm", "lane_departure": "lệch làn",
                                                   "over_limit": "quá tốc độ", "sign_info": "biển báo"]
    static let fields: [ThresholdField] = {
        var f: [ThresholdField] = []
        let g1 = "Cảnh báo", g2 = "Chống mệt mỏi", g3 = "Va chạm (FCW)", g4 = "Khoảng cách", g5 = "Tốc độ", g6 = "Tình trạng hệ thống", g7 = "Lệch làn (LDW)", g8 = "Biển tốc độ"
        for k in AlertConfig.kindNames { f.append(ThresholdField(key: "alerts.enabled.\(k)", label: "Bật \(kindVi[k]!)", group: g1, range: 0...1, step: 1, kind: .toggle)) }
        f.append(ThresholdField(key: "alerts.min_event_confidence", label: "Độ tin cậy tối thiểu", group: g1, range: 0.1...0.9, step: 0.05))
        for k in AlertConfig.kindNames { f.append(ThresholdField(key: "alerts.persist_s.\(k)", label: "Duy trì \(kindVi[k]!)", group: g2, range: 0...5, step: 0.1, unit: "s")) }
        for k in AlertConfig.kindNames { f.append(ThresholdField(key: "alerts.cooldown_s.\(k)", label: "Nghỉ \(kindVi[k]!)", group: g2, range: 0...120, step: 1, unit: "s")) }
        f += [
            ThresholdField(key: "alerts.dropout_tolerance_s", label: "Bỏ qua mất tín hiệu", group: g2, range: 0...1, step: 0.05, unit: "s"),
            ThresholdField(key: "alerts.cooldown_bypass_on_escalation", label: "Nặng hơn thì nói ngay", group: g2, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "alerts.repeat_same_severity_after_s", label: "Nhắc lại sau (0 = không)", group: g2, range: 0...120, step: 1, unit: "s"),
            ThresholdField(key: "alerts.max_callouts_per_minute", label: "Tối đa mỗi phút", group: g2, range: 1...20, step: 1, kind: .integer),
            ThresholdField(key: "alerts.cap_exempt_danger", label: "Nguy hiểm không giới hạn", group: g2, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "alerts.merge_max_words", label: "Số từ tối đa khi gộp", group: g2, range: 4...12, step: 1, kind: .integer),
            ThresholdField(key: "alerts.standstill_kmh", label: "Coi là đứng yên dưới", group: g2, range: 0...10, step: 0.5, unit: "km/h"),
            // TTC levels: the engineer readout's colours only (no TTC rule raises a collision alert since 2/12/2026).
            ThresholdField(key: "alerts.fcw_ttc_warning_s", label: "TTC cảnh báo", group: g3, range: 1.0...5.0, step: 0.1, unit: "s"),
            ThresholdField(key: "alerts.fcw_ttc_danger_s", label: "TTC nguy hiểm", group: g3, range: 0.5...3.0, step: 0.1, unit: "s"),
            ThresholdField(key: "alerts.fcw_risk_warning", label: "Ngưỡng tin cậy cảnh báo", group: g3, range: 0.3...0.99, step: 0.01),
            ThresholdField(key: "alerts.fcw_risk_danger", label: "Rủi ro nguy hiểm", group: g3, range: 0.5...0.99, step: 0.01),
            ThresholdField(key: "learned.enabled", label: "Dùng mô hình học", group: g3, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "learned.interval_s", label: "Mô hình chạy mỗi", group: g3, range: 0.125...1.0, step: 0.125, unit: "s"),
            ThresholdField(key: "learned.max_age_s", label: "Kết quả mô hình cũ quá", group: g3, range: 0.5...3.0, step: 0.25, unit: "s"),
            ThresholdField(key: "learned.student_vn_warn", label: "Ngưỡng cảnh báo (16 khung · tinh chỉnh VN)", group: g3, range: 0.3...0.99, step: 0.001),
            ThresholdField(key: "learned.student_vn_danger", label: "Ngưỡng nguy hiểm (16 khung · tinh chỉnh VN)", group: g3, range: 0.5...0.999, step: 0.001),
            ThresholdField(key: "learned.student_jepa_warn", label: "Ngưỡng cảnh báo (16 khung · JEPA)", group: g3, range: 0.3...0.99, step: 0.001),
            ThresholdField(key: "learned.student_jepa_danger", label: "Ngưỡng nguy hiểm (16 khung · JEPA)", group: g3, range: 0.5...0.999, step: 0.001),
            ThresholdField(key: "learned.student_version_a_plus_vn_warn", label: "Ngưỡng cảnh báo (16 khung · bản A+ VN)", group: g3, range: 0.3...0.99, step: 0.001),
            ThresholdField(key: "learned.student_version_a_plus_vn_danger", label: "Ngưỡng nguy hiểm (16 khung · bản A+ VN)", group: g3, range: 0.5...0.999, step: 0.001),
            ThresholdField(key: "learned.student_version_r3_warn", label: "Ngưỡng cảnh báo (16 khung · R3 BADAS)", group: g3, range: 0.3...0.99, step: 0.001),
            ThresholdField(key: "learned.student_version_r3_danger", label: "Ngưỡng nguy hiểm (16 khung · R3 BADAS)", group: g3, range: 0.5...0.999, step: 0.001),
            ThresholdField(key: "driver.gate_accel_mps2", label: "Ngưỡng gia tốc cảnh báo", group: g3, range: -3.0...3.0, step: 0.1, unit: "m/s²"),
            ThresholdField(key: "traj.enabled", label: "Cảnh báo theo quỹ đạo", group: g3, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "traj.warning_ttc_s", label: "Quỹ đạo: cảnh báo khi TTC ≤", group: g3, range: 1.0...4.0, step: 0.1, unit: "s"),
            ThresholdField(key: "traj.danger_ttc_s", label: "Quỹ đạo: nguy hiểm khi TTC ≤", group: g3, range: 0.5...2.0, step: 0.1, unit: "s"),
            ThresholdField(key: "aeb.in_path", label: "Chỉ cảnh báo vật trong đường đi (A)", group: g3, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "aeb.decel", label: "Cảnh báo theo mức phanh cần (B)", group: g3, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "aeb.corridor_m", label: "Bề rộng đường đi", group: g3, range: 1.6...3.6, step: 0.1, unit: "m"),
            ThresholdField(key: "aeb.confirm_s", label: "Xác nhận xe chen / xe máy", group: g3, range: 0.1...1.5, step: 0.1, unit: "s"),
            ThresholdField(key: "aeb.reaction_s", label: "Thời gian phản ứng", group: g3, range: 0.5...2.0, step: 0.1, unit: "s"),
            ThresholdField(key: "aeb.warn_mps2", label: "Cảnh báo khi cần phanh ≥", group: g3, range: 2.0...6.0, step: 0.1, unit: "m/s²"),
            ThresholdField(key: "aeb.danger_mps2", label: "Nguy hiểm khi cần phanh ≥", group: g3, range: 4.0...9.0, step: 0.1, unit: "m/s²"),
            ThresholdField(key: "aeb.braking_mps2", label: "Đang phanh mạnh hơn (bỏ cảnh báo)", group: g3, range: -6.0 ... -1.0, step: 0.1, unit: "m/s²"),
            ThresholdField(key: "aeb.side_ttc_s", label: "TTC va chạm ngang", group: g3, range: 0.3...2.0, step: 0.1, unit: "s"),
            ThresholdField(key: "aeb.quiet_kmh", label: "Không cảnh báo dưới", group: g3, range: 0...30, step: 1, unit: "km/h"),
            ThresholdField(key: "traj.agree_ttc_s", label: "TTC đồng thuận", group: g3, range: 1.0...6.0, step: 0.5, unit: "s"),
            ThresholdField(key: "traj.margin_m", label: "Quỹ đạo: biên ngoài thân xe", group: g3, range: 0...1.0, step: 0.1, unit: "m"),
            ThresholdField(key: "driver.clause_unknown", label: "Cảnh báo khi chưa rõ gia tốc (A)", group: g3, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "driver.clause_very_high", label: "Cảnh báo khi rủi ro rất cao (B)", group: g3, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "driver.clause_closing", label: "Cảnh báo khi có vật đang áp sát (C)", group: g3, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "driver.window_estimate_s", label: "Cửa sổ gia tốc (ước lượng)", group: g3, range: 1.0...4.0, step: 0.5, unit: "s"),
            ThresholdField(key: "alerts.overspeed_margin_kmh", label: "Vượt quá", group: g5, range: 0...20, step: 1, unit: "km/h"),
            ThresholdField(key: "alerts.overspeed_danger_kmh", label: "Nguy hiểm khi vượt", group: g5, range: 5...50, step: 1, unit: "km/h"),
            ThresholdField(key: "alerts.stale_frame_s", label: "Khung hình cũ quá", group: g6, range: 0.2...2.0, step: 0.1, unit: "s"),
            ThresholdField(key: "alerts.max_frame_gap_s", label: "Khoảng trống khung hình", group: g6, range: 0.2...2.0, step: 0.1, unit: "s"),
            ThresholdField(key: "alerts.min_pipeline_confidence", label: "Tin cậy hệ thống tối thiểu", group: g6, range: 0...0.9, step: 0.05),
            ThresholdField(key: "alerts.ldw_min_speed_kmh", label: "Nói lệch làn từ", group: g7, range: 0...130, step: 5, unit: "km/h"),
            ThresholdField(key: "alerts.ldw_offset_warning_m", label: "Độ lệch cảnh báo", group: g7, range: 0.1...1.0, step: 0.05, unit: "m"),
            ThresholdField(key: "alerts.ldw_unknown_indicator_extra_m", label: "Thêm khi không biết xi nhan", group: g7, range: 0...0.5, step: 0.05, unit: "m"),
            ThresholdField(key: "ldw.min_speed_kmh", label: "Phát hiện lệch làn từ", group: g7, range: 30...130, step: 5, unit: "km/h"),
            ThresholdField(key: "ldw.require_speed", label: "Cần biết tốc độ", group: g7, range: 0...1, step: 1, kind: .toggle),
            ThresholdField(key: "ldw.min_confidence", label: "Tin cậy làn tối thiểu", group: g7, range: 0.2...0.9, step: 0.05),
            ThresholdField(key: "ldw.earliest_margin_m", label: "Vạch cảnh báo sớm nhất", group: g7, range: 0.1...0.75, step: 0.05, unit: "m"),
            ThresholdField(key: "ldw.tlc_warn_s", label: "Thời gian chạm vạch", group: g7, range: 0.3...2.0, step: 0.1, unit: "s"),
            ThresholdField(key: "ldw.min_out_speed_mps", label: "Tốc độ ngang tối thiểu", group: g7, range: 0.05...0.8, step: 0.05, unit: "m/s"),
            ThresholdField(key: "ldw.persist_s", label: "Duy trì", group: g7, range: 0...1.5, step: 0.1, unit: "s"),
            ThresholdField(key: "ldw.vehicle_half_width_m", label: "Nửa bề rộng xe", group: g7, range: 0.7...1.3, step: 0.05, unit: "m"),
            ThresholdField(key: "ldw.lane_change_speed_mps", label: "Coi là chuyển làn từ", group: g7, range: 0.2...1.5, step: 0.05, unit: "m/s"),
            ThresholdField(key: "ldw.lane_change_hold_s", label: "Im lặng sau chuyển làn", group: g7, range: 0...10, step: 0.5, unit: "s"),
            ThresholdField(key: "signs.n_consistent", label: "Số lần đọc giống nhau", group: g8, range: 1...10, step: 1, kind: .integer),
            ThresholdField(key: "signs.window_s", label: "Cửa sổ thời gian", group: g8, range: 0.5...5, step: 0.5, unit: "s"),
            ThresholdField(key: "signs.min_conf", label: "Tin cậy đọc tối thiểu", group: g8, range: 0.3...0.99, step: 0.01),
            ThresholdField(key: "signs.majority", label: "Tỉ lệ đa số", group: g8, range: 0.5...1.0, step: 0.05),
            ThresholdField(key: "signs.hold_s", label: "Giữ giới hạn trong", group: g8, range: 30...3600, step: 30, unit: "s"),
        ]
        return f
    }()
    static let fieldByKey = Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0) })

    var flat: [String: Double] {
        var d: [String: Double] = [:]
        let a = alerts
        for k in AlertConfig.kindNames {
            d["alerts.enabled.\(k)"] = a.enabled[k]! ? 1 : 0; d["alerts.persist_s.\(k)"] = a.persist[k]!; d["alerts.cooldown_s.\(k)"] = a.cooldown[k]!
        }
        d["alerts.min_event_confidence"] = a.minEventConfidence; d["alerts.dropout_tolerance_s"] = a.dropoutTolerance
        d["alerts.cooldown_bypass_on_escalation"] = a.cooldownBypassOnEscalation ? 1 : 0; d["alerts.repeat_same_severity_after_s"] = a.repeatSameSeverityAfter ?? 0
        d["alerts.max_callouts_per_minute"] = Double(a.maxCalloutsPerMinute); d["alerts.cap_exempt_danger"] = a.capExemptDanger ? 1 : 0
        d["alerts.merge_max_words"] = Double(a.mergeMaxWords); d["alerts.standstill_kmh"] = a.standstillKmh
        d["alerts.fcw_ttc_warning_s"] = a.fcwTTCWarning; d["alerts.fcw_ttc_danger_s"] = a.fcwTTCDanger
        d["alerts.fcw_risk_warning"] = a.fcwRiskWarning; d["alerts.fcw_risk_danger"] = a.fcwRiskDanger
        d["alerts.overspeed_margin_kmh"] = a.overspeedMarginKmh; d["alerts.overspeed_danger_kmh"] = a.overspeedDangerKmh
        d["alerts.stale_frame_s"] = a.staleFrame; d["alerts.max_frame_gap_s"] = a.maxFrameGap; d["alerts.min_pipeline_confidence"] = a.minPipelineConfidence
        d["alerts.ldw_min_speed_kmh"] = a.ldwMinSpeedKmh; d["alerts.ldw_offset_warning_m"] = a.ldwOffsetWarning; d["alerts.ldw_unknown_indicator_extra_m"] = a.ldwUnknownIndicatorExtra
        d["ldw.min_speed_kmh"] = ldw.minSpeedKmh; d["ldw.require_speed"] = ldw.requireSpeed ? 1 : 0; d["ldw.min_confidence"] = ldw.minConfidence
        d["ldw.earliest_margin_m"] = ldw.earliestMargin; d["ldw.tlc_warn_s"] = ldw.tlcWarn; d["ldw.min_out_speed_mps"] = ldw.minOutSpeed
        d["ldw.persist_s"] = ldw.persist; d["ldw.vehicle_half_width_m"] = ldw.vehicleHalfWidth
        d["ldw.lane_change_speed_mps"] = ldw.laneChangeSpeed; d["ldw.lane_change_hold_s"] = ldw.laneChangeHold
        d["signs.n_consistent"] = Double(signs.nConsistent); d["signs.window_s"] = signs.window; d["signs.min_conf"] = signs.minConf
        d["signs.majority"] = signs.majority; d["signs.hold_s"] = signs.hold
        let r = driverResponse
        d["driver.gate_accel_mps2"] = r.gateAccel; d["driver.window_estimate_s"] = r.windowEstimate
        d["driver.clause_unknown"] = r.clauseUnknown ? 1 : 0; d["driver.clause_very_high"] = r.clauseVeryHigh ? 1 : 0; d["driver.clause_closing"] = r.clauseClosing ? 1 : 0
        d["aeb.in_path"] = aeb.inPathOn ? 1 : 0; d["aeb.decel"] = aeb.decelOn ? 1 : 0; d["aeb.corridor_m"] = aeb.corridorWidth; d["aeb.confirm_s"] = aeb.confirm
        d["aeb.reaction_s"] = aeb.reaction; d["aeb.warn_mps2"] = aeb.warnDecel; d["aeb.danger_mps2"] = aeb.dangerDecel; d["aeb.braking_mps2"] = aeb.brakingSuppress; d["aeb.quiet_kmh"] = aeb.quietSpeedKmh; d["aeb.side_ttc_s"] = aeb.sideTTC
        d["traj.enabled"] = traj.enabled ? 1 : 0; d["traj.warning_ttc_s"] = traj.warningTTC; d["traj.danger_ttc_s"] = traj.dangerTTC; d["traj.margin_m"] = traj.margin; d["traj.agree_ttc_s"] = traj.agreeTTC
        d["learned.enabled"] = learned.enabled ? 1 : 0; d["learned.interval_s"] = learned.intervalS; d["learned.max_age_s"] = learned.maxAgeS
        d["learned.student_vn_warn"] = studentVNWarn; d["learned.student_vn_danger"] = studentVNDanger
        d["learned.student_jepa_warn"] = studentJEPAWarn; d["learned.student_jepa_danger"] = studentJEPADanger
        d["learned.student_version_a_plus_vn_warn"] = studentVersionAPlusVNWarn; d["learned.student_version_a_plus_vn_danger"] = studentVersionAPlusVNDanger
        d["learned.student_version_r3_warn"] = studentVersionR3Warn; d["learned.student_version_r3_danger"] = studentVersionR3Danger
        return d
    }

    // A new set from a (partial) flat table. Every value must be inside its field's safe range; the alert core's own
    // cross-checks (danger below warning, ...) are applied too. Nothing outside the table can be changed.
    func applying(_ changes: [String: Double]) throws -> ThresholdSet {
        var d = flat
        for (k, v) in changes {
            guard let f = Self.fieldByKey[k] else { throw ThresholdError(description: "Không có ngưỡng \(k)") }
            guard v.isFinite, f.range.contains(v) else { throw ThresholdError(description: "\(f.label): ngoài khoảng an toàn \(f.range.lowerBound)…\(f.range.upperBound)") }
            if f.kind != .number && v != v.rounded() { throw ThresholdError(description: "\(f.label): phải là số nguyên") }
            d[k] = v
        }
        var s = self
        for k in AlertConfig.kindNames {
            s.alerts.enabled[k] = d["alerts.enabled.\(k)"]! >= 0.5; s.alerts.persist[k] = d["alerts.persist_s.\(k)"]!; s.alerts.cooldown[k] = d["alerts.cooldown_s.\(k)"]!
        }
        s.alerts.minEventConfidence = d["alerts.min_event_confidence"]!; s.alerts.dropoutTolerance = d["alerts.dropout_tolerance_s"]!
        s.alerts.cooldownBypassOnEscalation = d["alerts.cooldown_bypass_on_escalation"]! >= 0.5
        let rep = d["alerts.repeat_same_severity_after_s"]!; s.alerts.repeatSameSeverityAfter = rep > 0 ? rep : nil
        s.alerts.maxCalloutsPerMinute = Int(d["alerts.max_callouts_per_minute"]!); s.alerts.capExemptDanger = d["alerts.cap_exempt_danger"]! >= 0.5
        s.alerts.mergeMaxWords = Int(d["alerts.merge_max_words"]!); s.alerts.standstillKmh = d["alerts.standstill_kmh"]!
        s.alerts.fcwTTCWarning = d["alerts.fcw_ttc_warning_s"]!; s.alerts.fcwTTCDanger = d["alerts.fcw_ttc_danger_s"]!
        s.alerts.fcwRiskWarning = d["alerts.fcw_risk_warning"]!; s.alerts.fcwRiskDanger = d["alerts.fcw_risk_danger"]!
        s.alerts.overspeedMarginKmh = d["alerts.overspeed_margin_kmh"]!; s.alerts.overspeedDangerKmh = d["alerts.overspeed_danger_kmh"]!
        s.alerts.staleFrame = d["alerts.stale_frame_s"]!; s.alerts.maxFrameGap = d["alerts.max_frame_gap_s"]!; s.alerts.minPipelineConfidence = d["alerts.min_pipeline_confidence"]!
        s.alerts.ldwMinSpeedKmh = d["alerts.ldw_min_speed_kmh"]!; s.alerts.ldwOffsetWarning = d["alerts.ldw_offset_warning_m"]!
        s.alerts.ldwUnknownIndicatorExtra = d["alerts.ldw_unknown_indicator_extra_m"]!
        s.ldw.minSpeedKmh = d["ldw.min_speed_kmh"]!; s.ldw.requireSpeed = d["ldw.require_speed"]! >= 0.5; s.ldw.minConfidence = d["ldw.min_confidence"]!
        s.ldw.earliestMargin = d["ldw.earliest_margin_m"]!; s.ldw.tlcWarn = d["ldw.tlc_warn_s"]!; s.ldw.minOutSpeed = d["ldw.min_out_speed_mps"]!
        s.ldw.persist = d["ldw.persist_s"]!; s.ldw.vehicleHalfWidth = d["ldw.vehicle_half_width_m"]!
        s.ldw.laneChangeSpeed = d["ldw.lane_change_speed_mps"]!; s.ldw.laneChangeHold = d["ldw.lane_change_hold_s"]!
        s.signs.nConsistent = Int(d["signs.n_consistent"]!); s.signs.window = d["signs.window_s"]!; s.signs.minConf = d["signs.min_conf"]!
        s.signs.majority = d["signs.majority"]!; s.signs.hold = d["signs.hold_s"]!
        s.driverResponse.gateAccel = d["driver.gate_accel_mps2"]!; s.driverResponse.windowEstimate = d["driver.window_estimate_s"]!
        s.driverResponse.clauseUnknown = d["driver.clause_unknown"]! >= 0.5; s.driverResponse.clauseVeryHigh = d["driver.clause_very_high"]! >= 0.5
        s.driverResponse.clauseClosing = d["driver.clause_closing"]! >= 0.5
        s.aeb.inPathOn = d["aeb.in_path"]! >= 0.5; s.aeb.decelOn = d["aeb.decel"]! >= 0.5; s.aeb.corridorWidth = d["aeb.corridor_m"]!; s.aeb.confirm = d["aeb.confirm_s"]!
        s.aeb.reaction = d["aeb.reaction_s"]!; s.aeb.warnDecel = d["aeb.warn_mps2"]!; s.aeb.dangerDecel = d["aeb.danger_mps2"]!; s.aeb.brakingSuppress = d["aeb.braking_mps2"]!; s.aeb.quietSpeedKmh = d["aeb.quiet_kmh"]!; s.aeb.sideTTC = d["aeb.side_ttc_s"]!
        if s.aeb.dangerDecel <= s.aeb.warnDecel { throw ThresholdError(description: "Mức phanh nguy hiểm phải lớn hơn mức cảnh báo") }
        s.traj.enabled = d["traj.enabled"]! >= 0.5; s.traj.warningTTC = d["traj.warning_ttc_s"]!; s.traj.dangerTTC = d["traj.danger_ttc_s"]!; s.traj.margin = d["traj.margin_m"]!; s.traj.agreeTTC = d["traj.agree_ttc_s"]!
        if s.traj.dangerTTC > s.traj.warningTTC { throw ThresholdError(description: "Quỹ đạo: TTC nguy hiểm phải ≤ TTC cảnh báo") }
        s.learned.enabled = d["learned.enabled"]! >= 0.5; s.learned.intervalS = d["learned.interval_s"]!; s.learned.maxAgeS = d["learned.max_age_s"]!
        s.studentVNWarn = d["learned.student_vn_warn"]!; s.studentVNDanger = d["learned.student_vn_danger"]!
        if s.studentVNDanger < s.studentVNWarn { throw ThresholdError(description: "16 khung · tinh chỉnh VN: ngưỡng nguy hiểm phải ≥ ngưỡng cảnh báo") }
        s.studentJEPAWarn = d["learned.student_jepa_warn"]!; s.studentJEPADanger = d["learned.student_jepa_danger"]!
        if s.studentJEPADanger < s.studentJEPAWarn { throw ThresholdError(description: "16 khung · JEPA: ngưỡng nguy hiểm phải ≥ ngưỡng cảnh báo") }
        s.studentVersionAPlusVNWarn = d["learned.student_version_a_plus_vn_warn"]!; s.studentVersionAPlusVNDanger = d["learned.student_version_a_plus_vn_danger"]!
        if s.studentVersionAPlusVNDanger < s.studentVersionAPlusVNWarn { throw ThresholdError(description: "16 khung · bản A+ VN: ngưỡng nguy hiểm phải ≥ ngưỡng cảnh báo") }
        s.studentVersionR3Warn = d["learned.student_version_r3_warn"]!; s.studentVersionR3Danger = d["learned.student_version_r3_danger"]!
        if s.studentVersionR3Danger < s.studentVersionR3Warn { throw ThresholdError(description: "16 khung · R3 BADAS: ngưỡng nguy hiểm phải ≥ ngưỡng cảnh báo") }
        do { try s.alerts.validated() } catch { throw ThresholdError(description: "\(error)") }
        if s.alerts.overspeedDangerKmh <= s.alerts.overspeedMarginKmh { throw ThresholdError(description: "Ngưỡng nguy hiểm tốc độ phải lớn hơn mức vượt") }
        return s
    }

    func changes(to other: ThresholdSet) -> [ThresholdChange] {
        let a = flat, b = other.flat
        return Self.fields.compactMap { f in a[f.key] != b[f.key] ? ThresholdChange(key: f.key, old: a[f.key]!, new: b[f.key]!) : nil }
    }

    // {"alerts": {...config.py keys...}, "ldw": {...}, "signs": {...}}: the alerts part loads in Python as AlertConfig.
    var json: [String: Any] { ["alerts": alerts.json, "ldw": ldw.json, "signs": signs.json, "learned": learnedJSON, "driver": driverJSON, "traj": trajJSON, "aeb": aebJSON, "format": "khoang-cach thresholds v1"] }
    var driverJSON: [String: Any] {
        let r = driverResponse
        return ["gate_accel_mps2": r.gateAccel, "window_estimate_s": r.windowEstimate, "clause_unknown": r.clauseUnknown,
                "clause_very_high": r.clauseVeryHigh, "clause_closing": r.clauseClosing]
    }
    var aebJSON: [String: Any] { ["in_path": aeb.inPathOn, "decel": aeb.decelOn, "corridor_m": aeb.corridorWidth, "confirm_s": aeb.confirm, "reaction_s": aeb.reaction,
                                  "warn_mps2": aeb.warnDecel, "danger_mps2": aeb.dangerDecel, "braking_mps2": aeb.brakingSuppress, "quiet_kmh": aeb.quietSpeedKmh, "side_ttc_s": aeb.sideTTC] }
    var trajJSON: [String: Any] { ["enabled": traj.enabled, "warning_ttc_s": traj.warningTTC, "danger_ttc_s": traj.dangerTTC, "margin_m": traj.margin, "agree_ttc_s": traj.agreeTTC] }
    var learnedJSON: [String: Any] { ["enabled": learned.enabled, "interval_s": learned.intervalS, "max_age_s": learned.maxAgeS,
                                      "student_vn_warn": studentVNWarn, "student_vn_danger": studentVNDanger,
                                      "student_jepa_warn": studentJEPAWarn, "student_jepa_danger": studentJEPADanger,
                                                                            "student_version_a_plus_vn_warn": studentVersionAPlusVNWarn, "student_version_a_plus_vn_danger": studentVersionAPlusVNDanger,
                                                                            "student_version_r3_warn": studentVersionR3Warn, "student_version_r3_danger": studentVersionR3Danger] }

    // Import: the alerts part is checked by AlertConfig.from(json:) (unknown keys rejected), then every editable value
    // must be inside its safe range.
    static func from(json: [String: Any]) throws -> ThresholdSet {
        var s = ThresholdSet()
        if let a = json["alerts"] as? [String: Any] {
            do {
                var pruned = a
                for k in ["max_text_chars", "max_text_words", "strict_templates"] { pruned[k] = nil } // fixed on the phone
                s.alerts = try AlertConfig.from(json: pruned)
            } catch { throw ThresholdError(description: "\(error)") }
            // A file written before the learned model was the FCW source has no "learned" section; its risk thresholds
            // were the unused Python defaults (0.5 / 0.8). Those become the learned model's published operating points.
            if json["learned"] == nil && s.alerts.fcwRiskWarning == 0.5 && s.alerts.fcwRiskDanger == 0.8 {
                s.alerts.fcwRiskWarning = learnedRiskWarning; s.alerts.fcwRiskDanger = learnedRiskDanger
            }
            // Saved before the 0.90 confidence bar: the old default warning point becomes the new default.
            if abs(s.alerts.fcwRiskWarning-oldLearnedRiskWarning) < 1e-9 { s.alerts.fcwRiskWarning = learnedRiskWarning }
        }
        // Saved with the old default window interval (0.25 s): the new default, a window at every 8 fps sample.
        var json = json
        // Saved with the old 3.0 s "TTC đồng thuận": the new 1.5 s.
        if var tr = json["traj"] as? [String: Any], let a = (tr["agree_ttc_s"] as? NSNumber)?.doubleValue, abs(a-3.0) < 1e-9 { tr["agree_ttc_s"] = 1.5; json["traj"] = tr }
        if var l = json["learned"] as? [String: Any], let i = (l["interval_s"] as? NSNumber)?.doubleValue, abs(i-0.25) < 1e-9 {
            l["interval_s"] = 0.125; json["learned"] = l
        }
        // Saved with A+ VN's first default pair (0.90 / 0.971, the "tinh chỉnh VN" one): the calibrated pair of 28/11/2026 applies.
        if var l = json["learned"] as? [String: Any], let w = (l["student_version_a_plus_vn_warn"] as? NSNumber)?.doubleValue,
           let dg = (l["student_version_a_plus_vn_danger"] as? NSNumber)?.doubleValue, abs(w-0.90) < 1e-9, abs(dg-learnedRiskDanger) < 1e-6 {
            l["student_version_a_plus_vn_warn"] = nil; l["student_version_a_plus_vn_danger"] = nil; json["learned"] = l
        }
        // Saved with R3's first pair (0.55 / 0.984): the pair recalibrated on dev on 1/12/2026 applies (saved values override defaults).
        if var l = json["learned"] as? [String: Any], let w = (l["student_version_r3_warn"] as? NSNumber)?.doubleValue,
           let dg = (l["student_version_r3_danger"] as? NSNumber)?.doubleValue, abs(w-0.55) < 1e-9, abs(dg-0.984) < 1e-9 {
            l["student_version_r3_warn"] = nil; l["student_version_r3_danger"] = nil; json["learned"] = l
        }
        var flatIn: [String: Double] = [:]
        for (section, keys) in [("ldw", s.ldw.json.keys), ("signs", s.signs.json.keys), ("learned", s.learnedJSON.keys), ("driver", s.driverJSON.keys), ("traj", s.trajJSON.keys), ("aeb", s.aebJSON.keys)] {
            guard let d = json[section] as? [String: Any] else { continue }
            for (k, v) in d {
                if section == "driver" && !keys.contains(k) { continue } // a band-policy value from an older file: no longer used
                guard keys.contains(k) else { throw ThresholdError(description: "Không có ngưỡng \(section).\(k)") }
                guard fieldByKey["\(section).\(k)"] != nil else { continue } // known but not editable: kept at default
                if let b = v as? Bool { flatIn["\(section).\(k)"] = b ? 1 : 0 } else if let n = v as? NSNumber { flatIn["\(section).\(k)"] = n.doubleValue }
                else { throw ThresholdError(description: "\(section).\(k) phải là số") }
            }
        }
        let base = s
        return try base.applying(base.flat.merging(flatIn) { _, new in new })
    }
}

struct AuditEntry: Codable, Equatable {
    struct Change: Codable, Equatable { let key: String; let old: Double; let new: Double }
    let who: String
    let when: String
    let action: String   // apply, reset, import
    let changes: [Change]
}
