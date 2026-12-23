extends SceneTree
## Headless MobSpawner tests (#490) against real seeded Levels: spawn_regular roster/order/positions, loot seed offsets
## and server/single-player parity, guided weaken, target registration, spawn_captain / spawn_stalker / spawn_surge. Run:
## godot --headless --path . -s tests/test_mob_spawner.gd
## Exits 1 on any failure.

const PLAYER_SCENE := preload("res://scenes/player.tscn")

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	var full := await find_full_level()
	if full != null:
		await test_regular_roster(full)
		await test_loot_seeds_and_parity(full)
		await test_guided(full)
		await test_targets(full)
		await test_captain_lair(full)
		await test_stalker(full)
		await test_surge(full)
		full.free()
	await test_captain_no_lair()
	await process_frame
	print("mob spawner tests: %d checks, %d failed" % [_checks, _failures])
	Sfx.sink = null
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func lists_full(l: Level) -> bool:
	return (not l.mob_spawns.is_empty() and not l.crawler_spawns.is_empty() and not l.scav_spawns.is_empty()
		and not l.spitter_spawns.is_empty() and not l.brute_spawns.is_empty() and not l.swarm_spawns.is_empty()
		and not l.moth_spawns.is_empty() and l.has_lair())


## Deterministic search: the first seed (1..) whose assembled Level has every marker list non-empty and a lair.
func find_full_level() -> Level:
	for s in range(1, 200):
		var lv := Level.new()
		lv.layout_seed = s
		root.add_child(lv)
		await process_frame
		if lists_full(lv):
			check(true, "found seed %d with every marker list non-empty and a lair" % s)
			return lv
		lv.free()
		await process_frame
	check(false, "found a seed with every marker list non-empty and a lair")
	return null


func make_arena() -> Node2D:
	var n := Node2D.new()
	root.add_child(n)
	return n


func make_players(n: int, arena: Node) -> Array[Player]:
	var out: Array[Player] = []
	for i in n:
		var p: Player = PLAYER_SCENE.instantiate()
		p.set_physics_process(false)
		arena.add_child(p)
		out.append(p)
	return out


func free_arena(a: Node) -> void:
	a.free()


func expected_count(l: Level) -> int:
	var n := l.mob_spawns.size() + l.crawler_spawns.size() + l.scav_spawns.size() + l.spitter_spawns.size() + l.brute_spawns.size() + l.moth_spawns.size()
	for s in l.swarm_sizes:
		n += s
	return n


func test_regular_roster(l: Level) -> void:
	var a := make_arena()
	var mobs := MobSpawner.spawn_regular(a, l, [] as Array[Player])
	check(mobs.size() == expected_count(l), "spawn_regular returns one mob per marker plus swarm sizes (%d)" % mobs.size())
	check(l.swarm_spawns.size() == l.swarm_sizes.size(), "swarm_spawns and swarm_sizes line up")
	var i := 0
	var ok := true
	var kinds: Array = []
	var gunner_probe: Node = MobSpawner.MOB_SCENE.instantiate()
	var gunner_script: Script = gunner_probe.get_script()
	gunner_probe.free()
	for k in l.mob_spawns.size():
		ok = ok and is_instance_of(mobs[i], Mob) and mobs[i].get_script() == gunner_script and mobs[i].global_position == l.mob_spawns[k]
		i += 1
	check(ok, "gunners come first, each at its marker")
	ok = true
	for k in l.crawler_spawns.size():
		ok = ok and mobs[i] is Crawler and mobs[i].global_position == l.crawler_spawns[k]
		i += 1
	check(ok, "crawlers next, each at its marker")
	ok = true
	for k in l.scav_spawns.size():
		ok = ok and mobs[i] is Scavenger and mobs[i].global_position == l.scav_spawns[k]
		i += 1
	check(ok, "scavengers next, each at its marker")
	ok = true
	for k in l.spitter_spawns.size():
		ok = ok and mobs[i] is Spitter and mobs[i].global_position == l.spitter_spawns[k]
		i += 1
	check(ok, "spitters next, each at its marker")
	ok = true
	for k in l.brute_spawns.size():
		ok = ok and mobs[i] is Brute and mobs[i].global_position == l.brute_spawns[k]
		i += 1
	check(ok, "brutes next, each at its marker")
	ok = true
	for k in l.swarm_spawns.size():
		var members := 0
		for m in l.swarm_sizes[k]:
			var c := mobs[i]
			ok = ok and c is Crawler and absf(c.global_position.y - l.swarm_spawns[k].y) < 0.01 and absf(c.global_position.x - l.swarm_spawns[k].x) <= 6.0
			i += 1
			members += 1
		ok = ok and members == l.swarm_sizes[k]
	check(ok, "swarm packs follow, each pack's size at its marker")
	ok = true
	for k in l.moth_spawns.size():
		ok = ok and mobs[i] is VentMoth and mobs[i].global_position == l.moth_spawns[k]
		i += 1
	check(ok and i == mobs.size(), "vent moths last, each at its marker")
	ok = true
	for m in mobs:
		ok = ok and m.get_parent() == a
	check(ok, "every mob is a child of parent")
	free_arena(a)


## Seeds of the mobs in spawn order, split per kind via the documented offsets.
func test_loot_seeds_and_parity(l: Level) -> void:
	var a := make_arena()
	var mobs := MobSpawner.spawn_regular(a, l, [] as Array[Player])
	var i := 0
	var ok := true
	for k in l.mob_spawns.size():
		ok = ok and mobs[i].loot_seed == LootTable.seed_for(l.loot_seed, 100 + k)
		i += 1
	check(ok, "gunner loot seed is seed_for(level seed, 100 + i)")
	ok = true
	for k in l.crawler_spawns.size():
		ok = ok and mobs[i].loot_seed == LootTable.seed_for(l.loot_seed, 200 + k)
		i += 1
	check(ok, "crawler loot seed is 200 + i")
	ok = true
	for k in l.scav_spawns.size():
		ok = ok and mobs[i].loot_seed == LootTable.seed_for(l.loot_seed, 400 + k)
		i += 1
	check(ok, "scavenger loot seed is 400 + i")
	ok = true
	for k in l.spitter_spawns.size():
		ok = ok and mobs[i].loot_seed == LootTable.seed_for(l.loot_seed, 600 + k)
		i += 1
	check(ok, "spitter loot seed is 600 + i")
	ok = true
	for k in l.brute_spawns.size():
		ok = ok and mobs[i].loot_seed == LootTable.seed_for(l.loot_seed, 700 + k)
		i += 1
	check(ok, "brute loot seed is 700 + i")
	ok = true
	for k in l.swarm_spawns.size():
		for m in l.swarm_sizes[k]:
			ok = ok and mobs[i].loot_seed == LootTable.seed_for(l.loot_seed, 800 + k * RoomLayout.SWARM_MAX + m)
			i += 1
	check(ok, "swarm member loot seed is 800 + pack * SWARM_MAX + member")
	var first: Array[int] = []
	for m in mobs:
		first.append(m.loot_seed)
	free_arena(a)
	var b := make_arena()
	var avatars := make_players(2, b)
	var again := MobSpawner.spawn_regular(b, l, avatars)
	var same := again.size() == first.size()
	for k in mini(again.size(), first.size()):
		same = same and again[k].loot_seed == first[k]
	check(same, "the same level spawned twice (with and without avatars) gives identical loot seeds")
	free_arena(b)


func test_guided(l: Level) -> void:
	var a := make_arena()
	var mobs := MobSpawner.spawn_regular(a, l, [] as Array[Player], true)
	var ok := true
	for k in l.mob_spawns.size():
		var m: Mob = mobs[k]
		ok = ok and m.max_hp == GuidedRaid.MOB_HP and m.bullet_damage == GuidedRaid.MOB_DAMAGE and m.burst_cooldown == GuidedRaid.MOB_BURST_COOLDOWN
	check(ok, "guided weakens gunners (HP, damage, cooldown)")
	var plain := make_arena()
	var base := MobSpawner.spawn_regular(plain, l, [] as Array[Player], false)
	var normal_gunner: Mob = base[0]
	check(normal_gunner.max_hp != GuidedRaid.MOB_HP or normal_gunner.bullet_damage != GuidedRaid.MOB_DAMAGE, "unguided gunners keep their normal stats")
	var same := mobs.size() == base.size()
	for k in range(l.mob_spawns.size(), mini(mobs.size(), base.size())):
		same = same and mobs[k].max_hp == base[k].max_hp and mobs[k].bullet_damage == base[k].bullet_damage and mobs[k].burst_cooldown == base[k].burst_cooldown
	check(same, "guided leaves every other kind untouched")
	free_arena(a)
	free_arena(plain)


func test_targets(l: Level) -> void:
	var a := make_arena()
	var avatars := make_players(2, a)
	var mobs := MobSpawner.spawn_regular(a, l, avatars)
	var ok := true
	for m in mobs:
		ok = ok and m.targets.has(avatars[0]) and m.targets.has(avatars[1])
	check(ok and not mobs.is_empty(), "every avatar is a target of every spawned mob (swarm members included)")
	free_arena(a)
	var e := make_arena()
	var none := MobSpawner.spawn_regular(e, l, [] as Array[Player])
	ok = none.size() == expected_count(l)
	for m in none:
		ok = ok and m.targets.is_empty()
	check(ok, "an empty avatars list spawns the full roster with no targets (swarm first avatar null-safe)")
	free_arena(e)


func test_captain_lair(l: Level) -> void:
	var a := make_arena()
	var avatars := make_players(1, a)
	var cap := MobSpawner.spawn_captain(a, l, avatars)
	check(cap != null, "spawn_captain returns a captain on a lair level")
	if cap != null:
		check(cap.home_rect == l.lair_rect, "captain home_rect is the lair rect")
		check(cap.vents == l.vent_spawns, "captain vents are the level's vent spawns")
		check(cap.global_position == l.boss_spawn, "captain stands at boss_spawn")
		check(cap.get_parent() == a, "captain is a child of parent")
		check(cap.loot_seed == LootTable.seed_for(l.loot_seed, 300), "captain loot seed is 300")
		check(cap.targets.has(avatars[0]), "captain targets the avatar")
	free_arena(a)


func test_captain_no_lair() -> void:
	var lv := Level.fixed()
	root.add_child(lv)
	await process_frame
	check(not lv.has_lair(), "the fixed layout has no lair")
	var a := make_arena()
	check(MobSpawner.spawn_captain(a, lv, [] as Array[Player]) == null, "spawn_captain returns null with no lair")
	check(a.get_child_count() == 0, "no lair spawns nothing")
	free_arena(a)
	lv.free()


func test_stalker(l: Level) -> void:
	var a := make_arena()
	var avatars := make_players(1, a)
	var expected: Variant = Stalker.spawn_for(l, Stalker.forced())
	var st := MobSpawner.spawn_stalker(a, l, avatars)
	if expected == null:
		check(st == null, "spawn_stalker returns null when Stalker.spawn_for says none")
	else:
		check(st != null and st.global_position == expected and st.targets.has(avatars[0]), "spawn_stalker spawns at the spawn_for spot and registers the avatar")
	# a seed that does not roll gives null (deterministic search, forced() is false in a plain run)
	if not Stalker.forced():
		var none_seed := -1
		for s in range(1, 200):
			if not Stalker.rolls(s):
				none_seed = s
				break
		check(none_seed > 0, "found a seed that does not roll a stalker")
		var lv := Level.new()
		lv.layout_seed = none_seed
		root.add_child(lv)
		await process_frame
		var b := make_arena()
		check(MobSpawner.spawn_stalker(b, lv, [] as Array[Player]) == null, "spawn_stalker returns null on a non-rolling seed")
		free_arena(b)
		lv.free()
		var rolling := -1
		for s in range(1, 400):
			if Stalker.rolls(s):
				rolling = s
				break
		check(rolling > 0, "found a seed that rolls a stalker")
		var lv2 := Level.new()
		lv2.layout_seed = rolling
		root.add_child(lv2)
		await process_frame
		var c := make_arena()
		var want: Variant = Stalker.spawn_for(lv2)
		var got := MobSpawner.spawn_stalker(c, lv2, [] as Array[Player])
		check((want == null) == (got == null) and (got == null or got.global_position == want), "spawn_stalker matches spawn_for on a rolling seed")
		free_arena(c)
		lv2.free()
	free_arena(a)


func test_surge(l: Level) -> void:
	var a := make_arena()
	var avatars := make_players(1, a)
	var pos: Array = [Vector2(500, 500), Vector2(600, 520), Vector2(700, 540)]
	var out := MobSpawner.spawn_surge(a, l, pos, avatars)
	var ok := out.size() == pos.size()
	for i in out.size():
		ok = ok and out[i] is Crawler and out[i].global_position == pos[i] and out[i].loot_seed == LootTable.seed_for(l.loot_seed, 500 + i) and out[i].targets.has(avatars[0])
	check(ok, "spawn_surge spawns one crawler per position with loot seed 500 + i and the avatar as target")
	check(MobSpawner.spawn_surge(a, l, [], avatars).is_empty(), "no positions spawns nothing")
	free_arena(a)
