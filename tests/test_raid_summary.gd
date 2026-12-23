extends SceneTree
## Raid summary tests (#139). Run: godot --headless --path . -s tests/test_raid_summary.gd
## Exits 1 on any failed check.
## Seams: Raid.stats (RaidStats) for the numbers, RaidSummary for Continue. Saves to its own temp profile.

const TMP := "user://test_raid_summary_tmp.json"
const PLAYER_SCENE := preload("res://scenes/player.tscn")
const MOB_SCENE := preload("res://scenes/mob.tscn")
const CRAWLER_SCENE := preload("res://scenes/crawler.tscn")
const SCAV_SCENE := preload("res://scenes/scavenger.tscn")
const CAPTAIN_SCENE := preload("res://scenes/captain.tscn")
const STALKER_SCENE := preload("res://scenes/stalker.tscn")
const BRUTE_SCENE := preload("res://scenes/brute.tscn")
const SPITTER_SCENE := preload("res://scenes/spitter.tscn")

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	await process_frame
	test_mob_labels()
	test_kill_counting_by_type()
	test_extract_values()
	test_level_up_line()
	test_death_by_scavenger_projectile()
	await test_projectile_carries_shooter()
	await test_death_by_crawler_lunge()
	test_death_by_captain_and_grenade_and_debug()
	test_kia_lost_value()
	test_mia()
	test_damage_taken()
	test_quit_mid_raid()
	await test_continue_button_reaches_stash()
	await test_continue_keys()
	await test_continue_pad()
	test_continue_hint_follows_the_device()
	await test_overflow_with_many_items()
	test_mia_time_is_exact()
	test_mia_lost_value()
	test_exit_line_in_the_extract_summary()
	test_event_line_in_the_summary()
	await test_real_gunner_shot_kills_as_gunner()
	await test_shot_from_a_freed_gunner_still_kills()
	await test_real_grenade_kills_as_grenade()
	await test_boot_quit_mid_raid_summary()
	await test_boot_headless_skips_the_summary()
	_cleanup()
	print("raid summary tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _cleanup() -> void:
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))


func stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


func make_world() -> Dictionary:
	Profile.current = Profile.new() # fresh, saves to TMP
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player"
	player.inventory = Inventory.new()
	player.armor = ArmorSet.new()
	var raid := Raid.new()
	raid.name = "Raid"
	raid.level_path = NodePath("../Level")
	raid.player_path = NodePath("../Player")
	root_node.add_child(level)
	root_node.add_child(player)
	root_node.add_child(raid)
	root.add_child(root_node)
	return {"root": root_node, "level": level, "player": player, "raid": raid}


func teardown(w: Dictionary) -> void:
	paused = false
	w.root.queue_free()


func spawn(w: Dictionary, scene: PackedScene) -> Mob:
	var m: Mob = scene.instantiate()
	w.root.add_child(m)
	m.global_position = Vector2(400, 100)
	return m


func kill(w: Dictionary, scene: PackedScene) -> void:
	spawn(w, scene).take_damage(1000.0)


func extract(w: Dictionary) -> void:
	var zone: ExtractZone = null
	for z in w.raid.zones:
		if z.zone_name == "GROUND EAST":
			zone = z
	zone.body_entered.emit(w.player)
	for i in 20:
		w.raid._physics_process(0.5)


func test_mob_labels() -> void:
	var w := make_world()
	check(RaidStats.mob_label(spawn(w, MOB_SCENE)) == "Gunner", "a plain mob is a Gunner")
	check(RaidStats.mob_label(spawn(w, CRAWLER_SCENE)) == "Crawler", "a crawler is a Crawler")
	check(RaidStats.mob_label(spawn(w, SCAV_SCENE)) == "Scavenger", "a scavenger is a Scavenger")
	check(RaidStats.mob_label(spawn(w, CAPTAIN_SCENE)) == "Captain (boss)", "the captain is the boss")
	check(RaidStats.mob_label(spawn(w, STALKER_SCENE)) == "Stalker", "the stalker is a Stalker (it can only be the killer)")
	check(RaidStats.mob_label(spawn(w, BRUTE_SCENE)) == "Brute", "a brute is a Brute")
	check(RaidStats.mob_label(spawn(w, SPITTER_SCENE)) == "Spitter", "a spitter is a Spitter")
	var g := Grenade.new()
	check(RaidStats.mob_label(g) == "Grenade", "a grenade is a Grenade")
	g.free()
	check(RaidStats.mob_label(null) == "Unknown", "no source is Unknown")
	var n := Node.new()
	check(RaidStats.mob_label(n) == "Unknown", "any other node is Unknown")
	n.free()
	teardown(w)


func test_kill_counting_by_type() -> void:
	var w := make_world()
	kill(w, MOB_SCENE)
	kill(w, CRAWLER_SCENE)
	kill(w, SCAV_SCENE)
	kill(w, MOB_SCENE)
	var s: RaidStats = w.raid.stats
	check(s.kills_by_type == {"Gunner": 2, "Crawler": 1, "Scavenger": 1}, "kills are counted per type (got %s)" % str(s.kills_by_type))
	check(s.total_kills() == 4, "the total is 4")
	teardown(w)


func test_extract_values() -> void:
	var w := make_world()
	var inv: Inventory = w.player.inventory
	inv.auto_place(stack(&"pistol"))
	inv.auto_place(stack(&"ammo", 24))
	var expect := 0
	for it in inv.items():
		expect += Profile.sell_price(it)
	kill(w, CRAWLER_SCENE)
	extract(w)
	var s: RaidStats = w.raid.stats
	check(s.outcome == Raid.Outcome.EXTRACTED, "outcome is EXTRACTED")
	check(s.title() == "EXTRACTED", "title is EXTRACTED")
	check(s.elapsed >= 8.0, "raid time covers the 8 s extract (got %f)" % s.elapsed)
	check(s.item_value == expect and expect > 0, "items brought out total the trader value (got %d, want %d)" % [s.item_value, expect])
	check(s.item_lines.size() == 2, "one line per item stack")
	check(s.xp_gained == w.raid.xp_earned and s.xp_gained > 0, "xp gained is recorded (got %d)" % s.xp_gained)
	check(s.killer == "", "an extract has no killer")
	var text := "\n".join(s.lines())
	check(text.contains("Crawler") and text.contains("%d cr" % expect) and text.contains("+%d XP" % s.xp_gained), "the text shows kills, value and XP")
	teardown(w)


func test_level_up_line() -> void:
	var w := make_world()
	Profile.current.xp = 80
	extract(w)
	var s: RaidStats = w.raid.stats
	check(s.levels_gained == 1 and s.level_after == 2, "level-up recorded")
	check("\n".join(s.lines()).contains("Level up! Now Lvl 2"), "the text shows the level up")
	teardown(w)
	var w2 := make_world()
	extract(w2)
	check(not "\n".join(w2.raid.stats.lines()).contains("Level up"), "no level-up line without one")
	teardown(w2)


func test_death_by_scavenger_projectile() -> void:
	var w := make_world()
	var scav := spawn(w, SCAV_SCENE)
	w.player.take_damage(1000.0, Vector2.RIGHT, Vector2.ZERO, scav) # what a projectile passes: its shooter
	var s: RaidStats = w.raid.stats
	check(w.raid.outcome == Raid.Outcome.KIA and s.killer == "Scavenger", "killed by a Scavenger (got '%s')" % s.killer)
	check(s.title() == "KILLED IN ACTION" and s.cause_line() == "Killed by: Scavenger", "KIA title and cause")
	teardown(w)


func test_projectile_carries_shooter() -> void:
	var w := make_world()
	var scav := spawn(w, SCAV_SCENE)
	w.player.global_position = Vector2(300, 100)
	var b := Projectile.new()
	b.hit_mask = Layers.PLAYER
	b.shooter = scav
	b.setup(Vector2(250, 90), Vector2(260, 90), Vector2.RIGHT * 600.0, 1000.0, [])
	w.root.add_child(b)
	b.global_position = Vector2(260, 90)
	for i in 6:
		await physics_frame
	check(w.raid.outcome == Raid.Outcome.KIA and w.raid.stats.killer == "Scavenger", "a real Projectile reports its shooter (got '%s')" % w.raid.stats.killer)
	teardown(w)


func test_death_by_crawler_lunge() -> void:
	var w := make_world()
	w.player.global_position = w.level.player_spawn
	var c := spawn(w, CRAWLER_SCENE) as Crawler
	c.global_position = w.level.player_spawn + Vector2(24, 0)
	c.target = w.player
	c.lunge_damage = 1000.0
	for i in 300:
		if w.raid.is_over():
			break
		await physics_frame
	check(w.raid.outcome == Raid.Outcome.KIA and w.raid.stats.killer == "Crawler", "a crawler lunge kills as Crawler (got '%s')" % w.raid.stats.killer)
	teardown(w)


func test_death_by_captain_and_grenade_and_debug() -> void:
	var w := make_world()
	w.player.take_damage(1000.0, Vector2.ZERO, Vector2.ZERO, spawn(w, CAPTAIN_SCENE))
	check(w.raid.stats.killer == "Captain (boss)", "the boss is credited")
	teardown(w)
	var w2 := make_world()
	var g := Grenade.new()
	w2.root.add_child(g)
	w2.player.take_damage(1000.0, Vector2.ZERO, Vector2.ZERO, g)
	check(w2.raid.stats.killer == "Grenade", "a grenade is credited")
	teardown(w2)
	var w3 := make_world()
	w3.player.take_damage(1000.0)
	check(w3.raid.stats.killer == "Unknown", "no source reads Unknown")
	teardown(w3)


func test_kia_lost_value() -> void:
	var w := make_world()
	w.player.inventory.auto_place(stack(&"rifle"))
	w.player.inventory.auto_place(stack(&"ammo", 10))
	var expect := 0
	for it in w.player.inventory.items():
		expect += Profile.sell_price(it)
	for d: ItemDef in ItemRegistry.all():
		if d.armor_slot != &"" and w.player.armor.pieces().is_empty():
			w.player.armor.wear(ItemStack.new(d))
	var worn: Array[ItemStack] = w.player.armor.pieces()
	check(worn.size() == 1, "an armor piece is worn")
	w.player.take_damage(1000.0) # the armor soaks some of it and wears, so it is valued as it ended up
	for p in worn:
		expect += Profile.sell_price(p)
	var s: RaidStats = w.raid.stats
	check(s.item_value == expect and expect > 0, "lost value is bag plus worn armor, read before the body strips it (got %d, want %d)" % [s.item_value, expect])
	check("\n".join(s.lines()).contains("lost"), "the text says items were lost")
	teardown(w)


func test_mia() -> void:
	var w := make_world()
	w.raid.time_left = 0.0
	w.raid._physics_process(0.1)
	var s: RaidStats = w.raid.stats
	check(s.outcome == Raid.Outcome.MIA and s.title() == "MISSING IN ACTION", "MIA title")
	check(s.cause_line() == "Cause: the raid timer", "MIA cause is the raid timer (got '%s')" % s.cause_line())
	teardown(w)


func test_damage_taken() -> void:
	var w := make_world()
	w.player.take_damage(10.0)
	w.player.take_damage(5.0)
	check(is_equal_approx(w.raid.stats.damage_taken, 15.0), "damage taken sums hits (got %f)" % w.raid.stats.damage_taken)
	teardown(w)


func test_quit_mid_raid() -> void:
	var p := Profile.new()
	p.loadout.auto_place(stack(&"pistol"))
	p.loadout.auto_place(stack(&"ammo", 24))
	var expect := 0
	for it in p.loadout.items():
		expect += Profile.sell_price(it)
	p.mark_raid_started()
	check(p.resolve_abandoned_raid(), "an abandoned raid resolves")
	check(p.loadout.items().is_empty(), "the loadout is wiped")
	var s := RaidStats.for_abandoned(p.abandoned_loss)
	check(s.title() == "KILLED IN ACTION", "shown as KIA")
	check(s.item_value == expect and expect > 0, "the lost value was read before the wipe (got %d)" % s.item_value)
	check(s.cause_line() == "You quit mid-raid (counts as death, #40)", "cause reads as a quit")
	var text := "\n".join(s.lines())
	check(text.contains("Raid time: unknown") and text.contains("Kills: unknown"), "time and kills are unknown")
	var p2 := Profile.new()
	check(not p2.resolve_abandoned_raid() and p2.abandoned_loss.is_empty(), "no raid in progress gives no summary")


func test_continue_button_reaches_stash() -> void:
	var s := RaidStats.new()
	var ui := RaidSummary.new()
	root.add_child(ui)
	ui.setup(s)
	var got := [0]
	ui.continued.connect(func() -> void: got[0] += 1)
	check(ui.process_mode == Node.PROCESS_MODE_ALWAYS, "the summary works while paused")
	ui.continue_button.pressed.emit()
	check(got[0] == 1, "the Continue button continues")
	ui.queue_free()
	# Through the Raid: Continue changes to the stash screen.
	var w := make_world()
	extract(w)
	check(paused, "the tree is paused on the summary")
	w.raid.summary.continue_button.pressed.emit()
	for i in 3:
		await process_frame
	check(current_scene != null and current_scene.scene_file_path == "res://scenes/stash_screen.tscn", "Continue reaches the stash screen")
	check(not paused, "and unpauses")
	current_scene.queue_free()
	current_scene = null
	teardown(w)


func key(code: Key) -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code # actions (restart = R) match on the physical key
	e.pressed = true
	return e


func test_continue_keys() -> void:
	for code: Key in [KEY_ENTER, KEY_SPACE, KEY_ESCAPE]:
		var ui := RaidSummary.new()
		root.add_child(ui)
		ui.setup(RaidStats.new())
		var got := [0]
		ui.continued.connect(func() -> void: got[0] += 1)
		ui._unhandled_input(key(code))
		check(got[0] == 1, "key %s continues" % OS.get_keycode_string(code))
		ui._unhandled_input(key(code))
		check(got[0] == 1, "continues only once")
		ui.queue_free()
	var ui2 := RaidSummary.new()
	root.add_child(ui2)
	ui2.setup(RaidStats.new())
	var other := [0]
	ui2.continued.connect(func() -> void: other[0] += 1)
	ui2._unhandled_input(key(KEY_A))
	check(other[0] == 0, "other keys do nothing")
	ui2.queue_free()
	# Plain R (the restart action) continues, through the summary alone.
	var ui3 := RaidSummary.new()
	root.add_child(ui3)
	ui3.setup(RaidStats.new())
	var rgot := [0]
	ui3.continued.connect(func() -> void: rgot[0] += 1)
	ui3._unhandled_input(key(KEY_R))
	check(rgot[0] == 1, "plain R continues from the summary")
	ui3.queue_free()
	var ui4 := RaidSummary.new()
	root.add_child(ui4)
	ui4.setup(RaidStats.new())
	var sgot := [0]
	ui4.continued.connect(func() -> void: sgot[0] += 1)
	var shift_r := key(KEY_R)
	shift_r.shift_pressed = true
	ui4._unhandled_input(shift_r)
	check(sgot[0] == 0, "Shift+R (the debug restart) is not a continue")
	ui4.queue_free()
	# Through the Raid: R reaches the stash.
	var w := make_world()
	extract(w)
	w.raid.summary._unhandled_input(key(KEY_R))
	for i in 3:
		await process_frame
	check(current_scene != null and current_scene.scene_file_path == "res://scenes/stash_screen.tscn", "R reaches the stash")
	current_scene.queue_free()
	current_scene = null
	teardown(w)


## Many item types must not push the XP lines or Continue off the screen (review fix).
func test_overflow_with_many_items() -> void:
	var stacks: Array[ItemStack] = []
	for d: ItemDef in ItemRegistry.all():
		stacks.append(ItemStack.new(d, 2 if d.stackable else 1))
		stacks.append(ItemStack.new(d, 1)) # a second stack of the same type
	var s := RaidStats.new()
	s.elapsed = 600.0
	s.kills_by_type = {"Gunner": 2, "Crawler": 3, "Scavenger": 1, "Captain (boss)": 1}
	s.record_items(stacks)
	s.record_exit("GROUND EAST", "smuggler", 605.0) # the longest exit line
	s.event_line = "Event: Infestation surge"
	s.finish(Raid.Outcome.EXTRACTED, 120, 1, 3)
	var ui := RaidSummary.new()
	root.add_child(ui)
	ui.setup(s)
	await process_frame
	await process_frame
	var bottom := ui.box.get_rect().end.y
	check(ItemRegistry.all().size() > 9, "fixture: more item types than fit (%d)" % ItemRegistry.all().size())
	check(bottom < ui.continue_button.position.y, "the text ends above Continue (bottom %f, button %f)" % [bottom, ui.continue_button.position.y])
	var text := "\n".join(s.lines())
	check(text.contains("+120 XP") and text.contains("Level up! Now Lvl 3"), "the XP and level-up lines are still there")
	ui.queue_free()


func test_mia_time_is_exact() -> void:
	var w := make_world()
	w.raid.time_left = 0.0
	w.raid._physics_process(1.0 / 60.0)
	var s: RaidStats = w.raid.stats
	var full := RaidStats.format_time(w.raid.raid_duration)
	check(s.time_text() == full, "MIA shows the full duration exactly (want %s, got %s)" % [full, s.time_text()])
	teardown(w)


func test_real_gunner_shot_kills_as_gunner() -> void:
	var w := make_world()
	w.player.global_position = w.level.player_spawn
	var m := spawn(w, MOB_SCENE)
	m.global_position = w.level.player_spawn + Vector2(60, 0)
	m.target = w.player
	m.spread_deg = 0.0
	m.bullet_damage = 1000.0
	m._shoot()
	for i in 60:
		if w.raid.is_over():
			break
		await physics_frame
	check(w.raid.outcome == Raid.Outcome.KIA and w.raid.stats.killer == "Gunner", "a real gunner's bullet kills as Gunner (got '%s')" % w.raid.stats.killer)
	teardown(w)


## A bullet still in flight after its gunner is freed still lands (review fix: no freed source passed on).
func test_shot_from_a_freed_gunner_still_kills() -> void:
	var w := make_world()
	w.player.global_position = w.level.player_spawn
	var m := spawn(w, MOB_SCENE)
	m.global_position = w.level.player_spawn + Vector2(60, 0)
	m.target = w.player
	m.spread_deg = 0.0
	m.bullet_damage = 1000.0
	m._shoot()
	m.free()
	for i in 60:
		if w.raid.is_over():
			break
		await physics_frame
	check(w.raid.outcome == Raid.Outcome.KIA, "a bullet whose gunner was freed mid-flight still kills (killer '%s')" % w.raid.stats.killer)
	teardown(w)


func test_real_grenade_kills_as_grenade() -> void:
	var w := make_world()
	w.player.global_position = w.level.player_spawn
	w.player.hp = 1.0
	var g := Grenade.new()
	w.root.add_child(g)
	g.global_position = w.level.player_spawn + Vector2(0, -10)
	g.step(Grenade.FUSE + 0.1)
	for i in 3:
		await physics_frame
	check(w.raid.outcome == Raid.Outcome.KIA and w.raid.stats.killer == "Grenade", "a real grenade past its fuse kills as Grenade (got '%s')" % w.raid.stats.killer)
	teardown(w)


## Boot's whole path: a profile left mid-raid shows the KIA summary, and Continue routes on as boot would (space map, #157).
func test_boot_quit_mid_raid_summary() -> void:
	Boot.show_summary_headless = true # the headless test run would otherwise skip it
	var p := Profile.new()
	p.loadout.auto_place(stack(&"pistol"))
	p.mark_raid_started() # saves to TMP with raid_in_progress
	Profile.current = null
	Boot.save_path_override = TMP
	var boot := Boot.new()
	root.add_child(boot)
	var summary: RaidSummary = null
	for c in boot.get_children():
		if c is RaidSummary:
			summary = c
	check(summary != null, "boot shows the abandoned-raid summary")
	if summary != null:
		summary.continue_button.pressed.emit()
		for i in 3:
			await process_frame
		check(current_scene != null and current_scene.scene_file_path == Boot.SPACE_SCENE, "Continue routes on from the boot summary (space map)")
		current_scene.queue_free()
		current_scene = null
	Boot.save_path_override = ""
	Boot.show_summary_headless = false
	boot.queue_free()


## Headless runs skip the abandoned-raid summary (they never wait on UI) but still resolve the raid and route on.
func test_boot_headless_skips_the_summary() -> void:
	var p := Profile.new()
	p.loadout.auto_place(stack(&"pistol"))
	p.mark_raid_started()
	Profile.current = null
	Boot.save_path_override = TMP
	var boot := Boot.new()
	root.add_child(boot)
	var shown := false
	for c in boot.get_children():
		shown = shown or c is RaidSummary
	check(not shown, "headless boot shows no summary")
	check(Profile.get_current().loadout.items().is_empty() and not Profile.get_current().raid_in_progress, "but the abandoned raid is still resolved")
	for i in 3:
		await process_frame
	check(current_scene != null and current_scene.scene_file_path == Boot.SPACE_SCENE, "and boot routes on (space map)")
	current_scene.queue_free()
	current_scene = null
	Boot.save_path_override = ""
	boot.queue_free()


func test_exit_line_in_the_extract_summary() -> void:
	var s := RaidStats.new()
	s.finish(Raid.Outcome.EXTRACTED, 50, 0, 1)
	check(s.exit_line() == "", "no exit recorded, no exit line")
	s.record_exit("GROUND EAST", "smuggler", 605.0)
	check(s.exit_line() == "Exited via GROUND EAST, the smuggler (paid 250 cr), with 10:05 left. You keep everything.", "the exit line (got '%s')" % s.exit_line())
	check("\n".join(s.lines()).contains(s.exit_line()), "the extract summary shows it")


func test_event_line_in_the_summary() -> void:
	var s := RaidStats.new()
	s.finish(Raid.Outcome.KIA, 0, 0, 1)
	check(not "\n".join(s.lines()).contains("Event:"), "no event, no event line")
	s.event_line = "Event: Hull breach"
	check(s.lines().has("Event: Hull breach"), "the raid event (#107) is on the summary")


func test_mia_lost_value() -> void:
	var w := make_world()
	w.player.inventory.auto_place(stack(&"rifle"))
	w.player.inventory.auto_place(stack(&"ammo", 10))
	var expect := 0
	for it in w.player.inventory.items():
		expect += Profile.sell_price(it)
	w.raid.time_left = 0.0
	w.raid._physics_process(0.1)
	var s: RaidStats = w.raid.stats
	check(s.item_value == expect and expect > 0, "MIA lost value is the bag (got %d, want %d)" % [s.item_value, expect])
	check("\n".join(s.lines()).contains("Items lost: %d cr" % expect), "the MIA text says what was lost")
	teardown(w)


func pad_button(b: JoyButton, pressed := true) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.button_index = b
	e.pressed = pressed
	return e


## #344: Start, A and B on a pad continue the result screen, once.
func test_continue_pad() -> void:
	for b: JoyButton in [JOY_BUTTON_START, JOY_BUTTON_A, JOY_BUTTON_B]:
		var ui := RaidSummary.new()
		root.add_child(ui)
		ui.setup(RaidStats.new())
		var got := [0]
		ui.continued.connect(func() -> void: got[0] += 1)
		var bname := InputGlyphs.event_name(pad_button(b))
		ui._unhandled_input(pad_button(b, false))
		check(got[0] == 0, "pad %s released does nothing" % bname)
		ui._unhandled_input(pad_button(b))
		check(got[0] == 1, "pad %s continues" % bname)
		ui._unhandled_input(pad_button(b))
		check(got[0] == 1, "pad %s continues only once" % bname)
		ui.queue_free()
	var other := RaidSummary.new()
	root.add_child(other)
	other.setup(RaidStats.new())
	var n := [0]
	other.continued.connect(func() -> void: n[0] += 1)
	other._unhandled_input(pad_button(JOY_BUTTON_X))
	check(n[0] == 0, "other pad buttons do nothing")
	other.queue_free()
	# Through the Raid: pad Start reaches the stash, as R does.
	var w := make_world()
	extract(w)
	w.raid.summary._unhandled_input(pad_button(JOY_BUTTON_START))
	for i in 3:
		await process_frame
	check(current_scene != null and current_scene.scene_file_path == "res://scenes/stash_screen.tscn", "pad Start reaches the stash")
	current_scene.queue_free()
	current_scene = null


## #344: the hint under Continue follows the active device without reopening, and fits its label and the screen.
func test_continue_hint_follows_the_device() -> void:
	var pad_ev := pad_button(JOY_BUTTON_A)
	var key_ev := key(KEY_E)
	# Opened with the pad already active (a pad player's raid ends).
	InputDevice.note(pad_ev)
	var ui := RaidSummary.new()
	root.add_child(ui)
	ui.setup(RaidStats.new())
	check(ui.hint.text == "A / B / Menu", "pad hint when opened on the pad (got '%s')" % ui.hint.text)
	hint_fits(ui.hint, "pad")
	InputDevice.note(key_ev)
	check(ui.hint.text == "Enter / Space / Esc / R", "the hint re-words for keys (got '%s')" % ui.hint.text)
	hint_fits(ui.hint, "kbm")
	InputDevice.note(pad_ev)
	check(ui.hint.text == "A / B / Menu", "the hint flips back to the pad (got '%s')" % ui.hint.text)
	InputDevice.note(key_ev) # leave keyboard/mouse active for later tests
	ui.queue_free()


## The hint's text fits inside its label's width and the label's line stays inside the 640x360 viewport.
func hint_fits(hint: Label, what: String) -> void:
	var font := ThemeDB.fallback_font
	var size := font.get_string_size(hint.text, HORIZONTAL_ALIGNMENT_LEFT, -1, RaidSummary.FONT)
	var width := hint.custom_minimum_size.x
	check(size.x <= width, "the %s hint fits its %d px label (%.1f)" % [what, width, size.x])
	check(hint.position.x >= 0.0 and hint.position.x + width <= 640.0, "the %s hint label is inside 640 px" % what)
	check(hint.position.y + font.get_height(RaidSummary.FONT) <= 360.0, "the %s hint line is inside 360 px" % what)
