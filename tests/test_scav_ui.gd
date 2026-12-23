extends SceneTree
## Headless scav kit UI tests (#336). Run: godot --headless --path . -s tests/test_scav_ui.gd
## The real stash screen and HUD against a Profile with an injected clock. Exits 1 on any failed check.

const TMP := "user://test_scav_ui_tmp.json"

var _failures := 0
var _checks := 0
var _now := 1000.0


func _initialize() -> void:
	await process_frame
	Profile.save_path = TMP
	var prev_profile := Profile.current
	test_clock_text()
	await test_stash_states()
	await test_hud_hint()
	await test_hud_layout_and_one_shot()
	await test_full_loadout_and_live_refresh()
	Profile.current = prev_profile
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("scav ui tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func width(text: String) -> float:
	return ThemeDB.fallback_font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x


func new_profile() -> Profile:
	var p := Profile.new()
	p.tutorial_done = true
	p.credits = 0
	p.now_fn = func() -> float: return _now
	Profile.current = p
	return p


func gun() -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(&"pistol"), 1)


func fits(l: Label) -> bool:
	var r := Rect2(l.global_position, Vector2(width(l.text), 10.0))
	return Rect2(Vector2.ZERO, Vector2(640, 360)).encloses(r)


func test_clock_text() -> void:
	check(ScavUi.clock(900.0) == "15:00", "900 s reads 15:00")
	check(ScavUi.clock(61.2) == "1:02", "61.2 s rounds up to 1:02")
	check(ScavUi.clock(0.4) == "0:01", "under a second still reads 0:01")


func test_stash_states() -> void:
	_now = 1000.0
	var p := new_profile()
	var stash: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(stash)
	await process_frame
	var l: Label = stash._scav_label
	check(l.text == "Scav kit ready", "no gun, cooldown clear: ready (%s)" % l.text)
	p.scav_ready_at = _now + 125.0
	stash._process(0.4)
	check(l.text == "Scav kit ready", "no refresh inside a second")
	stash._process(0.7)
	check(l.text == "Scav kit in 2:05", "counting down: %s" % l.text)
	_now += 65.0
	stash._process(1.0)
	check(l.text == "Scav kit in 1:00", "text follows the injected clock: %s" % l.text)
	check(fits(l), "label stays inside 640x360 (%d px wide at x=%d)" % [width(l.text), l.position.x])
	p.scav_ready_at = _now + 3600.0 * 99
	stash._process(1.0)
	check(fits(l), "longest countdown fits (%s)" % l.text)
	_now += 3600.0 * 99
	stash._process(1.0)
	check(l.text == "Scav kit ready", "ready once the deadline passes")
	p.loadout.auto_place(gun())
	stash.refresh_scav_label()
	check(l.text == "", "carrying a gun shows nothing")
	p.loadout.remove(p.loadout.items()[0])
	p.stash.auto_place(gun())
	stash.refresh_scav_label()
	check(l.text == "", "a stash gun (not broke, no kit would be issued) shows nothing")
	p.stash.remove(p.stash.items()[0])
	p.credits = Profile.cheapest_gun_price()
	stash.refresh_scav_label()
	check(l.text == "", "enough credits for a gun shows nothing")
	stash.queue_free()
	await process_frame


func test_hud_hint() -> void:
	_now = 1000.0
	var p := new_profile()
	check(p.begin_raid(1) and p.scav_kit_name != "", "a broke start issues a kit and records its name (%s)" % p.scav_kit_name)
	check(ScavUi.raid_start_text(p) == "Scav kit issued: " + p.scav_kit_name, "the notice names the kit")
	var main := await load_main()
	var hud: Node = main.get_node("HUD")
	hud._process(0.0)
	check(hud._scav_label.visible and hud._scav_label.text == "Scav kit issued: " + p.scav_kit_name, "HUD shows the kit notice at raid start")
	check(fits(hud._scav_label), "kit notice fits 640x360")
	hud._process(HintFeed.SHOW_TIME + HintFeed.FADE_TIME + 1.0)
	check(not hud._scav_label.visible, "the notice fades and does not return")
	hud._process(0.1)
	check(not hud._scav_label.visible, "one-shot")
	main.queue_free()
	await process_frame

	# Unarmed on cooldown: the kit was spent, the gun is gone.
	p = new_profile()
	p.scav_ready_at = _now + 754.0
	p.begin_raid(1)
	check(not p.free_kit_issued and ScavUi.raid_start_text(p) == "No gun. Scav kit in 12:34.", "unarmed on cooldown: %s" % ScavUi.raid_start_text(p))
	main = await load_main()
	hud = main.get_node("HUD")
	hud._process(0.0)
	check(hud._scav_label.visible and hud._scav_label.text == "No gun. Scav kit in 12:34.", "HUD shows the cooldown hint (%s)" % hud._scav_label.text)
	check(fits(hud._scav_label), "cooldown hint fits 640x360")
	hud._process(HintFeed.SHOW_TIME + HintFeed.FADE_TIME + 1.0)
	hud._process(0.1)
	check(not hud._scav_label.visible, "the cooldown hint shows once")
	main.queue_free()
	await process_frame

	p = new_profile()
	p.scav_ready_at = _now + 754.0
	p.loadout.auto_place(gun())
	p.begin_raid(1)
	check(ScavUi.raid_start_text(p) == "", "starting with a gun: no hint")
	p = new_profile()
	p.scav_ready_at = _now + 754.0
	p.credits = Profile.cheapest_gun_price()
	p.begin_raid(1)
	check(ScavUi.raid_start_text(p) == "", "not broke: no hint")


func load_main() -> Node:
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	for i in 5:
		await physics_frame
	return main


func rect_of(l: Label) -> Rect2:
	return Rect2(l.global_position, Vector2(maxf(width(l.text), 1.0), 10.0))


## The scav line, the scene hint and every other HUD label are visible together at raid start and none overlap.
func test_hud_layout_and_one_shot() -> void:
	_now = 1000.0
	var p := new_profile()
	p.scav_ready_at = _now + 300.0
	p.begin_raid(1)
	var main := await load_main()
	var hud: Node = main.get_node("HUD")
	hud._process(0.0)
	var hint: Label = main.get_node("HUD/Label")
	check(hint.visible and hud._scav_label.visible, "objective hint and scav line are both visible at raid start (%s | %s)" % [hint.text, hud._scav_label.text])
	var scav_r := rect_of(hud._scav_label)
	var hint_r := Rect2(hint.global_position, Vector2(maxf(width(hint.text), 1.0), 10.0))
	check(not scav_r.intersects(hint_r), "scav line %s does not overlap the objective hint %s" % [scav_r, hint_r])
	for other: Label in [hud._weight_label, hud._debug_label, hud._esc_hint, hud.sfx_toast]:
		var r := Rect2(other.global_position, Vector2(480.0, 10.0 if other != hud._debug_label else 30.0))
		check(not scav_r.intersects(r), "scav line does not overlap %s" % other.name)
	check(not scav_r.intersects(Rect2(6, 6, 200, 12)), "scav line is clear of the health bar")
	check(not scav_r.intersects(Rect2(0, 330, 640, 30)), "scav line is clear of the bottom bars")
	main.queue_free()
	await process_frame
	# A scene reload without a new begin_raid (Raid.restart) must not replay the line.
	main = await load_main()
	hud = main.get_node("HUD")
	hud._process(0.0)
	check(not hud._scav_label.visible, "a HUD built without a new begin_raid shows no scav line")
	main.queue_free()
	await process_frame


func test_full_loadout_and_live_refresh() -> void:
	_now = 1000.0
	var p := new_profile()
	var stash: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(stash)
	await process_frame
	var l: Label = stash._scav_label
	check(l.text == "Scav kit ready", "empty loadout: ready")
	var junk := ItemRegistry.get_def(&"scrap")
	var n := 0
	while true:
		var s := ItemStack.new(junk, 1)
		var big := ItemRegistry.get_def(&"alien_alloy")
		if not p.loadout.auto_place(ItemStack.new(big, 1)) and not p.loadout.auto_place(s):
			break
		n += 1
		if n > 500:
			break
	check(not p.can_issue_scav_kit(), "a full loadout cannot take a kit")
	stash.refresh_scav_label()
	check(l.text != "Scav kit ready" and l.text != "", "full loadout, cooldown clear: not 'ready' (%s)" % l.text)
	check(fits(l), "full-loadout text fits 640x360")
	check(not p.begin_raid(1) and p.loadout.items().size() > 0 and p.scav_ready_at == 0.0, "begin_raid agrees: nothing issued, no cooldown")
	for it in p.loadout.items():
		p.loadout.remove(it)
	stash.refresh_scav_label()
	check(l.text == "Scav kit ready", "room again: ready")
	p.loadout.auto_place(gun())
	check(l.text == "", "a gun dragged into the loadout clears the line at once, without waiting for the tick")
	p.loadout.remove(p.loadout.items()[0])
	check(l.text == "Scav kit ready", "dragged out again: back at once")
	check(p.can_issue_scav_kit() == p.begin_raid(1), "display rule and begin_raid agree")
	stash.queue_free()
	await process_frame
