extends SceneTree

var actions: Array[String] = []
var failures := 0

class FaceTarget extends Node3D:
	var _bs_map := {"jawOpen": [], "eyeBlinkLeft": [], "mouthFunnel": []}
	var received := {}
	func _set_blendshape(name: String, value: float) -> void:
		received[name] = value


func check(condition: bool, name: String) -> void:
	if not condition:
		failures += 1
		push_error(name)
	else:
		print("PASS ", name)


func control() -> Node3D:
	var node: Node3D = load("res://scenes/hand_controls.gd").new()
	node.set("_states", [node.call("_new_state"), node.call("_new_state")])
	node.connect("action_requested", func(action: String): actions.append(action))
	return node


func sample(node: Node3D, hand: int, kind: String, at: float, valid: bool = true) -> void:
	node.set("_clock", at)
	node.call("_advance_hand", hand, kind, valid)


func _init() -> void:
	var exports := ConfigFile.new()
	check(exports.load("res://export_presets.cfg") == OK and exports.has_section("preset.0.options") and exports.has_section("preset.1.options"), "each platform preset has its own export options")
	check(exports.get_value("preset.0.options", "package/unique_name", "") == "com.agilelens.mhswanlive.aura" and exports.get_value("preset.1.options", "package/unique_name", "") == "com.agilelens.mhswanlive.hands", "Aura and Swan export the intended distinct package identities")
	var node := control()
	sample(node, 1, "", 0.0)
	sample(node, 1, "index", 0.1)
	sample(node, 1, "", 0.3)
	check(actions == ["next_mode"], "right index tap selects next mode once")
	node.free()
	actions.clear()
	node = control()
	sample(node, 0, "", 0.0)
	sample(node, 0, "index", 0.1)
	sample(node, 0, "", 0.3)
	check(actions == ["previous_mode"], "left index tap selects previous mode")
	node.free()
	actions.clear()
	node = control()
	sample(node, 1, "", 0.0)
	sample(node, 1, "index", 0.1)
	sample(node, 1, "index", 1.01)
	sample(node, 1, "index", 1.4)
	sample(node, 1, "", 1.5)
	check(bool(node.get("menu_open")) and actions.is_empty(), "held pinch opens menu without also cycling a mode")
	node.free()
	actions.clear()
	node = control()
	sample(node, 1, "", 0.0)
	sample(node, 1, "index", 0.1)
	sample(node, 1, "", 0.3, false)
	sample(node, 1, "index", 0.5)
	sample(node, 1, "", 0.7)
	check(actions.is_empty(), "tracking loss and resuming with closed fingers cannot activate a control")
	node.free()
	node = control()
	sample(node, 1, "", 0.0)
	sample(node, 1, "middle", 0.1)
	sample(node, 1, "", 0.3)
	check(actions == ["mode_b"], "right middle pinch directly selects microphone and head mirror")
	node.free()
	actions.clear()
	node = control()
	sample(node, 1, "", 0.0)
	sample(node, 1, "index", 0.1)
	node.call("set_input_active", false)
	sample(node, 1, "", 0.4)
	check(actions.is_empty(), "focus loss cancels an in-progress pinch")
	node.free()
	actions.clear()
	node = control()
	node.set("menu_open", true)
	node.set("_hover", 1)
	sample(node, 1, "", 0.0)
	sample(node, 1, "index", 0.1)
	node.set("_hover", 0)
	sample(node, 1, "", 0.3)
	check(actions.is_empty(), "moving the head to another button while pinching does not click it")
	node.free()
	# Match the actual Godot face enum, not a prefix that maps zero expressions.
	check("FT_JAW_OPEN" in ClassDB.class_get_enum_constants("XRFaceTracker", "BlendShapeEntry"), "actual face enum includes FT_JAW_OPEN")
	var script = load("res://scenes/vr.gd")
	var valid_harness: bool = script != null and script.can_instantiate()
	check(valid_harness, "the complete VR harness compiles")
	if valid_harness:
		var harness = script.new()
		harness.set("_mirror_on", false)
		var neutral: Vector3 = harness.call("_reflected_gaze_direction", Basis.IDENTITY)
		var right: Vector3 = harness.call("_reflected_gaze_direction", Basis.from_euler(Vector3(0, 0.3, 0)))
		var left: Vector3 = harness.call("_reflected_gaze_direction", Basis.from_euler(Vector3(0, -0.3, 0)))
		check(neutral.is_equal_approx(Vector3.FORWARD), "neutral eye gaze stays straight ahead")
		check(right.x * left.x < 0 and absf(right.x) > 0.1, "left and right eye input produce distinct mirrored target directions")
		var target := FaceTarget.new()
		harness.set("_rel", target)
		harness.set("_variant_face", "tracker")
		var face := XRFaceTracker.new()
		face.name = "/user/face_tracker"
		face.set_blend_shape(XRFaceTracker.FT_JAW_OPEN, 0.6)
		face.set_blend_shape(XRFaceTracker.FT_EYE_CLOSED_LEFT, 0.8)
		for idx in [XRFaceTracker.FT_LIP_FUNNEL_UPPER_LEFT, XRFaceTracker.FT_LIP_FUNNEL_UPPER_RIGHT, XRFaceTracker.FT_LIP_FUNNEL_LOWER_LEFT, XRFaceTracker.FT_LIP_FUNNEL_LOWER_RIGHT]:
			face.set_blend_shape(idx, 0.4)
		XRServer.add_tracker(face)
		print("FACE_TEST_REGISTER:", face.name, " type=", face.type, " trackers=", XRServer.get_trackers(XRServer.TRACKER_FACE))
		harness.call("_try_bind_face")
		harness.call("_face_tick")
		check(is_equal_approx(float(target.received.get("jawOpen", -1.0)), 0.6), "Unified Expressions jaw reaches ARKit jawOpen")
		check(is_equal_approx(float(target.received.get("eyeBlinkLeft", -1.0)), 0.8), "eye-closed expression reaches ARKit blink")
		check(is_equal_approx(float(target.received.get("mouthFunnel", -1.0)), 0.4), "four lip quadrants combine into a mouth funnel")
		target.received.clear()
		harness.set("_variant_face", "voice")
		harness.call("_face_tick")
		check(target.received.is_empty(), "a face provider cannot override the selected microphone mode")
		XRServer.remove_tracker(face)
		target.free()
		harness.free()
	print("RESULT failures=", failures)
	quit(1 if failures else 0)
