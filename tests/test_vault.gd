extends SceneTree
## Headless captain's vault tests (#93): the vault room on every assembled map, its locked door that only a player
## carrying the captain's ID card (bag or secure pouch) can open, the card staying in the inventory, the reachability
## of the vault interior through the door gap and the top-tier crates inside. Run:
## godot --headless --path . -s tests/test_vault.gd. Exits 1 on any failed check.

const Reach := preload("res://tests/level_reach.gd")
const PLAYER_SCENE := preload("res://scenes/player.tscn")
const MOB_SCENE := preload("res://scenes/mob.tscn")
const TILE := 16
const GROUND := 66 # fixed layout's ground storey floor row (feet y = 1056)
const DOOR_COL := 88 # free-standing test door on the open ground storey
const SEEDS := 20
const COMMON := [&"ammo", &"bandage", &"scrap", &"pistol", &"smg", &"cap", &"pants", &"runners", &"vest", &"frag"]

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_the_pool_has_one_valid_vault_room()
	test_every_map_has_one_vault_at_least_3_rooms_from_the_start()
	await test_the_vault_door_is_locked_without_the_card()
	await test_the_card_in_the_bag_opens_it_and_stays()
	await test_the_card_in_the_pouch_opens_it_and_stays()
	await test_a_mob_cannot_open_the_locked_door_and_the_open_door_stays_open()
	test_the_vault_holds_2_or_3_top_tier_crates()
	await test_the_vault_interior_is_reachable_through_its_door()
	print("vault tests: %d checks, %d failed" % [_checks, _failures])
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


func step() -> void:
	await physics_frame
	await process_frame
	await physics_frame


func _level(seed: int) -> Level:
	var l := Level.new()
	l.layout_seed = seed
	root.add_child(l)
	return l


func _room_distances(l: RoomLayout, from: Vector2i) -> Dictionary:
	var adj := {}
	for e in l.edges:
		adj.get_or_add(e[0], []).append(e[1])
		adj.get_or_add(e[1], []).append(e[0])
	# A big room's cells (#118) are one open space: distance 0 between them.
	var members := {}
	for c in l.origins:
		members.get_or_add(l.origins[c], []).append(c)
	var dist := {from: 0}
	var queue: Array[Vector2i] = [from]
	while not queue.is_empty():
		var c: Vector2i = queue.pop_front()
		for n in members.get(l.origins.get(c, c), []):
			if not dist.has(n):
				dist[n] = dist[c]
				queue.push_front(n)
		for n in adj.get(c, []):
			if not dist.has(n):
				dist[n] = dist[c] + 1
				queue.append(n)
	return dist


# --- room and map -------------------------------------------------------------------

func test_the_pool_has_one_valid_vault_room() -> void:
	var vaults := RoomLibrary.load_dir(RoomLibrary.DIR).filter(func(r: RoomChunk) -> bool: return r.has_tag("vault"))
	check(vaults.size() >= 1, "the pool has a vault room (got %d)" % vaults.size())
	for r: RoomChunk in vaults:
		check(r.errors().is_empty(), "vault room %s passes room validation (%s)" % [r.id, r.errors()])
		check(r.cells_of("K").size() == 1 and r.cells_of("T").size() >= 2, "vault room %s has one door and 2+ crate spots" % r.id)
		var notches := 0
		for y in range(1, RoomChunk.H - 1):
			for x in range(1, RoomChunk.W - 1):
				if r.at(x, y) != "#" and r.at(x, y) != "-" and r.at(x - 1, y) == "#" and r.at(x + 1, y) == "#" and r.at(x, y + 1) == "#":
					notches += 1
		check(notches == 0, "vault room %s has no 1-tile floor notch" % r.id)
		var text := "id: v\ntags: vault\ntheme: bridge\n" + "\n".join(r.rows).replace("K", ".")
		check(not RoomChunk.parse(text).errors().is_empty(), "a vault room with no door is reported")


func test_every_map_has_one_vault_at_least_3_rooms_from_the_start() -> void:
	var ok_one := true
	var ok_far := true
	var ok_door := true
	var ok_crates := true
	for seed in SEEDS:
		var l := RoomLayout.assemble(2000 + seed, RoomLibrary.all())
		var vaults := l.roles.keys().filter(func(c: Vector2i) -> bool: return l.roles[c] == "vault")
		ok_one = ok_one and vaults.size() == 1 and l.rooms[vaults[0]].has_tag("vault") and l.vault_cell == vaults[0]
		if vaults.size() != 1:
			continue
		var d: int = _room_distances(l, l.start).get(vaults[0], -1)
		ok_far = ok_far and d >= 3
		var in_room := func(t: Vector2i) -> bool: return Vector2i(t.x / RoomChunk.W, t.y / RoomChunk.H) == vaults[0]
		ok_door = ok_door and l.vault_door.x >= 0 and in_room.call(l.vault_door)
		ok_crates = ok_crates and l.vault_crates.size() in [2, 3] and l.vault_crates.all(in_room)
	check(ok_one, "each of %d seeds has exactly one vault room" % SEEDS)
	check(ok_far, "the vault is at least 3 rooms from the start on every seed")
	check(ok_door, "the vault door sits inside the vault room")
	check(ok_crates, "the vault has 2-3 crate spots inside its room")


# --- the locked door -------------------------------------------------------------------

func feet_on(tile_x: int, floor_row: int) -> Vector2:
	return Vector2(tile_x * TILE + 8, floor_row * TILE)


## Real Level + Player + Looting with a secure pouch, and a vault door 16 px east of the player's feet.
func make_world() -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player"
	player.level_path = NodePath("../Level")
	player.inventory = Inventory.new(10, 6)
	root_node.add_child(player)
	var looting := Looting.new()
	looting.setup(player)
	looting.pouch = Inventory.secure_pouch()
	root_node.add_child(looting)
	root.add_child(root_node)
	player.global_position = feet_on(DOOR_COL - 1, GROUND)
	var door := VaultDoor.new()
	root_node.add_child(door)
	door.global_position = feet_on(DOOR_COL, GROUND)
	await step()
	return {"root": root_node, "player": player, "looting": looting, "door": door}


func teardown(w: Dictionary) -> void:
	var r: Node = w.root
	r.get_parent().remove_child(r)
	r.free()
	Sfx.sink = null
	await frames(1)


func card() -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(&"captain_id"), 1)


func carries_card(inv: Inventory) -> bool:
	return inv.items().any(func(s: ItemStack) -> bool: return s.def.id == &"captain_id")


func test_the_vault_door_is_locked_without_the_card() -> void:
	var w := await make_world()
	var door: VaultDoor = w.door
	var looting: Looting = w.looting
	check(door.is_locked(), "a vault door starts locked")
	check(looting.interact(), "E at a locked vault door is taken (it answers)")
	await frames(24)
	check(not door.target_open and not door.is_open and door.collision_layer == Layers.WORLD, "it stays shut and solid without the card")
	check(door.message_text() == "LOCKED — captain's ID", "it says LOCKED — captain's ID (got '%s')" % door.message_text())
	check(door.message_visible(), "the message is showing")
	await frames(120)
	check(not door.message_visible(), "the message fades after a moment")
	w.player.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"scrap"), 1))
	looting.interact()
	await frames(24)
	check(door.is_locked() and not door.target_open, "other items do not open it")
	await teardown(w)


func test_the_card_in_the_bag_opens_it_and_stays() -> void:
	var w := await make_world()
	var door: VaultDoor = w.door
	w.player.inventory.auto_place(card())
	check(w.looting.interact(), "E with the card in the bag is taken")
	await frames(24)
	check(door.is_open and not door.is_locked() and door.collision_layer == 0, "the door opens and stops colliding")
	check(not door.message_visible(), "no locked message when it opens")
	check(carries_card(w.player.inventory), "the card is still in the bag after opening")
	await teardown(w)


func test_the_card_in_the_pouch_opens_it_and_stays() -> void:
	var w := await make_world()
	var door: VaultDoor = w.door
	w.looting.pouch.auto_place(card())
	w.looting.interact()
	await frames(24)
	check(door.is_open and door.collision_layer == 0, "the card in the secure pouch opens it")
	check(carries_card(w.looting.pouch) and not carries_card(w.player.inventory), "the card is still in the pouch after opening")
	await teardown(w)


func test_a_mob_cannot_open_the_locked_door_and_the_open_door_stays_open() -> void:
	var w := await make_world()
	var door: VaultDoor = w.door
	var m: Mob = MOB_SCENE.instantiate()
	w.root.add_child(m)
	m.global_position = feet_on(DOOR_COL - 3, GROUND)
	door.open(m)
	door.toggle(m)
	await frames(24)
	check(not door.target_open and door.is_locked(), "a mob cannot open a locked vault door")
	w.player.inventory.auto_place(card())
	w.looting.interact()
	await frames(24)
	w.looting.interact()
	await frames(24)
	check(door.is_open and door.target_open, "an opened vault door stays open on a second E")
	door.toggle(m)
	await frames(24)
	check(door.is_open, "nothing closes it again")
	await teardown(w)


# --- crates -------------------------------------------------------------------------

func test_the_vault_holds_2_or_3_top_tier_crates() -> void:
	var high: Array = LootTable.VAULT.map(func(e: Dictionary) -> StringName: return e.id)
	check(COMMON.all(func(id: StringName) -> bool: return not high.has(id)), "the vault table has none of the common crate items")
	var counts_ok := true
	var tier_ok := true
	var full_ok := true
	var at_ok := true
	for seed in 8:
		var lv := _level(3000 + seed)
		var looting := Looting.new()
		var crates := looting.spawn_vault_crates(lv)
		counts_ok = counts_ok and crates.size() in [2, 3] and lv.vault_crate_spawns.size() == crates.size()
		for c in crates:
			var items := c.inventory.items()
			full_ok = full_ok and items.size() >= 2
			tier_ok = tier_ok and items.all(func(s: ItemStack) -> bool: return high.has(s.def.id))
			at_ok = at_ok and lv.vault_rect.has_point(c.global_position - Vector2(0, 1)) and c.kind == LootContainer.Kind.CRATE
		lv.free()
		looting.free()
	check(counts_ok, "each vault has 2-3 crates, one per vault crate spot")
	check(full_ok, "each vault crate holds at least 2 stacks")
	check(tier_ok, "every stack in a vault crate comes from the top-tier table")
	check(at_ok, "the crates stand inside the vault room")


# --- reachability ------------------------------------------------------------------------

func test_the_vault_interior_is_reachable_through_its_door() -> void:
	var full := await Reach.measure_jump(self, Player.OVERLOAD_WEIGHT)
	var ok := true
	var door_ok := true
	for seed in SEEDS:
		var lv := _level(4000 + seed)
		var model := Reach.new(lv)
		model.use_profile(full, true)
		var reach := model.flood(Reach.cell_of(lv.player_spawn))
		door_ok = door_ok and lv.has_vault() and reach.has(Reach.cell_of(lv.vault_door_spawn))
		for p in lv.vault_crate_spawns:
			ok = ok and reach.has(Reach.cell_of(p))
		if not (ok and door_ok):
			printerr("seed %d: vault not reachable (door %s, crates %s)" % [4000 + seed, lv.vault_door_spawn, lv.vault_crate_spawns])
		lv.free()
	check(door_ok, "the vault entrance is reachable from the start on %d seeds" % SEEDS)
	check(ok, "the vault crates are reachable once the door gap counts as open")
