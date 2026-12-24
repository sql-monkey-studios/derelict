extends SceneTree
## Title screen (#817): every boot opens it, Play goes on to Boot's usual route (new, tutorial, returning, abandoned
## raid), the net flags skip it, and keyboard, pad and mouse all drive it. Real scenes; a temp profile and settings file.
## Run: godot --headless --path . -s tests/test_title_screen.gd. Exits 1 on any failed check.

const TMP := "user://test_title_screen_tmp.json"
const SETTINGS_TMP := "user://test_title_screen_settings.cfg"
const LOGIN_SCENE := "res://scenes/login_failed.tscn"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_when_it_is_due()
	Boot.save_path_override = TMP
	Boot.show_title_headless = true
	await test_new_player()
	await test_tutorial_player()
	await test_returning_player()
	await test_abandoned_raid()
	await test_keyboard_and_pad()
	await test_mouse()
	await test_settings()
	await test_quit()
	await test_back_to_title()
	await test_net_flags_skip_it()
	_cleanup()
	Boot.save_path_override = ""
	Boot.show_title_headless = false
	print("title screen tests: %d checks, %d failed" % [_checks, _failures])
	Input.flush_buffered_events()
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _cleanup() -> void:
	for path in [TMP, TMP + ".tmp", TMP + ".bak", SETTINGS_TMP]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _reset() -> void:
	_cleanup()
	paused = false
	Profile.current = null
	ShipState.raid_from_space = false
	ShipState.raid_dock = &""
	ShipState.snapshot = {}
	ShipState.last_notice = ""


## A saved profile on disk, then a fresh process's view of it (nothing cached).
func _save(tutorial_done: bool, in_raid := false) -> void:
	_reset()
	Profile.save_path = TMP
	var p := Profile.new()
	p.tutorial_done = tutorial_done
	p.raid_in_progress = in_raid
	p.save()


func _path() -> String:
	return current_scene.scene_file_path if current_scene else "null"


## Waits (capped) for the current scene to be `path`, then a few frames so it settles.
func _scene_is(path: String) -> bool:
	for i in 300:
		if _path() == path:
			break
		await process_frame
	for i in 3:
		await physics_frame
	return _path() == path


func _boot() -> TitleScreen:
	change_scene_to_file("res://scenes/boot.tscn")
	check(await _scene_is(Boot.TITLE_SCENE), "boot opens the title screen (got %s)" % _path())
	return current_scene as TitleScreen


func _send(e: InputEvent) -> void:
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func _key(code: Key) -> void:
	for pressed in [true, false]:
		var e := InputEventKey.new()
		e.keycode = code
		e.physical_keycode = code
		e.pressed = pressed
		_send(e)
	await process_frame


func _pad(b: JoyButton) -> void:
	for pressed in [true, false]:
		var e := InputEventJoypadButton.new()
		e.button_index = b
		e.pressed = pressed
		_send(e)
	await process_frame


func _click(c: Control) -> void:
	var at := c.get_global_rect().get_center()
	for pressed in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = pressed
		e.position = at
		e.global_position = at
		root.push_input(e, true)
	await process_frame


func _focus() -> Control:
	return root.gui_get_focus_owner()


func test_when_it_is_due() -> void:
	Boot.show_title_headless = false
	check(not Boot.take_title_due("headless"), "a headless run skips the title screen")
	check(Boot.take_title_due("macOS"), "a windowed boot opens it")
	Boot.play_requested = true
	check(not Boot.take_title_due("macOS"), "the boot after Play goes on into the game")
	check(Boot.take_title_due("macOS"), "and only that one")


func test_new_player() -> void:
	_reset()
	var t := await _boot()
	if t == null:
		return
	check(not FileAccess.file_exists(TMP), "the title screen writes no profile")
	t.play_button.pressed.emit()
	check(await _scene_is(Boot.RAID_SCENE), "new player: Play goes into the first raid (got %s)" % _path())
	check(current_scene is Main and (current_scene as Main).guided, "and it is the guided raid")


func test_tutorial_player() -> void:
	_save(false)
	var t := await _boot()
	if t == null:
		return
	t.play_button.pressed.emit()
	check(await _scene_is(Boot.STASH_SCENE), "tutorial pending: Play opens the stash (got %s)" % _path())


func test_returning_player() -> void:
	_save(true)
	var t := await _boot()
	if t == null:
		return
	t.play_button.pressed.emit()
	check(await _scene_is(Boot.SPACE_SCENE), "returning player: Play opens the space map (got %s)" % _path())


func test_abandoned_raid() -> void:
	_save(true, true)
	Boot.show_summary_headless = true
	var t := await _boot()
	if t == null:
		return
	check(Profile.load_profile(TMP).raid_in_progress, "the title screen leaves the abandoned raid unresolved")
	t.play_button.pressed.emit()
	check(await _scene_is("res://scenes/boot.tscn"), "Play on an abandoned raid stays in Boot for the result")
	var found := current_scene.get_children().filter(func(c: Node) -> bool: return c is RaidSummary)
	check(found.size() == 1, "the abandoned raid's result screen shows")
	if found.size() == 1:
		(found[0] as RaidSummary).continue_now()
		check(await _scene_is(Boot.SPACE_SCENE), "Continue goes on to the space map (got %s)" % _path())

	# A boarding quit mid-way also leaves the hold-loss notice (#631): it must survive the title screen.
	_save(true)
	var p := Profile.load_profile(TMP)
	p.hold.auto_place(ItemStack.new(ItemRegistry.get_def(&"scrap"), 1))
	p.mark_boarding_started({"fuel": 40.0, "x": 500.0, "y": 500.0, "heading": 0.0, "last_dock": "derelict_a", "waypoint": "", "shield": 0.0, "hull": 50.0})
	ShipState.last_notice = ""
	Profile.current = null
	t = await _boot()
	if t == null:
		return
	t.play_button.pressed.emit()
	check(await _scene_is("res://scenes/boot.tscn"), "abandoned boarding: Play stays in Boot for the result")
	found = current_scene.get_children().filter(func(c: Node) -> bool: return c is RaidSummary)
	check(found.size() == 1, "the abandoned boarding's result screen shows")
	if found.size() == 1:
		(found[0] as RaidSummary).continue_now()
		check(await _scene_is(Boot.SPACE_SCENE), "then the space map (got %s)" % _path())
	check(ShipState.last_notice.begins_with("Pirates took from your hold: "), "the hold-loss notice is kept: \"%s\"" % ShipState.last_notice)
	Boot.show_summary_headless = false


func test_keyboard_and_pad() -> void:
	_save(true)
	MouseCapture.captured = true
	var t := await _boot()
	if t == null:
		return
	check(not MouseCapture.captured and Input.mouse_mode != Input.MOUSE_MODE_HIDDEN, "the mouse cursor is visible")
	check(_focus() == t.play_button, "Play has the focus")
	await _key(KEY_DOWN)
	check(_focus() == t.join_button, "down arrow moves to Join online")
	await _key(KEY_DOWN)
	check(_focus() == t.settings_button, "then to Settings")
	await _key(KEY_DOWN)
	check(_focus() == t.quit_button, "then to Quit")
	await _key(KEY_UP)
	await _pad(JOY_BUTTON_DPAD_UP)
	await _pad(JOY_BUTTON_DPAD_UP)
	check(_focus() == t.play_button, "d-pad up returns to Play")
	await _key(KEY_ESCAPE)
	await _pad(JOY_BUTTON_B)
	check(not t.settings_menu.is_open, "Esc and B open no menu on the title screen")
	await _pad(JOY_BUTTON_A)
	check(await _scene_is(Boot.SPACE_SCENE), "pad A on Play starts the game (got %s)" % _path())
	_save(true)
	t = await _boot()
	if t == null:
		return
	await _key(KEY_ENTER)
	check(await _scene_is(Boot.SPACE_SCENE), "Enter on Play starts the game (got %s)" % _path())


func test_mouse() -> void:
	_save(true)
	var t := await _boot()
	if t == null:
		return
	await _click(t.play_button)
	check(await _scene_is(Boot.SPACE_SCENE), "a click on Play starts the game (got %s)" % _path())


func test_settings() -> void:
	_reset()
	var t := await _boot()
	if t == null:
		return
	var s: Node = (load("res://scripts/settings.gd") as GDScript).new()
	s.path = SETTINGS_TMP
	t.add_child(s)
	var m := t.settings_menu
	m.settings = s
	await _click(t.settings_button)
	check(m.is_open, "Settings opens the pause menu's page")
	var sliders := m.find_children("*", "HSlider", true, false)
	check(sliders.size() == 4, "with its volume and shake sliders (%d)" % sliders.size())
	var texts := m.find_children("*", "Button", true, false).map(func(b: Button) -> String: return b.text)
	check(not texts.has("Resume") and not texts.has("Quit to desktop"), "and not the in-game menu %s" % [texts])
	check(not t.play_button.is_visible_in_tree(), "the title buttons are out of the way")
	check(sliders.size() > 0 and _focus() == sliders[0], "the first control has the focus, for keys and pad")
	var before: float = sliders[0].value
	await _key(KEY_LEFT)
	check(sliders[0].value == before - 1.0, "left arrow turns the volume down")
	await _key(KEY_DOWN)
	await _pad(JOY_BUTTON_DPAD_DOWN) # keyboard to pad: the focus moves on from where it was
	check(sliders.size() == 4 and _focus() == sliders[2], "switching device keeps the focused control")
	await _key(KEY_DOWN)
	check(sliders.size() == 4 and _focus() == sliders[3], "and switching back does too")
	for close: Callable in [_key.bind(KEY_ESCAPE), _pad.bind(JOY_BUTTON_B)]:
		if not m.is_open:
			t.open_settings()
		await close.call()
		check(not m.is_open and t.play_button.is_visible_in_tree() and _focus() == t.settings_button,
				"Esc / B go back to the title buttons")
	t.open_settings()
	var back := m.find_children("*", "Button", true, false).filter(func(b: Button) -> bool: return b.text == "Back")
	check(back.size() == 1, "the page has Back")
	if back.size() == 1:
		await _click(back[0])
		check(not m.is_open and _focus() == t.settings_button, "Back closes it")


func test_quit() -> void:
	_reset()
	var t := await _boot()
	if t == null:
		return
	var quits := [0]
	t.quit_call = func() -> void: quits[0] += 1
	await _click(t.quit_button)
	check(quits[0] == 1, "Quit quits")


func test_back_to_title() -> void:
	_reset()
	change_scene_to_file(LOGIN_SCENE)
	check(await _scene_is(LOGIN_SCENE), "the failed-login screen is up")
	(current_scene as LoginFailed).back_to_title()
	check(await _scene_is(Boot.TITLE_SCENE), "\"Back to title\" returns to the title screen (got %s)" % _path())


func test_net_flags_skip_it() -> void:
	var server := NetLaunch.parse(PackedStringArray(["--server", "--bind", "127.0.0.1", "--port", "24817"]), true)
	var client := NetLaunch.parse(PackedStringArray(["--connect", "127.0.0.1", "--port", "24818", "--dev-login", "t"]), true)
	for config: Dictionary in [server, client]:
		_reset()
		NetLaunch.pending = config
		change_scene_to_file("res://scenes/boot.tscn")
		var label := "--server" if config.mode == NetLaunch.Mode.SERVER else "--connect"
		check(await _scene_is(Boot.NET_SCENE), "%s skips the title screen (got %s)" % [label, _path()])
		unload_current_scene()
		root.multiplayer.multiplayer_peer = null
		await process_frame
