# Flat (non-XR) viewer for the shipped MetaHuman — the fallback if the XR build misbehaves,
# and the only way to see this character on device without wearing the headset (PICO pauses
# the XR session when the headset is off, so an xr_mode=1 build renders nothing off-head).
#
# Same release.tscn, same assets, same materials, same Mobile renderer as the XR app. The one
# thing it does NOT exercise is stereo submission and real tracker input.
extends Node3D

const ORBIT_SPEED := 0.18        # rad/s — slow turntable so the hair cards read in motion
const ORBIT_DIST := 0.62
const SHOT_FRAME := 320          # single verification capture, then it just runs

var _rel: Node
var _vr
var _cam: Camera3D
var _head_w := Vector3.ZERO
var _framed := false
var _shot := false
var _n := 0
var _t := 0.0


func _find(node: Node, type: String, out: Array) -> void:
	if node.is_class(type):
		out.append(node)
	for c in node.get_children():
		_find(c, type, out)


func _ready() -> void:
	# After release.gd's own _process, so nothing this does is overwritten mid-frame.
	process_priority = 200
	print("[flat] booting release.tscn")
	_rel = load("res://scenes/release.tscn").instantiate()
	add_child(_rel)
	_cam = Camera3D.new()
	add_child(_cam)
	var key := DirectionalLight3D.new()
	key.rotation_degrees = Vector3(-28, 20, 0)
	key.light_energy = 1.3
	add_child(key)


func _process(dt: float) -> void:
	_n += 1

	# release.gd wires its custom skin/hair/eye ShaderMaterials synchronously in its own _ready,
	# but those shaders are STUBS that never sample alpha on the Mobile renderer — hair renders
	# as solid white ribbons until they're swapped for StandardMaterial3D. vr.gd owns that
	# conversion; reuse it rather than duplicating the recipe.
	if _n == 200:
		_vr = load("res://scenes/vr.gd").new()
		_vr._rel = _rel
		_vr._quest_mobile_materials()
		if _rel.has_method("_set_face_anim"):
			_rel.call("_set_face_anim", true)
		if _rel.has_method("_set_body_anim"):
			_rel.call("_set_body_anim", true)
		print("[flat] materials swapped, face + body anim on")

	if _n == 240 and not _framed:
		var sk: Array = []
		_find(_rel, "Skeleton3D", sk)
		var best: Skeleton3D = null
		for s in sk:
			if best == null or (s as Skeleton3D).get_bone_count() > best.get_bone_count():
				best = s
		if best == null:
			print("[flat] NO SKELETON")
			return
		var hb := best.find_bone("head")
		_head_w = best.global_transform * best.get_bone_global_pose(hb).origin \
			if hb >= 0 else best.global_transform.origin
		_framed = true
		# release.tscn ships the desktop look-dev UI (orbit sliders + ARKit panel). This is a
		# viewer, not the tool, so hide it -- the XR app is the interactive one.
		for c in _rel.find_children("*", "CanvasItem", true, false):
			(c as CanvasItem).visible = false
		_cam.fov = 38.0
		_cam.current = true
		print("[flat] framed head at ", _head_w, " bones=", best.get_bone_count())

	if _framed:
		# Start at the character's front (world -X, established by an 8-view orbit probe) and
		# drift slowly around it.
		_t += dt * ORBIT_SPEED
		var a := PI * 1.5 + _t
		_cam.global_position = _head_w + Vector3(sin(a), 0.0, cos(a)) * ORBIT_DIST \
			+ Vector3(0, 0.03, 0)
		_cam.look_at(_head_w, Vector3.UP)

	if _n == SHOT_FRAME and not _shot:
		_shot = true
		get_viewport().get_texture().get_image().save_png("user://flat_shot.png")
		print("[flat] shot saved  fps=", Engine.get_frames_per_second())
