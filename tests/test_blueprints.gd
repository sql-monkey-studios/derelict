extends SceneTree
## Headless blueprint tests (#378). Run: godot --headless --path . -s tests/test_blueprints.gd
## Saves to its own temp path, never the real profile. Exits 1 on any failed check.

const TMP := "user://test_blueprints_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	test_table()
	test_recipes_balance()
	test_drop_tables()
	test_rare_never_from_normal_sources()
	test_blueprints_only_from_locked_room()
	test_learn_adds_recipe_and_consumes_item()
	test_learn_refusals()
	test_learned_survives_save_load_and_death()
	test_learned_recipe_crafts()
	test_unlearned_sells()
	await test_panel()
	_cleanup()
	print("blueprint tests: %d checks, %d failed" % [_checks, _failures])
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


func inv_ids(inv: Inventory) -> Array:
	return inv.items().map(func(s: ItemStack) -> StringName: return s.def.id)


func test_table() -> void:
	var shorts := {}
	for d in Blueprints.DEFS:
		var def := ItemRegistry.get_def(d.id)
		check(def != null and def.max_stack == 1 and def.value > 0, "%s is a registered single-stack item with a value" % d.id)
		check(def.description.contains("workbench"), "%s describes learning it" % d.id)
		check(ItemIcons.has_icon(d.id), "%s has an icon" % d.id)
		check(not shorts.has(d.short), "short label %s is unique" % d.short)
		shorts[d.short] = true
	check(not Blueprints.ids_of(Blueprints.COMMON).is_empty() and not Blueprints.ids_of(Blueprints.RARE).is_empty(), "there are common and rare blueprints")
	check(Blueprints.is_rare(&"bp_plate_carrier") and not Blueprints.is_rare(&"bp_ammo_cache"), "the plate carrier is rare, the ammo cache is common")
	check(not Blueprints.is_blueprint(&"ammo") and Blueprints.recipe(&"ammo").is_empty(), "ammo is no blueprint")


## The workbench balance rule (tests/test_workbench.gd) holds for every blueprint recipe too.
func test_recipes_balance() -> void:
	for id in Blueprints.ids():
		var r := Blueprints.recipe(id)
		var inv := 0
		for pair in r.inputs:
			check(ItemRegistry.get_def(pair[0]) != null, "%s input %s exists" % [id, pair[0]])
			inv += ItemRegistry.get_def(pair[0]).value * pair[1]
		var out: int = ItemRegistry.get_def(r.output).value * r.count
		check(out <= inv, "%s: output %d <= input %d (no credits created)" % [id, out, inv])
		check(out * 100 > inv * Profile.SELL_PERCENT, "%s: output %d > 40%% of input %d" % [id, out, inv])


func _tables() -> Dictionary:
	return {"CRATE": LootTable.CRATE, "VAULT": LootTable.VAULT, "CAPTAIN_HIGH": LootTable.CAPTAIN_HIGH, "MOB_GUN": LootTable.MOB_GUN, "MOB_ARMOR": LootTable.MOB_ARMOR, "CRAWLER": LootTable.CRAWLER,
			"SPITTER": LootTable.SPITTER, "BRUTE": LootTable.BRUTE, "SCAV": LootTable.SCAV, "SCAV_GUN": LootTable.SCAV_GUN,
			"COMMON_BLUEPRINTS": LootTable.COMMON_BLUEPRINTS, "RARE_BLUEPRINTS": LootTable.RARE_BLUEPRINTS}


func test_drop_tables() -> void:
	for name in _tables():
		for e in _tables()[name]:
			check(ItemRegistry.get_def(e.id) != null, "%s entry %s exists" % [name, e.id])


func test_rare_never_from_normal_sources() -> void:
	for e in LootTable.COMMON_BLUEPRINTS:
		check(not Blueprints.is_rare(e.id), "the common blueprint roll holds only common blueprints (%s)" % e.id)
	for e in LootTable.RARE_BLUEPRINTS:
		check(Blueprints.is_rare(e.id), "the rare blueprint roll holds only rare blueprints (%s)" % e.id)
	for name in _tables():
		if name in ["VAULT", "CAPTAIN_HIGH", "RARE_BLUEPRINTS"]:
			continue # the only tables a rare blueprint may be rolled from (as the separate last roll)
		for e in _tables()[name]:
			check(not (Blueprints.is_blueprint(e.id) and Blueprints.is_rare(e.id)), "%s has no rare blueprint (%s)" % [name, e.id])
	var fills := {"crate": LootTable.fill_crate, "mob": LootTable.fill_mob, "crawler": LootTable.fill_crawler,
			"spitter": LootTable.fill_spitter, "brute": LootTable.fill_brute}
	var found := 0
	for name in fills:
		for seed in 3000:
			var inv := Inventory.new(10, 6)
			fills[name].call(inv, seed)
			for id in inv_ids(inv):
				found += 1 if Blueprints.is_blueprint(id) else 0
	for seed in 3000:
		var inv := Inventory.new(10, 6)
		LootTable.fill_scav(inv, seed, LootTable.scav_gun(seed))
		found += 1 if inv_ids(inv).any(func(id): return Blueprints.is_blueprint(id)) else 0
		var c := Inventory.new(10, 6)
		LootTable.fill_captain(c, seed)
		found += 1 if inv_ids(c).any(func(id): return Blueprints.is_blueprint(id)) else 0
	check(found == 0, "no blueprint drops from an ordinary crate, a mob body or the captain (%d found)" % found)


func test_blueprints_only_from_locked_room() -> void:
	var n := 4000
	var any := 0
	var rare := 0
	var common := 0
	for seed in n:
		var v := Inventory.new(10, 6)
		LootTable.fill_vault(v, seed)
		var ids := inv_ids(v)
		var bps := ids.filter(func(id): return Blueprints.is_blueprint(id))
		check(bps.size() <= 1, "a vault crate holds at most one blueprint (seed %d)" % seed)
		any += 1 if bps.size() > 0 else 0
		rare += 1 if ids.has(&"bp_plate_carrier") else 0
		common += 1 if ids.has(&"bp_ammo_cache") or ids.has(&"bp_medkit_assembly") else 0
	var rate := float(any) / n
	check(rate >= 0.09 and rate <= 0.15, "a vault crate rolls a blueprint 9-15%% of the time (%.3f)" % rate)
	check(rare > 0 and common > 0, "vault crates roll both rare (%d) and common (%d) blueprints" % [rare, common])
	check(rare < common, "the rare blueprint is less likely than the common ones (%d vs %d)" % [rare, common])
	var supply := 0
	for seed in n:
		var s := Inventory.new(10, 6)
		LootTable.fill_vault(s, seed, false)
		supply += inv_ids(s).filter(func(id): return Blueprints.is_blueprint(id)).size()
	check(supply == 0, "a supply-drop crate (outside the locked room) holds no blueprint (%d found)" % supply)
	var a := Inventory.new(10, 6)
	var b := Inventory.new(10, 6)
	LootTable.fill_vault(a, 77)
	LootTable.fill_vault(b, 77)
	check(inv_ids(a) == inv_ids(b), "the same seed gives the same vault contents")


func test_learn_adds_recipe_and_consumes_item() -> void:
	var p := Profile.new()
	var bp := stack(&"bp_ammo_cache")
	p.stash.auto_place(bp)
	check(Workbench.learnable(p) == [&"bp_ammo_cache"], "an unlearned blueprint in the stash is learnable")
	check(Workbench.recipes(p).size() == Workbench.RECIPES.size(), "no extra recipe before learning")
	check(Workbench.learn(p, &"bp_ammo_cache"), "learning succeeds")
	check(p.has_learned(&"bp_ammo_cache"), "the recipe is learned")
	check(Workbench.have(p, &"bp_ammo_cache") == 0, "the blueprint item is consumed")
	check(Workbench.recipes(p).size() == Workbench.RECIPES.size() + 1, "the recipe joins the workbench list")
	check(Workbench.recipes(p).back() == Blueprints.recipe(&"bp_ammo_cache"), "it sits after the built-in ones")
	check(Workbench.learnable(p).is_empty(), "nothing left to learn")
	var two := Profile.new()
	two.stash.auto_place(stack(&"bp_ammo_cache"))
	two.stash.auto_place(stack(&"bp_medkit_assembly"))
	Workbench.learn(two, &"bp_medkit_assembly")
	check(two.learned == PackedStringArray(["bp_medkit_assembly"]) and Workbench.have(two, &"bp_ammo_cache") == 1, "learning one leaves the other blueprint")


func test_learn_refusals() -> void:
	var p := Profile.new()
	check(not Workbench.learn(p, &"bp_ammo_cache"), "no blueprint in the stash: nothing to learn")
	var loose := stack(&"bp_ammo_cache")
	check(not p.learn_blueprint(loose), "a stack that is in no inventory cannot be learned")
	p.loadout.auto_place(loose)
	check(not p.learn_blueprint(loose) and p.learned.is_empty(), "a blueprint in the loadout is not learned (the stash only)")
	var plain := stack(&"scrap")
	p.stash.auto_place(plain)
	check(not p.learn_blueprint(plain) and p.learned.is_empty(), "a non-blueprint is not learned")
	p.stash.auto_place(stack(&"bp_ammo_cache"))
	Workbench.learn(p, &"bp_ammo_cache")
	p.stash.auto_place(stack(&"bp_ammo_cache"))
	check(not Workbench.learn(p, &"bp_ammo_cache"), "a duplicate of a learned blueprint is not consumed")
	check(Workbench.have(p, &"bp_ammo_cache") == 1 and p.learned.size() == 1, "the duplicate stays as a stash item to sell or trade")
	var mirror := Profile.new()
	mirror.read_only = true
	mirror.stash.auto_place(stack(&"bp_ammo_cache"))
	check(not Workbench.learn(mirror, &"bp_ammo_cache") and mirror.learned.is_empty(), "a client mirror never learns")


func test_learned_survives_save_load_and_death() -> void:
	var p := Profile.new()
	p.stash.auto_place(stack(&"bp_plate_carrier"))
	Workbench.learn(p, &"bp_plate_carrier")
	var q := Profile.load_profile()
	check(q.has_learned(&"bp_plate_carrier") and q.learned.size() == 1, "a learned recipe is saved and loaded")
	check(Workbench.have(q, &"bp_plate_carrier") == 0, "the consumed blueprint stays consumed after load")
	q.loadout.auto_place(stack(&"rifle"))
	q.apply_death()
	check(q.has_learned(&"bp_plate_carrier"), "a learned recipe survives death")
	check(Profile.load_profile().has_learned(&"bp_plate_carrier"), "and is still saved after death")
	var legacy := p.to_dict()
	legacy.erase("learned")
	check(Profile.from_dict(legacy).learned.is_empty(), "a save from before blueprints loads with none learned")
	var junk := p.to_dict()
	junk["learned"] = ["bp_plate_carrier", "bp_gone", 5, "bp_plate_carrier"]
	check(Profile.from_dict(junk).learned == PackedStringArray(["bp_plate_carrier"]), "an unknown or duplicate id in a save is dropped")
	junk["learned"] = "nope"
	check(Profile.from_dict(junk).learned.is_empty(), "a malformed learned list is ignored")


func test_learned_recipe_crafts() -> void:
	var p := Profile.new()
	p.stash.auto_place(stack(&"bp_ammo_cache"))
	Workbench.learn(p, &"bp_ammo_cache")
	var r: Dictionary = Workbench.recipes(p).back()
	check(Workbench.status(p, r) == Workbench.MISSING, "the learned recipe needs its inputs")
	p.stash.auto_place(stack(&"alien_alloy"))
	check(Workbench.craft(p, r) == Workbench.OK and Workbench.have(p, &"ammo") == 300 and Workbench.have(p, &"alien_alloy") == 0, "crafting it yields 300 ammo for 1 alloy")
	var rare := Profile.new()
	rare.stash.auto_place(stack(&"bp_plate_carrier"))
	Workbench.learn(rare, &"bp_plate_carrier")
	rare.stash.auto_place(stack(&"alien_alloy"))
	rare.stash.auto_place(stack(&"alien_alloy"))
	check(Workbench.craft(rare, Workbench.recipes(rare).back()) == Workbench.OK and Workbench.have(rare, &"plate") == 1, "the rare blueprint's recipe crafts a plate carrier")


func test_unlearned_sells() -> void:
	var p := Profile.new()
	var bp := stack(&"bp_plate_carrier")
	p.stash.auto_place(bp)
	var before := p.credits
	var paid := p.sell(bp)
	check(paid == 800 * Profile.SELL_PERCENT / 100 and p.credits == before + paid, "an unlearned blueprint sells to the trader at 40%% of its value (%d)" % paid)
	check(Workbench.have(p, &"bp_plate_carrier") == 0 and not p.has_learned(&"bp_plate_carrier"), "selling removes it and learns nothing")


func test_panel() -> void:
	var s: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	var p := Profile.new()
	Profile.current = p
	p.stash.auto_place(stack(&"bp_ammo_cache"))
	p.stash.auto_place(stack(&"bp_plate_carrier"))
	await process_frame
	root.add_child(s)
	var bench: Button
	for b in s.find_children("*", "Button", true, false):
		if b.text == "Workbench":
			bench = b
	var panel: WorkbenchPanel
	for c in s.get_children():
		if c is WorkbenchPanel:
			panel = c
	bench.button_pressed = true
	var base := Workbench.RECIPES.size()
	check(panel.row(base).text.begins_with("Learn Ammo Cache") and panel.row(base + 1).text.begins_with("Learn Plate Carrier"), "a Learn row per blueprint in the stash")
	var pr := Rect2(panel.global_position, panel.size)
	check(Rect2(Vector2.ZERO, Vector2(640, 360)).encloses(pr), "the panel with learn rows is on screen")
	for i in [base, base + 1]:
		var b := panel.row(i)
		check(pr.encloses(Rect2(b.global_position, b.size)), "learn row %d stays inside the panel" % i)
		var font := b.get_theme_font("font")
		for line in b.text.split("\n"):
			check(font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, b.get_theme_font_size("font_size")).x <= b.size.x - 8.0, "learn row line fits: \"%s\"" % line)
		check(b.get_theme_font_size("font_size") % 8 == 0, "learn row font is a multiple of 8")
	panel.craft(base) # learn the ammo cache
	check(p.has_learned(&"bp_ammo_cache") and Workbench.have(p, &"bp_ammo_cache") == 0, "pressing a learn row learns it and consumes the item")
	check(panel.row(base).text.begins_with("5.56 Ammo x300"), "the new recipe row replaces the learn row")
	check(panel.row(base + 1).text.begins_with("Learn Plate Carrier"), "the other blueprint still has its learn row")
	s.free()
	Profile.current = null
