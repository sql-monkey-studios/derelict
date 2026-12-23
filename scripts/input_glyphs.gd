class_name InputGlyphs
extends RefCounted
## Button prompts that follow the active device (#152). label(action) is the key or mouse button on keyboard/mouse
## and the pad button on a gamepad (Xbox-style names: A/B/X/Y, LB/RB, LT/RT, View/Menu), read from the InputMap, so a
## prompt never hard-codes key text. label_for(action, pad) is the same for a given device (tests, screens that show
## both). fill(template) swaps every braced action name for its label. Screens that show prompts re-run it on
## InputDevice.hub.device_changed. Text only (no icons, no PlayStation names, no remapping). Presentation only.
## Pseudo-actions that are not one InputMap entry: move, climb, dpad, menu, jets and continue (see PSEUDO).

## [keyboard text, pad text] for prompts that are a pair of actions or a fixed key.
const PSEUDO := {
	&"move": ["A / D", "L Stick"],
	&"climb": ["W / S", "L Stick"],
	&"menu": ["Esc", "Menu"],
	&"dpad": ["Arrows", "D-pad"],
	&"jets": ["W A S D", "L Stick"], # the four jets of the overworld ship (#201)
	&"continue": ["Enter / Space / Esc / R", "A / B / Menu"], # the raid result screen's Continue (#344)
}
## Actions with no pad button of their own that a pad reaches by HOLDING another action's button (#347): action -> the
## action whose pad button is held. The minimap is a hold of View (tap View stays the bag; Looting synthesises it).
const PAD_HOLD := {&"toggle_minimap": &"inventory"}
const PAD_BUTTONS := {
	JOY_BUTTON_A: "A", JOY_BUTTON_B: "B", JOY_BUTTON_X: "X", JOY_BUTTON_Y: "Y",
	JOY_BUTTON_LEFT_SHOULDER: "LB", JOY_BUTTON_RIGHT_SHOULDER: "RB",
	JOY_BUTTON_BACK: "View", JOY_BUTTON_START: "Menu",
	JOY_BUTTON_LEFT_STICK: "L3", JOY_BUTTON_RIGHT_STICK: "R3",
	JOY_BUTTON_DPAD_UP: "D-Up", JOY_BUTTON_DPAD_DOWN: "D-Down",
	JOY_BUTTON_DPAD_LEFT: "D-Left", JOY_BUTTON_DPAD_RIGHT: "D-Right",
}


## The prompt text for `action` on the device used last.
static func label(action: StringName) -> String:
	return label_for(action, InputDevice.is_pad())


## The prompt text for `action` on the pad (pad true) or keyboard/mouse; "?" when that device has no binding.
static func label_for(action: StringName, pad: bool) -> String:
	var all := labels_for(action, pad)
	if all.is_empty():
		if OS.is_debug_build():
			push_warning("InputGlyphs: no %s label for action '%s'" % ["pad" if pad else "keyboard", action])
		return "?"
	return all[0]


## Every distinct binding text of `action` on one device kind, in InputMap order.
static func labels_for(action: StringName, pad: bool) -> Array[String]:
	var out: Array[String] = []
	if PSEUDO.has(action):
		out.append(PSEUDO[action][1 if pad else 0])
		return out
	if not InputMap.has_action(action):
		return out
	for e in InputMap.action_get_events(action):
		var is_pad_event := e is InputEventJoypadButton or e is InputEventJoypadMotion
		if is_pad_event != pad:
			continue
		var n := event_name(e)
		if n != "" and not out.has(n):
			out.append(n)
	if out.is_empty() and pad and PAD_HOLD.has(action):
		for n in labels_for(PAD_HOLD[action], true):
			out.append("Hold " + n)
	return out


## Short readable name of one input event, so prompts fit 640x360.
static func event_name(e: InputEvent) -> String:
	if e is InputEventKey:
		var k := e as InputEventKey
		var code: Key = k.physical_keycode if k.physical_keycode != KEY_NONE else k.keycode
		return OS.get_keycode_string(code)
	if e is InputEventMouseButton:
		match (e as InputEventMouseButton).button_index:
			MOUSE_BUTTON_LEFT: return "Mouse L"
			MOUSE_BUTTON_RIGHT: return "Mouse R"
			MOUSE_BUTTON_MIDDLE: return "Mouse M"
			MOUSE_BUTTON_WHEEL_UP: return "Wheel Up"
			MOUSE_BUTTON_WHEEL_DOWN: return "Wheel Down"
		return "Mouse %d" % (e as InputEventMouseButton).button_index
	if e is InputEventJoypadButton:
		var b: int = (e as InputEventJoypadButton).button_index
		return String(PAD_BUTTONS.get(b, "Btn %d" % b))
	if e is InputEventJoypadMotion:
		match (e as InputEventJoypadMotion).axis:
			JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y: return "L Stick"
			JOY_AXIS_RIGHT_X, JOY_AXIS_RIGHT_Y: return "R Stick"
			JOY_AXIS_TRIGGER_LEFT: return "LT"
			JOY_AXIS_TRIGGER_RIGHT: return "RT"
		return "Pad axis"
	return e.as_text().replace(" (Physical)", "")


## Replaces each braced action name in `template` with its label for the active device.
static func fill(template: String) -> String:
	return fill_for(template, InputDevice.is_pad())


static func fill_for(template: String, pad: bool) -> String:
	var out := template
	var start := out.find("{")
	while start != -1:
		var end := out.find("}", start)
		if end == -1:
			break
		var name := out.substr(start + 1, end - start - 1)
		var text := label_for(StringName(name), pad)
		out = out.substr(0, start) + text + out.substr(end + 1)
		start = out.find("{", start + text.length())
	return out
