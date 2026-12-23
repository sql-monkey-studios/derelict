extends SceneTree
## Headless inventory tests. Run: godot --headless --path . -s tests/test_inventory.gd
## Exits 1 on any failed assertion.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_placement()
	test_overlap_rejected()
	test_out_of_bounds_rejected()
	test_rotation()
	test_auto_place_fill_order()
	test_auto_place_full()
	test_stacking()
	test_remove()
	test_total_weight_and_signal()
	test_secure_pouch()
	test_player_weight()
	test_move_between_inventories_keeps_one_owner()
	test_partial_merge_signals_source()
	test_self_merge_to_zero_removes_emptied_stack()
	test_invalid_stacks_rejected()
	test_max_carry_change_resyncs_weight()
	test_stackable_derived_from_max_stack()
	test_self_merge_to_zero_emits_once()
	test_move_signals_old_owner_after_move()
	test_zero_max_carry()
	test_null_and_degenerate_defs()
	await test_ac4_main_scene_player_inventory()
	print("inventory tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_failures += 1
		push_error("FAIL: " + msg)
		printerr("FAIL: " + msg)


func item(id: StringName, count := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), count)


func test_placement() -> void:
	var inv := Inventory.new(4, 4)
	var pistol := item(&"pistol")
	check(inv.place(pistol, Vector2i(1, 1)), "pistol places at (1,1)")
	check(inv.item_at(Vector2i(1, 1)) == pistol and inv.item_at(Vector2i(1, 2)) == pistol, "pistol covers (1,1),(1,2)")
	check(inv.item_at(Vector2i(2, 1)) == null and inv.item_at(Vector2i(1, 3)) == null, "pistol covers only its cells")
	check(pistol.pos == Vector2i(1, 1), "stack records pos")
	check(inv.items().size() == 1, "one item listed")
	# Moving within the grid ignores its own cells.
	check(inv.place(pistol, Vector2i(1, 2)), "pistol moves down one overlapping itself")
	check(inv.item_at(Vector2i(1, 1)) == null and inv.item_at(Vector2i(1, 3)) == pistol, "move clears old cells")
	check(inv.items().size() == 1, "move does not duplicate")


func test_overlap_rejected() -> void:
	var inv := Inventory.new(4, 4)
	inv.place(item(&"alien_alloy"), Vector2i(0, 0))
	var ammo := item(&"ammo")
	check(not inv.can_place(ammo, Vector2i(1, 1)), "ammo overlapping alloy rejected")
	check(not inv.place(ammo, Vector2i(1, 1)), "place returns false on overlap")
	check(inv.items().size() == 1, "rejected place changes nothing")
	check(inv.place(ammo, Vector2i(2, 0)), "ammo next to alloy fits")
	check(not inv.place(item(&"rifle"), Vector2i(1, 0), true), "rotated rifle across alloy rejected")


func test_out_of_bounds_rejected() -> void:
	var inv := Inventory.new(4, 4)
	check(not inv.can_place(item(&"ammo"), Vector2i(-1, 0)), "negative x rejected")
	check(not inv.can_place(item(&"ammo"), Vector2i(4, 0)), "x == width rejected")
	check(not inv.can_place(item(&"pistol"), Vector2i(0, 3)), "pistol hanging off bottom rejected")
	check(not inv.can_place(item(&"alien_alloy"), Vector2i(3, 0)), "alloy hanging off right rejected")
	check(inv.can_place(item(&"rifle"), Vector2i(0, 0)), "rifle 1x4 fits in 4 rows")
	check(not Inventory.new(5, 3).can_place(item(&"rifle"), Vector2i(0, 0)), "rifle 1x4 too tall for 3 rows")


func test_rotation() -> void:
	var inv := Inventory.new(5, 3)
	var rifle := item(&"rifle")
	check(rifle.footprint(true) == Vector2i(4, 1), "rotated rifle is 4x1")
	check(inv.can_place(rifle, Vector2i(0, 0), true), "rotated rifle fits a 3-row grid")
	check(inv.place(rifle, Vector2i(1, 2), true), "rotated rifle placed on bottom row")
	check(rifle.rotated, "stack records rotation")
	for x in range(1, 5):
		check(inv.item_at(Vector2i(x, 2)) == rifle, "rotated rifle covers (%d,2)" % x)
	check(not inv.can_place(rifle, Vector2i(2, 2), true), "rotated rifle off right edge rejected")
	check(inv.item_at(Vector2i(1, 1)) == null, "rotated rifle does not cover rows above")


func test_auto_place_fill_order() -> void:
	var inv := Inventory.new(4, 4)
	var alloy := item(&"alien_alloy")
	var pistol := item(&"pistol")
	var rifle := item(&"rifle")
	var a1 := item(&"bandage")
	var a2 := item(&"bandage")
	check(inv.auto_place(alloy), "alloy auto-placed")
	check(alloy.pos == Vector2i(0, 0), "alloy at top-left")
	check(inv.auto_place(pistol), "pistol auto-placed")
	check(pistol.pos == Vector2i(2, 0) and not pistol.rotated, "pistol fills next free column (2,0)")
	check(inv.auto_place(a1) and a1.pos == Vector2i(3, 0), "bandage at (3,0)")
	check(inv.auto_place(a2) and a2.pos == Vector2i(3, 1), "second bandage at (3,1)")
	# Rows 2-3 are empty; an upright rifle no longer fits, so it lies down on row 2.
	check(inv.auto_place(rifle), "rifle auto-placed")
	check(rifle.rotated and rifle.pos == Vector2i(0, 2), "rifle rotated to (0,2)")


func test_auto_place_full() -> void:
	var inv := Inventory.new(2, 2)
	check(inv.auto_place(item(&"alien_alloy")), "alloy fills 2x2")
	var ammo := item(&"ammo")
	check(not inv.auto_place(ammo), "auto_place fails when full")
	check(ammo.pos == Vector2i(-1, -1), "failed stack stays loose")


func test_stacking() -> void:
	var inv := Inventory.new(3, 1)
	var a := item(&"ammo", 50)
	check(inv.auto_place(a), "first ammo stack placed")
	var b := item(&"ammo", 30)
	check(inv.auto_place(b), "second ammo auto-placed")
	check(a.count == 60, "first stack topped up to max_stack")
	check(b.count == 20 and b.pos == Vector2i(1, 0), "remainder gets its own cell")
	var c := item(&"ammo", 10)
	check(inv.auto_place(c) and b.count == 30, "fully merged stack needs no cell")
	check(inv.items().size() == 2, "merged stack not added as an item")
	var m1 := item(&"bandage")
	check(inv.auto_place(m1) and inv.items().size() == 3, "non-stackable bandage gets its own cell")


func test_remove() -> void:
	var inv := Inventory.new(4, 4)
	var alloy := item(&"alien_alloy")
	inv.place(alloy, Vector2i(1, 1))
	check(inv.remove(alloy), "remove returns true")
	check(inv.items().is_empty(), "items empty after remove")
	check(inv.item_at(Vector2i(2, 2)) == null, "cells cleared after remove")
	check(alloy.pos == Vector2i(-1, -1), "removed stack is loose")
	check(not inv.remove(alloy), "removing twice returns false")
	check(inv.place(item(&"alien_alloy"), Vector2i(1, 1)), "space reusable after remove")


func test_total_weight_and_signal() -> void:
	var inv := Inventory.new(6, 4)
	var hits := [0]
	inv.changed.connect(func() -> void: hits[0] += 1)
	check(is_equal_approx(inv.total_weight(), 0.0), "empty inventory weighs 0")
	var rifle := item(&"rifle")
	inv.auto_place(rifle) # 3.5
	inv.auto_place(item(&"alien_alloy")) # 8.0
	inv.auto_place(item(&"ammo", 10)) # 3.0
	check(is_equal_approx(inv.total_weight(), 14.5), "total weight 14.5 (got %s)" % inv.total_weight())
	inv.remove(rifle)
	check(is_equal_approx(inv.total_weight(), 11.0), "total weight after remove 11.0")
	check(hits[0] == 4, "changed emitted per change (got %d)" % hits[0])
	inv.place(item(&"ammo"), Vector2i(99, 99))
	check(hits[0] == 4, "rejected place emits nothing")


func test_secure_pouch() -> void:
	var pouch := Inventory.secure_pouch()
	check(pouch.secure and pouch.width == 2 and pouch.height == 2, "secure pouch is 2x2 and flagged")
	check(not Inventory.new().secure, "regular inventory not secure")
	check(not pouch.auto_place(item(&"rifle")), "rifle does not fit pouch")
	check(pouch.auto_place(item(&"pistol")), "pistol fits pouch")


func test_player_weight() -> void:
	var p: Player = load("res://scripts/player.gd").new()
	p.max_carry_kg = 20.0
	var inv := Inventory.new(6, 4)
	p.inventory = inv
	check(is_equal_approx(p.weight, 0.0), "empty inventory -> weight 0")
	inv.auto_place(item(&"alien_alloy")) # 8 kg
	check(is_equal_approx(p.weight, 0.4), "8/20 kg -> weight 0.4 (got %s)" % p.weight)
	inv.auto_place(item(&"alien_alloy"))
	inv.auto_place(item(&"alien_alloy"))
	check(is_equal_approx(p.weight, 1.2), "24/20 kg -> weight 1.2, over the limit (got %s)" % p.weight)
	var armor := ArmorSet.new()
	p.armor = armor
	armor.wear(item(&"plate")) # 8 kg worn: 32/20 kg
	check(is_equal_approx(p.weight, 1.5), "bag plus armor far over max carry caps at 1.5 (got %s)" % p.weight)
	armor.take_off(&"chest")
	check(is_equal_approx(p.weight, 1.2), "taking the armor off comes back to 1.2 (got %s)" % p.weight)
	p.inventory = null
	inv.auto_place(item(&"ammo"))
	check(is_equal_approx(p.weight, 1.2), "detached inventory no longer drives weight")
	p.free()


func test_move_between_inventories_keeps_one_owner() -> void:
	var a := Inventory.new(4, 4)
	var b := Inventory.new(4, 4)
	var alloy := item(&"alien_alloy")
	a.place(alloy, Vector2i(0, 0))
	check(b.place(alloy, Vector2i(1, 1)), "stack moves to second inventory")
	check(not a.items().has(alloy) and b.items().has(alloy), "stack lives in exactly one inventory")
	check(a.item_at(Vector2i(0, 0)) == null, "old inventory cells cleared")
	check(is_equal_approx(a.total_weight(), 0.0) and is_equal_approx(b.total_weight(), 8.0), "weights follow the move")
	check(alloy.owner_inventory == b, "owner is the new inventory")
	var c := Inventory.new(4, 4)
	check(c.auto_place(alloy) and not b.items().has(alloy), "auto_place also detaches from previous owner")
	c.remove(alloy)
	check(alloy.owner_inventory == null, "remove clears owner")
	var d := Inventory.new(1, 1)
	var other := Inventory.new(4, 4)
	other.place(alloy, Vector2i(0, 0))
	check(not d.place(alloy, Vector2i(0, 0)) and other.items().has(alloy), "failed place leaves old owner intact")


func test_partial_merge_signals_source() -> void:
	var src := Inventory.new(3, 1)
	var dst := Inventory.new(1, 1)
	var hits := [0]
	var moving := item(&"ammo", 30)
	dst.place(item(&"ammo", 50), Vector2i(0, 0))
	src.place(moving, Vector2i(0, 0))
	src.changed.connect(func() -> void: hits[0] += 1)
	check(not dst.auto_place(moving), "no room for remainder")
	check(moving.count == 20, "partial merge leaves 20")
	check(hits[0] == 1, "source emitted changed on partial merge (got %d)" % hits[0])
	check(is_equal_approx(src.total_weight(), 20 * 0.3), "source weight updated")


func test_self_merge_to_zero_removes_emptied_stack() -> void:
	var inv := Inventory.new(3, 1)
	var a := item(&"ammo", 50)
	var b := item(&"ammo", 5)
	inv.place(a, Vector2i(0, 0))
	inv.place(b, Vector2i(1, 0))
	check(inv.auto_place(b), "self-merge succeeds")
	check(a.count == 55, "units merged into other stack")
	check(not inv.items().has(b) and inv.item_at(Vector2i(1, 0)) == null, "emptied stack removed, no ghost cells")
	check(is_equal_approx(inv.total_weight(), 55 * 0.3), "weight not double counted")


func test_invalid_stacks_rejected() -> void:
	var inv := Inventory.new(4, 4)
	var null_def := ItemStack.new(null)
	check(not inv.can_place(null_def, Vector2i(0, 0)) and not inv.place(null_def, Vector2i(0, 0)), "null def rejected")
	check(not inv.auto_place(null_def), "null def rejected by auto_place")
	check(not inv.place(item(&"ammo", 0), Vector2i(0, 0)), "count 0 rejected")
	check(not inv.place(item(&"ammo", -3), Vector2i(0, 0)), "negative count rejected")
	check(not inv.place(item(&"ammo", 61), Vector2i(0, 0)), "count over max_stack rejected")
	check(not inv.auto_place(item(&"medkit", 2)), "count 2 of non-stackable rejected")
	check(inv.place(item(&"ammo", 60), Vector2i(0, 0)), "count == max_stack accepted")
	check(inv.items().size() == 1, "rejects changed nothing")


func test_max_carry_change_resyncs_weight() -> void:
	var p: Player = load("res://scripts/player.gd").new()
	var inv := Inventory.new(6, 4)
	p.max_carry_kg = 20.0
	p.inventory = inv
	inv.auto_place(item(&"alien_alloy")) # 8 kg
	check(is_equal_approx(p.weight, 0.4), "8/20 -> 0.4")
	p.max_carry_kg = 40.0
	check(is_equal_approx(p.weight, 0.2), "changing max_carry_kg re-syncs weight (got %s)" % p.weight)
	p.free()


func test_stackable_derived_from_max_stack() -> void:
	check(ItemRegistry.get_def(&"ammo").stackable, "ammo (max_stack 60) stackable")
	check(not ItemRegistry.get_def(&"rifle").stackable, "rifle not stackable")
	var d := ItemDef.new()
	check(not d.stackable, "default def not stackable")
	d.max_stack = 5
	check(d.stackable and d.stack_limit() == 5, "setting max_stack makes it stackable")


func test_self_merge_to_zero_emits_once() -> void:
	var inv := Inventory.new(3, 1)
	var a := item(&"ammo", 50)
	var b := item(&"ammo", 5)
	inv.place(a, Vector2i(0, 0))
	inv.place(b, Vector2i(1, 0))
	var hits := [0]
	inv.changed.connect(func() -> void: hits[0] += 1)
	inv.auto_place(b)
	check(hits[0] == 1, "self-merge to zero emits changed once (got %d)" % hits[0])


func test_move_signals_old_owner_after_move() -> void:
	var src := Inventory.new(4, 4)
	var dst := Inventory.new(4, 4)
	var alloy := item(&"alien_alloy")
	src.place(alloy, Vector2i(0, 0))
	var src_hits := [0]
	var dst_hits := [0]
	var seen := [false]
	src.changed.connect(func() -> void:
		src_hits[0] += 1
		seen[0] = alloy.owner_inventory == dst and dst.items().has(alloy) and not src.items().has(alloy))
	dst.changed.connect(func() -> void: dst_hits[0] += 1)
	dst.place(alloy, Vector2i(1, 1))
	check(seen[0], "old owner's changed fires after the move completed")
	check(src_hits[0] == 1 and dst_hits[0] == 1, "move emits once per inventory (got %d, %d)" % [src_hits[0], dst_hits[0]])
	# Cross-inventory auto_place that fully merges.
	var a := Inventory.new(3, 1)
	var b := Inventory.new(3, 1)
	b.place(item(&"ammo", 50), Vector2i(0, 0))
	var mover := item(&"ammo", 5)
	a.place(mover, Vector2i(0, 0))
	var a_hits := [0]
	var b_hits := [0]
	a.changed.connect(func() -> void: a_hits[0] += 1)
	b.changed.connect(func() -> void: b_hits[0] += 1)
	check(b.auto_place(mover), "cross-inventory full merge succeeds")
	check(a_hits[0] == 1 and b_hits[0] == 1, "full merge emits once per inventory (got %d, %d)" % [a_hits[0], b_hits[0]])


func test_zero_max_carry() -> void:
	for cap in [0.0, -5.0]:
		var p: Player = load("res://scripts/player.gd").new()
		p.max_carry_kg = cap
		var inv := Inventory.new(6, 4)
		p.inventory = inv
		check(is_equal_approx(p.weight, 0.0), "cap %s: empty -> weight 0" % cap)
		var pistol := item(&"pistol")
		inv.auto_place(pistol)
		check(is_equal_approx(p.weight, 1.5), "cap %s: carrying -> the worst weight, 1.5" % cap)
		inv.remove(pistol)
		check(is_equal_approx(p.weight, 0.0), "cap %s: emptied -> weight 0" % cap)
		p.free()


func test_null_and_degenerate_defs() -> void:
	var inv := Inventory.new(4, 4)
	check(inv.find_fit(ItemStack.new(null)).is_empty(), "find_fit with null def returns {}")
	check(inv.find_fit(null).is_empty(), "find_fit with null stack returns {}")
	var s := item(&"pistol")
	inv.place(s, Vector2i(0, 0))
	s.def = null
	check(inv.remove(s), "stack with null def removed")
	check(inv.items().is_empty() and inv.item_at(Vector2i(0, 0)) == null and inv.item_at(Vector2i(0, 1)) == null, "null-def removal clears cells")
	check(not inv.remove(null), "remove(null) returns false")
	for sz in [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 2), Vector2i(-1, 1)]:
		var d := ItemDef.make(&"bad", "Bad", sz, 1.0)
		var st := ItemStack.new(d)
		check(not inv.place(st, Vector2i(1, 1)), "place rejects size %s" % sz)
		check(not inv.auto_place(st), "auto_place rejects size %s" % sz)
		check(inv.find_fit(st).is_empty(), "find_fit rejects size %s" % sz)
		check(inv.items().is_empty(), "inventory unchanged after size %s" % sz)
	for d in ItemRegistry.all():
		check(d.is_valid(), "registry def %s is valid" % d.id)


func test_ac4_main_scene_player_inventory() -> void:
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var p: Player = main.get_node("Player")
	check(p.inventory != null, "main-scene Player has an inventory")
	if p.inventory != null:
		var before := p.weight
		p.inventory.auto_place(item(&"alien_alloy"))
		check(p.weight > before, "adding carried kg raises player weight (%s -> %s)" % [before, p.weight])
	main.free()
