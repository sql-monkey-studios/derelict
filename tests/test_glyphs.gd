extends SceneTree
## Headless tests for InputGlyphs (#152): the key and pad label of every bound gameplay action, and that on-screen
## prompts (tutorial, power switch, pause menu controls page, map footer) flip when the active device changes.
## Device changes go through InputDevice.note(), the same seam the InputDeviceFeed autoload uses.
## Run: godot --headless --path . -s tests/test_glyphs.gd. Exits 1 on any failed check.

var _failures := 0
var _checks := 0

## action -> [keyboard/mouse label, pad label].
const EXPECTED := {
	&"move_left": ["A", "L Stick"], &"move_right": ["D", "L Stick"], &"move_up": ["W", "L Stick"],
	&"move_down": ["S", "L Stick"], &"jump": ["Space", "A"], &"fire": ["Mouse L", "RB"], &"reload": ["R", "Y"],
	&"use_med": ["F", "D-Down"], &"throw_grenade": ["Q", "LB"], &"use_item": ["X", "LT"],
	&"weapon_1": ["1", "D-Left"], &"weapon_2": ["2", "D-Up"], &"weapon_3": ["3", "D-Right"],
	&"interact": ["E", "X"], &"inventory": ["Tab", "View"], &"flashlight": ["V", "R3"],
	&"melee": ["C", "RT"], &"sector_map": ["M", "L3"], &"distress_beacon": ["B", "Y"],
	&"restart": ["R", "Menu"],
}


func _initialize() -> void:
	await process_frame
	test_labels_for_every_bound_action()
	test_pad_names_are_xbox_style()
	test_fill_and_pseudo_actions()
	test_melee_has_a_pad_binding()
	test_label_follows_the_active_device()
	await test_prompts_flip_on_device_change()
	await test_more_prompt_families_flip()
	test_melee_trigger_needs_a_real_pull()
	test_trader_hint_shows_sell_percent()
	test_every_prompt_token_resolves()
	InputDevice.current = InputDevice.KBM
	print("glyph tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _pad_button(b: JoyButton) -> void:
	var e := InputEventJoypadButton.new()
	e.button_index = b
	e.pressed = true
	InputDevice.note(e)


func _key() -> void:
	var e := InputEventKey.new()
	e.keycode = KEY_E
	e.pressed = true
	InputDevice.note(e)


func test_labels_for_every_bound_action() -> void:
	for a: StringName in EXPECTED:
		check(InputGlyphs.label_for(a, false) == EXPECTED[a][0], "%s: keyboard label %s (got %s)" % [a, EXPECTED[a][0], InputGlyphs.label_for(a, false)])
		check(InputGlyphs.label_for(a, true) == EXPECTED[a][1], "%s: pad label %s (got %s)" % [a, EXPECTED[a][1], InputGlyphs.label_for(a, true)])
	# Every action bound to a key or pad button yields a real label for that device, never "?" or empty.
	for a in InputMap.get_actions():
		if String(a).begins_with("ui_") or String(a).begins_with("aim_"):
			continue
		var evs := InputMap.action_get_events(a)
		var has_kbm := evs.any(func(e: InputEvent) -> bool: return e is InputEventKey or e is InputEventMouseButton)
		var has_pad := evs.any(func(e: InputEvent) -> bool: return e is InputEventJoypadButton or e is InputEventJoypadMotion)
		check(not has_kbm or InputGlyphs.label_for(a, false) != "?", "%s has a keyboard label" % a)
		check(not has_pad or InputGlyphs.label_for(a, true) != "?", "%s has a pad label" % a)
	check(InputGlyphs.label_for(&"no_such_action", false) == "?", "an unknown action reads ?")


func test_pad_names_are_xbox_style() -> void:
	var want := {JOY_BUTTON_A: "A", JOY_BUTTON_B: "B", JOY_BUTTON_X: "X", JOY_BUTTON_Y: "Y",
			JOY_BUTTON_LEFT_SHOULDER: "LB", JOY_BUTTON_RIGHT_SHOULDER: "RB",
			JOY_BUTTON_BACK: "View", JOY_BUTTON_START: "Menu"}
	for b in want:
		var e := InputEventJoypadButton.new()
		e.button_index = b
		check(InputGlyphs.event_name(e) == want[b], "pad button %d is named %s" % [b, want[b]])
	var lt := InputEventJoypadMotion.new()
	lt.axis = JOY_AXIS_TRIGGER_LEFT
	var rt := InputEventJoypadMotion.new()
	rt.axis = JOY_AXIS_TRIGGER_RIGHT
	check(InputGlyphs.event_name(lt) == "LT" and InputGlyphs.event_name(rt) == "RT", "triggers are LT and RT")


func test_fill_and_pseudo_actions() -> void:
	check(InputGlyphs.fill_for("{interact} open  {inventory} bag", false) == "E open  Tab bag", "fill swaps keyboard labels")
	check(InputGlyphs.fill_for("{interact} open  {inventory} bag", true) == "X open  View bag", "fill swaps pad labels")
	check(InputGlyphs.label_for(&"menu", false) == "Esc" and InputGlyphs.label_for(&"menu", true) == "Menu", "menu is Esc / Menu")
	check(InputGlyphs.label_for(&"move", false) == "A / D" and InputGlyphs.label_for(&"move", true) == "L Stick", "move is A / D / L Stick")
	check(InputGlyphs.fill_for("{continue}", false) == "Enter / Space / Esc / R", "continue is the key list (#344)")
	check(InputGlyphs.fill_for("{continue}", true) == "A / B / Menu", "continue is the pad list (#344)")
	check(InputGlyphs.fill_for("no tokens", true) == "no tokens", "text without tokens is unchanged")


func test_melee_has_a_pad_binding() -> void:
	var pad := InputMap.action_get_events(&"melee").filter(func(e: InputEvent) -> bool: return e is InputEventJoypadMotion)
	check(pad.size() == 1 and pad[0].axis == JOY_AXIS_TRIGGER_RIGHT, "melee is bound to the right trigger")
	var clash := false
	for a in InputMap.get_actions():
		if a == &"melee" or a == &"ship_fire": # ship_fire is the RT in the overworld, a different scene from the raid (#201)
			continue
		for e in InputMap.action_get_events(a):
			if e is InputEventJoypadMotion and e.axis == JOY_AXIS_TRIGGER_RIGHT:
				clash = true
	check(not clash, "no other action uses the right trigger")


func test_label_follows_the_active_device() -> void:
	InputDevice.current = InputDevice.KBM
	check(InputGlyphs.label(&"interact") == "E", "label() is the key while keyboard/mouse is active")
	_pad_button(JOY_BUTTON_A)
	check(InputGlyphs.label(&"interact") == "X", "label() is the pad button once the pad is used")
	_key()
	check(InputGlyphs.label(&"interact") == "E", "and back to the key")


func test_prompts_flip_on_device_change() -> void:
	InputDevice.current = InputDevice.KBM
	# Tutorial prompt on screen.
	var tp := TutorialPrompts.new()
	tp.setup(null)
	root.add_child(tp)
	while tp.current != &"": # the move prompt and its #313 goal explainer
		tp.dismiss()
	tp.trigger(&"crate")
	check(tp._label.text.contains("E  open the crate") and tp._label.text.contains("Tab  your bag"), "the crate prompt names the keys")
	_pad_button(JOY_BUTTON_A)
	check(tp._label.text.contains("X  open the crate") and tp._label.text.contains("View  your bag"), "the same prompt shows pad buttons right after the device change")
	check(not tp._label.text.contains("Tab"), "no key text is left on the pad prompt")
	_key()
	check(tp._label.text.contains("E  open the crate"), "and flips back to keys")
	tp.free()
	# Power switch world label.
	var sw := PowerSwitch.new()
	root.add_child(sw)
	check(sw._prompt.text == "[E] POWER", "the power switch prompt shows the key")
	_pad_button(JOY_BUTTON_A)
	check(sw._prompt.text == "[X] POWER", "the power switch prompt shows the pad button")
	_key()
	sw.free()
	# Pause menu controls page re-lists without reopening.
	var menu := PauseMenu.new()
	root.add_child(menu)
	menu.open()
	menu._show("controls")
	check(_page_text(menu).contains("Reload") and _page_text(menu).contains("R"), "the controls page lists keys")
	_pad_button(JOY_BUTTON_A)
	var txt := _page_text(menu)
	check(txt.contains("Y") and txt.contains("RT") and not txt.contains("Mouse L"), "the open controls page now lists pad buttons")
	_key()
	check(_page_text(menu).contains("Mouse L"), "and keys again")
	menu.free()
	check(NavMap.footer_text(false) == "M / Esc: close" and NavMap.footer_text(true) == "L3 / Menu: close", "the map footer has both wordings")
	await process_frame


func test_melee_trigger_needs_a_real_pull() -> void:
	InputDevice.current = InputDevice.KBM
	var rest := InputEventJoypadMotion.new()
	rest.axis = JOY_AXIS_TRIGGER_RIGHT
	rest.axis_value = 0.22 # a resting or lightly touched trigger
	InputDevice.note(rest)
	check(not rest.is_action_pressed(&"melee") and not InputDevice.is_pad(), "RT at 0.22 neither fires melee nor wakes the pad")
	var pull := InputEventJoypadMotion.new()
	pull.axis = JOY_AXIS_TRIGGER_RIGHT
	pull.axis_value = 1.0
	InputDevice.note(pull)
	check(pull.is_action_pressed(&"melee") and InputDevice.is_pad(), "a full RT pull fires melee and switches to pad mode")
	var dz: float = ProjectSettings.get_setting("input/melee")["deadzone"]
	check(dz >= InputDevice.STICK_WAKE, "the melee deadzone (%.2f) is at least STICK_WAKE" % dz)
	InputDevice.current = InputDevice.KBM


func test_trader_hint_shows_sell_percent() -> void:
	var pct := "%d%%" % Profile.SELL_PERCENT
	check(StashScreen.trader_hint_text(false).contains(pct), "the keyboard Trader hint shows the sell percent")
	check(StashScreen.trader_hint_text(true).contains(pct), "the pad Trader hint shows the sell percent")


## Every {token} written in any script under scripts/ (prompt constants and fill() call sites alike) must resolve to a
## real label for both devices; "?" means a misspelled token or an action with no binding.
func test_every_prompt_token_resolves() -> void:
	var tokens := {}
	var rx := RegEx.create_from_string("\\{([a-z_0-9]+)\\}")
	var dirs: Array[String] = ["res://scripts"]
	while not dirs.is_empty():
		var d: String = dirs.pop_back()
		for sub in DirAccess.get_directories_at(d):
			dirs.append(d + "/" + sub)
		for f in DirAccess.get_files_at(d):
			if f.ends_with(".gd"):
				for m in rx.search_all(FileAccess.get_file_as_string(d + "/" + f)):
					tokens[m.get_string(1)] = d + "/" + f
	check(tokens.size() >= 15 and tokens.has("interact") and tokens.has("menu"), "the scan found the prompt tokens (%d)" % tokens.size())
	for t: String in tokens:
		for pad in [false, true]:
			check(InputGlyphs.label_for(StringName(t), pad) != "?", "{%s} (%s) resolves for %s" % [t, tokens[t], "pad" if pad else "keyboard"])


func _find_label(n: Node, needle: String) -> Label:
	if n is Label and (n as Label).text.contains(needle):
		return n as Label
	for c in n.get_children():
		var f := _find_label(c, needle)
		if f != null:
			return f
	return null


## Loot panel hints, stash help/Trader/Esc hint, HUD Esc hint, quick-key bar, extract label, map footer all re-word on a
## device change (#152). Prompts that are redrawn each frame (loot panel, extract zone) are read through their text fn.
func test_more_prompt_families_flip() -> void:
	InputDevice.current = InputDevice.KBM
	Profile.save_path = "user://test_glyphs_tmp.json"
	Profile.current = Profile.new()
	# Loot panel hint line: mouse modifiers on keyboard, pad buttons (and no mouse text) on the pad.
	for bag in [true, false]:
		var k := LootPanel.hint_text(bag, false)
		var p := LootPanel.hint_text(bag, true)
		check(k.contains("click") and not k.contains("RB"), "loot hint (bag %s) names mouse clicks on keyboard" % bag)
		check(p.contains("B") and not p.to_lower().contains("click") and not p.contains("Shift"), "loot hint (bag %s) names pad buttons only on the pad" % bag)
	check(LootPanel.hint_text(true, true).contains("Y: drop") and not LootPanel.hint_text(true, true).contains("Space"), "the pad drop button comes from the InputMap")
	check(LootPanel.hint_text(false, false).contains("E/Esc: close") and LootPanel.hint_text(false, true).contains("X"), "loot interact/close names flip")
	# Stash screen: help line, Trader hint, Esc hint update in place.
	var screen: Control = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	check(screen._help.text.contains("Ctrl") and screen._help.text.contains("Shift") and not screen._help.text.contains("A:"), "stash help names keys on keyboard")
	check(StashScreen.help_text(true, false).contains("Enter: raid") and StashScreen.help_text(true, true).contains("A on Start Raid"), "the raid help line names Enter or the pad button")
	check(screen._trader_hint.text.begins_with("Click item"), "Trader hint says click on keyboard")
	check(screen._esc_hint.text == "Esc: menu", "stash Esc hint shows Esc")
	_pad_button(JOY_BUTTON_A)
	check(screen._help.text.contains("A:") and screen._help.text.contains("Y: pouch") and screen._help.text.contains("D-pad") and not screen._help.text.contains("Ctrl"), "stash help re-words for the pad")
	check(screen._trader_hint.text.contains("A:") and not screen._trader_hint.text.contains("Click item"), "Trader hint re-words for the pad")
	check(screen._esc_hint.text == "Menu: menu", "stash Esc hint shows the pad Menu button")
	_key()
	check(screen._esc_hint.text == "Esc: menu" and screen._trader_hint.text.begins_with("Click item"), "stash prompts flip back to keys")
	screen.free()
	# HUD Esc hint.
	var hud: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(hud)
	await process_frame
	var hh := _find_label(hud, "Esc: menu")
	check(hh != null, "the HUD shows the Esc hint on keyboard")
	if hh != null:
		_pad_button(JOY_BUTTON_A)
		check(hh.text == "Menu: menu", "the HUD hint flips to the pad Menu button")
		_key()
		check(hh.text == "Esc: menu", "and back")
	hud.free()
	# Quick-key bar labels.
	for cat in QuickSlots.ACTIONS:
		check(QuickKeyBar.key_text(cat, false) != QuickKeyBar.key_text(cat, true), "quick key %s differs between keyboard and pad" % cat)
	# Smuggler extract prompt and map footer.
	var z := ExtractZone.new()
	z.setup("Smuggler", Rect2(0, 0, 32, 32), false, "smuggler")
	z.credits_have = ExtractZone.SMUGGLER_FEE
	check(z.label().contains("[E]"), "smuggler prompt shows the key")
	_pad_button(JOY_BUTTON_A)
	check(z.label().contains("[X]") and not z.label().contains("[E]"), "smuggler prompt shows the pad button")
	_key()
	z.free()
	check(NavMap.footer_text(false).contains("M") and NavMap.footer_text(true).contains("Menu"), "map footer flips")
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_glyphs_tmp.json"))


func _page_text(menu: PauseMenu) -> String:
	var out := ""
	for row in menu._body.get_children():
		if row is HBoxContainer:
			for l in row.get_children():
				out += (l as Label).text + ";"
	return out
