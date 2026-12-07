# Alarm gate (rule-based filter on the learned alarm)

The learned collision model's risk alone fires too many false alarms. The gate also uses what the app already has: ego speed,
distance to the nearest object ahead in or near the ego path, closing speed and TTC, and (optional) the live 3-D map of the
ego corridor. It can only LOWER the learned level, or add one geometric emergency. It warns only; nothing controls the car.

Code: `DistanceCamera/AlarmGate.swift` (pure, deterministic, Foundation-only). Tests: `tests/alarmgate/main.swift` (run by `tests/run_all.sh`).

## Where it hooks in
`AlertPipeline.process`, right after `LearnedGate.level(...)` (the acceleration gate) and before `fcwGraded` is built.
The learned event's severity is replaced by the lower of (acceleration gate, alarm gate). The geometric emergency is appended
to `fcwGraded` as source `alarm_gate_emergency`. Each frame is logged in the frame record under `alarmGate`
(raw / level / reason / distance / ttc / closing / speed), counted in `metrics.suppressed["alarm_gate_<reason>"]`, and kept in the
ring buffer `AlarmGateLog.shared` (last 400 decisions).

## Inputs per frame
- learned risk (and the warn / danger thresholds of the selected model), ego speed in m/s (`speedKmh / 3.6`; unknown = treated as moving),
- nearest tracked object ahead that is in the corridor, a cut-in / pending candidate, or within `nearPathMargin` of the corridor edge
  (`AlarmGateObject.nearest`, uses `InPathGate` status and `corridorCentre`): distance, lateral offset, in-path flag,
- closing speed from the last 1.0 s of that object's distance history (tracker `vz` is used only while the history is < 0.3 s),
- TTC = distance / closing speed (closing > 0.05 m/s).

## Rules (all values in `AlarmGateConfig`)
1. Ego speed < `slowSpeed` 2.5 m/s: no warn / danger from the learned model unless TTC < `slowTTC` 1.0 s (also in the fallback).
2. Warn: risk >= warn AND an object in/near the path within `warnRange` 40 m OR TTC < `warnTTC` 4 s; the candidate must hold for
   `holdEvaluations` 2 evaluations AND `holdSeconds` 0.4 s (the learned risk updates a few times a second, so 2 frames alone would be ~0.1 s).
   Path known but nothing near it: **no longer suppressed** (changed 1/12/2026, external review item 5: no detected object is not evidence of a clear road, a bike can be missed). The model's level passes (`no_object_unverified`); only the 3-D map's positive evidence (rule 6, when the map switch is on) may veto it.
3. Danger: risk >= danger AND (TTC < `dangerTTC` 2.5 s OR distance < `headwaySeconds` 1.0 s x ego speed with closing > 0), else
   downgraded to warn. Geometric emergency, regardless of risk (also with no learned model running): TTC < `emergencyTTC` 1.2 s,
   object in path, ego speed > `emergencySpeed` 5 m/s: danger at once (no hold).
4. Cooldown: once an alarm has ended, the same (or a lower) level cannot start again for `cooldownSeconds` 3 s; escalation warn -> danger is allowed.
   An alarm is sustained while its conditions hold (the border stays); a dropout shorter than `releaseSeconds` 0.5 s does not end it.
5. No path / object data this frame (`pathKnown` false: no tracked objects and no confident corridor): learned risk with rule 1 and the hold only.

## The 3-D map (rules 6 and 7, added 30/11/2026)
Not fused into the learned score (joint fusion lowered the Nexar test score 0.907 -> 0.892): a gate beside it.

Source: `WorldMap/LiveWorldMap.swift` runs the front-camera occupancy model on its own queue, 2 maps/s on the High tier
(1/s on Medium or when the phone is "serious"; off on Low or "critical"), and reuses the newest map in between.
`WorldMap/WorldCorridor.swift` reduces each map to the +-2 m corridor, one row per 0.5 m out to 30 m: blocked share per band
(0-5 / 5-10 / 10-20 / 20-30 m), nearest half-blocked row (4+ of its 8 cells), its change over the last ~1 s (closing), and the
distance with no obstacle cell at all in ANY map of the last 1.2 s ("clear").

6. Veto: the model wants warn or danger and the corridor is clear to max(10 m, 2.5 s x speed) -> suppressed (`world_clear`).
   Any doubt keeps the alarm; the log says which: `stale` (map older than 1.2 s), `camera_unsure` (horizon not measured or odd
   geometry), `tracker_close` (the box tracker has an in-path object with TTC < 2.5 s), `beyond_range` (needs more than 30 m:
   above 12 m/s = 43 km/h; unknown speed needs all 30 m), `blocked`, `few_maps` (fewer than 2), `unseen` (the model put
   something, road included, in under half of the cells from 5 m to the needed distance). Never against the geometric emergency.
7. Confirm: the model wants danger, the nearest blocked row is within 10 m and coming closer at >= 1.5 m/s -> danger passes
   (`world_confirm`), also without a box-tracker TTC. Rule 1 (crawling), the hold and the cooldown still apply; the map never
   raises a warn to danger or alarms on its own, and the acceleration gate before this one can still lower the level.

Review on the phone: `Documents/WorldMap/gate.log` (a line whenever the model or the gate wants something and it changes, with
`without_map` = what the same gate would have done with no map), `live.log` (every 10 s: frame, detector, learned model and map
times, thermal state, battery). The same fields are in the frame records (`alarmGate.map`) and `AlarmGateLog`. The engineer
view shows the small live map. Toggle: Settings -> Cảnh báo, "Dùng bản đồ 3D để lọc cảnh báo" (`worldGateEnabled`, **default OFF since 1/12/2026**; while off and a map is running, `gate.log` lines carry `shadow=levelN:<map answer>:<reason>` = what the gate would have done with the map, no alarm is changed;
acts only while the gate's own switch is on).

### Measured offline (`tools/world_gate_eval/run.sh`, results-nexar-*.json)
Nexar test clips (crash or near miss just after the clip ends, or ordinary driving), the last 4 maps of each, same Swift
corridor and rules as the app, one assumed camera (71.6 deg, horizon 55 %). The confirm threshold (4 cells) was chosen on
the public half; the private half was not used to choose anything.

| Share of clips where the rule would apply | public: crash (334) | public: normal (333) | private: crash (338) | private: normal (339) |
|---|---|---|---|---|
| veto, ego 3 m/s (last map) | 3.3 % | 14.1 % | 3.0 % | 19.5 % |
| veto, ego 8 m/s | 1.8 % | 7.5 % | 1.2 % | 12.1 % |
| veto, ego 12 m/s | 0.6 % | 5.7 % | 0.0 % | 7.1 % |
| veto, 3 m/s, any of the last 3 maps | 8.7 % | 21.9 % | 8.0 % | 30.7 % |
| veto, 8 m/s, any of the last 3 maps | 4.8 % | 14.7 % | 4.7 % | 20.1 % |
| confirm, any of the last 3 maps | 29.9 % | 18.6 % | 31.7 % | 13.9 % |

So the veto removes more false alarms than due ones, but **it does silence some due warnings**, and most ordinary clips are
not "clear" (traffic within 10 m), so it removes only a part of the false alarms. These are the rules alone: they count
every clip, not only those where the learned model wants to warn, and ignore the `tracker_close` guard. Not covered: a
vehicle or motorbike entering from the side while the corridor is still clear (rule 6 sees only the corridor as it is now),
Vietnamese roads, a live phone mount.

Full pipeline replayed (Simulator, `--replay-pace every --replay-speed 30`, camera set per clip; `replay_stats.py`): six
Nexar crash clips kept every alarm frame for frame with the map on (veto answers `blocked` / `tracker_close`); the four
bundled Vietnamese clips never had a model alarm, so nothing could be vetoed. Without a trusted camera (a replay of an
unknown file) every answer was `camera_unsure`.

## Setting
`AlarmGateSettings.enabled` (UserDefaults key `alarmGateEnabled`, default ON; off = the old behaviour). Label for the toggle:
"Lọc cảnh báo theo tốc độ & khoảng cách". The toggle ROW is not in the settings view yet (the UI redesign owns the view files); add
`Toggle(..., isOn: Binding(get: { AlarmGateSettings.enabled }, set: { AlarmGateSettings.enabled = $0 }))`.

## Limits
- Constants are the owner's first guesses; no offline validation set has speed + path + distance together, so false-alarm reduction
  and missed-alarm cost are not measured. Review drives through `alarmGate` in the frame records.
- Distance and closing speed come from the monocular world tracker; they are noisy. TTC from a 0.3-1.0 s history can jump.
- "Nothing near the path" suppresses warnings whenever the tracker is alive; an object the model sees but the tracker misses (small, dark,
  pedestrian) is therefore silenced. If that shows up in drives, set that case to fallback instead.
- GPS speed lags and is poor in tunnels / between buildings; unknown speed is treated as moving (rule 1 off).
