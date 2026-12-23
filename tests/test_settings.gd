extends SceneTree
## Headless settings and pause-menu tests (#108). Run: godot --headless --path . -s tests/test_settings.gd
## Autoloads do not exist under `-s`, so the Settings script is instanced by hand and pointed at a temp file.

const SettingsScript := preload("res://scripts/settings.gd")
const PLAYER_SCENE := preload("res://scenes/player.tscn")
const TEST_PATH := "user://test_settings_108.cfg"
const T := Level.TILE

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	Sfx.settings_path = TEST_PATH
	CombatFeedback.settings_path = TEST_PATH
	Ambience.settings_path = TEST_PATH
	test_defaults_without_a_file()
	test_round_trip()
	test_values_reach_buses()
	test_ambience_slider_drives_ambience_volume()
	test_shake_intensity_scales_camera_shake()
	test_damage_numbers_toggle()
	test_integer_scale_lock()
	test_save_keeps_other_sections()
	test_sfx_mute_and_clamp()
	test_malformed_settings_recover()
	test_controls_list_reads_input_map()
	await test_controls_pad_settings_rows()
	await test_esc_opens_and_closes_in_a_raid()
	await test_raid_keeps_ticking_while_menu_is_open()
	await test_debug_true_pause()
	await test_esc_on_stash_screen_opens_menu()
	test_settings_page_drives_settings()
	_clean()
	print("settings tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, msg: String) -> void:
	_checks += 1
	if ok:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _clean() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_PATH))


func fresh() -> Node:
	_clean()
	var s: Node = SettingsScript.new()
	s.path = TEST_PATH
	return s


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func test_defaults_without_a_file() -> void:
	var s := fresh()
	s.load_file()
	check(is_equal_approx(s.master, 1.0) and is_equal_approx(s.ambience, 1.0), "master and ambience default to full")
	check(s.integer_scale and not s.fullscreen, "defaults: integer scale on, windowed")
	check(is_equal_approx(s.shake_intensity, 1.0) and s.damage_numbers, "defaults: full shake, damage numbers on")
	s.free()


func test_round_trip() -> void:
	var s := fresh()
	s.master = 0.4
	s.sfx = 0.5
	s.ambience = 0.25
	s.fullscreen = false
	s.integer_scale = false
	s.shake_intensity = 0.3
	s.damage_numbers = false
	s.save()
	var cfg := ConfigFile.new()
	check(cfg.load(TEST_PATH) == OK, "save writes the file")
	check(is_equal_approx(float(cfg.get_value("audio", "master_volume", -1)), 0.4), "[audio] master_volume saved as 0.4")
	check(is_equal_approx(float(cfg.get_value("audio", "ambience_volume", -1)), 0.25), "[audio] ambience_volume saved as 0.25")
	check(cfg.get_value("video", "integer_scale", true) == false, "[video] integer_scale saved as false")
	var s2: Node = SettingsScript.new()
	s2.path = TEST_PATH
	s2.load_file()
	check(is_equal_approx(s2.master, 0.4), "master round-trips")
	check(is_equal_approx(s2.sfx, 0.5), "sfx round-trips (via sfx_volume_db)")
	check(is_equal_approx(s2.ambience, 0.25), "ambience round-trips")
	check(not s2.integer_scale and not s2.fullscreen, "toggles round-trip")
	check(is_equal_approx(s2.shake_intensity, 0.3), "shake intensity round-trips")
	check(not s2.damage_numbers, "damage numbers toggle round-trips")
	s.free()
	s2.free()


func _bus_linear(name: StringName) -> float:
	return db_to_linear(AudioServer.get_bus_volume_db(AudioServer.get_bus_index(name)))


func test_values_reach_buses() -> void:
	var s := fresh()
	s.master = 0.5
	s.sfx = 0.5
	s.ambience = 0.25
	s.apply()
	check(absf(_bus_linear(&"Master") - 0.5) < 0.01, "Master bus is at 50%% (got %.3f)" % _bus_linear(&"Master"))
	check(absf(Sfx.volume_db() - -15.0) < 0.01, "SFX slider at 50%% is -15 dB (got %.2f)" % Sfx.volume_db())
	var amb := 0.25 * db_to_linear(Ambience.BUS_DB)
	check(absf(_bus_linear(&"Ambience") - amb) < 0.01, "Ambience bus is at 25%% of its trim (got %.3f)" % _bus_linear(&"Ambience"))
	s.sfx = 0.0
	s.apply()
	check(Sfx.is_muted(), "SFX slider at 0 mutes the SFX bus")
	s.sfx = 1.0
	s.master = 1.0
	s.ambience = 1.0
	s.apply()
	check(not Sfx.is_muted() and Sfx.volume_db() == 0.0, "SFX slider at full unmutes at 0 dB")
	s.free()


func test_ambience_slider_drives_ambience_volume() -> void:
	var s := fresh()
	s.ambience = 0.4
	s.apply()
	var i := AudioServer.get_bus_index(&"Ambience")
	check(is_equal_approx(Ambience.volume, 0.4), "the Ambience slider sets Ambience.volume")
	check(i != -1 and AudioServer.get_bus_send(i) == Sfx.BUS, "the one Ambience bus still sends to SFX")
	var n := AudioServer.bus_count
	s.apply()
	check(AudioServer.bus_count == n, "applying again does not add another bus")
	s.free()


func test_shake_intensity_scales_camera_shake() -> void:
	var cam := GameCamera.new()
	root.add_child(cam)
	var s := fresh()
	s.shake_intensity = 0.5
	s.apply()
	CombatFeedback.shake_enabled = true
	CombatFeedback.shake(cam, 2.0)
	check(is_equal_approx(cam.current_shake(), 1.0), "50%% intensity halves a 2.0 shake (got %.2f)" % cam.current_shake())
	var cam2 := GameCamera.new()
	root.add_child(cam2)
	s.shake_intensity = 0.0
	s.apply()
	CombatFeedback.shake(cam2, 4.0)
	check(cam2.current_shake() == 0.0, "0% intensity means no shake")
	s.shake_intensity = 1.0
	s.apply()
	cam.queue_free()
	cam2.queue_free()
	s.free()


func test_damage_numbers_toggle() -> void:
	var s := fresh()
	var holder := Node2D.new()
	root.add_child(holder)
	var player: Player = PLAYER_SCENE.instantiate()
	holder.add_child(player)
	var target := Node2D.new()
	holder.add_child(target)
	s.damage_numbers = false
	s.apply()
	var before := holder.get_child_count()
	CombatFeedback.on_hit(target, Vector2.ZERO, 5.0, false, player)
	check(holder.get_child_count() == before, "no damage number when the toggle is off")
	s.damage_numbers = true
	s.apply()
	CombatFeedback.on_hit(target, Vector2.ZERO, 5.0, false, player)
	var shown := false
	for c in holder.get_children():
		if c is Fx:
			shown = true
	check(shown or holder.get_child_count() > before, "a damage number appears when the toggle is on (fog may hide it)")
	holder.queue_free()
	s.free()


func test_integer_scale_lock() -> void:
	var s := fresh()
	s.integer_scale = false
	s.apply()
	check(root.content_scale_stretch == Window.CONTENT_SCALE_STRETCH_FRACTIONAL, "lock off gives fractional stretch")
	s.integer_scale = true
	s.apply()
	check(root.content_scale_stretch == Window.CONTENT_SCALE_STRETCH_INTEGER, "lock on gives integer stretch")
	s.free()


func test_save_keeps_other_sections() -> void:
	_clean()
	var cfg := ConfigFile.new()
	cfg.set_value("other", "keep", 7)
	cfg.save(TEST_PATH)
	var s: Node = SettingsScript.new()
	s.path = TEST_PATH
	s.save()
	var back := ConfigFile.new()
	back.load(TEST_PATH)
	check(back.get_value("other", "keep", 0) == 7, "save keeps sections it does not own")
	s.free()


func test_controls_list_reads_input_map() -> void:
	var rows := PauseMenu.controls()
	check(rows.size() >= 10, "the controls page lists the bindings (got %d)" % rows.size())
	var joined := ""
	for r in rows:
		joined += "%s=%s;" % [r[0], r[1]]
	check(joined.contains("Esc"), "Esc is listed")
	check(joined.contains("Fire") and joined.contains("Reload"), "fire and reload are listed")
	for r in rows:
		if String(r[1]).strip_edges() == "":
			check(false, "binding text for %s is empty" % r[0])


## Pad rows with no pad button; the minimap is a hold of View (#347), and there is no manual battery swap.
const PAD_UNBOUND := {}
# Controls rows whose action a Settings page control covers on a pad (PauseMenu.PAD_SETTINGS).
const PAD_SETTINGS_ROWS := ["Screen shake", "Ambience", "SFX volume down", "SFX volume up"]


func _row_text(rows: Array, label: String) -> String:
	for r in rows:
		if r[0] == label:
			return String(r[1])
	return "<missing row %s>" % label


func test_controls_pad_settings_rows() -> void:
	var s := fresh()
	var menu := PauseMenu.new()
	menu.settings = s
	root.add_child(menu)
	await process_frame
	menu._show("settings")
	var texts := [] # the Settings page's control labels (not the page header or the Back button)
	for c in menu._body.get_children().slice(1):
		if c is Label or c is CheckBox:
			texts.append(c.text)
		for d in c.get_children():
			if d is Label or d is CheckBox:
				texts.append(d.text)
	menu._show("controls")
	check(menu._body.has_theme_constant_override("separation"), "the controls page tightens its rows")
	menu._show("main")
	check(not menu._body.has_theme_constant_override("separation"), "leaving the controls page restores the row spacing")
	menu.free()
	s.free()
	var pad := PauseMenu.controls(true)
	for label in PAD_SETTINGS_ROWS:
		var t := _row_text(pad, label)
		check(t.begins_with("Settings"), "pad row %s reads Settings (got %s)" % [label, t])
		var control := t.trim_prefix("Settings: ")
		check(texts.has(control), "pad row %s points at a real Settings control '%s'" % [label, control])
	for r in pad:
		if not PAD_SETTINGS_ROWS.has(r[0]):
			check(not String(r[1]).begins_with("Settings"), "pad row %s is not a Settings row" % r[0])
	check(_row_text(pad, "Jump") != "unbound" and not _row_text(pad, "Jump").begins_with("Settings"), "pad Jump still shows a pad button")
	check(_row_text(pad, "Fire") != "unbound" and not _row_text(pad, "Fire").begins_with("Settings"), "pad Fire still shows a pad button")
	for label in PAD_UNBOUND:
		check(_row_text(pad, label) == PAD_UNBOUND[label], "pad row %s reads %s" % [label, PAD_UNBOUND[label]])
	var kbm := PauseMenu.controls(false)
	for r in kbm:
		check(String(r[1]) != "unbound" and not String(r[1]).begins_with("Settings"), "keyboard row %s shows a key (%s)" % [r[0], r[1]])
	check(_row_text(pad, "Minimap") == "Hold View" and _row_text(pad, "Inventory") == "View", "pad: Inventory is View, Minimap is Hold View (#347)")
	check(_row_text(pad, "Swap battery") == "<missing row Swap battery>", "no Swap battery row (#347)")
	for label in PAD_SETTINGS_ROWS + ["Minimap"]:
		var k := _row_text(kbm, label)
		check(k.strip_edges() != "" and k != "?", "keyboard row %s shows a key (%s)" % [label, k])


# --- pause menu in a raid ---------------------------------------------------------

func make_world(with_menu := true) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	var player: Player = PLAYER_SCENE.instantiate()
	player.level_path = NodePath("../Level")
	player.name = "Player"
	var raid := Raid.new()
	raid.name = "Raid"
	raid.level_path = NodePath("../Level")
	raid.player_path = NodePath("../Player")
	root_node.add_child(level)
	root_node.add_child(player)
	root_node.add_child(raid)
	var menu := PauseMenu.new()
	menu.raid = raid
	root_node.add_child(menu)
	root.add_child(root_node)
	player.global_position = Vector2(6 * T + 8, 66 * T)
	MouseCapture.reset()
	return {"root": root_node, "player": player, "raid": raid, "menu": menu}


func teardown(w: Dictionary) -> void:
	paused = false
	w.root.queue_free()
	MouseCapture.reset()


func press_esc() -> void:
	var e := InputEventAction.new()
	e.action = "ui_cancel"
	e.pressed = true
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func test_esc_opens_and_closes_in_a_raid() -> void:
	var w := make_world()
	var menu: PauseMenu = w.menu
	await frames(2)
	check(not menu.is_open, "the menu starts closed")
	press_esc()
	await frames(1)
	check(menu.is_open, "Esc opens the menu")
	check(not MouseCapture.captured, "opening releases the mouse")
	check(not paused, "opening does not pause the tree")
	check(menu.status_text().contains("raid continues"), "in a raid the menu says the raid continues")
	press_esc()
	await frames(1)
	check(not menu.is_open, "Esc closes the menu")
	check(MouseCapture.captured, "closing recaptures the mouse in a raid")
	teardown(w)
	await frames(1)


func test_raid_keeps_ticking_while_menu_is_open() -> void:
	var w := make_world()
	var raid: Raid = w.raid
	var menu: PauseMenu = w.menu
	await frames(2)
	menu.open()
	var t0 := raid.time_left
	await frames(30)
	check(raid.time_left < t0, "the raid timer keeps ticking with the menu open (%.3f -> %.3f)" % [t0, raid.time_left])
	check(not paused, "the tree is not paused")
	teardown(w)
	await frames(1)


func test_debug_true_pause() -> void:
	var w := make_world()
	var menu: PauseMenu = w.menu
	await frames(2)
	menu.open()
	var gate := DebugGate.on()
	check(menu.can_true_pause() == gate, "the true-pause option is offered only when the debug gate is on")
	if gate:
		menu.set_true_pause(true)
		check(paused, "debug true pause pauses the tree")
		menu.close()
		check(not paused, "closing the menu lifts a true pause")
	teardown(w)
	await frames(1)


func test_esc_on_stash_screen_opens_menu() -> void:
	var screen: Control = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await frames(2)
	var menu: PauseMenu = null
	for c in screen.get_children():
		if c is PauseMenu:
			menu = c
	check(menu != null, "the stash screen carries a pause menu")
	if menu != null:
		press_esc()
		await frames(1)
		check(menu.is_open, "Esc opens the menu on the stash screen")
		check(menu.status_text() != "" and not menu.status_text().contains("raid continues"), "stash menu does not claim a raid runs")
		press_esc()
		await frames(1)
		check(not menu.is_open, "Esc closes it again")
	screen.queue_free()
	await frames(1)
	MouseCapture.reset()


func test_settings_page_drives_settings() -> void:
	var s := fresh()
	var menu := PauseMenu.new()
	menu.settings = s
	root.add_child(menu)
	menu.set_master_percent(40)
	check(is_equal_approx(s.master, 0.4), "the master slider drives Settings")
	menu.set_shake_percent(25)
	check(is_equal_approx(s.shake_intensity, 0.25), "the shake slider drives Settings")
	var cfg := ConfigFile.new()
	check(cfg.load(TEST_PATH) == OK and is_equal_approx(float(cfg.get_value("audio", "master_volume", -1)), 0.4), "slider changes are saved")
	menu.queue_free()
	s.free()
	CombatFeedback.shake_scale = 1.0


func _write_sfx_db(db: float) -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("audio", "sfx_volume_db", db)
	cfg.save(TEST_PATH)


func _load_sfx(db: float) -> float:
	_clean()
	_write_sfx_db(db)
	var s: Node = SettingsScript.new()
	s.path = TEST_PATH
	s.load_file()
	var v: float = s.sfx
	s.free()
	return v


func test_sfx_mute_and_clamp() -> void:
	var was_muted := Sfx.is_muted()
	var was_db := Sfx.volume_db()
	check(_load_sfx(Sfx.MUTE_DB) == 0.0, "sfx_volume_db = MUTE_DB loads sfx 0.0")
	check(_load_sfx(-45.0) == 0.0, "sfx_volume_db = -45 clamps to sfx 0.0")
	check(_load_sfx(6.0) == 1.0, "sfx_volume_db = +6 clamps to sfx 1.0")
	var s := fresh()
	s.sfx = 0.0
	s.save()
	var cfg := ConfigFile.new()
	cfg.load(TEST_PATH)
	check(float(cfg.get_value("audio", "sfx_volume_db", 0.0)) == Sfx.MUTE_DB, "save() with sfx 0.0 writes MUTE_DB")
	s.apply()
	check(Sfx.is_muted(), "apply() with sfx 0.0 mutes the SFX bus")
	s.sfx = 1.0
	s.apply()
	check(not Sfx.is_muted(), "apply() with sfx 1.0 unmutes the SFX bus")
	s.free()
	_restore_sfx(was_muted, was_db)


func _restore_sfx(was_muted: bool, was_db: float) -> void:
	var i := AudioServer.get_bus_index(Sfx.BUS)
	if i != -1:
		AudioServer.set_bus_mute(i, was_muted)
		if not was_muted:
			AudioServer.set_bus_volume_db(i, was_db)


# --- malformed settings.cfg (#603) ---------------------------------------------------

## Writes TEST_PATH with an unrelated section and key plus `values` ("section/key" -> value).
func _write_cfg(values: Dictionary) -> void:
	_clean()
	var cfg := ConfigFile.new()
	cfg.set_value("other", "keep", 7)
	cfg.set_value("audio", "unrelated_key", "x")
	for k in values:
		var parts := String(k).split("/")
		cfg.set_value(parts[0], parts[1], values[k])
	cfg.save(TEST_PATH)


func _settings_from(values: Dictionary) -> Node:
	_write_cfg(values)
	var s: Node = SettingsScript.new()
	s.path = TEST_PATH
	s.load_file()
	return s


## ConfigFile.set_value(key, null) erases the key, so null must be written as raw cfg text (#605).
func _test_raw_null_values() -> void:
	_clean()
	var f := FileAccess.open(TEST_PATH, FileAccess.WRITE)
	f.store_string("[audio]\nmaster_volume=null\nambience_volume=null\nambience=null\nsfx_volume_db=null\n[video]\nshake_intensity=null\nfullscreen=null\ninteger_scale=null\ndamage_numbers=null\nscreen_shake=null\n")
	f.close()
	var s: Node = SettingsScript.new()
	s.path = TEST_PATH
	s.master = 0.4
	s.ambience = 0.3
	s.shake_intensity = 0.2
	s.fullscreen = true
	s.integer_scale = false
	s.damage_numbers = false
	Sfx.set_volume_db(-12.0)
	s.load_file()
	check(is_equal_approx(s.master, 0.4) and is_equal_approx(s.ambience, 0.3) and is_equal_approx(s.shake_intensity, 0.2),
			"raw null: Settings numbers keep their current values")
	check(s.fullscreen and not s.integer_scale and not s.damage_numbers, "raw null: Settings booleans keep their current values")
	check(is_equal_approx(s.sfx, s.sfx_from_bus()), "raw null: Settings sfx keeps the current volume")
	s.free()
	Ambience.volume = 0.5
	Ambience.enabled = false
	Ambience.load_settings()
	check(is_equal_approx(Ambience.volume, 0.5) and not Ambience.enabled, "raw null: Ambience keeps the current values")
	Sfx.set_volume_db(-12.0)
	Sfx.load_settings()
	check(Sfx.volume_db() == -12.0 and not Sfx.is_muted(), "raw null: Sfx keeps -12 dB")


func test_malformed_settings_recover() -> void:
	var was_muted := Sfx.is_muted()
	var was_db := Sfx.volume_db()
	var bad_numbers: Array = ["loud", [1, 2], {"a": 1}, NAN, INF, -INF, true, null]
	for bad in bad_numbers:
		var label := var_to_str(bad).replace("\n", " ")
		var s := _settings_from({"audio/master_volume": bad, "audio/ambience_volume": bad, "audio/sfx_volume_db": bad,
				"video/shake_intensity": bad})
		check(is_equal_approx(s.master, 1.0) and is_equal_approx(s.ambience, 1.0) and is_equal_approx(s.shake_intensity, 1.0),
				"Settings: %s volume and shake values keep their defaults" % label)
		check(is_equal_approx(s.sfx, s.sfx_from_bus()), "Settings: %s sfx_volume_db keeps the current sfx" % label)
		s.free()
		_write_cfg({"audio/ambience_volume": bad, "audio/ambience": bad})
		Ambience.volume = 0.5
		Ambience.enabled = false
		Ambience.load_settings()
		# `true` is a valid bool for the ambience toggle, so it legitimately enables it.
		check(is_equal_approx(Ambience.volume, 0.5) and Ambience.enabled == (bad is bool and bad), "Ambience: %s keeps the current values" % label)
		_write_cfg({"audio/sfx_volume_db": bad})
		Sfx.set_volume_db(-12.0)
		Sfx.load_settings()
		check(Sfx.volume_db() == -12.0 and not Sfx.is_muted(), "Sfx: %s keeps -12 dB (got %.1f)" % [label, Sfx.volume_db()])
		Sfx.set_volume_db(-12.0)
		AudioServer.set_bus_mute(AudioServer.get_bus_index(Sfx.BUS), true)
		Sfx.load_settings()
		check(Sfx.is_muted(), "Sfx: %s keeps a muted bus muted" % label)
	var bad_bools: Array = ["yes", 1, 0.0, [true], {"a": true}, null]
	for bad in bad_bools:
		var label := var_to_str(bad).replace("\n", " ")
		var s := _settings_from({"video/fullscreen": bad, "video/integer_scale": bad, "video/damage_numbers": bad})
		check(not s.fullscreen and s.integer_scale and s.damage_numbers, "Settings: %s booleans keep their defaults" % label)
		s.free()
		_write_cfg({"video/screen_shake": bad, "audio/ambience": bad})
		CombatFeedback.shake_enabled = true
		CombatFeedback.load_settings()
		check(CombatFeedback.shake_enabled, "CombatFeedback: %s screen_shake keeps the default" % label)
		Ambience.enabled = true
		Ambience.load_settings()
		check(Ambience.enabled, "Ambience: %s ambience toggle keeps the default" % label)
	var mixed := _settings_from({"audio/master_volume": "loud", "audio/ambience_volume": 0.5, "video/fullscreen": 1,
			"video/shake_intensity": 0.25})
	check(is_equal_approx(mixed.master, 1.0) and is_equal_approx(mixed.ambience, 0.5) and is_equal_approx(mixed.shake_intensity, 0.25),
			"valid keys still load when a sibling key is malformed")
	mixed.free()
	var hi := _settings_from({"audio/master_volume": 7.0, "audio/ambience_volume": -3, "video/shake_intensity": 99})
	check(is_equal_approx(hi.master, 1.0) and hi.ambience == 0.0 and is_equal_approx(hi.shake_intensity, 1.0),
			"Settings: out-of-range values clamp to 0..1")
	hi.free()
	_write_cfg({"audio/sfx_volume_db": 999})
	Sfx.load_settings()
	check(Sfx.volume_db() == 0.0, "Sfx: +999 dB clamps to 0 dB")
	_write_cfg({"audio/sfx_volume_db": -50})
	Sfx.load_settings()
	check(Sfx.volume_db() == Sfx.MIN_VOLUME_DB and not Sfx.is_muted(), "Sfx: -50 dB clamps to MIN_VOLUME_DB")
	_write_cfg({"audio/sfx_volume_db": Sfx.MUTE_DB})
	Sfx.load_settings()
	check(Sfx.is_muted(), "Sfx: MUTE_DB still mutes")
	_write_cfg({"audio/sfx_volume_db": -1000.0})
	Sfx.load_settings()
	check(Sfx.is_muted(), "Sfx: below MUTE_DB still mutes")
	_test_raw_null_values()
	# A file with none of our sections keeps every default.
	_clean()
	var only_other := ConfigFile.new()
	only_other.set_value("other", "keep", 7)
	only_other.save(TEST_PATH)
	var m: Node = SettingsScript.new()
	m.path = TEST_PATH
	m.load_file()
	check(is_equal_approx(m.master, 1.0) and m.integer_scale and not m.fullscreen and m.damage_numbers, "missing sections keep the Settings defaults")
	Ambience.volume = 1.0
	Ambience.enabled = true
	Ambience.load_settings()
	CombatFeedback.shake_enabled = true
	CombatFeedback.load_settings()
	check(is_equal_approx(Ambience.volume, 1.0) and Ambience.enabled and CombatFeedback.shake_enabled, "missing sections keep the per-feature defaults")
	m.free()
	# Unrelated sections and keys survive a save after a malformed load.
	var s2 := _settings_from({"audio/master_volume": NAN, "video/fullscreen": "yes"})
	s2.save()
	var back := ConfigFile.new()
	back.load(TEST_PATH)
	check(back.get_value("other", "keep", 0) == 7 and back.get_value("audio", "unrelated_key", "") == "x",
			"save() after a malformed load keeps unrelated sections and keys")
	check(is_finite(float(back.get_value("audio", "master_volume", NAN))), "save() rewrites master_volume as a finite number")
	s2.free()
	Ambience.volume = 1.0
	Ambience.enabled = true
	CombatFeedback.shake_enabled = true
	_restore_sfx(was_muted, was_db)
