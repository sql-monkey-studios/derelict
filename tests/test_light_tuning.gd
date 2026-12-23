extends SceneTree
## Headless LightTuning invariant tests (#637). Run: godot --headless --path . -s tests/test_light_tuning.gd
## The limits come from the constants' own comments and docs/design.md "Lit terrain", not from the current values.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_face_depth()
	test_fractions()
	test_positive_values()
	test_energies()
	test_colours()
	test_half_angle()
	test_helpers()
	print("light tuning tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func in_unit(c: Color) -> bool:
	return c.r >= 0.0 and c.r <= 1.0 and c.g >= 0.0 and c.g <= 1.0 and c.b >= 0.0 and c.b <= 1.0


func test_face_depth() -> void:
	check(LightTuning.FACE_DEPTH >= 1, "FACE_DEPTH is at least 1 (%d)" % LightTuning.FACE_DEPTH)
	check(LightTuning.FACE_DEPTH <= 6, "FACE_DEPTH is at most 6 so a one-tile wall keeps a 4 px occluder (%d)" % LightTuning.FACE_DEPTH)
	check(16 - 2 * LightTuning.FACE_DEPTH >= 4, "a one-tile wall's occluder stays at least 4 px thick")


func test_fractions() -> void:
	check(LightTuning.BATTERY_LOW > 0.0 and LightTuning.BATTERY_LOW < 1.0, "BATTERY_LOW is in (0, 1)")
	check(LightTuning.BATTERY_EMPTY_SCALE > 0.0 and LightTuning.BATTERY_EMPTY_SCALE <= 1.0, "BATTERY_EMPTY_SCALE is in (0, 1]")


func test_positive_values() -> void:
	var values := {
		"BATTERY_LIFE_SEC": LightTuning.BATTERY_LIFE_SEC,
		"BATTERY_SWAP_TIME": LightTuning.BATTERY_SWAP_TIME,
		"FLASHLIGHT_RANGE": LightTuning.FLASHLIGHT_RANGE,
		"FEET_RADIUS": LightTuning.FEET_RADIUS,
		"MUZZLE_RADIUS": LightTuning.MUZZLE_RADIUS,
		"HEADLAMP_RADIUS": LightTuning.HEADLAMP_RADIUS,
		"EMERGENCY_RADIUS": LightTuning.EMERGENCY_RADIUS,
	}
	for k in values:
		check(float(values[k]) > 0.0, "%s is positive (%s)" % [k, str(values[k])])


func test_energies() -> void:
	var values := {
		"FLASHLIGHT_ENERGY": LightTuning.FLASHLIGHT_ENERGY,
		"FEET_ENERGY": LightTuning.FEET_ENERGY,
		"MUZZLE_ENERGY": LightTuning.MUZZLE_ENERGY,
		"HEADLAMP_ENERGY": LightTuning.HEADLAMP_ENERGY,
		"EMERGENCY_ENERGY": LightTuning.EMERGENCY_ENERGY,
	}
	for k in values:
		check(float(values[k]) > 0.0, "%s is positive (%s)" % [k, str(values[k])])


func test_colours() -> void:
	var colours := {
		"AMBIENT": LightTuning.AMBIENT,
		"FLASHLIGHT_COLOR": LightTuning.FLASHLIGHT_COLOR,
		"HEADLAMP_COLOR": LightTuning.HEADLAMP_COLOR,
		"EMERGENCY_COLOR": LightTuning.EMERGENCY_COLOR,
	}
	for k in colours:
		check(in_unit(colours[k]), "%s channels are in [0, 1]" % k)
	# The helper itself must be able to reject an out-of-range colour.
	check(not in_unit(Color(1.2, 0.5, 0.5)), "in_unit rejects an over-range channel")
	check(not in_unit(Color(0.5, -0.1, 0.5)), "in_unit rejects a negative channel")


func test_half_angle() -> void:
	var a := LightTuning.FLASHLIGHT_HALF_ANGLE_DEG
	check(a > 0.0 and a < 90.0, "FLASHLIGHT_HALF_ANGLE_DEG is in (0, 90) (%s)" % str(a))


func test_helpers() -> void:
	# The documented fade: full strength at BATTERY_LOW, BATTERY_EMPTY_SCALE at empty, so empty must not exceed full.
	check(LightTuning.BATTERY_EMPTY_SCALE <= 1.0, "the low-charge fade never brightens the beam")
	check(LightTuning.BATTERY_FLICKER_RATE >= 0.0 and LightTuning.BATTERY_FLICKER_TIME >= 0.0, "flicker rate and time are not negative")
