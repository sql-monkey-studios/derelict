extends SceneTree
## Headless profile tests. Run: godot --headless --path . -s tests/test_profile.gd
## Saves to a temp path, never the real user://profile.json. Exits 1 on any failed check.

const TMP := "user://test_profile_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	test_round_trip()
	test_extract_moves_loadout_and_pouch_to_stash()
	test_extract_adopts_raid_inventory()
	test_death_clears_loadout_keeps_pouch()
	test_overflow_stays_in_loadout()
	test_free_kit_when_no_gun()
	test_no_free_kit_with_gun()
	test_scav_kit_and_cooldown()
	test_scav_gun_in_loadout_does_not_start_cooldown()
	test_scav_first_raid_ignores_cooldown()
	test_scav_round_trip()
	test_scav_kits_vary_by_seed_and_are_cheap()
	test_scav_kit_that_does_not_fit_changes_nothing()
	test_scav_only_for_a_broke_player()
	test_quick_move()
	test_bad_files_give_fresh_profile()
	test_atomic_save_and_bak()
	test_carried_guns_are_equipped()
	test_is_broke()
	test_buy_count_and_price()
	test_wear_armor()
	test_wear_armor_blocked_by_pocket_loot()
	test_loadout_rows()
	test_scav_pick_index()
	test_hardened_load()
	test_scav_deadline_self_heals()
	_cleanup()
	print("profile tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _cleanup() -> void:
	for suffix in ["", ".bak", ".tmp"]:
		var g := ProjectSettings.globalize_path(TMP + suffix)
		if DirAccess.dir_exists_absolute(g):
			DirAccess.remove_absolute(g)
		elif FileAccess.file_exists(TMP + suffix):
			DirAccess.remove_absolute(g)


func stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


func write_raw(text: String) -> void:
	var f := FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func count_id(inv: Inventory, id: StringName) -> int:
	var n := 0
	for s in inv.items():
		if s.def.id == id:
			n += s.count
	return n


func test_round_trip() -> void:
	_cleanup()
	var p := Profile.new()
	check(p.stash.width == 10 and p.stash.height == 8, "stash is 10x8")
	check(p.pouch.width == 2 and p.pouch.height == 2 and p.pouch.secure, "pouch is a secure 2x2")
	check(p.loadout.width == 10 and p.loadout.height == 6, "loadout is 10x6")
	p.stash.place(stack(&"rifle"), Vector2i(3, 1), true)
	p.stash.place(stack(&"ammo", 42), Vector2i(0, 7))
	p.loadout.place(stack(&"pistol"), Vector2i(5, 2))
	p.pouch.place(stack(&"medkit"), Vector2i(1, 0))
	check(p.save(), "save succeeds")
	var q := Profile.load_profile()
	var r := q.stash.item_at(Vector2i(3, 1))
	check(r != null and r.def.id == &"rifle" and r.rotated and r.pos == Vector2i(3, 1), "rotated rifle restored at its position")
	var a := q.stash.item_at(Vector2i(0, 7))
	check(a != null and a.def.id == &"ammo" and a.count == 42, "ammo count restored")
	check(q.loadout.item_at(Vector2i(5, 2)) != null and q.loadout.item_at(Vector2i(5, 2)).def.id == &"pistol", "loadout restored")
	check(q.pouch.item_at(Vector2i(1, 0)) != null and q.pouch.item_at(Vector2i(1, 0)).def.id == &"medkit", "pouch restored")
	var f := FileAccess.open(TMP, FileAccess.READ)
	var d = JSON.parse_string(f.get_as_text())
	f.close()
	check(int(d["version"]) == Profile.VERSION, "file carries the current version (3)")


func test_extract_moves_loadout_and_pouch_to_stash() -> void:
	_cleanup()
	var p := Profile.new()
	p.loadout.place(stack(&"alien_alloy"), Vector2i(0, 0))
	p.loadout.place(stack(&"ammo", 10), Vector2i(4, 0))
	p.pouch.place(stack(&"medkit"), Vector2i(0, 0))
	p.apply_extract()
	check(count_id(p.stash, &"alien_alloy") == 1 and count_id(p.stash, &"ammo") == 10, "loadout items land in the stash")
	check(count_id(p.stash, &"medkit") == 1, "pouch items land in the stash")
	check(p.loadout.items().is_empty() and p.pouch.items().is_empty(), "loadout and pouch are emptied")
	check(Profile.load_profile().stash.items().size() == 3, "extract was saved")


func test_extract_adopts_raid_inventory() -> void:
	_cleanup()
	var p := Profile.new()
	var raid_inv := Inventory.new()
	raid_inv.place(stack(&"scrap"), Vector2i(0, 0))
	p.apply_extract(raid_inv)
	check(count_id(p.stash, &"scrap") == 1, "items from a separate raid inventory reach the stash")


func test_death_clears_loadout_keeps_pouch() -> void:
	_cleanup()
	var p := Profile.new()
	p.stash.place(stack(&"scrap"), Vector2i(0, 0))
	p.loadout.place(stack(&"rifle"), Vector2i(0, 0))
	p.pouch.place(stack(&"medkit"), Vector2i(0, 0))
	p.apply_death()
	check(p.loadout.items().is_empty(), "death clears the loadout")
	check(count_id(p.pouch, &"medkit") == 1, "death keeps the pouch")
	check(count_id(p.stash, &"scrap") == 1, "death keeps the existing stash")
	var q := Profile.load_profile()
	check(q.loadout.items().is_empty() and count_id(q.pouch, &"medkit") == 1, "death was saved")


func test_overflow_stays_in_loadout() -> void:
	_cleanup()
	var p := Profile.new()
	# Fill the 10x8 stash with 20 2x2 alloys (every cell), leaving no room.
	for i in 20:
		p.stash.auto_place(stack(&"alien_alloy"))
	p.loadout.place(stack(&"rifle"), Vector2i(0, 0))
	p.apply_extract()
	check(count_id(p.loadout, &"rifle") == 1, "item that does not fit stays in the loadout until reconciled (#689)")
	check(count_id(p.stash, &"rifle") == 0, "overflow item is not in the stash")
	check(p.overflow_pending and p.overflow_items().size() == 1, "overflow is detected: pending, one overflow stack (#689)")
	check(Profile.load_profile().overflow_pending, "the pending flag is saved (#689)")


func test_free_kit_when_no_gun() -> void:
	_cleanup()
	var p := Profile.new()
	p.credits = 0
	p.loadout.place(stack(&"scrap"), Vector2i(0, 0))
	check(p.begin_raid(), "free kit issued with no gun")
	check(count_id(p.loadout, &"pistol") == 1 and count_id(p.loadout, &"ammo") >= 12,"kit is a pistol and ammo")


func test_no_free_kit_with_gun() -> void:
	for id in [&"pistol", &"rifle", &"smg"]:
		_cleanup()
		var p := Profile.new()
		p.loadout.auto_place(ItemStack.new(ItemDef.make(id, "gun", Vector2i(1, 2), 1.0)) if id == &"smg" else stack(id))
		check(not p.begin_raid(), "no free kit when carrying %s" % id)
		check(count_id(p.loadout, &"ammo") == 0, "no ammo added when carrying %s" % id)


func test_quick_move() -> void:
	_cleanup()
	var p := Profile.new()
	var s := stack(&"scrap")
	p.stash.place(s, Vector2i(0, 0))
	check(p.quick_move(s) and s.owner_inventory == p.loadout, "click moves stash -> loadout")
	check(p.quick_move(s) and s.owner_inventory == p.stash, "click moves loadout -> stash")
	check(p.quick_move(s, true) and s.owner_inventory == p.pouch, "shift-click moves to pouch")
	var big := stack(&"alien_alloy")
	p.stash.place(big, Vector2i(0, 0))
	check(not p.quick_move(big, true) and big.owner_inventory == p.stash, "shift-click that does not fit leaves item put")


func test_bad_files_give_fresh_profile() -> void:
	_cleanup()
	var p := Profile.load_profile()
	check(p.stash.items().is_empty(), "missing file gives a fresh profile")
	write_raw("{not json")
	check(Profile.load_profile().stash.items().is_empty(), "corrupt file gives a fresh profile")
	write_raw("[1,2]")
	check(Profile.load_profile().stash.items().is_empty(), "non-object file gives a fresh profile")
	write_raw('{"version": 99, "stash": [{"id":"rifle","count":1,"x":0,"y":0,"rot":false}], "loadout": [], "pouch": []}')
	check(Profile.load_profile().stash.items().is_empty(), "version mismatch gives a fresh profile")
	write_raw('{"version": 1, "stash": "oops", "loadout": [], "pouch": []}')
	check(Profile.load_profile().stash.items().is_empty(), "malformed grid gives a fresh profile")


func test_atomic_save_and_bak() -> void:
	_cleanup()
	var p := Profile.new()
	p.credits = 1234
	check(p.save(), "save succeeds")
	check(not FileAccess.file_exists(TMP + ".tmp"), "no .tmp left after save")
	check(Profile.load_profile().credits == 1234, "saved profile round-trips")
	# a failed temp write (a directory squats on .tmp) leaves the old save untouched
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(TMP + ".tmp"))
	p.credits = 99
	check(not p.save(), "save returns false when the temp write fails")
	check(Profile.load_profile().credits == 1234, "old save survives a failed save")
	_cleanup()
	# unreadable / newer-version saves are kept as .bak
	for raw in ['{"version": 99}', "not json", ""]:
		write_raw(raw)
		check(Profile.load_profile().stash.items().is_empty(), "bad save %s loads fresh" % raw)
		if raw.is_empty():
			check(not FileAccess.file_exists(TMP + ".bak"), "an empty save makes no .bak")
		else:
			check(FileAccess.file_exists(TMP + ".bak") and FileAccess.get_file_as_string(TMP + ".bak") == raw,
					"original bytes of %s kept in .bak" % raw)
		_cleanup()
	write_raw("old bak source")
	Profile.load_profile()
	write_raw("[1]")
	Profile.load_profile()
	check(FileAccess.get_file_as_string(TMP + ".bak") == "[1]", "a newer .bak replaces the older one")
	_cleanup()
	check(Profile.load_profile().stash.items().is_empty() and not FileAccess.file_exists(TMP + ".bak"),
			"missing file loads fresh and makes no .bak")
	# a save that cannot be opened (a directory squats on it) must not replace an earlier good .bak
	write_raw("good bak")
	DirAccess.rename_absolute(ProjectSettings.globalize_path(TMP), ProjectSettings.globalize_path(TMP + ".bak"))
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(TMP))
	Profile._keep_unreadable(TMP) # load_profile never reaches it for a directory, so call the backup step directly
	check(FileAccess.get_file_as_string(TMP + ".bak") == "good bak", "an unopenable save leaves an earlier .bak alone")
	_cleanup()
	# a complete .tmp with no real file (Windows crash window) is recovered
	var q := Profile.new()
	q.credits = 777
	q.save()
	DirAccess.rename_absolute(ProjectSettings.globalize_path(TMP), ProjectSettings.globalize_path(TMP + ".tmp"))
	check(Profile.load_profile().credits == 777, "a complete .tmp is recovered when the save is missing")
	_cleanup()
	# promotion failing (a directory squats on the real path, so the rename cannot land): the .tmp is still loaded
	# and a copy is kept as .bak, so the next save() cannot destroy the only good copy
	q.save()
	DirAccess.rename_absolute(ProjectSettings.globalize_path(TMP), ProjectSettings.globalize_path(TMP + ".tmp"))
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(TMP))
	check(Profile.load_profile().credits == 777, "a .tmp is still loaded when promoting it fails")
	check(FileAccess.file_exists(TMP + ".bak") and JSON.parse_string(FileAccess.get_file_as_string(TMP + ".bak")) is Dictionary,
			"a failed promotion keeps the recovered save as .bak")
	_cleanup()
	for mode in ["volatile", "read_only"]:
		var v := Profile.new()
		v.set(mode, true)
		v.save()
		check(not FileAccess.file_exists(TMP) and not FileAccess.file_exists(TMP + ".tmp") \
				and not FileAccess.file_exists(TMP + ".bak"), "%s profile writes nothing" % mode)
	_cleanup()


func test_carried_guns_are_equipped() -> void:
	var inv := Inventory.new()
	inv.auto_place(stack(&"rifle"))
	inv.auto_place(stack(&"ammo", 30))
	inv.auto_place(stack(&"pistol"))
	var ids := Main.carried_guns(inv).map(func(g: GunDef) -> StringName: return g.id)
	check(ids == [&"pistol", &"rifle"], "carried guns equip in slot order, pistol then rifle (got %s)" % [ids])
	check(Main.carried_guns(Inventory.new()).is_empty(), "an empty bag carries no guns")


# --- Scav run (#335) ---

func _scav_profile(clock: Array) -> Profile:
	var p := Profile.new()
	p.credits = 0 # broke (#419): the kit is only for a broke player
	p.now_fn = func() -> float: return clock[0]
	return p


func _kit_index(p: Profile) -> int:
	var has_bandage := count_id(p.loadout, &"bandage") == 1
	var has_battery := count_id(p.loadout, &"battery") == 1
	return 1 if has_bandage else (2 if has_battery else 0)


func test_scav_kit_and_cooldown() -> void:
	_cleanup()
	var clock := [1000.0]
	var p := _scav_profile(clock)
	check(p.scav_seconds_left() == 0.0, "scav ready on a fresh profile")
	check(p.begin_raid(1), "scav kit issued with no gun and no cooldown")
	check(count_id(p.loadout, &"pistol") == 1 and count_id(p.loadout, &"ammo") > 0, "kit holds a gun and ammo")
	check(p.scav_ready_at == 1000.0 + Profile.SCAV_COOLDOWN, "issuing starts the cooldown")
	check(p.free_kit_issued, "free_kit_issued set")
	# Lose the gun: still on cooldown, nothing issued.
	for s in p.loadout.items():
		p.loadout.remove(s)
	clock[0] = 1000.0 + 100.0
	check(not p.begin_raid(1), "no kit inside the cooldown")
	check(p.loadout.items().is_empty() and not p.free_kit_issued, "loadout stays empty during the cooldown")
	check(is_equal_approx(p.scav_seconds_left(), Profile.SCAV_COOLDOWN - 100.0), "seconds left counts down")
	clock[0] = 1000.0 + Profile.SCAV_COOLDOWN
	check(p.scav_seconds_left() == 0.0, "ready exactly at the deadline")
	check(p.begin_raid(1), "kit issued again after the cooldown")


func test_scav_gun_in_loadout_does_not_start_cooldown() -> void:
	_cleanup()
	var clock := [500.0]
	var p := _scav_profile(clock)
	p.loadout.auto_place(stack(&"rifle"))
	check(not p.begin_raid(), "no kit with a gun")
	check(p.scav_ready_at == 0.0, "cooldown not started with a gun")


func test_scav_first_raid_ignores_cooldown() -> void:
	_cleanup()
	var clock := [500.0]
	var p := _scav_profile(clock)
	p.tutorial_done = false
	p.scav_ready_at = 99999.0
	check(p.begin_raid(2), "first raid always issues a kit")


func test_scav_round_trip() -> void:
	_cleanup()
	var clock := [700.0]
	var p := _scav_profile(clock)
	p.begin_raid(0)
	var back := Profile.from_dict(p.to_dict())
	check(back != null and back.scav_ready_at == p.scav_ready_at, "scav_ready_at survives to_dict/from_dict")
	var old := p.to_dict()
	old.erase("scav_ready_at")
	var legacy := Profile.from_dict(old)
	check(legacy != null and legacy.scav_ready_at == 0.0 and legacy.scav_seconds_left(1.0) == 0.0, "old save loads as ready")


func test_scav_kits_vary_by_seed_and_are_cheap() -> void:
	var seen := {}
	for sd in 40:
		var clock := [0.0]
		var p := _scav_profile(clock)
		p.begin_raid(sd)
		seen[_kit_index(p)] = true
		var p2 := _scav_profile(clock)
		p2.begin_raid(sd)
		check(_kit_index(p2) == _kit_index(p), "same seed, same kit (%d)" % sd)
	check(seen.size() > 1, "different seeds give different kits")
	check(ScavKits.KITS.size() >= 3, "at least 3 kits")
	for i in ScavKits.KITS.size():
		var has_gun := false
		var has_ammo := false
		for s in ScavKits.stacks(i):
			has_gun = has_gun or Profile.GUN_IDS.has(s.def.id)
			has_ammo = has_ammo or s.def.id == &"ammo"
		check(has_gun and has_ammo, "kit %d has a gun and ammo" % i)
		check(ScavKits.value(i) < ItemRegistry.get_def(&"pistol").value, "kit %d worth under 200 cr" % i)


func test_scav_kit_that_does_not_fit_changes_nothing() -> void:
	_cleanup()
	var clock := [0.0]
	var p := _scav_profile(clock)
	for i in 200:
		p.loadout.auto_place(stack(&"alien_alloy"))
	var before := p.loadout.items().size()
	check(not p.begin_raid(0), "full loadout: no kit")
	check(p.loadout.items().size() == before and p.scav_ready_at == 0.0, "loadout unchanged, no cooldown")


func test_scav_only_for_a_broke_player() -> void:
	var price := Profile.cheapest_gun_price()
	check(price == 200, "cheapest gun price comes from the buy table (pistol 200)")
	# Gun in the stash: no kit, no cooldown.
	_cleanup()
	var clock := [1000.0]
	var p := _scav_profile(clock)
	p.stash.auto_place(stack(&"rifle"))
	check(not p.begin_raid(1), "no kit with a gun in the stash")
	check(p.scav_ready_at == 0.0 and not p.free_kit_issued, "stash gun: cooldown not started, flag false")
	# Credits at the threshold: no kit. One below: kit.
	p = _scav_profile(clock)
	p.credits = price
	check(not p.begin_raid(1), "no kit at credits == cheapest gun")
	check(p.scav_ready_at == 0.0 and not p.free_kit_issued, "threshold credits: cooldown not started, flag false")
	p.credits = price - 1
	check(p.begin_raid(1) and p.free_kit_issued, "kit one credit below the cheapest gun")
	check(p.scav_ready_at == 1000.0 + Profile.SCAV_COOLDOWN, "kit starts the cooldown")
	# Empty stash but a gun in the loadout: no kit.
	p = _scav_profile(clock)
	p.loadout.auto_place(stack(&"pistol"))
	check(not p.begin_raid(1), "no kit with a loadout gun and an empty stash")
	# Tutorial not done: always a kit, even with credits and a pending cooldown.
	p = _scav_profile(clock)
	p.tutorial_done = false
	p.credits = Profile.STARTING_CREDITS
	p.scav_ready_at = 99999.0
	check(p.begin_raid(2) and p.free_kit_issued, "first guided raid gets a kit despite credits")
	# Broke but cooling down: no kit.
	p = _scav_profile(clock)
	p.scav_ready_at = 1500.0
	check(not p.begin_raid(1), "broke player inside the cooldown gets no kit")


# --- Direct coverage (#474) ---

func _armor_piece(id: StringName, perk: StringName = &"") -> ItemStack:
	var s := stack(id)
	s.perk = perk
	return s


func test_is_broke() -> void:
	_cleanup()
	var price := Profile.cheapest_gun_price()
	var p := Profile.new()
	p.credits = price - 1
	check(p.is_broke(), "broke: no gun anywhere and credits below the cheapest gun")
	p.credits = price
	check(not p.is_broke(), "not broke with credits at the cheapest gun price")
	p.credits = 0
	p.loadout.auto_place(stack(&"pistol"))
	check(not p.is_broke(), "not broke with a gun in the loadout")
	p = Profile.new()
	p.credits = 0
	p.stash.auto_place(stack(&"rifle"))
	check(not p.is_broke(), "not broke with a gun only in the stash")
	_cleanup()


func test_buy_count_and_price() -> void:
	var ammo := ItemRegistry.get_def(&"ammo")
	check(Profile.buy_count(ammo) == ammo.max_stack, "buy_count of ammo is its max_stack")
	check(Profile.buy_count(ItemRegistry.get_def(&"pistol")) == 1, "buy_count of a gun is 1")
	check(Profile.buy_count(ItemRegistry.get_def(&"bandage")) == 1, "buy_count of a bandage is 1")
	check(Profile.buy_price(&"ammo") == ammo.value * ammo.max_stack, "buy_price of ammo is value * max_stack")


func test_wear_armor() -> void:
	_cleanup()
	var p := Profile.new()
	var gun := stack(&"pistol")
	p.stash.auto_place(gun)
	check(not p.wear_armor(gun) and gun.owner_inventory == p.stash, "wear_armor refuses a non-armor stack, nothing moved")
	var vest := _armor_piece(&"vest")
	p.stash.auto_place(vest)
	check(p.wear_armor(vest), "wear_armor wears a fitting piece")
	check(p.armor.piece(&"chest") == vest and not p.stash.items().has(vest), "the piece is worn and gone from the stash")
	var plate := _armor_piece(&"plate")
	p.loadout.auto_place(plate)
	check(p.wear_armor(plate), "wear_armor swaps over a worn piece")
	check(p.armor.piece(&"chest") == plate and vest.owner_inventory == p.loadout and not p.loadout.items().has(plate),
		"the old piece returns to the source inventory (loadout)")
	_cleanup()


func test_wear_armor_blocked_by_pocket_loot() -> void:
	_cleanup()
	var p := Profile.new()
	var vest := _armor_piece(&"vest", &"pockets")
	p.stash.auto_place(vest)
	check(p.wear_armor(vest), "a pockets piece is worn")
	var ammo := ItemStack.new(ItemRegistry.get_def(&"ammo"), 10)
	check(p.loadout.place(ammo, Vector2i(0, Profile.LOADOUT_SIZE.y)), "loot sits in the extra pocket row")
	var plate := _armor_piece(&"plate")
	p.stash.auto_place(plate)
	check(not p.wear_armor(plate), "cannot swap out a pockets piece while its row holds loot")
	check(p.armor.piece(&"chest") == vest and plate.owner_inventory == p.stash and ammo.owner_inventory == p.loadout
		and p.loadout.height == Profile.LOADOUT_SIZE.y + ArmorSet.POCKET_ROWS, "nothing moved")
	_cleanup()


func test_loadout_rows() -> void:
	_cleanup()
	var p := Profile.new()
	check(p.loadout_rows() == Profile.LOADOUT_SIZE.y, "loadout_rows is LOADOUT_SIZE.y without a pockets perk")
	var vest := _armor_piece(&"vest", &"pockets")
	p.stash.auto_place(vest)
	p.wear_armor(vest)
	check(p.loadout_rows() == Profile.LOADOUT_SIZE.y + ArmorSet.POCKET_ROWS, "a pockets perk adds ArmorSet.POCKET_ROWS")
	_cleanup()


func test_scav_pick_index() -> void:
	var stable := true
	var in_range := true
	for seed_value in range(100):
		var a := ScavKits.pick_index(seed_value)
		stable = stable and a == ScavKits.pick_index(seed_value)
		in_range = in_range and a >= 0 and a <= ScavKits.KITS.size() - 1
	check(stable, "pick_index is deterministic for a given seed")
	check(in_range, "pick_index stays within 0..KITS.size()-1 across 100 seeds")


# --- load hardening (#522) -----------------------------------------------------

func _base_dict() -> Dictionary:
	return {"version": 3, "stash": [], "loadout": [], "pouch": []}


func _gun_row(extra: Dictionary) -> Dictionary:
	var row := {"id": "pistol", "count": 1, "x": 0, "y": 0, "rot": false}
	row.merge(extra, true)
	return row


func _loaded_gun(extra: Dictionary) -> ItemStack:
	var d := _base_dict()
	d["stash"] = [_gun_row(extra)]
	var p := Profile.from_dict(d)
	if p == null or p.stash.items().is_empty():
		return null
	return p.stash.items()[0]


func test_hardened_load() -> void:
	var bad_values := {"null": null, "string": "abc", "array": [1], "dict": {"a": 1}}
	for label in bad_values:
		for field in ["battery", "credits", "xp", "scav_ready_at"]:
			var d := _base_dict()
			d[field] = bad_values[label]
			var p := Profile.from_dict(d)
			check(p != null, "%s %s still loads" % [field, label])
			if p == null:
				continue
			var ok := false
			match field:
				"battery": ok = p.battery_charge == 1.0
				"credits": ok = p.credits == Profile.STARTING_CREDITS
				"xp": ok = p.xp == 0
				"scav_ready_at": ok = p.scav_ready_at == 0.0
			check(ok, "%s %s falls back to its default" % [field, label])
	var d2 := _base_dict()
	d2["credits"] = -500
	check(Profile.from_dict(d2).credits == 0, "credits -500 loads as 0")
	d2["credits"] = INF
	check(Profile.from_dict(d2).credits == Profile.STARTING_CREDITS, "infinite credits falls back to the default")
	var d3 := _base_dict()
	d3["scav_ready_at"] = INF
	var p3 := Profile.from_dict(d3)
	check(p3.scav_seconds_left(1000.0) <= Profile.SCAV_COOLDOWN, "infinite scav_ready_at is capped at one cooldown")
	d3["scav_ready_at"] = 1e18
	check(Profile.from_dict(d3).scav_seconds_left(1000.0) <= Profile.SCAV_COOLDOWN, "huge scav_ready_at is capped at one cooldown")
	d3["scav_ready_at"] = 1000.0 + 300.0
	check(is_equal_approx(Profile.from_dict(d3).scav_seconds_left(1000.0), 300.0), "a valid scav_ready_at is unchanged")
	var d4 := _base_dict()
	d4["battery"] = NAN
	check(Profile.from_dict(d4).battery_charge == 1.0, "NaN battery falls back to full")
	var gun_def := ItemRegistry.get_def(&"pistol")
	for bad in [0, -3, null, "x", [2], INF]:
		var s := _loaded_gun({"max_dur": bad})
		check(s != null, "gun row with max_dur %s loads" % str(bad))
		if s == null:
			continue
		check(s.max_durability == gun_def.max_durability, "gun max_dur %s becomes the def max" % str(bad))
		check(s.durability >= 0.0 and s.durability <= s.max_durability, "durability stays within [0, max]")
		check(is_finite(float(Profile.sell_price(s))) and Profile.sell_price(s) >= 0, "sell_price finite for max_dur %s" % str(bad))
		check(Profile.repair_cost(s) >= 0, "repair_cost finite for max_dur %s" % str(bad))
	var big := _loaded_gun({"max_dur": gun_def.max_durability * 10.0})
	check(big.max_durability == gun_def.max_durability, "max_dur above the def max is clamped")
	for bad in [null, "x", [1], -4.0]:
		var s := _loaded_gun({"dur": bad})
		check(s != null and s.durability >= 0.0 and s.durability <= s.max_durability, "dur %s lands in [0, max]" % str(bad))
	var okay := _loaded_gun({"max_dur": gun_def.max_durability * 0.8, "dur": gun_def.max_durability * 0.5})
	check(is_equal_approx(okay.max_durability, gun_def.max_durability * 0.8) and is_equal_approx(okay.durability, gun_def.max_durability * 0.5), "valid gun durability is unchanged")
	# armor rows go through the same reader
	var d5 := _base_dict()
	d5["armor"] = {"chest": {"id": "vest", "max_dur": 0, "dur": null}}
	var p5 := Profile.from_dict(d5)
	check(p5 != null, "armor row with bad durability loads")
	for bad in [null, "x", [1], {"a": 1}]:
		var s2 := _loaded_gun({"count": bad, "x": bad, "y": bad})
		check(s2 != null and s2.count == 1, "grid count/x/y %s fall back to defaults" % str(bad))
	# lists
	var d6 := _base_dict()
	var seen := []
	for i in 500:
		seen.append("p%d" % i)
	d6["tutorial_seen"] = seen
	var rooms := []
	for i in 500:
		rooms.append("r%d" % i)
	d6["last_rooms"] = rooms
	var p6 := Profile.from_dict(d6)
	check(p6.tutorial_seen.size() == Profile.MAX_TUTORIAL_SEEN, "500 tutorial_seen entries load capped")
	check(p6.tutorial_seen[0] == "p0", "tutorial_seen cap keeps the first entries in order")
	check(p6.last_rooms.size() == Profile.MAX_LAST_ROOMS, "500 last_rooms entries load capped")
	d6["tutorial_seen"] = ["a", "b", "a", "c", "b"]
	check(Array(Profile.from_dict(d6).tutorial_seen) == ["a", "b", "c"], "tutorial_seen duplicates collapse, first-seen order kept")


func test_scav_deadline_self_heals() -> void:
	# A deadline far past one cooldown (corrupt value, or a clock set back) must expire, not lock the kit forever (#522).
	for bad in [1e14, 1e18, 1000.0 + 5.0 * 86400.0]:
		_cleanup()
		var clock := [1000.0]
		var p := _scav_profile(clock)
		p.scav_ready_at = bad
		check(is_equal_approx(p.scav_seconds_left(), Profile.SCAV_COOLDOWN), "far deadline %s reads one cooldown now" % str(bad))
		check(p.scav_ready_at == 1000.0 + Profile.SCAV_COOLDOWN, "far deadline %s is pulled in to now + cooldown" % str(bad))
		clock[0] = 1000.0 + Profile.SCAV_COOLDOWN + 1.0
		check(p.scav_seconds_left() == 0.0, "far deadline %s has expired one cooldown later" % str(bad))
		check(p.can_issue_scav_kit(), "far deadline %s: a broke player can get a kit one cooldown later" % str(bad))
	# Clock moved back by days after a kit was issued.
	var clock2 := [1.0e6]
	var p2 := _scav_profile(clock2)
	check(p2.begin_raid(1), "kit issued")
	for it in p2.loadout.items():
		p2.loadout.remove(it) # the gun is lost: broke again
	clock2[0] = 1.0e6 - 3.0 * 86400.0
	check(is_equal_approx(p2.scav_seconds_left(), Profile.SCAV_COOLDOWN), "clock set back: one cooldown left, not days")
	clock2[0] += Profile.SCAV_COOLDOWN + 1.0
	check(p2.scav_seconds_left() == 0.0 and p2.can_issue_scav_kit(), "clock set back: kit available one cooldown later")
