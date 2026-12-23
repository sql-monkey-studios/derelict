extends SceneTree
## Headless ship crafting module tests (#722). Run: godot --headless --path . -s tests/test_ship_crafting.gd
## Saves to its own temp path, never the real profile. Exits 1 on any failed check.

const TMP := "user://test_ship_crafting_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	test_recipes_are_the_five_consumables()
	test_craft_takes_from_hold_not_stash()
	test_stash_scrap_is_ignored()
	test_missing_when_hold_lacks_inputs()
	test_locked_by_trader_level()
	test_full_hold_changes_nothing()
	test_mid_output_failure_rolls_back()
	test_blueprint_recipe_not_craftable()
	test_read_only_refuses_craft()
	_cleanup()
	print("ship crafting tests: %d checks, %d failed" % [_checks, _failures])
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


## Puts n units of an item in a grid: one stack when it stacks, otherwise n single items.
func put(inv: Inventory, id: StringName, n := 1) -> void:
	if ItemRegistry.get_def(id).stackable:
		inv.auto_place(stack(id, n))
		return
	for i in n:
		inv.auto_place(stack(id))


func profile_at_level(level: int) -> Profile:
	var p := Profile.new()
	p.xp = Profile.xp_for_level(level)
	return p


func in_stash(p: Profile, id: StringName) -> int:
	return Workbench.have(p, id)


func snapshot(p: Profile) -> Array:
	var out := []
	for s in p.hold.items():
		out.append([str(s.def.id), s.count, s.pos, s.rotated])
	out.sort()
	return out


func fill_hold_with_alloy(p: Profile) -> void:
	while p.hold.auto_place(stack(&"alien_alloy")):
		pass


func test_recipes_are_the_five_consumables() -> void:
	var r := ShipCrafting.recipes()
	check(r.size() == 5, "exactly 5 recipes (%d)" % r.size())
	var same := r.size() == Workbench.RECIPES.size()
	for i in r.size():
		same = same and r[i] == Workbench.RECIPES[i]
	check(same, "they equal the workbench consumables, in order")
	var outputs := []
	for e in r:
		outputs.append(e.output)
	check(outputs == [&"ammo", &"bandage", &"medkit", &"frag", &"medkit"], "ammo, bandage, medkit, frag, alloy medkits: %s" % [outputs])


func test_craft_takes_from_hold_not_stash() -> void:
	var p := Profile.new()
	put(p.hold, &"scrap", 3)
	put(p.stash, &"scrap", 5)
	var ammo: Dictionary = ShipCrafting.recipes()[0]
	check(ShipCrafting.status(p, ammo) == ShipCrafting.OK, "ammo available with scrap in the hold")
	check(ShipCrafting.craft(p, ammo) == ShipCrafting.OK, "craft succeeds")
	check(ShipCrafting.have(p, &"scrap") == 1, "2 scrap taken from the hold (1 left)")
	check(ShipCrafting.have(p, &"ammo") == 60, "60 ammo placed in the hold")
	check(in_stash(p, &"scrap") == 5 and in_stash(p, &"ammo") == 0, "stash untouched")
	var q := Profile.load_profile()
	check(ShipCrafting.have(q, &"scrap") == 1 and ShipCrafting.have(q, &"ammo") == 60, "result survives save and load")


func test_stash_scrap_is_ignored() -> void:
	var p := Profile.new()
	put(p.stash, &"scrap", 10)
	var ammo: Dictionary = ShipCrafting.recipes()[0]
	check(ShipCrafting.status(p, ammo) == ShipCrafting.MISSING, "scrap only in the stash: MISSING")
	check(ShipCrafting.craft(p, ammo) == ShipCrafting.MISSING and in_stash(p, &"scrap") == 10, "craft refused, stash scrap kept")


func test_missing_when_hold_lacks_inputs() -> void:
	var p := Profile.new()
	put(p.hold, &"scrap", 1)
	var ammo: Dictionary = ShipCrafting.recipes()[0]
	check(ShipCrafting.status(p, ammo) == ShipCrafting.MISSING, "1 scrap: MISSING")
	var before := snapshot(p)
	check(ShipCrafting.craft(p, ammo) == ShipCrafting.MISSING, "craft refused")
	check(snapshot(p) == before, "hold unchanged")


func test_locked_by_trader_level() -> void:
	var p := Profile.new() # level 1
	put(p.hold, &"scrap", 3)
	var frag: Dictionary = ShipCrafting.recipes()[3]
	check(ShipCrafting.status(p, frag) == ShipCrafting.LOCKED, "frag locked at level 1")
	check(ShipCrafting.craft(p, frag) == ShipCrafting.LOCKED and ShipCrafting.have(p, &"scrap") == 3, "locked craft changes nothing")
	p.xp = Profile.xp_for_level(2)
	check(ShipCrafting.status(p, frag) == ShipCrafting.OK, "frag unlocked at level 2")


func test_full_hold_changes_nothing() -> void:
	var p := profile_at_level(3)
	fill_hold_with_alloy(p)
	var before := snapshot(p)
	var alloy_medkits: Dictionary = ShipCrafting.recipes()[4]
	check(ShipCrafting.status(p, alloy_medkits) == ShipCrafting.FULL, "3 medkits do not fit the freed cells: FULL")
	check(ShipCrafting.craft(p, alloy_medkits) == ShipCrafting.FULL, "craft refused")
	check(snapshot(p) == before, "hold unchanged")


func test_mid_output_failure_rolls_back() -> void:
	var p := profile_at_level(3)
	put(p.hold, &"alien_alloy", 1)
	put(p.hold, &"ammo", 30)
	var before := snapshot(p)
	ShipCrafting.fail_output_at = 2 # third medkit fails after two were placed
	var res := ShipCrafting.craft(p, ShipCrafting.recipes()[4])
	ShipCrafting.fail_output_at = -1
	check(res == ShipCrafting.FULL, "forced failure reports FULL")
	check(snapshot(p) == before, "hold exactly as before: alloy back, no medkits left")
	check(ShipCrafting.craft(p, ShipCrafting.recipes()[4]) == ShipCrafting.OK and ShipCrafting.have(p, &"medkit") == 3, "works again afterwards")
	var q := Profile.new()
	put(q.hold, &"ammo", 30)
	put(q.hold, &"scrap", 2)
	ShipCrafting.fail_output_at = 0
	ShipCrafting.craft(q, ShipCrafting.recipes()[0])
	ShipCrafting.fail_output_at = -1
	check(ShipCrafting.have(q, &"ammo") == 30 and ShipCrafting.have(q, &"scrap") == 2, "merged ammo and scrap restored")


func test_read_only_refuses_craft() -> void:
	var p := profile_at_level(5)
	put(p.hold, &"scrap", 5)
	var recipe: Dictionary = ShipCrafting.recipes()[0]
	p.read_only = true
	var before := snapshot(p)
	check(ShipCrafting.craft(p, recipe) == ShipCrafting.READ_ONLY, "read_only profile: craft refused")
	check(snapshot(p) == before, "read_only: hold unchanged")
	p.read_only = false
	check(ShipCrafting.craft(p, recipe) == ShipCrafting.OK, "normal profile still crafts")


func test_blueprint_recipe_not_craftable() -> void:
	var p := profile_at_level(5)
	put(p.hold, &"scrap", 5)
	var scope: Dictionary = Blueprints.recipe(&"bp_scope")
	check(not scope.is_empty() and scope not in ShipCrafting.recipes(), "scope recipe is not offered")
	check(ShipCrafting.status(p, scope) == ShipCrafting.UNAVAILABLE, "scope recipe: UNAVAILABLE")
	check(ShipCrafting.craft(p, scope) != ShipCrafting.OK, "craft refused")
	check(ShipCrafting.have(p, &"scrap") == 5 and ShipCrafting.have(p, &"scope") == 0, "hold unchanged")
	var cache: Dictionary = Blueprints.recipe(&"bp_ammo_cache") # a blueprint that makes a consumable still isn't one of the five
	check(ShipCrafting.status(p, cache) == ShipCrafting.UNAVAILABLE, "blueprint ammo cache recipe: UNAVAILABLE")
