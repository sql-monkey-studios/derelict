extends SceneTree
## Stash upgrades (#688): three paid tiers of +2 rows (credits plus alien alloy from the stash), saved on the profile,
## bought from the stash screen or by a server intent, with the server's own tier bounding stash cells.
## Run: godot --headless --path . -s tests/test_stash_upgrade.gd. Exits 1 on any failed check.

const CELL_PX := 20
const TMP := "user://test_stash_upgrade_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	await process_frame
	test_sizes()
	test_purchase_in_order()
	test_refusals()
	test_alloy_split_over_stacks()
	test_alloy_cost_edges()
	test_save_load_and_old_save()
	test_server_bounds_and_intent()
	await test_stash_screen()
	_cleanup()
	print("stash upgrade tests: %d checks, %d failed" % [_checks, _failures])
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


func _stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


## A profile with `credits` and `alloy` alien alloy in the stash.
func _rich(credits: int, alloy: int) -> Profile:
	var p := Profile.new()
	p.volatile = true
	p.credits = credits
	var def := ItemRegistry.get_def(&"alien_alloy")
	var left := alloy
	while left > 0:
		var k := mini(left, def.max_stack)
		p.stash.auto_place(ItemStack.new(def, k))
		left -= k
	return p


## Puts alien alloy into the stash until it holds `n`.
func _top_up(p: Profile, n: int) -> void:
	var def := ItemRegistry.get_def(&"alien_alloy")
	while p.stash.count_of(&"alien_alloy") < n:
		assert(p.stash.auto_place(ItemStack.new(def, 1)))


func test_sizes() -> void:
	var p := Profile.new()
	check(p.stash_tier == 0 and p.stash_size() == Vector2i(10, 8) and p.stash.height == 8, "a new profile is tier 0, 10x8")
	check(Profile.stash_size_for(1) == Vector2i(10, 10) and Profile.stash_size_for(2) == Vector2i(10, 12)
		and Profile.stash_size_for(3) == Vector2i(10, 14), "tiers 1-3 are 10x10, 10x12, 10x14")
	check(Profile.stash_size_for(9) == Vector2i(10, 14) and Profile.stash_size_for(-1) == Vector2i(10, 8), "tier is clamped")


func test_purchase_in_order() -> void:
	var p := _rich(8500, 3) # alien alloy is 2x2 and does not stack: 3 fit now, the rest comes with each bigger stash
	var costs := [[1000, 3, 10], [2500, 6, 12], [5000, 10, 14]]
	for i in 3:
		_top_up(p, [3, 6, 10][i])
		var c0 := p.credits
		var a0 := p.stash.count_of(&"alien_alloy")
		check(p.stash_upgrade_block() == "" and p.upgrade_stash(), "tier %d is bought" % (i + 1))
		check(c0 - p.credits == costs[i][0] and a0 - p.stash.count_of(&"alien_alloy") == costs[i][1],
			"tier %d charges exactly %d cr and %d alloy" % [i + 1, costs[i][0], costs[i][1]])
		check(p.stash_tier == i + 1 and p.stash.height == costs[i][2] and p.stash.width == 10, "the grid is now 10x%d" % costs[i][2])
	check(p.credits == 0 and p.stash.count_of(&"alien_alloy") == 0, "all three tiers cost 8500 cr and 19 alloy in total")
	check(p.next_stash_upgrade().is_empty() and not p.upgrade_stash() and p.stash_upgrade_block() != "", "no tier 4")


func test_refusals() -> void:
	var p := _rich(999, 5)
	check(not p.upgrade_stash() and p.stash_tier == 0 and p.credits == 999 and p.stash.count_of(&"alien_alloy") == 5
		and p.stash_upgrade_block().contains("1 more cr"), "short of credits: refused, nothing charged, reason names it")
	p = _rich(5000, 2)
	check(not p.upgrade_stash() and p.stash_tier == 0 and p.credits == 5000 and p.stash.count_of(&"alien_alloy") == 2
		and p.stash_upgrade_block().contains("1 more alloy"), "short of alloy: refused, reason names it")
	p = _rich(5000, 0)
	var held := _stack(&"alien_alloy", 20)
	p.loadout.auto_place(held) # alloy in the loadout does not count: it is taken from the stash
	check(not p.upgrade_stash(), "alloy outside the stash does not pay")
	p = _rich(2500, 10) # enough for tier 2 but not bought in order: tier 1 comes first and costs only tier 1
	var c0 := p.credits
	check(p.upgrade_stash() and p.stash_tier == 1 and c0 - p.credits == 1000, "an upgrade is always the NEXT tier, at its own price")
	check(not p.upgrade_stash() and p.stash_tier == 1 and p.stash.count_of(&"alien_alloy") == 7, "tier 2 is refused with 1500 cr and 7 alloy left")
	p = _rich(99999, 99)
	p.read_only = true
	check(not p.upgrade_stash() and p.stash_tier == 0, "a client mirror never upgrades")


func test_alloy_split_over_stacks() -> void:
	var p := Profile.new()
	p.volatile = true
	p.credits = 1000
	var def := ItemRegistry.get_def(&"alien_alloy")
	for i in 4: # alien alloy does not stack: four separate stacks, three are taken
		p.stash.auto_place(ItemStack.new(def, 1))
	check(p.stash.count_of(&"alien_alloy") == 4 and p.upgrade_stash() and p.stash.count_of(&"alien_alloy") == 1,
		"alloy is taken from the stash's stacks, one short")


## Each tier takes exactly its alloy (3/6/10, #710): one short is refused, the exact amount buys it and leaves none.
func test_alloy_cost_edges() -> void:
	var p := _rich(99999, 0)
	var need := [3, 6, 10]
	for i in 3:
		_top_up(p, need[i] - 1)
		check(p.stash.count_of(&"alien_alloy") == need[i] - 1 and not p.upgrade_stash() and p.stash_tier == i
			and p.stash_upgrade_block().contains("1 more alloy"), "tier %d is refused with %d alloy" % [i + 1, need[i] - 1])
		_top_up(p, need[i])
		check(p.upgrade_stash() and p.stash_tier == i + 1 and p.stash.count_of(&"alien_alloy") == 0,
			"tier %d buys with exactly %d alloy" % [i + 1, need[i]])


func test_save_load_and_old_save() -> void:
	var p := _rich(8500, 5)
	p.volatile = false
	p.path = TMP
	check(p.upgrade_stash(), "buy tier 1")
	_top_up(p, 10)
	check(p.upgrade_stash(), "buy tier 2")
	var item := _stack(&"bandage")
	p.stash.place(item, Vector2i(0, 11)) # a cell only a 10x12 stash has
	check(item.owner_inventory == p.stash, "an item sits in row 11")
	p.save()
	var loaded := Profile.load_profile(TMP)
	check(loaded.stash_tier == 2 and loaded.stash_size() == Vector2i(10, 12) and loaded.stash.height == 12, "the tier round trips")
	check(loaded.stash.item_at(Vector2i(0, 11)) != null and loaded.stash.item_at(Vector2i(0, 11)).def.id == &"bandage",
		"an item in an upgraded row survives the reload")
	var d := p.to_dict()
	d.erase("stash_tier")
	var old := Profile.from_dict(d)
	check(old != null and old.stash_tier == 0 and old.stash.height == 8, "an old save with no tier loads as tier 0, 10x8")
	for junk in [99, -3, "x", null, 2.0]:
		d["stash_tier"] = junk
		var j := Profile.from_dict(d)
		check(j != null and j.stash_tier in [0, 2, 3] and j.stash.height == Profile.stash_size_for(j.stash_tier).y,
			"a hand-edited tier %s loads inside the tiers" % [junk])
	_cleanup()


func test_server_bounds_and_intent() -> void:
	var s := NetServer.new(null)
	var p := _rich(1000, 3)
	s.add_peer(7, null, true, p)
	var peer: NetServer.Peer = s.peers[7]
	peer.in_raid = false
	var cell_row10 := NetIntent.sell("stash", Vector2i(0, 9))
	var forged := NetIntent.raw({"t": "upgrade_stash", "tier": 3}) # a client-chosen tier is a stray field
	check(NetIntent.decode(cell_row10).is_empty() and NetIntent.decode(cell_row10, Vector2i(10, 8)).is_empty()
		and not NetIntent.decode(cell_row10, Vector2i(10, 10)).is_empty(), "decode bounds a stash cell by the size it is given")
	check(NetIntent.decode(forged).is_empty() and not NetIntent.decode(NetIntent.upgrade_stash()).is_empty(),
		"an upgrade intent carries no tier")
	var rifle := _stack(&"rifle")
	p.stash.place(rifle, Vector2i(0, 0))
	var before := p.credits
	check(not s.receive_intent(7, NetIntent.sell("stash", Vector2i(0, 9))) and p.credits == before,
		"a tier-0 player's sell at row 9 is rejected by the server")
	check(s.receive_intent(7, NetIntent.upgrade_stash()) and p.stash_tier == 1 and p.credits == 0
		and p.stash.count_of(&"alien_alloy") == 0, "the upgrade intent is validated and charged by the server")
	var tall := _stack(&"bandage")
	p.stash.place(tall, Vector2i(0, 9))
	check(s.receive_intent(7, NetIntent.sell("stash", Vector2i(0, 9))) and tall.owner_inventory == null,
		"after the server-side upgrade, row 9 is in bounds")
	check(not s.receive_intent(7, NetIntent.sell("stash", Vector2i(0, 10))), "row 10 is still out of bounds at 10x10")
	var tier: int = p.stash_tier
	check(not s.receive_intent(7, NetIntent.upgrade_stash()) and p.stash_tier == tier, "an unaffordable online upgrade is refused")
	p.credits = 99999
	peer.in_raid = true
	check(not s.receive_intent(7, NetIntent.upgrade_stash()) and p.stash_tier == tier, "no upgrade mid-raid")
	check(NetIntent.apply(Profile.new(), {"t": "upgrade_stash"}) == false, "apply changes nothing for a broke profile")


func test_stash_screen() -> void:
	Profile.current = _rich(1000, 3)
	var s := StashScreen.new()
	root.add_child(s)
	await process_frame
	var prof := Profile.current
	check(s._upgrade_btn.text.contains("10x10") and s._upgrade_btn.text.contains("1000") and s._upgrade_btn.text.contains("3")
		and not s._upgrade_btn.disabled and s._upgrade_why.text == "", "the button shows the next tier and its cost, enabled")
	var grid: StashScreen.GridView = s._pad_nav[0]
	check(grid.inv == prof.stash and grid.size == Vector2(200, 160) and grid.visible_rows() == 8, "the 10x8 stash shows all 8 rows")
	s._upgrade_btn.pressed.emit()
	check(prof.stash_tier == 1 and prof.credits == 0 and grid.size == Vector2(200, 160) and grid.scroll == 0
		and prof.stash.height == 10, "pressing buys it; the grid is 10x10 and scrolls inside the same 160 px view")
	check(s._upgrade_btn.disabled and s._upgrade_btn.text.contains("10x12") and s._upgrade_btn.text.contains("2500")
		and s._upgrade_why.text.contains("2500 more cr") and s._upgrade_why.text.contains("6 more alloy"),
		"now disabled with its reason: the next cost shows and the shortfall is named")
	# Scrolling: wheel and cell mapping.
	grid.scroll_by(5)
	check(grid.scroll == 2 and grid.cell_at(Vector2(5, 5)) == Vector2i(0, 2), "scroll is held to the rows past the view; cells follow it")
	grid.scroll_by(-9)
	check(grid.scroll == 0, "scrolling back clamps at 0")
	# 10x14 top tier: the grid view and every control beside it still fit in 640x360.
	prof.credits = 99999
	_top_up(prof, 10)
	check(prof.upgrade_stash(), "reach 10x12")
	_top_up(prof, 20)
	check(prof.upgrade_stash(), "reach 10x14")
	s.refresh_stash_upgrade()
	check(prof.stash.height == 14 and grid.size == Vector2(200, 160) and grid.visible_rows() == 8,
		"at 10x14 the view stays 8 rows tall, so nothing below the stash moves")
	var screen_rect := Rect2(0, 0, 640, 360)
	var all_fit := true
	for c in s.find_children("*", "Control", true, false):
		var ctl := c as Control
		if ctl.visible and ctl.get_parent() == s and ctl.size.x > 0 and ctl is not StashScreen.HeldView and ctl is not ColorRect \
				and not screen_rect.encloses(Rect2(ctl.position, ctl.size)) and ctl.position.x < 640:
			all_fit = false
			print("  outside: %s %s %s" % [ctl.name, ctl.position, ctl.size])
	check(all_fit, "every control on the stash screen sits inside 640x360 at 10x14")
	grid.show_row(13)
	check(grid.scroll == 6 and grid.cell_at(Vector2(0, 159)) == Vector2i(0, 13), "the pad cursor walking to row 13 scrolls the last row into view")
	var far := _stack(&"rifle")
	check(prof.stash.place(far, Vector2i(0, 10)), "a rifle in row 10")
	grid.scroll_by(-9)
	grid.scroll_by(5) # rows 5..12 show
	check(grid.cell_at(Vector2(5, 5 * CELL_PX + 5)) == Vector2i(0, 10) and prof.stash.item_at(grid.cell_at(Vector2(5, 105))) == far,
		"a click on screen row 5 of the view lands on grid row 10")
	s.free()
	Profile.current = null
