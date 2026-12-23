extends SceneTree
## Headless scav-issue tests (#420, Q85b). Run: godot --headless --path . -s tests/test_scav_worthless.gd
## A scav kit's stacks are marked: sell for 0, cannot be salvaged, keep the mark through extract, moves, splits, save/load,
## and never merge with an unmarked stack.

const TMP := "user://test_scav_worthless_tmp.json"
var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	test_kit_stacks_are_marked()
	test_sells_for_zero()
	test_not_salvageable()
	test_mark_survives_extract_move_split()
	test_round_trip_and_old_save()
	test_never_merges()
	test_tooltip()
	test_panel_shows_scav_row_with_reason()
	test_kit_value_still_unmarked()
	test_dry_run_copy_keeps_mark()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("scav worthless tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func plain(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


func marked(id: StringName, n := 1) -> ItemStack:
	var s := plain(id, n)
	s.scav = true
	return s


func test_kit_stacks_are_marked() -> void:
	for i in ScavKits.KITS.size():
		var all := true
		for s in ScavKits.stacks(i):
			all = all and s.scav
		check(all, "every stack of kit %d is scav issue" % i)
	check(not plain(&"pistol").scav, "an ordinary stack is unmarked")


func test_sells_for_zero() -> void:
	check(Profile.sell_price(marked(&"pistol")) == 0, "marked pistol sells for 0")
	check(Profile.sell_price(marked(&"ammo", 24)) == 0, "marked ammo sells for 0")
	check(Profile.sell_price(plain(&"pistol")) > 0, "unmarked pistol still sells")
	var p := Profile.new()
	var s := marked(&"ammo", 12)
	p.stash.auto_place(s)
	var before := p.credits
	check(p.sell(s) == 0 and p.credits == before, "trader sell pays 0 credits")


func test_not_salvageable() -> void:
	var p := Profile.new()
	var g := marked(&"pistol")
	var g2 := plain(&"pistol")
	p.stash.auto_place(g)
	p.stash.auto_place(g2)
	check(Workbench.salvage_status(p, g) == Workbench.NOT_SALVAGEABLE_REASON, "marked pistol is rejected as not salvageable")
	check(Workbench.salvage_status(p, g2) == Workbench.OK, "unmarked pistol still salvages (control)")
	check(not Workbench.salvageable(p).has(g) and Workbench.salvageable(p).has(g2), "salvageable() omits only the marked stack")
	check(Workbench.salvage(p, g) == Workbench.NOT_SALVAGEABLE_REASON and p.stash.items().has(g), "salvage() refuses and changes nothing")


func test_mark_survives_extract_move_split() -> void:
	var p := Profile.new()
	var kit := marked(&"ammo", 24)
	p.loadout.auto_place(kit)
	p.apply_extract()
	var in_stash := false
	for s in p.stash.items():
		in_stash = in_stash or (s.def.id == &"ammo" and s.scav)
	check(in_stash, "mark survives extract (loadout to stash)")
	var q := Profile.new()
	var k := marked(&"ammo", 24)
	q.stash.auto_place(k)
	check(q.quick_move(k) and k.scav and k.owner_inventory == q.loadout, "mark survives quick-move")
	var part := q.loadout.split_stack(k, 10)
	check(part != null and part.scav and k.scav, "split keeps the mark on both halves")


func test_round_trip_and_old_save() -> void:
	var p := Profile.new()
	p.stash.auto_place(marked(&"ammo", 5))
	p.stash.auto_place(plain(&"bandage"))
	var d := p.to_dict()
	var rows: Array = d["stash"]
	var marks := 0
	for r in rows:
		if r.has("scav"):
			marks += 1
	check(marks == 1, "only the marked row carries a scav key")
	var back := Profile.from_dict(JSON.parse_string(JSON.stringify(d)))
	var ok_marked := false
	var ok_plain := false
	for s in back.stash.items():
		if s.def.id == &"ammo":
			ok_marked = s.scav
		elif s.def.id == &"bandage":
			ok_plain = not s.scav
	check(ok_marked and ok_plain, "mark survives to_dict/from_dict (through JSON), unmarked stays unmarked")
	for r in d["stash"]:
		r.erase("scav")
	var old := Profile.from_dict(d)
	var any := false
	for s in old.stash.items():
		any = any or s.scav
	check(old != null and not any, "an old save without the key loads unmarked")
	check(Profile.VERSION == 3, "no profile version bump")


func test_never_merges() -> void:
	var inv := Inventory.new(10, 8)
	var a := marked(&"ammo", 10)
	check(inv.auto_place(a), "marked ammo placed")
	var b := plain(&"ammo", 10)
	check(inv.auto_place(b), "unmarked ammo placed")
	check(inv.items().size() == 2 and a.count == 10 and b.count == 10, "marked and unmarked ammo stay separate stacks")
	check(a.merge_from(plain(&"ammo", 5)) == 0, "merge_from refuses across the mark")
	check(a.merge_from(marked(&"ammo", 5)) == 5, "two marked stacks still merge")


func test_tooltip() -> void:
	check(ItemTooltip.tooltip_for(marked(&"pistol")).contains("Scav issue"), "tooltip notes Scav issue")
	check(not ItemTooltip.tooltip_for(plain(&"pistol")).contains("Scav issue"), "no note on an ordinary stack")


func test_kit_value_still_unmarked() -> void:
	for i in ScavKits.KITS.size():
		check(ScavKits.value(i) > 0 and ScavKits.value(i) < ItemRegistry.get_def(&"pistol").value, "kit %d value is the unmarked trader value under 200" % i)


func test_panel_shows_scav_row_with_reason() -> void:
	var p := Profile.new()
	var cap := plain(&"cap")
	var kit_gun := marked(&"pistol")
	p.stash.auto_place(kit_gun)
	p.stash.auto_place(cap)
	var panel := WorkbenchPanel.new()
	panel.setup(p)
	panel.set_salvage_mode(true)
	check(panel._rows.size() == 2, "salvage mode lists the cap and the scav pistol (%d rows)" % panel._rows.size())
	check(panel.row(0).text.begins_with("Salvage ") and not panel.row(0).disabled, "salvageable row unchanged and enabled: " + panel.row(0).text + str(panel.row(0).disabled))
	check(panel.row(1).disabled, "the scav row is disabled")
	check(panel.row(1).text.contains("Scav issue") and panel.row(1).text.contains("can't be salvaged"), "the scav row shows the reason: " + panel.row(1).text)
	panel.craft(1) # a scripted or pad press that bypasses the disabled button
	check(kit_gun.owner_inventory == p.stash and p.credits == Profile.STARTING_CREDITS, "pressing the scav row salvages nothing")
	check(Workbench.salvage_status(p, kit_gun) == Workbench.NOT_SALVAGEABLE_REASON, "the reason is not_salvageable")
	check(panel.row(1).text.contains("Scav issue"), "still listed after the press")
	panel.free()


## Attachments._copy backs the attach/detach dry runs; a copy that dropped the mark would merge a scav stack the real
## grid never merges, and approve a move that then cannot place.
func test_dry_run_copy_keeps_mark() -> void:
	var inv := Inventory.new(4, 4)
	inv.auto_place(marked(&"ammo", 5))
	inv.auto_place(plain(&"ammo", 5))
	var c := Attachments._copy(inv, null)
	var marks := 0
	for s in c.items():
		marks += 1 if s.scav else 0
	check(c.items().size() == 2 and marks == 1, "Attachments._copy keeps the scav mark (%d stacks, %d marked)" % [c.items().size(), marks])
