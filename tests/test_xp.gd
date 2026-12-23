extends SceneTree
## Headless XP and level tests (#53). Run: godot --headless --path . -s tests/test_xp.gd
## Saves to its own temp path, never the real profile. Exits 1 on any failed check.

const TMP := "user://test_xp_tmp.json"
const PLAYER_SCENE := preload("res://scenes/player.tscn")
const MOB_SCENE := preload("res://scenes/mob.tscn")
const CRAWLER_SCENE := preload("res://scenes/crawler.tscn")

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	await process_frame
	test_thresholds()
	test_award_multi_level()
	test_level_cap()
	test_negative_award_ignored()
	test_extract_xp_formula()
	test_gunner_kill_xp()
	test_crawler_kill_xp()
	test_extract_xp_in_raid()
	test_empty_bag_extract_xp()
	test_death_gives_kill_xp_only()
	test_mia_gives_kill_xp_only()
	test_level_up_banner_data()
	test_unlock_levels()
	test_buy_refused_when_locked()
	test_buy_allowed_when_unlocked()
	test_round_trip()
	test_v1_and_old_v2_migration()
	test_old_save_xp_migration()
	test_stash_screen_shows_level_and_locks()
	_cleanup()
	print("xp tests: %d checks, %d failed" % [_checks, _failures])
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


func write_json(data: Dictionary) -> void:
	var f := FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string(JSON.stringify(data))
	f.close()


func make_world() -> Dictionary:
	Profile.current = Profile.new() # fresh, saves to TMP
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player"
	player.inventory = Inventory.new()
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


func kill(w: Dictionary, scene: PackedScene) -> void:
	var m: Mob = scene.instantiate()
	w.root.add_child(m)
	m.global_position = Vector2(400, 100)
	m.take_damage(1000.0)


func extract(w: Dictionary) -> void:
	var zone: ExtractZone = null
	for z in w.raid.zones:
		if z.zone_name == "GROUND EAST":
			zone = z
	zone.body_entered.emit(w.player)
	for i in 20:
		w.raid._physics_process(0.5)


# --- levels ---------------------------------------------------------------------

func test_thresholds() -> void:
	var p := Profile.new()
	check(p.xp == 0 and p.level() == 1, "a new profile is level 1 with 0 XP")
	# Worked example: level N needs 100*N to reach N+1, so 100 -> L2, 300 -> L3, 600 -> L4, 1000 -> L5.
	check(Profile.level_for_xp(99) == 1 and Profile.level_for_xp(100) == 2, "100 XP reaches level 2")
	check(Profile.level_for_xp(299) == 2 and Profile.level_for_xp(300) == 3, "300 XP reaches level 3")
	check(Profile.level_for_xp(599) == 3 and Profile.level_for_xp(600) == 4, "600 XP reaches level 4")
	check(Profile.level_for_xp(1000) == 5, "1000 XP reaches level 5")
	check(Profile.xp_for_level(10) == 4500, "level 10 needs 4500 XP in total")
	p.xp = 150
	check(p.level_progress() == Vector2i(50, 200), "150 XP is 50/200 into level 2")


func test_award_multi_level() -> void:
	var p := Profile.new()
	var gained := p.award_xp(650)
	check(gained == 3 and p.level() == 4 and p.xp == 650, "650 XP in one award gains 3 levels (1 -> 4)")
	check(p.level_progress() == Vector2i(50, 400), "50/400 into level 4")


func test_level_cap() -> void:
	# The closed-form level matches the definition (largest L with xp_for_level(L) <= xp) at every boundary we care about.
	var closed_form_ok := true
	for lvl in range(1, 600):
		var need := Profile.xp_for_level(lvl)
		if Profile.level_for_xp(need) != lvl or (lvl > 1 and Profile.level_for_xp(need - 1) != lvl - 1):
			closed_form_ok = false
	check(closed_form_ok, "level_for_xp is exact on every threshold for levels 1-599")
	check(Profile.level_for_xp(0) == 1 and Profile.level_for_xp(-50) == 1, "zero or negative xp is level 1")
	check(Profile.level_for_xp(Profile.MAX_XP) == 9999 and Profile.level_for_xp(Profile.MAX_XP - 1) == 9998, "the sanity bound is exactly level 9999")
	var hr := Profile.new()
	hr.xp = Profile.xp_for_level(3)
	check(hr.has_reward_level(3) and not hr.has_reward_level(4), "has_reward_level compares the reward level")
	var p := Profile.new()
	p.award_xp(1_000_000)
	check(p.level() > 10 and p.xp == 1_000_000, "no cap: a million XP is far past level 10 (#158)")
	var q := Profile.new()
	q.award_xp(Profile.xp_for_level(25))
	check(q.level() == 25, "enough XP for level 25 gives level 25")
	check(q.award_xp(2500) == 1 and q.level() == 26, "XP keeps counting past 25")
	check(q.level_progress().y == 2600, "level 26 needs 2600 XP to reach 27")
	check(Profile.xp_for_level(10) == 4500 and Profile.level_for_xp(4499) == 9 and Profile.level_for_xp(4500) == 10, "levels 1-10 are unchanged")
	# Rewards stop rising at level 20: the reward level is the real level held at 20.
	var r := Profile.new()
	r.xp = Profile.xp_for_level(19)
	check(r.reward_level() == 19, "reward level follows the level up to 19")
	r.xp = Profile.xp_for_level(20)
	check(r.reward_level() == 20, "reward level reaches 20 at level 20")
	r.xp = Profile.xp_for_level(25)
	check(r.level() == 25 and r.reward_level() == 20, "past level 20 the reward level stays 20")
	check(r.is_unlocked(&"rifle"), "trader stock stays unlocked past level 20")
	# An old save clamped at the former cap keeps its XP and level.
	Profile.save_path = TMP
	var old := Profile.new()
	old.xp = 4500
	old.save()
	var back := Profile.load_profile()
	check(back.xp == 4500 and back.level() == 10, "a save at the old cap loads with the same XP and level")


func test_negative_award_ignored() -> void:
	var p := Profile.new()
	p.award_xp(120)
	p.award_xp(-500)
	check(p.xp == 120, "a negative award never takes XP away")


# --- sources --------------------------------------------------------------------

func test_extract_xp_formula() -> void:
	var inv := Inventory.new()
	check(Profile.extract_xp(inv) == 50, "an empty bag extracts for 50 XP")
	inv.auto_place(stack(&"rifle")) # 700
	inv.auto_place(stack(&"bandage", 1)) # 40
	check(Profile.bag_value(inv) == 740, "bag value sums value x count (740)")
	check(Profile.extract_xp(inv) == 50 + 74, "50 + 10% of 740 = 124")
	var odd := Inventory.new()
	odd.auto_place(stack(&"bandage")) # 40 -> 4
	odd.auto_place(stack(&"ammo", 7)) # 7 -> total 47 -> 4
	check(Profile.extract_xp(odd) == 54, "10% rounds down (47 -> 4)")


func test_gunner_kill_xp() -> void:
	var w := make_world()
	kill(w, MOB_SCENE)
	check(w.raid.kill_xp == 25 and w.raid.kills == 1, "a gunner kill is 25 XP")
	teardown(w)


func test_crawler_kill_xp() -> void:
	var w := make_world()
	kill(w, CRAWLER_SCENE)
	check(w.raid.kill_xp == 10 and w.raid.kills == 1, "a crawler kill is 10 XP")
	kill(w, MOB_SCENE)
	check(w.raid.kill_xp == 35, "kills add up (10 + 25)")
	teardown(w)


func test_extract_xp_in_raid() -> void:
	var w := make_world()
	w.player.inventory.auto_place(stack(&"rifle")) # 700 -> +70
	kill(w, MOB_SCENE)
	extract(w)
	check(w.raid.outcome == Raid.Outcome.EXTRACTED, "raid extracted")
	check(w.raid.xp_earned == 25 + 50 + 70, "extract = kill 25 + 50 + 10%% of 700 = 145 (got %d)" % w.raid.xp_earned)
	teardown(w)


func test_empty_bag_extract_xp() -> void:
	var w := make_world()
	extract(w)
	check(w.raid.xp_earned == 50, "extracting with nothing earns 50 XP")
	teardown(w)


func test_death_gives_kill_xp_only() -> void:
	var w := make_world()
	w.player.inventory.auto_place(stack(&"rifle"))
	kill(w, MOB_SCENE)
	kill(w, CRAWLER_SCENE)
	w.player.take_damage(w.player.max_hp + 50.0)
	check(w.raid.outcome == Raid.Outcome.KIA, "player died")
	check(w.raid.xp_earned == 35, "death gives the 35 kill XP and no extract XP (got %d)" % w.raid.xp_earned)
	teardown(w)


func test_mia_gives_kill_xp_only() -> void:
	var w := make_world()
	kill(w, MOB_SCENE)
	w.raid.time_left = 0.0
	w.raid._physics_process(0.1)
	check(w.raid.outcome == Raid.Outcome.MIA, "timed out")
	check(w.raid.xp_earned == 25, "MIA gives kill XP only")
	teardown(w)


func test_level_up_banner_data() -> void:
	var w := make_world()
	Profile.current.xp = 80 # 20 short of level 2
	extract(w)
	check(w.raid.levels_gained == 1 and w.raid.level_after == 2, "50 XP on 80 XP is a level up to 2")
	check(w.raid.stats.lines().has("Level up! Now Lvl 2") and w.raid.stats.xp_line().contains("+50 XP"), "the summary shows XP and the level up")
	check(Profile.current.xp == 80, "the Raid only decides; the profile is not changed until Main banks it")
	teardown(w)
	var w2 := make_world()
	extract(w2)
	check(w2.raid.levels_gained == 0 and w2.raid.stats.level_up_line() == "", "no level-up line without one")
	teardown(w2)


# --- trader unlocks ---------------------------------------------------------------

func test_unlock_levels() -> void:
	var want := {&"pistol": 1, &"ammo": 1, &"bandage": 1, &"battery": 1, &"smg": 2, &"frag": 2, &"medkit": 3, &"rifle": 4,
		&"ext_mag": 5, &"scope": 6, &"suppressor": 7} # weapon attachments (#380)
	for id in want:
		check(Profile.unlock_level(id) == want[id], "%s unlocks at level %d" % [id, want[id]])
	for id in Profile.TRADER_STOCK:
		check(want.has(id), "every stock item has an unlock level (%s)" % id)


func test_buy_refused_when_locked() -> void:
	var p := Profile.new()
	p.credits = 5000
	check(not p.buy(&"smg") and not p.buy(&"frag"), "level 1 cannot buy SMG or frag")
	p.xp = 100
	check(not p.buy(&"medkit"), "level 2 cannot buy a medkit")
	p.xp = 300
	check(not p.buy(&"rifle"), "level 3 cannot buy a rifle")
	check(p.credits == 5000 and p.stash.items().is_empty(), "refused buys change nothing")


func test_buy_allowed_when_unlocked() -> void:
	var p := Profile.new()
	p.credits = 5000
	check(p.buy(&"pistol"), "level 1 buys a pistol")
	p.xp = 100
	check(p.buy(&"smg"), "level 2 buys an SMG")
	p.xp = 300
	check(p.buy(&"medkit"), "level 3 buys a medkit")
	p.xp = 600
	check(p.buy(&"rifle"), "level 4 buys a rifle")


# --- persistence ------------------------------------------------------------------

func test_round_trip() -> void:
	_cleanup()
	var p := Profile.new()
	p.award_xp(430) # saves
	var q := Profile.load_profile()
	check(q.xp == 430 and q.level() == 3, "xp and level survive a save and load (430 XP, level 3)")
	_cleanup()


func test_v1_and_old_v2_migration() -> void:
	write_json({"version": 1, "stash": [], "loadout": [], "pouch": []})
	var a := Profile.load_profile()
	check(a.xp == 0 and a.level() == 1, "a v1 file loads at 0 XP, level 1")
	write_json({"version": 2, "stash": [], "loadout": [], "pouch": [], "credits": 77})
	var b := Profile.load_profile()
	check(b.xp == 0 and b.level() == 1 and b.credits == 77, "a v2 file without xp loads at 0 XP and keeps credits")
	write_json({"version": 2, "stash": [], "loadout": [], "pouch": [], "credits": 1, "xp": 99999})
	check(Profile.load_profile().xp == 99999, "a saved xp past the old cap is kept (#158)")
	write_json({"version": 3, "stash": [], "loadout": [], "pouch": [], "credits": 1, "xp": -5})
	check(Profile.load_profile().xp == 0, "a negative saved xp loads as 0")
	# A corrupt or hand-edited save cannot freeze or overflow the level math (#158 review).
	write_json({"version": 3, "stash": [], "loadout": [], "pouch": [], "credits": 1, "xp": 1000000000000000})
	var huge := Profile.load_profile()
	check(huge.xp == Profile.MAX_XP and huge.level() == 9999, "a 1e15 saved xp clamps to the level 9999 bound")
	var t0 := Time.get_ticks_msec()
	for i in 1000:
		huge.level()
	check(Time.get_ticks_msec() - t0 < 200, "level() on a huge xp is fast (closed form, not a per-level loop)")
	check(huge.award_xp(9_000_000_000_000_000_000) == 0 and huge.xp == Profile.MAX_XP, "an absurd award cannot overflow past the bound")
	_cleanup()


func test_old_save_xp_migration() -> void:
	var rifles := [{"id": "rifle", "count": 1, "x": 0, "y": 0, "rot": false}, {"id": "alien_alloy", "count": 1, "x": 3, "y": 0, "rot": false}]
	write_json({"version": 2, "stash": rifles, "loadout": [], "pouch": [], "credits": 5}) # stash worth 1300
	var a := Profile.load_profile()
	check(a.xp == 130 and a.level() == 2, "an old save with a 1300 cr stash migrates to 130 XP, level 2 (%d)" % a.xp)
	var again := Profile.load_profile()
	check(again.xp == 130, "the migrated file carries the current version, so XP is granted once (%d)" % again.xp)
	again.stash.remove(again.stash.items()[0]) # sell the rifle: the stash is worth less now
	again.save()
	check(Profile.load_profile().xp == 130, "a reload never re-grants or lowers XP")
	write_json({"version": 2, "stash": rifles, "loadout": [], "pouch": [], "xp": 400})
	check(Profile.load_profile().xp == 400, "migration never lowers existing XP (400 stays above 130)")
	write_json({"version": 1, "stash": rifles, "loadout": [], "pouch": []})
	check(Profile.load_profile().xp == 130, "a v1 save migrates the same way")
	write_json({"version": 2, "stash": [], "loadout": [], "pouch": []})
	check(Profile.load_profile().xp == 0, "an empty-stash old save stays at 0 XP")
	_cleanup()


# --- stash screen (reads only) ------------------------------------------------------

func test_stash_screen_shows_level_and_locks() -> void:
	_cleanup()
	Profile.current = Profile.new()
	Profile.current.xp = 150
	var s := StashScreen.new()
	root.add_child(s)
	await process_frame
	var labels := s.find_children("*", "Label", true, false).map(func(n: Node) -> String: return (n as Label).text)
	check(labels.any(func(t: String) -> bool: return t.begins_with("Level 2")), "the stash screen shows the level")
	check(s.find_children("*", "ProgressBar", true, false).size() == 1, "the stash screen has an XP bar")
	var buttons := s.find_children("*", "Button", true, false).map(func(n: Node) -> String: return (n as Button).text)
	check(buttons.any(func(t: String) -> bool: return t.begins_with("Rifle") and t.contains("Lvl 4")), "locked rifle shows Lvl 4")
	check(buttons.any(func(t: String) -> bool: return t.begins_with("Pistol") and not t.contains("Lvl")), "unlocked pistol has no lock label")
	s.queue_free()
	Profile.current = null
	_cleanup()
