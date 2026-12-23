extends SceneTree
## Server raid events (#327, #36 follow-up to #268 and #267): the hull breach and the supply drop act on the server.
## Run: godot --headless --path . -s tests/test_net_events.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1), one server per scenario,
## no mobs (the harness's mobless server still runs the raid's seeded event). Real seeds, not forcing: the seed rolls the
## event (RaidEvents.roll), so the server takes exactly the path a real raid takes.
##   AC1: on a breach seed the zone RaidEvents.breach_index picks is breached from the start; an avatar standing in it
##     for longer than the extract time is not extracted, an avatar in an open zone is
##   AC2: the client builds the same level, derives the same index and shows that zone BREACHED (seeds BREACH_SEEDS); a
##     seed with no event (4242) has no breach on either side
##   AC3: on a supply seed there is no supply crate before the trigger time; after it exactly one more crate exists, a
##     vault crate at a crate spawn far from the origin; an avatar in reach takes an item by intent; a take out of reach
##     and a take of an unknown id are rejected and counted
##   AC4: a client with no sight of the supply crate gets no entry and no contents for it (N7a)

const NetHarness := preload("res://tests/net_harness.gd")
const WATCHDOG_SEC := 900.0
## Seeds whose event rolls (RaidEvents.roll): hull breach (index into the zones: 2, 1, 2) and supply drop.
const BREACH_SEEDS := [4, 9, 12]
const SUPPLY_SEED := 10
const NO_EVENT_SEED := 4242
const RAID_SEC := 120.0
const SUPPLY_RAID_SEC := 50.0

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var a_id := 0
var b_id := 0
var _checks := 0
var _ac1_done := false
var _drop_origin := Vector2.INF
var _drop_tick := -1
var _failures := 0


func _initialize() -> void:
	await process_frame
	var dog := create_timer(WATCHDOG_SEC, true, false, true)
	dog.timeout.connect(func() -> void:
		print("FAIL: watchdog (%.0f s)" % WATCHDOG_SEC)
		if H != null:
			H.cleanup()
		quit(1))
	for s: int in BREACH_SEEDS:
		await scenario_breach(s)
	if not _ac1_done:
		print("FAIL: no breach seed had a visible, openable breached zone for AC1")
		_failures += 1
	await scenario_no_event()
	await scenario_supply()
	print("net events tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


## A fresh harness and server on `seed_value` (the raid lasts `duration`), with its clients joined.
func _start(seed_value: int, duration: float, capture := false) -> bool:
	H = NetHarness.new(self)
	H.raid_duration = duration
	var ok: bool = await H.start(seed_value, capture)
	S = H.S
	A = H.A
	B = H.B
	a_id = H.a_id
	b_id = H.b_id
	# #358: NetRaid.surge_origin() is the first live peer in the server's peer dictionary, and which of A and B connects
	# first is up to ENet. The scenarios treat A as that peer (B moves without moving the drop), so A is the first peer.
	if ok and not S.server.peers.is_empty() and S.server.peers.keys()[0] == b_id:
		var t := A
		A = B
		B = t
		var tid := a_id
		a_id = b_id
		b_id = tid
	if not ok:
		print("FAIL: setup failed (seed %d): the harness did not start the server and both clients" % seed_value)
		_failures += 1
	return ok


func _end() -> void:
	H.cleanup()
	_checks += H.checks
	_failures += H.failures


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


func _peer(id: int) -> NetServer.Peer:
	return S.server.peers[id]


func _place(id: int, at: Vector2) -> void:
	var av := H.avatar(id)
	av.global_position = at
	av.velocity = Vector2.ZERO
	await H.ticks(12)


func _feet_in(z: ExtractZone) -> Vector2:
	return z.global_position + Vector2(z.size.x / 2.0, z.size.y - 1.0)


func _rejections(id: int) -> int:
	var n := 0
	for k in _peer(id).raid_rejected:
		n += int(_peer(id).raid_rejected[k])
	return n


# --- AC1, AC2 --------------------------------------------------------------------------------------------------------

func _count_zones(level: Level) -> int:
	var n := 0
	for c in level.get_children():
		n += 1 if c is ExtractZone else 0
	return n


func scenario_breach(seed_value: int) -> void:
	print("-- hull breach, seed %d" % seed_value)
	if not await _start(seed_value, RAID_SEC):
		_end()
		return
	var zones: Array[ExtractZone] = S.rules.zones
	check(RaidEvents.roll(seed_value) == RaidEvents.Kind.BREACH and S.events != null and S.events.kind == RaidEvents.Kind.BREACH,
		"the seed rolls a hull breach and the mobless server runs the event")
	var idx := zones.find(S.events.breached_zone) if S.events != null else -1
	check(idx >= 0 and zones[idx].breached and not zones[idx].is_open,
		"AC1: the server's breached zone (%d) is breached and shut at the start (raid clock %.2f s)" % [idx, RAID_SEC - S.rules.time_left])
	if idx < 0:
		print("FAIL: AC1: the server has no breached zone (index %d), so the rest of the breach checks cannot run" % idx)
		_failures += 1
		_end()
		return
	var n_breached := 0
	for z in zones:
		n_breached += 1 if z.breached else 0
	check(n_breached == 1, "AC1: exactly one zone is breached")
	# AC2: the client's zone at that index, derived from the seed alone
	var cz: Array[ExtractZone] = A.client_zones
	check(cz.size() == zones.size() and idx >= 0 and cz[idx].breached and cz[idx].label().contains("BREACHED")
		and cz[idx].zone_name == zones[idx].zone_name, "AC2: A's client zone %d reports BREACHED and is the server's zone (%s)" % [idx, zones[idx].zone_name])
	var client_idx := -1
	for i in cz.size():
		if cz[i].breached:
			client_idx = i
	var other_idx := -1
	for i in B.client_zones.size():
		if B.client_zones[i].breached:
			other_idx = i
	check(client_idx == idx and other_idx == idx, "AC2: the client's breached index (%d) equals the server's (%d), on both clients" % [client_idx, idx])
	var shown_ok := true
	for i in cz.size():
		shown_ok = shown_ok and cz[i].visible == (i == idx and not cz[i].concealed)
	check(shown_ok, "AC2: no client zone is drawn but the breached one, and that one only when it is not hidden (%s)" % zones[idx].kind)
	var mm := Minimap.new()
	mm.setup(A.level, H.avatar(a_id), null, null)
	mm.set_breached([A.client_breach] as Array[int])
	A.add_child(mm)
	await H.ticks(4)
	var shut := false
	for m in mm.markers():
		if m.kind == "extract" and m.name == zones[idx].zone_name:
			shut = not m.open
	check(shut, "AC2: the client's minimap draws the breached zone (%s) shut" % zones[idx].zone_name)
	mm.queue_free()
	var before_n := _count_zones(A.level)
	A._build_client_zones()
	check(before_n == A.level.extracts.size() and _count_zones(A.level) == A.level.extracts.size()
		and A.client_zones.size() == A.level.extracts.size(), "AC2: building the client zones twice leaves %d zones" % A.level.extracts.size())
	var bz := zones[idx]
	if not _ac1_done and idx >= 0 and not bz.concealed and bz.kind in ["open", "oneshot", "conditional"]:
		_ac1_done = true
		await _extract_scenario(zones, idx)
	_end()


## AC1 on a breach seed whose zone would otherwise be open: the breach alone keeps A out, while B extracts elsewhere.
func _extract_scenario(zones: Array[ExtractZone], idx: int) -> void:
	var bz := zones[idx]
	var twin := ExtractZone.new()
	twin.setup(bz.zone_name, Rect2(Vector2.ZERO, bz.size), bz.conditional, bz.kind)
	if twin.conditional:
		twin.open()
	check(twin.is_open, "AC1: fixture: an unbreached zone like it (%s) would be open" % bz.kind)
	twin.free()
	if bz.conditional:
		check(S.rules.power_switch.flip(false), "AC1: fixture: the server flips the power switch (the POWER intent's own call)")
	bz.open()
	check(not bz.is_open and bz.breached, "AC1: the breach is what refuses the opening of the breached zone (%s)" % bz.kind)
	var open_i := -1
	for i in zones.size():
		if i != idx and zones[i].is_open and not zones[i].breached and not zones[i].concealed:
			open_i = i
			break
	check(open_i >= 0, "fixture: an open, unbreached zone exists")
	if open_i < 0:
		return
	var pa := _peer(a_id)
	var pb := _peer(b_id)
	await _place(a_id, _feet_in(zones[idx]))
	await _place(b_id, _feet_in(zones[open_i]))
	await H.wait(func() -> bool: return zones[idx].has_player(pa.avatar) and zones[open_i].has_player(pb.avatar),
		"A in the breached zone, B in the open one")
	await H.wait(func() -> bool: return pb.run.is_over(), "B's extract", 30.0)
	await H.ticks(int(S.rules.extract_time * float(Engine.physics_ticks_per_second)) + 30)
	check(pb.run.outcome == Raid.Outcome.EXTRACTED, "AC1: B, in another open zone, extracted")
	check(not pa.run.is_over() and pa.run.extract_progress == 0.0 and zones[idx].has_player(pa.avatar),
		"AC1: A stood in the breached zone for more than the %.0f s extract time and was not extracted" % S.rules.extract_time)


func scenario_no_event() -> void:
	print("-- no event, seed %d" % NO_EVENT_SEED)
	if not await _start(NO_EVENT_SEED, RAID_SEC):
		_end()
		return
	var breached := 0
	for z in S.rules.zones:
		breached += 1 if z.breached else 0
	for z in A.client_zones:
		breached += 1 if z.breached else 0
	check(S.events.kind == RaidEvents.Kind.NONE and breached == 0 and A.client_zones.size() == S.rules.zones.size(),
		"AC2: a seed with no event breaches no zone, on the server or the client")
	_end()


# --- AC3, AC4 --------------------------------------------------------------------------------------------------------

func _crates() -> Array:
	var out := []
	for c in S.level.get_children():
		if c is LootContainer and (c as LootContainer).kind == LootContainer.Kind.CRATE:
			out.append(c)
	return out


## A container's contents as a sorted string of uid:def:count (the forged takes must leave it unchanged).
func _contents(inv: Inventory) -> String:
	var out := []
	for st in inv.items():
		out.append("%d:%s:%d" % [st.uid, st.def.id, st.count])
	out.sort()
	return ",".join(out)


func scenario_supply() -> void:
	print("-- supply drop, seed %d" % SUPPLY_SEED)
	if not await _start(SUPPLY_SEED, SUPPLY_RAID_SEC, true):
		_end()
		return
	var ev := S.events
	check(ev != null and ev.kind == RaidEvents.Kind.SUPPLY and is_equal_approx(ev.trigger_at, SUPPLY_RAID_SEC * 0.5),
		"the seed rolls a supply drop at half the raid (%.0f s)" % ev.trigger_at)
	var before := _crates()
	var origin := S.surge_origin()
	check(ev.supply_crate == null and before.size() == S.level.crate_spawns.size() + S.level.vault_crate_spawns.size(),
		"AC3: no supply crate at the start (%d crates, the level's own)" % before.size())
	# B waits, before the trigger, at the crate spawn farthest from where the drop will land (AC4). The origin is the first
	# live avatar (A), so moving B changes neither the origin nor the spot.
	var lvl_seed := S.level.layout_seed
	var spot_expected := RaidEvents.supply_spot(S.level, lvl_seed, origin)
	var spot := Vector2.INF
	for c: Vector2 in S.level.crate_spawns:
		if spot == Vector2.INF or c.distance_to(spot_expected) > spot.distance_to(spot_expected):
			spot = c
	await _place(b_id, spot)
	check(S.surge_origin() == origin and RaidEvents.supply_spot(S.level, lvl_seed, S.surge_origin()) == spot_expected,
		"AC4: fixture: moving B before the drop changes neither the drop origin nor the drop spot")
	await H.wait(func() -> bool: return ev.elapsed >= ev.trigger_at - 1.0, "the raid clock to near the trigger", SUPPLY_RAID_SEC)
	check(ev.elapsed < ev.trigger_at and ev.supply_crate == null and _crates().size() == before.size(),
		"AC3: no supply crate just before the trigger time (raid %.2f s of %.2f s)" % [ev.elapsed, ev.trigger_at])
	var guard := 0
	while ev.supply_crate == null and guard < 600:
		await H.ticks(1)
		guard += 1
	var crate := ev.supply_crate
	if crate == null:
		check(false, "AC3: the supply crate dropped")
		_end()
		return
	var t0 := S.server.tick
	_drop_origin = S.surge_origin()
	check(ev.elapsed >= ev.trigger_at,
		"AC3: the crate appeared at or after the trigger time (raid %.2f s, trigger %.2f s)" % [ev.elapsed, ev.trigger_at])
	var after := _crates()
	var fresh := after.filter(func(c: LootContainer) -> bool: return not before.has(c))
	check(after.size() == before.size() + 1 and fresh.size() == 1 and fresh[0] == crate and crate.is_inside_tree(),
		"AC3: exactly one more crate exists after the trigger time (%d -> %d)" % [before.size(), after.size()])
	check(crate.global_position == RaidEvents.supply_spot(S.level, lvl_seed, _drop_origin) and crate.global_position == spot_expected,
		"AC3: the crate stands at RaidEvents.supply_spot for the drop-time origin (%s, %.0f px away)"
		% [crate.global_position, crate.global_position.distance_to(_drop_origin)])
	var expect := Inventory.new(LootContainer.CRATE_GRID.x, LootContainer.CRATE_GRID.y) # the crate's own grid: a roll that does not fit is dropped
	LootTable.fill_vault(expect, LootTable.seed_for(S.level.loot_seed, 400), false)
	check(crate.kind == LootContainer.Kind.CRATE and not crate.inventory.items().is_empty()
		and _stack_defs(crate.inventory) == _stack_defs(expect), "AC3: the crate holds the vault table's contents for its seed")
	check(not S.server.container_relevant(b_id, crate),
		"fixture: B, %.0f px away, cannot see the supply crate" % spot.distance_to(crate.global_position))
	# AC3: forged requests first (A stands away from the crate)
	var pa := _peer(a_id)
	await _place(a_id, spot + Vector2(24, 0))
	var rej0 := _rejections(a_id)
	var reach0 := int(pa.raid_rejected.get(RaidIntents.REACH, 0))
	S._on_peer_packet(a_id, NetIntent.encode_raid({"action": RaidIntents.OPEN, "container": crate.uid}))
	await H.ticks(4)
	check(int(pa.raid_rejected.get(RaidIntents.REACH, 0)) == reach0 + 1 and pa.looting.current == null,
		"AC3: an OPEN of the supply crate out of reach is rejected and counted")
	var unk0 := int(pa.raid_rejected.get(RaidIntents.UNKNOWN, 0))
	S._on_peer_packet(a_id, NetIntent.encode_raid({"action": RaidIntents.OPEN, "container": crate.uid + 987654}))
	await H.ticks(4)
	check(int(pa.raid_rejected.get(RaidIntents.UNKNOWN, 0)) == unk0 + 1 and _rejections(a_id) == rej0 + 2,
		"AC3: an OPEN of a wrong container id is rejected and counted")
	var contents0 := _contents(crate.inventory)
	var rej_now := _rejections(a_id)
	var first_uid: int = crate.inventory.items()[0].uid
	S._on_peer_packet(a_id, NetIntent.encode_raid({"action": RaidIntents.TRANSFER, "item": first_uid, "from": RaidIntents.GRID_CONTAINER}))
	await H.ticks(4)
	check(_rejections(a_id) == rej_now + 1 and _contents(crate.inventory) == contents0
		and H.avatar(a_id).inventory.with_uid(first_uid).is_empty(),
		"AC3: a TRANSFER from the supply crate, out of reach with it not open, is rejected and counted; the crate is unchanged")
	# AC3: in reach, a real take by intent
	await _place(a_id, crate.global_position)
	await H.wait(func() -> bool: return A.client.containers.has(crate.uid), "the supply crate's entity to reach A")
	A.send_raid_intent({"action": RaidIntents.OPEN, "container": crate.uid})
	await H.wait(func() -> bool: return A.client.contents_id == crate.uid, "A's supply crate contents")
	rej_now = _rejections(a_id)
	S._on_peer_packet(a_id, NetIntent.encode_raid({"action": RaidIntents.TRANSFER, "item": first_uid + 987654, "from": RaidIntents.GRID_CONTAINER}))
	await H.ticks(4)
	check(_rejections(a_id) == rej_now + 1 and _contents(crate.inventory) == contents0,
		"AC3: a TRANSFER of a stack uid the open supply crate does not hold is rejected and counted; the crate is unchanged")
	var s: ItemStack = null
	for st in crate.inventory.items():
		if H.avatar(a_id).inventory.count_of(st.def.id) == 0:
			s = st
			break
	if s == null:
		check(false, "fixture: the supply crate holds a stack A can take")
	else:
		var u := s.uid
		A.send_raid_intent({"action": RaidIntents.TRANSFER, "item": u, "from": RaidIntents.GRID_CONTAINER})
		await H.wait(func() -> bool: return H.avatar(a_id).inventory.with_uid(u).size() == 1, "the stack in A's server bag")
		check(H.avatar(a_id).inventory.with_uid(u).size() == 1 and crate.inventory.with_uid(u).is_empty(),
			"AC3: A, in reach, took the %s from the supply crate by intent" % s.def.id)
	check(_rejections(a_id) == rej_now + 1, "AC3: the legitimate open and take were not rejected")
	# AC4: both leak windows start at the drop tick
	var t1 := S.server.tick
	check(not S.server.container_relevant(b_id, crate) and not B.client.containers.has(crate.uid) and B.client.contents_id != crate.uid,
		"AC4: truth: B never saw the supply crate (no entry, no open contents)")
	var truth := NetHarness.container_truth(crate)
	var b_out := _peer(b_id).outbox
	var b_rec := NetHarness.received_record(B.client)
	var out_leaks := NetHarness.leaks(b_out, crate.uid, truth, t0, t1, NetEvent.NS_CONTAINER)
	var rec_leaks := NetHarness.leaks(b_rec, crate.uid, truth, t0, t1, NetEvent.NS_CONTAINER)
	check(t1 > t0 and out_leaks.is_empty(), "AC4: no entry for the supply crate in B's outbox from the drop tick (%s)" % out_leaks)
	check(rec_leaks.is_empty(), "AC4: no entry for the supply crate in B's received record from the drop tick (%s)" % rec_leaks)
	var crate_stacks := []
	for st in expect.items():
		crate_stacks.append(st.uid)
	for st in crate.inventory.items():
		crate_stacks.append(st.uid)
	if s != null:
		crate_stacks.append(s.uid)
	for p: Array in [[b_out, "outbox"], [b_rec, "received record"]]:
		var seen := NetHarness.loot_uids(p[0], t0, t1)
		var hit := false
		for u in crate_stacks:
			hit = hit or seen.has(u)
		check(not hit, "AC4: no stack of the supply crate in B's %s from the drop tick" % p[1])
	var a_out := pa.outbox.filter(func(e: Array) -> bool: return e[1] == &"contents" and int(e[0]) >= t0)
	check(not a_out.is_empty(), "sanity: A's outbox holds the contents it was sent (%d)" % a_out.size())
	_end()


## The multiset of item defs a container holds, as a sorted string (uids and cells differ between two fills).
func _stack_defs(inv: Inventory) -> String:
	var out := []
	for st in inv.items():
		out.append("%s:%d" % [st.def.id, st.count])
	out.sort()
	return ",".join(out)
