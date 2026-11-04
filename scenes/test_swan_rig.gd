extends SceneTree
const Frame = preload("res://scenes/swan_tracking_frame.gd")
class Harness extends "res://scenes/vr.gd":
	var synthetic_audio := false
	var audio_phase := 0
	func _ready() -> void: pass
	func _process(dt: float) -> void:
		if _rel == null: return
		_mirror_tick()
		_eyes_tick()
		_face_tick()
		_blink_tick(dt)
		if synthetic_audio:
			var pcm := PackedVector2Array()
			for i in 1024:
				var value := sin(float(audio_phase) * TAU * 220.0 / 48000.0) * 0.2
				pcm.append(Vector2(value, value))
				audio_phase += 1
			_voice_process_pcm(pcm, dt)
			_voice_apply_shapes()
var failures := 0
var checks := 0
var results := []
var output := "user://swan-rig-evidence"

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error(label)
	else:
		print("PASS ", label)

func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("output="):
			output = arg.trim_prefix("output=")
	DirAccess.make_dir_recursive_absolute(output)
	call_deferred("run")

func run() -> void:
	root.size = Vector2i(1000, 1000)
	var world := Node3D.new()
	root.add_child(world)
	var model = load("res://scenes/release.tscn").instantiate()
	world.add_child(model)
	for i in 30: await process_frame
	model._set_body_anim(false)
	model._set_face_anim(false)
	model._set_color_cycle(false)
	model._hero_cam = false
	model._turntable = false
	model._intro_active = false
	model.p["eye_alive"] = false
	for layer in model.find_children("*", "CanvasLayer", true, false): layer.visible = false
	var h := Harness.new()
	world.add_child(h)
	h._rel = model
	h._variant_face = "tracker"
	h._quest_mobile_materials()
	var eye_frame: Array = model._eye_gaze_frame()
	var origin: Vector3 = eye_frame[0]
	var basis: Basis = eye_frame[1]
	var camera := Camera3D.new()
	world.add_child(camera)
	camera.global_position = origin + basis.z * 0.72 + Vector3.UP * 0.015
	camera.look_at(origin, Vector3.UP)
	camera.fov = 32
	camera.current = true
	h._xr_origin = XROrigin3D.new()
	world.add_child(h._xr_origin)
	h._xr_cam = XRCamera3D.new()
	h._xr_origin.add_child(h._xr_cam)
	h._xr_cam.global_transform = camera.global_transform
	camera.current = true
	h._setup_mirror()
	h._setup_eyes()
	model.p.eye_look_cam = false
	h._interactive_ready = false
	h._update_interactive(0.016)
	check(model.p.eye_look_cam, "interactive setup cannot disable the eye driver")
	check(model._bs_map.has("jawOpen") and model._bs_map.has("eyeBlinkLeft") and model._eye_bone_l >= 0, "real character has jaw, lid shapes and eye bones")
	var tracker := XRPositionalTracker.new()
	tracker.name = "/user/eyes_ext"
	tracker.type = XRServer.TRACKER_UNKNOWN
	XRServer.add_tracker(tracker)
	# Exercise the existing local audio inference with generated PCM, never a microphone.
	var neutral_eye: Quaternion
	for variant in ["before", "neutral", "look_left", "look_right", "wink_left", "wink_right", "blink", "jaw", "smile", "stale", "legacy_gaze", "legacy_jaw", "mic_fallback"]:
		h._clear_live_shapes()
		var weights := PackedFloat32Array()
		weights.resize(52)
		var yaw := 0.0
		if variant == "look_left": yaw = 0.32
		if variant == "look_right": yaw = -0.32
		if variant == "jaw" or variant == "before": weights[50] = 0.85
		if variant == "smile":
			weights[29] = 0.85; weights[30] = 0.85; weights[2] = 0.35
		var l := 0.0 if variant in ["wink_left", "blink", "before"] else 1.0
		var r := 0.0 if variant in ["wink_right", "blink", "before"] else 1.0
		h._native_frame = {"focused": true, "face_weights": weights, "face_upper_valid": true, "face_lower_valid": true, "face_age_ms": 0, "eye_valid": true, "eye_age_ms": 0, "openness_left": l, "openness_right": r}
		if variant == "before":
			# Reproduce the established baseline's unavailable native provider: no BD/PICO samples reach the rig.
			h._native_frame = {}
		if variant == "stale":
			h._native_frame.face_age_ms = 1000
			h._native_frame.eye_age_ms = 1000
		if variant == "legacy_gaze":
			h._native_frame.merge({"legacy_eye_age_ms": 0, "legacy_gaze_valid": true, "legacy_gaze_vectors": PackedFloat32Array([0.25, 0, -0.968, -0.25, 0, -0.968, 0, 0, -1])})
		if variant == "legacy_jaw":
			var legacy_weights := PackedFloat32Array()
			legacy_weights.resize(72)
			legacy_weights[7] = 0.85
			h._native_frame = {"focused": true, "legacy_face_weights": legacy_weights, "legacy_face_valid": true, "legacy_upper_valid": true, "legacy_lower_valid": true, "legacy_face_age_ms": 0}
		h._bd_shapes = Frame.face_shapes(h._native_frame)
		if variant == "mic_fallback":
			h._native_frame = {"focused": true, "eye_valid": true, "eye_age_ms": 0, "openness_left": 0.0, "openness_right": 1.0}
			h._bd_shapes = {}
			h.synthetic_audio = true
			await create_timer(0.2).timeout
		tracker.set_pose("default", Transform3D(h._xr_cam.global_basis * Basis(Vector3.UP, yaw), h._xr_cam.global_position), Vector3.ZERO, Vector3.ZERO, XRPose.XR_TRACKING_CONFIDENCE_HIGH)
		for i in 8:
			await process_frame
		await RenderingServer.frame_post_draw
		var pose: Quaternion = model._face_eye_skel.get_bone_pose_rotation(model._eye_bone_l)
		if variant == "neutral": neutral_eye = pose
		if variant in ["look_left", "look_right"]:
			check(pose.angle_to(neutral_eye) > 0.1, variant + " rotates actual eye bone")
		if variant == "jaw": check(float(model._bs_values.jawOpen) > 0.8, "jaw frame reaches real morph")
		if variant == "legacy_jaw": check(float(model._bs_values.jawOpen) > 0.8, "legacy PXR order reaches real jaw morph")
		if variant == "legacy_gaze": check(h._gaze_source == "PICO per-eye" and pose.angle_to(neutral_eye) > 0.1, "legacy head-relative gaze reaches actual eye bones")
		if variant == "wink_left": check(model._bs_values.eyeBlinkLeft == 1.0 and model._bs_values.eyeBlinkRight == 0.0, "independent wink reaches real lid morphs")
		if variant == "mic_fallback":
			check(h._mic_frames > 0 and float(model._bs_values.jawOpen) > 0.1, "synthetic PCM drives the existing local mic inference and real jaw")
			check(model._bs_values.eyeBlinkLeft == 1.0 and model._bs_values.eyeBlinkRight == 0.0, "mic fallback preserves independent real blink input")
		var image := root.get_texture().get_image()
		check(image.save_png(output.path_join(variant + ".png")) == OK, variant + " native render saved")
		results.append({"case": variant, "eye_rotation": [pose.x, pose.y, pose.z, pose.w], "jaw": model._bs_values.get("jawOpen", 0), "blink_left": model._bs_values.get("eyeBlinkLeft", 0), "blink_right": model._bs_values.get("eyeBlinkRight", 0), "synthetic": true})
	h.synthetic_audio = false
	h._native_frame = {}
	h._gaze_use_sensor = true
	h._toggle_look_at_me()
	h._eyes_tick()
	check(not h._gaze_live and model._gaze_target == h._gaze_node, "controller eye contact is labelled non-sensor and keeps the live target connected")
	h._toggle_look_at_me()
	h._eyes_tick()
	check(h._gaze_live and model._gaze_target == h._gaze_node, "controller can restore sensor gaze without losing the eye driver target")
	XRServer.remove_tracker(tracker)
	h._clear_live_shapes()
	h._native_frame = {"focused": true, "ext_gaze_extension": true, "pico_eye_extension": true, "bd_extension": false, "eye_created": true, "face_created": false, "eye_age_ms": 5, "face_age_ms": -1, "eye_sample_result": 0, "legacy_started": false}
	h._bd_shapes = {}
	h._variant = 0
	h._setup_tracking_status()
	h._eyes_tick()
	h._blink_tick(1.0)
	h._tracking_status_tick(1.0)
	var center: Vector3 = origin + h._mir_cf.x * 0.4 - Vector3.UP * 0.1
	camera.global_position = center + basis.z * 2.8
	camera.look_at(center, Vector3.UP)
	camera.fov = 45
	for i in 4: await process_frame
	await RenderingServer.frame_post_draw
	check(root.get_texture().get_image().save_png(output.path_join("status-panel.png")) == OK, "in-world provider status panel native render saved")
	var file := FileAccess.open(output.path_join("rig-results.json"), FileAccess.WRITE)
	file.store_string(JSON.stringify({"checks": checks, "failures": failures, "frames": results}, "  "))
	file.close()
	print("SWAN_RIG_RESULT checks=", checks, " failures=", failures, " output=", output)
	world.queue_free()
	await process_frame
	quit(1 if failures else 0)
