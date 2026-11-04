extends RefCounted
## XR_BD_facial_simulation has its OWN index order. This is not PXR's 72-float order.
## Source: Khronos OpenXR-SDK openxr.h, XrFaceExpressionBD (revision 1).
const BD_NAMES := [
	"browDownLeft", "browDownRight", "browInnerUp", "browOuterUpLeft", "browOuterUpRight",
	"eyeBlinkLeft", "eyeLookDownLeft", "eyeLookInLeft", "eyeLookOutLeft", "eyeLookUpLeft", "eyeSquintLeft", "eyeWideLeft",
	"eyeBlinkRight", "eyeLookDownRight", "eyeLookInRight", "eyeLookOutRight", "eyeLookUpRight", "eyeSquintRight", "eyeWideRight",
	"noseSneerLeft", "noseSneerRight", "cheekPuff", "cheekSquintLeft", "cheekSquintRight",
	"mouthClose", "mouthFunnel", "mouthPucker", "mouthLeft", "mouthRight", "mouthSmileLeft", "mouthSmileRight",
	"mouthFrownLeft", "mouthFrownRight", "mouthDimpleLeft", "mouthDimpleRight", "mouthStretchLeft", "mouthStretchRight",
	"mouthRollLower", "mouthRollUpper", "mouthShrugLower", "mouthShrugUpper", "mouthPressLeft", "mouthPressRight",
	"mouthLowerDownLeft", "mouthLowerDownRight", "mouthUpperUpLeft", "mouthUpperUpRight", "jawForward", "jawLeft", "jawRight", "jawOpen", "tongueOut",
]
const STALE_MS := 250
const PXR_NAMES := [
	"eyeLookDownLeft", "noseSneerLeft", "eyeLookInLeft", "browInnerUp", "browDownRight", "mouthClose", "mouthLowerDownRight", "jawOpen", "mouthUpperUpRight", "mouthShrugUpper", "mouthFunnel", "eyeLookInRight", "eyeLookDownRight", "noseSneerRight", "mouthRollUpper", "jawRight", "browDownLeft", "mouthShrugLower", "mouthRollLower", "mouthSmileLeft", "mouthPressLeft", "mouthSmileRight", "mouthPressRight", "mouthDimpleRight", "mouthLeft", "jawForward", "eyeSquintLeft", "mouthFrownLeft", "eyeBlinkLeft", "cheekSquintLeft", "browOuterUpLeft", "eyeLookUpLeft", "jawLeft", "mouthStretchLeft", "mouthPucker", "eyeLookUpRight", "browOuterUpRight", "cheekSquintRight", "eyeBlinkRight", "mouthUpperUpLeft", "mouthFrownRight", "eyeSquintRight", "mouthStretchRight", "cheekPuff", "eyeLookOutLeft", "eyeLookOutRight", "eyeWideRight", "eyeWideLeft", "mouthRight", "mouthDimpleLeft", "mouthLowerDownLeft", "tongueOut",
]

static func fresh(frame: Dictionary, key: String) -> bool:
	var age := int(frame.get(key, -1))
	return age >= 0 and age <= STALE_MS and bool(frame.get("focused", false))

static func upper_shape(name: String) -> bool:
	return name.begins_with("eye") or name.begins_with("brow") or name.begins_with("cheekSquint")

static func bd_shapes(frame: Dictionary) -> Dictionary:
	var result := {}
	var weights = frame.get("face_weights", [])
	if not fresh(frame, "face_age_ms") or weights.size() != BD_NAMES.size():
		return result
	# Reject corrupt frames as a unit; do not send NaN into a skinned mesh.
	for w in weights:
		if not is_finite(float(w)):
			return {}
	for i in BD_NAMES.size():
		var name: String = BD_NAMES[i]
		var valid: bool = frame.get("face_upper_valid", false) if upper_shape(name) else frame.get("face_lower_valid", false)
		if valid:
			result[name] = clampf(float(weights[i]), 0.0, 1.0)
	return result

static func sensor_blinks(frame: Dictionary, shapes: Dictionary) -> Dictionary:
	if fresh(frame, "eye_age_ms") and bool(frame.get("eye_valid", false)):
		var l := float(frame.get("openness_left", NAN))
		var r := float(frame.get("openness_right", NAN))
		if is_finite(l) and is_finite(r) and l >= 0 and l <= 1 and r >= 0 and r <= 1:
			return {"source": "PICO openness", "left": 1.0 - l, "right": 1.0 - r}
	if fresh(frame, "legacy_eye_age_ms") and bool(frame.get("legacy_eye_valid", false)):
		var l := float(frame.get("legacy_openness_left", NAN))
		var r := float(frame.get("legacy_openness_right", NAN))
		if is_finite(l) and is_finite(r) and l >= 0 and l <= 1 and r >= 0 and r <= 1:
			return {"source": "PICO legacy openness", "left": 1.0 - l, "right": 1.0 - r}
	if shapes.has("eyeBlinkLeft") and shapes.has("eyeBlinkRight"):
		return {"source": "face camera", "left": shapes.eyeBlinkLeft, "right": shapes.eyeBlinkRight}
	return {}

static func legacy_shapes(frame: Dictionary) -> Dictionary:
	var result := {}
	var weights = frame.get("legacy_face_weights", [])
	if not fresh(frame, "legacy_face_age_ms") or not frame.get("legacy_face_valid", false) or weights.size() != 72:
		return result
	for i in 52:
		if not is_finite(float(weights[i])):
			return {}
	for i in 52:
		var valid: bool = frame.get("legacy_upper_valid", false) if upper_shape(PXR_NAMES[i]) else frame.get("legacy_lower_valid", false)
		if valid:
			result[PXR_NAMES[i]] = clampf(float(weights[i]), 0.0, 1.0)
	return result

static func face_shapes(frame: Dictionary) -> Dictionary:
	var result := legacy_shapes(frame)
	result.merge(bd_shapes(frame), true) # Official BD wins each valid channel.
	return result

static func legacy_gaze(frame: Dictionary) -> Array:
	var raw = frame.get("legacy_gaze_vectors", [])
	if not fresh(frame, "legacy_eye_age_ms") or not frame.get("legacy_gaze_valid", false) or raw.size() != 9:
		return []
	var result := []
	for i in [0, 3]:
		var dir := Vector3(float(raw[i]), float(raw[i + 1]), float(raw[i + 2]))
		if not dir.is_finite() or dir.length_squared() < 0.25 or dir.length_squared() > 2.25 or dir.z >= -0.1:
			return []
		result.append(dir.normalized())
	return result
