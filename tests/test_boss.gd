extends SceneTree
## Headless infested-captain tests (#34): the bridge lair on every assembled map, the captain's three phases, its
## range-based attacks with the telegraphed charge, vent crawlers, the lair lights dying, map-wide fight sounds and the
## captain's ID card drop. Run: godot --headless --path . -s tests/test_boss.gd. Exits 1 on any failed check.

const Reach := preload("res://tests/level_reach.gd")
const PLAYER_SCENE := preload("res://scenes/player.tscn")
const CAPTAIN_SCENE := preload("res://scenes/captain.tscn")
const MOB_SCENE := preload("res://scenes/mob.tscn")
const TILE := 16
const GROUND := 66 # fixed layout's ground storey floor row (feet y = 1056); open floor from column 72 to 115
const SEEDS := 20
const MAIN_SEED := 844 # RNG seed for open_main(); on the map it gives, the captain starts out of the player's sight

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_the_pool_has_a_valid_bridge_lair_room()
	test_every_map_has_exactly_one_lair_on_the_bottom_floor()
	await test_the_captain_is_reachable_on_every_map()
	await test_captain_stats()
	test_phase_for_hp_fraction()
	await test_phases_change_at_66_and_33_percent_one_way()
	await test_a_big_hit_can_skip_straight_to_phase_3()
	test_attack_choice_by_phase_and_range()
	await test_phase_1_stalks_and_swipes_close()
	await test_phase_1_never_charges_or_spits()
	await test_the_charge_is_telegraphed_by_a_wind_up_before_the_dash()
	await test_phase_2_spits_an_arcing_acid_glob_at_mid_range()
	await test_phase_3_is_faster_with_shorter_cooldowns()
	await test_vents_spawn_2_crawlers_per_wave_in_phase_2_with_at_most_4_alive()
	await test_no_vent_crawlers_in_phase_1()
	await test_fight_sounds_are_not_range_culled()
	await test_stalking_steps_and_growls_are_heard_map_wide()
	test_the_captain_id_card_item()
	test_the_captain_body_always_holds_the_id_card_and_a_high_tier_roll()
	await test_a_dead_captain_leaves_a_body_with_the_id_card()
	await test_main_spawns_one_captain_in_the_lair()
	await test_lair_lights_die_in_phase_3()
	await test_main_fight_sounds_are_muffled_through_the_fog()
	print("boss tests: %d checks, %d failed" % [_checks, _failures])
	Sfx.sink = null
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


## LairLights fades in _process, which is not tied to the physics tick: two physics frames can pass with no process
## frame at all (#133). Await process frames when a check depends on a _process result.
func process_frames(n: int) -> void:
	for i in n:
		await process_frame


func feet_on(tile_x: int, floor_row: int) -> Vector2:
	return Vector2(tile_x * TILE + 8, floor_row * TILE)


## The fixed debug Level (+ a real Player when player_at is a Vector2) under a fresh root.
func make_world(player_at: Variant) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var player: Player = null
	if player_at is Vector2:
		player = PLAYER_SCENE.instantiate()
		player.name = "Player"
		player.level_path = NodePath("../Level")
		root_node.add_child(player)
	root.add_child(root_node)
	if player != null:
		player.global_position = player_at
	return {"root": root_node, "level": level, "player": player}


func spawn_captain(w: Dictionary, feet: Vector2, target: Player) -> Captain:
	var c: Captain = CAPTAIN_SCENE.instantiate()
	w.root.add_child(c)
	c.global_position = feet
	c.target = target
	return c


func teardown(w: Dictionary) -> void:
	var r: Node = w.root
	if r.get_parent() != null:
		r.get_parent().remove_child(r)
	r.free()
	Sfx.sink = null
	await frames(1)


func record() -> Array:
	var sink: Array = []
	Sfx.sink = sink
	return sink


func only(sink: Array, sound: StringName) -> Array:
	return sink.filter(func(e: Dictionary) -> bool: return e.name == sound)


func crawlers_in(node: Node) -> Array:
	return node.get_children().filter(func(n: Node) -> bool: return n is Crawler)


## Takes the captain from full HP to `fraction` of it in one hit (shot from the right, so it turns right).
func hurt_to(c: Captain, fraction: float) -> void:
	c.take_damage(c.hp - c.max_hp * fraction, Vector2.LEFT)


# --- lair ---------------------------------------------------------------------------

func test_the_pool_has_a_valid_bridge_lair_room() -> void:
	var lairs := RoomLibrary.load_dir(RoomLibrary.DIR).filter(func(r: RoomChunk) -> bool: return r.has_tag("boss"))
	check(lairs.size() == 1, "the pool has one boss lair room (got %d)" % lairs.size())
	if lairs.is_empty():
		return
	var lair: RoomChunk = lairs[0]
	check(lair.theme == "bridge" and lair.errors().is_empty(), "the lair is a valid bridge room (%s)" % lair.errors())
	check(lair.cells_of("B").size() == 1 and lair.cells_of("V").size() >= 2,
		"the lair has one captain spawn (B) and at least 2 vents (V)")
	check(not lair.cells_of("L").is_empty(), "the lair has emergency lights for the captain to kill")
	check(lair.tags == PackedStringArray(["boss"]), "the lair room plays no other role")
	var no_b := RoomChunk.parse("id: no_b\ntags: boss\ntheme: bridge\n" + "\n".join(lair.rows).replace("B", "."))
	check(not no_b.errors().is_empty(), "a boss room with no captain spawn is reported")


func test_every_map_has_exactly_one_lair_on_the_bottom_floor() -> void:
	var one := true
	var bottom := true
	var markers := true
	var apart := true
	for seed in SEEDS:
		var l := RoomLayout.assemble(seed, RoomLibrary.all())
		var lairs := l.roles.keys().filter(func(c: Vector2i) -> bool: return l.roles[c] == "boss")
		one = one and lairs.size() == 1 and lairs[0] == l.lair_cell and l.rooms[l.lair_cell].has_tag("boss")
		bottom = bottom and l.lair_cell.y == l.cells.y - 1
		var cell := Vector2i(l.boss.x / RoomChunk.W, l.boss.y / RoomChunk.H)
		markers = markers and cell == l.lair_cell and l.vents.size() >= 2
		for v in l.vents:
			markers = markers and Vector2i(v.x / RoomChunk.W, v.y / RoomChunk.H) == l.lair_cell
		apart = apart and l.lair_cell != l.start
	check(one, "every map (%d seeds) has exactly one boss lair" % SEEDS)
	check(bottom, "the lair is on the bottom floor on every map")
	check(markers, "the captain spawn and its vents are in the lair")
	check(apart, "the lair is never the start room")


func test_the_captain_is_reachable_on_every_map() -> void:
	var empty := await Reach.measure_jump(self, 0.0)
	var full := await Reach.measure_jump(self, Player.OVERLOAD_WEIGHT)
	for seed in SEEDS:
		var lv := Level.new()
		lv.layout_seed = 2000 + seed
		root.add_child(lv)
		var model := Reach.new(lv)
		var spawn := Reach.cell_of(lv.player_spawn)
		var boss := Reach.cell_of(lv.boss_spawn)
		model.use_profile(empty, true)
		var reach := model.flood(spawn)
		var vents_ok := lv.vent_spawns.size() >= 2
		for v in lv.vent_spawns:
			vents_ok = vents_ok and reach.has(Reach.cell_of(v))
		check(lv.has_lair() and reach.has(boss) and model.is_standing(boss) and vents_ok,
			"seed %d: the captain and its vents are reachable with an empty bag" % (2000 + seed))
		model.use_profile(full, true)
		reach = model.flood(spawn)
		check(reach.has(boss), "seed %d: the captain is reachable with a full bag" % (2000 + seed))
		lv.free()


# --- captain ------------------------------------------------------------------------

func test_captain_stats() -> void:
	var w := make_world(null)
	var c := spawn_captain(w, feet_on(80, GROUND), null)
	var gunner: Mob = MOB_SCENE.instantiate()
	check(c is Mob, "the captain is a Mob (server-side, the shared state machine)")
	check(is_equal_approx(c.max_hp, gunner.max_hp * 10.0) and c.hp == c.max_hp,
		"the captain has 10x a gunner's HP (%.0f vs %.0f)" % [c.max_hp, gunner.max_hp])
	check(c.phase == 1, "the captain starts in phase 1")
	await frames(20)
	check(c.is_on_floor(), "the captain stands on the floor")
	hurt_to(c, 0.05)
	await frames(10)
	check(c.state != Mob.State.RETREAT, "the captain never retreats")
	gunner.free()
	await teardown(w)


func test_phase_for_hp_fraction() -> void:
	check(Captain.phase_for(1.0) == 1 and Captain.phase_for(0.67) == 1, "over 66% HP is phase 1")
	check(Captain.phase_for(0.66) == 2 and Captain.phase_for(0.5) == 2 and Captain.phase_for(0.33) == 2, "66% to 33% is phase 2")
	check(Captain.phase_for(0.32) == 3 and Captain.phase_for(0.01) == 3, "under 33% is phase 3")


func test_phases_change_at_66_and_33_percent_one_way() -> void:
	var w := make_world(null)
	var c := spawn_captain(w, feet_on(80, GROUND), null)
	var seen: Array[int] = []
	c.phase_changed.connect(func(p: int) -> void: seen.append(p))
	await frames(2)
	c.take_damage(c.max_hp - 400.0) # 66.7%
	check(c.phase == 1, "at 66.7% HP the captain is still in phase 1")
	c.take_damage(10.0) # 65%
	check(c.phase == 2, "below 66% HP it is in phase 2")
	c.take_damage(190.0) # 33.3%
	check(c.phase == 2, "at 33.3% HP it is still in phase 2")
	c.take_damage(10.0) # 31.7%
	check(c.phase == 3, "below 33% HP it is in phase 3")
	c.hp = c.max_hp # healed back to full
	c.take_damage(1.0)
	check(c.phase == 3, "healing does not undo a phase (phase %d at %.0f%% HP)" % [c.phase, 100.0 * c.hp / c.max_hp])
	check(seen == [2, 3], "phase_changed fires once per phase, in order (%s)" % [seen])
	await teardown(w)


func test_a_big_hit_can_skip_straight_to_phase_3() -> void:
	var w := make_world(null)
	var c := spawn_captain(w, feet_on(80, GROUND), null)
	var seen: Array[int] = []
	c.phase_changed.connect(func(p: int) -> void: seen.append(p))
	await frames(2)
	hurt_to(c, 0.2)
	check(c.phase == 3 and seen == [3], "one hit from full to a fifth of its HP goes straight to phase 3 (%s)" % [seen])
	await teardown(w)


func test_attack_choice_by_phase_and_range() -> void:
	check(Captain.choose_attack(1, 12.0) == Captain.Attack.SWIPE, "phase 1, close: swipe")
	check(Captain.choose_attack(1, 80.0) == Captain.Attack.NONE, "phase 1, mid range: no attack, it stalks closer")
	check(Captain.choose_attack(1, 250.0) == Captain.Attack.NONE, "phase 1, far: no attack, it stalks closer")
	for p in [2, 3]:
		check(Captain.choose_attack(p, 12.0) == Captain.Attack.SWIPE, "phase %d, close: swipe" % p)
		check(Captain.choose_attack(p, 80.0) == Captain.Attack.SPIT, "phase %d, mid range: spit" % p)
		check(Captain.choose_attack(p, 250.0) == Captain.Attack.CHARGE, "phase %d, far: charge" % p)


func test_phase_1_stalks_and_swipes_close() -> void:
	var w := make_world(feet_on(81, GROUND))
	var c := spawn_captain(w, feet_on(80, GROUND), w.player)
	var sink := record()
	await frames(10)
	c.take_damage(1.0, Vector2.LEFT) # noticed; still phase 1
	var swiped := false
	for i in 120:
		await frames(1)
		swiped = swiped or c.action == Captain.Action.SWIPE
	check(c.phase == 1 and swiped, "in phase 1 the captain swipes a player in reach")
	check(w.player.hp <= w.player.max_hp - c.swipe_damage + 0.01, "the swipe hurts (player HP %.0f)" % w.player.hp)
	check(not only(sink, &"boss_swipe").is_empty(), "the swipe has its own sound")
	await teardown(w)


func test_phase_1_never_charges_or_spits() -> void:
	var w := make_world(feet_on(92, GROUND))
	var c := spawn_captain(w, feet_on(78, GROUND), w.player)
	await frames(10)
	var x0 := c.global_position.x
	c.take_damage(1.0, Vector2.LEFT)
	var wound_up := false
	var spat := false
	for i in 90:
		await frames(1)
		wound_up = wound_up or c.action == Captain.Action.WINDUP or c.action == Captain.Action.DASH
		spat = spat or w.root.get_children().any(func(n: Node) -> bool: return n is AcidSpit)
	check(not wound_up and not spat, "in phase 1 a far player is never charged or spat at")
	check(c.global_position.x > x0 + 8.0, "it stalks toward the player instead (moved %.0f px)" % (c.global_position.x - x0))
	await teardown(w)


func test_the_charge_is_telegraphed_by_a_wind_up_before_the_dash() -> void:
	var w := make_world(feet_on(92, GROUND))
	var c := spawn_captain(w, feet_on(78, GROUND), w.player)
	await frames(10)
	var sink := record()
	hurt_to(c, 0.6) # phase 2, fighting, facing the player 224 px away
	var windup_frames := 0
	var first_windup := -1
	var first_dash := -1
	var telegraph_shown := false
	var fastest := 0.0
	for i in 150:
		await frames(1)
		if c.action == Captain.Action.WINDUP:
			windup_frames += 1
			first_windup = i if first_windup < 0 else first_windup
			telegraph_shown = telegraph_shown or c.is_telegraphing()
		if c.action == Captain.Action.DASH and first_dash < 0:
			first_dash = i
		fastest = maxf(fastest, absf(c.velocity.x))
	var windup_s := windup_frames / float(Engine.physics_ticks_per_second)
	check(c.phase == 2 and first_windup >= 0, "in phase 2 a far player draws a charge")
	check(first_dash > first_windup, "the wind-up comes before the dash (wind-up frame %d, dash frame %d)" % [first_windup, first_dash])
	check(windup_s >= 0.55 and windup_s <= 0.7, "the wind-up lasts about 0.6 s (%.2f s)" % windup_s)
	check(telegraph_shown, "the wind-up shows a visual flash")
	check(only(sink, &"boss_charge").size() >= 1, "the wind-up plays the charge sound")
	check(fastest >= c.dash_speed * 0.95, "the dash is fast (%.0f px/s)" % fastest)
	check(w.player.hp <= w.player.max_hp - c.dash_damage + 0.01, "the dash hits hard (player HP %.0f)" % w.player.hp)
	await teardown(w)


func test_phase_2_spits_an_arcing_acid_glob_at_mid_range() -> void:
	var w := make_world(feet_on(84, GROUND))
	var c := spawn_captain(w, feet_on(78, GROUND), w.player)
	await frames(10)
	var sink := record()
	hurt_to(c, 0.6)
	var spit: AcidSpit = null
	for i in 90:
		await frames(1)
		for n in w.root.get_children():
			if n is AcidSpit:
				spit = n
		if spit != null:
			break
	check(spit != null, "in phase 2 a player at mid range is spat at")
	if spit != null:
		var vy0 := spit.velocity.y
		check(vy0 < 0.0, "the glob is lobbed upward (vy %.0f)" % vy0)
		check(absf(spit.velocity.x) <= 200.0, "the glob is slow (vx %.0f)" % spit.velocity.x)
		await frames(6)
		check(not is_instance_valid(spit) or spit.velocity.y > vy0, "the glob arcs down under gravity")
	check(not only(sink, &"boss_spit").is_empty(), "the spit has its own sound")
	await teardown(w)


func test_phase_3_is_faster_with_shorter_cooldowns() -> void:
	var w := make_world(null)
	var c := spawn_captain(w, feet_on(80, GROUND), null)
	await frames(2)
	hurt_to(c, 0.6)
	var speed_2 := c.move_speed()
	var cd_2 := c.cooldown(1.0)
	hurt_to(c, 0.3)
	check(c.phase == 3 and c.move_speed() > speed_2, "phase 3 moves faster (%.0f vs %.0f px/s)" % [c.move_speed(), speed_2])
	check(c.cooldown(1.0) < cd_2, "phase 3 cooldowns are shorter (%.2f vs %.2f s)" % [c.cooldown(1.0), cd_2])
	await teardown(w)


func test_vents_spawn_2_crawlers_per_wave_in_phase_2_with_at_most_4_alive() -> void:
	var w := make_world(null)
	var c := spawn_captain(w, feet_on(78, GROUND), null)
	c.vents = [feet_on(100, GROUND), feet_on(106, GROUND)] as Array[Vector2]
	c.vent_interval = 1.0
	await frames(2)
	hurt_to(c, 0.6)
	await frames(3)
	check(c.vent_crawlers().size() == 2 and crawlers_in(w.root).size() == 2, "entering phase 2 opens the vents: 2 crawlers (got %d)" % crawlers_in(w.root).size())
	var at_vent := crawlers_in(w.root).all(func(n: Crawler) -> bool:
		return c.vents.any(func(v: Vector2) -> bool: return n.global_position.distance_to(v) < 24.0))
	check(at_vent, "vent crawlers come out at the vents")
	await frames(70)
	check(c.vent_crawlers().size() == 4, "the next wave brings 2 more (got %d)" % c.vent_crawlers().size())
	await frames(200)
	check(c.vent_crawlers().size() == 4 and crawlers_in(w.root).size() == 4, "no more than 4 vent crawlers are ever alive (got %d)" % crawlers_in(w.root).size())
	(c.vent_crawlers()[0] as Crawler).take_damage(999.0)
	check(c.vent_crawlers().size() == 3, "a dead crawler no longer counts")
	await frames(70)
	check(c.vent_crawlers().size() == 4 and crawlers_in(w.root).size() == 5, "the next wave tops the vents back up to 4 alive")
	await teardown(w)


func test_no_vent_crawlers_in_phase_1() -> void:
	var w := make_world(null)
	var c := spawn_captain(w, feet_on(78, GROUND), null)
	c.vents = [feet_on(100, GROUND), feet_on(106, GROUND)] as Array[Vector2]
	c.vent_interval = 0.5
	await frames(2)
	c.take_damage(10.0)
	await frames(120)
	check(c.phase == 1 and crawlers_in(w.root).is_empty(), "the vents stay shut in phase 1")
	await teardown(w)


## scenes/main.tscn on the same map every run, whatever ran before (#844). Main draws its layout seed from the global
## RNG and avoids last raid's rooms, which it reads from user://: seed the one and point the other at a missing file.
func open_main() -> Node:
	var history := RoomHistory.path
	RoomHistory.path = "user://test_boss_last_rooms.txt"
	DirAccess.remove_absolute(RoomHistory.path)
	var main: Node = load("res://scenes/main.tscn").instantiate()
	seed(MAIN_SEED)
	root.add_child(main) # Main builds the map and remembers its rooms in here
	DirAccess.remove_absolute(RoomHistory.path)
	RoomHistory.path = history
	return main


# --- sound --------------------------------------------------------------------------

func test_fight_sounds_are_not_range_culled() -> void:
	var w := make_world(null)
	var c := spawn_captain(w, feet_on(80, GROUND), null)
	var gunner: Mob = MOB_SCENE.instantiate()
	w.root.add_child(gunner)
	gunner.global_position = feet_on(100, GROUND)
	await frames(2)
	var old_range := Sfx.audible_range
	Sfx.set_audible_range(300.0)
	var sink := record()
	c.take_damage(5.0)
	gunner.take_damage(5.0)
	var map_diagonal := Vector2(Level.W, Level.H).length() * TILE
	var boss_hits := sink.filter(func(e: Dictionary) -> bool: return e.name == &"hit_dummy" and e.pos.distance_to(c.centre_global()) < 1.0)
	var mob_hits := sink.filter(func(e: Dictionary) -> bool: return e.name == &"hit_dummy" and e.pos.distance_to(gunner.centre_global()) < 1.0)
	check(boss_hits.size() == 1 and boss_hits[0].positional and boss_hits[0].map_wide and boss_hits[0].max_distance > map_diagonal,
		"a hit on the captain is positional and heard map-wide (max distance %s px, map diagonal %.0f px)" \
		% [boss_hits[0].max_distance if not boss_hits.is_empty() else -1.0, map_diagonal])
	check(mob_hits.size() == 1 and not mob_hits[0].map_wide and mob_hits[0].max_distance == 300.0,
		"a gunner's hit is still range-culled at the player's hearing range")
	hurt_to(c, 0.0)
	var death := sink.filter(func(e: Dictionary) -> bool: return e.name == &"boss_roar")
	check(not death.is_empty() and death.all(func(e: Dictionary) -> bool: return e.map_wide), "the captain's death roar is heard map-wide")
	Sfx.set_audible_range(old_range)
	await teardown(w)


func test_stalking_steps_and_growls_are_heard_map_wide() -> void:
	var w := make_world(null)
	var c := spawn_captain(w, feet_on(80, GROUND), null)
	var sink := record()
	await frames(5 * 60)
	var steps := only(sink, &"boss_step")
	var growls := only(sink, &"boss_growl")
	check(steps.size() >= 3, "the stalking captain's steps are heard (%d in 5 s)" % steps.size())
	check(growls.size() >= 1, "it growls while it stalks (%d in 5 s)" % growls.size())
	check((steps + growls).all(func(e: Dictionary) -> bool: return e.positional and e.map_wide),
		"steps and growls are positional and never range-culled")
	await teardown(w)


func test_main_fight_sounds_are_muffled_through_the_fog() -> void:
	var main := open_main()
	await frames(10)
	var c := _captain_in(main)
	var sink := record()
	c.take_damage(1.0)
	var hits := sink.filter(func(e: Dictionary) -> bool: return e.name == &"hit_dummy" and e.map_wide)
	var hidden := not FogOfWar.point_in_sight(c.centre_global())
	check(hidden, "the captain starts out of the player's sight")
	check(hits.size() == 1 and hits[0].positional and hits[0].muffled and hits[0].bus == Sfx.MUFFLED_BUS,
		"an unseen captain's fight sound is still positional and muffled through the fog")
	main.queue_free()
	Sfx.sink = null
	await frames(2)


# --- drop ---------------------------------------------------------------------------

func test_the_captain_id_card_item() -> void:
	var d := ItemRegistry.get_def(&"captain_id")
	check(d != null, "the captain's ID card is an item")
	if d == null:
		return
	check(d.size == Vector2i(1, 1) and d.weight <= 0.1 and not d.stackable, "it is a light 1x1 card")
	check(d.value >= 350 and d.value <= 450, "it is high-value (%d)" % d.value)
	check(not d.is_armor() and d.heal == 0.0 and GunRegistry.all().all(func(g: GunDef) -> bool: return g.id != d.id),
		"it is a valuable: not armor, a med or a gun")
	check(not Profile.TRADER_STOCK.has(d.id), "the trader never sells it (rare)")
	check(Profile.sell_price(ItemStack.new(d, 1)) == d.value * Profile.SELL_PERCENT / 100, "the trader buys it like any item")
	for t in [LootTable.CRATE, LootTable.MOB_GUN, LootTable.MOB_ARMOR, LootTable.CRAWLER]:
		check(not t.any(func(e: Dictionary) -> bool: return e.id == d.id), "it never rolls from another table")


func test_the_captain_body_always_holds_the_id_card_and_a_high_tier_roll() -> void:
	var high := LootTable.CAPTAIN_HIGH.map(func(e: Dictionary) -> StringName: return e.id)
	var ok_card := true
	var ok_high := true
	for seed in 50:
		var body := LootContainer.captain_body(seed)
		var ids := body.inventory.items().map(func(s: ItemStack) -> StringName: return s.def.id)
		ok_card = ok_card and ids.count(&"captain_id") == 1
		ok_high = ok_high and ids.any(func(id: StringName) -> bool: return high.has(id))
		body.free()
	check(ok_card, "the captain's body always holds exactly one ID card (50 seeds)")
	check(ok_high, "and one guaranteed high-tier roll (50 seeds)")
	check(high.has(&"rifle") and high.has(&"medkit"), "the high-tier table is rifle- and medkit-tier (%s)" % [high])


func test_a_dead_captain_leaves_a_body_with_the_id_card() -> void:
	var w := make_world(null)
	var c := spawn_captain(w, feet_on(80, GROUND), null)
	await frames(2)
	hurt_to(c, 0.0)
	await frames(2)
	var bodies := c.get_children().filter(func(n: Node) -> bool: return n is LootContainer)
	check(c.state == Mob.State.DEAD and bodies.size() == 1, "a dead captain stays down as one lootable body")
	if bodies.size() == 1:
		var ids := (bodies[0] as LootContainer).inventory.items().map(func(s: ItemStack) -> StringName: return s.def.id)
		check(ids.has(&"captain_id"), "its body holds the captain's ID card (%s)" % [ids])
	await teardown(w)


# --- main -----------------------------------------------------------------------------

func _captain_in(main: Node) -> Captain:
	for n in main.get_children():
		if n is Captain:
			return n
	return null


func test_main_spawns_one_captain_in_the_lair() -> void:
	var main := open_main()
	await frames(30)
	var lv: Level = main.get_node("Level")
	var captains := main.get_children().filter(func(n: Node) -> bool: return n is Captain)
	check(captains.size() == 1, "every raid spawns one captain (got %d)" % captains.size())
	if captains.size() == 1:
		var c: Captain = captains[0]
		check(lv.lair_rect.has_point(c.global_position + Vector2(0, -8)), "the captain is in its lair")
		check(c.is_on_floor() and c.state != Mob.State.DEAD and c.phase == 1, "the captain stands on the lair floor in phase 1")
		check(c.target == main.get_node("Player") and c.home_rect == lv.lair_rect and c.vents == lv.vent_spawns,
			"it hunts the player, keeps to its lair and knows the lair's vents")
	main.queue_free()
	await frames(2)


func test_lair_lights_die_in_phase_3() -> void:
	var main := open_main()
	# About 1 raid in 8 (by layout seed) also spawns a stalker, and StalkerDread dims any emergency light within its
	# flicker radius as it roams: a light the stalker passes is not "untouched" by the captain's lights (#235). This
	# check is about the captain alone, so take the stalker out before any frame runs (nothing has dimmed yet).
	var stalker: Node = main.get("stalker")
	var dread: Node = main.get_node_or_null("StalkerDread")
	if dread != null:
		dread.free()
	if stalker != null:
		stalker.free()
	await frames(5)
	var lv: Level = main.get_node("Level")
	var c := _captain_in(main)
	# Pin the captain: LairLights fades by distance to it, and an enraged captain that walks or dashes during the
	# awaited frames (how many physics ticks pass per process frame depends on load) would carry its fade radius over
	# a light that `far` was computed as out of reach of (#235). Its phase logic is driven by take_damage, not physics.
	c.set_physics_process(false)
	c.velocity = Vector2.ZERO
	var lights: Array = main.get_children().filter(func(n: Node) -> bool: return n is PointLight2D)
	var lair := lights.filter(func(l: PointLight2D) -> bool: return lv.lair_rect.has_point(l.global_position))
	var far := lights.filter(func(l: PointLight2D) -> bool:
		return not lv.lair_rect.has_point(l.global_position) and l.global_position.distance_to(c.global_position) > LairLights.FADE_RADIUS)
	check(not lair.is_empty() and lair.all(func(l: PointLight2D) -> bool: return l.enabled), "the lair's emergency lights start on (%d)" % lair.size())
	hurt_to(c, 0.5)
	await frames(2)
	check(lair.all(func(l: PointLight2D) -> bool: return l.enabled), "they stay on in phase 2")
	hurt_to(c, 0.2)
	await frames(2)
	await process_frames(2) # the fade runs in _process
	check(c.phase == 3 and lair.all(func(l: PointLight2D) -> bool: return not l.enabled), "in phase 3 every lair light is off")
	check(far.all(func(l: PointLight2D) -> bool: return l.enabled and l.color == Darkness.EMERGENCY_COLOR),
		"lights elsewhere on the map are untouched (%d)" % far.size())
	# A light near the enraged captain fades: move one next to it.
	check(not far.is_empty(), "there is a light away from the captain to move next to it")
	if not far.is_empty():
		var probe: PointLight2D = far[0]
		probe.global_position = c.global_position + Vector2(LairLights.FADE_RADIUS * 0.25, -60)
		await process_frames(2)
		check(probe.color.v < Darkness.EMERGENCY_COLOR.v * 0.5, "a light near the enraged captain fades (%.2f of %.2f)" % [probe.color.v, Darkness.EMERGENCY_COLOR.v])
	main.queue_free()
	await frames(2)
