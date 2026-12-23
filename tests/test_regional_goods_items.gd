extends SceneTree
## Headless tests for the regional goods item defs (#721, part of #74): sizes, value, no loot, no salvage, no 40% sale.
## Run: godot --headless --path . -s tests/test_regional_goods_items.gd

const SIZES := {
	&"fuel_cells": Vector2i(1, 1),
	&"ore": Vector2i(1, 1),
	&"medical_supplies": Vector2i(1, 1),
	&"alien_artifacts": Vector2i(2, 2),
}

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_defs()
	test_not_in_loot_tables()
	test_not_salvageable()
	test_not_sellable()
	print("regional goods item tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_defs() -> void:
	check(RegionalGoods.GOODS.size() == SIZES.size(), "the test covers every good (%d)" % RegionalGoods.GOODS.size())
	for id: StringName in RegionalGoods.GOODS:
		var d := ItemRegistry.get_def(id)
		check(d != null, "%s resolves in ItemRegistry" % id)
		if d == null:
			continue
		check(SIZES.has(id) and d.size == SIZES[id], "%s has the design size" % id)
		check(d.value == int(RegionalGoods.GOODS[id]["base"]), "%s value equals its base price" % id)
		check(d.max_stack > 1, "%s is stackable" % id)
		check(d.weight > 0.0, "%s has a weight" % id)
		check(d.short != "" and d.description != "", "%s has a short name and tooltip" % id)


func test_not_in_loot_tables() -> void:
	var tables := {}
	var consts: Dictionary = (load("res://scripts/loot/loot_table.gd") as GDScript).get_script_constant_map()
	for c: String in consts: # every pool is a const Array of {id, weight, min, max}
		var v: Variant = consts[c]
		if v is Array:
			tables[c] = v
	check(tables.size() > 5, "found the loot table constants (%d)" % tables.size())
	for name: String in tables:
		for entry in tables[name]:
			if entry is Dictionary and entry.has("id"):
				check(not RegionalGoods.GOODS.has(entry["id"]), "%s lists no regional good (%s)" % [name, entry["id"]])


func test_not_salvageable() -> void:
	for id: StringName in RegionalGoods.GOODS:
		var s := ItemStack.new(ItemRegistry.get_def(id), 1)
		check(not Workbench.can_salvage(s), "%s cannot be salvaged" % id)


func test_not_sellable() -> void:
	for id: StringName in RegionalGoods.GOODS:
		var p := Profile.new()
		var s := ItemStack.new(ItemRegistry.get_def(id), 1)
		p.stash.auto_place(s)
		check(Profile.sell_price(s) == 0, "%s has no 40%% trader price" % id)
		var before := p.credits
		check(p.sell(s) == 0 and p.credits == before and p.stash.items().has(s), "%s is not sold at the trader and stays put" % id)
