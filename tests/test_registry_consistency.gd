extends SceneTree
## Headless registry consistency tests (#483). Run: godot --headless --path . -s tests/test_registry_consistency.gd
## ItemRegistry.META, the item def list, GunRegistry and the bag grid must agree. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_meta_covers_defs()
	test_short_labels()
	test_defs_valid_and_fit_bag()
	test_guns_are_gun_items()
	test_unknown_ids()
	print("registry consistency tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_meta_covers_defs() -> void:
	var items: Array = ItemRegistry.all()
	check(items.size() > 0, "ItemRegistry has defs")
	for d: ItemDef in items:
		check(not String(d.short).is_empty(), "%s has a short label" % d.id)
		check(not d.description.strip_edges().is_empty(), "%s has a description" % d.id)
		if ItemRegistry.META.has(d.id):
			check(d.description == ItemRegistry.META[d.id][1], "%s description agrees with META" % d.id)
			check(d.short == ItemRegistry.META[d.id][0], "%s short agrees with META" % d.id)
	for id: StringName in ItemRegistry.META:
		check(ItemRegistry.get_def(id) != null, "META id %s has a def" % id)
		var entry: Array = ItemRegistry.META[id]
		check(entry.size() == 2, "META %s is [short, description]" % id)
		check(not String(entry[0]).is_empty(), "META %s short is non-empty" % id)
		check(not String(entry[1]).strip_edges().is_empty(), "META %s description is non-empty" % id)


func test_short_labels() -> void:
	var seen := {}
	for d: ItemDef in ItemRegistry.all():
		var n := d.short.length()
		check(n >= 2 and n <= 3, "%s short '%s' is 2-3 letters" % [d.id, d.short])
		check(d.short == d.short.to_upper(), "%s short '%s' is upper case" % [d.id, d.short])
		check(not seen.has(d.short), "short '%s' is unique (%s vs %s)" % [d.short, d.id, seen.get(d.short, "")])
		seen[d.short] = d.id
	for id: StringName in ItemRegistry.META:
		check(String(ItemRegistry.META[id][0]).length() == 3, "META %s short is exactly 3 letters" % id)


func test_defs_valid_and_fit_bag() -> void:
	var bag := Inventory.new()
	for d: ItemDef in ItemRegistry.all():
		check(d.is_valid(), "%s is_valid" % d.id)
		check(d.size.x <= bag.width and d.size.y <= bag.height, "%s size %s fits the %dx%d bag" % [d.id, d.size, bag.width, bag.height])


func test_guns_are_gun_items() -> void:
	var guns: Array = GunRegistry.all()
	check(guns.size() > 0, "GunRegistry has guns")
	for g: GunDef in guns:
		var d := ItemRegistry.get_def(g.id)
		check(d != null, "gun %s exists in ItemRegistry" % g.id)
		if d == null:
			continue
		check(d.has_durability(), "gun item %s has durability" % g.id)
		check(not d.is_armor(), "gun item %s is not armor" % g.id)
		check(d.name == g.name, "gun %s name agrees with its item" % g.id)


func test_unknown_ids() -> void:
	check(ItemRegistry.get_def(&"no_such_item") == null, "ItemRegistry unknown id is null")
	check(GunRegistry.get_def(&"no_such_gun") == null, "GunRegistry unknown id is null")
	check(GunRegistry.get_def(&"ammo") == null, "GunRegistry does not know non-gun item ids")
