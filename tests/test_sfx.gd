extends SceneTree
## Headless sound tests. Run: godot --headless --path . -s tests/test_sfx.gd
## Sfx.sink records every Sfx call, so the checks never depend on audio output.
## Drives the real Player / Dummy / Projectile / Raid / Inventory. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const DUMMY_SCENE := preload("res://scenes/dummy.tscn")
const TILE := 16
const TEST_SETTINGS := "user://test_sfx_settings.cfg"
## Movement sounds (step, jump, land) play at least 10 dB below 0 dB, where gunfire plays (#125).
const MOVE_HEADROOM_DB := -10.0

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame # let the root enter the tree before building nodes
	Sfx.play_headless = true # exercise real playback on the Dummy audio driver
	Sfx.settings_path = TEST_SETTINGS # never touch the player's real settings
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS))
	test_every_sound_has_a_stream()
	await test_out_of_sight_positional_sound_is_muffled()
	await test_no_fog_means_no_muffling()
	await test_gun_sounds()
	await test_player_hurt_and_death()
	await test_jump_and_land_scaled_by_fall_speed()
	await test_footsteps_quieter_when_crouched()
	await test_ladder_climb()
	await test_empty_click_on_every_trigger_pull_with_one_reload_start()
	await test_standing_still_plays_no_steps()
	await test_idle_on_ladder_is_silent()
	await test_climbing_into_a_ceiling_is_silent()
	test_bus_layout_is_committed()
	test_only_combat_sounds_are_compressed()
	await test_combat_sounds_play_trimmed()
	await test_combat_trim_holds_on_the_muffled_bus()
	test_volume_steps_clamp_mute_and_persist()
	await test_volume_keys_show_hud_toast()
	await test_raid_restart_stops_sounds()
	test_inventory_merge_only_auto_place_plays_place()
	await test_bullet_impacts_follow_the_fog_rule()
	await test_dummy_hit_and_death()
	test_raid_timer_warning_at_60s()
	test_raid_last_10s_ticks_and_mia_sting()
	test_extract_countdown_and_success()
	test_kia_sting()
	test_power_switch_use()
	test_inventory_pick_up_and_place()
	await test_main_scene_inventory_has_sound()
	check(Sfx.voices_started() > 0, "voices were really started on the audio driver (%d)" % Sfx.voices_started())
	print("sfx tests: %d checks, %d failed" % [_checks, _failures])
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS))
	Sfx.sink = null
	Sfx.stop_all()
	await create_timer(0.3).timeout # the audio thread retires stopped playbacks
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


# --- fixtures ---------------------------------------------------------------

func feet_on(tile_x: int, floor_row: int) -> Vector2:
	return Vector2(tile_x * TILE + 8, floor_row * TILE)


## Starts a fresh recording and returns the sink.
func record() -> Array:
	Sfx.sink = []
	return Sfx.sink


func names(sink: Array) -> Array:
	return sink.map(func(c: Dictionary) -> StringName: return c.name)


func last_named(sink: Array, sound: StringName) -> Dictionary:
	for i in range(sink.size() - 1, -1, -1):
		if sink[i].name == sound:
			return sink[i]
	return {}


func step() -> void:
	await physics_frame
	await process_frame
	await physics_frame


## Real reserve ammo for reload tests: the debug gate (infinite reserve) is off by default since #119.
func stock_reserve(p: Player, n := 60) -> void:
	var inv := Inventory.new()
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), n))
	p.inventory = inv


## Level + real Player (+ optional FogOfWar) under a fresh root.
func make_world(player_at: Vector2, with_fog := true) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player"
	player.level_path = NodePath("../Level")
	root_node.add_child(level)
	root_node.add_child(player)
	root.add_child(root_node)
	player.global_position = player_at
	var fog: FogOfWar = null
	if with_fog:
		fog = FogOfWar.new()
		fog.setup(level, player, null)
		root_node.add_child(fog)
	await step()
	return {"root": root_node, "level": level, "player": player, "fog": fog}


## n physics ticks, then a process frame.
func frames(n: int) -> void:
	for i in n:
		await physics_frame
	await process_frame


## Presses an action inside a physics tick so is_action_just_pressed sees it.
func press(action: StringName) -> void:
	await physics_frame
	Input.action_press(action)


func release_all() -> void:
	for a in [&"fire", &"reload", &"jump", &"move_left", &"move_right", &"move_up", &"move_down"]:
		Input.action_release(a)


func only(sink: Array, sound: StringName) -> Array:
	return sink.filter(func(c: Dictionary) -> bool: return c.name == sound)


func teardown(w: Dictionary) -> void:
	release_all()
	var r: Node = w.root
	if r.get_parent() != null:
		r.get_parent().remove_child(r)
	r.free()


# --- Sfx core -----------------------------------------------------------------

func test_every_sound_has_a_stream() -> void:
	var missing := []
	for s: StringName in Sfx.SOUNDS:
		if Sfx.stream(s) == null:
			missing.append(s)
	check(Sfx.SOUNDS.size() == 50 and missing.is_empty(), "all 50 sounds load a stream (missing %s)" % [missing])


## Fog rule: sound from something you can't see still plays, quieter and muffled.
func test_out_of_sight_positional_sound_is_muffled() -> void:
	var w := await make_world(feet_on(80, 22))
	var sink := record()
	Sfx.play_at(&"hit_dummy", feet_on(94, 22) + Vector2(0, -15)) # behind the cover block
	Sfx.play_at(&"hit_dummy", feet_on(74, 22) + Vector2(0, -15)) # open air, in sight
	check(sink.size() == 2, "two positional calls recorded")
	var hidden: Dictionary = sink[0]
	var seen: Dictionary = sink[1]
	check(hidden.positional and hidden.muffled, "out-of-sight sound is muffled while an enabled fog is live")
	check(hidden.bus == Sfx.MUFFLED_BUS, "muffled sound goes to the low-pass bus")
	check(hidden.volume_db < seen.volume_db, "muffled sound is quieter (%.1f < %.1f dB)" % [hidden.volume_db, seen.volume_db])
	check(not seen.muffled and seen.bus == Sfx.BUS, "in-sight sound plays clear on the SFX bus")
	w.fog.enabled = false
	Sfx.play_at(&"hit_dummy", feet_on(94, 22) + Vector2(0, -15))
	check(not sink[2].muffled, "a disabled fog muffles nothing")
	teardown(w)


func test_no_fog_means_no_muffling() -> void:
	var w := await make_world(feet_on(80, 22), false)
	var sink := record()
	Sfx.play_at(&"hit_dummy", feet_on(94, 22) + Vector2(0, -15))
	check(sink.size() == 1 and not sink[0].muffled and sink[0].bus == Sfx.BUS, "with no fog live, positional sound is clear")
	Sfx.play(&"timer_tick")
	check(not sink[1].positional and sink[1].bus == Sfx.BUS, "UI/raid sounds are non-positional on the SFX bus")
	teardown(w)


# --- player -------------------------------------------------------------------

func test_gun_sounds() -> void:
	var w := await make_world(feet_on(20, 66), false)
	var p: Player = w.player
	var sink := record()
	await press(&"fire")
	await frames(3)
	Input.action_release(&"fire")
	check(names(sink).has(&"shot"), "firing plays the gunshot")
	await frames(10) # let the fire cooldown expire
	sink.clear()
	p.ammo = 0
	stock_reserve(p)
	p.gun.reload_time = 0.1
	await press(&"fire")
	await frames(1)
	Input.action_release(&"fire")
	check(names(sink).has(&"empty_click"), "firing an empty gun plays the empty click")
	check(names(sink).has(&"reload_start"), "the empty gun starts reloading with the reload-start sound")
	check(not names(sink).has(&"reload_finish"), "reload finish waits for the reload")
	await frames(15)
	check(names(sink).has(&"reload_finish"), "reload finish plays when the magazine is full")
	sink.clear()
	p.ammo = 5
	await press(&"reload")
	await frames(1)
	Input.action_release(&"reload")
	check(names(sink) == [&"reload_start"], "pressing reload plays reload start (got %s)" % [names(sink)])
	teardown(w)


func test_player_hurt_and_death() -> void:
	var w := await make_world(feet_on(20, 66), false)
	var p: Player = w.player
	var sink := record()
	p.take_damage(10.0)
	check(names(sink) == [&"player_hurt"], "a non-lethal hit plays player hurt")
	sink.clear()
	p.take_damage(1000.0)
	check(names(sink) == [&"player_death"], "a lethal hit plays player death only (got %s)" % [names(sink)])
	teardown(w)


func test_jump_and_land_scaled_by_fall_speed() -> void:
	var w := await make_world(feet_on(50, 66), false)
	var p: Player = w.player
	var sink := record()
	await press(&"jump")
	await frames(2)
	check(names(sink).has(&"jump"), "jumping plays the jump sound")
	var jumps := only(sink, &"jump")
	check(not jumps.is_empty(), "the jump is recorded")
	for e in jumps:
		check(is_equal_approx(e.volume_db, Player.SFX_MOVE_DB) and e.volume_db <= MOVE_HEADROOM_DB,
				"a jump plays at the movement trim, 10+ dB under gunfire (%.1f dB)" % e.volume_db)
	await frames(40)
	Input.action_release(&"jump")
	await frames(40)
	check(names(sink).has(&"land"), "landing after a jump plays the land sound")
	sink.clear()
	p.velocity = Vector2.ZERO
	p.global_position = feet_on(50, 66) + Vector2(0, -40)
	await frames(40)
	var small := only(sink, &"land")
	sink.clear()
	p.velocity = Vector2.ZERO
	p.global_position = feet_on(50, 66) + Vector2(0, -300)
	await frames(60)
	var big := only(sink, &"land")
	check(small.size() == 1 and big.size() == 1, "each drop lands once (%d, %d)" % [small.size(), big.size()])
	if small.size() == 1 and big.size() == 1:
		check(big[0].volume_db > small[0].volume_db, "a long fall lands louder (%.1f > %.1f dB)" % [big[0].volume_db, small[0].volume_db])
		check(big[0].volume_db <= Player.SFX_MOVE_DB and small[0].volume_db >= Player.SFX_MOVE_DB - 14.0,
				"landings keep their fall-speed scale under the movement trim (%.1f..%.1f dB)" % [small[0].volume_db, big[0].volume_db])
		check(big[0].volume_db <= MOVE_HEADROOM_DB, "even a long fall lands 10+ dB under gunfire (%.1f dB)" % big[0].volume_db)
	teardown(w)


func test_footsteps_quieter_when_crouched() -> void:
	var w := await make_world(feet_on(20, 66), false)
	var p: Player = w.player
	var sink := record()
	await press(&"move_right")
	await frames(60)
	release_all()
	var walk := only(sink, &"step")
	check(walk.size() >= 3, "running for 1 s plays footsteps on a cadence (got %d)" % walk.size())
	await frames(20)
	p.global_position = feet_on(20, 66)
	Input.action_press(&"move_down")
	await frames(3)
	sink.clear()
	Input.action_press(&"move_right")
	await frames(60)
	var crouched := p.crouching
	release_all()
	var sneak := only(sink, &"step")
	check(crouched, "crouch-walk fixture is crouched")
	check(sneak.size() >= 1 and sneak.size() < walk.size(), "crouch-walking for the same 1 s plays strictly fewer footsteps (%d < %d)" % [sneak.size(), walk.size()])
	if walk.size() > 0 and sneak.size() > 0:
		check(sneak[0].volume_db < walk[0].volume_db, "crouched footsteps are quieter (%.1f < %.1f dB)" % [sneak[0].volume_db, walk[0].volume_db])
	for e in walk:
		check(is_equal_approx(e.volume_db, Player.SFX_MOVE_DB) and e.volume_db <= MOVE_HEADROOM_DB,
				"a footstep plays at the movement trim, 10+ dB under gunfire (%.1f dB)" % e.volume_db)
	for e in sneak:
		check(is_equal_approx(e.volume_db, Player.SFX_MOVE_DB + Player.SFX_CROUCH_STEP_DB),
				"a crouched footstep keeps its offset under the movement trim (%.1f dB)" % e.volume_db)
	teardown(w)


func test_ladder_climb() -> void:
	var w := await make_world(feet_on(96, 66), false)
	var p: Player = w.player
	var sink := record()
	await press(&"move_up")
	await frames(40)
	release_all()
	check(p.on_ladder, "ladder fixture is climbing")
	check(only(sink, &"ladder").size() >= 2, "climbing plays ladder sounds (got %d)" % only(sink, &"ladder").size())
	check(only(sink, &"step").is_empty() and only(sink, &"jump").is_empty(), "climbing plays no steps or jumps")
	sink.clear()
	await press(&"jump")
	await frames(2)
	var jumps := only(sink, &"jump")
	check(jumps.size() == 1 and not p.on_ladder, "jumping off the ladder plays one jump (got %d)" % jumps.size())
	if jumps.size() == 1:
		check(is_equal_approx(jumps[0].volume_db, Player.SFX_MOVE_DB),
				"a ladder jump plays at the movement trim (%.1f dB)" % jumps[0].volume_db)
	release_all()
	teardown(w)


# --- world: projectiles and dummies (fog rule applies) ----------------------------

func shoot(parent: Node, from: Vector2, dir: Vector2, dmg := 0.0) -> Projectile:
	var b := Projectile.new()
	b.setup(from, from, dir * 950.0, dmg, [])
	parent.add_child(b)
	return b


func spawn_dummy(parent: Node, feet: Vector2) -> Dummy:
	var d: Dummy = DUMMY_SCENE.instantiate()
	parent.add_child(d)
	d.global_position = feet
	return d


## Player at (80, 22): the west face of the stair at x 1312 is in sight; the east
## face of the cover block at x 1440 is not (same fixtures as test_fog U8).
func test_bullet_impacts_follow_the_fog_rule() -> void:
	var w := await make_world(feet_on(80, 22))
	var sink := record()
	shoot(w.root, Vector2(1290, 336), Vector2.RIGHT)
	await frames(6)
	var seen := only(sink, &"impact_wall")
	check(seen.size() == 1, "a bullet hitting a wall plays one impact (got %d)" % seen.size())
	if seen.size() == 1:
		check(seen[0].positional and not seen[0].muffled, "impact on a wall face in sight is clear")
	sink.clear()
	shoot(w.root, Vector2(1470, 280), Vector2.LEFT)
	await frames(6)
	var hidden := only(sink, &"impact_wall")
	check(hidden.size() == 1 and hidden[0].muffled and hidden[0].bus == Sfx.MUFFLED_BUS, "impact on a wall face out of sight is muffled")
	teardown(w)


func test_dummy_hit_and_death() -> void:
	var w := await make_world(feet_on(80, 22))
	var d := spawn_dummy(w.root, feet_on(74, 22))
	await frames(3)
	var sink := record()
	shoot(w.root, Vector2(1150, 337), Vector2.RIGHT, 10.0)
	await frames(6)
	check(d.hp < d.max_hp, "fixture: the bullet hit the dummy")
	check(names(sink) == [&"hit_dummy"], "a bullet hitting the dummy plays the hit, not a wall impact (got %s)" % [names(sink)])
	check(not sink.is_empty() and sink[0].positional and not sink[0].muffled, "hit on a dummy in sight is clear")
	sink.clear()
	d.take_damage(1000.0)
	check(names(sink) == [&"dummy_death"], "a lethal hit plays the dummy death only (got %s)" % [names(sink)])
	var hidden := spawn_dummy(w.root, feet_on(94, 22)) # behind the cover block
	await frames(3)
	sink.clear()
	hidden.take_damage(5.0)
	check(sink.size() == 1 and sink[0].name == &"hit_dummy" and sink[0].muffled, "hit on a dummy out of sight is muffled")
	sink.clear()
	hidden.take_damage(1000.0)
	check(sink.size() == 1 and sink[0].name == &"dummy_death" and sink[0].muffled, "death of a dummy out of sight is muffled")
	teardown(w)


# --- raid, power switch, inventory --------------------------------------------------

func make_raid_world() -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player"
	var raid := Raid.new()
	raid.name = "Raid"
	raid.level_path = NodePath("../Level")
	raid.player_path = NodePath("../Player")
	root_node.add_child(level)
	root_node.add_child(player)
	root_node.add_child(raid)
	root.add_child(root_node)
	return {"root": root_node, "level": level, "player": player, "raid": raid}


func teardown_raid(w: Dictionary) -> void:
	paused = false
	teardown(w)


func tick(raid: Raid, seconds: float, step_s := 0.1) -> void:
	var left := seconds
	while left > 0.0001 and not raid.is_over():
		var d := minf(step_s, left)
		raid._physics_process(d)
		left -= d


func zone_named(raid: Raid, zone_name: String) -> ExtractZone:
	for z in raid.zones:
		if z.zone_name == zone_name:
			return z
	return null


func test_raid_timer_warning_at_60s() -> void:
	var w := make_raid_world()
	var sink := record()
	w.raid.time_left = 61.0
	tick(w.raid, 0.9)
	check(only(sink, &"timer_warning").is_empty(), "no warning above 60 s")
	tick(w.raid, 0.3)
	check(only(sink, &"timer_warning").size() == 1, "the raid timer warns once on entering the last 60 s")
	tick(w.raid, 5.0)
	check(only(sink, &"timer_warning").size() == 1 and only(sink, &"timer_tick").is_empty(), "no more warnings or ticks before the last 10 s")
	check(sink.all(func(c: Dictionary) -> bool: return not c.positional), "raid sounds are non-positional")
	teardown_raid(w)


func test_raid_last_10s_ticks_and_mia_sting() -> void:
	var w := make_raid_world()
	var sink := record()
	w.raid.time_left = 10.25
	tick(w.raid, 0.2)
	check(only(sink, &"timer_tick").is_empty(), "no tick above 10 s")
	tick(w.raid, 10.5)
	check(only(sink, &"timer_tick").size() == 10, "one tick per second in the last 10 s (got %d)" % only(sink, &"timer_tick").size())
	check(w.raid.outcome == Raid.Outcome.MIA, "fixture: the raid ended MIA")
	check(only(sink, &"sting").size() == 1, "MIA plays the sting once")
	teardown_raid(w)


func test_extract_countdown_and_success() -> void:
	var w := make_raid_world()
	var sink := record()
	zone_named(w.raid, "GROUND EAST").body_entered.emit(w.player)
	tick(w.raid, 3.05)
	check(only(sink, &"extract_tick").size() == 3, "extract countdown ticks once per second (got %d)" % only(sink, &"extract_tick").size())
	tick(w.raid, 6.0)
	check(w.raid.outcome == Raid.Outcome.EXTRACTED, "fixture: extracted")
	check(only(sink, &"extract_tick").size() == 7, "seven countdown ticks before the 8 s extract (got %d)" % only(sink, &"extract_tick").size())
	check(only(sink, &"extract_success").size() == 1 and only(sink, &"sting").is_empty(), "extraction plays the success jingle, not the sting")
	teardown_raid(w)


func test_kia_sting() -> void:
	var w := make_raid_world()
	var sink := record()
	w.player.take_damage(w.player.max_hp)
	check(w.raid.outcome == Raid.Outcome.KIA, "fixture: KIA")
	check(names(sink) == [&"player_death", &"sting"], "KIA plays the player death then the sting (got %s)" % [names(sink)])
	teardown_raid(w)


func test_power_switch_use() -> void:
	var w := make_raid_world()
	var sink := record()
	var sw: PowerSwitch = w.raid.power_switch
	check(not sw.try_flip() and sink.is_empty(), "a switch out of reach makes no sound")
	sw.body_entered.emit(w.player)
	check(sw.try_flip() and names(sink) == [&"power_switch"], "flipping the power switch plays its sound")
	check(not sw.try_flip() and sink.size() == 1, "a flipped switch stays silent")
	teardown_raid(w)


func test_inventory_pick_up_and_place() -> void:
	var inv := Inventory.new(4, 4)
	Sfx.watch_inventory(inv)
	var sink := record()
	var pistol := ItemStack.new(ItemRegistry.get_def(&"pistol"), 1)
	inv.place(pistol, Vector2i(0, 0))
	check(names(sink) == [&"inv_place"], "placing an item plays the place sound")
	sink.clear()
	inv.remove(pistol)
	check(names(sink) == [&"inv_pickup"], "taking an item out plays the pick-up sound")
	sink.clear()
	check(not inv.place(ItemStack.new(ItemRegistry.get_def(&"pistol"), 1), Vector2i(9, 9)) and sink.is_empty(), "a rejected place is silent")


func test_main_scene_inventory_has_sound() -> void:
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var sink := record()
	var p: Player = main.get_node("Player")
	p.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"alien_alloy"), 1))
	check(names(sink).has(&"inv_place"), "the main-scene player inventory plays inventory sounds")
	paused = false
	root.remove_child(main)
	main.free()


# --- review round 2 -------------------------------------------------------------

## Auto-reload starts on the last round; every later trigger pull at 0 ammo clicks,
## but the reload starts only once.
func test_empty_click_on_every_trigger_pull_with_one_reload_start() -> void:
	var w := await make_world(feet_on(20, 66), false)
	var p: Player = w.player
	p.ammo = 1
	stock_reserve(p)
	p.gun.reload_time = 0.5
	var sink := record()
	await press(&"fire")
	await frames(1)
	Input.action_release(&"fire")
	check(p.ammo == 0 and p.reloading, "fixture: the last round auto-reloads")
	check(names(sink) == [&"reload_start", &"shot"] or names(sink) == [&"shot", &"reload_start"], "last round plays the shot and one reload start (got %s)" % [names(sink)])
	for i in 2:
		await frames(4)
		await press(&"fire")
		await frames(1)
		Input.action_release(&"fire")
	check(only(sink, &"empty_click").size() == 2, "each trigger pull at 0 ammo clicks (got %d)" % only(sink, &"empty_click").size())
	check(only(sink, &"reload_start").size() == 1, "reload start plays once per reload (got %d)" % only(sink, &"reload_start").size())
	await frames(40)
	check(only(sink, &"reload_finish").size() == 1 and p.ammo == p.gun.magazine_size, "the reload finishes once")
	teardown(w)


func test_standing_still_plays_no_steps() -> void:
	var w := await make_world(feet_on(20, 66), false)
	var sink := record()
	await frames(60)
	check(sink.is_empty(), "standing still on the ground for 1 s is silent (got %s)" % [names(sink)])
	teardown(w)


func grab_ladder(w: Dictionary) -> void:
	await press(&"move_up")
	await frames(4)
	Input.action_release(&"move_up")
	await frames(2)


func test_idle_on_ladder_is_silent() -> void:
	var w := await make_world(feet_on(96, 66) + Vector2(0, -40), false)
	var p: Player = w.player
	w.player.global_position = feet_on(96, 60)
	await grab_ladder(w)
	var sink := record()
	await frames(60)
	check(p.on_ladder, "fixture: on the ladder")
	check(only(sink, &"ladder").is_empty(), "idling on a ladder for 1 s plays no ladder sound")
	teardown(w)


func test_climbing_into_a_ceiling_is_silent() -> void:
	var w := await make_world(feet_on(96, 66), false)
	var p: Player = w.player
	w.level.set_cell(Vector2i(96, 63), 0, Level.T_SOLID) # 4 px above a standing head
	await frames(3)
	var sink := record()
	await press(&"move_up")
	await frames(60)
	var on := p.on_ladder
	release_all()
	check(on, "fixture: holding up grabbed the ladder under the ceiling")
	check(only(sink, &"ladder").is_empty(), "holding up against a ceiling plays no ladder sound (got %d)" % only(sink, &"ladder").size())
	teardown(w)


func test_bus_layout_is_committed() -> void:
	check(FileAccess.file_exists("res://default_bus_layout.tres"), "default_bus_layout.tres is committed")
	var sfx := AudioServer.get_bus_index(Sfx.BUS)
	var muf := AudioServer.get_bus_index(Sfx.MUFFLED_BUS)
	check(sfx != -1 and muf != -1, "the layout defines the SFX and SFX Muffled buses")
	if sfx == -1 or muf == -1:
		return
	check(AudioServer.get_bus_send(sfx) == &"Master" and AudioServer.get_bus_send(muf) == Sfx.BUS, "SFX sends to Master, SFX Muffled sends to SFX")
	check(AudioServer.get_bus_effect_count(muf) == 1 and AudioServer.get_bus_effect(muf, 0) is AudioEffectLowPassFilter, "SFX Muffled has a low-pass filter")


# --- voice chat (#776) ----------------------------------------------------------

## Loud combat sounds, all about 8 dB quieter where the voice plays.
const TRIMMED: Array[StringName] = [&"shot", &"explosion", &"impact_wall", &"hit_dummy", &"dummy_death", &"player_hurt",
		&"player_death", &"crawler_screech", &"boss_step", &"boss_growl", &"boss_roar", &"boss_swipe", &"boss_charge",
		&"boss_spit"]
## Left alone: UI, movement, eerie, the low-health cue and the crawler's skitter (already quiet).
const UNTRIMMED: Array[StringName] = [&"timer_tick", &"timer_warning", &"sting", &"empty_click", &"reload_start", &"step",
		&"jump", &"land", &"ladder", &"eerie_thud", &"spark_crackle", &"door_open", &"crawler_skitter", &"low_health"]


## The volume_db of the audio voice Sfx really plays for `sound` when `play_it` runs: every live voice is marked first,
## so the one the call set is the one that changed. NAN when no voice played it.
func played(sound: StringName, play_it: Callable) -> Dictionary:
	var sfx_node := root.get_node_or_null("Sfx")
	if sfx_node != null:
		for p in sfx_node.get_children():
			p.set("volume_db", 24.0)
	play_it.call()
	await process_frame
	await process_frame
	for p in root.get_node("Sfx").get_children():
		if p.get("stream") == Sfx.stream(sound) and p.get("volume_db") != 24.0:
			return {"volume_db": float(p.get("volume_db")), "bus": p.get("bus")}
	return {"volume_db": NAN, "bus": &""}


func test_combat_sounds_play_trimmed() -> void:
	var sink := record()
	check(TRIMMED.size() == Sfx.COMBAT_SOUNDS.size() and TRIMMED.all(func(s: StringName) -> bool: return s in Sfx.COMBAT_SOUNDS),
			"the trimmed sounds are exactly the ones checked here")
	for sound in TRIMMED:
		var v := await played(sound, func() -> void: Sfx.play(sound))
		check(is_equal_approx(v.volume_db, -8.0), "%s plays 8 dB quieter (%.1f dB)" % [sound, v.volume_db])
		check(v.bus == Sfx.COMBAT_BUS and last_named(sink, sound).bus == Sfx.BUS, "%s plays on the Combat bus (%s)" % [sound, v.bus])
		check(last_named(sink, sound).volume_db == 0.0, "%s: the sink records what the caller passed" % sound)
	for sound in UNTRIMMED:
		var v := await played(sound, func() -> void: Sfx.play(sound))
		check(is_equal_approx(v.volume_db, 0.0), "%s is not trimmed (%.1f dB)" % [sound, v.volume_db])
		check(v.bus == Sfx.BUS, "%s stays off the compressed bus (%s)" % [sound, v.bus])
	var suppressed := await played(&"shot", func() -> void: Sfx.play(&"shot", -8.0))
	check(is_equal_approx(suppressed.volume_db, -16.0), "the trim adds to the caller's volume (%.1f dB)" % suppressed.volume_db)
	var world := await played(&"shot", func() -> void: Sfx.play_at(&"shot", Vector2(100, 100)))
	check(is_equal_approx(world.volume_db, -8.0), "a positional gunshot is trimmed too (%.1f dB)" % world.volume_db)


func test_combat_trim_holds_on_the_muffled_bus() -> void:
	var w := await make_world(feet_on(80, 22))
	var hidden := feet_on(94, 22) + Vector2(0, -15) # behind the cover block
	var sink := record()
	var v := await played(&"shot", func() -> void: Sfx.play_at(&"shot", hidden))
	check(v.bus == Sfx.MUFFLED_BUS and is_equal_approx(v.volume_db, -17.0), "a muffled gunshot plays at -9 - 8 dB (%s, %.1f dB)" % [v.bus, v.volume_db])
	check(sink.size() == 1 and sink[0].volume_db == Sfx.MUFFLED_DB, "the sink still records the muffled volume alone")
	teardown(w)


## Stacked gunfire must not add up, and a single UI or raid sound must not be turned down (#776): the compressor sits
## on the Combat bus only. Godot counts each dB over the threshold 2.08 times, so a ratio above about 1.92 would make
## a louder sound come out quieter.
func test_only_combat_sounds_are_compressed() -> void:
	var settings: Node = load("res://scripts/settings.gd").new()
	settings.apply()
	settings.free()
	var combat := AudioServer.get_bus_index(Sfx.COMBAT_BUS)
	check(combat != -1 and AudioServer.get_bus_send(combat) == Sfx.BUS, "the Combat bus feeds SFX, so the SFX volume holds")
	var found: Array[String] = []
	var comp: AudioEffectCompressor = null
	for b in AudioServer.bus_count:
		for i in AudioServer.get_bus_effect_count(b):
			var fx := AudioServer.get_bus_effect(b, i)
			if fx is AudioEffectCompressor and AudioServer.is_bus_effect_enabled(b, i):
				comp = fx
				found.append(AudioServer.get_bus_name(b))
	check(found == ["Combat"], "the only enabled compressor is on the Combat bus, after Settings.apply() (%s)" % [found])
	if comp == null:
		return
	check(comp.ratio > 1.0 and 2.08136898 * (comp.ratio - 1.0) / comp.ratio <= 1.0,
			"a louder sound never comes out quieter (ratio %.2f)" % comp.ratio)
	check(comp.threshold == -12.0 and comp.attack_us <= 200.0 and comp.release_ms == 250.0 and comp.gain == 0.0,
			"threshold -12 dB, fast attack, 250 ms release, no make-up gain (%.1f dB, %.0f us, %.0f ms, %.1f dB)" % [
			comp.threshold, comp.attack_us, comp.release_ms, comp.gain])
	var amb := AudioServer.get_bus_index(Ambience.BUS)
	check(amb != -1 and is_equal_approx(AudioServer.get_bus_volume_db(amb), -6.0), "the Ambience bus stays at -6 dB")


func bus_db() -> float:
	return AudioServer.get_bus_volume_db(AudioServer.get_bus_index(Sfx.BUS))


func bus_muted() -> bool:
	return AudioServer.is_bus_mute(AudioServer.get_bus_index(Sfx.BUS))


func test_volume_steps_clamp_mute_and_persist() -> void:
	Sfx.set_volume_db(0.0)
	check(Sfx.step_volume(1) == 0.0 and bus_db() == 0.0, "volume up at 0 dB stays at 0 dB")
	check(Sfx.step_volume(-1) == -3.0 and is_equal_approx(bus_db(), -3.0), "volume down is a 3 dB step")
	for i in 20:
		Sfx.step_volume(-1)
	check(Sfx.is_muted() and bus_muted(), "stepping down far enough mutes the SFX bus")
	check(Sfx.step_volume(1) == -30.0 and not bus_muted(), "one step up from mute is -30 dB, unmuted")
	Sfx.step_volume(1)
	check(Sfx.volume_db() == -27.0, "steps back up in 3 dB")
	Sfx.set_volume_db(0.0)
	Sfx.load_settings()
	check(Sfx.volume_db() == -27.0 and is_equal_approx(bus_db(), -27.0), "the setting persists in the settings file and loads at start")
	var cfg := ConfigFile.new()
	check(cfg.load(TEST_SETTINGS) == OK and cfg.get_value("audio", "sfx_volume_db", 99.0) == -27.0, "saved as [audio] sfx_volume_db")
	Sfx.step_volume(-20)
	Sfx.load_settings()
	check(Sfx.is_muted() and bus_muted(), "mute persists too")
	Sfx.set_volume_db(0.0)
	Sfx.save_settings()


func key_action(action: StringName) -> void:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = true
	Input.parse_input_event(e)
	var up := InputEventAction.new()
	up.action = action
	up.pressed = false
	Input.parse_input_event(up)


func test_volume_keys_show_hud_toast() -> void:
	check(InputMap.has_action(&"sfx_volume_down") and InputMap.has_action(&"sfx_volume_up"), "volume actions are in the input map")
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	Sfx.set_volume_db(0.0)
	key_action(&"sfx_volume_down")
	await process_frame
	key_action(&"sfx_volume_down")
	await process_frame
	await process_frame
	var hud: Node = main.get_node("HUD")
	var toast: Label = hud.get("sfx_toast")
	check(Sfx.volume_db() == -6.0, "two presses of - lower SFX to -6 dB (got %.1f)" % Sfx.volume_db())
	check(toast != null and toast.visible and toast.text == "SFX -6 dB", "the HUD shows 'SFX -6 dB' (got %s)" % [toast.text if toast else "no toast"])
	key_action(&"sfx_volume_up")
	await process_frame
	await process_frame
	check(Sfx.volume_db() == -3.0 and toast.text == "SFX -3 dB", "= raises SFX by 3 dB")
	await create_timer(1.7).timeout
	check(not toast.visible, "the toast hides after about 1.5 s")
	Sfx.set_volume_db(0.0)
	Sfx.save_settings()
	root.remove_child(main)
	main.free()


func test_raid_restart_stops_sounds() -> void:
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	current_scene = main
	await process_frame
	Sfx.play(&"sting")
	await process_frame
	await process_frame
	check(Sfx.voices_playing() > 0, "fixture: the sting is playing")
	(main.get_node("Raid") as Raid).restart()
	check(Sfx.voices_playing() == 0, "restarting the raid stops every sound")
	await process_frame
	await process_frame
	var fresh := current_scene
	if fresh != null:
		root.remove_child(fresh)
		fresh.free()
	current_scene = null


func test_inventory_merge_only_auto_place_plays_place() -> void:
	var inv := Inventory.new(4, 4)
	Sfx.watch_inventory(inv)
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), 10))
	var sink := record()
	check(inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), 5)) and inv.items().size() == 1, "fixture: the stack merged into the existing one")
	check(names(sink) == [&"inv_place"], "a merge-only auto_place plays the place sound (got %s)" % [names(sink)])
