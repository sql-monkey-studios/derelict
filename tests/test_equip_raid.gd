extends SceneTree
## Headless tests for changing armor mid-raid (#180). Run: godot --headless --path . -s tests/test_equip_raid.gd
## The equip is stepped with Player._update_equip(delta): a tick seam, no real-time waits.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const T := Level.TILE

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_equip_completes_after_2_5_s()
	await test_damage_interrupts()
	await test_jump_and_fire_cancel()
	await test_full_bag_refuses_a_swap()
	await test_bag_filling_mid_equip_loses_nothing()
	await test_soak_and_weight_update_on_completion()
	await test_refusals()
	await test_pockets_swap_refused()
	await test_slowed_while_equipping()
	await test_held_fire_at_start_does_not_cancel()
	await test_no_reload_while_equipping()
	await test_death_cancels_equip()
	await test_pouch_piece_swaps_with_the_worn_one()
	await test_pouch_piece_needs_bag_room_for_the_old_one()
	await test_pouch_piece_moved_mid_swap_cancels()
	await test_pockets_piece_in_the_pouch_refused()
	print("equip_raid tests: %d checks, %d failed" % [_checks, _failures])
	Input.flush_buffered_events()
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func piece(id: StringName, perk: StringName = &"") -> ItemStack:
	var s := ItemStack.new(ItemRegistry.get_def(id))
	s.perk = perk
	return s


func make_world(bag := Vector2i(10, 6)) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var player: Player = PLAYER_SCENE.instantiate()
	player.level_path = NodePath("../Level")
	root_node.add_child(player)
	root.add_child(root_node)
	player.global_position = Vector2(6 * T + 8, 66 * T)
	player.set_physics_process(false) # the test steps _update_equip itself
	player.inventory = Inventory.new(bag.x, bag.y)
	player.armor = ArmorSet.new()
	return {"root": root_node, "player": player}


func teardown(w: Dictionary) -> void:
	for a in ["fire", "jump", "move_up"]:
		Input.action_release(a)
	(w.root as Node).queue_free()
	await process_frame


## Steps the equip `secs` seconds in 0.1 s ticks.
func tick(p: Player, secs: float) -> void:
	for i in roundi(secs * 10.0):
		p._update_equip(0.1)


func test_equip_completes_after_2_5_s() -> void:
	var w := make_world()
	var p: Player = w.player
	var old := piece(&"vest")
	var plate := piece(&"plate")
	p.armor.wear(old)
	p.inventory.auto_place(plate)
	check(p.start_equip(plate), "equip starts from the bag")
	check(p.equipping, "equipping")
	tick(p, 2.0)
	check(p.equipping and p.armor.piece(&"chest") == old, "nothing changes before 2.5 s")
	check(p.inventory.items().has(plate) and not p.inventory.items().has(old), "bag unchanged before 2.5 s")
	check(p.equip_progress > 0.7 and p.equip_progress < 0.9, "progress reads ~0.8 at 2 s (%s)" % p.equip_progress)
	tick(p, 0.6)
	check(not p.equipping, "done after 2.6 s")
	check(p.armor.piece(&"chest") == plate, "the new piece is worn")
	check(p.inventory.items().has(old) and not p.inventory.items().has(plate), "the old piece is in the bag")
	var cap := piece(&"cap")
	p.inventory.auto_place(cap)
	check(p.start_equip(cap), "equip into an empty slot starts")
	tick(p, 2.6)
	check(p.armor.piece(&"head") == cap and not p.inventory.items().has(cap), "worn into the empty slot")
	await teardown(w)


func test_damage_interrupts() -> void:
	var w := make_world()
	var p: Player = w.player
	var old := piece(&"vest")
	var plate := piece(&"plate")
	p.armor.wear(old)
	p.inventory.auto_place(plate)
	p.start_equip(plate)
	tick(p, 1.0)
	p.take_damage(5.0)
	check(not p.equipping and p.equip_progress == 0.0, "damage cancels the equip")
	tick(p, 3.0)
	check(p.armor.piece(&"chest") == old and p.inventory.items().has(plate), "both pieces stay where they were")
	check(p.inventory.items().size() == 1, "nothing duplicated or lost")
	await teardown(w)


func test_jump_and_fire_cancel() -> void:
	for act in ["fire", "jump"]:
		var w := make_world()
		var p: Player = w.player
		var plate := piece(&"plate")
		p.inventory.auto_place(plate)
		p.start_equip(plate)
		tick(p, 0.5)
		Input.action_press(act)
		await physics_frame
		p._update_equip(0.1)
		Input.action_release(act)
		check(not p.equipping, "[%s] cancels the equip" % act)
		check(p.armor.piece(&"chest") == null and p.inventory.items().has(plate), "[%s] nothing worn, piece kept" % act)
		await teardown(w)


func test_full_bag_refuses_a_swap() -> void:
	var w := make_world(Vector2i(2, 4)) # 2x4: room for the 2x2 vest plus a 2x2 filler, nothing else
	var p: Player = w.player
	var old := piece(&"plate") # 2x3 worn
	var vest := piece(&"vest") # 2x2 in the bag
	p.armor.wear(old)
	check(p.inventory.auto_place(vest), "the 2x2 vest is in the bag")
	check(p.inventory.auto_place(piece(&"cap")), "filler placed")
	check(not p.start_equip(vest), "a swap whose old piece cannot fit back is refused up front")
	check(not p.equipping and p.armor.piece(&"chest") == old, "still wearing the old piece")
	check(p.inventory.items().has(vest) and p.inventory.items().size() == 2, "bag untouched, nothing lost or duplicated")
	await teardown(w)


func test_bag_filling_mid_equip_loses_nothing() -> void:
	var w := make_world(Vector2i(2, 5))
	var p: Player = w.player
	var old := piece(&"plate") # 2x3
	var vest := piece(&"vest") # 2x2
	p.armor.wear(old)
	p.inventory.auto_place(vest) # rows 0-1; rows 2-4 free: the plate fits back once the vest leaves
	check(p.start_equip(vest), "starts with room for the old piece")
	check(p.inventory.auto_place(piece(&"pants")), "the bag fills up mid-equip")
	tick(p, 2.6)
	check(not p.equipping, "the equip ended")
	var total := p.inventory.items().size() + p.armor.pieces().size()
	check(total == 3, "item count conserved: vest, plate, pants (%d)" % total)
	check(p.armor.piece(&"chest") == old or p.armor.piece(&"chest") == vest, "a chest piece is still worn")
	await teardown(w)


func test_soak_and_weight_update_on_completion() -> void:
	var w := make_world()
	var p: Player = w.player
	var plate := piece(&"plate")
	p.inventory.auto_place(plate)
	check(is_equal_approx(p.armor.soak(), 0.0), "no soak before")
	p.start_equip(plate)
	tick(p, 2.0)
	check(is_equal_approx(p.armor.soak(), 0.0), "no soak mid-equip")
	tick(p, 0.6)
	check(is_equal_approx(p.armor.soak(), 0.35), "soak updated on completion (%s)" % p.armor.soak())
	var vest := piece(&"vest")
	p.inventory.auto_place(vest)
	p.start_equip(vest)
	tick(p, 2.6)
	check(is_equal_approx(p.armor.soak(), 0.15), "swapping to the vest changes soak to 15%% (%s)" % p.armor.soak())
	check(is_equal_approx(p.carried_kg(), 11.0), "carried kg is vest 3 kg worn + plate 8 kg in the bag (%s)" % p.carried_kg())
	check(is_equal_approx(p.weight, p.carried_kg() / p.max_carry_kg), "weight follows carried kg (%s)" % p.weight)
	await teardown(w)


func test_refusals() -> void:
	var w := make_world()
	var p: Player = w.player
	var med := ItemStack.new(ItemRegistry.get_def(&"bandage"))
	p.inventory.auto_place(med)
	check(not p.start_equip(med), "non-armor refused")
	check(not p.start_equip(piece(&"plate")), "armor not in the bag refused")
	var plate := piece(&"plate")
	p.inventory.auto_place(plate)
	p.hp = 0.0
	check(not p.start_equip(plate), "dead refused")
	p.hp = p.max_hp
	check(p.start_equip(plate) and not p.start_equip(plate), "a second equip while equipping is refused")
	p.hp = 50.0
	check(not p.start_med(med), "no med while equipping")
	await teardown(w)


func test_pockets_swap_refused() -> void:
	var w := make_world()
	var p: Player = w.player
	var pk := piece(&"vest", &"pockets")
	p.inventory.auto_place(pk)
	check(not p.start_equip(pk), "wearing a pockets piece mid-raid is refused (bag rows cannot change yet)")
	await teardown(w)


func test_slowed_while_equipping() -> void:
	var w := make_world()
	var p: Player = w.player
	var plate := piece(&"plate")
	p.inventory.auto_place(plate)
	var v := p.max_run_speed()
	p.start_equip(plate)
	check(is_equal_approx(p.max_run_speed(), v * Player.MED_SPEED_MULT), "50%% move speed while equipping")
	await teardown(w)


func test_held_fire_at_start_does_not_cancel() -> void:
	var w := make_world()
	var p: Player = w.player
	var plate := piece(&"plate")
	p.inventory.auto_place(plate)
	Input.action_press("fire") # the ctrl-left-click that starts the equip is still held
	check(p.start_equip(plate), "equip starts with fire held")
	await physics_frame
	tick(p, 1.0)
	check(p.equipping, "held fire from the start does not cancel")
	Input.action_release("fire")
	tick(p, 1.0)
	check(p.equipping, "releasing fire does not cancel")
	Input.action_press("fire") # a fresh press after the start cancels
	await physics_frame
	p._update_equip(0.1)
	Input.action_release("fire")
	check(not p.equipping, "a fresh fire press cancels")
	await teardown(w)
	w = make_world()
	p = w.player
	plate = piece(&"plate")
	p.inventory.auto_place(plate)
	Input.action_press("fire")
	p.start_equip(plate)
	await physics_frame
	tick(p, 2.6)
	Input.action_release("fire")
	check(not p.equipping and p.armor.piece(&"chest") == plate, "equip completes with fire held throughout")
	await teardown(w)


func test_no_reload_while_equipping() -> void:
	var w := make_world()
	var p: Player = w.player
	var plate := piece(&"plate")
	p.inventory.auto_place(plate)
	p.ammo = 0
	var could := p._can_reload()
	p.start_equip(plate)
	check(not p._can_reload(), "no reload while equipping")
	p._update_gun(0.1)
	check(not p.reloading, "gun update starts no reload mid-equip")
	p.cancel_equip()
	check(p._can_reload() == could, "reload allowed again after the equip ends")
	await teardown(w)


func test_death_cancels_equip() -> void:
	var w := make_world()
	var p: Player = w.player
	var plate := piece(&"plate")
	p.inventory.auto_place(plate)
	p.start_equip(plate)
	p.take_damage(p.hp + 100.0)
	check(p.hp <= 0.0 and not p.equipping and p.equip_progress == 0.0, "death cancels the equip")
	await teardown(w)


## A world with a secure pouch holding `pouch_piece`, and `worn` on its slot (#409).
func pouch_world(bag: Vector2i, worn: ItemStack, pouch_piece: ItemStack) -> Dictionary:
	var w := make_world(bag)
	var p: Player = w.player
	w["pouch"] = Inventory.secure_pouch(4, 3)
	p.armor.wear(worn)
	check((w.pouch as Inventory).auto_place(pouch_piece), "fixture: the pouch holds the new piece")
	return w


func test_pouch_piece_swaps_with_the_worn_one() -> void: # #409
	var old := piece(&"plate")
	var vest := piece(&"vest")
	var w := pouch_world(Vector2i(10, 6), old, vest)
	var p: Player = w.player
	var pouch: Inventory = w.pouch
	check(p.start_equip(vest), "a pouch piece starts the swap")
	tick(p, 2.6)
	check(not p.equipping and p.armor.piece(&"chest") == vest, "the pouch piece is worn after EQUIP_TIME")
	check(pouch.items().is_empty(), "the worn piece left the pouch")
	check(p.inventory.items().has(old) and p.inventory.items().size() == 1, "the old piece is in the bag")
	await teardown(w)


func test_pouch_piece_needs_bag_room_for_the_old_one() -> void: # #409
	var old := piece(&"plate") # 2x3
	var vest := piece(&"vest")
	var w := pouch_world(Vector2i(2, 3), old, vest)
	var p: Player = w.player
	var pouch: Inventory = w.pouch
	check(p.inventory.auto_place(piece(&"plate")), "fixture: the 2x3 bag is full")
	check(not p.can_equip(vest), "can_equip refuses: a pouch piece frees no bag room")
	check(not p.start_equip(vest), "start_equip refuses")
	check(not p.equipping and p.armor.piece(&"chest") == old, "still wearing the old piece")
	check(pouch.items().has(vest) and pouch.items().size() == 1 and p.inventory.items().size() == 1, "nothing moved")
	await teardown(w)


func test_pouch_piece_moved_mid_swap_cancels() -> void: # #409
	var old := piece(&"plate")
	var vest := piece(&"vest")
	var w := pouch_world(Vector2i(10, 6), old, vest)
	var p: Player = w.player
	var pouch: Inventory = w.pouch
	check(p.start_equip(vest), "the swap starts")
	pouch.remove(vest)
	check(p.inventory.auto_place(vest), "the vest moves to the bag mid-swap")
	tick(p, 2.6)
	check(not p.equipping, "the swap ended")
	check(p.armor.piece(&"chest") == old, "armor unchanged")
	check(p.inventory.items().has(vest) and p.inventory.items().size() == 1, "the bag still holds only the vest")
	check(pouch.items().is_empty(), "the pouch is unchanged (empty)")
	await teardown(w)


func test_pockets_piece_in_the_pouch_refused() -> void: # #409
	var w := make_world()
	var p: Player = w.player
	var pouch := Inventory.secure_pouch(4, 3)
	var pk := piece(&"vest", &"pockets")
	check(pouch.auto_place(pk), "fixture: a pockets vest in the pouch")
	check(not p.can_equip(pk) and not p.start_equip(pk), "a pockets piece in the pouch is refused")
	check(pouch.items().has(pk) and not p.equipping, "nothing changed")
	await teardown(w)
