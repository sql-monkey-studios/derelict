extends SceneTree
## Direct coverage for InputDevice.is_pad_event / nav_step and MouseCapture.can_fire (#571).
## Run: godot --headless --path . -s tests/test_input_device_nav.gd
## Exits 1 on any failed check. Restores MouseCapture static state and the "fire" action.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_is_pad_event()
	test_nav_step()
	test_nav_step_stick()
	test_can_fire()
	MouseCapture.reset()
	Input.action_release("fire")
	Input.flush_buffered_events()
	print("input device nav tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _pad_btn(button: int, pressed := true) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.button_index = button
	e.pressed = pressed
	return e


func _key(keycode: int, pressed := true) -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = keycode
	e.physical_keycode = keycode
	e.pressed = pressed
	return e


func _mouse(pressed := true) -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = pressed
	return e


func test_is_pad_event() -> void:
	check(InputDevice.is_pad_event(_pad_btn(JOY_BUTTON_A)), "is_pad_event: joypad button")
	check(InputDevice.is_pad_event(_pad_btn(JOY_BUTTON_A, false)), "is_pad_event: joypad button release")
	var m := InputEventJoypadMotion.new()
	m.axis = JOY_AXIS_LEFT_X
	m.axis_value = 1.0
	check(InputDevice.is_pad_event(m), "is_pad_event: joypad motion")
	check(not InputDevice.is_pad_event(_key(KEY_ESCAPE)), "is_pad_event: key is not a pad event")
	check(not InputDevice.is_pad_event(_mouse()), "is_pad_event: mouse button is not a pad event")
	check(not InputDevice.is_pad_event(InputEventMouseMotion.new()), "is_pad_event: mouse motion is not a pad event")
	check(not InputDevice.is_pad_event(InputEventAction.new()), "is_pad_event: action event is not a pad event")
	check(not InputDevice.is_pad_event(null), "is_pad_event: null is not a pad event")


func test_nav_step() -> void:
	var dirs := {
		&"ui_left": [JOY_BUTTON_DPAD_LEFT, Vector2i.LEFT],
		&"ui_right": [JOY_BUTTON_DPAD_RIGHT, Vector2i.RIGHT],
		&"ui_up": [JOY_BUTTON_DPAD_UP, Vector2i.UP],
		&"ui_down": [JOY_BUTTON_DPAD_DOWN, Vector2i.DOWN],
	}
	for action: StringName in dirs:
		var btn: int = dirs[action][0]
		var want: Vector2i = dirs[action][1]
		# Guard against vacuity: the pad d-pad press really is that ui action.
		check(_pad_btn(btn).is_action_pressed(action), "%s is bound to the pad d-pad button" % action)
		check(InputDevice.nav_step(_pad_btn(btn)) == want, "nav_step: d-pad press for %s -> %s" % [action, want])
		check(InputDevice.nav_step(_pad_btn(btn, false)) == Vector2i.ZERO, "nav_step: d-pad release for %s is ZERO" % action)
		var a := InputEventAction.new()
		a.action = action
		a.pressed = true
		check(InputDevice.nav_step(a) == Vector2i.ZERO, "nav_step: non-pad %s action event is ZERO" % action)
	var keys := {&"ui_left": KEY_LEFT, &"ui_right": KEY_RIGHT, &"ui_up": KEY_UP, &"ui_down": KEY_DOWN}
	for action: StringName in keys:
		var k := _key(keys[action])
		check(k.is_action_pressed(action), "%s is bound to its arrow key" % action)
		check(InputDevice.nav_step(k) == Vector2i.ZERO, "nav_step: keyboard %s is ZERO (pad only)" % action)
	# Unrelated pad button: A is accept, not a navigation direction.
	var a_btn := _pad_btn(JOY_BUTTON_A)
	check(not a_btn.is_action_pressed(&"ui_left") and not a_btn.is_action_pressed(&"ui_up"), "pad A is not a nav direction")
	check(InputDevice.nav_step(a_btn) == Vector2i.ZERO, "nav_step: unrelated pad button press is ZERO")
	check(InputDevice.nav_step(_mouse()) == Vector2i.ZERO, "nav_step: mouse click is ZERO")


func _stick(axis: int, value: float) -> InputEventJoypadMotion:
	var e := InputEventJoypadMotion.new()
	e.axis = axis
	e.axis_value = value
	return e


func test_nav_step_stick() -> void:
	var cases := [
		[&"ui_left", JOY_AXIS_LEFT_X, -1.0, Vector2i.LEFT],
		[&"ui_right", JOY_AXIS_LEFT_X, 1.0, Vector2i.RIGHT],
		[&"ui_up", JOY_AXIS_LEFT_Y, -1.0, Vector2i.UP],
		[&"ui_down", JOY_AXIS_LEFT_Y, 1.0, Vector2i.DOWN],
	]
	for c in cases:
		var action: StringName = c[0]
		var e := _stick(c[1], c[2])
		check(e.is_action_pressed(action), "stick axis %d at %.1f matches %s" % [c[1], c[2], action])
		check(InputDevice.nav_step(e) == c[3], "nav_step: left stick for %s -> %s" % [action, c[3]])
		# Probe either side of the action's real deadzone (read from the InputMap).
		var dz := InputMap.action_get_deadzone(action)
		check(dz > 0.02 and dz < 0.98, "%s deadzone %.2f is probeable" % [action, dz])
		var sign_v: float = signf(c[2])
		var inside := _stick(c[1], sign_v * (dz - 0.01))
		var outside := _stick(c[1], sign_v * (dz + 0.01))
		check(not inside.is_action_pressed(action), "stick %.2f is just inside the %s deadzone" % [sign_v * (dz - 0.01), action])
		check(InputDevice.nav_step(inside) == Vector2i.ZERO, "nav_step: stick just inside the %s deadzone is ZERO" % action)
		check(outside.is_action_pressed(action), "stick %.2f is just outside the %s deadzone" % [sign_v * (dz + 0.01), action])
		check(InputDevice.nav_step(outside) == c[3], "nav_step: stick just outside the %s deadzone -> %s" % [action, c[3]])
	check(InputDevice.nav_step(_stick(JOY_AXIS_LEFT_X, 0.0)) == Vector2i.ZERO, "nav_step: centred stick is ZERO")


func test_can_fire() -> void:
	Input.action_release("fire")
	MouseCapture.reset()
	check(MouseCapture.captured, "reset leaves the mouse captured")
	check(MouseCapture.can_fire(), "can_fire: true when captured with no swallow")
	MouseCapture.release()
	check(not MouseCapture.can_fire(), "can_fire: false when not captured")
	MouseCapture.recapture()
	check(MouseCapture.captured, "recapture captures")
	Input.action_press("fire")
	check(Input.is_action_pressed("fire"), "fire is held")
	check(not MouseCapture.can_fire(), "can_fire: false while the swallow is set and fire is held")
	check(not MouseCapture.can_fire(), "can_fire: still false on a repeat call (swallow not cleared while held)")
	check(not MouseCapture.trigger_live(), "trigger_live: false while swallowed")
	Input.action_release("fire")
	check(not Input.is_action_pressed("fire"), "fire released")
	check(MouseCapture.can_fire(), "can_fire: true after release")
	check(MouseCapture.trigger_live(), "swallow is cleared after release (trigger_live true)")
	Input.action_press("fire")
	check(MouseCapture.can_fire(), "can_fire: a later held fire is no longer swallowed")
	Input.action_release("fire")
	MouseCapture.reset()
	check(MouseCapture.captured and MouseCapture.trigger_live(), "static state reset at the end")
