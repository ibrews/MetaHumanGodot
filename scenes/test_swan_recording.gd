extends SceneTree
const Recorder = preload("res://scenes/swan_raw_recorder.gd")
var recorder = Recorder.new()
var began := 0
var costs := PackedInt64Array()
var frame := {"focused": true, "face_age_ms": 0, "face_upper_valid": true, "face_lower_valid": true, "eye_age_ms": 0, "eye_valid": true, "openness_left": 1.0, "openness_right": 1.0}

func _init() -> void:
	Engine.max_fps = 90
	var bd := PackedFloat32Array()
	bd.resize(52)
	var legacy := PackedFloat32Array()
	legacy.resize(72)
	frame["face_weights"] = bd
	frame["legacy_face_weights"] = legacy
	began = Time.get_ticks_msec()
	recorder.start(began)

func _process(_dt: float) -> bool:
	var now := Time.get_ticks_msec()
	frame.face_weights[50] = (sin(float(now - began) / 500.0) + 1.0) * 0.5
	var before := Time.get_ticks_usec()
	recorder.capture(frame, now)
	costs.append(Time.get_ticks_usec() - before)
	if now - began < 60000:
		return false
	recorder.finish()
	costs.sort()
	var report := {"elapsed_ms": now - began, "samples": recorder.samples, "dropped": recorder.dropped, "error": recorder.error, "capture_p99_us": costs[int(costs.size() * 0.99)], "capture_max_us": costs[-1], "path": ProjectSettings.globalize_path(recorder.path), "synthetic": true, "scope": "desktop raw recording only; no headset frame-time claim"}
	var ok: bool = recorder.error.is_empty() and recorder.dropped == 0 and recorder.samples >= 1200 and recorder.completed
	report["passed"] = ok
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("report="):
			var file := FileAccess.open(arg.trim_prefix("report="), FileAccess.WRITE)
			file.store_string(JSON.stringify(report, "  "))
	print("SWAN_RECORDING_RESULT ", JSON.stringify(report))
	quit(0 if ok else 1)
	return false
