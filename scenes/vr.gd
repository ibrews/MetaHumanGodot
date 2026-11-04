extends Node3D
# VR harness for the MetaHumanGodot release tool (Godot 4.7-beta3, Fort 2026-06-11).
#
# Reuses the EXACT shipped release tool â€” its custom skin/eye/hair shaders, texture
# wiring, LeaderPose rig, and moonlight/studio light setup â€” by instancing
# release.tscn, then drops a stereo XR viewer in front of the character. No material
# code is duplicated: whatever the desktop tool renders is what you see in the headset.
#
# CONTROLS â€” keyboard AND Touch controllers (both live):
#   KEYBOARD: W/A/S/D fly Â· Q/E down/up Â· Shift boost Â· Space swap char Â·
#             F lighting Â· G face anim Â· H body idle Â· Tab cycle Mixamo pose Â·
#             T shadows Â· V ASW Â· I toggle info overlay Â· M mouse-look
#   TOUCH:    left stick = fly (gaze-relative) Â· right stick X = smooth turn Â·
#             right stick Y = up/down Â· right grip = boost Â· left grip = brake
#             A = swap char Â· B = lighting demo Â· X = face anim Â· Y = body idle
#             left MENU = cycle quality tier Â· right stick CLICK = toggle eye contact
#             left stick CLICK = toggle info overlay Â· left TRIGGER = shadows
#             right TRIGGER (hold) = aim the key light with your hand
#   QUALITY:  keys 1/2/3/4 = Low/Medium/High/Epic Â· 0 = toggle auto-adaptive
#             (auto-adaptive drops a tier if FPS can't hold the 72 Hz floor)
#   INFO:     a worldspace stats panel (fps/tier/settings/state) + a controls
#             legend float to the lower-left/right; ON by default on Quest, hide
#             with left-stick-click / I. Every toggle's live state shows there.
#
# Char swap is gated to GLBs actually present on this machine (Gal's assets are not on
# Fort), so swapping never loads a broken placeholder.
#
# The 2D menu CANNOT render into the headset (Godot composites flat Control UI only to
# the desktop mirror, not the HMD) â€” worldspace-menu build is the next task. So the demo
# states below are ON by default as the in-headset substitute.
#
# Headset present  -> stereo Forward+, XROrigin/XRCamera in front of the character.
# No headset       -> FLAT fallback: release tool's own camera renders to the desktop
#                     window; VR_SMOKE=1 captures one frame to VR_OUT then quits.

var _rel: Node3D
var _flat := false
var _frame := 0
var _smoke := false
var _smoke_at := 120

var _hand_controls: Node3D
var _input_probe_clock := 0.0
var _gaze_use_sensor := true
var _face_validity_property := false

var _xr_origin: XROrigin3D
var _xr_cam: XRCamera3D
var _ctl_left: XRController3D
var _ctl_right: XRController3D
var _space_down := false
var _f_down := false
var _g_down := false
var _h_down := false
# controller button edge state
var _a_down := false
var _b_down := false
var _x_down := false
var _y_down := false
var _gal_available := false
var _switching := false   # guards the character swap (it blocks the main thread for a few seconds)

# worldspace menu (opt-in: VR_MENU=1). Reuses the real release UI via a SubViewport.
var _menu_on := false
var _menu_vp: SubViewport
var _menu_quad: MeshInstance3D
var _menu_ray: RayCast3D
var _menu_size := Vector2i(1280, 1280)
var _trig_down := false

# Mixamo body-clip cycling. CURATED to IN-PLACE clips only: the right-stick-click "weird
# glitch" was cycling into "Walk"/"Turn", whose Mixamo root motion translates the whole
# character out of the fixed VR framing (reads as the figure sliding/teleporting away).
# Dropping the two locomotion clips leaves only planted-feet poses, so cycling never moves
# the character off its mark.
const ANIMS := ["BodyIdle_Procedural", "Idle", "Sway", "Wave", "HappyIdle"]
var _anim_idx := 0
var _tab_down := false
var _rstick_click_down := false
# Right-stick-click: toggle eye contact (the character's gaze locks onto the XR viewer). release.gd
# aims the iris at its (XR-dormant) Camera3D, so we just park that camera on the headset each frame.
var _look_at_me := false
var _rel_cam: Camera3D
var _head_y := 1.55
var _interactive_ready := false
# Right trigger (held): "paint" the key light â€” orbit it to wherever the right hand points.
# mouse-look (toggle with M): rotate the play space, since head-look is the headset's job
var _mouse_look := false
var _mlook_down := false

const FLY_SPEED := 1.6      # m/s
const FLY_BOOST := 5.0
const FLY_BRAKE := 0.3      # left grip = slow-mo precision move
var _deadzone := 0.25       # radial deadzone â€” resting a thumb must NOT move you (env VR_DEADZONE)
# Auto-recenter: learn each stick's true rest center from near-center readings and subtract
# it, so a stick that drifts past the deadzone gets cancelled instead of creeping.
var _bias_l := Vector2.ZERO
var _bias_r := Vector2.ZERO
const TURN_SPEED := 1.4     # rad/s smooth turn (right stick X / mouse)
const MOUSE_TURN := 0.0042  # rad per pixel of mouse motion
const MENU_W := 0.9         # metres

# Both characters kept resident so toggling has no cold-disk load hiccup.
var _prewarm: Array = []

# Quality tiers (GPU-intensive features scaled together). Switch manually with keys 1-4 or
# the left controller menu button; auto-adaptive steps DOWN a tier if FPS can't hold 72.
# STANDALONE QUEST ladder â€” far lighter than the PCVR build's (which topped out at SSAA 2x
# / MSAA 8x). On the Adreno 740 even "Epic" here is conservative. ss<1.0 renders below the
# per-eye target and upscales; fov is the fixed-foveation level (0=off .. 3=high).
# Quality ladder â€” â˜… ss MUST be 1.0. Supersampling (ss>1.0) renders as TORN HORIZONTAL STRIPES on
# the Mobile/Vulkan + XR path (foveated/scaled draw region mismatches the framebuffer) â€” confirmed
# on-device, unusable. So the AA lever is MSAA (native scale, no stripe bug). MSAA also drives the
# alpha-to-coverage on the grooms (see _to_standard) so the hair's hard alpha-cut edges stop
# reading grainy. Default Medium = MSAA 2x (fits the ~2 ms native-72 headroom). High/Epic (4x/8x)
# are the honest perf A/B â€” they may dip under 72, now visible in the panel since we render native.
# NOTE: changing MSAA at runtime reallocates the XR target; the Adreno usually survives it but a
# cycle can occasionally flicker one frame â€” the pinned DEFAULT (set at init) is always clean.
const QUALITY := [
	{"name": "Low",    "ss": 1.0, "msaa": Viewport.MSAA_DISABLED, "fov": 2},
	{"name": "Medium", "ss": 1.0, "msaa": Viewport.MSAA_2X,       "fov": 2},
	{"name": "High",   "ss": 1.0, "msaa": Viewport.MSAA_4X,       "fov": 1},
	{"name": "Epic",   "ss": 1.0, "msaa": Viewport.MSAA_8X,       "fov": 1},
]
var _quality_idx := 1          # default Medium on standalone (Android forces Low in _enable_xr)
var ADAPT_FLOOR := 0           # standalone: adaptive may drop all the way to Low
var ADAPT_CEIL := 3            # max tier adaptive will climb to (Android caps to High=2 in
                               # _enable_xr: Epic collapses to ~35 fps on the Adreno 740)
var _adaptive := true
var _xr_iface: XRInterface
var _fps_t := 0.0
var _fps_low := 0
var _fps_high := 0
# On-device perf readout: worldspace HUD (visible in screenshots) + periodic logcat print.
var _hud: Label3D
var _perf_t := 0.0
var _is_android := false
var _dumped := false
var _shadows_on := true
var _t_down := false
var _loading: Label3D
var _q_key_down := [false, false, false, false]
var _menu_btn_down := false
var _adapt_key_down := false

# Application SpaceWarp (Meta XR_FB_space_warp) â€” toggled live via the native extension's
# set_enabled(). Project setting is ON so the extension is REQUESTED at session init (it can't
# be toggled if it was never requested), but we start it disabled so the default look is the
# clean native render. ON = app may render ~36 and the compositor reprojects to 72 (with the
# known left-eye reprojection seam â€” that's the trade-off this toggle lets people judge).
var _asw_ext = null   # untyped: the singleton's methods are resolved dynamically
var _asw_on := false
var _asw_key_down := false
var _ltrig_down := false
var _rtrig_down := false
# Info overlay (live stats panel + controls legend). ON by default on Quest; toggle with the
# left stick click / I key. Both labels float off to the side, billboarded, depth-test off.
var _hud_on := true
var _legend: Label3D
var _lstick_click_down := false
var _info_key_down := false

func _ready() -> void:
	_smoke = OS.has_environment("VR_SMOKE")
	_deadzone = _envf("VR_DEADZONE", 0.22)
	# Gal's GLB is not deployed on Fort (assets repo ships the guy only). Gate the swap
	# so pressing it never loads a broken/headless placeholder.
	# ResourceLoader.exists (NOT FileAccess.file_exists): the GLB is an IMPORTED resource, so in the
	# exported PCK the source path is remapped and FileAccess.file_exists returns false on-device â€”
	# which is why the A-button swap silently did nothing in the standalone build.
	_gal_available = ResourceLoader.exists("res://character_explainer.glb")
	# The character (76 MB GLB + mesh/blendshape build) takes several seconds to load. We DON'T
	# load it here â€” instead _boot() brings up the XR session + a "Loadingâ€¦" panel first, submits
	# a frame, THEN loads the character (the compositor holds the loading frame during the freeze)
	# so the user sees "Loadingâ€¦" instead of a black void.
	call_deferred("_boot")

func _try_switch() -> void:
	if not _gal_available:
		print("[vr] char swap ignored â€” Gal assets (character_explainer.glb) not on this machine.")
		return
	if _switching or not (_rel and _rel.has_method("_switch_character")):
		return
	# The swap re-instantiates the GLB + rebuilds the rig â†’ the main thread freezes for a few
	# seconds. Put up the camera-locked "Loadingâ€¦" panel and submit a few frames FIRST so the
	# compositor latches it (same trick as boot), then do the blocking rebuild, then drop the panel.
	_switching = true
	_build_loading_screen()
	for _i in range(3):
		await get_tree().process_frame
	_rel.call("_switch_character")
	# Re-convert the rebuilt character's custom ShaderMaterials to StandardMaterial3D (before it
	# renders), then a 2nd pass a few frames later for the late-attaching grooms.
	if _is_android:
		_dumped = true
		_quest_mobile_materials()
		_apply_shadows()
		await get_tree().process_frame
		await get_tree().process_frame
		_quest_mobile_materials()
		_apply_shadows()
		if _rel.has_method("_set_color_cycle"):
			_rel.call("_set_color_cycle", false)
	_remove_loading_screen()
	_switching = false

func _post_switch_fixup() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	_quest_mobile_materials()   # grooms attach a few frames after the rebuild
	_apply_shadows()
	# keep the standalone demo tuning (animated lighting off â€” per-frame shadow cost)
	if _rel and _rel.has_method("_set_color_cycle"):
		_rel.call("_set_color_cycle", false)

# ---- Quest standalone material conversion (Mobile renderer) -----------------
# Replace each custom ShaderMaterial with a StandardMaterial3D built from the textures the
# release tool already loaded. Plain PBR â€” no screen-space SSS (Mobile lacks it), no custom
# wrapped-diffuse â€” but it compiles on the Adreno where the custom light() shaders don't.
func _quest_mobile_materials() -> void:
	var swapped := 0
	# owned=false: release.gd's meshes are runtime-instantiated with no owner, so the default
	# owned=true scan finds nothing (this is why the first attempt swapped 0).
	for mi in _rel.find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		# single material_override (floor/backdrop custom shaders also won't compile on Mobile)
		if m.material_override is ShaderMaterial:
			var so := _to_standard(m.material_override as ShaderMaterial)
			if so:
				m.material_override = so
				swapped += 1
		var cnt := m.get_surface_override_material_count()
		for s in cnt:
			var mat: Material = m.get_surface_override_material(s)
			if mat == null and m.mesh:
				mat = m.mesh.surface_get_material(s)
			if mat is ShaderMaterial:
				var st := _to_standard(mat as ShaderMaterial)
				if st:
					m.set_surface_override_material(s, st)
					swapped += 1
			elif DBG_BLOB and mat is StandardMaterial3D:
				# pre-existing SM3D my swap skipped (hide shells, teeth, outfit) -> MAGENTA
				var dm := (mat as StandardMaterial3D).duplicate() as StandardMaterial3D
				dm.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
				dm.emission_enabled = true; dm.emission = Color(0.9, 0, 0.9)
				dm.albedo_color = Color(0.9, 0, 0.9, 1)
				m.set_surface_override_material(s, dm)
	print("[vr] quest mobile materials: swapped ", swapped, " ShaderMaterial(s) -> StandardMaterial3D")
	# One-time geometry dump to locate the floating-black-blob artifact (AABB world center,
	# since skinned meshes sit at the origin). Gated so it only spams once.
	if not _dumped:
		_dumped = true
		for mi in _rel.find_children("*", "MeshInstance3D", true, false):
			var v := mi as MeshInstance3D
			var ctr: Vector3 = (v.global_transform * v.get_aabb()).get_center()
			var mt := "?"
			var m0 := v.get_surface_override_material(0)
			if m0 == null and v.mesh and v.mesh.get_surface_count() > 0:
				m0 = v.mesh.surface_get_material(0)
			if m0:
				mt = m0.get_class()
				if m0 is StandardMaterial3D and (m0 as StandardMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
					mt += "(transp)"
			print("[mesh] %-28s vis=%s ctr=(%.2f,%.2f,%.2f) surf=%d mat=%s" % [v.name, v.visible, ctr.x, ctr.y, ctr.z, (v.mesh.get_surface_count() if v.mesh else 0), mt])

const DBG_BLOB := false   # diag: tint materials to ID the left-eye blob (was an ASW artifact)
const BOOT_AS_HER := false   # test hook: boot directly as Gal to verify her materials swap

func _to_standard(sm: ShaderMaterial) -> StandardMaterial3D:
	var path := sm.shader.resource_path.get_file() if sm.shader else ""
	var st := StandardMaterial3D.new()
	# NOTE: order matters â€” "eyelash" contains "eye", so test hair/eyelash before eye.
	if path.contains("skin_shader"):
		st.albedo_texture = sm.get_shader_parameter("texture_albedo")
		var nt = sm.get_shader_parameter("texture_normal")
		if nt:
			st.normal_enabled = true
			st.normal_texture = nt
			st.normal_scale = 0.9
		var rt = sm.get_shader_parameter("texture_roughness")
		if rt:
			st.roughness_texture = rt
			st.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_GREEN
		st.roughness = 1.0
		st.metallic = 0.0
		st.metallic_specular = 0.35
		if DBG_BLOB:
			st.emission_enabled = true; st.emission = Color(0.8, 0, 0)   # skin/hands = RED
		return st
	elif path.contains("hair") or path.contains("eyelash"):
		var col = sm.get_shader_parameter("hair_color")
		if not (col is Color):
			col = sm.get_shader_parameter("lash_color")
		var hc: Color = col if col is Color else Color(0.2, 0.14, 0.08)
		# Keep the brown â€” earlier Ã—1.7 + emission washed it to white. Modest lift + matte.
		var bright := Color(clampf(hc.r * 1.25, 0, 1), clampf(hc.g * 1.25, 0, 1), clampf(hc.b * 1.25, 0, 1))
		st.albedo_color = bright
		st.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		st.alpha_scissor_threshold = 0.10   # lower = keep more strands = fuller/denser hair (was 0.18)
		st.alpha_antialiasing_mode = BaseMaterial3D.ALPHA_ANTIALIASING_ALPHA_TO_COVERAGE
		# Anisotropic mipmap filtering: the groom atlas minifies hard at head distance, so without it
		# the thin strands alias into static "grain". Aniso + trilinear mips is what actually attacks
		# that on a mobile GPU (MSAA can't â€” it only AAs geometry edges, not the alpha texture).
		st.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
		st.cull_mode = BaseMaterial3D.CULL_DISABLED
		st.roughness = 0.9                  # matte: less cool-rim sheen washing it white
		st.metallic_specular = 0.1
		st.emission_enabled = true          # tiny COLOURED lift so it isn't black, not white
		st.emission = hc * 0.06
		if DBG_BLOB:
			st.albedo_color = Color(0, 0.9, 0.9); st.emission = Color(0, 0.9, 0.9)  # grooms = CYAN
		var cov = sm.get_shader_parameter("coverage_atlas")
		var use_red := bool(sm.get_shader_parameter("use_red_mask")) if sm.get_shader_parameter("use_red_mask") != null else false
		# Coverage â†’ ALPHA, RGB white. Prefer the OFFLINE-baked `<atlas>_alpha.png` (instant load).
		# The old runtime per-pixel bake blocked the main thread ~2-3 s at startup â†’ stalled XR
		# frame submission â†’ Adreno GPU faults / corruption. Offline bake removes that entirely.
		if cov is Texture2D:
			var stem := String(cov.resource_path).get_file().get_basename()
			var pre := "res://%s_alpha.png" % stem
			if ResourceLoader.exists(pre):
				st.albedo_texture = load(pre)
			else:
				st.albedo_texture = _coverage_to_alpha(cov, Color.WHITE, use_red or path.contains("eyelash"))
		return st
	elif path.contains("eye"):
		# The eye.gdshader composites a small iris disc over the (light) sclera. Using the iris
		# texture alone made the whole eyeball dark-brown -> black under moonlight. Use the
		# pre-baked composite (sclera + centered iris disc + limbal ring); pick L/R off the
		# iris texture path. Fall back to the (light) sclera so eyes are never black.
		var iris = sm.get_shader_parameter("iris_texture")
		var sclera = sm.get_shader_parameter("sclera_texture")
		var ipath := String(iris.resource_path) if (iris and iris is Resource) else ""
		var side := "R" if ipath.contains("_R") else "L"
		# Gal's eye textures are exp_eye_*; the guy's are eye_*. Pick the matching composite.
		var who := "exp_" if ipath.contains("exp_") else ""
		var comp := "res://eye_composite_%s%s.png" % [who, side]
		st.albedo_texture = load(comp) if ResourceLoader.exists(comp) else (sclera if sclera else iris)
		st.clearcoat_enabled = true
		st.clearcoat = 1.0
		st.clearcoat_roughness = 0.06
		st.roughness = 0.30
		st.metallic_specular = 0.5
		st.emission_enabled = true     # tiny self-lift so eyes read under the dim rig, never black
		st.emission = Color(0.05, 0.05, 0.05)
		var en = sm.get_shader_parameter("iris_normal")
		if en:
			st.normal_enabled = true
			st.normal_texture = en
			st.normal_scale = 0.4
		return st
	# unknown/outfit/floor custom shader: keep its albedo if any, else a neutral material so
	# nothing custom survives to fail compilation on the Adreno.
	var a = sm.get_shader_parameter("texture_albedo")
	if a:
		st.albedo_texture = a
	else:
		# floor/backdrop shaders are procedural â€” approximate with the project clear colour.
		st.albedo_color = Color(0.05, 0.055, 0.07)
		st.roughness = 1.0
		if DBG_BLOB:
			st.emission_enabled = true; st.emission = Color(0, 0.7, 0)   # floor/backdrop = GREEN
	return st

# Bake a groom coverage atlas (strand mask in R, alpha=255) into an RGBA texture whose ALPHA
# is the strand coverage so StandardMaterial3D's alpha-scissor cuts the strands. Done at a
# capped resolution so the per-pixel GDScript loop stays a sub-second one-time startup cost.
func _coverage_to_alpha(tex: Texture2D, rgb: Color, red_is_coverage: bool) -> Texture2D:
	var img := tex.get_image()
	if img == null:
		return tex
	if img.is_compressed():
		img.decompress()
	var cap := 768   # balance strand detail vs the per-pixel GDScript bake cost (ANR risk)
	if img.get_width() > cap:
		img.resize(cap, cap, Image.INTERPOLATE_BILINEAR)
	var w := img.get_width()
	var h := img.get_height()
	var out := Image.create(w, h, false, Image.FORMAT_RGBA8)
	for y in h:
		for x in w:
			var c := img.get_pixel(x, y)
			var cover := c.r if red_is_coverage else maxf(c.a, c.r)
			# boost: strand cores are bright but sparse; widen them so scissor keeps strands
			cover = clampf(cover * 1.7, 0.0, 1.0)
			out.set_pixel(x, y, Color(rgb.r, rgb.g, rgb.b, cover))
	out.generate_mipmaps()
	return ImageTexture.create_from_image(out)

# Ask for the tracking permissions AT RUNTIME. Declaring them in the manifest is not enough on
# modern Android -- they stay denied until something requests them, and every tracker then
# silently reports nothing. Until now this build depended on someone running `adb pm grant`
# by hand, which is exactly the kind of invisible prerequisite that makes an app look broken
# when it isn't. Alex/Dax wearing the headset saw no eye/face response; unrequested
# permissions is the first thing that explains all of it at once.
const RUNTIME_PERMISSIONS := [
	"android.permission.RECORD_AUDIO",
]


func _request_runtime_permissions() -> void:
	if OS.get_name() != "Android":
		return
	var granted := OS.get_granted_permissions()
	print("[perm] already granted: ", granted.size())
	var requested: Array = RUNTIME_PERMISSIONS.duplicate()
	if OS.has_feature("pico"):
		requested.append_array(["com.picovr.permission.HAND_TRACKING", "com.picovr.permission.EYE_TRACKING", "com.picovr.permission.FACE_TRACKING", "com.pico.xrpermission.ETFR", "com.pvr.tobactivate.permission.AUTH_CHECK"])
	for p in requested:
		if p in granted:
			continue
		var ok := OS.request_permission(p)
		print("[perm] request ", p, " -> ", ok)
	# The generic call also covers anything declared that we didn't list.
	OS.request_permissions()
	print("[perm] post-request granted: ", OS.get_granted_permissions())


func _boot() -> void:
	await get_tree().process_frame
	_request_runtime_permissions()
	var xr := XRServer.find_interface("OpenXR")
	var ok := false
	if xr != null:
		ok = xr.is_initialized()
		if not ok:
			ok = xr.initialize()
	_menu_on = OS.has_environment("VR_MENU")
	_is_android = OS.get_name() == "Android"
	if ok:
		# 1) Bring up the XR session + camera + a "Loadingâ€¦" panel FIRST, and submit a few frames
		#    so the compositor has the loading image, BEFORE the multi-second character load.
		_enable_xr(xr)
		_build_loading_screen()
		for _i in range(6):
			await get_tree().process_frame
		# 2) Heavy character load â€” the main thread freezes ~4-9 s; the compositor holds the last
		#    submitted frame (the loading panel) the whole time instead of going black.
		_load_character()
		await get_tree().process_frame
		await get_tree().process_frame
		if _is_android:
			_quest_mobile_materials()   # catch late-attached grooms (a 2nd pass)
		# 3) Reveal: frame the viewer on the character, start the demo, drop the loading panel.
		_frame_to_character()
		if _menu_on:
			_build_menu()
		else:
			_hide_release_ui()
		_start_demo()
		_build_floor_credits()
		if _is_android:
			_apply_shadows()   # shadows default OFF on standalone (locked-High territory)
		_remove_loading_screen()
		# Mirror / hands / eyes are set up LAST, after the loading panel is gone. They are the
		# newest and least-tested code in this build, and everything above them is the shipped,
		# proven path. Run earlier, a fault in any of them would abort _boot with the "Loading..."
		# panel still up -- indistinguishable from a hang. Here, the worst case is a character
		# that renders fine without the extras.
		_setup_extras()
		if XR_CAPTURE:
			_xr_capture()
	else:
		# --- No VR: load the shipped desktop tool exactly as-is (sliders, orbit cam, 2D credits). ---
		_load_character()
		_flat = true
		print("[vr] OpenXR not available -> desktop tool (full sliders, no VR overrides).")

	if not _is_android:
		call_deferred("_prewarm_characters")

# Instance the release tool + character (the heavy part) and swap its custom ShaderMaterials to
# StandardMaterial3D before the next frame renders it (release.gd wires them synchronously in its
# own _ready, which runs inside add_child here).
func _load_character() -> void:
	if BOOT_AS_HER:
		OS.set_environment("RELEASE_CHAR", "her")
	var ps := load("res://scenes/release.tscn") as PackedScene
	_rel = ps.instantiate() as Node3D
	add_child(_rel)
	if OS.get_name() == "Android":
		_quest_mobile_materials()

# Camera-locked "Loadingâ€¦" panel shown while the character loads (see _boot).
func _build_loading_screen() -> void:
	_loading = Label3D.new()
	_loading.name = "LoadingScreen"
	_loading.text = "Digital Human Test\n" \
		+ "Featuring Epic Games MetaHumans,\nrunning in the Godot engine\n\nLoadingâ€¦"
	_loading.font_size = 56
	_loading.pixel_size = 0.0013
	_loading.billboard = BaseMaterial3D.BILLBOARD_DISABLED
	_loading.modulate = Color(0.86, 0.89, 0.96)
	_loading.outline_modulate = Color(0, 0, 0, 0.85)
	_loading.outline_size = 14
	_loading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_loading.no_depth_test = true
	if _xr_cam:
		_xr_cam.add_child(_loading)
		_loading.position = Vector3(0, 0, -1.4)
	else:
		add_child(_loading)
		_loading.position = Vector3(0, 1.5, -0.3)
	print("[vr] loading screen shown")

func _remove_loading_screen() -> void:
	if _loading and is_instance_valid(_loading):
		_loading.queue_free()
	_loading = null
	print("[vr] loading screen removed; character ready")

# Required Unreal attribution (EULA Â§7a) rendered as 3D text laid on the studio floor â€”
# the in-headset equivalent of the desktop build's 2D credits screen (flat Control UI does
# not composite into the HMD). Visible in-build, satisfies the credit requirement.
func _build_floor_credits() -> void:
	var lbl := Label3D.new()
	lbl.name = "FloorCredits"
	lbl.text = "MetaHumanGodot uses UnrealÂ® Engine. UnrealÂ® is a trademark or registered\n" \
		+ "trademark of Epic Games, Inc. in the United States of America and elsewhere.\n" \
		+ "UnrealÂ® Engine, Copyright 1998 â€“ 2026, Epic Games, Inc. All rights reserved.\n" \
		+ "MetaHuman is a trademark of Epic Games. This product is not affiliated with,\n" \
		+ "sponsored by, or endorsed by Epic Games."
	lbl.font_size = 64
	lbl.pixel_size = 0.0011
	lbl.billboard = BaseMaterial3D.BILLBOARD_DISABLED
	lbl.modulate = Color(0.62, 0.68, 0.82)
	lbl.outline_modulate = Color(0, 0, 0, 0.6)
	lbl.outline_size = 10
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.double_sided = true
	lbl.no_depth_test = false
	lbl.rotation_degrees = Vector3(-90, 0, 0)   # lay flat on the floor
	lbl.position = Vector3(0, 0.02, 0.75)        # on the floor, in front of the character's feet
	add_child(lbl)
	print("[vr] floor credits (Unreal attribution) placed")

# Keep BOTH characters' GLB scene + textures resident in the ResourceLoader cache so the
# first Guy<->Gal toggle doesn't stall on a cold 46-76 MB disk read. (release.gd still
# re-instantiates the mesh on swap â€” a smaller GPU-upload cost â€” but no disk I/O.)
func _prewarm_characters() -> void:
	var paths := ["res://character.glb", "res://character_explainer.glb"]
	var dir := DirAccess.open("res://")
	if dir:
		for f in dir.get_files():
			if (f.begins_with("exp_") or f.begins_with("character_T_") or f.begins_with("T_")) \
					and f.ends_with(".png"):
				paths.append("res://" + f)
	var n := 0
	for pth in paths:
		if ResourceLoader.exists(pth):
			var r := load(pth)
			if r:
				_prewarm.append(r)   # hold a ref so the cache entry is never evicted
				n += 1
	print("[vr] pre-warmed ", n, " character resources (both chars resident; swap = no disk load)")

func _start_demo() -> void:
	if _rel == null:
		return
	if _rel.has_method("_set_body_anim"):
		_rel.call("_set_body_anim", true)    # procedural idle + leg shift + face-follow
	if _rel.has_method("_set_face_anim"):
		# MIRROR: the canned emote is a fixed performance -- it plays over anything live, so
		# the face reads as "stuck on a loop" no matter what the wearer does. Off by default
		# here; X on the left controller still toggles it back for a demo-reel look.
		_rel.call("_set_face_anim", not MIRROR_MODE)
	# Animated hue-cycle lighting re-renders the directional shadow map every frame â€” on the
	# Adreno that intermittently blows the 13.8 ms (72 Hz) budget, so the compositor halves to
	# 36. Keep it OFF on standalone (static moonlight) for a stable 72; on PCVR it's free.
	if _rel.has_method("_set_color_cycle"):
		_rel.call("_set_color_cycle", not _is_android)
	# Groom shadows on the face: the opt-in hair-rake light skims the hairline so the
	# hair cards throw a crisp forehead shadow (off by default; doesn't disturb the rig).
	# On standalone the extra shadow-casting spot is another per-frame cost â€” skip it.
	if _rel.has_method("_set_rake") and not _is_android:
		_rel.call("_set_rake", true)
	# Hair-card noise: raise the coverage alpha_threshold a touch (sparser = less wispy
	# partial-coverage shimmer) unless overridden. p is a live dict; re-apply to push it.
	var thr := _envf("VR_HAIR_THRESH", 0.065)
	var pd = _rel.get("p")
	if pd is Dictionary:
		pd["hair_thresh"] = thr
		if _rel.has_method("_apply_all"):
			_rel.call("_apply_all")
	print("[vr] demo: body idle + face anim; lighting_cycle=", not _is_android, " rake=", not _is_android, " hair_thresh=", thr)

func _hide_release_ui() -> void:
	for cl in _rel.find_children("*", "CanvasLayer", true):
		(cl as CanvasLayer).visible = false
	for c in _rel.find_children("*", "Control", true):
		(c as CanvasItem).visible = false

func _enable_xr(xr: XRInterface) -> void:
	get_viewport().use_xr = true
	_xr_iface = xr
	# Starting quality tier (env VR_QUALITY=low|medium|high|epic; VR_SS still forces a raw
	# supersample + disables adaptive for manual A/B). Auto-adaptive can be turned off with
	# VR_ADAPTIVE=0 or the 0 key in-session.
	_adaptive = _envf("VR_ADAPTIVE", 1.0) > 0.5
	_is_android = OS.get_name() == "Android"
	if _is_android:
		# Default Medium (native 1680Ã—1760, fov 2): the app frame is ~12 ms here, under the 13.8 ms
		# native-72 budget, so it holds a clean 72 with no reprojection. No adaptive â€” runtime
		# render-config changes can corrupt on the Adreno, so the tier is pinned; the user cycles
		# manually with the left menu (fov only â€” see QUALITY).
		_quality_idx = 1          # Medium
		_adaptive = false
		ADAPT_FLOOR = 0
		ADAPT_CEIL = 3
		_shadows_on = false   # shadows off by default (blobby + a per-frame cost; toggle with L-trig)
	if OS.has_environment("VR_QUALITY"):
		var qn := OS.get_environment("VR_QUALITY").to_lower()
		for i in QUALITY.size():
			if String(QUALITY[i]["name"]).to_lower() == qn:
				_quality_idx = i
	# ASW is OFF (see project.godot): native render avoids the groom-swim + #370 seam, and the app is
	# fast enough for native 72 without it. We DON'T touch OpenXRFbSpaceWarpExtension at all â€” merely
	# requesting/configuring it engages the half-rate swapchain. _asw_on stays false.
	_asw_on = false
	_apply_quality(_quality_idx)
	# Info panel is HIDDEN on a fresh boot (clean first impression) â€” a new user just sees the
	# character. Toggle it on with the left stick click / I. It's BUILT below (once _xr_cam exists,
	# since it parents to the camera). Perf is logged to logcat as [perf] regardless of visibility.
	_hud_on = OS.has_environment("VR_HUD")
	if OS.has_environment("VR_SS"):
		_adaptive = false
		get_viewport().scaling_3d_scale = _envf("VR_SS", 2.0)
		print("[vr] VR_SS override ", _envf("VR_SS", 2.0), "x (adaptive off)")

	_xr_origin = XROrigin3D.new()
	_xr_origin.name = "XROrigin3D"
	_xr_cam = XRCamera3D.new()
	_xr_cam.name = "XRCamera3D"
	_xr_cam.near = 0.05
	_xr_cam.far = 100.0
	_xr_origin.add_child(_xr_cam)
	# Touch controllers (read via the standard OpenXR action map copied into the project).
	_ctl_left = XRController3D.new()
	_ctl_left.name = "LeftHand"
	_ctl_left.tracker = "left_hand"
	_xr_origin.add_child(_ctl_left)
	_ctl_right = XRController3D.new()
	_ctl_right.name = "RightHand"
	_ctl_right.tracker = "right_hand"
	_xr_origin.add_child(_ctl_right)
	add_child(_xr_origin)
	# Default stand (character not loaded yet â€” the loading screen is camera-locked so this is
	# just a sane world position). _frame_to_character() re-stands us once the character exists.
	_xr_origin.global_position = Vector3(0, 0, 1.1)
	_xr_origin.look_at(Vector3(0, 0, 0), Vector3.UP)
	# Build the info overlay now that _xr_cam exists (it parents to the camera so it tracks gaze).
	_build_hud()
	print("[vr] OpenXR initialized -> stereo Forward+ (loadingâ€¦).")

# Re-stand the viewer to face the loaded character (called after the GLB is in the tree).
func _frame_to_character() -> void:
	if _xr_origin == null or _rel == null:
		return
	var target := Vector3(0, 1.55, 0)
	var head := _character_head_y()
	if head > 0.5 and head < 3.0:   # clamp: owned=false AABB can catch the huge backdrop mesh
		target.y = head
	var relcam := _find_camera(_rel)
	var stand := Vector3(target.x, 0.0, target.z + 1.1)
	if relcam != null:
		var c := relcam.global_transform.origin
		var front := Vector3(c.x - target.x, 0.0, c.z - target.z)
		if front.length() < 0.01:
			front = Vector3(0, 0, 1)
		front = front.normalized()
		var dist: float = _envf("VR_DIST", maxf(0.9, Vector2(c.x - target.x, c.z - target.z).length()))
		stand = Vector3(target.x + front.x * dist, 0.0, target.z + front.z * dist)
	_xr_origin.global_position = stand
	_xr_origin.look_at(Vector3(target.x, 0.0, target.z), Vector3.UP)
	print("[vr] framed viewer at ", stand, " facing head y=", target.y)

# Worldspace perf HUD â€” a Label3D floating to the viewer's left, billboarded, showing live
# fps / frame time / tier / per-eye render size. Visible in headset screenshots so on-device
# perf can be read without a logcat round-trip. Updated once per second in _update_perf.
func _build_hud() -> void:
	# ONE info panel anchored off to the LEFT of view: live stats on top, a compact controls footer
	# below. A single left-aligned label (not two side-by-side columns) so text can NEVER overlap in
	# the centre of view â€” the old two-column layout collided in the middle. Hidden on fresh boot;
	# toggle with the left stick click / I.
	_hud = Label3D.new()
	_hud.name = "InfoPanel"
	_hud.text = "fps --"
	_hud.font_size = 34
	_hud.pixel_size = 0.00075
	_hud.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_hud.modulate = Color(0.5, 1.0, 0.6)
	_hud.outline_modulate = Color(0, 0, 0, 0.9)
	_hud.outline_size = 12
	_hud.no_depth_test = true                 # always readable, never occluded by the head
	_hud.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_hud.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	if _xr_cam:
		_xr_cam.add_child(_hud)
		_hud.position = Vector3(-0.55, 0.0, -1.0)   # off to the left, vertically centred
	else:
		add_child(_hud)
		_hud.position = Vector3(-0.5, 1.4, 0.4)
	_set_hud_visible(_hud_on)
	print("[vr] info panel built (single left column; default ", ("on" if _hud_on else "off"), ")")

func _set_hud_visible(on: bool) -> void:
	_hud_on = on
	if _hud and is_instance_valid(_hud):
		_hud.visible = on
	if _legend and is_instance_valid(_legend):
		_legend.visible = on

func _toggle_hud() -> void:
	_set_hud_visible(not _hud_on)
	print("[vr] info overlay ", ("shown" if _hud_on else "hidden"))

# Toggle Application SpaceWarp live via the native extension. set_enabled() flips the per-frame
# motion-vector + depth submission the compositor reprojects from; it only works because the
# project setting requested XR_FB_space_warp at session init (see project.godot).
func _toggle_asw() -> void:
	# ASW is intentionally NOT exposed on this build: requesting XR_FB_space_warp at init locks the
	# app to 36 fps + the #370 left-eye blob (see project.godot). Gate the toggle so a stray trigger
	# pull can't half-enable it; it stays a documented no-op until the Vulkan ASW path matures.
	if not bool(ProjectSettings.get_setting("xr/openxr/extensions/meta/application_space_warp", false)):
		print("[vr] ASW disabled in this build (forces 36 fps + godot_openxr_vendors#370 on this stack)")
		return
	if _asw_ext == null:
		print("[vr] ASW toggle ignored â€” XR_FB_space_warp extension not available")
		return
	_set_asw(not _asw_on)

# ASW and dynamic shadows are kept MUTUALLY EXCLUSIVE. The left-eye reprojection seam is the
# ASW-plus-shadow-map bug (godot_openxr_vendors#370 â€” "the shadow map is drawn in the left eye"),
# so turning ASW on force-disables shadows (and vice-versa). Result: the artifact can never appear,
# and ASW becomes a clean win. The two setters call each other only on the ON edge, and the callee
# always turns the OTHER off (never on) â€” so there's no recursion.
func _set_asw(on: bool) -> void:
	_asw_on = on
	if _asw_ext and _asw_ext.has_method("set_enabled"):
		_asw_ext.set_enabled(on)
	if on and _shadows_on:
		_set_shadows(false)
	print("[vr] ASW ", ("ON (36â†’72 reproject; shadows forced off)" if on else "OFF (native rate)"))

func _update_perf(dt: float) -> void:
	_perf_t += dt
	if _perf_t < 1.0:
		return
	_perf_t = 0.0
	var fps := Engine.get_frames_per_second()
	var proc_ms := Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	var draw := int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
	var prim := int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))
	var vmem := Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / (1024.0 * 1024.0)
	var q: Dictionary = QUALITY[_quality_idx]
	var eye := "?"
	if _xr_iface and _xr_iface.has_method("get_render_target_size"):
		var rts: Vector2 = _xr_iface.get_render_target_size()
		eye = "%dx%d" % [int(rts.x), int(rts.y)]
	# Live feature/toggle state (read from the release tool so the panel never drifts from truth).
	var who := "â€”"
	var pose := "â€”"
	var light_on := false
	var face_on := false
	var body_on := false
	if _rel:
		who = "Gal" if String(_rel.get("_char_key")) == "her" else "Guy"
		pose = String(_rel.get("_body_anim_name"))
		if pose == "": pose = ANIMS[_anim_idx]
		pose = pose.replace("BodyIdle_Procedural", "Procedural")
		light_on = bool(_rel.get("_color_cycle"))
		face_on = bool(_rel.get("_face_anim_on"))
		body_on = bool(_rel.get("_body_anim_on"))
	# logcat line (parsed off-device): keep it grep-friendly and on one line.
	print("[perf] fps=%.1f proc=%.2fms draw=%d prim=%d vmem=%.0fMB tier=%s ss=%.2f msaa=%d fov=%d eye=%s asw=%s shadows=%s light=%s char=%s pose=%s" \
		% [fps, proc_ms, draw, prim, vmem, q["name"], q["ss"], int(q["msaa"]), int(q["fov"]), eye, _asw_on, _shadows_on, light_on, who, pose])
	if _hud and _hud_on:
		var col := Color(0.5, 1.0, 0.6) if fps >= 71.0 else (Color(1.0, 0.85, 0.3) if fps >= 60.0 else Color(1.0, 0.4, 0.4))
		_hud.modulate = col
		_hud.text = "fps %.0f   (%.1f ms)\nchar %s   pose %s\ntier %s   fov %d\nshadows %s   lighting %s\nface %s   body %s\nmirror %s   draw %d   vmem %.0fMB\n\nâ€” controls â€”\nA swap char   B lighting demo\nX face   Y body   L-menu quality\nL-trig shadows   R-stick MIRROR on/off\nR-trig: aim light   L-stick hide" \
			% [fps, proc_ms, who, pose, q["name"], int(q["fov"]), \
			_on(_shadows_on), _on(light_on), _on(face_on), _on(body_on), _mirror_state(), draw, vmem]

func _on(b: bool) -> String:
	return "ON" if b else "off"

func _apply_quality(idx: int) -> void:
	_quality_idx = clampi(idx, 0, QUALITY.size() - 1)
	var q: Dictionary = QUALITY[_quality_idx]
	var vp := get_viewport()
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	vp.scaling_3d_scale = q["ss"]
	vp.msaa_3d = q["msaa"]
	if _xr_iface and _xr_iface.has_method("set_foveation_level"):
		_xr_iface.set_foveation_level(q["fov"])
	print("[vr] quality -> ", q["name"], "  (SSAA ", q["ss"], "x, foveation ", q["fov"], ")")

func _update_adaptive(dt: float) -> void:
	if not _adaptive or _xr_iface == null:
		return
	_fps_t += dt
	if _fps_t < 1.0:
		return
	_fps_t = 0.0
	var fps := Engine.get_frames_per_second()
	# Sustained below the 72 Hz floor â†’ drop a tier. Sustained comfortably above with a
	# tier in hand â†’ climb back (long window so it doesn't oscillate).
	if fps < 67.0 and _quality_idx > ADAPT_FLOOR:
		_fps_high = 0
		_fps_low += 1
		if _fps_low >= 2:
			_fps_low = 0
			_apply_quality(_quality_idx - 1)
			print("[vr] adaptive: ", fps, " fps -> down to ", QUALITY[_quality_idx]["name"])
	elif fps >= 71.0 and _quality_idx < ADAPT_CEIL:
		_fps_low = 0
		_fps_high += 1
		if _fps_high >= 8:
			_fps_high = 0
			_apply_quality(_quality_idx + 1)
			print("[vr] adaptive: ", fps, " fps -> up to ", QUALITY[_quality_idx]["name"])
	else:
		_fps_low = 0
		_fps_high = 0

func _find_camera(n: Node) -> Camera3D:
	for c in n.find_children("*", "Camera3D", true, false):
		return c as Camera3D
	return null

func _character_head_y() -> float:
	var aabb := AABB()
	var first := true
	for mi in _rel.find_children("*", "MeshInstance3D", true, false):
		var v := mi as MeshInstance3D
		if not v.visible:
			continue
		var b := v.global_transform * v.get_aabb()
		aabb = b if first else aabb.merge(b)
		first = false
	if first:
		return -1.0
	return aabb.end.y - 0.18

func _envf(n: String, d: float) -> float:
	return float(OS.get_environment(n)) if OS.has_environment(n) else d

# ---- worldspace menu (VR_MENU=1) --------------------------------------------
# Reparent the release tool's actual 2D UI (its CanvasLayers) into a SubViewport, show
# that on a worldspace quad, and forward a right-controller ray as mouse input â€” so the
# real sliders/buttons work in-headset without rebuilding them.
func _build_menu() -> void:
	_menu_vp = SubViewport.new()
	_menu_vp.size = _menu_size
	_menu_vp.transparent_bg = true
	_menu_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_menu_vp.gui_embed_subwindows = true
	add_child(_menu_vp)
	# Move the release UI into the SubViewport.
	for cl in _rel.find_children("*", "CanvasLayer", true):
		var par := cl.get_parent()
		if par:
			par.remove_child(cl)
		_menu_vp.add_child(cl)
		(cl as CanvasLayer).visible = true

	# Worldspace quad textured with the SubViewport.
	_menu_quad = MeshInstance3D.new()
	var qm := QuadMesh.new()
	qm.size = Vector2(MENU_W, MENU_W)
	_menu_quad.mesh = qm
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_texture = _menu_vp.get_texture()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_menu_quad.material_override = mat
	# Collision so the controller RayCast3D can hit it.
	var body := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(MENU_W, MENU_W, 0.02)
	col.shape = box
	body.add_child(col)
	_menu_quad.add_child(body)
	add_child(_menu_quad)
	# Place it floating front-left of the start view, angled toward the viewer.
	var anchor := _xr_origin.global_position if _xr_origin else Vector3(0, 1.3, 1.1)
	_menu_quad.global_position = Vector3(anchor.x - 0.5, 1.3, anchor.z - 0.45)
	_menu_quad.look_at(Vector3(anchor.x, 1.5, anchor.z), Vector3.UP)

	# Pointer ray from the right controller.
	if _ctl_right:
		_menu_ray = RayCast3D.new()
		_menu_ray.target_position = Vector3(0, 0, -6)
		_menu_ray.collide_with_areas = false
		_ctl_right.add_child(_menu_ray)
	print("[vr] worldspace menu built (SubViewport ", _menu_size, ") at ", _menu_quad.global_position)

func _update_menu() -> void:
	if not _menu_on or _menu_ray == null or _menu_vp == null:
		return
	_menu_ray.force_raycast_update()
	if not _menu_ray.is_colliding():
		return
	var hit := _menu_ray.get_collision_point()
	var local := _menu_quad.to_local(hit)
	var u := local.x / MENU_W + 0.5
	var v := 0.5 - local.y / MENU_W
	if u < 0.0 or u > 1.0 or v < 0.0 or v > 1.0:
		return
	var px := Vector2(u * float(_menu_size.x), v * float(_menu_size.y))
	var mm := InputEventMouseMotion.new()
	mm.position = px
	_menu_vp.push_input(mm)
	# Trigger = click.
	var trig := _ctl_right.get_float("trigger") > 0.6 if _ctl_right else false
	if trig != _trig_down:
		var mb := InputEventMouseButton.new()
		mb.button_index = MOUSE_BUTTON_LEFT
		mb.pressed = trig
		mb.position = px
		_menu_vp.push_input(mb)
		_trig_down = trig

func _process(dt: float) -> void:
	_dt_last = dt
	_read_swan_frame()
	if MIRROR_MODE and _mirror_on:
		_mirror_tick()
	if HANDS_VISIBLE:
		_hands_tick()
	if EYES_ENABLED:
		_eyes_tick()
	if FACE_TRACK:
		_face_tick()
	if BLINK_ENABLED:
		_blink_tick(_dt_last)
	if VOICE_DRIVEN_MOUTH and _mouth_uses_voice():
		_voice_tick(_dt_last)
	elif _mic_capture != null:
		_mic_capture.clear_buffer() # No old speech can replay when a sensor disappears.
	_tracking_status_tick(dt)
	_input_probe_clock += dt
	if _input_probe_clock >= 1.0:
		_input_probe_clock = 0.0
		_refresh_microphone()
	_handle_keys()
	_handle_controllers()
	_fly(dt)
	_update_interactive(dt)
	_update_menu()
	_update_adaptive(dt)
	_update_perf(dt)
	if _flat:
		_frame += 1
		if _smoke and _frame == _smoke_at:
			var img := get_viewport().get_texture().get_image()
			var outp := OS.get_environment("VR_OUT") if OS.has_environment("VR_OUT") \
				else "D:/Projects/MetaHumanGodot-fort/out_pt/vr_flat_smoke.png"
			DirAccess.make_dir_recursive_absolute(outp.get_base_dir())
			img.save_png(outp)
			print("[vr] flat smoke saved -> ", outp, " (", img.get_width(), "x", img.get_height(), ")")
			get_tree().quit()

func _edge(pressed: bool, was: bool) -> bool:
	return pressed and not was

func _toggle_rel(method: String, flag: String) -> void:
	if _rel and _rel.has_method(method):
		_rel.call(method, not bool(_rel.get(flag)))

func _handle_keys() -> void:
	var sp := Input.is_physical_key_pressed(KEY_SPACE)
	if _edge(sp, _space_down):
		_try_switch()
	_space_down = sp

	var f := Input.is_physical_key_pressed(KEY_F)
	if _edge(f, _f_down):
		_toggle_rel("_set_color_cycle", "_color_cycle")
	_f_down = f

	var g := Input.is_physical_key_pressed(KEY_G)
	if _edge(g, _g_down):
		_toggle_rel("_set_face_anim", "_face_anim_on")
	_g_down = g

	var h := Input.is_physical_key_pressed(KEY_H)
	if _edge(h, _h_down):
		_toggle_rel("_set_body_anim", "_body_anim_on")
	_h_down = h

	var tab := Input.is_physical_key_pressed(KEY_TAB)
	if _edge(tab, _tab_down):
		_cycle_anim()
	_tab_down = tab

	var t := Input.is_physical_key_pressed(KEY_T)
	if _edge(t, _t_down):
		_toggle_shadows()
	_t_down = t

	var m := Input.is_physical_key_pressed(KEY_M)
	if _edge(m, _mlook_down):
		_mouse_look = not _mouse_look
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if _mouse_look else Input.MOUSE_MODE_VISIBLE
		print("[vr] mouse-look ", _mouse_look)
	_mlook_down = m

	var info := Input.is_physical_key_pressed(KEY_I)
	if _edge(info, _info_key_down):
		_toggle_hud()
	_info_key_down = info

	var vk := Input.is_physical_key_pressed(KEY_V)
	if _edge(vk, _asw_key_down):
		_toggle_asw()
	_asw_key_down = vk

	# Quality tiers: keys 1-4 set Low/Medium/High/Epic; 0 toggles auto-adaptive.
	var qkeys := [KEY_1, KEY_2, KEY_3, KEY_4]
	for i in qkeys.size():
		var d: bool = Input.is_physical_key_pressed(qkeys[i])
		if _edge(d, _q_key_down[i]):
			_adaptive = false
			_apply_quality(i)
		_q_key_down[i] = d
	var z := Input.is_physical_key_pressed(KEY_0)
	if _edge(z, _adapt_key_down):
		_adaptive = not _adaptive
		print("[vr] auto-adaptive ", _adaptive)
	_adapt_key_down = z

func _cycle_anim() -> void:
	if _rel == null or not _rel.has_method("_select_body_anim"):
		return
	# Gal's explainer GLB is a static bake (no skeleton / AnimationPlayer) â€” cycling Mixamo poses
	# on her does nothing but a rigid sway, so skip it and surface why in the panel.
	if String(_rel.get("_char_key")) == "her":
		print("[vr] pose cycle skipped â€” Gal is a static bake (no skeleton)")
		return
	_anim_idx = (_anim_idx + 1) % ANIMS.size()
	_rel.call("_select_body_anim", ANIMS[_anim_idx])
	_rel.call("_set_body_anim", true)
	print("[vr] body clip -> ", ANIMS[_anim_idx])

# Toggle shadow casting on every light in the scene. On the Adreno the shadow maps are both a
# real per-frame cost AND read blobby/low-res â€” this lets the user A/B them live (B button / T).
func _toggle_shadows() -> void:
	_set_shadows(not _shadows_on)

func _set_shadows(on: bool) -> void:
	# Note: with ASW on, shadows-on reintroduces the #370 left-eye seam â€” that's the visible cost
	# this A/B is meant to show. We DON'T try to auto-disable ASW here (it can't be cleanly toggled
	# off at runtime on this stack, which would just leave a false "ASW off" readout). Default off.
	_shadows_on = on
	_apply_shadows()

func _apply_shadows() -> void:
	var n := 0
	for li in _rel.find_children("*", "Light3D", true, false):
		(li as Light3D).shadow_enabled = _shadows_on
		n += 1
	print("[vr] shadows ", ("ON" if _shadows_on else "OFF"), " on ", n, " light(s)")

# Eye contact: release.gd points the iris at its Camera3D (XR-dormant), so we toggle that gaze on
# and park the camera on the viewer each frame (done in _update_interactive). Off = idle eyes.
func _toggle_look_at_me() -> void:
	_look_at_me = not _look_at_me
	var pd = _rel.get("p") if _rel else null
	if pd is Dictionary:
		pd["eye_look_cam"] = _look_at_me
	# Point release.gd's eye gaze at the headset (or release it). Passing the node means the gaze
	# auto-tracks the viewer with no per-frame parking â€” and it survives release.gd's camera driver,
	# which repositions its own _camera to the orbit rig every frame (so parking _camera never worked).
	if _rel and _rel.has_method("set_vr_gaze_target"):
		_rel.set_vr_gaze_target(_xr_cam if _look_at_me else null)
	print("[vr] eye contact ", _look_at_me)

# Per-frame interactive bits: keep the gaze on the viewer, and let the right trigger paint the light.
func _update_interactive(_dt: float) -> void:
	if _rel == null:
		return
	if not _interactive_ready:
		_rel_cam = _find_camera(_rel)
		var hy := _character_head_y()
		_head_y = hy if (hy > 0.5 and hy < 3.0) else 1.55
		var pd0 = _rel.get("p")
		if pd0 is Dictionary:
			pd0["eye_look_cam"] = _gaze_node != null # The live gaze target must actually drive the eyes.
		if _rel_cam != null:
			_interactive_ready = true
	# (Eye contact no longer parks _rel_cam here â€” release.gd's camera driver overwrote it every
	# frame. The gaze now targets the XR camera directly via _rel.set_vr_gaze_target in _toggle_look_at_me.)
	if _ctl_right and _ctl_right.get_float("trigger") > 0.5:
		_aim_key_light()

# Orbit the key light(s) to where the right hand points, preserving their distance from the head.
func _aim_key_light() -> void:
	var lights = _rel.get("_lights")
	if not (lights is Dictionary):
		return
	var head := Vector3(0.0, _head_y, 0.0)
	var fwd := -_ctl_right.global_transform.basis.z
	if fwd.length() < 0.01:
		return
	fwd = fwd.normalized()
	var up := Vector3.UP if absf(fwd.y) < 0.95 else Vector3.FORWARD
	for kn in ["key", "keyrect"]:
		var l = lights.get(kn)
		if l is SpotLight3D:
			var dist: float = maxf(0.6, (l.global_position - head).length())
			l.global_position = head + fwd * dist
			l.look_at(head, up)

func _handle_controllers() -> void:
	if _ctl_right == null:
		return
	# A = swap char Â· B = lighting Â· grip = boost (read in _fly)
	var a: bool = _ctl_right.is_button_pressed("ax_button")
	if _edge(a, _a_down):
		_try_switch()
	_a_down = a
	# B = lighting demo (the hue-cycle "crazy lighting"). Now cheap on standalone too: with
	# shadows OFF by default its per-frame shadow re-render cost is gone, so it holds 72.
	var b: bool = _ctl_right.is_button_pressed("by_button")
	if _edge(b, _b_down):
		_cycle_variant()
	_b_down = b
	# Right thumbstick click = toggle EYE CONTACT (gaze locks onto the viewer). (The old Mixamo
	# pose-cycle was unmapped here â€” those clips only snap the head on the standalone rig.)
	var rsc: bool = _ctl_right.is_button_pressed("primary_click")
	if _edge(rsc, _rstick_click_down):
		_toggle_mirror()
	_rstick_click_down = rsc
	# Right trigger (held) = paint the key light to where the right hand points â€” see _update_interactive.
	# Left menu button = cycle quality tier (Lowâ†’Mediumâ†’Highâ†’Epicâ†’Low), disables adaptive.
	if _ctl_left:
		var mb: bool = _ctl_left.is_button_pressed("menu_button")
		if _edge(mb, _menu_btn_down):
			_adaptive = false
			_apply_quality((_quality_idx + 1) % QUALITY.size())
		_menu_btn_down = mb
	if _ctl_left:
		# X = face anim Â· Y = body idle (left controller)
		var x: bool = _ctl_left.is_button_pressed("ax_button")
		if _edge(x, _x_down):
			_toggle_rel("_set_face_anim", "_face_anim_on")
		_x_down = x
		var y: bool = _ctl_left.is_button_pressed("by_button")
		if _edge(y, _y_down):
			_toggle_rel("_set_body_anim", "_body_anim_on")
		_y_down = y
		# Left thumbstick click = toggle the info overlay (panel + legend).
		var lsc: bool = _ctl_left.is_button_pressed("primary_click")
		if _edge(lsc, _lstick_click_down):
			_toggle_hud()
		_lstick_click_down = lsc
		# Left trigger = toggle shadows (was the B button on standalone).
		var lt: bool = _ctl_left.get_float("trigger") > 0.8
		if _edge(lt, _ltrig_down):
			_toggle_shadows()
		_ltrig_down = lt

func _fly(dt: float) -> void:
	if _xr_origin == null:
		return
	var move := Vector3.ZERO
	# Horizontal basis from where the headset is looking.
	var basis := (_xr_cam.global_transform.basis if _xr_cam else _xr_origin.global_transform.basis)
	var fwd := -basis.z
	fwd.y = 0.0
	fwd = fwd.normalized() if fwd.length() > 0.01 else Vector3(0, 0, -1)
	var right := basis.x
	right.y = 0.0
	right = right.normalized() if right.length() > 0.01 else Vector3(1, 0, 0)

	if Input.is_physical_key_pressed(KEY_W): move += fwd
	if Input.is_physical_key_pressed(KEY_S): move -= fwd
	if Input.is_physical_key_pressed(KEY_D): move += right
	if Input.is_physical_key_pressed(KEY_A): move -= right
	if Input.is_physical_key_pressed(KEY_E): move += Vector3.UP
	if Input.is_physical_key_pressed(KEY_Q): move -= Vector3.UP

	var boost := Input.is_physical_key_pressed(KEY_SHIFT)
	# Left thumbstick = horizontal fly relative to gaze. Auto-recenter + radial deadzone +
	# response curve so resting a thumb / capacitive touch / drift does NOT move you.
	if _ctl_left:
		var ls := _stick(_ctl_left.get_vector2("primary"), true)
		move += fwd * ls.y + right * ls.x
	var brake := false
	if _ctl_right:
		var rs := _stick(_ctl_right.get_vector2("primary"), false)
		move += Vector3.UP * rs.y          # right stick Y = vertical
		if absf(rs.x) > 0.0:               # right stick X = smooth turn
			_turn(-rs.x * TURN_SPEED * dt)
		if _ctl_right.get_float("grip") > 0.7:
			boost = true                   # right grip = speed up
	if _ctl_left and _ctl_left.get_float("grip") > 0.7:
		brake = true                       # left grip = slow down (precision)

	if move != Vector3.ZERO:
		var sp := FLY_SPEED
		if boost: sp *= FLY_BOOST
		if brake: sp *= FLY_BRAKE
		if move.length() > 1.0:
			move = move.normalized()
		_xr_origin.global_position += move * sp * dt

# Full stick processing: subtract the learned rest center (auto-recenter), apply a radial
# deadzone with rescale, then a square response curve (gentle near center â†’ full at edge,
# which kills the "drifting slowly" feel). is_left picks which bias to learn/use.
func _stick(raw: Vector2, is_left: bool) -> Vector2:
	# Learn the rest center ONLY from near-center readings (when the stick isn't really
	# being pushed), so genuine input never poisons the bias.
	if raw.length() < _deadzone * 1.5:
		if is_left:
			_bias_l = _bias_l.lerp(raw, 0.05)
		else:
			_bias_r = _bias_r.lerp(raw, 0.05)
	var v := raw - (_bias_l if is_left else _bias_r)
	return _dz(v)

# Radial deadzone with rescale + square curve: output is 0 until the stick passes the
# deadzone, then ramps 0 â†’ full with a gentle (squared) toe so small deflections barely move.
func _dz(v: Vector2) -> Vector2:
	var m := v.length()
	if m < _deadzone:
		return Vector2.ZERO
	var t := (m - _deadzone) / (1.0 - _deadzone)
	return (v / m) * (t * t)

# Smooth-turn / mouse-turn: rotate the play space about the headset's world position so
# you pivot in place (not orbit the room).
func _turn(angle: float) -> void:
	if _xr_origin == null or _xr_cam == null:
		return
	var pivot := _xr_cam.global_position
	var r := Basis(Vector3.UP, angle)
	var xf := _xr_origin.global_transform
	_xr_origin.global_transform = Transform3D(r * xf.basis, pivot + r * (xf.origin - pivot))

func _input(event: InputEvent) -> void:
	if _mouse_look and event is InputEventMouseMotion:
		_turn(-(event as InputEventMouseMotion).relative.x * MOUSE_TURN)


# ---------------------------------------------------------------- mirror head-follow
# Alex's ask: "see the character in front of me like a mirror". _frame_to_character already
# stands the viewer in front of the character facing it, so the framing is a mirror already.
# This adds the motion half -- the character's head follows the viewer's head like a
# reflection (viewer turns left -> the facing character turns to ITS right).
#
# Driven on the FACE skeleton and ticked at process_priority 100 -- i.e. after release.gd's
# body -> face leader-pose copy, which would otherwise overwrite the mirrored head.
const MIRROR_MODE := true

var _mir_skel: Skeleton3D
var _mir_head := -1
var _mir_rest_global := Basis.IDENTITY
var _mir_ref_inv := Basis.IDENTITY
var _mir_cf := Basis.IDENTITY


func _setup_mirror() -> void:
	if not MIRROR_MODE or _rel == null or _xr_cam == null:
		return
	var best: Skeleton3D = null
	for s in _rel.find_children("*", "Skeleton3D", true, false):
		var sk := s as Skeleton3D
		# LARGEST bone count = the face skeleton (body 341 / face 874). Drive the face, not
		# the body: release.gd copies body -> face in its own _process, so a write to the
		# body head is overwritten by that copy before the frame renders. Writing the face
		# head at process_priority 100 lands AFTER the copy and survives to render.
		if best == null or sk.get_bone_count() > best.get_bone_count():
			best = sk
	if best == null:
		print("[mirror] no skeleton -- disabled")
		return
	var h := best.find_bone("head")
	if h < 0:
		h = best.find_bone("Head")
	if h < 0:
		print("[mirror] no head bone on ", best.name, " -- disabled")
		return
	_mir_skel = best
	_mir_head = h
	# MetaHuman face bones have arbitrary rest orientations, so the viewer's basis can never be
	# written into bone space directly. Remember the rest pose and the viewer's neutral frame;
	# each frame apply only the DELTA since neutral, on top of rest.
	_mir_rest_global = best.get_bone_global_pose(h).basis.orthonormalized()
	_mir_ref_inv = _xr_cam.global_transform.basis.orthonormalized().inverse()
	# The character's own facing frame. Applying the delta in WORLD axes is wrong: this
	# character faces world -X, so its nod axis is Z while world X is its ROLL axis -- yaw
	# survived (both use world Y) but pitch came out as a head tilt. _frame_to_character stands
	# the viewer in FRONT of the character, so the horizontal direction head -> viewer is the
	# character's forward.
	var head_w: Vector3 = best.global_transform * best.get_bone_global_pose(h).origin
	var fwd := _xr_cam.global_transform.origin - head_w
	fwd.y = 0.0
	if fwd.length() < 0.001:
		fwd = Vector3(0, 0, 1)
	fwd = fwd.normalized()
	var zc := -fwd                                   # Basis forward is -Z
	var xc := Vector3.UP.cross(zc).normalized()
	_mir_cf = Basis(xc, Vector3.UP, zc)
	process_priority = 100
	print("[mirror] armed on ", best.name, " bones=", best.get_bone_count(),
		" head=", h, " fwd=", fwd)


func _mirror_tick() -> void:
	if _mir_skel == null or _mir_head < 0 or _xr_cam == null:
		return
	if not is_instance_valid(_mir_skel):
		return
	# Viewer head rotation since neutral, in the VIEWER's own frame.
	var rel := _mir_ref_inv * _xr_cam.global_transform.basis.orthonormalized()
	var e := rel.get_euler()
	# Reflection: a mirror preserves nodding and inverts yaw and roll.
	var dl := Basis.from_euler(Vector3(e.x, -e.y, -e.z))
	# Re-express that in world axes through the character's facing frame...
	var d := _mir_cf * dl * _mir_cf.inverse()
	# ...then into the skeleton's space, and apply on top of the head's rest pose.
	var sb := _mir_skel.global_transform.basis.orthonormalized()
	var want := (sb.inverse() * d * sb) * _mir_rest_global
	var parent := _mir_skel.get_bone_parent(_mir_head)
	var local := want
	if parent >= 0:
		local = _mir_skel.get_bone_global_pose(parent).basis.orthonormalized().inverse() * want
	_mir_skel.set_bone_pose_rotation(_mir_head, Quaternion(local.orthonormalized()).normalized())


# ---------------------------------------------------------------------------- hand tracking
# The Swan reports sys.pxr.tracking.status.hand_tracking=1 and the app holds
# com.picovr.permission.HAND_TRACKING, so OpenXR hand trackers should populate once the
# headset is worn. Drawn as per-joint spheres rather than a rigged hand mesh: no asset
# needed, and it renders *something* the moment tracking works, which is what makes it
# debuggable in headset. Joint transforms are in XR-origin space, so they parent there.
const HANDS_VISIBLE := true
const HAND_PATHS := ["/user/hand_tracker/left", "/user/hand_tracker/right"]

var _hand_dots: Array = []
var _hand_roots: Array = []
var _hand_mesh_ok := [false, false]          # [ [MeshInstance3D x N], [ ... ] ]
var _hands_logged := false


func _setup_hands() -> void:
	if not HANDS_VISIBLE or _xr_origin == null:
		return
	# Tank Commander VR's proven rig (scripts/xr_rig.gd): XRNode3D on the hand tracker ->
	# OpenXRFbHandTrackingMesh (the runtime's OWN skinned hand, zero bundled assets) ->
	# XRHandModifier3D posing it from the same tracker. Sphere joint markers were my own
	# invention and not what ships anywhere.
	for hi in HAND_PATHS.size():
		var root := XRNode3D.new()
		root.tracker = HAND_PATHS[hi]
		root.show_when_tracked = true
		if not ClassDB.class_exists("OpenXRFbHandTrackingMesh"):
			# Meta-only extension class. Constructing it on a PICO runtime throws, and a GDScript
			# runtime error aborts the WHOLE call chain -- _setup_eyes/_setup_face/_setup_voice
			# after it never run and print nothing at all. Bail to the dot fallback instead.
			_hand_mesh_ok[hi] = false
			print("[hands] OpenXRFbHandTrackingMesh class absent (Meta-only) -- using joint dots")
			continue
		var mesh = ClassDB.instantiate("OpenXRFbHandTrackingMesh")
		if mesh == null:
			_hand_mesh_ok[hi] = false
			print("[hands] could not instantiate FB hand mesh -- using joint dots")
			continue
		mesh.hand = hi   # 0 = HAND_LEFT, 1 = HAND_RIGHT
		mesh.openxr_fb_hand_tracking_mesh_unavailable.connect(
			func() -> void:
				# XR_FB_hand_tracking_mesh is a META extension. PICO may not implement it, in
				# which case there is no runtime hand mesh and the dot fallback is all we have.
				_hand_mesh_ok[hi] = false
				print("[hands] FB hand mesh UNAVAILABLE for ", HAND_PATHS[hi], " -- falling back to joint dots"))
		mesh.openxr_fb_hand_tracking_mesh_ready.connect(
			func() -> void:
				_hand_mesh_ok[hi] = true
				print("[hands] FB hand mesh ready for ", HAND_PATHS[hi]))
		root.add_child(mesh)
		var modifier := XRHandModifier3D.new()
		modifier.hand_tracker = HAND_PATHS[hi]
		mesh.add_child(modifier)
		_xr_origin.add_child(root)
		_hand_roots.append(root)
	_build_hand_dots()
	print("[hands] skinned hand meshes built for ", HAND_PATHS.size(), " hands")


# Kept only as the fallback for runtimes without XR_FB_hand_tracking_mesh.
func _build_hand_dots() -> void:
	var mesh := SphereMesh.new()
	mesh.radius = 0.008
	mesh.height = 0.016
	mesh.radial_segments = 6
	mesh.rings = 3
	for hi in HAND_PATHS.size():
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.95, 0.75, 0.55) if hi == 0 else Color(0.65, 0.85, 1.0)
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		var dots: Array = []
		for j in XRHandTracker.HAND_JOINT_MAX:
			var mi := MeshInstance3D.new()
			mi.mesh = mesh
			mi.material_override = mat
			mi.visible = false
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			_xr_origin.add_child(mi)
			dots.append(mi)
		_hand_dots.append(dots)


func _hands_tick() -> void:
	if _hand_dots.is_empty():
		return
	var seen := 0
	for hi in HAND_PATHS.size():
		var t := XRServer.get_tracker(HAND_PATHS[hi])
		var dots: Array = _hand_dots[hi]
		var live: bool = t != null and t is XRHandTracker and (t as XRHandTracker).has_tracking_data
		# The skinned mesh poses itself via XRHandModifier3D; dots are only for runtimes that
		# don't provide one, so never draw both.
		if hi < _hand_roots.size():
			(_hand_roots[hi] as Node3D).visible = live and _variant_hands
		if not live or _hand_mesh_ok[hi]:
			for d in dots:
				(d as MeshInstance3D).visible = false
			if live:
				seen += 1
			continue
		seen += 1
		var ht := t as XRHandTracker
		for j in XRHandTracker.HAND_JOINT_MAX:
			var mi := dots[j] as MeshInstance3D
			if ht.get_hand_joint_flags(j) & XRHandTracker.HAND_JOINT_FLAG_POSITION_VALID:
				mi.transform = ht.get_hand_joint_transform(j)
				mi.visible = _variant_hands
			else:
				mi.visible = false
	if not _hands_logged and seen > 0:
		_hands_logged = true
		print("[hands] tracking LIVE on ", seen, " hand(s); skinned=", _hand_mesh_ok)


func _hands_state() -> String:
	if _hand_dots.is_empty():
		return "n/a"
	return "live" if _hands_logged else "waiting"


# ------------------------------------------------------------------------------ eyes
# Two tiers, because the good one may not be reachable:
#   1. EYE GAZE -- if an OpenXR eye-gaze tracker is present, mirror where the viewer is
#      actually looking onto the character's eyes (same reflection as the head).
#   2. EYE CONTACT -- otherwise the character simply looks at the viewer. release.gd's
#      set_vr_gaze_target() already does this and needs no extension, so the eyes are alive
#      either way rather than staring through you.
const EYES_ENABLED := true
const GAZE_PATH := "/user/eyes_ext"
const GAZE_DIST := 2.0

var _gaze_node: Node3D
var _gaze_live := false
var _gaze_logged := false


func _setup_eyes() -> void:
	if not EYES_ENABLED or _rel == null or _xr_cam == null:
		return
	if not _rel.has_method("set_vr_gaze_target"):
		print("[eyes] release has no set_vr_gaze_target -- disabled")
		return
	_gaze_node = Node3D.new()
	_gaze_node.name = "GazeTarget"
	add_child(_gaze_node)
	_gaze_node.global_position = _xr_cam.global_transform.origin
	_rel.set_vr_gaze_target(_gaze_node)
	var pd = _rel.get("p")
	if pd is Dictionary:
		pd["eye_look_cam"] = true
	var t := XRServer.get_tracker(GAZE_PATH)
	print("[eyes] gaze target wired; eye-gaze tracker ", "present" if t != null else "ABSENT",
		" (falling back to eye contact)" if t == null else "")


func _reflected_gaze_direction(pose_basis: Basis) -> Vector3:
	var origin_basis := _xr_origin.global_basis if _xr_origin != null else Basis.IDENTITY
	var camera_basis := _xr_cam.global_basis if _xr_cam != null else Basis.IDENTITY
	# Eye pose is in tracking space. Remove the CURRENT head rotation so head
	# movement is not mistaken for eye movement, then mirror in avatar space.
	var local_dir := camera_basis.inverse() * (origin_basis * (-pose_basis.z))
	return _reflected_head_gaze(local_dir)


func _reflected_head_gaze(local_dir: Vector3) -> Vector3:
	var camera_basis := _xr_cam.global_basis if _xr_cam != null else Basis.IDENTITY
	var eye_angles := Basis.looking_at(local_dir, Vector3.UP).get_euler()
	var mirrored_eye := Basis.from_euler(Vector3(eye_angles.x, -eye_angles.y, -eye_angles.z))
	var mirrored_head := Basis.IDENTITY
	if _mirror_on:
		var h := (_mir_ref_inv * camera_basis).get_euler()
		mirrored_head = Basis.from_euler(Vector3(h.x, -h.y, -h.z))
	return (_mir_cf * mirrored_head * mirrored_eye * Vector3.FORWARD).normalized()


func _avatar_eye_origin() -> Vector3:
	var sk = _rel.get("_face_eye_skel") if _rel != null else null
	if sk is Skeleton3D and is_instance_valid(sk):
		var left := int(_rel.get("_eye_bone_l"))
		var right := int(_rel.get("_eye_bone_r"))
		if left >= 0 and right >= 0:
			return sk.global_transform * ((sk.get_bone_global_pose(left).origin + sk.get_bone_global_pose(right).origin) * 0.5)
	if _mir_skel != null and is_instance_valid(_mir_skel) and _mir_head >= 0:
		return _mir_skel.global_transform * _mir_skel.get_bone_global_pose(_mir_head).origin
	return _rel.global_position + Vector3.UP * 1.6 if _rel != null else Vector3.ZERO


func _eyes_tick() -> void:
	if _gaze_node == null or _xr_cam == null:
		return
	var t := XRServer.get_tracker(GAZE_PATH)
	var live := false
	var per_eye: Array = TrackingFrame.legacy_gaze(_native_frame) if _gaze_use_sensor else []
	if not per_eye.is_empty() and _tracking_focused():
		_gaze_raw = ((per_eye[0] as Vector3) + (per_eye[1] as Vector3)).normalized()
		_gaze_sample_at = Time.get_ticks_msec()
		_gaze_node.global_position = _avatar_eye_origin() + _reflected_head_gaze(_gaze_raw) * GAZE_DIST
		_gaze_source = "PICO per-eye"
		live = true
	elif _gaze_use_sensor and _tracking_focused() and t is XRPositionalTracker:
		for nm in ["default", "default_pose", "gaze", "aim", "grip"]:
			var pose := (t as XRPositionalTracker).get_pose(nm)
			if pose != null and pose.has_tracking_data:
				_gaze_raw = -pose.transform.basis.z
				_gaze_sample_at = Time.get_ticks_msec()
				_gaze_source = "EXT combined"
				_gaze_node.global_position = _avatar_eye_origin() + _reflected_gaze_direction(pose.transform.basis) * GAZE_DIST
				live = true
				break
	if not live:
		_gaze_source = "eye contact (not sensor)"
		_gaze_node.global_position = _xr_cam.global_position
	if live and not _gaze_logged:
		_gaze_logged = true
		print("[eyes] live gaze input; avatar-relative target enabled")
	_gaze_live = live
	# The harness mirrors the head after release.gd's process. Apply the eye aim
	# after that head write as well, using the current target rather than last frame.
	var pd = _rel.get("p") if _rel != null else null
	if pd is Dictionary:
		pd["eye_look_cam"] = true
		pd["eye_alive"] = false # No procedural darts or blinks may overwrite sensor channels.
	if _rel != null and _rel.has_method("_update_eyes"):
		_rel.call("_update_eyes", 0.0)
		if live and not per_eye.is_empty():
			for i in 2:
				var bone: int = _rel.get("_eye_bone_l") if i == 0 else _rel.get("_eye_bone_r")
				if bone < 0: continue
				var origin: Vector3 = _rel.call("_eye_world_pos", bone)
				_rel.call("_aim_eye", bone, origin + _reflected_head_gaze(per_eye[i]) * GAZE_DIST)


func _eyes_state() -> String:
	if _gaze_node == null:
		return "n/a"
	return "gaze" if _gaze_live else "contact"


# Set up the additions (mirror head-follow, hand markers, eye gaze) after the character is
# already visible, so none of them can block the reveal. Each is independently guarded and
# reports itself, so the log says exactly which ones armed.
func _setup_extras() -> void:
	# Each step announces itself BEFORE running. dax's log showed "[mirror] armed" then nothing
	# at all -- no error, no fallback print -- which is what a runtime fault mid-chain looks
	# like. With per-step markers the last line printed names the culprit.
	print("[extras] begin")
	_setup_mirror()
	print("[extras] mirror done")
	_setup_hands()
	print("[extras] hands done")
	_setup_eyes()
	print("[extras] eyes done")
	_setup_face()
	print("[extras] face done")
	_setup_voice()
	print("[extras] voice done")
	_setup_blink()
	_build_variant_label()
	_setup_hand_controls()
	_setup_tracking_status()
	print("[extras] ALL: mirror=", _mirror_state(), " hands=", _hands_state(),
		" eyes=", _eyes_state(), " face=", _face_state(), " blink=", _blink_state())


# ---------------------------------------------------------------- off-head XR capture
# Off-head, OpenXR reports shouldRender=false (the session never reaches VISIBLE), so Godot
# skips the swapchain entirely -- draw=0 prim=0, and nothing can be screenshotted. A plain
# SubViewport is a SEPARATE render target and is not gated by the XR session, so pointing one
# at the SAME World3D renders the real scene: the actual XR build's materials, mirror pose,
# hands and eyes -- verifiable without wearing the headset.
# Debug scaffolding: off in the shipping build. It costs a second render target (~vmem) and
# is only needed to verify the scene off-head -- see the SubViewport recipe in the KB. Flip to
# true, rebuild, and read user://xr_shot.png.
const XR_CAPTURE := false


func _xr_capture() -> void:
	var sv := SubViewport.new()
	sv.size = Vector2i(1280, 720)
	sv.own_world_3d = false
	sv.world_3d = get_viewport().find_world_3d()      # share the live scene, don't rebuild it
	sv.transparent_bg = false
	sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(sv)
	var cam := Camera3D.new()
	cam.fov = 38.0
	sv.add_child(cam)
	cam.current = true

	var head := Vector3(0, 1.55, 0)
	if _mir_skel != null and _mir_head >= 0:
		head = _mir_skel.global_transform * _mir_skel.get_bone_global_pose(_mir_head).origin
	# Stand where the viewer stands (in front of the character), looking at the head.
	var eye := head + (_xr_cam.global_transform.origin - head).normalized() * 0.6 		if _xr_cam else head + Vector3(0, 0, 0.6)
	cam.global_position = eye
	cam.look_at(head, Vector3.UP)

	for _i in range(90):
		await get_tree().process_frame
	var img := sv.get_texture().get_image()
	img.save_png("user://xr_shot.png")
	print("[xrcap] saved xr_shot.png  size=", img.get_size(), " head=", head)
	sv.render_target_update_mode = SubViewport.UPDATE_DISABLED


# ----------------------------------------------------------------- live face tracking
# The vendors plugin exposes PICO face tracking (`pico_xr_features/face_tracking`,
# OpenXRAndroidFaceTrackingExtension, /user/face_tracker). Godot surfaces it as an
# XRFaceTracker carrying Unified-Expressions blend shapes -- whose names map mechanically
# onto the ARKit names release.gd already drives (FACE_BLEND_SHAPE_JAW_OPEN -> "jawOpen").
# If it delivers data, this is the wearer's real face on the MetaHuman.
const FACE_TRACK := true
const FACE_PATH := "/user/face_tracker"

var _face_tracker: XRFaceTracker
var _face_map: Array = []        # [[shape_index, arkit_name], ...]
var _face_logged := false


func _arkit_name_for(enum_name: String) -> String:
	# FACE_BLEND_SHAPE_BROW_DOWN_LEFT -> browDownLeft
	var t := enum_name.replace("FACE_BLEND_SHAPE_", "").to_lower().split("_")
	var out := ""
	for i in t.size():
		out += t[i] if i == 0 else String(t[i]).capitalize()
	return out


func _setup_face() -> void:
	if not FACE_TRACK or _rel == null:
		return
	if not _rel.has_method("_set_blendshape"):
		print("[face] release has no _set_blendshape -- disabled")
		return
	_try_bind_face()
	if _face_tracker == null:
		print("[face] no face tracker at boot -- will keep watching (they can register late)")


# Trackers can appear asynchronously after the session settles -- the eye-gaze tracker did
# exactly that, going live well after setup ran. So this is retried from _face_tick rather
# than resolved once at boot.
func _try_bind_face() -> void:
	var candidate = XRServer.get_tracker(FACE_PATH)
	if not (candidate is XRFaceTracker):
		for tracker in XRServer.get_trackers(XRServer.TRACKER_FACE).values():
			if tracker is XRFaceTracker:
				candidate = tracker
				break
	if not (candidate is XRFaceTracker):
		return
	_face_tracker = candidate as XRFaceTracker
	_face_map.clear()
	for info in _face_tracker.get_property_list():
		if info.name == "has_tracking_data":
			_face_validity_property = true
	var constants := ClassDB.class_get_enum_constants("XRFaceTracker", "BlendShapeEntry")
	var blendshapes = _rel.get("_bs_map")
	for key in constants:
		var nm := String(key)
		if nm.begins_with("FT_") and nm != "FT_MAX":
			var target := _arkit_name_for(nm.replace("FT_", "FACE_BLEND_SHAPE_"))
			if blendshapes is Dictionary and blendshapes.has(target):
				_face_map.append([target, [ClassDB.class_get_integer_constant("XRFaceTracker", nm)]])
	var aliases := {
		"eyeBlinkLeft": ["FT_EYE_CLOSED_LEFT"], "eyeBlinkRight": ["FT_EYE_CLOSED_RIGHT"],
		"mouthClose": ["FT_MOUTH_CLOSED"],
		"mouthFunnel": ["FT_LIP_FUNNEL_UPPER_LEFT", "FT_LIP_FUNNEL_UPPER_RIGHT", "FT_LIP_FUNNEL_LOWER_LEFT", "FT_LIP_FUNNEL_LOWER_RIGHT"],
		"mouthPucker": ["FT_LIP_PUCKER_UPPER_LEFT", "FT_LIP_PUCKER_UPPER_RIGHT", "FT_LIP_PUCKER_LOWER_LEFT", "FT_LIP_PUCKER_LOWER_RIGHT"],
		"browInnerUp": ["FT_BROW_INNER_UP_LEFT", "FT_BROW_INNER_UP_RIGHT"],
		"cheekPuff": ["FT_CHEEK_PUFF_LEFT", "FT_CHEEK_PUFF_RIGHT"],
		"mouthRollUpper": ["FT_LIP_SUCK_UPPER_LEFT", "FT_LIP_SUCK_UPPER_RIGHT"],
		"mouthRollLower": ["FT_LIP_SUCK_LOWER_LEFT", "FT_LIP_SUCK_LOWER_RIGHT"],
		"mouthShrugUpper": ["FT_MOUTH_RAISER_UPPER"], "mouthShrugLower": ["FT_MOUTH_RAISER_LOWER"],
	}
	for target in aliases:
		if not (blendshapes is Dictionary) or not blendshapes.has(target):
			continue
		var indices: Array = []
		for constant in aliases[target]:
			if constant in constants:
				indices.append(ClassDB.class_get_integer_constant("XRFaceTracker", constant))
		if not indices.is_empty():
			_face_map.append([target, indices])
	print("[face] provider bound; mapped ", _face_map.size(), " actual ARKit shapes")


func _face_has_data() -> bool:
	if _face_tracker == null:
		return false
	if _face_validity_property:
		return bool(_face_tracker.get("has_tracking_data"))
	return not _face_tracker.blend_shapes.is_empty()


func _face_setup_tail() -> void:
	pass


var _face_poll := 0


func _face_tick() -> void:
	if _rel == null:
		return
	if _variant_face == "tracker" and not _bd_shapes.is_empty():
		for shape in _bd_shapes:
			if not String(shape).begins_with("eyeLook"):
				_rel.call("_set_blendshape", shape, _bd_shapes[shape])
		return
	if _face_tracker == null:
		# cheap poll (~1/s) so a late-registering tracker still gets picked up
		_face_poll += 1
		if _face_poll % 60 == 0:
			_try_bind_face()
		return
	if _variant_face != "tracker" or not _face_has_data() or _face_map.is_empty():
		return
	if not _face_logged:
		_face_logged = true
		print("[face] LIVE -- driving the MetaHuman from the wearer's face")
		# Face capture supersedes the canned emote performance.
		if _rel.has_method("_set_face_anim"):
			_rel.call("_set_face_anim", false)
	for e in _face_map:
		var value := 0.0
		for idx in e[1]:
			value += _face_tracker.get_blend_shape(idx)
		_rel.call("_set_blendshape", e[0], value / float(e[1].size()))


func _face_state() -> String:
	if _face_tracker == null:
		return "unavailable"
	return "data" if _face_has_data() and not _face_map.is_empty() else "waiting"


# ------------------------------------------------------------------- voice -> mouth
# Nothing in this app listened to the wearer. Until PICO's face tracker binds (it does not
# register off-head, and may not at all on this firmware), the microphone is the cheapest
# honest signal for "the mouth should move when I talk": capture the mic bus, take the RMS
# of each block, and drive the jaw/mouth ARKit shapes the character already has.
#
# This is amplitude, NOT phonemes -- it opens and closes in time with speech, it does not
# form words. Real visemes need the face tracker or an audio-to-viseme model.
const VOICE_DRIVEN_MOUTH := true
const VOICE_GAIN := 14.0          # RMS is small; scale into 0..1
const VOICE_ATTACK := 22.0        # fast open
const VOICE_RELEASE := 9.0        # slower close, so it doesn't chatter
# Amplitude alone gives a jaw that flaps open and shut -- readable as "talking", but every
# sound looks identical. Adding spectral BRIGHTNESS separates the two big visual classes of
# speech sound, which is what the eye actually reads at conversational distance:
#   bright (high zero-crossing rate: /s/ /t/ /i/ /e/) -> wide, spread lips, less jaw
#   dark   (low ZCR: /o/ /u/ /m/ /w/)                 -> rounded, funnelled lips, more jaw
# Still not phonemes -- no viseme model, no forced alignment. It is a two-axis approximation
# and it will not survive close inspection. It is the honest fallback for when PICO's face
# tracker doesn't bind.
const VOICE_SHAPES_OPEN := {          # driven by loudness
	"jawOpen": 1.0,
	"mouthLowerDownLeft": 0.20,
	"mouthLowerDownRight": 0.20,
}
const VOICE_SHAPES_WIDE := {          # driven by brightness
	"mouthSmileLeft": 0.35,
	"mouthSmileRight": 0.35,
	"mouthStretchLeft": 0.30,
	"mouthStretchRight": 0.30,
}
const VOICE_SHAPES_ROUND := {         # driven by darkness
	"mouthFunnel": 0.55,
	"mouthPucker": 0.35,
}

var _mic_player: AudioStreamPlayer
var _mic_capture: AudioEffectCapture
var _voice_level := 0.0
var _voice_bright := 0.5
var _voice_logged := false
var _dt_last := 0.016
var _mic_sample_at := -1
var _mic_frames := 0


func _setup_voice() -> void:
	if not VOICE_DRIVEN_MOUTH or _rel == null or not _microphone_allowed():
		return
	if _mic_player != null:
		if not _mic_player.playing:
			_mic_player.play()
		return
	if not _rel.has_method("_set_blendshape"):
		print("[voice] release has no _set_blendshape -- disabled")
		return
	# Dedicated bus so the mic is captured without being routed to the speakers (which would
	# feed straight back into the mic).
	var idx := AudioServer.get_bus_count()
	AudioServer.add_bus(idx)
	AudioServer.set_bus_name(idx, "MicCap")
	AudioServer.set_bus_mute(idx, true)
	_mic_capture = AudioEffectCapture.new()
	AudioServer.add_bus_effect(idx, _mic_capture)
	_mic_player = AudioStreamPlayer.new()
	_mic_player.stream = AudioStreamMicrophone.new()
	_mic_player.bus = "MicCap"
	add_child(_mic_player)
	_mic_player.play()
	print("[voice] mic capture started on bus ", idx)


func _voice_tick(dt: float) -> void:
	if _mic_capture == null or _rel == null:
		return
	var frames := _mic_capture.get_frames_available()
	if frames > 0:
		var buf := _mic_capture.get_buffer(frames)
		_voice_process_pcm(buf, dt)
	else:
		_voice_level = lerpf(_voice_level, 0.0, clampf(dt * VOICE_RELEASE, 0.0, 1.0))
	_voice_apply_shapes()


func _voice_process_pcm(buf: PackedVector2Array, dt: float) -> void:
	if not buf.is_empty():
		_mic_sample_at = Time.get_ticks_msec()
		_mic_frames += buf.size()
		var sum := 0.0
		for v in buf:
			sum += (v.x * v.x + v.y * v.y) * 0.5
		var rms: float = sqrt(sum / float(max(buf.size(), 1)))
		# zero-crossings on the mono mix -> 0 (dark/rounded) .. 1 (bright/spread)
		var zc := 0
		var prev := 0.0
		for v in buf:
			var mono: float = (v.x + v.y) * 0.5
			if (mono >= 0.0) != (prev >= 0.0):
				zc += 1
			prev = mono
		var zcr: float = float(zc) / float(max(buf.size(), 1))
		var bright: float = clampf(remap(zcr, 0.02, 0.22, 0.0, 1.0), 0.0, 1.0)
		_voice_bright = lerpf(_voice_bright, bright, clampf(dt * 12.0, 0.0, 1.0))
		var target: float = clampf(rms * VOICE_GAIN, 0.0, 1.0)
		# Asymmetric smoothing: snap open, ease closed.
		var k: float = VOICE_ATTACK if target > _voice_level else VOICE_RELEASE
		_voice_level = lerpf(_voice_level, target, clampf(dt * k, 0.0, 1.0))
		if not _voice_logged and _voice_level > 0.15:
			_voice_logged = true
			print("[voice] LIVE -- mouth following the microphone")


func _voice_apply_shapes() -> void:
	# Explicit voice mode remains voice even when an optional face provider exists.
	# Zero-crossing rate is a cheap brightness proxy -- no FFT needed, and it costs nothing
	# next to the RMS pass we already do.
	var open_amt: float = _voice_level
	var wide: float = _voice_bright * _voice_level
	var round_amt: float = (1.0 - _voice_bright) * _voice_level
	for k2 in VOICE_SHAPES_OPEN:
		_rel.call("_set_blendshape", k2, open_amt * float(VOICE_SHAPES_OPEN[k2]))
	for k2 in VOICE_SHAPES_WIDE:
		_rel.call("_set_blendshape", k2, wide * float(VOICE_SHAPES_WIDE[k2]))
	for k2 in VOICE_SHAPES_ROUND:
		_rel.call("_set_blendshape", k2, round_amt * float(VOICE_SHAPES_ROUND[k2]))


func _voice_state() -> String:
	if _mic_capture == null:
		return "n/a"
	return "%.2f" % _voice_level


# ---------------------------------------------------------------------------- blinks
# The character blinked on a TIMER (release.gd's _update_blink) -- believable, but nothing to
# do with the wearer. Two real sources, in preference order:
#
#   1. XRFaceTracker eyeBlinkLeft/Right. Already covered by _face_tick's enum-derived mapping,
#      so if the face tracker ever binds, real blinks arrive for free and this stays out of it.
#   2. Per-eye trackers. The vendors plugin exposes XR_ANDROID_eye_tracking as
#      /user/eye_tracker_android/left|right. There is NO blink value anywhere in the plugin --
#      I checked the binary -- but a tracked eye that stops reporting is, in practice, a closed
#      eye. So loss of per-eye tracking drives the blink shape.
#
# Honest limit: (2) infers a blink from tracking dropout. It will also fire if tracking is lost
# for any other reason, and it cannot distinguish a wink-length blink from a lost eye.
const BLINK_ENABLED := true
const EYE_PATHS := ["/user/eye_tracker_android/left", "/user/eye_tracker_android/right"]
const BLINK_SHAPES := ["eyeBlinkLeft", "eyeBlinkRight"]
const BLINK_ATTACK := 30.0
const BLINK_RELEASE := 14.0

var _blink := [0.0, 0.0]
var _blink_src := "none"
var _blink_logged := false


func _setup_blink() -> void:
	if not BLINK_ENABLED or _rel == null or not _rel.has_method("_set_blendshape"):
		return
	var found := 0
	for p in EYE_PATHS:
		if XRServer.get_tracker(p) != null:
			found += 1
	print("[blink] per-eye trackers present: ", found, "/", EYE_PATHS.size())


func _blink_tick(dt: float) -> void:
	if _rel == null or not _rel.has_method("_set_blendshape"):
		return
	if _variant_face == "emote":
		_blink_src = "performance"
		return
	var sensor: Dictionary = TrackingFrame.sensor_blinks(_native_frame, _bd_shapes)
	if not sensor.is_empty():
		_blink_src = sensor.source
		_blink = [float(sensor.left), float(sensor.right)] # Direct closure preserves short blinks/winks.
	elif _tracking_focused() and _face_has_data():
		_blink_src = "XR face"
		_blink = [_face_tracker.get_blend_shape(XRFaceTracker.FT_EYE_CLOSED_LEFT), _face_tracker.get_blend_shape(XRFaceTracker.FT_EYE_CLOSED_RIGHT)]
	else:
		# Tracking loss is not a blink. Neutral lids are explicitly labelled unavailable.
		_blink_src = "unavailable"
		_blink = [lerpf(float(_blink[0]), 0.0, minf(dt * 20, 1)), lerpf(float(_blink[1]), 0.0, minf(dt * 20, 1))]
	for i in 2:
		_rel.call("_set_blendshape", BLINK_SHAPES[i], _blink[i])


func _blink_state() -> String:
	return _blink_src


# ---------------------------------------------------------------- mirror on/off + re-centre
# NOTE: these were destroyed once by an offset-based edit that spliced the file between two
# function names and swallowed everything in between. The script then failed to PARSE, so
# _boot() never ran, use_xr was never set, and the app looked like "doesn't launch" while the
# OpenXR session itself came up fine. Parse errors surface at runtime on device, not at export.
var _mirror_on := true


func _toggle_mirror() -> void:
	_mirror_on = not _mirror_on
	if _mirror_on:
		# Re-centre on switch-on: the neutral reference is captured at boot, i.e. while the
		# headset is still being put on. Look straight at him and click twice to redefine
		# "straight ahead" as wherever you are now.
		_recentre_mirror()
	elif _mir_skel != null and _mir_head >= 0 and is_instance_valid(_mir_skel):
		# Hand the head back to the rig rather than leaving it frozen mid-turn.
		_mir_skel.set_bone_pose_rotation(_mir_head,
			Quaternion(_mir_skel.get_bone_rest(_mir_head).basis.orthonormalized()).normalized())
	print("[mirror] ", "ON" if _mirror_on else "OFF")


func _recentre_mirror() -> void:
	if _mir_skel == null or _xr_cam == null:
		return
	_mir_ref_inv = _xr_cam.global_transform.basis.orthonormalized().inverse()
	var head_w: Vector3 = _mir_skel.global_transform * _mir_skel.get_bone_global_pose(_mir_head).origin
	var fwd := _xr_cam.global_transform.origin - head_w
	fwd.y = 0.0
	if fwd.length() < 0.001:
		fwd = Vector3(0, 0, 1)
	fwd = fwd.normalized()
	var zc := -fwd
	_mir_cf = Basis(Vector3.UP.cross(zc).normalized(), Vector3.UP, zc)
	print("[mirror] re-centred; fwd=", fwd)


func _mirror_state() -> String:
	if _mir_skel == null:
		return "n/a"
	return "on" if _mirror_on else "off"


# ============================================================== A/B/C/D VARIANT CYCLER
# Several things here are genuinely unverified on a Swan: whether PICO's face tracker binds at
# all, whether the Meta hand-mesh extension exists on this runtime, and whether mirrored head
# motion reads better than simply looking at the viewer. Rather than guess and ship one answer,
# ship all four and let the person with the headset report back.
#
# RIGHT controller B cycles A -> B -> C -> D. The current variant is shown on a large label
# in front of the character, so it can be read and reported without a cable.
const VARIANTS := [
	{
		"id": "A",
		"name": "AUTO LIVE",
		"desc": "Sensor face when valid; otherwise local mic mouth. Live eyes when available.",
		"face": "tracker", "hands": true, "mirror": true, "emote": false,
	},
	{
		"id": "B",
		"name": "VOICE FACE",
		"desc": "Your VOICE drives the mouth (mic). Mirrored head. Hands if available.",
		"face": "voice", "hands": true, "mirror": true, "emote": false,
	},
	{
		"id": "C",
		"name": "PERFORMANCE",
		"desc": "Canned acted performance, no live input. Mirrored head.",
		"face": "emote", "hands": false, "mirror": true, "emote": true,
	},
	{
		"id": "D",
		"name": "EYE CONTACT",
		"desc": "No mirroring - he simply looks at YOU. Voice drives the mouth.",
		"face": "voice", "hands": false, "mirror": false, "emote": false,
	},
]

var _variant := 0 if OS.has_feature("pico") else 3
var _variant_label: Label3D


func _build_variant_label() -> void:
	if _variant_label != null or _rel == null:
		return
	_variant_label = Label3D.new()
	_variant_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_variant_label.no_depth_test = true
	_variant_label.font_size = 36
	_variant_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_variant_label.width = 650.0
	_variant_label.outline_size = 6
	_variant_label.modulate = Color(1, 1, 1)
	_variant_label.outline_modulate = Color(0, 0, 0, 0.9)
	_variant_label.pixel_size = 0.0012
	add_child(_variant_label)
	# Below the character's head so it never covers the face being judged.
	var head := Vector3(0, 1.2, 0)
	if _mir_skel != null and _mir_head >= 0:
		head = _mir_skel.global_transform * _mir_skel.get_bone_global_pose(_mir_head).origin
		head.y -= 0.55
	_variant_label.global_position = head
	_apply_variant()


func _cycle_variant() -> void:
	_variant = (_variant + 1) % VARIANTS.size()
	_apply_variant()


func _apply_variant() -> void:
	_clear_live_shapes()
	var v: Dictionary = VARIANTS[_variant]
	_gaze_use_sensor = _variant != 3
	_mirror_on = bool(v["mirror"])
	if not _mirror_on and _mir_skel != null and _mir_head >= 0 and is_instance_valid(_mir_skel):
		_mir_skel.set_bone_pose_rotation(_mir_head,
			Quaternion(_mir_skel.get_bone_rest(_mir_head).basis.orthonormalized()).normalized())
	_variant_face = String(v["face"])
	_variant_hands = bool(v["hands"])
	if _rel != null and _rel.has_method("_set_face_anim"):
		_rel.call("_set_face_anim", bool(v["emote"]))
	if _variant_label:
		_variant_label.text = "%s  â€”  %s
%s

Index pinch: mode | hold: menu
Right middle pinch: voice" % [
			v["id"], v["name"], v["desc"]]
	print("[variant] ", v["id"], " ", v["name"], "  face=", v["face"],
		" hands=", v["hands"], " mirror=", v["mirror"])


var _variant_face := "tracker"
var _variant_hands := true


func _variant_state() -> String:
	return String(VARIANTS[_variant]["id"])


func _microphone_allowed() -> bool:
	return OS.get_name() != "Android" or "android.permission.RECORD_AUDIO" in OS.get_granted_permissions()


func _refresh_microphone() -> void:
	if not _microphone_allowed():
		if _mic_player != null and _mic_player.playing:
			_mic_player.stop()
		return
	if _mic_player == null or not _mic_player.playing:
		_setup_voice()


func _setup_hand_controls() -> void:
	if _hand_controls != null or _xr_cam == null:
		return
	_hand_controls = load("res://scenes/hand_controls.gd").new()
	_hand_controls.set("host", self)
	_hand_controls.set("camera", _xr_cam)
	_hand_controls.process_priority = 150
	_hand_controls.connect("action_requested", _on_hand_action)
	add_child(_hand_controls)
	var xr := XRServer.find_interface("OpenXR")
	if xr != null:
		for sig in ["session_visible", "session_stopping"]:
			if xr.has_signal(sig):
				xr.connect(sig, Callable(_hand_controls, "set_input_active").bind(false))
		if xr.has_signal("session_focussed"):
			xr.connect("session_focussed", Callable(_hand_controls, "set_input_active").bind(true))
		if xr.has_method("get_session_state"):
			_hand_controls.call("set_input_active", int(xr.call("get_session_state")) == 5) # XR_SESSION_STATE_FOCUSED


func _controls_status() -> String:
	var mic := "permission needed" if not _microphone_allowed() else ("%.2f" % _voice_level)
	var hands := 0
	for path in HAND_PATHS:
		var tracker := XRServer.get_tracker(path) as XRHandTracker
		if tracker != null and tracker.has_tracking_data:
			hands += 1
	return "Mode %s | Hands %s/2\nEye input: %s | Face: %s\nMicrophone: %s" % [_variant_state(), hands, _eyes_state(), _face_state(), mic]


func _on_hand_action(action: String) -> void:
	match action:
		"next_mode": _cycle_variant()
		"previous_mode":
			_variant = posmod(_variant - 1, VARIANTS.size())
			_apply_variant()
		"mode_a", "mode_b", "mode_c", "mode_d":
			_variant = ["mode_a", "mode_b", "mode_c", "mode_d"].find(action)
			_apply_variant()
		"character": _try_switch()
		"recenter":
			_recentre_mirror()
		"mirror": _toggle_mirror()
		"eyes": _gaze_use_sensor = not _gaze_use_sensor
		"quality":
			_adaptive = false
			_apply_quality((_quality_idx + 1) % QUALITY.size())
		"lighting":
			_toggle_rel("_set_color_cycle", "_color_cycle")
		"body": _toggle_rel("_set_body_anim", "_body_anim_on")
		"shadows": _toggle_shadows()
		"info": _toggle_hud()
		"microphone":
			_request_runtime_permissions()
			_refresh_microphone()
		"record":
			_raw_recorder.start(Time.get_ticks_msec())
			_record_started = true


# Native providers remain independent: sensor eyes/blinks can coexist with microphone mouth.
const TrackingFrame = preload("res://scenes/swan_tracking_frame.gd")
const RawRecorder = preload("res://scenes/swan_raw_recorder.gd")
var _native_frame: Dictionary = {}
var _bd_shapes: Dictionary = {}
var _last_bd_shapes: Dictionary = {}
var _raw_recorder = RawRecorder.new()
var _record_started := false
var _tracking_label: Label3D
var _status_clock := 0.0
var _log_clock := 0.0
var _gaze_raw := Vector3.ZERO
var _gaze_source := "unavailable"
var _gaze_sample_at := -1
var _was_focused := false

func _tracking_focused() -> bool:
	if OS.get_name() != "Android":
		return true
	var xr := XRServer.find_interface("OpenXR")
	return xr != null and xr.is_initialized() and int(xr.get_session_state()) == 5

func _read_swan_frame() -> void:
	var focused := _tracking_focused()
	if _was_focused and not focused and _variant_face != "emote":
		_clear_live_shapes()
	_was_focused = focused
	if Engine.has_singleton("SwanTracking"):
		_native_frame = Engine.get_singleton("SwanTracking").get_snapshot()
	_bd_shapes = TrackingFrame.face_shapes(_native_frame)
	# Clear every channel which lost validity, including brow/smile held in the previous frame.
	if _rel != null and _variant_face != "emote":
		for shape in _last_bd_shapes:
			if not _bd_shapes.has(shape):
				_rel.call("_set_blendshape", shape, 0.0)
	_last_bd_shapes = _bd_shapes.duplicate()

func _mouth_uses_voice() -> bool:
	return _tracking_focused() and (_variant_face == "voice" or (_variant_face == "tracker" and not _bd_shapes.has("jawOpen") and not _face_has_data()))

func _clear_live_shapes() -> void:
	if _rel == null or not _rel.has_method("_set_blendshape"):
		return
	for shape in TrackingFrame.BD_NAMES:
		_rel.call("_set_blendshape", shape, 0.0)
	_voice_level = 0.0
	if _mic_capture != null:
		_mic_capture.clear_buffer()

func _setup_tracking_status() -> void:
	if _tracking_label != null:
		return
	_tracking_label = Label3D.new()
	_tracking_label.font_size = 32
	_tracking_label.pixel_size = 0.001
	_tracking_label.outline_size = 5
	_tracking_label.no_depth_test = true
	_tracking_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_tracking_label.modulate = Color(0.65, 1.0, 0.85)
	add_child(_tracking_label)
	var head := _avatar_eye_origin()
	_tracking_label.global_position = head + _mir_cf.x * 0.85 + Vector3(0, -0.25, 0)

func _permission_state(permission: String) -> String:
	if OS.get_name() != "Android":
		return "desktop"
	var granted = _native_frame.get("granted_permissions", [])
	return "granted" if permission in granted else "not reported"

func _tracking_status_tick(dt: float) -> void:
	if _rel == null:
		return
	var now := Time.get_ticks_msec()
	var gaze_age: int = now - _gaze_sample_at if _gaze_sample_at >= 0 else -1
	var mic_age: int = now - _mic_sample_at if _mic_sample_at >= 0 else -1
	var camera_source := "BD CAMERA" if TrackingFrame.bd_shapes(_native_frame).has("jawOpen") else "PICO legacy CAMERA"
	var mouth: String = camera_source if _variant_face == "tracker" and _bd_shapes.has("jawOpen") else ("MIC estimate" if _mouth_uses_voice() else _variant_face)
	var values = _rel.get("_bs_values")
	var jaw: float = float(values.get("jawOpen", 0.0)) if values is Dictionary else 0.0
	var row := _native_frame.duplicate(true)
	row.merge({"gaze_live": _gaze_live, "gaze_direction": [_gaze_raw.x, _gaze_raw.y, _gaze_raw.z], "gaze_age_ms": gaze_age, "gaze_age_kind": "active Godot pose query; no hardware timestamp", "blink_source": _blink_src, "blink_left": _blink[0], "blink_right": _blink[1], "mouth_source": mouth, "jaw": jaw, "mic_level": _voice_level, "mic_frames": _mic_frames, "mic_age_ms": mic_age, "mode": _variant_state(), "driver_enabled": bool(_rel.get("p").get("eye_look_cam", false))}, true)
	row["gaze_source"] = _gaze_source
	row["gaze_tracker_created"] = XRServer.get_tracker(GAZE_PATH) != null
	row["mic_capture_created"] = _mic_capture != null
	if not _record_started and _tracking_focused():
		_raw_recorder.start(now)
		_record_started = true
	_raw_recorder.capture(row, now)
	_status_clock += dt
	_log_clock += dt
	if _log_clock >= 1.0:
		_log_clock = 0.0
		var log_row := row.duplicate()
		log_row.erase("face_weights") # Raw 52 weights go only to the local recording.
		log_row.erase("legacy_face_weights")
		print("[swan-live] ", JSON.stringify(log_row))
	if _status_clock < 0.25 or _tracking_label == null:
		return
	_status_clock = 0.0
	var n := _native_frame
	_tracking_label.text = "SWAN FACE / EYES TEST  |  %s\nEXT gaze %s | tracker %s | live %s | age %sms\nGaze %.2f %.2f %.2f | driver %s\nPICO lids ext %s | tracker %s | age %sms\nBlink %s  L %.2f R %.2f | result %s\nBD face ext %s | tracker %s | age %sms\nFace modes %s | create %s | sample %s\nFace valid upper %s / lower %s | jaw %.2f\nMouth: %s | mic age %sms\nPermission ETFR %s | face %s | mic %s\n60s RAW: %s | %s samples | dropped %s" % [
		_variant_state(), n.get("ext_gaze_extension", "?"), row.gaze_tracker_created, _gaze_live, gaze_age,
		_gaze_raw.x, _gaze_raw.y, _gaze_raw.z, row.driver_enabled,
		n.get("pico_eye_extension", "?"), n.get("eye_created", false), n.get("eye_age_ms", -1),
		_blink_src, _blink[0], _blink[1], n.get("eye_sample_result", n.get("eye_create_result", "not called")),
		n.get("bd_extension", "?"), n.get("face_created", false), n.get("face_age_ms", -1),
		n.get("face_modes", []), n.get("face_create_result", "not called"), n.get("face_sample_result", "not called"),
		n.get("face_upper_valid", false), n.get("face_lower_valid", false), jaw, mouth, mic_age,
		_permission_state("com.pico.xrpermission.ETFR"), _permission_state("com.picovr.permission.FACE_TRACKING"), _permission_state("android.permission.RECORD_AUDIO"),
		("RECORDING" if _raw_recorder.active else ("saved locally" if _raw_recorder.completed else ("saving" if _record_started else "waiting"))) if _raw_recorder.error.is_empty() else _raw_recorder.error, _raw_recorder.samples, _raw_recorder.dropped]
	_tracking_label.text += "\nLegacy API eye %s / face %s | started %s\nLegacy face age %s | eye age %s | results %s / %s" % [n.get("xrGetEyeTrackingDataPICO", false), n.get("xrGetFaceTrackingDataPICO", false), n.get("legacy_started", false), n.get("legacy_face_age_ms", -1), n.get("legacy_eye_age_ms", -1), n.get("legacy_face_sample_result", n.get("legacy_set_mode_result", "not called")), n.get("legacy_eye_sample_result", n.get("legacy_start_result", "not called"))]
	_tracking_label.text += "\nGaze source: " + _gaze_source
	_tracking_label.text += "\nMic capture %s | frames %s | eye permission %s" % [row.mic_capture_created, _mic_frames, _permission_state("com.picovr.permission.EYE_TRACKING")]

func _exit_tree() -> void:
	_raw_recorder.finish()
