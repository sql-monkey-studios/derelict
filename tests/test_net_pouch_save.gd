extends SceneTree
## A server crash must not duplicate a pouch item (#806; design.md "Server-owned profile").
## Run: godot --headless --path . -s tests/test_net_pouch_save.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet), with both profiles written to files.
## A "crash" is what the next server does with A's file: load it and resolve the abandoned raid as a death.
##   (a) nothing changes: no save
##   (b) a stack held on the cursor stays in the file, whole or split (a death would put it back)
##   (c) A drops its pouch stack and B takes it: A's file no longer holds it, so a crash leaves one copy
##   (d) units put from the cursor into the bag leave the file
##   (e) the loaner kit parked in B's pouch is not written, whole or split on the cursor
##   (f) a pouch loss in the tick B's extract is settled is on file before B banks
##   (g) lent kit the smuggler fee's own save wrote is rewritten out, even when it is all the pouch holds

const NetHarness := preload("res://tests/net_harness.gd")

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(60.0)
	await process_frame
	H.loadouts["a"] = func(p: Profile) -> void:
		_persist(p, "t_a")
		p.loadout.auto_place(_stack(&"rifle"))
		p.pouch.auto_place(_stack(&"medkit"))
		p.pouch.auto_place(_stack(&"ammo", 10))
	H.loadouts["b"] = func(p: Profile) -> void: _persist(p, "t_b")
	if await H.start():
		S = H.S
		A = H.A
		B = H.B
		if await H.wait(func() -> bool: return A.client.own_tick >= 0 and B.client.own_tick >= 0, "both own states"):
			await scenario_no_change()
			await scenario_held()
			await scenario_hand_over()
			await scenario_held_into_the_bag()
			await scenario_loaner()
			await scenario_saved_before_the_bank()
			await scenario_smuggler_fee()
	H.cleanup()
	print("net pouch save tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


## Records, at each result, the units of medkit and ammo A's file holds at that moment.
class FiledAtResult extends RaidResultSink:
	var path := ""
	var seen: Array[int] = []

	func receive(_player_id: String, _stats: RaidStats) -> void:
		var pouch := Profile.load_profile(path).pouch
		seen.append(pouch.count_of(&"medkit") + pouch.count_of(&"ammo"))


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


func _persist(p: Profile, login: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(H.S.profiles.dir))
	p.volatile = false
	p.path = S_path(login)


func S_path(login: String) -> String:
	return H.S.profiles.path_for(NetAuth.dev_player_id(login))


func _stack(id: StringName, count := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), count)


func _peer(id: int) -> NetServer.Peer:
	return S.server.peers[id]


## Units of `id` in the file's pouch.
func _filed(login: String, id: StringName) -> int:
	return Profile.load_profile(S_path(login)).pouch.count_of(id)


func _in_pouch(id: int, item: StringName) -> ItemStack:
	for s in _peer(id).pouch.items():
		if s.def.id == item:
			return s
	return null


func _cell(net: NetRaid, grid: StringName, cell: Vector2i, item: ItemStack, held: ItemStack, right := false) -> void:
	net.send_raid_intent({"action": RaidIntents.CELL, "grid": grid, "cell": cell, "right": right,
		"item": item.uid if item != null else 0, "held": held.uid if held != null else 0})
	await H.ticks(5)


func _open_bag(net: NetRaid) -> void:
	var p := _peer(net.my_id)
	if not p.looting.bag_open:
		net.send_raid_intent({"action": RaidIntents.BAG, "open": true})
		await H.wait(func() -> bool: return p.looting.bag_open, "the bag open")


func scenario_no_change() -> void:
	print("-- (a) nothing changes")
	await H.ticks(5)
	var p := _peer(A.my_id).profile
	var n := p.save_count
	await H.ticks(30)
	check(p.save_count == n, "(a) an unchanged pouch is not saved again (%d, %d)" % [n, p.save_count])
	check(_filed("t_a", &"medkit") == 1 and _filed("t_a", &"ammo") == 10, "(a) fixture: A's file holds its pouch")


func scenario_held() -> void:
	print("-- (b) held on the cursor")
	await _open_bag(A)
	var hold: StackCursor = _peer(A.my_id).looting.hold
	var med := _in_pouch(A.my_id, &"medkit")
	await _cell(A, RaidIntents.GRID_POUCH, med.pos, med, null)
	check(hold.held == med and _filed("t_a", &"medkit") == 1, "(b) a held pouch stack stays in the file")
	A.send_raid_intent({"action": RaidIntents.RELEASE})
	await H.ticks(5)
	var ammo := _in_pouch(A.my_id, &"ammo")
	await _cell(A, RaidIntents.GRID_POUCH, ammo.pos, ammo, null, true)
	check(hold.held != null and hold.held.count == 5 and _filed("t_a", &"ammo") == 10,
			"(b) a split half on the cursor is filed with the other half (%d)" % _filed("t_a", &"ammo"))
	A.send_raid_intent({"action": RaidIntents.RELEASE})
	await H.ticks(5)
	check(hold.held == null and _filed("t_a", &"ammo") == 10 and _filed("t_a", &"medkit") == 1, "(b) and after release")


func scenario_hand_over() -> void:
	print("-- (c) handed to B")
	await _open_bag(A)
	var pa := _peer(A.my_id)
	var pb := _peer(B.my_id)
	pb.avatar.global_position = pa.avatar.global_position
	var med := _in_pouch(A.my_id, &"medkit")
	A.send_raid_intent({"action": RaidIntents.DROP, "item": med.uid, "from": RaidIntents.GRID_POUCH})
	await H.ticks(5)
	var pile: LootContainer = pa.looting.last_drop
	if not check(pile != null and _in_pouch(A.my_id, &"medkit") == null, "(c) fixture: A dropped the medkit"):
		return
	check(_filed("t_a", &"medkit") == 0, "(c) A's file no longer holds the dropped medkit")
	B.send_raid_intent({"action": RaidIntents.OPEN, "container": pile.uid})
	if not check(await H.wait(func() -> bool: return pb.looting.current == pile, "B's pile open"), "(c) B opens it"):
		return
	var before := pb.avatar.inventory.count_of(&"medkit")
	B.send_raid_intent({"action": RaidIntents.TRANSFER, "item": med.uid, "from": RaidIntents.GRID_CONTAINER})
	await H.ticks(5)
	check(pb.avatar.inventory.count_of(&"medkit") == before + 1, "(c) B has the medkit")
	var crashed := Profile.load_profile(S_path("t_a"))
	crashed.read_only = true
	check(crashed.resolve_abandoned_raid() and crashed.pouch.count_of(&"medkit") == 0,
			"(c) after a crash A's pouch does not bring a second medkit back")
	B.send_raid_intent({"action": RaidIntents.CLOSE})
	await H.ticks(5)


func scenario_held_into_the_bag() -> void:
	print("-- (d) held, then put into the bag")
	await _open_bag(A)
	var pa := _peer(A.my_id)
	var hold: StackCursor = pa.looting.hold
	var bag := pa.avatar.inventory
	var ammo := _in_pouch(A.my_id, &"ammo")
	await _cell(A, RaidIntents.GRID_POUCH, ammo.pos, ammo, null)
	check(hold.held != null and _filed("t_a", &"ammo") == 10, "(d) picked up: still filed")
	var one := ItemStack.new(ItemRegistry.get_def(&"ammo"), 1)
	var free: Vector2i = bag.find_fit(one).pos
	await _cell(A, RaidIntents.GRID_BAG, free, null, hold.held, true)
	check(bag.count_of(&"ammo") == 1 and _filed("t_a", &"ammo") == 9,
			"(d) one unit put in the bag leaves the file (%d)" % _filed("t_a", &"ammo"))
	await _cell(A, RaidIntents.GRID_BAG, free, bag.item_at(free), hold.held)
	check(hold.held == null and _filed("t_a", &"ammo") == 0,
			"(d) the rest put down leaves the file (%d)" % _filed("t_a", &"ammo"))


func scenario_loaner() -> void:
	print("-- (e) the loaner kit in the pouch")
	await _open_bag(B)
	var pb := _peer(B.my_id)
	var kit: ItemStack = null
	for s in pb.avatar.inventory.items():
		if s.def.id == &"bandage" and pb.loaner.has(s.uid):
			kit = s
	if not check(kit != null, "(e) fixture: B holds the kit bandage"):
		return
	B.send_raid_intent({"action": RaidIntents.BAG_MOVE, "item": kit.uid, "from": RaidIntents.GRID_BAG})
	await H.ticks(5)
	check(_in_pouch(B.my_id, &"bandage") != null, "(e) fixture: the kit bandage is in B's pouch")
	check(_filed("t_b", &"bandage") == 0, "(e) a loaner parked in the pouch is not filed")
	var held := _in_pouch(B.my_id, &"bandage")
	await _cell(B, RaidIntents.GRID_POUCH, held.pos, held, null)
	await H.ticks(5)
	check(pb.looting.hold.held == held and _filed("t_b", &"bandage") == 0, "(e) nor is it filed from the cursor")
	B.send_raid_intent({"action": RaidIntents.RELEASE})
	await H.ticks(5)
	var ammo: ItemStack = null
	for s in pb.avatar.inventory.items():
		if s.def.id == &"ammo":
			ammo = s
	B.send_raid_intent({"action": RaidIntents.BAG_MOVE, "item": ammo.uid, "from": RaidIntents.GRID_BAG})
	await H.ticks(5)
	var parked := _in_pouch(B.my_id, &"ammo")
	if not check(parked != null and _filed("t_b", &"ammo") == 0, "(e) fixture: the kit ammo parked and not filed"):
		return
	await _cell(B, RaidIntents.GRID_POUCH, parked.pos, parked, null, true)
	check(pb.looting.hold.held != null and _filed("t_b", &"ammo") == 0,
			"(e) a split half of the loaner ammo is not filed either (%d)" % _filed("t_b", &"ammo"))
	B.send_raid_intent({"action": RaidIntents.RELEASE})
	await H.ticks(5)


func scenario_saved_before_the_bank() -> void:
	print("-- (f) A's loss is filed before B's extract is settled")
	var pa := _peer(A.my_id)
	var given := _stack(&"medkit")
	check(pa.pouch.auto_place(given), "(f) fixture: a medkit in A's pouch")
	await H.ticks(5)
	var sink := FiledAtResult.new()
	sink.path = S_path("t_a")
	S.result_sink = sink
	check(_filed("t_a", &"medkit") == 1, "(f) fixture: filed")
	pa.pouch.remove(given) # in the same frame as B's run ends: the next tick saves and settles
	_peer(B.my_id).run.end(Raid.Outcome.EXTRACTED)
	await H.ticks(3)
	check(sink.seen == [0], "(f) A's file had lost the medkit when B's result was settled (%s)" % [sink.seen])


func scenario_smuggler_fee() -> void:
	print("-- (g) the smuggler fee, only lent kit in the pouch")
	var pa := _peer(A.my_id)
	var lent := _stack(&"bandage")
	pa.loaner[lent.uid] = true
	pa.loaned[&"bandage"] = 1
	check(pa.pouch.items().is_empty() and pa.pouch.auto_place(lent), "(g) fixture: a lent bandage alone in A's pouch")
	await H.ticks(5)
	var index := 0
	while index < S.rules.zones.size() and S.rules.zones[index].kind != "smuggler":
		index += 1
	if not check(index < S.rules.zones.size(), "(g) fixture: the level has a smuggler zone"):
		return
	var z := S.rules.zones[index]
	pa.profile.credits = ExtractZone.SMUGGLER_FEE
	pa.avatar.global_position = z.global_position + z.size / 2.0
	if not check(await H.wait(func() -> bool: return z.has_player(pa.avatar), "A in the smuggler zone"), "(g) A is in it"):
		return
	# Called directly, then the save, with no frame between: the instant exit would otherwise settle A first.
	var paid := S.server._apply_rule_intent(pa, {"action": RaidIntents.PAY, "zone": index + 1})
	check(paid == RaidIntents.OK, "(g) fixture: A paid (%s)" % paid)
	S._save_pouches()
	check(_filed("t_a", &"bandage") == 0, "(g) the lent bandage is not left in A's file (%d)" % _filed("t_a", &"bandage"))
