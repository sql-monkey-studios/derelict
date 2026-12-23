extends SceneTree
## "Tutorial over" line on the guided raid's result screen (#692, H3 of #84).
## Shown once after the guided raid, not again after save/load, never for an old save; fits 640x360.
## Saves to a temp path, never the real user://profile.json.
## Run: godot --headless --path . -s tests/test_tutorial_over.gd. Exits 1 on any failed check.

const TMP := "user://test_tutorial_over_tmp.json"
const MAIN_SCENE := "res://scenes/main.tscn"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_fits_the_screen()
	test_old_save_loads_as_seen()
	await test_shown_once_after_the_guided_raid()
	await test_not_shown_for_an_old_save()
	_cleanup()
	_reset_statics()
	print("tutorial over tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func scene_is(path: String) -> void:
	var from_id := current_scene.get_instance_id() if current_scene else 0
	for i in 300:
		var s := current_scene
		if s != null and s.get_instance_id() != from_id and s.scene_file_path == path:
			break
		await process_frame
	await frames(3)


func _cleanup() -> void:
	for suffix in ["", ".tmp", ".bak"]:
		if FileAccess.file_exists(TMP + suffix):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP + suffix))


func _reset_statics() -> void:
	Boot.save_path_override = ""
	Profile.current = null
	ShipState.raid_from_space = false
	ShipState.raid_dock = &""
	ShipState.snapshot = {}


func _boot(save_text := "") -> void:
	_cleanup()
	_reset_statics()
	Boot.save_path_override = TMP
	if not save_text.is_empty():
		var f := FileAccess.open(TMP, FileAccess.WRITE)
		f.store_string(save_text)
		f.close()
	change_scene_to_file("res://scenes/boot.tscn")
	await scene_is(MAIN_SCENE)


func _end_guided_raid(main: Main) -> void:
	(main.get_node("Raid") as Raid).run.end(Raid.Outcome.EXTRACTED)
	await frames(3)


## Measured like tests/test_navmap.gd: the pixel font's real width, inside the 640 px screen.
func test_fits_the_screen() -> void:
	var s := RaidStats.new()
	s.finish(Raid.Outcome.EXTRACTED, 0, 1, 1)
	var ui := RaidSummary.new()
	root.add_child(ui)
	ui.setup(s)
	ui.add_tutorial_over_line()
	await process_frame
	await process_frame
	var l := ui.tutorial_over_label
	check(l != null and l.text.length() > 0, "the line exists")
	var col_w := ui.box.size.x
	check(col_w <= 640.0 - 2.0 * RaidSummary.MARGIN + 0.5, "the column stays inside the screen margins (%f)" % col_w)
	check(l.size.x <= col_w + 0.5, "the line is as wide as the column at most (%f)" % l.size.x)
	check(ui.box.get_rect().end.y < ui.continue_button.position.y,
			"the text ends above Continue (bottom %f, button %f)" % [ui.box.get_rect().end.y, ui.continue_button.position.y])
	ui.queue_free()


## A save file as written before #692: a real profile save with the new key removed.
func _old_save_text() -> String:
	_cleanup()
	var p := Profile.new()
	p.path = TMP
	p.save()
	var data = JSON.parse_string(FileAccess.get_file_as_string(TMP))
	data.erase("tutorial_over_seen")
	_cleanup()
	return JSON.stringify(data)


func test_old_save_loads_as_seen() -> void:
	var text := _old_save_text()
	var f := FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string(text)
	f.close()
	var p := Profile.load_profile(TMP)
	check(p.tutorial_over_seen and p.tutorial_done, "a save from before #692 loads past the tutorial with the line already seen")
	_cleanup()
	check(not Profile.load_profile(TMP).tutorial_over_seen, "a brand-new profile has the line pending")
	_cleanup()


func test_shown_once_after_the_guided_raid() -> void:
	await _boot()
	var main := current_scene as Main
	check(main != null and main.guided, "fixture: a fresh save boots into the guided raid")
	if main == null:
		return
	var raid := main.get_node("Raid") as Raid
	await _end_guided_raid(main)
	check(raid.summary != null, "the summary is up")
	check(raid.summary != null and raid.summary.tutorial_over_label != null, "the guided raid's summary has the tutorial-over line")
	check(Profile.get_current().tutorial_over_seen, "it is marked seen on the profile")
	# Reload from disk: the flag survived, so a second summary shows no line.
	var reloaded := Profile.load_profile(TMP)
	check(reloaded.tutorial_over_seen, "the flag is saved: still seen after save/load")
	paused = false
	# Replaying the tutorial runs the guided raid again, without the line.
	Profile.get_current().replay_tutorial()
	check(Profile.load_profile(TMP).tutorial_over_seen, "Replay tutorial does not bring the line back")




func test_not_shown_for_an_old_save() -> void:
	var text := _old_save_text()
	_cleanup()
	_reset_statics()
	Boot.save_path_override = TMP
	var w := FileAccess.open(TMP, FileAccess.WRITE)
	w.store_string(text)
	w.close()
	change_scene_to_file("res://scenes/boot.tscn")
	await scene_is(Boot.SPACE_SCENE) # an old save skips the guided raid entirely
	check(Profile.get_current().tutorial_done and Profile.get_current().tutorial_over_seen, "an old save is past the tutorial and has the line seen")
	change_scene_to_file(MAIN_SCENE) # a normal raid for that profile
	await scene_is(MAIN_SCENE)
	var main := current_scene as Main
	check(main != null and not main.guided, "fixture: a normal raid")
	if main == null:
		return
	(main.get_node("Raid") as Raid).run.end(Raid.Outcome.EXTRACTED)
	await frames(3)
	var raid := main.get_node("Raid") as Raid
	check(raid.summary != null and raid.summary.tutorial_over_label == null, "a normal raid's summary has no tutorial-over line")
	paused = false
