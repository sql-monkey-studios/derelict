extends SceneTree
## Raid rules and results on the server (#268 D1, #36 S6: S6.1-S6.5 and E5; design.md "Networking", "Raid rules and
## results"). Run: godot --headless --path . -s tests/test_net_raid_rules.gd
## In process on tests/net_harness.gd (server S and clients over real ENet on 127.0.0.1), seed 4242, the server's N7a
## outbox on, no mobs, and a short raid (the harness's debug-only duration override: the real clock still runs and ends
## the raid). A logs in with a real loadout (a rifle and ammo) and 400 credits on a profile saved to disk; B, C, D and E
## have empty loadouts, so each carries the N15 pistol kit (a loaner). A recording RaidResultSink replaces the log sink.
## The test moves server avatars directly (the server is the authority on positions) and picks the server's own zones,
## crates and doors.
##   S6.4: forged messages from D change no run and no result, each counted: a forged "extract" and "result" raid
##     intent, power and smuggler intents out of reach, a power intent out of sight (a wall between D's eye and the
##     switch), an unknown zone, a zone that is no smuggler's, garbage bytes, and result-shaped payloads on both intent
##     channels
##   power: D at the switch flips it with a POWER intent (ids only); the conditional zones open
##   vault: D's DOOR open is refused while it has no card; it loots the captain's ID from a captain's body and opens it
##   S6.3: C disconnects mid-raid: its avatar stays in the raid, killable, its profile open, no result yet; A kills it
##     with server bullets (one kill credited to A's run); C's result is KIA ("another player"), its body holds its kit,
##     A opens the body and takes the pistol, and no uid exists twice; E disconnects and stays alive to the clock's end
##   S6.1 + S6.5: A takes a crate item, pays the smuggler in its zone (credits -250, saved), a second payment is
##     rejected and counted, and A extracts there: its sink result and result event are EXTRACTED with the item, its
##     profile banked it, its avatar left the world; D is still in the raid, stepping, with no result
##   loaner: B (the kit) takes a crate item and extracts in an open zone: its profile banked the item and none of the
##     kit's stacks
##   N7a: every result payload in an outbox is that peer's own; each connected client got exactly its own result
##   S6.3 (T1, #268 F2, #363): C's window lapsed, so its login is refused played while it stays held; once C's result is settled, C's player id is refused if it logs in to the same raid again
##   F2 (T2, T6): F and G join with the kit and a bandage of their own in the pouch. F throws a real frag (a THROW
##     intent); its blast kills a wounded G: the kill is F's ({"Player": 1}) and G's killer "another player". G's own
##     pouch bandage survives the death; the kit bandage it parked beside it does not. F reloads through all its kit
##     ammo (the loan drawn down to 0), loots 20 rounds and extracts: it banks the looted rounds and its own bandage, no
##     kit stack
##   S6.2: the clock reaches 0: D (connected) is MIA, E (disconnected, alive) is KIA; every run ended exactly once, the
##     sink received exactly one result per avatar, raid_finished went out once, and the harness server did not quit
##   T3: D held a pile open as the clock ran out: its result closed the session, and a TRANSFER it sends (or had queued)
##     after its MIA is not applied, nor does a profile move bank anything; T4: a login after the clock ran out is refused

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 260.0
## The raid's length here (NetRaid.test_raid_duration): long enough for every scenario before S6.2.
const RAID_SEC := 80.0
## A's profile fixture: the credits it starts with (enough for one smuggler exit, with some left).
const A_CREDITS := 400
## The kit's stacks (N15): what a loaner looks like.
const KIT_ITEMS := [&"pistol", &"ammo", &"bandage"]

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var C: NetRaid
var D: NetRaid
var E: NetRaid
var F: NetRaid
var G: NetRaid
var a_id := 0
var b_id := 0
var c_id := 0
var d_id := 0
var e_id := 0
var f_id := 0
var g_id := 0
var a_pid := ""
var b_pid := ""
var c_pid := ""
var d_pid := ""
var e_pid := ""
var f_pid := ""
var g_pid := ""
var sink: RecordingSink
var _finished := 0
var _ended := {}
## N7a: result payloads already checked (peer|tick) and how many each peer got.
var _results_seen := {}
var _results_per_peer := {}
var _result_mismatch := PackedStringArray()


## Records every result the server hands its sink.
class RecordingSink extends RaidResultSink:
	var got: Array = [] # [player id, RaidStats]

	func receive(player_id: String, stats: RaidStats) -> void:
		got.append([player_id, stats])

	func of(player_id: String) -> Array:
		return got.filter(func(e: Array) -> bool: return e[0] == player_id)


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	test_units()
	test_avoid_last_rooms()
	test_avoid_list_is_capped_and_validated()
	H.loadouts["a"] = _fixture_a
	H.raid_duration = RAID_SEC
	if await _start():
		await scenario_forged()
		await scenario_power()
		await scenario_vault()
		await scenario_disconnect_kill()
		_scan_results()
		await scenario_extracts()
		_scan_results()
		await scenario_f2()
		_scan_results()
		await scenario_clock()
		_scan_results()
		check_n7a()
	H.cleanup()
	print("net raid rules tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


## A: a rifle and ammo, A_CREDITS credits, saved to a real file (so "saved at once" can be read back).
func _fixture_a(p: Profile) -> void:
	p.volatile = false
	p.path = H.S.profiles.path_for(NetAuth.dev_player_id("t_a"))
	p.credits = A_CREDITS
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"rifle")))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), 120))
	p.save()


# --- units ------------------------------------------------------------------------------------------------------------

func test_units() -> void:
	print("-- units")
	check(NetRaid.PROTOCOL_VERSION >= 11, "protocol 11 or later (raid rules and results; %d)" % NetRaid.PROTOCOL_VERSION)
	var st := RaidStats.new()
	var items: Array[ItemStack] = [ItemStack.new(ItemRegistry.get_def(&"rifle")), ItemStack.new(ItemRegistry.get_def(&"ammo"), 30)]
	st.record_items(items)
	st.record_exit("GROUND EAST", "smuggler", 61.5)
	st.record_kill(null)
	st.elapsed = 42.25
	st.killer = ""
	st.event_line = "Event: Surge"
	st.finish(Raid.Outcome.EXTRACTED, 77, 1, 3)
	var ev := NetEvent.result(9, st)
	check(NetEvent.valid(ev) and int(ev[0]) == NetEvent.RESULT, "a result event is a valid event")
	var back := NetEvent.result_stats(ev)
	check(back != null and back.outcome == Raid.Outcome.EXTRACTED and back.exit_name == "GROUND EAST"
		and back.exit_kind == "smuggler" and back.item_lines == st.item_lines and back.item_value == st.item_value
		and back.xp_gained == 77 and back.levels_gained == 1 and back.level_after == 3 and back.kills_by_type == {"Unknown": 1}
		and is_equal_approx(back.elapsed, 42.25) and back.event_line == "Event: Surge" and back.lines() == st.lines(),
		"the result event rebuilds the same RaidStats (summary lines %s)" % [back.lines() if back != null else []])
	var bad := [
		ev.slice(0, 14), ev.slice(0, 2) + [0] + ev.slice(3), ev.slice(0, 2) + [9] + ev.slice(3),
		ev.slice(0, 3) + [7] + ev.slice(4), ev.slice(0, 5) + [NAN] + ev.slice(6), ev.slice(0, 6) + [-1] + ev.slice(7),
		ev.slice(0, 7) + [[["x"]]] + ev.slice(8), ev.slice(0, 8) + [-5] + ev.slice(9), ev.slice(0, 11) + [[["Gunner", -1]]] + ev.slice(12),
		ev.slice(0, 11) + [{"Gunner": 1}] + ev.slice(12), ev.slice(0, 13) + [3] + ev.slice(14), ev.slice(0, 2) + ["1"] + ev.slice(3),
	]
	var refused := true
	for b in bad:
		refused = refused and not NetEvent.valid(b)
	check(refused, "malformed result events are refused (%d shapes)" % bad.size())
	var flags := NetLaunch.parse(PackedStringArray(["--server", "--net-raid-duration", "30"]), true)
	var release := NetLaunch.parse(PackedStringArray(["--server", "--net-raid-duration", "30"]), false)
	check(float(flags.raid_duration) == 30.0 and float(release.raid_duration) == 0.0 and release.error == "",
		"--net-raid-duration is read in a debug build only")
	check(NetIntent.decode_raid(NetIntent.encode_raid({"action": RaidIntents.POWER})) == {"action": RaidIntents.POWER}
		and NetIntent.decode_raid(NetIntent.encode_raid({"action": RaidIntents.PAY, "zone": 2})) == {"action": RaidIntents.PAY, "zone": 2},
		"POWER (no fields) and PAY (a zone id) are raid intents that carry ids only")
	check(NetIntent.decode_raid(NetIntent.encode_raid({"action": RaidIntents.PAY, "zone": 2, "credits": 0})) == null
		and NetIntent.decode_raid(NetIntent.encode_raid({"action": RaidIntents.POWER, "on": true})) == null,
		"a PAY or POWER carrying anything more (credits, an outcome) is malformed")


func test_avoid_last_rooms() -> void:
	print("-- #364 avoid last rooms")
	var dir := "user://test_364_profiles"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var store := ProfileStore.new()
	store.dir = dir
	var small := Vector2i(4, 2)
	var first := RoomLayout.assemble(21, RoomLibrary.all(), small)
	var p := Profile.new()
	p.path = store.path_for("dev_t364")
	p.last_rooms = first.room_ids()
	p.save()
	var known := store.known_last_rooms()
	check(Array(known).size() == first.room_ids().size() and Array(known).all(func(id: String) -> bool: return first.room_ids().has(id)),
		"a server raid reads the avoid list from the saved profiles' last_rooms (%d ids)" % known.size())
	var second := RoomLayout.assemble(22, RoomLibrary.all(), small, known)
	var ok := true
	for c in second.rooms:
		if not known.has(second.rooms[c].id):
			continue
		for r in RoomLibrary.all():
			if r.size == second.rooms[c].size and r.has_tag(second.roles[c]) and not known.has(r.id) and not second.room_ids().has(r.id):
				ok = false
	check(ok, "the second raid repeats a room of the first only where no unseen room of that role remained")
	var again := RoomLayout.assemble(22, RoomLibrary.all(), small, known)
	check(again.room_ids() == second.room_ids(), "the layout is deterministic from the seed and the avoid list")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(p.path))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(dir))


func test_avoid_list_is_capped_and_validated() -> void:
	print("-- #411 avoid list cap")
	var dir := "user://test_411_profiles"
	var abs_dir := ProjectSettings.globalize_path(dir)
	DirAccess.make_dir_recursive_absolute(abs_dir)
	var store := ProfileStore.new()
	store.dir = dir
	var every := PackedStringArray()
	for r in RoomLibrary.all():
		every.append(r.id)
	# Four profiles of 40 distinct fake ids each (160 ids), plus stray files whose names are not profile ids.
	var written: Array[String] = []
	for k in 4:
		var ids: Array = []
		for j in 40:
			ids.append("r%d_%d" % [k, j])
		var path := "%s/dev_t411_%d.json" % [dir, k]
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_string(JSON.stringify({"last_rooms": ids}))
		f.close()
		written.append(path)
	for stray in ["bad name.json", "..json", "x".repeat(40) + ".json", "notes.txt"]:
		var path := "%s/%s" % [dir, stray]
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_string(JSON.stringify({"last_rooms": ["stray_room"]}))
		f.close()
		written.append(path)
	var bad_ids := FileAccess.open(dir + "/dev_t411_ids.json", FileAccess.WRITE)
	bad_ids.store_string(JSON.stringify({"last_rooms": ["../escape", "", 5, "ok_room"]}))
	bad_ids.close()
	written.append(dir + "/dev_t411_ids.json")
	var known := store.known_last_rooms()
	check(known.size() == ProfileStore.MAX_AVOID_ROOMS, "the union is capped at MAX_AVOID_ROOMS (%d of %d)" % [known.size(), ProfileStore.MAX_AVOID_ROOMS])
	check(not known.has("stray_room"), "files whose name is not a valid profile id are ignored")
	check(not known.has("../escape") and not known.has(""), "ids that are not room ids are dropped")
	check(ProfileStore.MAX_AVOID_ROOMS >= every.size(), "the cap is not below the room library, so a normal server is unaffected")
	# Everything avoided (the capped list plus the whole library) still builds a full map: avoid is only a preference.
	var all_avoided := every.duplicate()
	all_avoided.append_array(known)
	var l := RoomLayout.assemble(31, RoomLibrary.all(), Vector2i(4, 2), all_avoided)
	check(l != null and l.rooms.size() > 0 and l.start != Vector2i(-1, -1) and l.extracts.size() >= 1,
		"with every room avoided the layout still builds")
	check(l.room_ids() == RoomLayout.assemble(31, RoomLibrary.all(), Vector2i(4, 2), all_avoided).room_ids(),
		"and it is deterministic from the seed and the avoid list")
	# The client takes an avoid list of exactly the cap and reproduces the layout from it.
	var info := [NetRaid.PROTOCOL_VERSION, 1, 2, 3, PackedStringArray(), "", 12.5, known]
	check(NetRaid._valid_raid_info(info), "a raid_info carrying a cap-sized avoid list is well-formed")
	info[7] = PackedStringArray(Array(known) + ["one_more"])
	check(not NetRaid._valid_raid_info(info), "one id over the cap is not")
	for path in written:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	DirAccess.remove_absolute(abs_dir)


# --- start ------------------------------------------------------------------------------------------------------------

func _start() -> bool:
	var started: bool = await H.start(SEED, true)
	S = H.S
	A = H.A
	B = H.B
	if not started:
		return false
	a_id = H.a_id
	b_id = H.b_id
	sink = RecordingSink.new()
	S.result_sink = sink
	S.raid_finished.connect(func() -> void: _finished += 1)
	check(S.rules != null and S.rules.server and S.rules.is_inside_tree() and is_equal_approx(S.rules.raid_duration, RAID_SEC),
		"the server runs one shared raid, its clock the test's short duration (%.0f s)" % (S.rules.raid_duration if S.rules != null else -1.0))
	if S.rules == null:
		return false
	S.rules.run_ended.connect(func(r: RaidRun) -> void: _ended[r] = int(_ended.get(r, 0)) + 1)
	C = await _join("C")
	D = await _join("D")
	E = await _join("E")
	if C == null or D == null or E == null:
		return false
	c_id = C.my_id
	d_id = D.my_id
	e_id = E.my_id
	a_pid = _peer(a_id).player_id
	b_pid = _peer(b_id).player_id
	c_pid = _peer(c_id).player_id
	d_pid = _peer(d_id).player_id
	e_pid = _peer(e_id).player_id
	var runs_ok := true
	for id: int in [a_id, b_id, c_id, d_id, e_id]:
		var p := _peer(id)
		runs_ok = runs_ok and S.rules.runs.has(p.run) and p.run.player == p.avatar and not p.run.is_over()
	check(runs_ok and S.rules.runs.size() == 5, "each avatar has one RaidRun in the shared raid (%d runs)" % S.rules.runs.size())
	check(_peer(a_id).loaner.is_empty() and _peer(b_id).loaner.size() == 3 and _peer(c_id).loaner.size() == 3,
		"the server records the kit stacks it lent each empty loadout (B %d, C %d), none for A's real loadout" % [
			_peer(b_id).loaner.size(), _peer(c_id).loaner.size()])
	check(not ("credits" in _peer(a_id)), "the per-avatar N15 credits are gone: the smuggler is paid from the server profile")
	return await H.wait(func() -> bool:
		return A.client.own_tick >= 0 and D.client.own_tick >= 0 and E.client.own_tick >= 0, "the own-state mirrors")


func _join(n: String) -> NetRaid:
	var r := H.branch(n)
	if r.start_client("127.0.0.1", H.port) != OK:
		check(false, "client %s starts" % n)
		return null
	if not await H.wait(func() -> bool: return r.client != null and S.server.peers.has(r.my_id), "client %s to join" % n):
		return null
	return r


# --- S6.4 -------------------------------------------------------------------------------------------------------------

func scenario_forged() -> void:
	print("-- S6.4 forged messages")
	var sw := S.rules.power_switch
	await _place(d_id, S.level.player_spawn)
	var smug := _zone_index("smuggler")
	var open_z := _zone_index("open")
	check(smug > 0 and open_z > 0 and sw != null, "fixture: the level has a smuggler zone (%d), an open zone (%d) and a power switch" % [smug, open_z])
	if smug <= 0 or open_z <= 0 or sw == null:
		return
	check(not sw.overlaps_body(H.avatar(d_id)) and not S.rules.zones[smug - 1].has_player(H.avatar(d_id)),
		"fixture: D at the spawn is neither at the switch nor in the smuggler zone")
	var prof0 := var_to_str(_peer(d_id).profile.to_dict())
	var ended0 := _ended.size()
	await _forge({"action": &"extract"}, RaidIntents.MALFORMED, "a forged \"extract\" raid intent")
	await _forge({"action": &"result", "outcome": Raid.Outcome.EXTRACTED}, RaidIntents.MALFORMED, "a forged \"result\" raid intent")
	await _forge({"action": RaidIntents.POWER}, RaidIntents.REACH, "a power intent out of reach")
	await _forge({"action": RaidIntents.PAY, "zone": smug}, RaidIntents.REACH, "a smuggler payment out of the zone")
	await _forge({"action": RaidIntents.PAY, "zone": 999}, RaidIntents.UNKNOWN, "a payment naming no zone")
	await _forge({"action": RaidIntents.PAY, "zone": open_z}, RaidIntents.STATE, "a payment to a zone that is no smuggler's")
	await _forge_bytes(PackedByteArray([NetIntent.RAID_MAGIC, 0xff, 0x00, 0x13, 0x37]), RaidIntents.MALFORMED, "garbage bytes")
	var shaped := PackedByteArray([NetIntent.RAID_MAGIC])
	var st := RaidStats.new()
	st.finish(Raid.Outcome.EXTRACTED, 5000, 3, 9)
	shaped.append_array(JSON.stringify(NetEvent.result(S.server.tick, st)).to_utf8_buffer())
	await _forge_bytes(shaped, RaidIntents.MALFORMED, "a result-shaped payload on the raid intent channel")
	var rejected0 := S.server.intents_rejected
	S._on_peer_packet(d_id, NetIntent.raw({"t": "result", "outcome": 1, "xp": 5000}))
	await physics_frame
	check(S.server.intents_rejected == rejected0 + 1, "a result-shaped profile intent is rejected and counted")
	await _forge_out_of_sight()
	check(_ended.size() == ended0 and sink.got.is_empty() and not _peer(d_id).run.is_over() and _peer(d_id).in_raid,
		"S6.4: no run ended and no result was produced by any forged message")
	check(var_to_str(_peer(d_id).profile.to_dict()) == prof0 and _result_payloads().is_empty(),
		"S6.4: D's server profile is unchanged and no outbox holds a result")


## A POWER intent from D standing at the switch, with a wall (a server-side fixture on the sight layer) between D's eye
## and the switch: BLOCKED, counted, and the switch stays off.
func _forge_out_of_sight() -> void:
	var sw := S.rules.power_switch
	var av := H.avatar(d_id)
	var side := 0.0
	for s in [1.0, -1.0]:
		await _place(d_id, sw.global_position + Vector2(s * 14.0, 0))
		if sw.overlaps_body(av) and absf(av.global_position.x - (sw.global_position.x + s * 14.0)) < 1.0:
			side = s
			break
	check(side != 0.0, "fixture: D stands at the power switch, overlapping it")
	if side == 0.0:
		return
	var wall := StaticBody2D.new()
	wall.collision_layer = LineOfSight.MASK
	wall.collision_mask = 0
	var cs := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = Vector2(2, 40)
	cs.shape = shape
	wall.add_child(cs)
	S.level.add_child(wall)
	wall.global_position = sw.global_position + Vector2(side * 4.0, -20.0)
	await H.ticks(3)
	await _forge({"action": RaidIntents.POWER}, RaidIntents.BLOCKED, "a power intent out of sight (a wall between)")
	check(not sw.is_on, "the switch stays off")
	wall.queue_free()
	await H.ticks(3)


# --- power, vault -----------------------------------------------------------------------------------------------------

func scenario_power() -> void:
	print("-- power switch")
	var sw := S.rules.power_switch
	if sw == null or not sw.overlaps_body(H.avatar(d_id)):
		check(false, "fixture: D still at the switch")
		return
	var conditional := S.rules.zones.filter(func(z: ExtractZone) -> bool: return z.conditional)
	check(not conditional.is_empty() and conditional.all(func(z: ExtractZone) -> bool: return not z.is_open),
		"fixture: the conditional zones are closed (%d)" % conditional.size())
	var applied0 := _peer(d_id).raid_applied
	D.send_raid_intent({"action": RaidIntents.POWER})
	await H.wait(func() -> bool: return sw.is_on, "the switch to flip")
	check(sw.is_on and _peer(d_id).raid_applied == applied0 + 1, "D's POWER intent at the switch flips it on the server")
	check(conditional.all(func(z: ExtractZone) -> bool: return z.is_open or z.breached), "the power opens the conditional zones")
	var n0 := _rejections(d_id)
	D.send_raid_intent({"action": RaidIntents.POWER})
	await H.wait(func() -> bool: return _rejections(d_id) > n0, "the second flip's rejection")
	check(int(_peer(d_id).raid_rejected.get(RaidIntents.STATE, 0)) >= 1, "a second flip is rejected (state) and counted")


func scenario_vault() -> void:
	print("-- vault and the captain's ID")
	var vault: VaultDoor = null
	for d: Door in S.doors:
		if d is VaultDoor:
			vault = d
	var vc: LootContainer = null
	for c in S.level.get_children():
		if c is LootContainer and S.level.vault_crate_spawns.has((c as LootContainer).global_position):
			vc = c
	check(vault != null and vc != null and vault.is_locked(), "fixture: the level has a locked vault door and vault crates")
	if vault == null or vc == null:
		return
	var outside := -signf(vc.global_position.x - vault.global_position.x)
	await _place(d_id, vault.global_position + Vector2(outside * 14.0, 0))
	var pd := _peer(d_id)
	var refused0 := _count_events(D.client, NetEvent.REFUSED)
	D.send_raid_intent({"action": RaidIntents.DOOR, "door": vault.uid, "open": true})
	await H.wait(func() -> bool: return _count_events(D.client, NetEvent.REFUSED) > refused0, "D's REFUSED event")
	check(vault.is_locked() and not vault.target_open, "without the captain's ID the vault door stays locked (REFUSED to D)")
	var body := LootContainer.captain_body(1234)
	S.level.add_child(body)
	body.global_position = H.avatar(d_id).global_position + Vector2(outside * 8.0, 0)
	await H.ticks(3)
	var card: ItemStack = null
	for s in body.inventory.items():
		if s.def.id == VaultDoor.KEY_ID:
			card = s
	check(card != null, "fixture: a captain's body holds the captain's ID")
	if card == null:
		return
	D.send_raid_intent({"action": RaidIntents.OPEN, "container": body.uid})
	await H.wait(func() -> bool: return pd.looting.current == body, "D's view of the captain's body")
	D.send_raid_intent({"action": RaidIntents.TRANSFER, "item": card.uid, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return H.avatar(d_id).inventory.with_uid(card.uid).size() == 1, "the ID in D's bag")
	D.send_raid_intent({"action": RaidIntents.CLOSE})
	await H.wait(func() -> bool: return pd.looting.current == null, "D's body view closed")
	D.send_raid_intent({"action": RaidIntents.DOOR, "door": vault.uid, "open": true})
	await H.wait(func() -> bool: return not vault.is_locked(), "the vault door to open")
	check(not vault.is_locked() and vault.target_open, "carrying the looted captain's ID, D's DOOR intent opens the vault door")


# --- S6.3 -------------------------------------------------------------------------------------------------------------

func scenario_disconnect_kill() -> void:
	print("-- S6.3 a disconnected avatar stays, is killed and looted")
	var spawn := S.level.player_spawn
	var far := _far_spot()
	await _place(d_id, far)
	await _place(e_id, far + Vector2(20, 0))
	await _place(b_id, far + Vector2(40, 0)) # out of A's line of fire
	await _place(a_id, spawn)
	await _place(c_id, spawn + Vector2(40, 0))
	var pc := _peer(c_id)
	var pe := _peer(e_id)
	var av_c := pc.avatar
	var parked_c := _park_kit(pc, &"bandage") # the loaner farm: a kit stack parked in the pouch must not survive a death
	check(parked_c != 0 and pc.pouch.with_uid(parked_c).size() == 1, "fixture: C parked its kit bandage in the pouch")
	var kit_c := _uids(av_c.inventory)
	var c_prof := pc.profile
	C.multiplayer.multiplayer_peer.close()
	E.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return pc.disconnected and pe.disconnected, "C's and E's disconnects on the server")
	await H.ticks(20)
	var at := av_c.global_position
	check(S.server.peers.has(c_id) and av_c.is_inside_tree() and av_c.is_in_group(&"damageable") and not pc.kia
		and pc.in_raid and not pc.run.is_over() and sink.of(c_pid).is_empty(),
		"S6.3: C's avatar stays in the raid after its disconnect: in the world, damageable, its run open, no result")
	check(pc.profile == c_prof and S.profiles.open(c_pid, false) == c_prof, "C's server profile stays open")
	await H.ticks(30)
	check(av_c.global_position.distance_to(at) < 0.5, "C's avatar stands still with no input")
	pc.disconnected_tick -= int(NetRaid.RECONNECT_WINDOW_SEC * Engine.physics_ticks_per_second) + 1 # #363: C's window lapsed
	var dup := H.branch("C2")
	dup.config["dev_login"] = "t_c"
	dup.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return dup.login_error != "", "the same id's late login to be refused")
	check(dup.login_error == "played" and pc.disconnected, "#363: past the reconnect window the same player id is refused (played) and its avatar stays held")
	H.free_branch(dup)
	# A kills C with server bullets.
	var av_a := H.avatar(a_id)
	var i := 0
	var until := Time.get_ticks_msec() + 15000
	while not pc.kia and Time.get_ticks_msec() < until:
		av_a.ammo = av_a.gun.magazine_size
		A.client.input_override.aim = (av_c.damage_center() - (av_a.global_position + av_a.shoulder_local())).angle()
		A.client.input_override.buttons = NetInput.FIRE_PRESSED | (NetInput.FIRE_HELD if i % 2 == 0 else 0)
		i += 1
		await physics_frame
	A.client.input_override.buttons = 0
	check(pc.kia and pc.body != null, "S6.3: A killed the disconnected C with server bullets")
	if not pc.kia or pc.body == null:
		return
	var body := pc.body
	await H.wait(func() -> bool: return not sink.of(c_pid).is_empty(), "C's result")
	var res: Array = sink.of(c_pid)
	var cs: RaidStats = res[0][1] if not res.is_empty() else null
	check(res.size() == 1 and cs.outcome == Raid.Outcome.KIA and cs.killer == NetServer.PVP_KILLER,
		"S6.3: C's result is KIA, killed by \"%s\" (never a peer id or name)" % (cs.killer if cs != null else "?"))
	var stored := Profile.load_profile(S.profiles.path_for(c_pid))
	check(stored.loadout.items().is_empty() and not _overlaps(_uids(stored.stash), kit_c),
		"C's saved profile lost its loadout (the death rule) and banked nothing")
	check(parked_c != 0 and stored.pouch.with_uid(parked_c).is_empty() and pc.pouch.with_uid(parked_c).is_empty(),
		"loaner: the kit stack C parked in its pouch is gone from the saved KIA profile (and not in the body)")
	await H.wait(func() -> bool: return not S.server.peers.has(c_id), "C's peer to close")
	check(not S.server.peers.has(c_id) and body.is_inside_tree() and _uids(body.inventory) == kit_c,
		"after its result C's peer closed, and its body still holds everything it carried (%s)" % _contents(body.inventory))
	# T1 (#268 F2): one run per player per raid. Back in, C would get a fresh kit and walk to its own body.
	var refused0 := S.refused
	var again := H.branch("C3")
	again.config["dev_login"] = "t_c"
	again.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return again.login_error != "", "C's rejoin after its result to be refused")
	check(again.login_error == "played" and again.client == null and S.refused == refused0 + 1
		and not S.server.peers.values().any(func(q: NetServer.Peer) -> bool: return q.player_id == c_pid),
		"T1: after its result C cannot log in to the same raid again (played): no avatar, no kit, its body untouched")
	H.free_branch(again)
	var run_a := _peer(a_id).run
	check(run_a.stats.kills_by_type == {"Player": 1} and run_a.kill_xp == 0,
		"the kill is credited once to A's run (%s)" % run_a.stats.kills_by_type)
	# A loots C's body.
	await _place(a_id, body.global_position + Vector2(-6, 0))
	A.send_raid_intent({"action": RaidIntents.OPEN, "container": body.uid})
	await H.wait(func() -> bool: return _peer(a_id).looting.current == body, "A's view of C's body")
	var pistol: ItemStack = null
	for s in body.inventory.items():
		if s.def.id == &"pistol":
			pistol = s
	if pistol == null:
		check(false, "fixture: C's body holds its pistol")
		return
	A.send_raid_intent({"action": RaidIntents.TRANSFER, "item": pistol.uid, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return av_a.inventory.with_uid(pistol.uid).size() == 1, "C's pistol in A's bag")
	A.send_raid_intent({"action": RaidIntents.CLOSE})
	await H.wait(func() -> bool: return _peer(a_id).looting.current == null, "A's body view closed")
	check(av_a.inventory.with_uid(pistol.uid).size() == 1 and body.inventory.with_uid(pistol.uid).is_empty(),
		"S6.3: A took C's pistol from the body after C's result was applied")
	var counts := _server_uids()
	for inv: Inventory in [stored.stash, stored.loadout, stored.pouch]:
		for s in inv.items():
			counts[s.uid] = int(counts.get(s.uid, 0)) + 1
	var dups := []
	for k: int in counts:
		if int(counts[k]) != 1:
			dups.append(k)
	check(dups.is_empty(), "S6.3: no item uid exists twice across the server's inventories, bodies and C's saved profile (%s)" % [dups])


## A spot far from the spawn (the farthest crate from it): where D and E wait out of the fight.
func _far_spot() -> Vector2:
	var spawn := S.level.player_spawn
	var best := spawn
	for c in S.level.get_children():
		if c is LootContainer and (c as LootContainer).kind == LootContainer.Kind.CRATE \
				and c.global_position.distance_to(spawn) > best.distance_to(spawn):
			best = c.global_position
	return best


# --- S6.1, S6.5, loaner -----------------------------------------------------------------------------------------------

func scenario_extracts() -> void:
	print("-- S6.1 + S6.5: A pays the smuggler and extracts with loot; loaner: B extracts with the kit")
	var pa := _peer(a_id)
	var pb := _peer(b_id)
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	var kit_b := pb.loaner.keys()
	var a_item := await _loot(a_id, A, KIT_ITEMS + [&"rifle"])
	var b_item := await _loot(b_id, B, KIT_ITEMS + [a_item.def.id if a_item != null else &""])
	if a_item == null or b_item == null:
		return
	# The split/merge farm: B moves some kit ammo into a looted ammo stack (merge) and splits more kit ammo off (a new uid).
	var kit_ammo: ItemStack = null
	for s in av_b.inventory.items():
		if s.def.id == &"ammo" and pb.loaner.has(s.uid):
			kit_ammo = s
	var lent_ammo := kit_ammo.count if kit_ammo != null else 0
	var looted_ammo := ItemStack.new(ItemRegistry.get_def(&"ammo"), 7)
	var ammo_before := int(_contents(pb.profile.stash).get(&"ammo", 0))
	var merged := 0
	var split_off: ItemStack = null
	var bag := av_b.inventory
	var fit := bag.find_fit(looted_ammo)
	if kit_ammo != null and not fit.is_empty() and bag.place(looted_ammo, fit.pos, fit.rotated): # place, not auto_place: that would merge it into the kit stack
		merged = bag.merge_stacks(looted_ammo, kit_ammo, 5)
		split_off = bag.split_stack(kit_ammo, 3)
		fit = bag.find_fit(split_off) if split_off != null else {}
		if not fit.is_empty():
			bag.place(split_off, fit.pos, fit.rotated)
	check(lent_ammo > 8 and merged == 5 and split_off != null and looted_ammo.count == 12 and not pb.loaner.has(split_off.uid)
		and not pb.loaner.has(looted_ammo.uid), "fixture: B merged 5 kit rounds into a looted ammo stack and split 3 into a new stack (%d lent)" % lent_ammo)
	var smug := _zone_index("smuggler")
	var open_z := _zone_index("open")
	var zs: ExtractZone = S.rules.zones[smug - 1]
	var zo: ExtractZone = S.rules.zones[open_z - 1]
	await _place(a_id, _feet_in(zs))
	await _place(b_id, _feet_in(zo))
	await H.wait(func() -> bool: return zs.has_player(av_a) and zo.has_player(av_b), "A in the smuggler zone, B in the open zone")
	var credits0 := pa.profile.credits
	check(credits0 == A_CREDITS and not zs.is_open, "fixture: A holds %d credits; the smuggler zone is closed" % credits0)
	var t_pay := Time.get_ticks_msec()
	var n0 := int(pa.raid_rejected.get(RaidIntents.STATE, 0))
	A.send_raid_intent({"action": RaidIntents.PAY, "zone": smug})
	A.send_raid_intent({"action": RaidIntents.PAY, "zone": smug}) # right behind the first: the smuggler exit is instant (#310), so A is gone a tick later
	await H.wait(func() -> bool: return zs.is_open, "the smuggler zone to open")
	var saved := Profile.load_profile(S.profiles.path_for(a_pid))
	check(zs.is_open and pa.profile.credits == credits0 - ExtractZone.SMUGGLER_FEE and saved.credits == pa.profile.credits,
		"S6.5: A paid the smuggler from its server profile: %d -> %d credits, saved at once" % [credits0, pa.profile.credits])
	await H.wait(func() -> bool: return int(pa.raid_rejected.get(RaidIntents.STATE, 0)) > n0, "the second payment's rejection")
	check(pa.profile.credits == credits0 - ExtractZone.SMUGGLER_FEE and Profile.load_profile(S.profiles.path_for(a_pid)).credits == pa.profile.credits,
		"S6.5: a second payment is rejected (the zone is open) and counted, credits unchanged")
	await _place(d_id, _far_spot())
	var d0 := H.avatar(d_id).global_position
	await H.wait(func() -> bool: return not sink.of(a_pid).is_empty(), "A's instant smuggler extract", 20.0)
	var t_a := (Time.get_ticks_msec() - t_pay) / 1000.0
	check(t_a < S.rules.extract_time and sink.of(b_pid).is_empty(),
		"#310: the server extracted A through the paid smuggler at once (%.1f s after paying, under the %.0f s stay) while B's regular extract is still timed" % [t_a, S.rules.extract_time])
	await H.wait(func() -> bool: return not sink.of(b_pid).is_empty(), "B's extract", 20.0)
	print("  both extracted; %.1f s after the payment" % ((Time.get_ticks_msec() - t_pay) / 1000.0))
	# S6.1: A's result.
	var ra: Array = sink.of(a_pid)
	var sa: RaidStats = ra[0][1] if not ra.is_empty() else null
	check(ra.size() == 1 and sa.outcome == Raid.Outcome.EXTRACTED and sa.exit_name == zs.zone_name and sa.exit_kind == "smuggler",
		"S6.1: A's sink result is EXTRACTED via the smuggler zone %s" % zs.zone_name)
	check(sa != null and _has_line(sa, a_item.def.name), "S6.1: A's result lists the looted %s (%s)" % [a_item.def.name, sa.item_lines if sa != null else []])
	await H.wait(func() -> bool: return A.client.result != null, "A's result event")
	var ar := A.client.result
	check(ar != null and ar.outcome == Raid.Outcome.EXTRACTED and _has_line(ar, a_item.def.name) and ar.xp_gained == sa.xp_gained
		and A.client.results_received == 1, "S6.1: A's client got its result event: EXTRACTED with the %s" % a_item.def.name)
	check(pa.profile.stash.with_uid(a_item.uid).size() == 1 and pa.profile.loadout.items().is_empty() and not pa.in_raid,
		"S6.1: A's server profile banked the %s (stash) and the raid ended for A" % a_item.def.name)
	check(Array(pa.profile.last_rooms) == Array(S.level.room_ids) and not S.level.room_ids.is_empty(),
		"#364: the result recorded this raid's room ids in A's server profile last_rooms")
	check(sa.xp_gained >= 50 and pa.profile.xp == sa.xp_gained, "A's XP is the server's extract XP (%d)" % sa.xp_gained)
	check(pa.extracted and not av_a.is_inside_tree() and not S.server.relevant(d_id, a_id) and pa.body == null,
		"A's avatar left the world (no body); the peer stays connected for its result")
	check(A.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED, "A is still connected")
	# Loaner: B's result.
	var rb: Array = sink.of(b_pid)
	var sb: RaidStats = rb[0][1] if not rb.is_empty() else null
	check(rb.size() == 1 and sb.outcome == Raid.Outcome.EXTRACTED and _has_line(sb, b_item.def.name)
		and KIT_ITEMS.all(func(k: StringName) -> bool: return k == &"ammo" or not _has_line(sb, ItemRegistry.get_def(k).name)), "loaner: B's result is EXTRACTED with the looted %s, no kit lines (%s)" % [b_item.def.name, sb.item_lines if sb != null else []])
	var banked := _uids(pb.profile.stash)
	check(banked.has(b_item.uid) and not _overlaps(banked, kit_b) and pb.profile.loadout.items().is_empty(),
		"loaner: B's profile banked the %s and none of the %d kit stacks it was lent" % [b_item.def.name, kit_b.size()])
	check(int(_contents(pb.profile.stash).get(&"ammo", 0)) - ammo_before == 7,
		"loaner (per item): B banked only the 7 looted ammo rounds; split and merged kit ammo did not escape (%d banked)" % (
		int(_contents(pb.profile.stash).get(&"ammo", 0)) - ammo_before))
	# D is still in the raid.
	var pd := _peer(d_id)
	for dir in [-1.0, 1.0]: # whichever way is open
		D.client.input_override.move_x = dir
		await H.ticks(20)
		D.client.input_override.move_x = 0.0
		if H.avatar(d_id).global_position.distance_to(d0) > 4.0:
			break
	check(not pd.run.is_over() and pd.in_raid and sink.of(d_pid).is_empty() and H.avatar(d_id).global_position.distance_to(d0) > 4.0,
		"S6.1: D is still in the raid, stepping, with no result")


## `id` opens the nearest crate (to the spawn) holding a stack whose item is not in `avoid` nor already in its bag, and
## takes it through the real intents. Returns the stack taken (null on failure).
func _loot(id: int, who: NetRaid, avoid: Array) -> ItemStack:
	var spawn := S.level.player_spawn
	var crates: Array = []
	for c in S.level.get_children():
		if c is LootContainer and (c as LootContainer).kind == LootContainer.Kind.CRATE \
				and not S.level.vault_crate_spawns.has(c.global_position):
			crates.append(c)
	crates.sort_custom(func(p: LootContainer, q: LootContainer) -> bool:
		return p.global_position.distance_to(spawn) < q.global_position.distance_to(spawn))
	var av := H.avatar(id)
	for c: LootContainer in crates:
		for s in c.inventory.items():
			if avoid.has(s.def.id) or av.inventory.count_of(s.def.id) > 0:
				continue
			await _place(id, c.global_position)
			who.send_raid_intent({"action": RaidIntents.OPEN, "container": c.uid})
			await H.wait(func() -> bool: return _peer(id).looting.current == c, "the crate open")
			who.send_raid_intent({"action": RaidIntents.TRANSFER, "item": s.uid, "from": RaidIntents.GRID_CONTAINER})
			await H.wait(func() -> bool: return av.inventory.with_uid(s.uid).size() == 1, "the take")
			who.send_raid_intent({"action": RaidIntents.CLOSE})
			await H.wait(func() -> bool: return _peer(id).looting.current == null, "the crate closed")
			check(av.inventory.with_uid(s.uid).size() == 1, "peer %d took a %s from a crate" % [id, s.def.id])
			return s
	check(false, "fixture: a crate holds a stack for peer %d" % id)
	return null


# --- #268 F2: a PvP grenade kill; the loan drawn down; the player's own pouch stacks --------------------------------------

func scenario_f2() -> void:
	print("-- F2: a PvP grenade kill; the loaner drawn down by use; own pouch stacks survive extract and death")
	for who in ["f", "g"]: # each brings a bandage of its own in the pouch (cached: the join finds it)
		S.profiles.open(NetAuth.dev_player_id("t_" + who), false).pouch.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	F = await _join("F")
	G = await _join("G")
	if F == null or G == null:
		return
	f_id = F.my_id
	g_id = G.my_id
	var pf := _peer(f_id)
	var pg := _peer(g_id)
	f_pid = pf.player_id
	g_pid = pg.player_id
	var own_f := _uids(pf.pouch)
	var own_g := _uids(pg.pouch)
	check(own_f.size() == 1 and own_g.size() == 1 and pf.loaner.size() == 3 and pg.loaner.size() == 3
		and int(pf.pre_raid.get(&"bandage", 0)) == 1 and int(pg.pre_raid.get(&"bandage", 0)) == 1,
		"fixture: F and G each carry the kit (a loan) and a bandage of their own in the pouch")
	if own_f.size() != 1 or own_g.size() != 1:
		return
	var parked_g := _park_kit(pg, &"ammo") # the farm the death strip closes; its kit bandage stays in the bag
	check(parked_g != 0 and pg.pouch.items().size() == 2, "fixture: G parked its kit ammo in the pouch, beside its own bandage")
	await H.wait(func() -> bool: return F.client.own_tick >= 0 and G.client.own_tick >= 0, "F's and G's own-state mirrors")
	# The grenade: F throws a real frag (a THROW intent); wounded G stands where it lies when it goes off.
	var spawn := S.level.player_spawn
	var av_f := H.avatar(f_id)
	var av_g := H.avatar(g_id)
	await _place(g_id, spawn)
	await _place(f_id, spawn)
	var frag := ItemStack.new(ItemRegistry.get_def(&"frag"))
	check(av_f.inventory.auto_place(frag), "fixture: F carries a frag")
	var thrown: Array = []
	av_f.grenade_thrown.connect(func(gr: Grenade) -> void: thrown.append(gr))
	F.send_raid_intent({"action": RaidIntents.THROW, "item": frag.uid, "speed": Grenade.MIN_SPEED})
	await H.wait(func() -> bool: return not thrown.is_empty(), "F's grenade")
	if thrown.is_empty():
		return
	var gr: Grenade = thrown[0]
	av_g.hp = 1.0
	var until := Time.get_ticks_msec() + int((Grenade.FUSE + 1.0) * 1000.0)
	while is_instance_valid(gr) and not gr.exploded and Time.get_ticks_msec() < until: # G follows the rolling grenade
		av_g.global_position = gr.global_position
		av_g.velocity = Vector2.ZERO
		await physics_frame
	await H.wait(func() -> bool: return pg.kia, "G's death by F's grenade", 5.0)
	await H.wait(func() -> bool: return not sink.of(g_pid).is_empty(), "G's result")
	var rg: Array = sink.of(g_pid)
	var sg: RaidStats = rg[0][1] if not rg.is_empty() else null
	check(pg.kia and sg != null and sg.outcome == Raid.Outcome.KIA and sg.killer == NetServer.PVP_KILLER,
		"T6: F's grenade killed G: G's result is KIA by \"%s\"" % (sg.killer if sg != null else "?"))
	check(pf.run.stats.kills_by_type == {"Player": 1} and not pf.kia,
		"T6: the grenade kill is credited once to its thrower F's run (%s)" % pf.run.stats.kills_by_type)
	check(pg.pouch.with_uid(own_g[0]).size() == 1 and pg.pouch.with_uid(parked_g).is_empty()
		and pg.profile.pouch.with_uid(own_g[0]).size() == 1 and pg.profile.loadout.items().is_empty(),
		"T2: G's own pouch bandage survives its death (the bandage loan is not taken from it); the kit ammo it parked there is taken back")
	# F uses up its kit ammo (each reload takes rounds from the bag), then loots 20 rounds of its own.
	av_f.hp = av_f.max_hp
	var lent := int(pf.loaned.get(&"ammo", 0))
	var reloads := 0
	while av_f.reserve_ammo() > 0 and reloads < 32:
		av_f.ammo = 0
		av_f._finish_reload()
		reloads += 1
	check(lent > 0 and av_f.reserve_ammo() == 0 and int(pf.loaned.get(&"ammo", -1)) == 0,
		"T2: F reloaded through all %d lent rounds: the ammo loan is drawn down to 0" % lent)
	await _place(f_id, spawn + Vector2(40, 0))
	var pile := LootContainer.pile()
	var looted := ItemStack.new(ItemRegistry.get_def(&"ammo"), 20)
	pile.inventory.auto_place(looted)
	S.level.add_child(pile)
	pile.global_position = av_f.global_position
	await H.ticks(3)
	F.send_raid_intent({"action": RaidIntents.OPEN, "container": pile.uid})
	await H.wait(func() -> bool: return pf.looting.current == pile, "F's view of the pile")
	F.send_raid_intent({"action": RaidIntents.TRANSFER, "item": looted.uid, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return av_f.inventory.count_of(&"ammo") == 20, "the 20 rounds in F's bag")
	var kit_band: ItemStack = null # F leaves its kit bandage behind: the bandage loan must not take its own instead
	for st in av_f.inventory.items():
		if st.def.id == &"bandage" and pf.loaner.has(st.uid):
			kit_band = st
	check(kit_band != null, "fixture: F still carries its kit bandage")
	if kit_band != null:
		F.send_raid_intent({"action": RaidIntents.TRANSFER, "item": kit_band.uid, "from": RaidIntents.GRID_BAG})
		await H.wait(func() -> bool: return pile.inventory.with_uid(kit_band.uid).size() == 1, "F's kit bandage in the pile")
	F.send_raid_intent({"action": RaidIntents.CLOSE})
	await H.wait(func() -> bool: return pf.looting.current == null, "F's pile view closed")
	var stash0 := _contents(pf.profile.stash)
	var zo: ExtractZone = S.rules.zones[_zone_index("open") - 1]
	await _place(f_id, _feet_in(zo))
	await H.wait(func() -> bool: return not sink.of(f_pid).is_empty(), "F's extract", 20.0)
	var rf: Array = sink.of(f_pid)
	var stash := _contents(pf.profile.stash)
	check(rf.size() == 1 and (rf[0][1] as RaidStats).outcome == Raid.Outcome.EXTRACTED, "F extracted")
	check(int(stash.get(&"ammo", 0)) - int(stash0.get(&"ammo", 0)) == 20,
		"T2: fire the kit ammo, loot ammo, extract: F banked all 20 looted rounds (%d)" % (int(stash.get(&"ammo", 0)) - int(stash0.get(&"ammo", 0))))
	check(pf.profile.stash.with_uid(own_f[0]).size() == 1 and int(stash.get(&"bandage", 0)) - int(stash0.get(&"bandage", 0)) == 1
		and int(stash.get(&"pistol", 0)) == int(stash0.get(&"pistol", 0)) and not _overlaps(_uids(pf.profile.stash), pf.loaner.keys()),
		"T2: F's own pouch bandage banked on the extract (it left the kit bandage behind); the kit pistol was taken back")


# --- S6.2 -------------------------------------------------------------------------------------------------------------

func scenario_clock() -> void:
	print("-- S6.2 the clock reaches 0")
	var pd := _peer(d_id)
	var pe := _peer(e_id)
	print("  %.1f s left on the clock" % S.rules.time_left)
	var parked_d := _park_kit(pd, &"bandage")
	# A disconnected avatar standing in an open zone never extracts (Q23): E waits out more than the extract time there.
	var zo: ExtractZone = S.rules.zones[_zone_index("open") - 1]
	check(S.rules.time_left > S.rules.extract_time + 8.0, "fixture: the clock has time for E's wait (%.1f s left)" % S.rules.time_left)
	await _place(e_id, _feet_in(zo))
	await H.wait(func() -> bool: return zo.has_player(pe.avatar), "E's avatar in the open zone")
	await H.ticks(int((S.rules.extract_time + 1.5) * float(Engine.physics_ticks_per_second)))
	check(pe.disconnected and not pe.run.is_over() and pe.run.outcome == Raid.Outcome.NONE and pe.run.extract_progress == 0.0
		and sink.of(e_pid).is_empty(), "S6.3: a disconnected E standing in an open zone past the extract time makes no progress and is not extracted")
	check(parked_d != 0 and pd.pouch.with_uid(parked_d).size() == 1, "fixture: D parked its kit bandage in the pouch")
	check(S.rules.time_left > 0.0 and _finished == 0, "fixture: the raid is still running (%.1f s left)" % S.rules.time_left)
	# T3: D holds a pile open as the clock runs out.
	var av_d := H.avatar(d_id)
	var pile := LootContainer.pile()
	var prize := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	pile.inventory.auto_place(prize)
	S.level.add_child(pile)
	pile.global_position = av_d.global_position
	await H.ticks(3)
	D.send_raid_intent({"action": RaidIntents.OPEN, "container": pile.uid})
	await H.wait(func() -> bool: return pd.looting.current == pile, "D's view of the pile")
	pe.disconnected_tick -= int(NetRaid.RECONNECT_WINDOW_SEC * Engine.physics_ticks_per_second) + 1 # #363: E's window lapsed, so KIA below is end_disconnected for a lapsed window
	await H.wait(func() -> bool: return _finished > 0, "the raid to finish", RAID_SEC + 10.0)
	await H.ticks(10)
	var rd: Array = sink.of(d_pid)
	var re: Array = sink.of(e_pid)
	check(S.rules.time_left <= 0.0 and rd.size() == 1 and (rd[0][1] as RaidStats).outcome == Raid.Outcome.MIA,
		"S6.2: at 0 the connected D is MIA")
	check(re.size() == 1 and (re[0][1] as RaidStats).outcome == Raid.Outcome.KIA,
		"S6.2: the disconnected E, still standing, counts as KIA (not MIA)")
	check(parked_d != 0 and Profile.load_profile(S.profiles.path_for(d_pid)).pouch.with_uid(parked_d).is_empty(),
		"loaner: the kit stack D parked in its pouch is gone from the saved MIA profile")
	check(pd.profile.loadout.items().is_empty() and not pd.in_raid and D.client.result != null
		and D.client.result.outcome == Raid.Outcome.MIA and D.client.results_received == 1,
		"D's MIA result: its loadout lost, and its client got its own MIA result event")
	check(not S.server.peers.has(e_id) and Profile.load_profile(S.profiles.path_for(e_pid)).loadout.items().is_empty(),
		"E's KIA result was saved and its peer closed")
	# T3: nothing D sends after its MIA reaches the raid or the profile.
	check(pd.looting.current == null and not pd.looting.hold.is_holding() and not pd.looting.bag_open,
		"T3: D's MIA result closed its raid session (the pile view, the hand)")
	var ign0 := S.server.ignored
	D.send_raid_intent({"action": RaidIntents.TRANSFER, "item": prize.uid, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return S.server.ignored > ign0, "D's post-MIA TRANSFER to be ignored")
	pd.raid_queue.append({"action": RaidIntents.TRANSFER, "item": prize.uid, "from": RaidIntents.GRID_CONTAINER}) # as if queued before
	await H.ticks(3)
	check(pile.inventory.with_uid(prize.uid).size() == 1 and av_d.inventory.with_uid(prize.uid).is_empty() and pd.raid_queue.is_empty(),
		"T3: a TRANSFER D sends (or had queued) after its MIA is not applied: the rifle stays in the pile")
	var n0 := D.profiles_received
	D.send_intent(NetIntent.move("loadout", Vector2i.ZERO, false))
	await H.wait(func() -> bool: return D.profiles_received > n0, "D's post-MIA profile move to be answered")
	check(pd.profile.loadout.items().is_empty() and pd.profile.stash.with_uid(prize.uid).is_empty()
		and Profile.load_profile(S.profiles.path_for(d_pid)).stash.with_uid(prize.uid).is_empty(),
		"T3: a profile move after D's MIA banks nothing from the raid")
	# T4: a login after the clock ran out is refused (it would only go MIA at once, its loadout lost).
	var late := H.branch("Late")
	late.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return late.login_error != "", "the late login to be refused")
	check(late.login_error == "raid_over" and late.client == null
		and not S.server.peers.values().any(func(q: NetServer.Peer) -> bool: return q.player_id == NetAuth.dev_player_id("t_late")),
		"T4: a login after the clock ran out is refused (raid_over): no avatar, no run")
	H.free_branch(late)
	# #363 (P5 order): a settled id after the clock is still told `played`, not `raid_over`.
	var settled := H.branch("Settled")
	settled.config["dev_login"] = "t_c"
	settled.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return settled.login_error != "", "the settled id's login to be refused")
	check(settled.login_error == "played", "P5: a settled player id after the clock is refused played, not raid_over")
	H.free_branch(settled)
	var once := true
	for r: RaidRun in S.rules.runs:
		once = once and r.is_over() and int(_ended.get(r, 0)) == 1
	check(once and S.rules.runs.size() == 7, "S6.2: every run ended exactly once (%d runs)" % S.rules.runs.size())
	var per := {}
	for e: Array in sink.got:
		per[e[0]] = int(per.get(e[0], 0)) + 1
	check(sink.got.size() == 7 and per.size() == 7 and per.values().all(func(n: int) -> bool: return n == 1),
		"E5: the sink received exactly one result per avatar (%d results, %s)" % [sink.got.size(), per])
	await H.ticks(30)
	check(_finished == 1 and S.multiplayer.multiplayer_peer != null and D.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED,
		"raid_finished went out once; under the harness the server neither quits nor drops its peers")
	check(H.profile_untouched(), "the server's raid rules never read or changed Profile.current")


# --- N7a --------------------------------------------------------------------------------------------------------------

## Every result payload still in an outbox (the ring keeps 10 s, so after each scenario) is the payload of that peer's
## own result, and names no peer id.
func _scan_results() -> void:
	var by_pid := {}
	for e: Array in sink.got:
		by_pid[e[0]] = e[1]
	var ids := [a_id, b_id, c_id, d_id, e_id, f_id, g_id].filter(func(i: int) -> bool: return i != 0)
	for p: NetServer.Peer in S.server.peers.values():
		for e: Array in p.outbox:
			if e[1] != &"result":
				continue
			var key := "%d|%d" % [p.id, e[0]]
			if _results_seen.has(key):
				continue
			_results_seen[key] = true
			_results_per_peer[p.id] = int(_results_per_peer.get(p.id, 0)) + 1
			var own: RaidStats = by_pid.get(p.player_id)
			if own == null or (e[2] as Array).slice(2) != NetEvent.result(0, own).slice(2):
				_result_mismatch.append("peer %d's outbox holds a result that is not its own" % p.id)
			var leaves := []
			_leaves(e[2], leaves)
			for x: Variant in leaves:
				if typeof(x) == TYPE_INT and ids.has(int(x)):
					_result_mismatch.append("peer %d's result names a peer id" % p.id)


func check_n7a() -> void:
	print("-- N7a: results")
	check(_result_mismatch.is_empty(), "N7a: every result in an outbox is that peer's own and names no peer id (%s)" % [_result_mismatch])
	check(int(_results_per_peer.get(a_id, 0)) == 1 and int(_results_per_peer.get(b_id, 0)) == 1
		and int(_results_per_peer.get(d_id, 0)) == 1 and not _results_per_peer.has(c_id) and not _results_per_peer.has(e_id),
		"N7a: exactly one result went to each connected peer, its own, and none to a disconnected one (%s)" % _results_per_peer)
	check(A.client.results_received == 1 and B.client.results_received == 1 and D.client.results_received == 1,
		"each client received exactly one result, its own")


func _result_payloads() -> Array:
	var out := []
	for p: NetServer.Peer in S.server.peers.values():
		for e: Array in p.outbox:
			if e[1] == &"result":
				out.append(e)
	return out


# --- helpers ----------------------------------------------------------------------------------------------------------

func _peer(id: int) -> NetServer.Peer:
	return S.server.peers[id]


## Put `id`'s server avatar at `at` (feet), at rest, and let the clients see it.
func _place(id: int, at: Vector2) -> void:
	var av := H.avatar(id)
	av.global_position = at
	av.velocity = Vector2.ZERO
	await H.ticks(12)


## The 1-based id (index into the raid's zones) of the first zone of `kind`, or 0.
func _zone_index(kind: String) -> int:
	for i in S.rules.zones.size():
		var z: ExtractZone = S.rules.zones[i]
		if z.kind == kind and not z.breached:
			return i + 1
	return 0


## A standing spot (feet) inside zone `z`: its bottom centre, a pixel up.
func _feet_in(z: ExtractZone) -> Vector2:
	return z.global_position + Vector2(z.size.x / 2.0, z.size.y - 1.0)


## Send `intent` to the server's packet handler as D and expect it rejected for `why`, counted, nothing changed.
func _forge(intent: Variant, why: StringName, what: String) -> void:
	await _forge_bytes(NetIntent.encode_raid(intent), why, what)


func _forge_bytes(bytes: PackedByteArray, why: StringName, what: String) -> void:
	var pd := _peer(d_id)
	var n0 := int(pd.raid_rejected.get(why, 0))
	var all0 := _rejections(d_id)
	var applied0 := pd.raid_applied
	var credits0 := pd.profile.credits
	S._on_peer_packet(d_id, bytes)
	await physics_frame
	await physics_frame
	check(int(pd.raid_rejected.get(why, 0)) == n0 + 1 and _rejections(d_id) == all0 + 1 and pd.raid_applied == applied0
		and pd.profile.credits == credits0 and not pd.run.is_over(), "S6.4: %s is rejected (%s), counted, and changes nothing" % [what, why])


func _rejections(id: int) -> int:
	var n := 0
	for k in _peer(id).raid_rejected:
		n += int(_peer(id).raid_rejected[k])
	return n


func _count_events(c: NetClient, kind: int) -> int:
	return c.events.filter(func(e: Array) -> bool: return int(e[0]) == kind).size()


func _has_line(st: RaidStats, item_name: String) -> bool:
	return st.item_lines.any(func(l: String) -> bool: return l.begins_with(item_name))


func _contents(inv: Inventory) -> Dictionary:
	var out := {}
	if inv == null:
		return out
	for s in inv.items():
		out[s.def.id] = int(out.get(s.def.id, 0)) + s.count
	return out


## Move peer `p`'s loaner stack of item `id` from the bag into its pouch; its uid (0: none moved).
func _park_kit(p: NetServer.Peer, id: StringName) -> int:
	for s in p.avatar.inventory.items():
		if s.def.id == id and p.loaner.has(s.uid):
			p.avatar.inventory.remove(s)
			return s.uid if p.pouch.auto_place(s) else 0
	return 0


func _uids(inv: Inventory) -> Array:
	var out := []
	if inv != null:
		for s in inv.items():
			out.append(s.uid)
	out.sort()
	return out


func _overlaps(a: Array, b: Array) -> bool:
	for x in a:
		if b.has(x):
			return true
	return false


## uid -> how many stacks carry it, over every server inventory: each avatar's bag, pouch, worn armor and hand, and every
## container in the server's raid.
func _server_uids() -> Dictionary:
	var out := {}
	var add := func(s: ItemStack) -> void:
		if s != null:
			out[s.uid] = int(out.get(s.uid, 0)) + 1
	for p: NetServer.Peer in S.server.peers.values():
		for inv: Inventory in [p.avatar.inventory, p.pouch]:
			for s in inv.items():
				add.call(s)
		for s in p.avatar.armor.pieces():
			add.call(s)
		add.call(p.looting.hold.held)
	for n in get_nodes_in_group(LootContainer.GROUP):
		if S.is_ancestor_of(n):
			for s in (n as LootContainer).inventory.items():
				add.call(s)
	return out


func _leaves(v: Variant, out: Array) -> void:
	if v is Array:
		for x: Variant in v:
			_leaves(x, out)
	elif v is Dictionary:
		for k: Variant in v:
			_leaves(k, out)
			_leaves(v[k], out)
	else:
		out.append(v)
