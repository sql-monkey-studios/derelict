extends SceneTree
## Headless tests for the ship's hold and the boarding outcomes in Profile (#161): extract-to-hold (D1), a won boarding,
## a lost boarding (D2 kit rule, D7 hold loss, ship back at the hub), hull 0 (D4), save compatibility and quitting
## mid-boarding. Run: godot --headless --path . -s tests/test_pirates_profile.gd

const TMP := "user://test_pirates_profile_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	test_hold_size_matches_the_starter_ship()
	test_extract_to_hold_then_unload()
	test_unload_leftovers_stay_in_the_hold()
	test_boarding_win_keeps_the_hold()
	test_boarding_loss()
	test_lose_ship()
	test_save_compat_and_round_trip()
	test_mark_boarding_started_is_one_save()
	test_quit_mid_boarding()
	_cleanup()
	ShipState.snapshot = {}
	print("pirates profile tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _cleanup() -> void:
	for p in [TMP, TMP + ".tmp"]:
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(p))


func _stack(id: StringName, count := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), count)


func _ids(inv: Inventory) -> Array:
	var out := []
	for s in inv.items():
		out.append(s.def.id)
	out.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b)) # StringName's own sort is by hash
	return out


func _ship_dict() -> Dictionary:
	return {"fuel": 40.0, "x": 500.0, "y": 500.0, "heading": 0.0, "last_dock": "derelict_a", "waypoint": "derelict_b", "shield": 0.0, "hull": 50.0}


func test_hold_size_matches_the_starter_ship() -> void:
	check(Profile.HOLD_SIZE == ShipData.starter()["hold"], "Profile.HOLD_SIZE equals the starter ship's hold until ship types make it per ship")


func test_extract_to_hold_then_unload() -> void:
	var p := Profile.new()
	p.loadout.auto_place(_stack(&"pistol"))
	p.loadout.auto_place(_stack(&"scrap"))
	p.pouch.auto_place(_stack(&"battery"))
	p.raid_in_progress = true
	p.apply_extract_to_hold()
	check(_ids(p.hold) == [&"pistol", &"scrap"] and p.loadout.items().is_empty(), "an extract moves the bag into the hold")
	check(_ids(p.stash) == [&"battery"] and p.pouch.items().is_empty(), "the pouch goes to the stash as usual")
	check(not p.raid_in_progress, "the raid flag is cleared")
	p.unload_hold()
	check(p.hold.items().is_empty() and _ids(p.stash) == [&"battery", &"pistol", &"scrap"], "docking at the hub unloads the hold into the stash")


func test_unload_leftovers_stay_in_the_hold() -> void:
	var p := Profile.new()
	p.stash = Inventory.new(1, 1)
	p.stash.auto_place(_stack(&"ammo"))
	p.hold.auto_place(_stack(&"rifle"))
	p.unload_hold()
	check(_ids(p.hold) == [&"rifle"] and _ids(p.stash) == [&"ammo"], "what does not fit the stash stays in the hold")


func test_boarding_win_keeps_the_hold() -> void:
	var p := Profile.new()
	for id in [&"ammo", &"bandage", &"medkit", &"frag"]:
		p.hold.auto_place(_stack(id))
	p.loadout.auto_place(_stack(&"pistol"))
	p.loadout.auto_place(_stack(&"smg"))
	p.pouch.auto_place(_stack(&"scrap"))
	p.raid_in_progress = true
	p.boarding_in_progress = true
	p.apply_boarding_win()
	check(p.hold.items().size() == 6 and p.hold.count_of(&"pistol") == 1 and p.hold.count_of(&"smg") == 1, "a won boarding keeps the hold and adds the bag")
	check(p.loadout.items().is_empty() and p.pouch.items().is_empty() and _ids(p.stash) == [&"scrap"], "the bag is empty and the pouch is in the stash")
	check(not p.raid_in_progress and not p.boarding_in_progress, "both in-progress flags are cleared")


func test_boarding_loss() -> void:
	var p := Profile.new()
	var kept := Profile.new()
	for id in [&"ammo", &"bandage", &"medkit", &"frag", &"scrap", &"battery"]:
		p.hold.auto_place(_stack(id))
	p.loadout.auto_place(_stack(&"pistol"))
	p.pouch.auto_place(_stack(&"alien_alloy"))
	p.ship = _ship_dict()
	p.raid_in_progress = true
	p.boarding_in_progress = true
	p.save_count = 0
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var lost := p.apply_boarding_loss(null, rng)
	check(lost.size() == 3, "half of a 6-stack hold (3) is lost")
	check(p.hold.items().is_empty(), "the hold is empty after the loss")
	var in_stash := _ids(p.stash)
	in_stash.erase(&"alien_alloy")
	check(in_stash.size() == 3, "the other 3 stacks reach the stash")
	var dup := false
	for s in lost:
		dup = dup or in_stash.has(s.def.id)
	check(not dup, "a lost stack exists nowhere else")
	check(p.loadout.items().is_empty() and _ids(p.pouch) == [&"alien_alloy"], "D2: the bag is lost like a death, the pouch is kept")
	var hub := Sector.dock_by_id(Sector.HUB).position + Sector.UNDOCK_OFFSET
	check(p.ship["x"] == hub.x and p.ship["y"] == hub.y and p.ship["last_dock"] == "hub", "the ship is at the hub undock point")
	check(p.ship["shield"] == 60.0 and p.ship["hull"] == 100.0 and p.ship["fuel"] == 40.0 and p.ship["waypoint"] == "derelict_b", "full shield and hull, fuel and waypoint kept")
	check(ShipState.snapshot.get("x") == hub.x, "the in-memory snapshot is updated with the saved ship")
	check(p.save_count == 1, "one save for the whole outcome")
	var back := Profile.load_profile()
	check(back.hold.items().is_empty() and back.ship["last_dock"] == "hub" and not back.boarding_in_progress and not back.raid_in_progress, "the saved file reflects it")
	kept.free_kit_issued = false


func test_lose_ship() -> void:
	var p := Profile.new()
	p.hold.auto_place(_stack(&"scrap"))
	p.loadout.auto_place(_stack(&"pistol"))
	p.save_count = 0
	p.lose_ship(_ship_dict())
	check(p.hold.items().is_empty() and _ids(p.loadout) == [&"pistol"], "hull 0 empties the hold and keeps the loadout")
	check(p.save_count == 1 and Profile.load_profile().hold.items().is_empty(), "hull 0 is one save")


func test_save_compat_and_round_trip() -> void:
	var p := Profile.new()
	p.hold.auto_place(_stack(&"rifle"))
	p.hold.auto_place(_stack(&"ammo", 7))
	p.boarding_in_progress = true
	var d := p.to_dict()
	var back := Profile.from_dict(d)
	check(back != null and _ids(back.hold) == [&"ammo", &"rifle"] and back.hold.count_of(&"ammo") == 7 and back.boarding_in_progress, "a filled hold and the flag round-trip through to_dict and from_dict")
	p.save()
	var disk := Profile.load_profile()
	check(_ids(disk.hold) == [&"ammo", &"rifle"] and disk.boarding_in_progress, "a filled hold round-trips through the file")
	var old := Profile.new().to_dict()
	old.erase("hold")
	old.erase("boarding_in_progress")
	var loaded := Profile.from_dict(old)
	check(loaded != null and loaded.hold.items().is_empty() and not loaded.boarding_in_progress, "a profile without hold or the flag loads empty and false")
	var junk := Profile.new().to_dict()
	junk["hold"] = "not an array"
	check(Profile.from_dict(junk) == null, "a malformed hold is rejected like any bad grid")


func test_mark_boarding_started_is_one_save() -> void:
	var p := Profile.new()
	p.save_count = 0
	p.mark_boarding_started(_ship_dict())
	check(p.save_count == 1 and p.raid_in_progress and p.boarding_in_progress and ShipState.snapshot.get("x") == 500.0, "starting a boarding writes the ship and both flags in one save")


func test_quit_mid_boarding() -> void:
	ShipState.last_notice = ""
	var p := Profile.new()
	for id in [&"ammo", &"bandage", &"medkit", &"frag", &"scrap", &"battery"]:
		p.hold.auto_place(_stack(id))
	p.loadout.auto_place(_stack(&"pistol"))
	p.mark_boarding_started(_ship_dict())
	var relaunched := Profile.load_profile()
	check(relaunched.resolve_abandoned_raid(), "a boarding left in progress is resolved on the next launch")
	check(relaunched.hold.items().is_empty() and relaunched.stash.items().size() == 3 and relaunched.loadout.items().is_empty(), "same end state as a lost boarding")
	check(relaunched.ship["last_dock"] == "hub" and not relaunched.boarding_in_progress, "the ship is at the hub and the flag is cleared")
	check(relaunched.abandoned_loss.size() >= 1, "abandoned_loss is filled for the summary")
	check(ShipState.last_notice == "", "the profile itself never writes the static notice (the server resolves it too) (#631)")
	check(relaunched.abandoned_hold_loss.size() == 3, "the lost hold stacks are recorded for Boot")
	ShipState.last_notice = ""
	Boot.apply_abandoned_notice(relaunched)
	var names: Array[String] = []
	for st in relaunched.abandoned_hold_loss:
		names.append(st.def.name)
	check(names.size() == 3 and ShipState.last_notice == "Pirates took from your hold: " + ", ".join(names), "Boot sets the full notice with the lost item names (#631): " + ShipState.last_notice)
	ShipState.last_notice = ""
	var stash_after := relaunched.stash.items().size()
	check(not relaunched.resolve_abandoned_raid() and relaunched.stash.items().size() == stash_after, "a second call changes nothing")


func test_quit_mid_boarding_empty_hold_no_notice() -> void:
	ShipState.last_notice = ""
	var p := Profile.new()
	p.mark_boarding_started(_ship_dict())
	var relaunched := Profile.load_profile()
	check(relaunched.resolve_abandoned_raid(), "an empty-hold boarding is still resolved")
	Boot.apply_abandoned_notice(relaunched)
	check(ShipState.last_notice == "", "no hold stacks lost leaves the notice untouched (#631)")
	ShipState.last_notice = ""
