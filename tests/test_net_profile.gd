extends SceneTree
## Server-owned profile (#155, design.md "Server-owned profile"). Run: godot --headless --path . -s tests/test_net_profile.gd
## In-process like tests/test_net.gd (N9): a server branch S and client branches over real ENet on 127.0.0.1. Scenarios:
##   units: hello codec, player id rule, intent validation, profile path/dict refactor
##   (a) a raid result computed on the server lands in the server's stored profile; the client's local file is untouched
##   (b) forged set-credits / add-item / unknown / malformed packets are rejected, counted, and change nothing
##   (c) death (and MIA) on the server clears the loadout and keeps the pouch; a mid-raid disconnect applies nothing
##     (#268, Q23): the id stays in use until its left-behind avatar's result (KIA when killed)
##   (d) a legit sell, pouch move and buy are applied, persisted and pushed back
##   (e) a bad or duplicate player id is refused
##   (f) offline mode: an old local profile file still loads, and the explicit-path refactor leaves save_path alone
## Server profiles are written under a per-run dir user://test_net_profile_profiles_<pid>/ (#512) and removed at the end.

const SEED := 4242
const WATCHDOG_SEC := 60.0
const NET_TIMEOUT_SEC := 10.0
const LOCAL := "user://test_net_profile_local.json"
const IDS := ["dev_t155_alice", "dev_t155_bob", "dev_t155_carol"] # player ids; the login names are these without dev_

var _checks := 0
var _failures := 0
var _branches: Array[SubViewport] = []
var S: NetRaid
var A: NetRaid
var B: NetRaid
var _bad: Array[NetRaid] = []
var _pdir := "user://test_net_profile_profiles_%d" % OS.get_process_id() # #512: this run's own profile dir
var _port := 0


func _initialize() -> void:
	Engine.max_physics_steps_per_frame = 1
	create_timer(WATCHDOG_SEC, true, false, true).timeout.connect(func() -> void:
		print("FAIL: watchdog (%.0f s)" % WATCHDOG_SEC)
		_cleanup()
		quit(1))
	await process_frame
	InputDevice.current = InputDevice.KBM
	Profile.save_path = LOCAL
	_cleanup_files()
	test_units()
	test_offline()
	check(not FileAccess.file_exists(Profile.save_path), "no local profile file exists before the networked scenarios")
	if await _start_harness():
		await scenario_in_raid()
		await scenario_extract()
		await scenario_forged()
		await scenario_death()
		await scenario_legit_intents()
		await scenario_throttle()
		await scenario_disconnect_mia()
		await scenario_bad_ids()
		check(not FileAccess.file_exists(Profile.save_path),
			"no local profile file was ever written on the client side of the whole scenario")
	_cleanup()
	print("net profile tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func _stack(id: StringName, count := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), count)


func _count(inv: Inventory, id: StringName) -> int:
	var n := 0
	for s in inv.items():
		if s.def.id == id:
			n += s.count
	return n


func _cell_of(inv: Inventory, id: StringName) -> Vector2i:
	for s in inv.items():
		if s.def.id == id:
			return s.pos
	return Vector2i(-1, -1)


func _stored(id: String) -> Profile:
	return Profile.load_profile(S.profiles.path_for(id))


# --- units ----------------------------------------------------------------------

func test_units() -> void:
	var h := NetRaid.decode_hello(NetRaid.encode_hello(NetRaid.PROTOCOL_VERSION, "tok", NetAuth.KIND_DEV, "abc_1-Z".to_utf8_buffer()))
	check(h == [NetRaid.PROTOCOL_VERSION, NetAuth.KIND_DEV, "abc_1-Z".to_utf8_buffer(), "tok"], "hello round trip carries version, credential kind, credential and token")
	check(NetRaid.PROTOCOL_VERSION >= 4, "the protocol version carries the login credential (v4, #156) and later bumps")
	check(NetRaid.decode_hello(PackedByteArray([0x48, 4, 0, 0, 0, 0, 9, 0, 65])).is_empty(), "a credential length past the packet is malformed")
	check(NetRaid.decode_hello(PackedByteArray([0x48, 4, 0, 0, 0, 0, 0])).is_empty(), "a hello without the credential length is malformed")
	for good in ["a", "Alice_1", "x-y", "A".repeat(32)]:
		check(ProfileStore.valid_id(good), "player id '%s' is valid" % good)
	for bad in ["", "A".repeat(33), "a b", "../x", "a/b", "a.b", "é", "a\n", 5, null]:
		check(not ProfileStore.valid_id(bad), "player id %s is invalid" % [bad])
	var ok := [NetIntent.sell("stash", Vector2i(0, 0)), NetIntent.sell("pouch", Vector2i(1, 1)),
		NetIntent.move("loadout", Vector2i(9, 5), true), NetIntent.buy("bandage")]
	for b: PackedByteArray in ok:
		check(not NetIntent.decode(b).is_empty(), "a well-formed intent decodes: %s" % b.slice(1).get_string_from_utf8())
	var bad_intents := [
		NetIntent.raw({"t": "set_credits", "credits": 99999}), NetIntent.raw({"t": "add_item", "id": "rifle"}),
		NetIntent.raw({"t": "sell", "inv": "stash", "x": 10, "y": 0}), NetIntent.raw({"t": "sell", "inv": "stash", "x": -1, "y": 0}),
		NetIntent.raw({"t": "sell", "inv": "loadout", "x": 0, "y": 0}), NetIntent.raw({"t": "sell", "inv": "stash", "x": 0.5, "y": 0}),
		NetIntent.raw({"t": "sell", "inv": "stash", "x": "0", "y": 0}), NetIntent.raw({"t": "sell", "inv": "stash", "x": 0, "y": 0, "credits": 9}),
		NetIntent.raw({"t": "move", "inv": "pouch", "x": 2, "y": 0, "pouch": false}), NetIntent.raw({"t": "move", "inv": "stash", "x": 0, "y": 0, "pouch": 1}),
		NetIntent.raw({"t": "buy", "id": "alien_alloy"}), NetIntent.raw({"t": "buy", "id": 5}), NetIntent.raw({"t": "buy"}),
		NetIntent.raw({}), NetIntent.raw({"t": 7}),
		PackedByteArray([0x49]), PackedByteArray([0x49, 0x7b]), PackedByteArray([0x50, 0x7b, 0x7d]),
		PackedByteArray([0x49]) + "[1,2]".to_utf8_buffer(), PackedByteArray([0x49]) + "x".repeat(300).to_utf8_buffer(),
	]
	var all_bad := true
	for b: PackedByteArray in bad_intents:
		if not NetIntent.decode(b).is_empty():
			all_bad = false
			print("  accepted: %s" % b.get_string_from_utf8())
	check(all_bad, "every forged, unknown or malformed intent is rejected by validation")
	var p := Profile.new()
	p.stash.auto_place(_stack(&"rifle"))
	var copy := Profile.from_dict(p.to_dict())
	check(copy != null and _count(copy.stash, &"rifle") == 1 and copy.credits == p.credits, "to_dict / from_dict round trip")
	check(Profile.from_dict({"version": 99}) == null and Profile.from_dict({}) == null, "from_dict rejects a bad version")
	copy.read_only = true
	check(not copy.save(), "a read-only mirror never saves")


func test_offline() -> void:
	# (f) Old local profiles still load in offline mode, from the unchanged save_path.
	var f := FileAccess.open(LOCAL, FileAccess.WRITE)
	f.store_string('{"version": 1, "stash": [{"id":"rifle","count":1,"x":0,"y":0,"rot":false}], "loadout": [], "pouch": []}')
	f.close()
	var p := Profile.load_profile()
	check(_count(p.stash, &"rifle") == 1 and p.credits == Profile.STARTING_CREDITS, "(f) an old v1 local profile loads offline")
	f = FileAccess.open(LOCAL, FileAccess.WRITE)
	f.store_string('{"version": 2, "stash": [], "loadout": [], "pouch": [{"id":"ammo","count":5,"x":0,"y":0,"rot":false}], "credits": 77}')
	f.close()
	p = Profile.load_profile()
	check(p.credits == 77 and _count(p.pouch, &"ammo") == 5 and p.path == "", "(f) an old v2 local profile loads offline")
	p.credits = 78
	p.save()
	check(Profile.load_profile().credits == 78, "(f) offline saves still go to Profile.save_path")
	# The explicit-path refactor: a profile saved at its own path leaves save_path alone.
	var other := "user://test_net_profile_other.json"
	var q := Profile.load_profile(other)
	q.credits = 12
	q.save()
	check(Profile.load_profile().credits == 78 and Profile.load_profile(other).credits == 12,
		"an explicit-path profile saves to its own file and leaves save_path untouched")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(other))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(LOCAL))


# --- harness --------------------------------------------------------------------

func _branch(branch_name: String, player_id := "") -> NetRaid:
	var vp := SubViewport.new()
	vp.name = branch_name
	vp.world_2d = World2D.new()
	vp.size = Vector2i(640, 360)
	root.add_child(vp)
	_branches.append(vp)
	set_multiplayer(SceneMultiplayer.new(), vp.get_path())
	var raid := NetRaid.new()
	raid.standalone = false
	raid.config = NetLaunch.parse(PackedStringArray(), false)
	raid.config["allow_dev_login"] = true # #156
	raid.config["dev_login"] = player_id.trim_prefix("dev_")
	vp.add_child(raid)
	raid.level_ready.connect(func() -> void: raid.client.input_override = NetInput.new())
	return raid


func _wait(cond: Callable, what: String, timeout := NET_TIMEOUT_SEC) -> bool:
	var until := Time.get_ticks_msec() + int(timeout * 1000.0)
	while not cond.call():
		if Time.get_ticks_msec() > until:
			print("FAIL: timed out waiting for %s" % what)
			_failures += 1
			return false
		await physics_frame
	return true


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


func _start_harness() -> bool:
	S = _branch("S")
	S.spawn_mobs = false # a login and profile test: no mobs (#266)
	S.profiles.dir = _pdir # #512: before start_server, which reads the dir for the avoid list
	for attempt in 2:
		_port = randi_range(20000, 45000)
		if S.start_server("127.0.0.1", _port, SEED) == OK:
			break
		_port = 0
	check(_port != 0, "server binds 127.0.0.1 on a random port")
	if _port == 0:
		return false
	A = _branch("A", IDS[0])
	B = _branch("B", IDS[1])
	check(A.start_client("127.0.0.1", _port) == OK and B.start_client("127.0.0.1", _port) == OK, "clients start")
	return await _wait(func() -> bool: return A.profile != null and B.profile != null, "both clients to receive their profile")


func _peer(raid: NetRaid) -> NetServer.Peer:
	return S.server.peers[raid.my_id]


# --- in raid --------------------------------------------------------------------

func scenario_in_raid() -> void:
	print("-- mid-raid intents are rejected; a raid result ends the raid")
	var pb := _peer(B)
	check(pb.in_raid, "a peer is in the raid from the moment it is accepted")
	pb.raid_inventory.auto_place(_stack(&"rifle"))
	pb.profile.stash.auto_place(_stack(&"smg"))
	var stash_cell := _cell_of(pb.profile.stash, &"smg")
	var loot_cell := _cell_of(pb.raid_inventory, &"rifle")
	var before := pb.profile.to_dict()
	var rejected0 := S.server.intents_rejected
	var applied0 := S.server.intents_applied
	var forged := [NetIntent.move("loadout", loot_cell, false), NetIntent.move("stash", stash_cell, false),
		NetIntent.sell("stash", stash_cell), NetIntent.buy("bandage")]
	var any_accepted := false
	for b: PackedByteArray in forged:
		any_accepted = S.server.receive_intent(B.my_id, b) or any_accepted
	check(not any_accepted and S.server.intents_rejected == rejected0 + forged.size() and S.server.intents_applied == applied0,
		"mid-raid move (loadout to stash and stash to loadout), sell and buy are all rejected and counted")
	check(pb.profile.to_dict() == before and _count(pb.raid_inventory, &"rifle") == 1 and _count(pb.profile.stash, &"smg") == 1,
		"nothing changed: stash, loadout and credits are as they were, the loot is still in the loadout")
	var n0 := B.profiles_received
	B.send_intent(NetIntent.sell("stash", stash_cell))
	await _wait(func() -> bool: return B.profiles_received > n0, "the mid-raid rejection to be pushed back")
	check(_count(pb.profile.stash, &"smg") == 1 and _count(B.profile.stash, &"smg") == 1, "a networked mid-raid sell changes nothing")
	n0 = B.profiles_received
	check(S.resolve_raid(B.my_id, &"death"), "the raid result for B resolves")
	await _wait(func() -> bool: return B.profiles_received > n0, "the result to be pushed to B")
	check(not pb.in_raid, "the raid result ends the raid")
	var stored := _stored(IDS[1])
	check(stored.loadout.items().is_empty() and _count(stored.stash, &"rifle") == 0 and _count(stored.stash, &"smg") == 1,
		"the loot placed mid-raid was really lost to the death: the forged moves did not save it")
	# After the result the same kinds of intents are accepted.
	var credits0 := pb.profile.credits
	n0 = B.profiles_received
	B.send_intent(NetIntent.sell("stash", stash_cell))
	await _wait(func() -> bool: return B.profiles_received > n0, "the post-raid sell to be pushed back")
	check(_count(pb.profile.stash, &"smg") == 0 and pb.profile.credits > credits0 and B.profile.credits == pb.profile.credits,
		"after the result a sell is accepted and pushed")
	check(S.server.receive_intent(B.my_id, NetIntent.buy("bandage")) and _count(pb.profile.stash, &"bandage") > 0,
		"after the result a buy is accepted")


# --- (a) ------------------------------------------------------------------------

func scenario_extract() -> void:
	print("-- (a) extract on the server")
	check(A.profile.read_only and not A.profile.save() and A.profile.credits == Profile.STARTING_CREDITS,
		"the join push gives the client a read-only mirror of a fresh server profile")
	check(FileAccess.file_exists(S.profiles.path_for(IDS[0])) and _stored(IDS[0]).raid_in_progress,
		"joining marks the raid started in the server's file (#268 F2: a server crash mid-raid resolves as a death)")
	var pa := _peer(A)
	check(pa.player_id == IDS[0] and pa.profile != null and pa.raid_inventory == pa.profile.loadout,
		"the peer's raid inventory is the profile's loadout, the bag its avatar carries (#267)")
	check(pa.raid_inventory == pa.avatar.inventory and _count(pa.raid_inventory, &"pistol") == 1,
		"a fresh profile's empty loadout was armed with the N15 pistol kit (#267 fallback)")
	for s in pa.raid_inventory.items(): # this scenario counts only the loot below
		pa.raid_inventory.remove(s)
	pa.raid_inventory.auto_place(_stack(&"rifle"))
	pa.raid_inventory.auto_place(_stack(&"ammo", 30))
	var n0 := A.profiles_received
	check(S.resolve_raid(A.my_id, &"extract"), "the server resolves the extract")
	await _wait(func() -> bool: return A.profiles_received > n0, "the extract result to be pushed to A")
	var stored := _stored(IDS[0])
	check(_count(stored.stash, &"rifle") == 1 and _count(stored.stash, &"ammo") == 30 and stored.loadout.items().is_empty(),
		"the server's stored profile file has the loot in the stash")
	check(not stored.raid_in_progress, "the settled result clears the raid-started mark")
	var bag := ItemRegistry.get_def(&"rifle").value + 30 * ItemRegistry.get_def(&"ammo").value
	check(stored.xp == 50 + bag / 10, "XP is awarded server-side: 50 plus 10%% of the bag value %d (got %d)" % [bag, stored.xp])
	check(_count(A.profile.stash, &"rifle") == 1 and A.profile.xp == stored.xp, "the client's mirror shows the pushed result")
	check(A.profile.read_only and not A.profile.save(), "the client's mirror is read-only and save() writes nothing")
	check(not FileAccess.file_exists(Profile.save_path), "the client's local profile file does not exist after the result")
	check(not S.resolve_raid(A.my_id, &"bogus") and not S.resolve_raid(999, &"extract"),
		"an unknown result kind or peer resolves nothing")


# --- (b) ------------------------------------------------------------------------

func scenario_forged() -> void:
	print("-- (b) forged messages")
	var sp := _peer(A).profile
	var before := sp.to_dict()
	var rejected0 := S.server.intents_rejected
	var applied0 := S.server.intents_applied
	var forged := [
		NetIntent.raw({"t": "set_credits", "credits": 999999}), NetIntent.raw({"t": "add_item", "id": "rifle", "count": 5}),
		NetIntent.raw({"t": "set_xp", "xp": 100000}), NetIntent.raw({"t": "frobnicate"}),
		NetIntent.raw({"t": "sell", "inv": "stash", "x": 99, "y": 0}), NetIntent.raw({"t": "sell", "inv": "stash", "x": 9, "y": 7}),
		NetIntent.raw({"t": "buy", "id": "alien_alloy"}), NetIntent.raw({"t": "buy", "id": "rifle", "price": 0}),
		PackedByteArray([0x49, 0x7b, 0x22]), PackedByteArray([0x49]) + "[]".to_utf8_buffer(),
	]
	await _ticks(NetServer.INTENT_WINDOW_TICKS) # a fresh intent window: the burst stays within the budget
	assert(forged.size() <= NetServer.MAX_INTENTS_PER_SECOND)
	for b: PackedByteArray in forged:
		A.send_intent(b)
	await _wait(func() -> bool: return S.server.intents_rejected >= rejected0 + forged.size(), "all forged packets to be counted")
	check(S.server.intents_rejected == rejected0 + forged.size() and S.server.intents_applied == applied0,
		"%d forged packets rejected and counted, none applied" % forged.size())
	check(sp.to_dict() == before, "the server profile is unchanged")
	check(_stored(IDS[0]).credits == before["credits"], "the stored file is unchanged")
	await _ticks(10)
	check(A.profile.credits == sp.credits and A.profile.credits != 999999 and _count(A.profile.stash, &"rifle") == 1,
		"the client's mirror still shows the server's truth")
	# A peer with no avatar cannot send an intent: it is ignored.
	var ignored0 := S.server.ignored
	S.server.receive_intent(424242, NetIntent.buy("bandage"))
	check(S.server.ignored == ignored0 + 1, "an intent from a peer with no avatar is ignored")


# --- (c) ------------------------------------------------------------------------

func scenario_death() -> void:
	print("-- (c) death and MIA on the server")
	var pb := _peer(B)
	pb.raid_inventory.auto_place(_stack(&"rifle"))
	pb.raid_inventory.auto_place(_stack(&"smg"))
	pb.profile.pouch.auto_place(_stack(&"bandage"))
	var n0 := B.profiles_received
	var stash0 := pb.profile.stash.items().size()
	check(S.resolve_raid(B.my_id, &"death"), "the server resolves the death")
	await _wait(func() -> bool: return B.profiles_received > n0, "the death result to be pushed to B")
	var stored := _stored(IDS[1])
	check(stored.loadout.items().is_empty() and _count(stored.pouch, &"bandage") == 1 and stored.stash.items().size() == stash0,
		"death clears the loadout, keeps the pouch and stashes nothing (as test_profile's local rule)")
	check(B.profile.loadout.items().is_empty() and _count(B.profile.pouch, &"bandage") == 1,
		"the client mirror shows the cleared loadout and kept pouch")
	check(stored.xp == 0 and not stored.raid_in_progress, "a death awards no XP")
	_peer(B).raid_inventory.auto_place(_stack(&"rifle"))
	n0 = B.profiles_received
	check(S.resolve_raid(B.my_id, &"mia"), "the server resolves MIA")
	await _wait(func() -> bool: return B.profiles_received > n0, "the MIA result to be pushed to B")
	stored = _stored(IDS[1])
	check(stored.loadout.items().is_empty() and _count(stored.pouch, &"bandage") == 1, "MIA clears the loadout and keeps the pouch")


# --- (d) ------------------------------------------------------------------------

func scenario_legit_intents() -> void:
	print("-- (d) legitimate intents")
	await _ticks(NetServer.INTENT_WINDOW_TICKS) # a fresh intent window
	var sp := _peer(A).profile
	var credits0 := sp.credits
	var n0 := A.profiles_received
	var cell := _cell_of(A.profile.stash, &"rifle")
	check(cell.x >= 0, "fixture: the client mirror shows the rifle in the stash")
	A.send_intent(NetIntent.sell("stash", cell))
	await _wait(func() -> bool: return A.profiles_received > n0, "the sell to be pushed back")
	var price := ItemRegistry.get_def(&"rifle").value * 40 / 100
	check(sp.credits == credits0 + price and _count(sp.stash, &"rifle") == 0, "a sell intent pays 40%% of the value on the server (+%d)" % price)
	check(_stored(IDS[0]).credits == credits0 + price and _count(_stored(IDS[0]).stash, &"rifle") == 0, "the sale is persisted")
	check(A.profile.credits == credits0 + price, "the client mirror shows the new balance")
	n0 = A.profiles_received
	A.send_intent(NetIntent.move("stash", _cell_of(A.profile.stash, &"ammo"), true))
	await _wait(func() -> bool: return A.profiles_received > n0, "the pouch move to be pushed back")
	check(_count(sp.pouch, &"ammo") == 30 and _count(sp.stash, &"ammo") == 0, "a move intent puts the stack in the pouch on the server")
	check(_count(_stored(IDS[0]).pouch, &"ammo") == 30, "the pouch move is persisted")
	n0 = A.profiles_received
	var c1 := sp.credits
	A.send_intent(NetIntent.buy("bandage"))
	await _wait(func() -> bool: return A.profiles_received > n0, "the buy to be pushed back")
	check(_count(sp.stash, &"bandage") > 0 and sp.credits == c1 - Profile.buy_price(&"bandage") and _count(_stored(IDS[0]).stash, &"bandage") > 0,
		"a buy intent charges the server profile and persists")
	var applied := S.server.intents_applied
	sp.credits = 0
	var rej0 := S.server.intents_rejected
	n0 = A.profiles_received
	A.send_intent(NetIntent.buy("rifle"))
	await _wait(func() -> bool: return A.profiles_received > n0, "the failed buy to be answered")
	check(S.server.intents_rejected == rej0 + 1 and sp.credits == 0 and _count(sp.stash, &"rifle") == 0,
		"an unaffordable buy changes nothing and is counted")
	check(applied >= 3, "applied intents are counted (%d)" % applied)


# --- throttle ---------------------------------------------------------------------

func scenario_throttle() -> void:
	print("-- intent budget")
	await _ticks(NetServer.INTENT_WINDOW_TICKS) # a fresh window
	var sp := _peer(A).profile
	var rejected0 := S.server.intents_rejected
	var applied0 := S.server.intents_applied
	var throttled0 := S.server.intents_throttled
	# Direct, within one server tick (one window): exactly the budget is processed, the rest dropped.
	var sent := 25
	for i in sent:
		S.server.receive_intent(A.my_id, NetIntent.sell("stash", Vector2i(9, 7))) # an empty cell: rejected if processed
	check(S.server.intents_rejected == rejected0 + NetServer.MAX_INTENTS_PER_SECOND
		and S.server.intents_throttled == throttled0 + sent - NetServer.MAX_INTENTS_PER_SECOND
		and S.server.intents_applied == applied0,
		"%d intents in one window: %d processed, %d throttled" % [sent, NetServer.MAX_INTENTS_PER_SECOND, sent - NetServer.MAX_INTENTS_PER_SECOND])
	# Over the wire: every processed intent is answered with a push, a throttled one is not.
	await _ticks(NetServer.INTENT_WINDOW_TICKS)
	sp.credits = 0
	var n0 := A.profiles_received
	var handled0 := S.server.intents_rejected + S.server.intents_applied
	throttled0 = S.server.intents_throttled
	var burst := 30
	for i in burst:
		A.send_intent(NetIntent.buy("rifle")) # unaffordable: rejected if processed
	await _wait(func() -> bool:
		return S.server.intents_rejected + S.server.intents_applied + S.server.intents_throttled - handled0 - throttled0 >= burst,
		"the whole burst to reach the server")
	await _ticks(20)
	var handled := S.server.intents_rejected + S.server.intents_applied - handled0
	var throttled := S.server.intents_throttled - throttled0
	check(throttled >= burst - 2 * NetServer.MAX_INTENTS_PER_SECOND and throttled > 0 and handled + throttled == burst,
		"a %d packet burst: %d processed, %d throttled" % [burst, handled, throttled])
	check(A.profiles_received - n0 == handled, "only processed intents were pushed back (%d pushes for %d processed)" % [A.profiles_received - n0, handled])
	check(sp.credits == 0 and _count(sp.stash, &"rifle") == 0 and A.profile.credits == 0 and _count(A.profile.stash, &"bandage") == _count(sp.stash, &"bandage"),
		"the profile is consistent after the burst")


# --- mid-raid disconnect ------------------------------------------------------------

func scenario_disconnect_mia() -> void:
	print("-- disconnect while in the raid")
	var C := _branch("Cmia", IDS[2])
	_bad.append(C)
	check(C.start_client("127.0.0.1", _port) == OK, "the third client starts")
	await _wait(func() -> bool: return C.profile != null, "the third client to receive its profile")
	var pc := _peer(C)
	var id := C.my_id
	pc.raid_inventory.auto_place(_stack(&"rifle"))
	pc.profile.save()
	check(_count(_stored(IDS[2]).loadout, &"rifle") == 1 and pc.in_raid, "fixture: the loot is saved in the loadout and the peer is in the raid")
	C.multiplayer.multiplayer_peer.close()
	await _wait(func() -> bool: return pc.disconnected, "the server to see the disconnect")
	var stored := _stored(IDS[2])
	check(S.server.peers.has(id) and pc.in_raid and _count(stored.loadout, &"rifle") == 1 and _count(stored.stash, &"rifle") == 0,
		"a mid-raid disconnect applies no result (#268, Q23): the avatar stays in the raid, the saved loadout untouched")
	var D := _branch("Dmia", IDS[2])
	_bad.append(D)
	check(D.start_client("127.0.0.1", _port) == OK, "the same id tries to reconnect")
	await _wait(func() -> bool: return D.profile != null and not pc.disconnected, "the reconnect to be accepted onto its avatar")
	check(D.login_error == "" and D.my_id == id and D.profile != null and _count(D.profile.loadout, &"rifle") == 1
		and _count(_stored(IDS[2]).loadout, &"rifle") == 1 and pc.in_raid,
		"#363: the same id within the window reattaches to its avatar, no abandoned-raid wipe (the loadout keeps the rifle)")
	D.multiplayer.multiplayer_peer.close()
	await _wait(func() -> bool: return pc.disconnected, "the server to see the second drop")
	pc.avatar.take_damage(1.0e6, Vector2.LEFT, pc.avatar.global_position, null)
	await _wait(func() -> bool: return not S.server.peers.has(id), "the left-behind avatar's result to close its peer")
	stored = _stored(IDS[2])
	check(stored.loadout.items().is_empty() and _count(stored.stash, &"rifle") == 0,
		"killed after its disconnect, it is KIA: the loadout is lost and the file is saved")
	# #268 F2 (T1): one run per player per raid. Rejoining the SAME raid after the result is refused (it would get a
	# fresh kit and walk back to its own body); a new raid process starts with no one played, so it is unaffected.
	var D2 := _branch("Dmia2", IDS[2])
	_bad.append(D2)
	var refused0 := S.refused
	check(D2.start_client("127.0.0.1", _port) == OK, "the same id tries to join the same raid again after its result")
	await _wait(func() -> bool: return D2.login_error != "", "the rejoin to be refused")
	check(D2.login_error == "played" and D2.profile == null and D2.client == null and S.refused == refused0 + 1
		and not NetAuth.message_for("played").is_empty(),
		"one run per player per raid: the rejoin is refused (played), with no avatar, no kit and no profile")
	stored = _stored(IDS[2])
	check(stored.loadout.items().is_empty() and _count(stored.stash, &"rifle") == 0, "the refused rejoin changed nothing in the saved profile")
	var fresh := NetRaid.new()
	check(fresh._had_run.is_empty(), "a new raid process starts with no player marked as played")
	fresh.free()


# --- (e) ------------------------------------------------------------------------

func scenario_bad_ids() -> void:
	print("-- (e) bad player ids")
	var cases := {"bad id!": "has a space and !", "../escape": "is a path traversal", "x".repeat(29): "is 29 characters",
		"dev_t155_alice": "is already in use"}
	var i := 0
	for id: String in cases:
		var refused0 := S.refused
		var avatars0 := S.avatars_node.get_child_count()
		var c := _branch("C%d" % i, id)
		i += 1
		_bad.append(c)
		check(c.start_client("127.0.0.1", _port) == OK, "the client with an id that %s starts" % cases[id])
		await _wait(func() -> bool: return S.refused > refused0, "the server to refuse the id that %s" % cases[id])
		await _ticks(20)
		check(S.refused == refused0 + 1 and S.avatars_node.get_child_count() == avatars0 and c.client == null and c.profile == null,
			"the id that %s is refused: no avatar, no raid_info, no profile" % cases[id])
	check(not FileAccess.file_exists("user://escape.json"), "no file escaped the profile directory")
	check(S.server.peers.has(A.my_id) and S.server.peers.has(B.my_id), "the legitimate clients are unaffected")


# --- cleanup --------------------------------------------------------------------

func _cleanup_files() -> void:
	var abs_dir := ProjectSettings.globalize_path(_pdir)
	for f in DirAccess.get_files_at(abs_dir): # #512: this test's own dir, never the shared user://server_profiles
		DirAccess.remove_absolute(abs_dir.path_join(f))
	DirAccess.remove_absolute(abs_dir)
	if FileAccess.file_exists(LOCAL):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(LOCAL))


func _cleanup() -> void:
	var raids: Array = [A, B, S]
	raids.append_array(_bad)
	for raid: NetRaid in raids:
		if raid != null and is_instance_valid(raid):
			raid.set_physics_process(false)
			raid.set_process(false)
			if raid.multiplayer.multiplayer_peer != null:
				raid.multiplayer.multiplayer_peer.close()
	for vp in _branches:
		if is_instance_valid(vp):
			set_multiplayer(null, vp.get_path())
			vp.queue_free()
	_branches.clear()
	_cleanup_files()
