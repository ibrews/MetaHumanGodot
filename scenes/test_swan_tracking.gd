extends SceneTree
const Frame = preload("res://scenes/swan_tracking_frame.gd")
const Recorder = preload("res://scenes/swan_raw_recorder.gd")
var failures := 0
var checks := 0

class FaceTarget extends Node3D:
	var _bs_map := {}
	var _bs_values := {}
	var p := {"eye_look_cam": false, "eye_alive": true}
	func _set_blendshape(name: String, value: float) -> void:
		_bs_values[name] = value
	func _set_face_anim(_on: bool) -> void:
		pass

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error(label)
	else:
		print("PASS ", label)

func frame() -> Dictionary:
	var w := PackedFloat32Array()
	w.resize(52)
	return {"focused": true, "face_age_ms": 0, "face_upper_valid": true, "face_lower_valid": true, "face_weights": w}

func _init() -> void:
	call_deferred("run")

func run() -> void:
	check(Frame.BD_NAMES.size() == 52, "BD contract has 52 slots")
	for i in 52:
		var f := frame()
		f.face_weights[i] = 0.75
		var mapped: Dictionary = Frame.bd_shapes(f)
		check(is_equal_approx(mapped.get(Frame.BD_NAMES[i], -1.0), 0.75), "BD impulse %s -> %s" % [i, Frame.BD_NAMES[i]])
	var f := frame()
	f.face_weights[50] = 0.8
	f.face_weights[5] = 1.0
	f.face_weights[12] = 0.2
	f.face_weights[7] = 0.35
	var mapped: Dictionary = Frame.bd_shapes(f)
	check(is_equal_approx(mapped.jawOpen, 0.8) and is_equal_approx(mapped.eyeLookInLeft, 0.35), "BD jaw index 50 never uses legacy PXR index 7")
	f.face_lower_valid = false
	check(not Frame.bd_shapes(f).has("jawOpen") and Frame.bd_shapes(f).has("eyeBlinkLeft"), "partial validity keeps upper face and rejects lower face")
	f.face_upper_valid = false
	check(Frame.bd_shapes(f).is_empty(), "both invalid never drive face")
	f = frame()
	f.face_age_ms = 251
	check(Frame.bd_shapes(f).is_empty(), "stale packet rejected")
	f.face_age_ms = -1
	check(Frame.bd_shapes(f).is_empty(), "never sampled rejected")
	f.face_age_ms = 0
	f.focused = false
	check(Frame.bd_shapes(f).is_empty(), "focus loss rejects samples")
	f = frame()
	f.face_weights[0] = NAN
	check(Frame.bd_shapes(f).is_empty(), "NaN rejects whole frame")
	f = frame()
	f.face_weights.resize(51)
	check(Frame.bd_shapes(f).is_empty(), "wrong array length rejected")
	f = frame()
	f.face_weights[50] = 1.7
	check(Frame.bd_shapes(f).jawOpen == 1.0, "weights clamp to rig range")
	f.merge({"eye_age_ms": 0, "eye_valid": true, "openness_left": 0.0, "openness_right": 1.0})
	var blink: Dictionary = Frame.sensor_blinks(f, mapped)
	check(blink.left == 1.0 and blink.right == 0.0 and blink.source == "PICO openness", "per-eye openness inverted, sensor wins over BD")
	f.eye_valid = false
	check(Frame.sensor_blinks(f, mapped).source == "face camera", "BD blink fallback")
	check(Frame.sensor_blinks(f, {}).is_empty(), "tracking dropout is never a blink")
	var legacy := {"focused": true, "legacy_face_valid": true, "legacy_upper_valid": true, "legacy_lower_valid": true, "legacy_face_age_ms": 0, "legacy_face_weights": PackedFloat32Array()}
	legacy.legacy_face_weights.resize(72)
	for i in 52:
		legacy.legacy_face_weights.fill(0.0)
		legacy.legacy_face_weights[i] = 0.6
		check(is_equal_approx(Frame.legacy_shapes(legacy).get(Frame.PXR_NAMES[i], -1), 0.6), "PXR impulse %s -> %s" % [i, Frame.PXR_NAMES[i]])
	legacy.legacy_face_weights.fill(0.0)
	legacy.legacy_face_weights[7] = 0.9
	legacy.legacy_face_weights[50] = 0.3
	check(is_equal_approx(Frame.legacy_shapes(legacy).jawOpen, 0.9) and is_equal_approx(Frame.legacy_shapes(legacy).mouthLowerDownLeft, 0.3), "legacy PXR and BD orders cannot be interchanged")
	legacy.legacy_face_valid = false
	check(Frame.legacy_shapes(legacy).is_empty(), "legacy camera validity required")
	legacy.merge({"legacy_eye_age_ms": 0, "legacy_gaze_valid": true, "legacy_gaze_vectors": PackedFloat32Array([0.2, 0, -0.98, -0.1, 0, -0.99, 0, 0, -1])})
	check(Frame.legacy_gaze(legacy).size() == 2, "valid head-relative per-eye directions accepted")
	legacy.legacy_eye_age_ms = 251
	check(Frame.legacy_gaze(legacy).is_empty(), "stale per-eye direction rejected")
	legacy.legacy_face_valid = true
	f = frame()
	f.face_lower_valid = false
	f.face_weights[5] = 0.4
	var mixed := legacy.duplicate(true)
	mixed.merge(f, true)
	var combined := Frame.face_shapes(mixed)
	check(is_equal_approx(combined.jawOpen, 0.9) and is_equal_approx(combined.eyeBlinkLeft, 0.4), "legacy lower face fills an invalid modern channel while valid BD upper face wins")
	var h = load("res://scenes/vr.gd").new()
	var target := FaceTarget.new()
	h._rel = target
	h._native_frame = frame()
	h._native_frame.face_weights[50] = 0.7
	h._bd_shapes = Frame.bd_shapes(h._native_frame)
	h._variant_face = "tracker"
	h._face_tick()
	check(is_equal_approx(target._bs_values.jawOpen, 0.7), "native frame reaches existing rig setter")
	check(not h._mouth_uses_voice(), "valid real lower face suppresses mic")
	h._bd_shapes = {}
	check(h._mouth_uses_voice(), "missing face automatically selects existing local mic")
	h._variant_face = "voice"
	h._bd_shapes = Frame.bd_shapes(h._native_frame)
	target._bs_values.clear()
	h._face_tick()
	check(target._bs_values.is_empty() and h._mouth_uses_voice(), "explicit voice selection cannot be overwritten by camera face")
	h._native_frame.merge({"eye_age_ms": 0, "eye_valid": true, "openness_left": 0.0, "openness_right": 1.0})
	h._blink_tick(1.0 / 90)
	check(target._bs_values.eyeBlinkLeft == 1.0 and target._bs_values.eyeBlinkRight == 0.0, "real blink remains independent of voice mouth")
	h._native_frame = {}
	h._bd_shapes = {}
	h._blink_tick(1.0)
	check(h._blink_src == "unavailable" and target._bs_values.eyeBlinkLeft == 0.0, "stale blink releases lids instead of holding shut")
	h.free()
	target.free()
	var recorder = Recorder.new()
	recorder.start(1000)
	var recorded_path: String = recorder.path
	for i in 120:
		recorder.capture({"jaw": float(i) / 120}, 1000 + i * 34)
	recorder.capture({}, 61000)
	recorder.finish()
	check(recorder.samples == 120 and recorder.dropped == 0, "bounded recorder retains synthetic samples")
	var text := FileAccess.get_file_as_string(recorded_path)
	var lines := text.strip_edges().split("\n")
	check(lines.size() == 122 and JSON.parse_string(lines[-1]).end, "raw recording has schema, ordered frames and completed footer")
	check(JSON.parse_string(lines[1]).elapsed_ms == 0 and JSON.parse_string(lines[120]).elapsed_ms == 4046, "recording retains sample timing")
	check(Engine.has_singleton("SwanTracking"), "compiled native bridge loads on desktop")
	if Engine.has_singleton("SwanTracking"):
		var state: Dictionary = Engine.get_singleton("SwanTracking").get_snapshot()
		check(not state.face_created and not state.eye_created and state.face_age_ms == -1, "no-runtime bridge reports no samples honestly")
		Engine.get_singleton("SwanTracking").request_legacy_gaze()
		check(Engine.get_singleton("SwanTracking").get_snapshot().legacy_gaze_requested, "missing EXT poses can request the native compatibility probe")
	var cfg := ConfigFile.new()
	cfg.load("res://export_presets.cfg")
	check(cfg.get_value("preset.2.options", "package/unique_name") == "com.agilelens.mhswanlive.faceeye", "test APK has new package id")
	check(not cfg.get_value("preset.2.options", "permissions/internet", true), "test build cannot send face data over network")
	print("SWAN_TEST_RESULT checks=", checks, " failures=", failures)
	quit(1 if failures else 0)
