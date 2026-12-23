extends SceneTree
## Headless tests for the pause menu's "Dev call" page (#778): joining and leaving, and typing in its fields without
## driving the avatar. Keys and clicks go through Input.parse_input_event, so they reach the GUI and the global Input
## like real ones. Every menu gets a recording link (tests/fake_call_link.gd): nothing reaches the hub.
## Run: godot --headless --path . -s tests/test_call_menu.gd

const FakeLink := preload("res://tests/fake_call_link.gd")
const FakeRecorder := preload("res://tests/fake_call_recorder.gd")
const TMP := "user://test_call_menu_profile.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	Profile.save_path = TMP
	await test_page_join_and_leave()
	await test_typing_does_not_drive_the_avatar()
	await test_device_switch_keeps_the_field()
	await test_no_field_focused_hotkeys_are_dead()
	await test_field_out_of_edit_mode_hotkeys_are_dead()
	await test_open_bag_shuts_on_the_page()
	await test_pad_hotkeys_are_dead()
	await test_jump_keys_do_not_leave()
	await test_typing_keeps_tutorial_prompts()
	await test_result_screen_gets_unused_keys()
	await test_stash_screen()
	await test_page_without_the_recorder()
	await test_recording_box_on_every_menu()
	await test_box_join_and_leave()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("call menu tests: %d checks, %d failed" % [_checks, _failures])
	Input.flush_buffered_events()
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _send(e: InputEvent) -> void:
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func key(code: Key, pressed: bool, typed := "") -> void:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.unicode = typed.unicode_at(0) if pressed and not typed.is_empty() else 0
	e.pressed = pressed
	_send(e)


func tap(code: Key, typed := "") -> void:
	key(code, true, typed)
	key(code, false)


## Types letters, digits and spaces one real key press at a time.
func type(text: String) -> void:
	for ch in text:
		tap(OS.find_keycode_from_string("Space" if ch == " " else ch.to_upper()), ch)


func click(c: Control) -> void:
	for pressed in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = pressed
		e.position = root.get_final_transform() * c.get_global_rect().get_center()
		e.global_position = e.position
		_send(e)


func pad_tap(b: JoyButton) -> void:
	for pressed in [true, false]:
		var e := InputEventJoypadButton.new()
		e.button_index = b
		e.pressed = pressed
		_send(e)


func settle() -> void:
	await process_frame
	await process_frame


func open_scene(path: String) -> Node:
	var scene: Node = (load(path) as PackedScene).instantiate()
	root.add_child(scene)
	current_scene = scene
	return scene


func close_scene(scene: Node) -> void:
	paused = false
	scene.queue_free()
	await settle()


func menu_of(scene: Node) -> PauseMenu:
	for c in scene.get_children():
		if c is PauseMenu:
			return c
	return null


## The scene's menu with a recording link injected, open on the Dev call page.
func open_dev_call(scene: Node, link: FakeLink) -> PauseMenu:
	var m := menu_of(scene)
	m.call_link = link
	m.open()
	await settle()
	button(m, "Dev call").pressed.emit()
	await settle()
	return m


func button(m: PauseMenu, text: String) -> Button:
	for b: Button in m.find_children("*", "Button", true, false):
		if b.text == text:
			return b
	return null


func fields(m: PauseMenu) -> Array:
	return m.find_children("*", "LineEdit", true, false)


func shows(m: PauseMenu, text: String) -> bool:
	return m.find_children("*", "Label", true, false).any(func(l: Label) -> bool: return l.text == text)


func make_link() -> FakeLink:
	var link := FakeLink.new()
	root.add_child(link)
	return link


func fresh_profile() -> void:
	Profile.current = Profile.new()
	Profile.current.tutorial_done = true


func test_page_join_and_leave() -> void:
	fresh_profile()
	var link := make_link()
	var main := open_scene("res://scenes/main.tscn")
	await settle()
	var m: PauseMenu = await open_dev_call(main, link)
	var f := fields(m)
	check(f.size() == 2 and button(m, "Join") != null and shows(m, "Not in a call"), "the page: name, call code, Join, status")
	check(m.find_children("*", "Label", true, false).any(func(l: Label) -> bool: return l.text.contains("game state")),
		"and a line saying what is sent")
	for word: String in ["name", "build", "scene", "mode", "health", "weapon", "ammo", "load", "time left", "kills", "result",
			"exit", "what killed you", "item value", "ship speed"]:
		check(PauseMenu.CALL_SENDS.contains(word), "the consent line names it: " + word)
	var rect := (m.find_children("*", "PanelContainer", true, false)[0] as Control).get_global_rect()
	check(Rect2(0, 0, 640, 360).encloses(rect), "the page fits 640x360 (%s)" % str(rect))
	if f.size() < 2:
		await close_scene(main)
		link.free()
		return

	click(f[1])
	type("nope")
	tap(KEY_ENTER)
	await settle()
	check(link.sent.is_empty() and shows(m, "call code not found, check it"), "a bad code: said so, nothing sent")

	click(f[0])
	type("Tess")
	click(f[1])
	(f[1] as LineEdit).clear()
	type("abc234")
	click(button(m, "Join"))
	await settle()
	check(link.sent.size() == 1 and link.sent[0].url.ends_with("/calls/game/ABC234"), "Join sends to the typed code")
	if link.sent.size() == 1:
		var b: Dictionary = JSON.parse_string(link.sent[0].body)
		check(b.player == "Tess" and b.version == CallState.build() and b.events[0].kind == "join", "with the name and build")
		check(b.events[0].state.get("scene") == "main" and b.events[0].state.get("mode") == "offline", "and the game's state")
	check(button(m, "Leave") != null and shows(m, "Joining..."), "the button leaves; status: joining")
	link._deliver(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), '{"ok":true,"accepted":1}'.to_utf8_buffer())
	await settle()
	check(shows(m, "In the call"), "the hub's answer updates the open page")

	m.close()
	m.open()
	await settle()
	button(m, "Dev call").pressed.emit()
	await settle()
	f = fields(m)
	check(f[0].text == "Tess" and f[1].text == "ABC234" and button(m, "Leave") != null, "reopened: still in, fields filled")
	click(button(m, "Leave"))
	await settle()
	check(not link.is_joined() and link.sent[-1].oneshot and link.sent[-1].body.contains("\"kind\":\"leave\""), "Leave sends leave")
	check(button(m, "Join") != null and shows(m, "Not in a call"), "and the page is back to Join")

	click(f[1])
	tap(KEY_ENTER)
	await settle()
	check(link.is_joined(), "Enter in the code field joins")
	link._deliver(HTTPRequest.RESULT_SUCCESS, 410, PackedStringArray(), PackedByteArray())
	await settle()
	check(shows(m, "call ended") and button(m, "Join") != null, "an ended call shows on the open page")
	await close_scene(main)
	link.free()


func test_typing_does_not_drive_the_avatar() -> void:
	fresh_profile()
	var link := make_link()
	var main := open_scene("res://scenes/main.tscn") as Main
	await settle()
	var player := main.player
	key(KEY_D, true, "d") # menu shut: the control that the rest of this test is measured against
	check(NetInput.sample_controls(player).move_x == 1.0, "control: with the menu shut, D moves")
	key(KEY_D, false)
	var m: PauseMenu = await open_dev_call(main, link)
	var f := fields(m)
	if f.size() < 2:
		check(false, "no fields")
		await close_scene(main)
		link.free()
		return

	key(KEY_D, true, "d")
	check(root.gui_get_focus_owner() == null and NetInput.sample_controls(player).move_x == 0.0,
		"on the page with no field focused, D does not move either")
	key(KEY_D, false)

	click(f[0])
	check(root.gui_get_focus_owner() == f[0], "a click focuses the field")
	player.slot = 1
	var flashlight := player.flashlight_on
	var drove: Array = []
	for k: Array in [[KEY_D, "d"], [KEY_A, "a"], [KEY_W, "w"], [KEY_S, "s"], [KEY_SPACE, " "], [KEY_R, "r"], [KEY_C, "c"],
			[KEY_V, "v"], [KEY_1, "1"], [KEY_3, "3"], [KEY_E, "e"], [KEY_Q, "q"], [KEY_F, "f"]]:
		key(k[0], true, k[1])
		var frame := NetInput.sample_controls(player)
		if frame.move_x != 0.0 or frame.move_y != 0.0 or frame.buttons != 0 or frame.slot != 1:
			drove.append(k[1])
		key(k[0], false)
	check(drove.is_empty(), "typing gives neutral axes and buttons and keeps the slot (drove: %s)" % str(drove))
	check((f[0] as LineEdit).text == "daws rcv13eqf", "and the keys landed in the field (%s)" % f[0].text)
	check(player.slot == 1 and player.flashlight_on == flashlight, "no weapon switch, no flashlight")

	click(f[0])
	(f[1] as LineEdit).clear()
	tap(KEY_TAB)
	type("23v")
	check(root.gui_get_focus_owner() == f[1] and f[1].text == "23v", "Tab goes to the code field, ready to type (%s)" % f[1].text)
	check(player.slot == 1 and player.flashlight_on == flashlight and not player.looting, "and opens no bag")
	tap(KEY_ESCAPE)
	tap(KEY_ESCAPE)
	await settle()
	if m.is_open and button(m, "Dev call") == null:
		tap(KEY_ESCAPE)
		await settle()
	check(m.is_open and button(m, "Dev call") != null and root.gui_get_focus_owner() == null, "Esc leaves the field for the main page")
	button(m, "Dev call").pressed.emit()
	await settle()
	f = fields(m)
	click(f[0])

	for i in 20:
		await physics_frame # let the avatar settle on the floor
	var x := player.global_position.x
	var ammo := player.ammo
	key(KEY_D, true, "d")
	key(KEY_R, true, "r")
	for i in 15:
		await physics_frame
	check(is_equal_approx(player.global_position.x, x) and player.ammo == ammo and not player.reloading,
		"held keys leave the avatar where it is (x %.1f -> %.1f)" % [x, player.global_position.x])
	key(KEY_D, false)
	key(KEY_R, false)

	m.close()
	await settle()
	check(root.gui_get_focus_owner() == null, "closing the menu drops the field's focus")
	key(KEY_D, true, "d")
	check(NetInput.sample_controls(player).move_x == 1.0, "and D moves again")
	key(KEY_D, false)
	await close_scene(main)
	link.free()


func test_device_switch_keeps_the_field() -> void:
	fresh_profile()
	var link := make_link()
	var main := open_scene("res://scenes/main.tscn") as Main
	await settle()
	var m: PauseMenu = await open_dev_call(main, link)
	var f := fields(m)
	if f.size() < 2:
		check(false, "no fields")
		await close_scene(main)
		link.free()
		return
	pad_tap(JOY_BUTTON_GUIDE)
	(f[1] as LineEdit).grab_focus()
	(f[1] as LineEdit).edit()
	check(InputDevice.is_pad() and root.gui_get_focus_owner() == f[1], "pad active, a field focused")
	type("ab")
	check(not InputDevice.is_pad(), "typing makes the keyboard the device")
	check(root.gui_get_focus_owner() == f[1] and f[1].text == "ab", "the field keeps the focus and the text")
	pad_tap(JOY_BUTTON_GUIDE)
	await settle()
	check(root.gui_get_focus_owner() == f[1], "back to the pad: the focus is not moved")
	tap(KEY_SHIFT)
	await close_scene(main)
	link.free()


func test_stash_screen() -> void:
	fresh_profile()
	Profile.current.tutorial_done = false # Enter may start the guided raid from here
	var link := make_link()
	var stash := open_scene("res://scenes/stash_screen.tscn")
	await settle()
	var m: PauseMenu = await open_dev_call(stash, link)
	var f := fields(m)
	if f.size() < 2:
		check(false, "no fields")
		await close_scene(stash)
		link.free()
		return
	pad_tap(JOY_BUTTON_GUIDE)
	(f[1] as LineEdit).grab_focus()
	(f[1] as LineEdit).edit()
	type("abc234")
	check(root.gui_get_focus_owner() == f[1] and f[1].text == "abc234", "stash: the field keeps focus and text")
	tap(KEY_ENTER)
	await settle()
	check(link.is_joined(), "stash: Enter joins")
	check(current_scene == stash, "and starts no raid")
	root.gui_release_focus()
	check((stash as StashScreen).can_start_raid(), "control: Enter on this stash screen would start a raid")
	tap(KEY_ENTER)
	await settle()
	check(current_scene == stash, "stash: nothing focused on the page, Enter starts no raid either")
	var b: Dictionary = JSON.parse_string(link.sent[0].body) if not link.sent.is_empty() else {}
	check(b.get("events", [{}])[0].get("state", {}).get("scene") == "stash_screen", "with the stash screen's state")
	await close_scene(stash)
	link.free()


# --- the screen recorder (#790) --------------------------------------------------

func boxes(m: PauseMenu) -> Array:
	return m.find_children("*", "CheckBox", true, false)


func panel_rect(m: PauseMenu) -> Rect2:
	return (m.find_children("*", "PanelContainer", true, false)[0] as Control).get_global_rect()


func recording_link() -> FakeLink:
	var link := make_link()
	link.adopt_recorder(FakeRecorder.new())
	return link


func test_page_without_the_recorder() -> void:
	fresh_profile()
	var link := make_link()
	var main := open_scene("res://scenes/main.tscn")
	await settle()
	var m: PauseMenu = await open_dev_call(main, link)
	(fields(m)[1] as LineEdit).text = "ABC234"
	click(button(m, "Join"))
	await settle()
	check(boxes(m).is_empty() and not (fields(m)[1] as LineEdit).secret, "no addon: no box, the page is as before")
	await close_scene(main)
	link.free()


## The stash, a raid and the space map: the three scenes of this game that have the pause menu offline (an online raid's
## is the same PauseMenu, added by NetRaid).
func test_recording_box_on_every_menu() -> void:
	for path: String in ["res://scenes/stash_screen.tscn", "res://scenes/main.tscn", "res://scenes/space_map.tscn"]:
		fresh_profile()
		var link := recording_link()
		var scene := open_scene(path)
		await settle()
		var m: PauseMenu = await open_dev_call(scene, link)
		var name := path.get_file().get_basename()
		var b := boxes(m)
		check(b.size() == 1 and b[0].text == FakeRecorder.LABEL and not b[0].button_pressed,
			"%s: the recorder's box, unticked, with its label" % name)
		(link.recorder as FakeRecorder).status_changed.emit("screen recording stopped: the call's limit was reached")
		await settle()
		check(shows(m, "screen recording stopped: the call's limit was reached"), "%s: its line shows on the page" % name)
		check(Rect2(0, 0, 640, 360).encloses(panel_rect(m)), "%s: the page fits 640x360 (%s)" % [name, str(panel_rect(m))])
		await close_scene(scene)
		link.free()


func test_box_join_and_leave() -> void:
	fresh_profile()
	var link := recording_link()
	var rec := link.recorder as FakeRecorder
	var main := open_scene("res://scenes/main.tscn")
	await settle()
	var m: PauseMenu = await open_dev_call(main, link)
	var code := fields(m)[1] as LineEdit
	code.text = "ABC234"
	click(boxes(m)[0])
	await settle()
	tap(KEY_SPACE, " ")
	check(rec.consented() and root.gui_get_focus_owner() != boxes(m)[0], "a clicked box is ticked, and Space does not flip it")
	check(not code.secret, "not joined: the code can be read while typing")
	click(button(m, "Join"))
	await settle()
	check(boxes(m)[0].button_pressed and rec.consented(), "Join keeps the tick")
	check(code.secret, "joined: the code is hidden, the window is what is recorded")
	link._deliver(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), '{"ok":true,"accepted":1}'.to_utf8_buffer())
	await settle()
	check(rec.calls == ["confirmed ABC234 player"], "confirmed: the recorder is told (%s)" % str(rec.calls))
	m.close()
	m.open()
	await settle()
	button(m, "Dev call").pressed.emit()
	await settle()
	code = fields(m)[1]
	check(boxes(m)[0].button_pressed and code.secret, "reopened: still ticked, the code still hidden")
	click(button(m, "Leave"))
	await settle()
	check(rec.calls.back() == "ended" and not boxes(m)[0].button_pressed and not code.secret, "Leave: the box clears")
	await close_scene(main)
	link.free()


func stick(value: float, axis := JOY_AXIS_LEFT_X) -> void:
	var e := InputEventJoypadMotion.new()
	e.axis = axis
	e.axis_value = value
	_send(e)


func minimap_of(main: Main) -> Minimap:
	for c in main.get_node("HUD").get_children():
		if c is Minimap:
			return c
	return null


## Everything a game hotkey can change from these tests.
func game_state(main: Main) -> Array:
	var looting := main.get_node("Looting") as Looting
	return [main.player.flashlight_on, main.player.slot, minimap_of(main).visible, Sfx.volume_label(),
		looting.bag_open, looting.current != null]


## Stands the avatar on a crate, so E has something to open.
func stand_on_crate(main: Main) -> void:
	main.player.global_position = (main.get_tree().get_nodes_in_group(LootContainer.GROUP)[0] as Node2D).global_position


## The raid on the Dev call page, or null (and the scene is gone) when the page did not come up.
func raid_on_page(link: FakeLink) -> Array:
	fresh_profile()
	var main := open_scene("res://scenes/main.tscn") as Main
	await settle()
	var m: PauseMenu = await open_dev_call(main, link)
	return [main, m]


func test_no_field_focused_hotkeys_are_dead() -> void:
	var link := make_link()
	var opened: Array = await raid_on_page(link)
	var main: Main = opened[0]
	var m: PauseMenu = opened[1]
	stand_on_crate(main)
	var before := game_state(main)
	check(root.gui_get_focus_owner() == null, "the page opens with nothing focused (keyboard)")
	for k: Array in [[KEY_TAB, ""], [KEY_E, "e"], [KEY_V, "v"], [KEY_3, "3"], [KEY_2, "2"], [KEY_M, "m"], [KEY_MINUS, "-"]]:
		tap(k[0], k[1])
		check(game_state(main) == before, "no field focused: %s does nothing (%s)" % [OS.get_keycode_string(k[0]), str(game_state(main))])
	tap(KEY_ESCAPE)
	await settle()
	check(m.is_open and button(m, "Dev call") != null, "Esc still goes back to the main page")
	m.close()
	await settle()
	var flashlight := main.player.flashlight_on
	tap(KEY_V, "v")
	check(main.player.flashlight_on != flashlight, "control: with the menu shut, V works")
	tap(KEY_M, "m")
	check(not minimap_of(main).visible, "control: with the menu shut, M works")
	await close_scene(main)
	link.free()


func test_field_out_of_edit_mode_hotkeys_are_dead() -> void:
	var link := make_link()
	var opened: Array = await raid_on_page(link)
	var main: Main = opened[0]
	var m: PauseMenu = opened[1]
	var f := fields(m)
	stand_on_crate(main)
	click(f[0])
	tap(KEY_ESCAPE)
	check(root.gui_get_focus_owner() == f[0] and not f[0].is_editing(), "one Esc: the field keeps the focus, out of edit mode")
	var before := game_state(main)
	for k: Array in [[KEY_V, "v"], [KEY_3, "3"], [KEY_2, "2"], [KEY_M, "m"], [KEY_MINUS, "-"], [KEY_E, "e"]]:
		tap(k[0], k[1])
		check(game_state(main) == before, "field not editing: %s does nothing (%s)" % [OS.get_keycode_string(k[0]), str(game_state(main))])
	tap(KEY_TAB)
	check(root.gui_get_focus_owner() == f[1] and game_state(main) == before, "Tab still moves between controls")
	tap(KEY_ESCAPE)
	tap(KEY_DOWN)
	check(root.gui_get_focus_owner() == button(m, "Join"), "and so do the arrows")
	await close_scene(main)
	link.free()


func test_open_bag_shuts_on_the_page() -> void:
	fresh_profile()
	var link := make_link()
	var main := open_scene("res://scenes/main.tscn") as Main
	await settle()
	var m := menu_of(main)
	m.call_link = link
	m.open()
	tap(KEY_TAB)
	var looting := main.get_node("Looting") as Looting
	check(looting.bag_open, "control: on the main page Tab opens the bag")
	button(m, "Dev call").pressed.emit()
	await settle()
	check(not looting.bag_open, "opening the Dev call page shuts the bag")
	var f := fields(m)
	click(f[0])
	type("eve")
	check(f[0].text == "eve" and root.gui_get_focus_owner() == f[0], "and E lands in the field (%s)" % f[0].text)
	await close_scene(main)
	link.free()


func test_pad_hotkeys_are_dead() -> void:
	var link := make_link()
	var opened: Array = await raid_on_page(link)
	var main: Main = opened[0]
	var m: PauseMenu = opened[1]
	var player := main.player
	player.hp = 50.0
	player.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	pad_tap(JOY_BUTTON_GUIDE)
	await settle()
	var before := game_state(main)
	var focus := root.gui_get_focus_owner()
	check(focus == button(m, "Join"), "pad: the page focuses Join")
	for b: JoyButton in [JOY_BUTTON_BACK, JOY_BUTTON_RIGHT_STICK, JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_RIGHT,
			JOY_BUTTON_DPAD_UP, JOY_BUTTON_X]:
		pad_tap(b)
		check(game_state(main) == before, "pad: button %d does nothing (%s)" % [b, str(game_state(main))])
	(button(m, "Join") as Button).grab_focus()
	pad_tap(JOY_BUTTON_DPAD_DOWN) # also the quick-use med button
	for i in 4:
		await physics_frame
	check(root.gui_get_focus_owner() == button(m, "Back"), "pad: the d-pad still navigates")
	check(not player.med_using, "and starts no med")
	stick(1.0)
	check(NetInput.sample_controls(player).move_x == 0.0, "pad: the stick does not drive the avatar")
	stick(0.0)
	var aim := player.aim_angle
	stick(1.0, JOY_AXIS_RIGHT_Y)
	for i in 3:
		await physics_frame
	check(player.aim_angle == aim, "pad: the right stick does not aim the avatar (%f)" % player.aim_angle)
	pad_tap(JOY_BUTTON_B)
	await settle()
	check(m.is_open and button(m, "Dev call") != null, "pad: B still goes back to the main page")
	for i in 3:
		await physics_frame
	check(is_equal_approx(player.aim_angle, PI / 2.0), "control: off the page the right stick aims (%f)" % player.aim_angle)
	stick(0.0, JOY_AXIS_RIGHT_Y)
	tap(KEY_SHIFT)
	await close_scene(main)
	link.free()


func test_jump_keys_do_not_leave() -> void:
	var link := make_link()
	var opened: Array = await raid_on_page(link)
	var main: Main = opened[0]
	var m: PauseMenu = opened[1]
	(fields(m)[1] as LineEdit).text = "ABC234"
	click(button(m, "Join"))
	check(link.is_joined(), "clicked Join")
	tap(KEY_SPACE, " ")
	check(link.is_joined() and button(m, "Leave") != null, "Space after clicking Join does not leave")
	click(button(m, "Leave"))
	await settle()
	check(not link.is_joined(), "clicking Leave still leaves")
	tap(KEY_SPACE, " ")
	tap(KEY_ENTER)
	check(not link.is_joined(), "Space and Enter after clicking Leave do not rejoin")
	pad_tap(JOY_BUTTON_GUIDE)
	await settle()
	check(root.gui_get_focus_owner() == button(m, "Back"), "and a pad picked up then lands on Back, not Join")
	tap(KEY_SHIFT)
	m.close()
	m.open()
	await settle()
	button(m, "Dev call").pressed.emit()
	pad_tap(JOY_BUTTON_GUIDE)
	await settle()
	(fields(m)[1] as LineEdit).text = "ABC234"
	check(root.gui_get_focus_owner() == button(m, "Join"), "pad: Join focused")
	pad_tap(JOY_BUTTON_A)
	check(link.is_joined(), "pad: A joins")
	pad_tap(JOY_BUTTON_A)
	check(link.is_joined(), "pad: A again (jump) does not leave")

	m.close()
	m.open()
	await settle()
	button(m, "Dev call").pressed.emit()
	await settle()
	pad_tap(JOY_BUTTON_A)
	check(link.is_joined(), "pad: A on the reopened page does not leave")
	m.close()
	m.open()
	await settle()
	button(m, "Dev call").pressed.emit()
	await settle()
	button(m, "Leave").grab_focus()
	pad_tap(JOY_BUTTON_A)
	check(not link.is_joined() and root.gui_get_focus_owner() == button(m, "Back"), "pad: A on Leave leaves, the focus goes to Back")
	pad_tap(JOY_BUTTON_A)
	check(not link.is_joined(), "pad: A again does not rejoin")
	tap(KEY_SHIFT)
	await close_scene(main)
	link.free()


func test_typing_keeps_tutorial_prompts() -> void:
	var link := make_link()
	fresh_profile()
	Profile.current.tutorial_done = false
	var main := open_scene("res://scenes/main.tscn") as Main
	await settle()
	for i in 3:
		await physics_frame
	var prompts := main.get_node("TutorialPrompts") as TutorialPrompts
	check(prompts.current == &"move", "the guided raid shows the move prompt")
	var m: PauseMenu = await open_dev_call(main, link)
	tap(KEY_A, "a")
	check(prompts.current == &"move", "page open: a key leaves the prompt up")
	click(fields(m)[0])
	type("a d")
	check(prompts.current == &"move", "typing leaves the prompt up (%s)" % prompts.current)
	m.close()
	await settle()
	tap(KEY_A, "a")
	check(prompts.current != &"move", "control: with the menu shut, A dismisses it")
	await close_scene(main)
	link.free()


## The raid runs on under the page, so it can end there: the result screen must not be left without its keys, whatever
## had the focus on the page (nothing, Join, or a field).
func test_result_screen_gets_unused_keys() -> void:
	for c: Array in [[false, false], [false, true], [true, false], [true, true]]:
		var pad: bool = c[0]
		var in_field: bool = c[1]
		var what := "%s, %s" % ["pad A" if pad else "Space", "in a field" if in_field else "no field"]
		var link := make_link()
		var opened: Array = await raid_on_page(link)
		var main: Main = opened[0]
		var m: PauseMenu = opened[1]
		var raid := main.get_node("Raid") as Raid
		var code := fields(m)[1] as LineEdit
		code.text = "ABC234" # a stray press on Join would join
		if pad:
			pad_tap(JOY_BUTTON_GUIDE)
			await settle()
		if in_field:
			code.grab_focus()
			code.edit()
		main.player.take_damage(10000.0)
		await settle()
		for s in raid.summary.continued.get_connections():
			raid.summary.continued.disconnect(s.callable) # not to the stash: count it here
		var continued := [0]
		raid.summary.continued.connect(func() -> void: continued[0] += 1)
		check(not m.is_open and root.gui_get_focus_owner() == null and not MouseCapture.captured,
			"raid over with the page open (%s): the page is gone, nothing focused, the mouse stays free" % what)
		if pad:
			pad_tap(JOY_BUTTON_A)
		else:
			tap(KEY_SPACE, " ")
		check(continued[0] == 1 and not link.is_joined() and code.text == "ABC234", "and it continues (%s)" % what)
		tap(KEY_SHIFT)
		await close_scene(main)
		link.free()
