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
	if shapes.has("eyeBlinkLeft") and shapes.has("eyeBlinkRight"):
		return {"source": "BD camera", "left": shapes.eyeBlinkLeft, "right": shapes.eyeBlinkRight}
	return {}
