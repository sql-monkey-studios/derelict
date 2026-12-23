extends SceneTree
## Headless raid intent tests (#259, docs/design.md "Networking" N3a, plan #36 W4.2 and W4.3). Two offline players,
## each with its own Looting session (the intent actor), bag, pouch and cursor hand, beside crates and doors on a real
## Level. Out-of-reach, not-owned, duplicate-id, double-applied and malformed intents are rejected and leave every
## inventory unchanged; a hand-written version-2 save loads with its stash, loadout and pouch and re-saves as version 3.
## A started WEAR closes the bag and a refused one leaves it open and uncounted as a rejection (#434).
## Run: godot --headless --path . -s tests/test_raid_intents.gd. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const TILE := 16
const GROUND := 66 # ground storey floor row (feet y = 1056)
const DOOR_COL := 88 # a free-standing door on the open ground storey (test_doors' spot), x 1408..1424
const V2_FIXTURE := "res://tests/data/profile_v2.json"
const TMP_PROFILE := "user://test_raid_intents_profile.json"
const TMP_FRESH := "user://test_raid_intents_fresh.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_out_of_reach_intents_are_rejected()
	await test_not_owned_intents_are_rejected()
	await test_non_armor_wear_and_foreign_hand_are_rejected()
	await test_wear_held_needs_armor_for_that_slot()
	await test_wear_held_from_the_pouch_starts_the_swap()
	await test_wear_held_from_the_pouch_needs_the_bag_open()
	await test_wear_from_the_pouch_starts_the_swap()
	await test_a_started_swap_closes_the_bag_and_a_refused_one_keeps_it_open()
	await test_duplicate_ids_are_rejected()
	await test_double_applied_intents_are_rejected()
	await test_malformed_intents_are_rejected()
	await test_the_offline_session_goes_through_intents()
	test_item_ids_are_unique_and_not_saved()
	test_v2_save_loads_and_resaves_as_v3()
	Sfx.sink = null
	print("raid intent tests: %d checks, %d failed" % [_checks, _failures])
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


func feet_on(tile_x: int) -> Vector2:
	return Vector2(tile_x * TILE + 8, GROUND * TILE)


func stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


## One offline player with its own Looting session, pouch and hand.
func add_actor(root_node: Node2D, label: String, at: Vector2) -> Looting:
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player" + label
	player.level_path = NodePath("../Level")
	player.inventory = Inventory.new(10, 6)
	root_node.add_child(player)
	player.global_position = at
	var looting := Looting.new()
	looting.name = "Looting" + label
	looting.setup(player)
	looting.pouch = Inventory.secure_pouch(4, 3)
	looting.hold = StackCursor.new()
	root_node.add_child(looting)
	return looting


func add_crate(w: Dictionary, at: Vector2) -> LootContainer:
	var c := LootContainer.new() # empty: the test fills it
	w.root.add_child(c)
	c.global_position = at
	return c


func add_door(w: Dictionary, col: int) -> Door:
	var d := Door.new()
	w.root.add_child(d)
	d.global_position = feet_on(col)
	return d


## Actor A stands 20 px from a door at DOOR_COL with two crates in reach (near, other) and one far one; actor B stands
## 60 px west with its own crate (b_crate), out of A's reach.
func make_world() -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	root.add_child(root_node)
	var a_at := Vector2(DOOR_COL * TILE + 8 - 20, GROUND * TILE)
	var a := add_actor(root_node, "A", a_at)
	var b := add_actor(root_node, "B", a_at + Vector2(-60, 0))
	var w := {"root": root_node, "level": level, "a": a, "b": b}
	w.near = add_crate(w, a_at + Vector2(-8, 0))
	w.other = add_crate(w, a_at + Vector2(6, 0))
	w.far = add_crate(w, a_at + Vector2(-200, 0))
	w.b_crate = add_crate(w, a_at + Vector2(-60, 0))
	w.door = add_door(w, DOOR_COL)
	w.far_door = add_door(w, DOOR_COL - 18)
	(w.near as LootContainer).inventory.place(stack(&"medkit"), Vector2i(0, 0))
	(w.near as LootContainer).inventory.place(stack(&"ammo", 30), Vector2i(2, 0))
	(w.other as LootContainer).inventory.place(stack(&"smg"), Vector2i(0, 0))
	(w.far as LootContainer).inventory.place(stack(&"pistol"), Vector2i(0, 0))
	(w.b_crate as LootContainer).inventory.place(stack(&"frag"), Vector2i(0, 0))
	a.player.inventory.place(stack(&"bandage"), Vector2i(0, 0))
	a.player.inventory.place(stack(&"pistol"), Vector2i(4, 0))
	a.pouch.place(stack(&"battery", 2), Vector2i(0, 0))
	b.player.inventory.place(stack(&"scrap"), Vector2i(0, 0))
	b.pouch.place(stack(&"medkit"), Vector2i(0, 0))
	await frames(2)
	return w


func teardown(w: Dictionary) -> void:
	var r: Node = w.root
	if r.get_parent() != null:
		r.get_parent().remove_child(r)
	r.free()
	Sfx.sink = null
	await frames(1)


func rows(inv: Inventory) -> Array:
	var out := []
	for s in inv.items():
		out.append("%d:%s:%d:%s:%s" % [s.uid, s.def.id, s.count, s.pos, s.rotated])
	out.sort()
	return out


func hand(l: Looting) -> String:
	var h := l.hold.held if l.hold != null else null
	return "" if h == null else "%d:%s:%d" % [h.uid, h.def.id, h.count]


## Every inventory in the world (both bags, pouches and hands, every container and pile), as one comparable string.
func snapshot(w: Dictionary) -> String:
	var d := {}
	for l: Looting in [w.a, w.b]:
		d[str(l.name) + ".bag"] = rows(l.player.inventory)
		d[str(l.name) + ".pouch"] = rows(l.pouch)
		d[str(l.name) + ".hand"] = hand(l)
	for n in get_nodes_in_group(LootContainer.GROUP):
		var c := n as LootContainer
		if (w.root as Node).is_ancestor_of(c):
			d["c%d" % c.uid] = rows(c.inventory)
	var keys := d.keys()
	keys.sort()
	var out := ""
	for k in keys:
		out += "%s=%s\n" % [k, d[k]]
	return out


## Applies `intent` for `l` and checks it is rejected for `why` with nothing changed anywhere and the rejection counted.
func expect_rejected(w: Dictionary, l: Looting, intent: Variant, why: StringName, msg: String) -> void:
	var before := snapshot(w)
	var rejected := l.intents_rejected
	var ok := RaidIntents.apply(l, intent)
	check(not ok and l.last_rejection == why and l.intents_rejected == rejected + 1,
		"%s: rejected as %s (got %s, %s)" % [msg, why, ok, l.last_rejection])
	check(snapshot(w) == before, msg + ": every inventory unchanged")


func open_intent(c: LootContainer) -> Dictionary:
	return {"action": RaidIntents.OPEN, "container": c.uid}


func item_intent(action: StringName, s: ItemStack, from: StringName) -> Dictionary:
	return {"action": action, "item": s.uid, "from": from}


# --- W4.2 -------------------------------------------------------------------------

func test_out_of_reach_intents_are_rejected() -> void:
	var w := await make_world()
	var a: Looting = w.a
	var far: LootContainer = w.far
	var near: LootContainer = w.near
	expect_rejected(w, a, open_intent(far), RaidIntents.REACH, "opening a crate 200 px away")
	check(not a.is_open(), "the far crate did not open")
	expect_rejected(w, a, open_intent(w.b_crate), RaidIntents.REACH, "opening B's crate 60 px away")
	var far_door: Door = w.far_door
	expect_rejected(w, a, {"action": RaidIntents.DOOR, "door": far_door.uid, "open": true}, RaidIntents.REACH,
		"opening a door 268 px away")
	check(not far_door.target_open, "the far door stays shut")
	# A container that leaves reach is out of reach for item intents at once, before the tick closes it.
	check(RaidIntents.apply(a, open_intent(near)) and a.current == near, "fixture: the near crate opens")
	near.global_position += Vector2(-60, 0)
	var med := near.inventory.item_at(Vector2i(0, 0))
	expect_rejected(w, a, item_intent(RaidIntents.TRANSFER, med, RaidIntents.GRID_CONTAINER), RaidIntents.REACH,
		"taking from a crate that moved out of reach")
	var bandage := a.player.inventory.item_at(Vector2i(0, 0))
	expect_rejected(w, a, item_intent(RaidIntents.TRANSFER, bandage, RaidIntents.GRID_BAG), RaidIntents.REACH,
		"putting into a crate that moved out of reach")
	expect_rejected(w, a, {"action": RaidIntents.CELL, "grid": RaidIntents.GRID_CONTAINER, "cell": Vector2i(0, 0),
		"right": false, "item": med.uid, "held": 0}, RaidIntents.REACH, "a cursor click on a crate out of reach")
	# The pouch is out of reach while the bag is shut.
	var battery := a.pouch.item_at(Vector2i(0, 0))
	expect_rejected(w, a, {"action": RaidIntents.CELL, "grid": RaidIntents.GRID_POUCH, "cell": Vector2i(0, 0),
		"right": false, "item": battery.uid, "held": 0}, RaidIntents.REACH, "a cursor click on the pouch with the bag shut")
	await teardown(w)


func test_not_owned_intents_are_rejected() -> void:
	var w := await make_world()
	var a: Looting = w.a
	var b: Looting = w.b
	var near: LootContainer = w.near
	var other: LootContainer = w.other
	var b_crate: LootContainer = w.b_crate
	check(RaidIntents.apply(b, open_intent(b_crate)), "fixture: B opens its own crate")
	check(RaidIntents.apply(a, open_intent(near)), "fixture: A opens the near crate")
	var scrap := b.player.inventory.item_at(Vector2i(0, 0))
	var b_med := b.pouch.item_at(Vector2i(0, 0))
	var smg := other.inventory.item_at(Vector2i(0, 0))
	var frag := b_crate.inventory.item_at(Vector2i(0, 0))
	expect_rejected(w, a, item_intent(RaidIntents.TRANSFER, scrap, RaidIntents.GRID_BAG), RaidIntents.NOT_OWNED,
		"A taking a stack from B's bag")
	expect_rejected(w, a, item_intent(RaidIntents.TRANSFER, smg, RaidIntents.GRID_CONTAINER), RaidIntents.NOT_OWNED,
		"A taking from a crate in reach it has not opened")
	expect_rejected(w, a, item_intent(RaidIntents.TRANSFER, frag, RaidIntents.GRID_CONTAINER), RaidIntents.NOT_OWNED,
		"A taking from the crate B has open")
	expect_rejected(w, a, item_intent(RaidIntents.TRANSFER, scrap, &"stash"), RaidIntents.NOT_OWNED,
		"a grid name that is not one of A's")
	check(not a.transfer(scrap), "Looting.transfer of a stack in B's bag returns false")
	a.close()
	check(RaidIntents.apply(a, {"action": RaidIntents.BAG, "open": true}), "fixture: A opens its bag")
	expect_rejected(w, a, item_intent(RaidIntents.BAG_MOVE, scrap, RaidIntents.GRID_BAG), RaidIntents.NOT_OWNED,
		"A moving B's bag stack to its pouch")
	expect_rejected(w, a, item_intent(RaidIntents.BAG_MOVE, b_med, RaidIntents.GRID_POUCH), RaidIntents.NOT_OWNED,
		"A moving B's pouch stack")
	expect_rejected(w, a, item_intent(RaidIntents.DROP, b_med, RaidIntents.GRID_POUCH), RaidIntents.NOT_OWNED,
		"A dropping B's pouch stack")
	expect_rejected(w, a, item_intent(RaidIntents.DROP, scrap, RaidIntents.GRID_CONTAINER), RaidIntents.NOT_OWNED,
		"dropping from a container is not a bag action")
	expect_rejected(w, a, item_intent(RaidIntents.WEAR, scrap, RaidIntents.GRID_BAG), RaidIntents.NOT_OWNED,
		"A wearing a stack from B's bag")
	expect_rejected(w, a, {"action": RaidIntents.CELL, "grid": RaidIntents.GRID_BAG, "cell": Vector2i(0, 0),
		"right": false, "item": scrap.uid, "held": 0}, RaidIntents.STATE, "a click naming B's stack on A's own cell")
	check(scrap.owner_inventory == b.player.inventory and b_med.owner_inventory == b.pouch, "B's stacks stay with B")
	check(not a.hold_click(StackCursor.new(), b.player.inventory, Vector2i(0, 0), false),
		"Looting.hold_click with another hand on B's bag returns false")
	check(not a.hold_click(a.hold, b.player.inventory, Vector2i(0, 0), false) and a.last_rejection == RaidIntents.NOT_OWNED,
		"Looting.hold_click on B's bag is rejected as not owned")
	await teardown(w)


func test_non_armor_wear_and_foreign_hand_are_rejected() -> void:
	var w := await make_world()
	var a: Looting = w.a
	check(RaidIntents.apply(a, {"action": RaidIntents.BAG, "open": true}), "fixture: A opens its bag")
	var bandage := a.player.inventory.item_at(Vector2i(0, 0))
	expect_rejected(w, a, item_intent(RaidIntents.WEAR, bandage, RaidIntents.GRID_BAG), RaidIntents.NOT_WEARABLE,
		"wearing a medkit stack")
	var vest := stack(&"vest")
	check(a.player.inventory.auto_place(vest), "fixture: A holds a vest")
	var applied := a.intents_applied
	a.player.armor = ArmorSet.new() # the bare test player has none
	var wore := RaidIntents.apply(a, item_intent(RaidIntents.WEAR, vest, RaidIntents.GRID_BAG))
	check(wore and a.intents_applied == applied + 1,
		"wearing real armor is still accepted")
	var foreign := StackCursor.new()
	var rejected := a.intents_rejected
	check(not a.hold_click(foreign, a.player.inventory, Vector2i(0, 0), false) and a.hold != foreign and a.hold_paint(foreign, [], false) == false,
		"a foreign cursor is not the hand and is refused")
	var fresh := Looting.new()
	check(not fresh.hold_click(foreign, a.player.inventory, Vector2i(0, 0), false) and fresh.hold == null,
		"a session with no registered hand does not adopt the first cursor that arrives")
	fresh.register_hand(foreign)
	check(fresh.hold == foreign, "the owner registers the hand explicitly")
	fresh.free()
	check(a.intents_rejected == rejected, "refusing a foreign hand is not an intent")
	await teardown(w)


func test_wear_held_needs_armor_for_that_slot() -> void: # #309
	var w := await make_world()
	var a: Looting = w.a
	a.player.armor = ArmorSet.new()
	check(RaidIntents.apply(a, {"action": RaidIntents.BAG, "open": true}), "fixture: A opens its bag")
	var vest := stack(&"vest")
	check(a.player.inventory.auto_place(vest), "fixture: A holds a vest")
	var bandage := a.player.inventory.item_at(Vector2i(0, 0))
	var wh := func(held: ItemStack, slot: StringName) -> Dictionary:
		return {"action": RaidIntents.WEAR_HELD, "held": held.uid, "slot": slot}
	expect_rejected(w, a, wh.call(vest, &"chest"), RaidIntents.STATE, "an empty hand")
	check(a.hold.left(a.player.inventory, vest.pos), "fixture: the vest is in the hand")
	expect_rejected(w, a, wh.call(vest, &"head"), RaidIntents.NOT_WEARABLE, "a chest piece on the head slot")
	expect_rejected(w, a, wh.call(bandage, &"chest"), RaidIntents.STATE, "naming a stack that is not the one in hand")
	check(a.wear_held(a.hold, &"chest") and a.player.equipping, "the right slot starts the timed swap")
	check(not a.hold.is_holding() and vest.owner_inventory == a.player.inventory, "the hand put the vest back in the bag")
	await teardown(w)


func test_wear_held_from_the_pouch_starts_the_swap() -> void: # #409
	var w := await make_world()
	var a: Looting = w.a
	a.player.armor = ArmorSet.new()
	check(RaidIntents.apply(a, {"action": RaidIntents.BAG, "open": true}), "fixture: A opens its bag")
	var vest := stack(&"vest")
	check(a.pouch.auto_place(vest), "fixture: A's pouch holds a vest")
	var wh := func(held: ItemStack, slot: StringName) -> Dictionary:
		return {"action": RaidIntents.WEAR_HELD, "held": held.uid, "slot": slot}
	check(a.hold.left(a.pouch, vest.pos) and a.hold.held == vest, "fixture: the pouch vest is in the hand")
	expect_rejected(w, a, wh.call(vest, &"head"), RaidIntents.NOT_WEARABLE, "pouch armor on the wrong slot")
	check(not a.player.equipping, "the wrong slot starts no swap")
	check(a.wear_held(a.hold, &"chest") and a.player.equipping, "pouch armor on its slot starts the timed swap")
	check(not a.hold.is_holding() and vest.owner_inventory == a.pouch, "the hand put the vest back in the pouch")
	await teardown(w)


func test_wear_held_from_the_pouch_needs_the_bag_open() -> void: # #409
	var w := await make_world()
	var c: Looting = w.a
	c.player.armor = ArmorSet.new()
	var vest2 := stack(&"vest")
	check(c.pouch.auto_place(vest2), "fixture: the pouch holds a vest")
	check(c.hold.left(c.pouch, vest2.pos) and c.hold.held == vest2, "fixture: the vest is in the hand")
	expect_rejected(w, c, {"action": RaidIntents.WEAR_HELD, "held": vest2.uid, "slot": &"chest"}, RaidIntents.STATE,
		"with the bag closed nothing equips")
	check(not c.player.equipping, "no swap started")
	await teardown(w)


func test_wear_from_the_pouch_starts_the_swap() -> void: # #409
	var w := await make_world()
	var a: Looting = w.a
	a.player.armor = ArmorSet.new()
	check(RaidIntents.apply(a, {"action": RaidIntents.BAG, "open": true}), "fixture: A opens its bag")
	var vest := stack(&"vest")
	check(a.pouch.auto_place(vest), "fixture: A's pouch holds a vest")
	check(RaidIntents.apply(a, item_intent(RaidIntents.WEAR, vest, RaidIntents.GRID_POUCH)) and a.player.equipping,
		"WEAR from the pouch starts the timed swap")
	check(vest.owner_inventory == a.pouch, "the vest stays in the pouch until the swap completes")
	await teardown(w)


func test_a_started_swap_closes_the_bag_and_a_refused_one_keeps_it_open() -> void: # #434
	var w := await make_world()
	var a: Looting = w.a
	a.player.armor = ArmorSet.new()
	var vest := stack(&"vest")
	var cap := stack(&"cap")
	check(a.player.inventory.auto_place(vest) and a.player.inventory.auto_place(cap),
		"fixture: A holds a vest and a cap")
	check(RaidIntents.apply(a, {"action": RaidIntents.BAG, "open": true}), "fixture: A opens its bag")
	check(RaidIntents.apply(a, item_intent(RaidIntents.WEAR, vest, RaidIntents.GRID_BAG)) and a.player.equipping,
		"the vest swap starts")
	check(not a.bag_open, "a started swap closes the bag")
	check(RaidIntents.apply(a, {"action": RaidIntents.BAG, "open": true}), "fixture: A opens its bag again")
	# can_equip ignores busy, so only start_equip refuses the cap swap, and only because the vest swap is running
	check(a.player.equipping and a.player.can_equip(cap), "fixture: the cap swap is refused only by busy equipping")
	var rejected := a.intents_rejected
	var applied := RaidIntents.apply(a, item_intent(RaidIntents.WEAR, cap, RaidIntents.GRID_BAG))
	check(not applied and a.bag_open, "a refused swap leaves the bag open")
	check(a.intents_rejected == rejected, "the refusal came from start_equip, not from validate")
	await teardown(w)


func test_duplicate_ids_are_rejected() -> void:
	var w := await make_world()
	var a: Looting = w.a
	var near: LootContainer = w.near
	check(RaidIntents.apply(a, open_intent(near)), "fixture: A opens the near crate")
	var med := near.inventory.item_at(Vector2i(0, 0))
	var bandage := a.player.inventory.item_at(Vector2i(0, 0))
	med.uid = bandage.uid # a duplicated id: two live stacks claim one instance
	expect_rejected(w, a, item_intent(RaidIntents.TRANSFER, med, RaidIntents.GRID_CONTAINER), RaidIntents.DUPLICATE,
		"taking a crate stack whose id the bag also has")
	expect_rejected(w, a, item_intent(RaidIntents.TRANSFER, bandage, RaidIntents.GRID_BAG), RaidIntents.DUPLICATE,
		"putting in a bag stack whose id the crate also has")
	expect_rejected(w, a, {"action": RaidIntents.CELL, "grid": RaidIntents.GRID_CONTAINER, "cell": Vector2i(0, 0),
		"right": false, "item": med.uid, "held": 0}, RaidIntents.DUPLICATE, "picking up a duplicated stack with the cursor")
	a.close()
	var battery := a.pouch.item_at(Vector2i(0, 0))
	var pistol := a.player.inventory.item_at(Vector2i(4, 0))
	battery.uid = pistol.uid
	check(RaidIntents.apply(a, {"action": RaidIntents.BAG, "open": true}), "fixture: A opens its bag")
	expect_rejected(w, a, item_intent(RaidIntents.BAG_MOVE, battery, RaidIntents.GRID_POUCH), RaidIntents.DUPLICATE,
		"moving a pouch stack whose id the bag also has")
	expect_rejected(w, a, item_intent(RaidIntents.DROP, pistol, RaidIntents.GRID_BAG), RaidIntents.DUPLICATE,
		"dropping a bag stack whose id the pouch also has")
	# A held stack whose id is also in a grid.
	var b2 := a.player.inventory.item_at(Vector2i(0, 0))
	check(a.hold_click(a.hold, a.player.inventory, Vector2i(0, 0), false) and a.hold.held == b2, "fixture: A holds the bandages")
	var keep := b2.uid
	a.pouch.item_at(Vector2i(0, 0)).uid = keep
	expect_rejected(w, a, {"action": RaidIntents.CELL, "grid": RaidIntents.GRID_BAG, "cell": Vector2i(9, 5),
		"right": false, "item": 0, "held": keep}, RaidIntents.DUPLICATE, "placing a held stack whose id the pouch also has")
	await teardown(w)


func test_double_applied_intents_are_rejected() -> void:
	var w := await make_world()
	var a: Looting = w.a
	var near: LootContainer = w.near
	var open := open_intent(near)
	check(RaidIntents.apply(a, open), "the open intent applies")
	expect_rejected(w, a, open, RaidIntents.STATE, "the same open intent again")
	var med := near.inventory.item_at(Vector2i(0, 0))
	var take := item_intent(RaidIntents.TRANSFER, med, RaidIntents.GRID_CONTAINER)
	check(RaidIntents.apply(a, take) and med.owner_inventory == a.player.inventory, "the take intent moves the medkit to A")
	expect_rejected(w, a, take, RaidIntents.NOT_OWNED, "the same take intent again (the medkit is no longer in the crate)")
	var ammo := near.inventory.item_at(Vector2i(2, 0))
	var pick := {"action": RaidIntents.CELL, "grid": RaidIntents.GRID_CONTAINER, "cell": Vector2i(2, 0), "right": true,
		"item": ammo.uid, "held": 0}
	check(RaidIntents.apply(a, pick) and a.hold.held != null and a.hold.held.count == 15, "a right click picks up half the ammo")
	expect_rejected(w, a, pick, RaidIntents.STATE, "the same right click again (the hand is full)")
	var place := {"action": RaidIntents.CELL, "grid": RaidIntents.GRID_BAG, "cell": Vector2i(9, 5), "right": false,
		"item": 0, "held": a.hold.held.uid}
	check(RaidIntents.apply(a, place) and not a.hold.is_holding(), "a left click puts the held ammo in A's bag")
	expect_rejected(w, a, place, RaidIntents.STATE, "the same place click again (the cell is taken, the hand empty)")
	check(near.inventory.count_of(&"ammo") + a.player.inventory.count_of(&"ammo") == 30, "30 rounds in all: nothing duplicated")
	var close := {"action": RaidIntents.CLOSE}
	check(RaidIntents.apply(a, close) and not a.is_open(), "the close intent applies")
	expect_rejected(w, a, close, RaidIntents.STATE, "the same close intent again")
	var door: Door = w.door
	var open_door := {"action": RaidIntents.DOOR, "door": door.uid, "open": true}
	check(RaidIntents.apply(a, open_door) and door.target_open, "the door intent opens the door")
	expect_rejected(w, a, open_door, RaidIntents.STATE, "the same door intent again")
	check(door.target_open, "a repeated open intent never closes the door")
	check(RaidIntents.apply(a, {"action": RaidIntents.BAG, "open": true}), "fixture: A opens its bag")
	var bandage := a.player.inventory.item_at(Vector2i(0, 0))
	var stash := item_intent(RaidIntents.BAG_MOVE, bandage, RaidIntents.GRID_BAG)
	check(RaidIntents.apply(a, stash) and bandage.owner_inventory == a.pouch, "the bag-move intent puts the bandages in the pouch")
	expect_rejected(w, a, stash, RaidIntents.NOT_OWNED, "the same bag-move intent again")
	var pistol := a.player.inventory.item_at(Vector2i(4, 0))
	var drop := item_intent(RaidIntents.DROP, pistol, RaidIntents.GRID_BAG)
	check(RaidIntents.apply(a, drop) and a.last_drop != null, "the drop intent makes a pile")
	expect_rejected(w, a, drop, RaidIntents.NOT_OWNED, "the same drop intent again")
	var piles := get_nodes_in_group(LootContainer.GROUP).filter(func(n: Node) -> bool:
		return (n as LootContainer).kind == LootContainer.Kind.PILE and (w.root as Node).is_ancestor_of(n))
	check(piles.size() == 1, "exactly one pile (%d)" % piles.size())
	await teardown(w)


func test_malformed_intents_are_rejected() -> void:
	var w := await make_world()
	var a: Looting = w.a
	var near: LootContainer = w.near
	var bandage := a.player.inventory.item_at(Vector2i(0, 0))
	expect_rejected(w, a, null, RaidIntents.MALFORMED, "a null intent")
	expect_rejected(w, a, [RaidIntents.OPEN, near.uid], RaidIntents.MALFORMED, "an Array, not a Dictionary")
	expect_rejected(w, a, {"action": &"teleport"}, RaidIntents.MALFORMED, "an unknown action")
	expect_rejected(w, a, {"action": "open", "container": near.uid}, RaidIntents.MALFORMED, "the action as a String")
	expect_rejected(w, a, {"action": RaidIntents.OPEN}, RaidIntents.MALFORMED, "a missing field")
	expect_rejected(w, a, {"action": RaidIntents.OPEN, "container": float(near.uid)}, RaidIntents.MALFORMED,
		"a float id")
	expect_rejected(w, a, {"action": RaidIntents.OPEN, "container": near.uid, "pos": Vector2.ZERO}, RaidIntents.MALFORMED,
		"an extra field (a position)")
	check(RaidIntents.apply(a, open_intent(near)), "fixture: A opens the near crate")
	expect_rejected(w, a, {"action": RaidIntents.TRANSFER, "item": bandage.uid, "from": RaidIntents.GRID_BAG, "count": 99},
		RaidIntents.MALFORMED, "a transfer carrying a count")
	expect_rejected(w, a, {"action": RaidIntents.CELL, "grid": RaidIntents.GRID_BAG, "cell": Vector2i(40, 0),
		"right": false, "item": 0, "held": 0}, RaidIntents.MALFORMED, "a click outside the grid")
	check(a.hold_click(a.hold, a.player.inventory, Vector2i(0, 0), false), "fixture: A holds the bandages")
	var held := a.hold.held.uid
	expect_rejected(w, a, {"action": RaidIntents.PAINT, "targets": [[RaidIntents.GRID_BAG, Vector2(1, 1)]],
		"one_each": true, "held": held}, RaidIntents.MALFORMED, "a paint target with a float cell")
	expect_rejected(w, a, {"action": RaidIntents.PAINT, "targets": [], "one_each": true, "held": held},
		RaidIntents.MALFORMED, "a paint with no targets")
	await teardown(w)


func test_the_offline_session_goes_through_intents() -> void:
	var w := await make_world()
	var a: Looting = w.a
	var near: LootContainer = w.other # the nearest crate (6 px)
	var door: Door = w.door
	check(a.intents_applied == 0 and a.intents_rejected == 0, "a fresh session has applied nothing")
	check(a.try_open() and a.current == near, "Looting.try_open opens the nearest crate")
	var med := near.inventory.item_at(Vector2i(0, 0)) # the smg
	check(a.transfer(med) and med.owner_inventory == a.player.inventory, "Looting.transfer quick-moves the smg")
	a.close()
	check(a.intents_applied == 3, "open, transfer and close each went through RaidIntents (%d)" % a.intents_applied)
	a.player.global_position = Vector2(DOOR_COL * TILE + 8 - 20, GROUND * TILE)
	near.global_position += Vector2(-100, 0)
	(w.near as LootContainer).global_position += Vector2(-100, 0)
	check(a.interact() and door.target_open, "E with no crate in range opens the door through an intent")
	check(a.intents_applied == 4, "the door toggle was an intent (%d)" % a.intents_applied)
	check(a.open_bag() and a.bag_open and a.intents_applied == 5, "Tab opens the bag through an intent")
	var pile := a.drop(med)
	check(pile != null and pile.inventory.items().has(med) and a.intents_applied == 6, "Looting.drop makes the pile through an intent")
	a.close_bag()
	check(not a.bag_open and a.intents_applied == 7 and a.intents_rejected == 0, "closing the bag is an intent; none was rejected")
	await teardown(w)


func test_item_ids_are_unique_and_not_saved() -> void:
	var s := stack(&"ammo", 40)
	var t := stack(&"ammo", 1)
	check(s.uid > 0 and t.uid > 0 and s.uid != t.uid, "every new stack gets its own instance id")
	var half := s.split(20)
	check(half.uid != s.uid and half.uid != t.uid, "a split makes a new id")
	var c := LootContainer.new()
	var c2 := LootContainer.new()
	check(c.uid > 0 and c.uid != c2.uid, "every container gets its own id")
	c.free()
	c2.free()
	var d := Door.new()
	var d2 := Door.new()
	check(d.uid > 0 and d.uid != d2.uid, "every door gets its own id")
	d.free()
	d2.free()
	Profile.save_path = TMP_FRESH
	var p := Profile.new()
	p.stash.place(stack(&"rifle"), Vector2i(0, 0))
	check(p.save(), "fixture: a profile saves")
	var text := FileAccess.get_file_as_string(TMP_FRESH)
	check(not text.contains("uid"), "the save holds no instance ids")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_FRESH))
	Profile.save_path = "user://profile.json"


# --- W4.3 ---------------------------------------------------------------------------

func fixture_rows(rows_in: Array) -> Array:
	var out := []
	for r: Dictionary in rows_in:
		out.append("%s:%d:%d,%d:%s" % [r.id, int(r.count), int(r.x), int(r.y), bool(r.rot)])
	out.sort()
	return out


func grid_rows(inv: Inventory) -> Array:
	var out := []
	for s in inv.items():
		out.append("%s:%d:%d,%d:%s" % [s.def.id, s.count, s.pos.x, s.pos.y, s.rotated])
	out.sort()
	return out


func test_v2_save_loads_and_resaves_as_v3() -> void:
	var text := FileAccess.get_file_as_string(V2_FIXTURE)
	var fixture = JSON.parse_string(text)
	check(typeof(fixture) == TYPE_DICTIONARY and int(fixture.version) == 2, "the fixture is a version-2 save")
	if typeof(fixture) != TYPE_DICTIONARY:
		return
	var v2_fields := ["armor", "credits", "last_rooms", "loadout", "pouch", "raid_in_progress", "stash", "version", "xp"]
	var keys: Array = fixture.keys()
	keys.sort()
	check(keys == v2_fields, "it has exactly the v2 field set (%s)" % [keys])
	Profile.save_path = TMP_PROFILE
	var f := FileAccess.open(TMP_PROFILE, FileAccess.WRITE)
	f.store_string(text)
	f.close()
	var p := Profile.load_profile()
	check(grid_rows(p.stash) == fixture_rows(fixture.stash), "the stash loads intact (%s)" % [grid_rows(p.stash)])
	check(grid_rows(p.loadout) == fixture_rows(fixture.loadout), "the loadout loads intact (%s)" % [grid_rows(p.loadout)])
	check(grid_rows(p.pouch) == fixture_rows(fixture.pouch), "the pouch loads intact (%s)" % [grid_rows(p.pouch)])
	var rifle := p.stash.item_at(Vector2i(3, 1))
	check(rifle != null and rifle.def.id == &"rifle" and is_equal_approx(rifle.durability, 512.5), "the rifle keeps its wear")
	var helmet := p.armor.piece(&"head")
	check(helmet != null and helmet.def.id == &"helmet" and is_equal_approx(helmet.durability, 45.0), "the worn helmet loads")
	check(p.credits == 735 and p.xp >= 40 and p.last_rooms == PackedStringArray(["v2_room_a", "v2_room_b"]),
		"credits, XP (migrated, never lowered) and last rooms load")
	var resaved = JSON.parse_string(FileAccess.get_file_as_string(TMP_PROFILE))
	check(typeof(resaved) == TYPE_DICTIONARY and int(resaved.version) == 3 and Profile.VERSION == 3,
		"loading it re-saves the file as version 3")
	if typeof(resaved) == TYPE_DICTIONARY:
		check(fixture_rows(resaved.stash) == fixture_rows(fixture.stash)
			and fixture_rows(resaved.loadout) == fixture_rows(fixture.loadout)
			and fixture_rows(resaved.pouch) == fixture_rows(fixture.pouch), "the v3 file keeps the same stash, loadout and pouch")
		check(int(resaved.xp) == p.xp, "the migrated XP is what was saved")
		check(not FileAccess.get_file_as_string(TMP_PROFILE).contains("uid"), "no instance ids reach the save")
		Profile.save_path = TMP_FRESH
		Profile.new().save()
		var fresh = JSON.parse_string(FileAccess.get_file_as_string(TMP_FRESH))
		var a: Array = resaved.keys()
		var b: Array = fresh.keys()
		a.sort()
		b.sort()
		check(a == b, "the re-saved file has the current save format's fields")
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_FRESH))
		Profile.save_path = TMP_PROFILE
	var again := Profile.load_profile()
	check(grid_rows(again.stash) == grid_rows(p.stash) and again.xp == p.xp, "loading the v3 file gives the same profile")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_PROFILE))
	Profile.save_path = "user://profile.json"
