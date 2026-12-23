extends SceneTree
## Headless InputGlyphs.event_name fallback and fill_for edge-case tests (#594).
## Run: godot --headless --path . -s tests/test_glyph_event_names.gd
## Synthetic events only; fill_for reads the real InputMap. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_mouse()
	test_pad_button()
	test_pad_motion()
	test_key()
	test_fill_for()
	print("glyph event name tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func mouse(idx: int) -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = idx as MouseButton
	return e


func pad_btn(idx: int) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.button_index = idx as JoyButton
	return e


func axis(a: int) -> InputEventJoypadMotion:
	var e := InputEventJoypadMotion.new()
	e.axis = a as JoyAxis
	return e


func eq(got: String, want: String, msg: String) -> void:
	check(got == want, "%s (got '%s', want '%s')" % [msg, got, want])


func test_mouse() -> void:
	eq(InputGlyphs.event_name(mouse(MOUSE_BUTTON_LEFT)), "Mouse L", "left mouse")
	eq(InputGlyphs.event_name(mouse(MOUSE_BUTTON_RIGHT)), "Mouse R", "right mouse")
	eq(InputGlyphs.event_name(mouse(MOUSE_BUTTON_MIDDLE)), "Mouse M", "middle mouse")
	eq(InputGlyphs.event_name(mouse(MOUSE_BUTTON_WHEEL_UP)), "Wheel Up", "wheel up")
	eq(InputGlyphs.event_name(mouse(MOUSE_BUTTON_WHEEL_DOWN)), "Wheel Down", "wheel down")
	eq(InputGlyphs.event_name(mouse(MOUSE_BUTTON_XBUTTON1)), "Mouse %d" % MOUSE_BUTTON_XBUTTON1, "unlisted mouse button uses its index")
	eq(InputGlyphs.event_name(mouse(MOUSE_BUTTON_XBUTTON2)), "Mouse %d" % MOUSE_BUTTON_XBUTTON2, "second unlisted mouse button")


func test_pad_button() -> void:
	eq(InputGlyphs.event_name(pad_btn(JOY_BUTTON_A)), "A", "listed pad button A")
	eq(InputGlyphs.event_name(pad_btn(JOY_BUTTON_MISC1)), "Btn %d" % JOY_BUTTON_MISC1, "unlisted pad button MISC1 is Btn N")
	eq(InputGlyphs.event_name(pad_btn(JOY_BUTTON_TOUCHPAD)), "Btn %d" % JOY_BUTTON_TOUCHPAD, "unlisted pad button TOUCHPAD is Btn N")
	check(not InputGlyphs.PAD_BUTTONS.has(JOY_BUTTON_MISC1), "MISC1 really is absent from PAD_BUTTONS")


func test_pad_motion() -> void:
	eq(InputGlyphs.event_name(axis(JOY_AXIS_LEFT_X)), "L Stick", "left stick X")
	eq(InputGlyphs.event_name(axis(JOY_AXIS_LEFT_Y)), "L Stick", "left stick Y")
	eq(InputGlyphs.event_name(axis(JOY_AXIS_RIGHT_X)), "R Stick", "right stick X")
	eq(InputGlyphs.event_name(axis(JOY_AXIS_RIGHT_Y)), "R Stick", "right stick Y")
	eq(InputGlyphs.event_name(axis(JOY_AXIS_TRIGGER_LEFT)), "LT", "left trigger")
	eq(InputGlyphs.event_name(axis(JOY_AXIS_TRIGGER_RIGHT)), "RT", "right trigger")
	eq(InputGlyphs.event_name(axis(JOY_AXIS_SDL_MAX)), "Pad axis", "unlisted axis")


func test_key() -> void:
	var k := InputEventKey.new()
	k.keycode = KEY_F5
	check(k.physical_keycode == KEY_NONE, "precondition: physical_keycode unset")
	eq(InputGlyphs.event_name(k), "F5", "keycode-only key is named")
	var p := InputEventKey.new()
	p.physical_keycode = KEY_E
	eq(InputGlyphs.event_name(p), "E", "physical-only key is named")
	var both := InputEventKey.new()
	both.physical_keycode = KEY_A
	both.keycode = KEY_B
	eq(InputGlyphs.event_name(both), "A", "physical_keycode wins over keycode")


func test_fill_for() -> void:
	for pad in [false, true]:
		var tag := "pad" if pad else "kbm"
		var a := InputGlyphs.label_for(&"interact", pad)
		var b := InputGlyphs.label_for(&"inventory", pad)
		check(a != "?" and b != "?" and a != b, "%s: interact and inventory have distinct real labels (%s, %s)" % [tag, a, b])
		eq(InputGlyphs.fill_for("{interact}{inventory}", pad), a + b, tag + ": adjacent placeholders both replaced")
		eq(InputGlyphs.fill_for("Press {interact} or {inventory}.", pad), "Press %s or %s." % [a, b], tag + ": placeholders in prose")
		eq(InputGlyphs.fill_for("{nosuchaction_xyz}", pad), "?", tag + ": unknown name becomes ?")
		eq(InputGlyphs.fill_for("a {nosuchaction_xyz} b {interact}", pad), "a ? b " + a, tag + ": unknown then known")
		eq(InputGlyphs.fill_for("Press {interact", pad), "Press {interact", tag + ": unclosed brace left as is")
		eq(InputGlyphs.fill_for("{interact} then {", pad), a + " then {", tag + ": trailing unclosed brace after a replacement")
		eq(InputGlyphs.fill_for("no braces here", pad), "no braces here", tag + ": no braces unchanged")
		eq(InputGlyphs.fill_for("", pad), "", tag + ": empty string")
		eq(InputGlyphs.fill_for("}stray{interact}", pad), "}stray" + a, tag + ": stray closing brace ignored")
