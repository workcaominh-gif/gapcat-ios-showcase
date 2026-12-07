import Foundation

// TEMPORARY (owner, 3/12/2026: "lets temporarily remove all FCW from the app").
// One switch for the whole learned collision warning (FCW): the model packages, their loading, the 8 fps window feed, the
// launch warm-up step, the self-checks, the driver's settings and the "Cảnh báo va chạm: tắt" pill.
// Everything else (LDW, speed limit and signs, openpilot ribbon, lead and following distance, landmarks, parking, the cat,
// trip log, library playback, the start gate) runs without it.
// Back on (4/12/2026) for the small-model test build: the models are the ones in the bundled manifest
// (Models/FCW/fcw_models_manifest.json, ios/tools/fcw_bundle_models.py, docs/FCW_SMALL_MODELS_STATE.md). The four old ViT-S packages stay
// out of the app (models_offapp/ios). With no model bundled the pill says "Cảnh báo chưa hoạt động" and nothing crashes.
enum FCWFeature {
    static let enabled = true
    // The pill / readiness text while the feature is off (plain, one fact).
    static let offText = "Cảnh báo va chạm: tắt"
    static let offTempNote = "Tạm tắt"
}
