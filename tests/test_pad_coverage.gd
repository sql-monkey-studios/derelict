extends SceneTree
## Controller guard (#346): every gameplay action has a pad binding or a listed exemption. docs/design.md
## ("Overworld slice 1"): "every gameplay action has a pad binding". Walks InputMap.get_actions().
## Run: godot --headless --path . -s tests/test_pad_coverage.gd. Exits 1 on any failure.

## Debug-only actions, named exactly (not a prefix guess, so a new gameplay action named weight_* or debug_* is
## still caught). Each is read only behind DebugGate.on() (OS.is_debug_build()): scripts/player.gd (weight_*) and
## scripts/raid/raid.gd (debug_*).
const DEBUG_ONLY := [&"debug_damage", &"debug_event", &"debug_short_timer", &"weight_down", &"weight_up"]

## Gameplay actions with no pad binding yet, each with its reason. Entries must be removed once a pad binding lands.
const PAD_EXEMPT := {
	&"toggle_shake": "Settings page covers it (#318)",
	&"toggle_ambience": "Settings page covers it (#318)",
	&"sfx_volume_up": "Settings page covers it (#318)",
	&"sfx_volume_down": "Settings page covers it (#318)",
	&"toggle_minimap": "pad: hold View, synthesised by Looting (#347); tap View stays the bag",
}

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	var actions := InputMap.get_actions()
	check(actions.size() > 10, "InputMap has actions to walk (%d)" % actions.size())
	for a in actions:
		if String(a).begins_with("ui_"):
			continue # Godot built-ins plus the project's ui_accept / ui_cancel, covered in test_pad.gd
		if a in DEBUG_ONLY:
			continue
		var has_pad := has_pad_binding(a)
		if PAD_EXEMPT.has(a):
			check(not has_pad, "%s is not a stale exemption: it is in PAD_EXEMPT, so it must have no pad binding (remove it from PAD_EXEMPT once bound)" % a)
		else:
			check(has_pad, "%s has a pad binding (else bind it, or add it to PAD_EXEMPT with a reason)" % a)
	for a in DEBUG_ONLY:
		check(InputMap.has_action(a), "DEBUG_ONLY names a real action: %s" % a)
	for a in PAD_EXEMPT:
		check(InputMap.has_action(a), "PAD_EXEMPT names a real action: %s" % a)
	print("pad coverage tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func has_pad_binding(action: StringName) -> bool:
	for e in InputMap.action_get_events(action):
		if e is InputEventJoypadButton or e is InputEventJoypadMotion:
			return true
	return false


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)
