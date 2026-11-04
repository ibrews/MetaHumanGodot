extends Node3D
## Controller-free controls. Read optical hand joints directly, independently of
## controller actions and of whether a display mode draws hands.
signal action_requested(action: String)

const HOLD_SECONDS := 0.9
const MIN_TAP := 0.06
const COOLDOWN := 0.35
const PINCH_CLOSE := 0.028
const PINCH_OPEN := 0.045
const ACTIONS := [
	["mode_a", "A  Auto live face"], ["mode_b", "B  Voice + mirror"],
	["mode_c", "C  Performance"], ["mode_d", "D  Voice + eye contact"],
	["character", "Swap character"], ["recenter", "Recenter mirror"],
	["mirror", "Head mirror on/off"], ["eyes", "Gaze / eye contact"],
	["quality", "Next quality"], ["lighting", "Lighting on/off"],
	["body", "Body idle on/off"], ["shadows", "Shadows on/off"],
	["info", "Info on/off"], ["microphone", "Enable / retry microphone"],
	["record", "Record 60s raw values"], ["close", "Close controls"],
]

var host: Node
var camera: Camera3D
var menu_open := false
var _clock := 0.0
var _states: Array = []
var _cooldown_until := 0.0
var _panel: Node3D
var _status: Label3D
var _hint: Label3D
var _reticle: MeshInstance3D
var _buttons: Array = []
var _hover := -1
var _status_clock := 0.0
var _focused := true


func _ready() -> void:
	_states = [_new_state(), _new_state()]
	_build_panel()
	print("[hands-ui] v2: index tap cycles; index hold opens controls; right middle tap selects voice; left middle tap swaps character")


func _new_state() -> Dictionary:
	return {"kind": "", "start": 0.0, "consumed": false, "armed": false, "button": -1}


func _process(dt: float) -> void:
	_clock += dt
	if not _focused:
		return
	_update_hover()
	for hand in 2:
		_sample_hand(hand)
	_status_clock += dt
	if _status_clock >= 0.5 and _status != null:
		_status_clock = 0.0
		_status.text = host.call("_controls_status") if host != null else ""


func _sample_hand(hand: int) -> void:
	var tracker := XRServer.get_tracker("/user/hand_tracker/left" if hand == 0 else "/user/hand_tracker/right") as XRHandTracker
	if tracker == null or not tracker.has_tracking_data:
		_advance_hand(hand, "", false)
		return
	if tracker.hand_tracking_source == XRHandTracker.HAND_TRACKING_SOURCE_CONTROLLER:
		_advance_hand(hand, "", false)
		return
	for joint in [XRHandTracker.HAND_JOINT_THUMB_TIP, XRHandTracker.HAND_JOINT_INDEX_FINGER_TIP, XRHandTracker.HAND_JOINT_MIDDLE_FINGER_TIP]:
		if not (tracker.get_hand_joint_flags(joint) & XRHandTracker.HAND_JOINT_FLAG_POSITION_VALID):
			_advance_hand(hand, "", false)
			return
	var thumb := tracker.get_hand_joint_transform(XRHandTracker.HAND_JOINT_THUMB_TIP).origin
	var index := thumb.distance_to(tracker.get_hand_joint_transform(XRHandTracker.HAND_JOINT_INDEX_FINGER_TIP).origin)
	var middle := thumb.distance_to(tracker.get_hand_joint_transform(XRHandTracker.HAND_JOINT_MIDDLE_FINGER_TIP).origin)
	var current: String = _states[hand]["kind"]
	var kind := ""
	# Hysteresis prevents noisy tips from becoming repeated taps. Select only one
	# finger, and require separation to avoid interpreting a relaxed fist as a pinch.
	if current == "index" and index < PINCH_OPEN:
		kind = "index"
	elif current == "middle" and middle < PINCH_OPEN:
		kind = "middle"
	elif index < PINCH_CLOSE and middle - index > 0.008:
		kind = "index"
	elif middle < PINCH_CLOSE and index - middle > 0.008:
		kind = "middle"
	_advance_hand(hand, kind, true)


func _advance_hand(hand: int, kind: String, valid: bool) -> void:
	var s: Dictionary = _states[hand]
	if not valid:
		# Tracking loss cancels a gesture; it is never a release/click.
		_states[hand] = _new_state()
		return
	if not s["armed"]:
		if kind == "":
			s["armed"] = true
		return
	if s["kind"] == "":
		if kind != "" and _clock >= _cooldown_until:
			s["kind"] = kind
			s["start"] = _clock
			s["consumed"] = false
			s["button"] = _hover if menu_open else -1
		return
	var duration: float = _clock - float(s["start"])
	if kind == s["kind"]:
		if kind == "index" and not s["consumed"] and duration >= HOLD_SECONDS:
			s["consumed"] = true
			set_menu_open(not menu_open)
			_cooldown_until = _clock + COOLDOWN
		return
	# A direct change from index to middle is ambiguous; require an open hand.
	if kind != "":
		_states[hand] = _new_state()
		return
	if not s["consumed"] and duration >= MIN_TAP and _clock >= _cooldown_until:
		var action := ""
		if menu_open:
			if s["kind"] == "index" and int(s["button"]) >= 0 and int(s["button"]) == _hover:
				action = String(ACTIONS[_hover][0])
		elif s["kind"] == "index":
			action = "next_mode" if hand == 1 else "previous_mode"
		elif s["kind"] == "middle":
			action = "mode_b" if hand == 1 else "character"
		if action != "":
			_cooldown_until = _clock + COOLDOWN
			if action == "close":
				set_menu_open(false)
			else:
				action_requested.emit(action)
				print("[hands-ui] action=", action)
	s["kind"] = ""
	s["consumed"] = false
	s["button"] = -1


func set_menu_open(on: bool) -> void:
	menu_open = on
	if _panel == null:
		return
	_panel.visible = on
	if on and camera != null:
		_panel.global_position = camera.global_position - camera.global_basis.z * 1.05 - camera.global_basis.y * 0.12
		_panel.look_at(camera.global_position, Vector3.UP, true)
	_hover = -1
	print("[hands-ui] controls ", "open" if on else "closed")


func set_input_active(active: bool) -> void:
	_focused = active
	_states = [_new_state(), _new_state()]
	if not active and menu_open:
		set_menu_open(false)


func _label(text: String, at: Vector3, size: int = 32) -> Label3D:
	var label := Label3D.new()
	label.text = text
	label.font_size = size
	label.pixel_size = 0.001
	label.outline_size = 6
	label.no_depth_test = true
	label.render_priority = 3
	label.position = at
	_panel.add_child(label)
	return label


func _material(color: Color, priority: int = 0) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = color
	material.no_depth_test = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.render_priority = priority
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	return material


func _build_panel() -> void:
	_panel = Node3D.new()
	_panel.name = "HandsControls"
	add_child(_panel)
	var back := MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = Vector2(0.94, 1.02)
	back.mesh = quad
	back.material_override = _material(Color(0.025, 0.045, 0.09))
	_panel.add_child(back)
	_label("CONTROLS  ·  HANDS v2", Vector3(0, 0.46, 0.006), 35)
	_status = _label("", Vector3(0, 0.375, 0.006), 21)
	for i in ACTIONS.size():
		var col := i % 2
		var row := i / 2
		var center := Vector2(-0.225 + col * 0.45, 0.27 - row * 0.085)
		var rect := Rect2(center - Vector2(0.212, 0.035), Vector2(0.424, 0.07))
		var plate := MeshInstance3D.new()
		var mesh := QuadMesh.new()
		mesh.size = rect.size
		plate.mesh = mesh
		plate.position = Vector3(center.x, center.y, 0.003)
		plate.material_override = _material(Color(0.08, 0.15, 0.25), 2)
		_panel.add_child(plate)
		_label(String(ACTIONS[i][1]), Vector3(center.x, center.y, 0.008), 22)
		_buttons.append({"rect": rect, "mesh": plate})
	_hint = _label("Look with your HEAD at a button, then index-pinch and release.\nHold either index pinch 0.9 s to open / close.", Vector3(0, -0.44, 0.008), 20)
	_reticle = MeshInstance3D.new()
	var dot := SphereMesh.new()
	dot.radius = 0.006
	dot.height = 0.012
	_reticle.mesh = dot
	_reticle.material_override = _material(Color(0.1, 1.0, 0.75), 4)
	_panel.add_child(_reticle)
	_panel.visible = false


func _update_hover() -> void:
	_hover = -1
	if not menu_open or camera == null or _panel == null:
		return
	var plane := Plane(_panel.global_basis.z, _panel.global_position)
	var hit = plane.intersects_ray(camera.global_position, -camera.global_basis.z)
	_reticle.visible = hit != null
	if hit != null:
		var local := _panel.to_local(hit)
		_reticle.position = Vector3(local.x, local.y, 0.018)
		for i in _buttons.size():
			if (_buttons[i]["rect"] as Rect2).has_point(Vector2(local.x, local.y)):
				_hover = i
	for i in _buttons.size():
		var mesh := _buttons[i]["mesh"] as MeshInstance3D
		var mat := mesh.material_override as StandardMaterial3D
		mat.albedo_color = Color(0.08, 0.5, 0.42) if i == _hover else Color(0.08, 0.15, 0.25)
