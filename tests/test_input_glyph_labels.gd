extends SceneTree
## Headless tests for InputGlyphs.labels_for (#572). Run: godot --headless --path . -s tests/test_input_glyph_labels.gd
## Real InputMap actions from project.godot plus a temporary action for duplicate collapsing. Exits 1 on any failed check.

const TMP_ACTION := &"test_glyph_tmp"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_pseudo()
	test_unknown_action()
	test_real_action_split_by_device()
	test_duplicates_collapsed()
	test_pad_hold()
	test_every_table_entry_resolves()
	print("input glyph label tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_pseudo() -> void:
	for a: StringName in InputGlyphs.PSEUDO:
		check(InputGlyphs.labels_for(a, false).size() == 1, "pseudo %s: exactly one keyboard label" % a)
		check(InputGlyphs.labels_for(a, true).size() == 1, "pseudo %s: exactly one pad label" % a)
	check(InputGlyphs.labels_for(&"move", false) == ["A / D"], "move keyboard is index 0 'A / D'")
	check(InputGlyphs.labels_for(&"move", true) == ["L Stick"], "move pad is index 1 'L Stick'")
	check(InputGlyphs.labels_for(&"menu", false) == ["Esc"] and InputGlyphs.labels_for(&"menu", true) == ["Menu"], "menu: Esc / Menu")
	check(InputGlyphs.labels_for(&"continue", true) == ["A / B / Menu"], "continue pad label")


func test_unknown_action() -> void:
	check(not InputMap.has_action(&"no_such_action_xyz"), "precondition: action is not in the InputMap")
	check(InputGlyphs.labels_for(&"no_such_action_xyz", false).is_empty(), "unknown action: empty on keyboard")
	check(InputGlyphs.labels_for(&"no_such_action_xyz", true).is_empty(), "unknown action: empty on pad")


func test_real_action_split_by_device() -> void:
	# interact is bound to key E and pad button X in project.godot.
	check(InputGlyphs.labels_for(&"interact", false) == ["E"], "interact keyboard: only 'E'")
	check(InputGlyphs.labels_for(&"interact", true) == ["X"], "interact pad: only 'X'")
	# inventory: Tab and View.
	check(InputGlyphs.labels_for(&"inventory", false) == ["Tab"], "inventory keyboard: only 'Tab'")
	check(InputGlyphs.labels_for(&"inventory", true) == ["View"], "inventory pad: only 'View'")
	# A keyboard-only action has no pad label and no hold fallback.
	check(InputGlyphs.labels_for(&"toggle_shake", true).is_empty(), "keyboard-only action: no pad labels")
	check(not InputGlyphs.labels_for(&"toggle_shake", false).is_empty(), "keyboard-only action: has keyboard labels")


func test_duplicates_collapsed() -> void:
	InputMap.add_action(TMP_ACTION)
	var k1 := InputEventKey.new()
	k1.physical_keycode = KEY_Q
	var k2 := InputEventKey.new()
	k2.physical_keycode = KEY_Q
	var k3 := InputEventKey.new()
	k3.physical_keycode = KEY_F
	var p1 := InputEventJoypadButton.new()
	p1.button_index = JOY_BUTTON_Y
	var p2 := InputEventJoypadButton.new()
	p2.button_index = JOY_BUTTON_Y
	for e in [k1, k2, k3, p1, p2]:
		InputMap.action_add_event(TMP_ACTION, e)
	check(InputGlyphs.labels_for(TMP_ACTION, false) == ["Q", "F"], "duplicate keys collapse, InputMap order kept")
	check(InputGlyphs.labels_for(TMP_ACTION, true) == ["Y"], "duplicate pad buttons collapse")
	InputMap.erase_action(TMP_ACTION)
	check(InputGlyphs.labels_for(TMP_ACTION, false).is_empty(), "erased temp action is unknown again")


func test_pad_hold() -> void:
	check(InputMap.action_get_events(&"toggle_minimap").size() > 0, "precondition: toggle_minimap is bound")
	var has_pad := false
	for e in InputMap.action_get_events(&"toggle_minimap"):
		has_pad = has_pad or e is InputEventJoypadButton or e is InputEventJoypadMotion
	check(not has_pad, "precondition: toggle_minimap has no pad binding of its own")
	check(InputGlyphs.labels_for(&"toggle_minimap", true) == ["Hold View"], "toggle_minimap pad: 'Hold View'")
	check(InputGlyphs.labels_for(&"toggle_minimap", false) == ["M"], "toggle_minimap keyboard: only 'M', no hold text")


func test_every_table_entry_resolves() -> void:
	for a: StringName in InputGlyphs.PAD_HOLD:
		var pad := InputGlyphs.labels_for(a, true)
		check(not pad.is_empty(), "PAD_HOLD %s resolves on pad" % a)
		for n in pad:
			check(n.begins_with("Hold ") and n.length() > 5, "PAD_HOLD %s label '%s' is 'Hold <name>'" % [a, n])
		check(not InputGlyphs.labels_for(a, false).is_empty(), "PAD_HOLD %s resolves on keyboard" % a)
	for a: StringName in InputGlyphs.PSEUDO:
		for pad in [false, true]:
			var l := InputGlyphs.labels_for(a, pad)
			check(not l.is_empty() and l[0] != "", "PSEUDO %s non-empty for %s" % [a, "pad" if pad else "keyboard"])
