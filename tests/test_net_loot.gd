extends SceneTree
## Networked loot (#267 D1, #36 S5: S5.1-S5.4 and S5.6 for containers, bodies, piles and bags; design.md "Networking"
## N3a as built, "Server loot"). Run: godot --headless --path . -s tests/test_net_loot.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1), seed 4242, the server's
## N7a outbox on, no mobs. A logs in with a profile fixture whose loadout is real (a rifle, a full ammo stack, a medkit,
## a vest worn, a bandage in the pouch); B's loadout is empty. The test moves server avatars directly (the server is the
## authority on positions; each client is corrected by reconciliation) and picks the server's own spawned crates.
##   units: the raid intent packet (round trip, a MAX_PAINT drag fits, bad magic or size refused), the loot payloads
##     (own state, contents, container entry; malformed ones refused, overlapping or unknown items refused when
##     mirrored), the container namespace's GONE, the 8-field snapshot, and the leak checker's container clauses
##   arming: A's server avatar carries its real loadout, armor and pouch (the profile's own objects), fights with its
##     rifle and never with the default SMG; B's empty loadout gets the N15 pistol kit; Profile.current is untouched; A's
##     client mirror shows its own bag, pouch and armor with the server's item uids
##   S5.1: A opens a crate in reach and takes an item through the real intent packet: it is in A's server bag, gone from
##     the crate, and A's mirrors (bag and open contents) show it
##   S5.2: A and B have the crate open; the same take from both is queued before one server tick: exactly the lower peer
##     id gets it, the other is rejected and counted, and no item uid exists twice in any server inventory, container,
##     hand or client mirror
##   S5.3: forged intents are rejected, counted per peer by reason, and change nothing: out of reach, a forged grid, an
##     item of B's bag, an unknown container, a count field, malformed packets (bad bytes, oversized, wrong types, an
##     object, not a Dictionary), and a flood over 20 per second (the excess is dropped, not applied)
##   S5.6: with B out of sight, A opens a crate, opens its bag and drops a pile: B's outbox and received record hold none
##     of it (leaks() in the container namespace, and no stack uid of A's in any loot payload to B)
##   S5.4: A is killed by server damage; its body holds its real loadout and armor, not its pouch; the body stays out of
##     B's payloads while B cannot see it; B walks up, opens it and takes the rifle
## The #267 review fixes (R1):
##   F1: two servers on one layout seed roll different loot seeds and crate contents; this test's server rolls its own
##     (the harness pins none here), and its loot seed is in no outbox payload and no captured output line
##   F4: raid intents travel as JSON: a malformed packet (bad bytes, an object, a non-Dictionary, a bad cell, a uid that
##     is not whole, an unknown action) is counted and prints no engine error line
##   F5: in S5.2 the higher peer id's packet always arrives first, so "the lower id wins" differs from arrival order
##   F7: OPEN needs a clear line from the actor's eye on the server: a crate behind a wall within 24 px, and a vault
##     crate behind the closed vault door, are rejected (blocked) and counted
##   F3: B's predicted avatar mirrors its armor (spring boots) and its med use: a jump with spring boots needs no
##     correction, and walking while healing at most PARITY_BOUND
##   F9: B disconnects holding its pouch's bandage on the cursor: the stack goes back to the pouch at once (its avatar
##     stays in the raid, #268)

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 240.0
## F3 (design.md "Quick-use intents", prediction): corrections allowed while walking through one med use. The client
## learns the use's start and end a round trip late, so each may cost a correction, and one more while its OWN and the
## snapshot that first shows the change arrive out of order (different channels).
const PARITY_BOUND := 4
## A crate counts as far from another when its x is this far off: past the N13 sight rect's half width (320 + 112).
const FAR_X := 520.0
## The server's pinned loot seed (every scenario but F1, which rolls) and the stacks the near crate needs for S5.1-S5.6.
const LOOT_SEED := 7340113
const NEAR_STACKS := 4
const WALK_RUN := 200.0

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var a_id := 0
var b_id := 0
## The crate A and B loot (nearest the spawn with loot) and one far from it (B's spot while it must not see A).
var near: LootContainer
var far: LootContainer
var _out: OutputCapture
## F1: outbox payloads scanned for the loot seed, leaks found, and the payloads already scanned (peer, tick, kind,
## hash).
var _scanned := 0
var _leaks := 0
var _seen := {}


## Every line the engine logs, messages and errors (an error as "ERROR: ..."), so the loot seed can be searched for in
## the output and a malformed packet shown to print no engine error.
class OutputCapture extends Logger:
	var lines := PackedStringArray()
	var errors := PackedStringArray()
	var _lock := Mutex.new()

	func _log_message(message: String, _error: bool) -> void:
		_lock.lock()
		lines.append(message)
		_lock.unlock()

	func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool,
			_error_type: int, _script_backtrace: Array[ScriptBacktrace]) -> void:
		_lock.lock()
		var text := "ERROR: %s %s (%s:%d %s)" % [code, rationale, file, line, function]
		lines.append(text)
		errors.append(text)
		_lock.unlock()

	func text() -> String:
		_lock.lock()
		var t := "\n".join(lines)
		_lock.unlock()
		return t

	func error_count() -> int:
		_lock.lock()
		var n := errors.size()
		_lock.unlock()
		return n


func _initialize() -> void:
	_out = OutputCapture.new()
	OS.add_logger(_out)
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	test_units()
	check_loot_seed_rolled()
	H.loadouts["a"] = _fixture_a
	H.loot_seed = LOOT_SEED # fixed: every scenario but F1 needs known crate contents (F1 rolls on its own servers)
	if await _start():
		check_arming()
		if _pick_crates():
			await scenario_take()
			_scan_outboxes()
			await scenario_race()
			_scan_outboxes()
			await scenario_forged()
			_scan_outboxes()
			await scenario_hidden()
			_scan_outboxes()
			await scenario_body()
			_scan_outboxes()
			await scenario_parity()
			_scan_outboxes()
			await scenario_disconnect()
			_scan_outboxes()
		check_loot_seed_never_leaves()
	H.cleanup()
	OS.remove_logger(_out)
	print("net loot tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


## A's profile fixture: a real loadout (rifle, 60 rounds, a medkit), a vest worn, a bandage in the secure pouch.
func _fixture_a(p: Profile) -> void:
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"rifle")))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), 60))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"medkit")))
	p.armor.wear(ItemStack.new(ItemRegistry.get_def(&"vest")))
	p.pouch.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))


# --- units ------------------------------------------------------------------------------------------------------------

func test_units() -> void:
	print("-- units")
	var open := {"action": RaidIntents.OPEN, "container": 7}
	var b := NetIntent.encode_raid(open)
	check(b[0] == NetIntent.RAID_MAGIC and NetIntent.decode_raid(b) == open, "a raid intent survives the packet round trip")
	var targets := []
	for i in RaidIntents.MAX_PAINT:
		targets.append([RaidIntents.GRID_CONTAINER, Vector2i(i % 10, i / 10)])
	var paint := {"action": RaidIntents.PAINT, "targets": targets, "one_each": false, "held": 12345}
	var pb := NetIntent.encode_raid(paint)
	check(pb.size() <= NetIntent.MAX_RAID_BYTES and NetIntent.decode_raid(pb) == paint,
		"a drag over MAX_PAINT cells fits the raid intent cap (%d of %d bytes)" % [pb.size(), NetIntent.MAX_RAID_BYTES])
	var big := PackedByteArray([NetIntent.RAID_MAGIC])
	big.resize(NetIntent.MAX_RAID_BYTES + 1)
	var wrong := b.duplicate()
	wrong[0] = NetIntent.INTENT_MAGIC
	var list := PackedByteArray([NetIntent.RAID_MAGIC])
	list.append_array(var_to_bytes([1, 2]))
	check(NetIntent.decode_raid(big) == null and NetIntent.decode_raid(wrong) == null and NetIntent.decode_raid(list) == null
		and NetIntent.decode_raid(PackedByteArray([NetIntent.RAID_MAGIC])) == null,
		"an oversized packet, a wrong magic, a non-Dictionary and an empty body decode to nothing")
	# F4: the body is JSON; cells travel as [x, y] and come back as Vector2i, names as StringNames, ids as ints.
	var cell := {"action": RaidIntents.CELL, "grid": RaidIntents.GRID_BAG, "cell": Vector2i(3, 2), "right": true, "item": 9,
		"held": 0}
	var dc: Variant = NetIntent.decode_raid(NetIntent.encode_raid(cell))
	check(dc is Dictionary and dc == cell and typeof(dc.cell) == TYPE_VECTOR2I and typeof(dc.action) == TYPE_STRING_NAME
		and typeof(dc.grid) == TYPE_STRING_NAME and typeof(dc.item) == TYPE_INT
		and NetIntent.decode_raid(_raw('{"container":7,"action":"open"}')) == open,
		"a raid intent is JSON on the wire: a cell is an [x, y] pair, and the decoded fields have their RaidIntents types")
	var json_bad := [
		['{"action":"open","container":7.5}', "a uid that is not whole"],
		['{"action":"open","container":null}', "a null field"],
		['{"action":"open","container":"7"}', "a uid as a string"],
		['{"action":"cell","grid":"bag","cell":[1],"right":false,"item":0,"held":0}', "a cell that is not a pair"],
		['{"action":"cell","grid":"bag","cell":[1.5,2],"right":false,"item":0,"held":0}', "a cell that is not whole"],
		['{"action":"paint","targets":[["bag"]],"one_each":false,"held":3}', "a paint target that is not [grid, cell]"],
		['{"action":"teleport"}', "an unknown action"],
		['{"action":"open","container":7,"count":1}', "an extra field"],
		['[{"action":"open","container":7}]', "a JSON array"],
		['{"action":"open","container":7', "truncated JSON"],
		['{"action":"open","container":7}é', "a byte outside printable ASCII"],
	]
	var refused_json := []
	for jb: Array in json_bad:
		if NetIntent.decode_raid(_raw(jb[0])) != null:
			refused_json.append(jb[1])
	check(refused_json.is_empty(), "%d malformed JSON raid intents decode to nothing (accepted: %s)" % [json_bad.size(), refused_json])

	var bag := Inventory.new(10, 6)
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	bag.auto_place(rifle)
	var pouch := Inventory.secure_pouch(2, 2)
	var armor := ArmorSet.new()
	var vest := ItemStack.new(ItemRegistry.get_def(&"vest"))
	armor.wear(vest)
	var own := NetLoot.own(5, true, 0, bag, pouch, armor, null)
	check(NetEvent.valid(own) and int(own[0]) == NetEvent.OWN, "an own-state payload is a valid event")
	var mirror := NetLoot.mirror_own(own)
	check(not mirror.is_empty() and (mirror.bag as Inventory).with_uid(rifle.uid).size() == 1
		and (mirror.armor as Array).size() == 1 and (mirror.armor[0] as ItemStack).uid == vest.uid and mirror.hand == null,
		"the own-state mirror keeps the server's uids and places")
	var contents := NetLoot.contents(6, 99, bag)
	check(NetEvent.valid(contents) and NetEvent.valid(NetLoot.contents_closed(7, 99)), "contents and closed payloads are valid events")
	var row: Array = NetLoot.stack_entry(rifle)
	var overlap := [NetEvent.CONTENTS, 6, 99, true, [10, 6, [row, [rifle.uid + 1000] + row.slice(1)]]]
	var unknown := [NetEvent.CONTENTS, 6, 99, true, [10, 6, [[rifle.uid, "no_such_item", 1, 0, 0, false, []]]]]
	check(NetEvent.valid(overlap) and NetLoot.mirror_grid(overlap[4]) == null and NetLoot.mirror_grid(unknown[4]) == null,
		"two stacks on one cell, or an unknown item, are refused when mirrored")
	var dup := own.duplicate(true)
	(dup[4][2] as Array).append([rifle.uid] + row.slice(1, 3) + [5, 0, false, []])
	check(NetLoot.mirror_own(dup).is_empty(), "an own state naming one uid twice is refused when mirrored")
	# F3: the own state also carries the worn pieces' perks and the busy bits (a med or an armor swap in use).
	var boots := ItemStack.new(ItemRegistry.get_def(&"runners"))
	boots.perk = &"spring"
	armor.wear(boots)
	var own2 := NetLoot.own(5, false, 0, bag, pouch, armor, null, NetLoot.BUSY_MED)
	var m2 := NetLoot.mirror_own(own2)
	var worn2: Array = m2.get("armor", [])
	check(NetEvent.valid(own2) and worn2.size() == 2 and (worn2[1] as ItemStack).perk == &"spring"
		and (worn2[0] as ItemStack).perk == &"" and int(m2.get("busy", -1)) == NetLoot.BUSY_MED,
		"the own-state mirror keeps each worn piece's perk and the busy bits (a med in use)")
	armor.take_off(&"boots")
	var g := [10, 6, []]
	var bad := [
		[NetEvent.CONTENTS, 6, 99, true], [NetEvent.CONTENTS, 6, 99, false, []], [NetEvent.CONTENTS, 6, 0, true, [10, 6, []]],
		[NetEvent.CONTENTS, 6, 99, true, [0, 6, []]], [NetEvent.CONTENTS, 6, 99, true, [10, 6, [[1, "rifle", 1, 0, 0]]]],
		[NetEvent.CONTENTS, 6, 99, true, [10, 6, [[1, &"rifle", 1, 0, 0, false, []]]]],
		[NetEvent.CONTENTS, 6, 99, true, [10, 6, [[1, "rifle", 0, 0, 0, false, []]]]],
		[NetEvent.CONTENTS, 6, 99, true, [10, 6, [[1, "rifle", 1, 0.0, 0, false, []]]]],
		[NetEvent.OWN, 5, true, 0, g, [], [], [], [], 0], [NetEvent.OWN, 5, 1, 0, g, g, [], [], [], 0],
		[NetEvent.OWN, 5, true, -1, g, g, [], [], [], 0], [NetEvent.OWN, 5, true, 0, g, g, [], [[], []], [], 0],
		[NetEvent.OWN, 5, true, 0, g, g, [], []], [NetEvent.OWN, 5, true, 0, g, g, [], [], [""], 0],
		[NetEvent.OWN, 5, true, 0, g, g, [], [], [], NetLoot.BUSY_MAX + 1], [NetEvent.OWN, 5, true, 0, g, g, [], [], [], 1.0],
		[NetEvent.OWN, 5, true, 0, g, g, [[1, "vest", 1, -1, -1, false, []]], [], [&"spring"], 0],
	]
	var refused := true
	for e in bad:
		refused = refused and not NetEvent.valid(e)
	check(refused, "malformed contents and own-state payloads are refused (%d shapes)" % bad.size())
	check(NetEvent.valid(NetEvent.gone(3, 12, NetEvent.NS_CONTAINER)) and not NetEvent.valid([NetEvent.GONE, 3, 12, 9]),
		"a GONE in the container namespace is valid, an unknown namespace is not")
	var entry := [12, LootContainer.Kind.CRATE, Vector2(100, 200), 3]
	check(NetLoot.valid_container_entry(entry) and not NetLoot.valid_container_entry([12, 9, Vector2(1, 2), 3])
		and not NetLoot.valid_container_entry([12, 0, Vector2(1, 2), -1]) and not NetLoot.valid_container_entry([0, 0, Vector2.ZERO, 0]),
		"a container entry is [uid, kind, position, stack count]; a bad kind, count or uid is refused")
	var move := [Vector2.ZERO, Vector2.ZERO, true, false, 0.0, false, 0.0, 0.0, 0.0, false, 0.0, false, 0.0]
	var snap := [10, 1, move, [], [100.0, 12, false, 0.0, 0, true, 1.0, 0.0, false], [], [], [entry]]
	check(NetClient.valid_snapshot(snap) and not NetClient.valid_snapshot(snap.slice(0, 7) + [[[0, 0, Vector2.ZERO, 0]]]),
		"the protocol-8 snapshot carries container entries (index 7), each checked")
	check(NetRaid.PROTOCOL_VERSION >= 8, "protocol 8 or later (networked loot; %d)" % NetRaid.PROTOCOL_VERSION)

	var x := 12
	var truth := func(_t: int) -> Dictionary: return {"pos": Vector2(100, 200), "hitbox": Rect2(92, 184, 16, 16)}
	var cases := [
		["a container entry for X", [[10, &"snapshot", snap]], true],
		["a GONE for X", [[10, &"event", NetEvent.gone(10, x, NetEvent.NS_CONTAINER)]], true],
		["X's contents", [[10, &"contents", NetLoot.contents(10, x, Inventory.new(4, 3))]], true],
		["X's closed notice", [[10, &"contents", NetLoot.contents_closed(10, x)]], true],
		["an own state with X open", [[10, &"own", NetLoot.own(10, false, x, bag, pouch, armor, null)]], true],
		["another container's entry", [[10, &"snapshot", snap.slice(0, 7) + [[[13, 0, Vector2(900, 200), 1]]]]], false],
		["a mob body's GONE with X's number", [[10, &"event", NetEvent.gone(10, x, NetEvent.NS_BODY)]], false],
	]
	for c: Array in cases:
		var found := NetHarness.leaks(c[1], x, truth, 0, 20, NetEvent.NS_CONTAINER)
		check(found.is_empty() != bool(c[2]), "leak checker (container namespace): %s -> %s" % [c[0], "leak" if c[2] else "clean"])


# --- arming --------------------------------------------------------------------------------------------------------------

func _start() -> bool:
	var started: bool = await H.start(SEED, true)
	S = H.S
	A = H.A
	B = H.B
	if not started:
		return false
	a_id = H.a_id
	b_id = H.b_id
	return await H.wait(func() -> bool: return A.client.own_tick >= 0 and B.client.own_tick >= 0, "both own-state mirrors")


func check_arming() -> void:
	print("-- arming from the server profile")
	var pa: NetServer.Peer = S.server.peers[a_id]
	var pb: NetServer.Peer = S.server.peers[b_id]
	var av_a := pa.avatar
	var av_b := pb.avatar
	check(av_a.inventory == pa.profile.loadout and pa.raid_inventory == av_a.inventory and av_a.armor == pa.profile.armor
		and pa.pouch == pa.profile.pouch, "A's avatar carries its server profile's own loadout, armor and pouch")
	check(_contents(av_a.inventory) == {&"rifle": 1, &"ammo": 60, &"medkit": 1},
		"A's bag is its real loadout, not the kit (%s)" % _contents(av_a.inventory))
	check(av_a.guns.size() == 1 and av_a.gun.id == &"rifle", "A fights with the rifle it carried in (no default SMG, no pistol)")
	check(av_a.armor.piece(&"chest") != null and av_a.armor.piece(&"chest").def.id == &"vest" and _contents(pa.pouch) == {&"bandage": 1},
		"A wears its vest and keeps its bandage in the pouch")
	check(_contents(av_b.inventory) == {&"pistol": 1, &"ammo": 36, &"bandage": 1} and av_b.gun.id == &"pistol"
		and av_b.guns.size() == 1 and pb.raid_inventory == av_b.inventory and av_b.inventory == pb.profile.loadout,
		"fallback: B's empty loadout gets the N15 pistol kit, in its raid inventory (%s)" % _contents(av_b.inventory))
	check(pa.looting != null and pa.looting.is_inside_tree() and pa.looting.player == av_a and pa.looting.pouch == pa.pouch,
		"each server avatar has its own Looting session (the RaidIntents actor) with its pouch")
	check(H.profile_untouched(), "the server never read or changed Profile.current")
	check(_uids(A.client.bag) == _uids(av_a.inventory) and _uids(A.client.pouch) == _uids(pa.pouch)
		and A.client.armor_pieces.size() == 1 and (A.client.armor_pieces[0] as ItemStack).uid == av_a.armor.piece(&"chest").uid,
		"A's client mirror shows its own bag, pouch and armor with the server's uids")
	check(_uids(B.client.bag) == _uids(av_b.inventory) and not _overlaps(_uids(A.client.bag), _uids(av_b.inventory)),
		"B's mirror is B's kit; neither mirror holds the other's stacks")


## The crate nearest the spawn holding at least two stacks, and one whose x is FAR_X off it.
func _pick_crates() -> bool:
	var spawn := S.level.player_spawn
	var crates: Array[LootContainer] = []
	for c in S.level.get_children():
		if c is LootContainer and (c as LootContainer).kind == LootContainer.Kind.CRATE:
			crates.append(c)
	check(crates.size() == S.level.crate_spawns.size() + S.level.vault_crate_spawns.size() and crates.size() >= 2,
		"the server spawned the level's crates and vault crates (%d)" % crates.size())
	crates.sort_custom(func(p: LootContainer, q: LootContainer) -> bool:
		return p.global_position.distance_to(spawn) < q.global_position.distance_to(spawn))
	for c in crates:
		if c.inventory.items().size() >= NEAR_STACKS:
			near = c
			break
	for c in crates:
		if near != null and absf(c.global_position.x - near.global_position.x) > FAR_X:
			far = c
			break
	check(near != null and far != null, "fixture: a crate with at least %d stacks near the spawn and one far from it" % NEAR_STACKS)
	if near != null:
		var held := [H.avatar(a_id).inventory, H.avatar(b_id).inventory]
		var free := 0
		for s in near.inventory.items():
			if not (held[0].count_of(s.def.id) > 0 or held[1].count_of(s.def.id) > 0):
				free += 1
		check(free >= 3, "fixture: the near crate holds at least 3 stacks of items neither bag has (%d)" % free)
		if free < 3:
			return false
	return near != null and far != null


# --- S5.1 ------------------------------------------------------------------------------------------------------------------

func scenario_take() -> void:
	print("-- S5.1 A takes from a crate")
	await _place(a_id, near.global_position)
	await H.wait(func() -> bool: return A.client.containers.has(near.uid), "the crate's entity to reach A")
	var e: Array = A.client.containers.get(near.uid, [])
	check(not e.is_empty() and int(e[1]) == LootContainer.Kind.CRATE and int(e[3]) == near.inventory.items().size(),
		"A, in sight, gets the crate's state: kind and stack count (%s)" % [e])
	A.send_raid_intent({"action": RaidIntents.OPEN, "container": near.uid})
	await H.wait(func() -> bool: return A.client.contents_id == near.uid, "A's open contents")
	check(_uids(A.client.contents) == _uids(near.inventory), "A's contents mirror is the crate as the server holds it")
	var s := _pick(near, [H.avatar(a_id).inventory])
	if s == null:
		check(false, "fixture: the near crate holds a stack A can take")
		return
	var u := s.uid
	A.send_raid_intent({"action": RaidIntents.TRANSFER, "item": u, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return H.avatar(a_id).inventory.with_uid(u).size() == 1, "the stack in A's server bag")
	check(H.avatar(a_id).inventory.with_uid(u).size() == 1 and near.inventory.with_uid(u).is_empty(),
		"S5.1: the %s is in A's server bag and gone from the crate" % s.def.id)
	var shown := func() -> bool: return A.client.bag.with_uid(u).size() == 1 and A.client.contents.with_uid(u).is_empty()
	await H.wait(shown, "A's mirrors to show the take")
	check(A.client.bag.with_uid(u).size() == 1 and A.client.contents.with_uid(u).is_empty()
		and _uids(A.client.bag) == _uids(H.avatar(a_id).inventory), "S5.1: A's client shows it in its bag and not in the crate")
	check(_peer(a_id).raid_applied >= 2 and _rejections(a_id) == 0, "A's open and take were applied, none rejected")


# --- S5.2 ------------------------------------------------------------------------------------------------------------------

func scenario_race() -> void:
	print("-- S5.2 the same take from A and B in one tick")
	await _place(b_id, near.global_position + Vector2(6, 0))
	B.send_raid_intent({"action": RaidIntents.OPEN, "container": near.uid})
	await H.wait(func() -> bool: return B.client.contents_id == near.uid, "B's open contents")
	var s := _pick(near, [H.avatar(a_id).inventory, H.avatar(b_id).inventory])
	if s == null:
		check(false, "fixture: the near crate holds a stack neither A nor B has")
		return
	var u := s.uid
	var take := NetIntent.encode_raid({"action": RaidIntents.TRANSFER, "item": u, "from": RaidIntents.GRID_CONTAINER})
	var rej_a := _rejections(a_id)
	var rej_b := _rejections(b_id)
	var lo := mini(a_id, b_id)
	var hi := maxi(a_id, b_id)
	var t := S.server.tick
	# The server's own packet handler, as the network calls it. The HIGHER peer id's packet always arrives first, so the
	# rule (the lower peer id wins) and arrival order point at different peers in every run.
	S._on_peer_packet(hi, take)
	S._on_peer_packet(lo, take)
	check(_peer(a_id).raid_queue.size() == 1 and _peer(b_id).raid_queue.size() == 1 and S.server.tick == t,
		"both takes are queued before the server tick runs, the higher peer id's (%d) first" % hi)
	await physics_frame
	check(S.server.tick == t + 1, "one server tick ran")
	check(H.avatar(lo).inventory.with_uid(u).size() == 1 and H.avatar(hi).inventory.with_uid(u).is_empty()
		and near.inventory.with_uid(u).is_empty(), "S5.2: exactly the lower peer id (%d) got the %s" % [lo, s.def.id])
	check(_rejections(hi) == (rej_a if hi == a_id else rej_b) + 1 and int(_peer(hi).raid_rejected.get(RaidIntents.NOT_OWNED, 0)) >= 1
		and _rejections(lo) == (rej_a if lo == a_id else rej_b), "S5.2: the higher peer id's take is rejected and counted")
	var winner: NetClient = A.client if lo == a_id else B.client
	var loser: NetClient = B.client if lo == a_id else A.client
	var settled := func() -> bool:
		return winner.bag.with_uid(u).size() == 1 and winner.contents.with_uid(u).is_empty() \
			and loser.contents.with_uid(u).is_empty()
	await H.wait(settled, "both mirrors to settle")
	var server := _server_uids()
	var dups := []
	for k: int in server:
		if int(server[k]) != 1:
			dups.append(k)
	check(dups.is_empty() and int(server.get(u, 0)) == 1,
		"S5.2: no item uid exists twice across every server bag, pouch, hand, armor and container (%s)" % [dups])
	var mirrors_ok := true
	for c: NetClient in [A.client, B.client]:
		var own := _mirror_uids(c)
		for k: int in own:
			mirrors_ok = mirrors_ok and int(own[k]) == 1
	mirrors_ok = mirrors_ok and winner.bag.with_uid(u).size() == 1 and loser.bag.with_uid(u).is_empty() \
		and not _overlaps(_mirror_uids(A.client).keys(), _mirror_uids(B.client).keys())
	check(mirrors_ok, "S5.2: no uid twice in either client's mirrors, and the stack only in the winner's bag mirror")
	check(_uids(A.client.bag) == _uids(H.avatar(a_id).inventory) and _uids(B.client.bag) == _uids(H.avatar(b_id).inventory)
		and _uids(A.client.contents) == _uids(near.inventory) and _uids(B.client.contents) == _uids(near.inventory),
		"both mirrors match the server: each bag, and the open crate for both")
	A.send_raid_intent({"action": RaidIntents.CLOSE})
	B.send_raid_intent({"action": RaidIntents.CLOSE})
	await H.wait(func() -> bool: return A.client.contents_id == 0 and B.client.contents_id == 0, "both crates closed")
	check(A.client.contents == null and B.client.contents == null, "a CLOSE ends the contents: both mirrors dropped them")


# --- S5.3 ------------------------------------------------------------------------------------------------------------------

func scenario_forged() -> void:
	print("-- S5.3 forged intents")
	await _place(b_id, far.global_position)
	await _fresh_window()
	var pa := _peer(a_id)
	var state := _world_state()
	if H.avatar(b_id).inventory.items().is_empty() or H.avatar(a_id).inventory.items().is_empty():
		check(false, "fixture: A's and B's bags each hold a stack")
		return
	var b_uid := (H.avatar(b_id).inventory.items()[0] as ItemStack).uid
	var a_uid := (H.avatar(a_id).inventory.items()[0] as ItemStack).uid
	# Nothing open yet: an unknown container, then one out of reach.
	await _forge({"action": RaidIntents.OPEN, "container": 987654321}, RaidIntents.UNKNOWN, "an unknown container id")
	await _forge({"action": RaidIntents.OPEN, "container": far.uid}, RaidIntents.REACH, "a crate out of reach")
	A.send_raid_intent({"action": RaidIntents.OPEN, "container": near.uid}) # legit, so the item forgeries meet an open crate
	await H.wait(func() -> bool: return pa.looting.current == near, "A's crate open")
	if near.inventory.items().is_empty():
		check(false, "fixture: the near crate still holds a stack for the forged item intents")
		return
	var c_uid := (near.inventory.items()[0] as ItemStack).uid
	await _forge({"action": RaidIntents.TRANSFER, "item": a_uid, "from": &"bag_b"}, RaidIntents.NOT_OWNED, "a forged grid name")
	await _forge({"action": RaidIntents.TRANSFER, "item": b_uid, "from": RaidIntents.GRID_BAG}, RaidIntents.NOT_OWNED,
		"an item uid from B's bag")
	await _forge({"action": RaidIntents.TRANSFER, "item": c_uid, "from": RaidIntents.GRID_CONTAINER, "count": 1},
		RaidIntents.MALFORMED, "a count field")
	await _forge({"action": RaidIntents.OPEN, "container": "5"}, RaidIntents.MALFORMED, "a mistyped field")
	await _forge({"action": &"teleport", "item": c_uid, "from": RaidIntents.GRID_CONTAINER}, RaidIntents.MALFORMED,
		"an unknown action")
	var errors0 := _out.error_count()
	var junk := PackedByteArray([NetIntent.RAID_MAGIC, TYPE_DICTIONARY, 0, 0, 0, 0xff, 0xff, 0xff, 0x7f, 1, 2, 3])
	await _forge_bytes(junk, "bad bytes")
	await _forge_bytes(_raw('{"action":"cell","grid":"bag","cell":[1],"right":false,"item":0,"held":0}'), "a cell that is not a pair")
	await _forge_bytes(_raw('{"action":"open","container":1e400}'), "a number JSON cannot hold")
	var over := PackedByteArray([NetIntent.RAID_MAGIC])
	over.append_array(var_to_bytes({"action": RaidIntents.OPEN, "container": 1, "pad": "x".repeat(NetIntent.MAX_RAID_BYTES)}))
	await _forge_bytes(over, "an oversized packet")
	var obj := PackedByteArray([NetIntent.RAID_MAGIC])
	obj.append_array(var_to_bytes_with_objects({"action": RaidIntents.OPEN, "container": RefCounted.new()}))
	await _forge_bytes(obj, "an encoded object")
	var arr := PackedByteArray([NetIntent.RAID_MAGIC])
	arr.append_array(var_to_bytes([RaidIntents.OPEN, near.uid]))
	await _forge_bytes(arr, "an Array, not a Dictionary")
	var net_bad0 := int(pa.raid_rejected.get(RaidIntents.MALFORMED, 0))
	(A.multiplayer as SceneMultiplayer).send_bytes(junk, 1, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)
	await H.wait(func() -> bool: return int(pa.raid_rejected.get(RaidIntents.MALFORMED, 0)) > net_bad0, "the networked bad packet")
	check(int(pa.raid_rejected.get(RaidIntents.MALFORMED, 0)) == net_bad0 + 1, "a malformed packet over the network is counted too")
	check(_out.error_count() == errors0, "F4: the malformed packets printed no engine error line (%d: %s)"
		% [_out.error_count() - errors0, _out.errors.slice(errors0)])
	A.send_raid_intent({"action": RaidIntents.CLOSE})
	await H.wait(func() -> bool: return pa.looting.current == null, "A's crate closed")
	check(_world_state() == state, "S5.3: every forged intent changed nothing (every server inventory, container and hand)")
	check(A.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED,
		"A stays connected (the server rejects, it does not trust or crash)")
	# The flood: 40 intents in one window; 20 go through validation, the rest are dropped unapplied.
	await _fresh_window()
	var applied0 := pa.raid_applied
	var throttled0 := pa.raid_throttled
	var rejected0 := _rejections(a_id)
	var release := NetIntent.encode_raid({"action": RaidIntents.RELEASE})
	for i in 40:
		S._on_peer_packet(a_id, release)
	check(pa.raid_queue.size() == NetServer.MAX_RAID_INTENTS_PER_SECOND, "only %d of the flood are queued" % NetServer.MAX_RAID_INTENTS_PER_SECOND)
	await physics_frame
	check(pa.raid_applied == applied0 + 20 and pa.raid_throttled == throttled0 + 20 and _rejections(a_id) == rejected0,
		"S5.3 flood: 20 applied, the other 20 counted as throttled and never applied (applied +%d, throttled +%d)"
		% [pa.raid_applied - applied0, pa.raid_throttled - throttled0])
	await H.ticks(NetServer.INTENT_WINDOW_TICKS + 1)
	A.send_raid_intent({"action": RaidIntents.RELEASE})
	await H.wait(func() -> bool: return pa.raid_applied == applied0 + 21, "an intent in the next window")
	check(pa.raid_applied == applied0 + 21, "the budget is per window: the next second's intent is applied")
	await _fresh_window()
	await _forge_open_through_wall()
	await _forge_open_through_vault_door()


## F7: a crate standing just behind a wall face, within OPEN_RANGE of A's feet: distance alone would let A open it.
func _forge_open_through_wall() -> void:
	var space := S.level.get_world_2d().direct_space_state
	var spawn := S.level.player_spawn
	var eye_y := spawn.y - 20.0
	var face := Vector2.INF
	var n := 0.0
	for dir: float in [-1.0, 1.0]:
		var r := space.intersect_ray(PhysicsRayQueryParameters2D.create(Vector2(spawn.x, eye_y),
			Vector2(spawn.x + dir * 600.0, eye_y), Layers.WORLD))
		if not r.is_empty():
			face = r.position
			n = -dir
			break
	check(face != Vector2.INF, "fixture: a wall face level with the spawn")
	if face == Vector2.INF:
		return
	var stand := Vector2(face.x + n * (_half_width(H.avatar(a_id)) + 1.0), spawn.y)
	var box := LootContainer.crate(1)
	S.level.add_child(box)
	box.global_position = Vector2(stand.x - n * 23.0, spawn.y)
	await _place(a_id, stand)
	var av := H.avatar(a_id)
	var eye := av.global_position + av.shoulder_local()
	var centre := box.global_position + Vector2(0, -LootContainer.CRATE_SIZE.y / 2.0)
	var walled := not space.intersect_ray(PhysicsRayQueryParameters2D.create(eye, centre, Layers.WORLD)).is_empty()
	check(box.in_reach(av.global_position, S.level.get_world_2d(), Looting.OPEN_RANGE) and walled,
		"fixture: a crate %.0f px from A's feet, a wall between A's eye and it" % av.global_position.distance_to(box.global_position))
	await _forge({"action": RaidIntents.OPEN, "container": box.uid}, RaidIntents.BLOCKED, "an OPEN of a crate behind a wall in reach")
	if pa_current() == box:
		A.send_raid_intent({"action": RaidIntents.CLOSE})
		await H.ticks(4)
	box.queue_free()
	await H.ticks(2)


## F7: a vault crate moved just inside the closed (locked) vault door, A just outside it: 23 px apart.
func _forge_open_through_vault_door() -> void:
	var vault: VaultDoor = null
	for d: Door in S.doors:
		if d is VaultDoor:
			vault = d
	var vc: LootContainer = null
	for c in S.level.get_children():
		if c is LootContainer and S.level.vault_crate_spawns.has((c as LootContainer).global_position) \
				and (vc == null or c.global_position.distance_to(vault.global_position) < vc.global_position.distance_to(vault.global_position)):
			vc = c
	check(vault != null and vc != null, "fixture: the level has a vault door and vault crates")
	if vault == null or vc == null:
		return
	var inside := signf(vc.global_position.x - vault.global_position.x)
	var home := vc.global_position
	vc.global_position = vault.global_position + Vector2(inside * 9.0, 0)
	await _place(a_id, vault.global_position - Vector2(inside * 14.0, 0))
	var av := H.avatar(a_id)
	check(vault.is_locked() and vault.collision_layer == Layers.WORLD
		and vc.in_reach(av.global_position, S.level.get_world_2d(), Looting.OPEN_RANGE),
		"fixture: A outside the closed vault door, a vault crate %.0f px away inside" % av.global_position.distance_to(vc.global_position))
	await _forge({"action": RaidIntents.OPEN, "container": vc.uid}, RaidIntents.BLOCKED,
		"an OPEN of a vault crate through the closed vault door")
	if pa_current() == vc:
		A.send_raid_intent({"action": RaidIntents.CLOSE})
		await H.ticks(4)
	vc.global_position = home


func pa_current() -> LootContainer:
	var lt := _peer(a_id).looting
	return lt.current if is_instance_valid(lt.current) else null


## Send `intent` to the server's packet handler for A and expect it rejected for `why`, counted, nothing changed.
func _forge(intent: Variant, why: StringName, what: String) -> void:
	await _forge_bytes(NetIntent.encode_raid(intent), what, why)


func _forge_bytes(bytes: PackedByteArray, what: String, why: StringName = RaidIntents.MALFORMED) -> void:
	var pa := _peer(a_id)
	var n0 := int(pa.raid_rejected.get(why, 0))
	var all0 := _rejections(a_id)
	var applied0 := pa.raid_applied
	var before := _world_state()
	S._on_peer_packet(a_id, bytes)
	await physics_frame
	check(int(pa.raid_rejected.get(why, 0)) == n0 + 1 and _rejections(a_id) == all0 + 1 and pa.raid_applied == applied0
		and _world_state() == before, "S5.3: %s is rejected (%s), counted, and changes nothing" % [what, why])


## Wait for the first tick of an intent window, so a batch sent now is counted in one fresh window.
func _fresh_window() -> void:
	await H.wait(func() -> bool: return S.server.tick % NetServer.INTENT_WINDOW_TICKS == 0, "a fresh intent window")


# --- S5.6 ------------------------------------------------------------------------------------------------------------------

func scenario_hidden() -> void:
	print("-- S5.6 nothing of A's loot reaches B out of sight")
	await _place(b_id, far.global_position)
	await _place(a_id, near.global_position)
	var pa := _peer(a_id)
	check(not S.server.container_relevant(b_id, near) and not S.server.relevant(b_id, a_id),
		"fixture: B can see neither A nor A's crate")
	var t0 := S.server.tick
	A.send_raid_intent({"action": RaidIntents.OPEN, "container": near.uid})
	await H.wait(func() -> bool: return A.client.contents_id == near.uid, "A's open contents")
	var s := _pick(near, [H.avatar(a_id).inventory])
	if s == null:
		check(false, "fixture: the near crate holds a stack A can take (S5.6)")
		return
	A.send_raid_intent({"action": RaidIntents.TRANSFER, "item": s.uid, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return A.client.bag.with_uid(s.uid).size() == 1, "A's take")
	A.send_raid_intent({"action": RaidIntents.CLOSE})
	A.send_raid_intent({"action": RaidIntents.BAG, "open": true})
	await H.wait(func() -> bool: return pa.looting.bag_open and A.client.bag_open, "A's bag open")
	var drop := s.uid
	A.send_raid_intent({"action": RaidIntents.DROP, "item": drop, "from": RaidIntents.GRID_BAG})
	await H.wait(func() -> bool: return pa.looting.last_drop != null and pa.looting.last_drop.is_inside_tree(), "A's pile")
	var pile := pa.looting.last_drop
	await H.wait(func() -> bool: return A.client.containers.has(pile.uid), "A's own pile to reach A")
	A.send_raid_intent({"action": RaidIntents.BAG, "open": false})
	await H.wait(func() -> bool: return not A.client.bag_open, "A's bag closed")
	await H.ticks(10)
	var t1 := S.server.tick
	check(pile.kind == LootContainer.Kind.PILE and pile.inventory.with_uid(drop).size() == 1, "A's drop lies in a pile at its feet")
	check(not S.server.container_relevant(b_id, near) and not S.server.container_relevant(b_id, pile),
		"truth: B saw neither the crate nor the pile through the interval")
	var a_out := _peer(a_id).outbox.filter(func(e: Array) -> bool: return e[1] == &"contents" and int(e[0]) >= t0)
	check(not a_out.is_empty(), "sanity: A's outbox holds the contents it was sent (%d)" % a_out.size())
	var b_out := _peer(b_id).outbox
	var b_rec := NetHarness.received_record(B.client)
	for x: LootContainer in [near, pile]:
		var what := "the crate" if x == near else "the pile"
		var truth := NetHarness.container_truth(x)
		var out_leaks := NetHarness.leaks(b_out, x.uid, truth, t0, t1, NetEvent.NS_CONTAINER)
		var rec_leaks := NetHarness.leaks(b_rec, x.uid, truth, t0, t1, NetEvent.NS_CONTAINER)
		check(out_leaks.is_empty(), "S5.6: no leak of %s in B's outbox (%s)" % [what, out_leaks])
		check(rec_leaks.is_empty(), "S5.6: no leak of %s in B's received record (%s)" % [what, rec_leaks])
	var a_stacks := _uids(H.avatar(a_id).inventory) + _uids(pa.pouch) + _uids(near.inventory) + _uids(pile.inventory)
	for p: Array in [[b_out, "outbox"], [b_rec, "received record"]]:
		var seen := NetHarness.loot_uids(p[0], t0, t1)
		check(not _overlaps(seen.keys(), a_stacks), "S5.6: no stack of A's bag, pouch, crate or pile in B's %s" % p[1])


# --- S5.4 ------------------------------------------------------------------------------------------------------------------

func scenario_body() -> void:
	print("-- S5.4 B loots A's body")
	var pa := _peer(a_id)
	var av_a := H.avatar(a_id)
	var carried := _contents(av_a.inventory)
	for piece: ItemStack in av_a.armor.pieces():
		carried[piece.def.id] = int(carried.get(piece.def.id, 0)) + piece.count
	var pouch := _contents(pa.pouch)
	check(carried.has(&"rifle") and carried.has(&"vest") and pouch == {&"bandage": 1},
		"fixture: A carries its real loadout (rifle) and vest, a bandage in the pouch (%s)" % carried)
	av_a.take_damage(1.0e6, Vector2.LEFT, av_a.global_position, null)
	await H.wait(func() -> bool: return pa.kia and pa.body != null, "A's death on the server")
	var body := pa.body
	var t0 := S.server.tick
	check(_contents(body.inventory) == carried and body.kind == LootContainer.Kind.PLAYER_BODY,
		"S5.4: A's body holds everything it carried and wore (%s)" % _contents(body.inventory))
	# The loot is rolled (F1), so A may have taken a bandage or a pistol from a crate: the pouch's own stack is checked
	# by uid, and the body is A's loadout (its rifle), not the kit.
	check(_contents(pa.pouch) == {&"bandage": 1} and not _overlaps(_uids(body.inventory), _uids(pa.pouch))
		and _contents(body.inventory).has(&"rifle"), "S5.4: the pouch stays out of the body, and it is A's loadout, not the kit")
	await H.ticks(20)
	var t1 := S.server.tick
	check(not S.server.container_relevant(b_id, body), "truth: B cannot see A's body")
	var truth := NetHarness.container_truth(body)
	var l1 := NetHarness.leaks(_peer(b_id).outbox, body.uid, truth, t0, t1, NetEvent.NS_CONTAINER)
	var l2 := NetHarness.leaks(NetHarness.received_record(B.client), body.uid, truth, t0, t1, NetEvent.NS_CONTAINER)
	check(l1.is_empty() and l2.is_empty() and not B.client.containers.has(body.uid),
		"S5.6: the body's state reaches B in nothing while B cannot see it (%s %s)" % [l1, l2])
	await _place(b_id, body.global_position + Vector2(6, 0))
	await H.wait(func() -> bool: return B.client.containers.has(body.uid), "the body's entity to reach B in sight")
	var e: Array = B.client.containers.get(body.uid, [])
	check(not e.is_empty() and int(e[1]) == LootContainer.Kind.PLAYER_BODY and int(e[3]) == body.inventory.items().size(),
		"in sight, B gets the body's state (a player body, its stack count)")
	B.send_raid_intent({"action": RaidIntents.OPEN, "container": body.uid})
	await H.wait(func() -> bool: return B.client.contents_id == body.uid, "B's view of the body")
	check(_uids(B.client.contents) == _uids(body.inventory), "B's contents mirror is A's body")
	var rifle: ItemStack = null
	for st in body.inventory.items():
		if st.def.id == &"rifle":
			rifle = st
	check(rifle != null, "the body holds A's rifle")
	if rifle == null:
		return
	var u := rifle.uid
	B.send_raid_intent({"action": RaidIntents.TRANSFER, "item": u, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return B.client.bag.with_uid(u).size() == 1, "the rifle in B's mirror")
	check(H.avatar(b_id).inventory.with_uid(u).size() == 1 and body.inventory.with_uid(u).is_empty()
		and B.client.contents.with_uid(u).is_empty(), "S5.4: B took A's rifle: in B's server bag and mirror, gone from the body")
	check(H.avatar(b_id).guns.any(func(g: GunDef) -> bool: return g.id == &"rifle"), "B can fight with the rifle it looted")
	B.send_raid_intent({"action": RaidIntents.CLOSE})
	await H.wait(func() -> bool: return B.client.contents_id == 0, "B's view of the body closed")


# --- F3: prediction parity
# -------------------------------------------------------------------------------------------------

func scenario_parity() -> void:
	print("-- F3: B's prediction mirrors its armor and its med use")
	var bv := H.avatar(b_id)
	var spot := far.global_position
	var dir := 1.0
	var run := -1.0
	for at: Vector2 in [far.global_position, near.global_position, S.level.player_spawn]:
		for d: float in [-1.0, 1.0]:
			var r := _open_run(bv, at, d)
			if r > run:
				spot = at
				dir = d
				run = r
	check(run >= WALK_RUN, "fixture: B has %.0f px of open floor to walk on while healing" % run)
	await _place(b_id, spot)
	var boots := ItemStack.new(ItemRegistry.get_def(&"runners"))
	boots.perk = &"spring"
	bv.armor.wear(boots) # a fixture change on the server (the authority): B's next OWN carries it
	await H.wait(func() -> bool: return B.client.local.has_perk(&"spring") and is_equal_approx(B.client.local.weight, bv.weight),
		"B's predicted avatar to wear the mirrored spring boots")
	check(B.client.local.has_perk(&"spring") and is_equal_approx(B.client.local.weight, bv.weight)
		and is_equal_approx(B.client.local.jump_velocity(), bv.jump_velocity()),
		"B's client mirrors its armor: the spring perk, the weight and the jump velocity match the server's")
	await H.ticks(30)
	var c0 := B.client.corrections
	var y0 := bv.global_position.y
	var top := y0
	B.client.input_override.buttons = NetInput.JUMP_PRESSED | NetInput.JUMP_HELD
	await physics_frame
	B.client.input_override.buttons = NetInput.JUMP_HELD
	for i in 90:
		if i == 20:
			B.client.input_override.buttons = 0
		top = minf(top, bv.global_position.y)
		await physics_frame
	check(y0 - top > 8.0, "fixture: B jumped on the server (%.1f px)" % (y0 - top))
	check(B.client.corrections == c0, "F3: B's jump in spring boots needed no reconciliation correction (%d)"
		% (B.client.corrections - c0))

	bv.hp = 50.0
	B.client.input_override.move_x = dir
	await H.ticks(30)
	c0 = B.client.corrections
	check(B.client.use_quick(ItemDef.QUICK_HEAL), "B's client sends its MED intent (the bandage)")
	await H.wait(func() -> bool: return bv.med_using, "B's bandage to start")
	var x0 := bv.global_position.x
	await H.wait(func() -> bool: return not bv.med_using, "B's bandage to finish")
	var walked := absf(bv.global_position.x - x0)
	await H.ticks(30)
	B.client.input_override.move_x = 0.0
	var n := B.client.corrections - c0
	check(bv.hp > 50.0 and walked > 16.0, "fixture: B walked %.0f px while its bandage healed on the server" % walked)
	check(n <= PARITY_BOUND, "F3: walking while healing needed %d reconciliation corrections (at most %d)" % [n, PARITY_BOUND])
	await H.ticks(10)

	# #774: over the carry limit the client must run the server's weight and jump, not a clamped one.
	var loads: Array[ItemStack] = []
	while bv.carried_kg() <= bv.carry_capacity() * 1.1: # clearly over, whatever B looted before
		var alloy := ItemStack.new(ItemRegistry.get_def(&"alien_alloy")) # a fixture change on the server, as above
		if not bv.inventory.auto_place(alloy):
			break
		loads.append(alloy)
	check(bv.weight > 1.1 and bv.weight < Player.OVERLOAD_WEIGHT,
		"fixture: B's server avatar is over capacity, short of the worst load (weight %.3f)" % bv.weight)
	await H.wait(func() -> bool: return is_equal_approx(B.client.local.weight, bv.weight), "B's predicted weight over capacity")
	await H.ticks(10)
	check(is_equal_approx(B.client.local.weight, bv.weight)
		and is_equal_approx(B.client.local.jump_velocity(), bv.jump_velocity()),
		"#774: over capacity B's client matches the server: weight %.3f / %.3f, jump %.2f / %.2f px/s"
		% [B.client.local.weight, bv.weight, B.client.local.jump_velocity(), bv.jump_velocity()])
	for alloy: ItemStack in loads:
		bv.inventory.remove(alloy)
	await H.wait(func() -> bool: return is_equal_approx(B.client.local.weight, bv.weight), "B's predicted weight back down")


## Px B's own body can walk from feet `at` towards `dir` before it meets the world (at most 600): its real collision shape
## swept along the floor, so low steps, ledges and doors count as the walls they are.
func _open_run(av: Player, at: Vector2, dir: float) -> float:
	var hit := KinematicCollision2D.new()
	if not av.test_move(Transform2D(0.0, at), Vector2(dir * 600.0, 0.0), hit):
		return 600.0
	return absf(hit.get_travel().x)


# --- F9: a disconnect while holding
# ----------------------------------------------------------------------------------------

func scenario_disconnect() -> void:
	print("-- F9: B disconnects holding a stack")
	var pb := _peer(b_id)
	var prof := pb.profile
	var s := ItemStack.new(ItemRegistry.get_def(&"bandage"))
	check(pb.pouch.auto_place(s) and pb.in_raid, "fixture: a bandage in B's server pouch, mid-raid")
	B.send_raid_intent({"action": RaidIntents.BAG, "open": true})
	await H.wait(func() -> bool: return pb.looting.bag_open, "B's bag open")
	B.send_raid_intent({"action": RaidIntents.CELL, "grid": RaidIntents.GRID_POUCH, "cell": s.pos, "right": false,
		"item": s.uid, "held": 0})
	var holding := func() -> bool: return pb.looting.hold.held != null and pb.looting.hold.held.uid == s.uid
	await H.wait(holding, "B holding the bandage")
	check(holding.call() and pb.pouch.with_uid(s.uid).is_empty(), "B holds its pouch's bandage on the cursor, in no grid")
	B.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return pb.disconnected, "B's disconnect on the server")
	check(prof.pouch.with_uid(s.uid).size() == 1 and pb.looting.hold.held == null and pb.in_raid,
		"F9: on the disconnect the held bandage went back to the pouch (B's avatar stays in the raid, #268), so the profile keeps it")


# --- F1: the loot seed
# ---------------------------------------------------------------------------------------------------

## Two servers on the same layout seed (no clients): each rolls its own loot seed, so their crates differ.
func check_loot_seed_rolled() -> void:
	print("-- F1: each server rolls its loot seed")
	var seeds := []
	var rows := []
	for n in ["L1", "L2"]:
		var r := H.branch(n)
		r.spawn_mobs = false
		r.profiles.dir = NetHarness.PROFILE_DIR # #512: not the shared user://server_profiles (start_server reads it)
		var ok := false
		for attempt in 2:
			if r.start_server("127.0.0.1", randi_range(20000, 45000), SEED) == OK:
				ok = true
				break
		check(ok, "loot-seed server %s starts" % n)
		seeds.append(r.level.loot_seed if ok else 0)
		rows.append(_crate_rows(r) if ok else [])
		H.free_branch(r)
	check(rows[0].size() >= 2 and rows[0].size() == rows[1].size(), "fixture: both servers built the same %d crates" % rows[0].size())
	check(seeds[0] != seeds[1] and rows[0] != rows[1],
		"F1: two servers on one layout seed roll different loot seeds, so their crates hold different loot")


## Every crate of `r`'s level as [position, [item, count, cell] per stack], in position order.
func _crate_rows(r: NetRaid) -> Array:
	var out := []
	for c in r.level.get_children():
		if c is LootContainer:
			var items := []
			for s in (c as LootContainer).inventory.items():
				items.append([str(s.def.id), s.count, s.pos])
			out.append([c.global_position, items])
	out.sort_custom(func(p: Array, q: Array) -> bool:
		return p[0].x < q[0].x or (p[0].x == q[0].x and p[0].y < q[0].y))
	return out


## Search every outbox payload not yet scanned (the 600-tick ring ages them out, so after each scenario) for the loot
## seed: as an int leaf, and in text form in the payload's printed form.
func _scan_outboxes() -> void:
	var seed_value := S.level.loot_seed
	var text_form := str(seed_value)
	for p: NetServer.Peer in S.server.peers.values():
		for e: Array in p.outbox:
			var key := "%d|%d|%s|%d" % [p.id, e[0], e[1], var_to_bytes(e[2]).hex_encode().hash()]
			if _seen.has(key):
				continue
			_seen[key] = true
			_scanned += 1
			var leaves := []
			_leaves(e[2], leaves)
			var leak := leaves.any(func(x: Variant) -> bool: return typeof(x) == TYPE_INT and int(x) == seed_value)
			if text_form.length() >= 6 and var_to_str(e[2]).contains(text_form):
				leak = true
			if leak:
				_leaks += 1
				print("  loot seed found in a %s payload at tick %d" % [e[1], e[0]])


func check_loot_seed_never_leaves() -> void:
	var text_form := str(S.level.loot_seed)
	check(_scanned > 200 and _leaks == 0, "F1: the loot seed is in none of %d outbox payloads (%d found)" % [_scanned, _leaks])
	check(_out.lines.size() > 50 and not _out.text().contains(text_form),
		"F1: the loot seed is in none of %d captured output lines" % _out.lines.size())


## Every leaf of a payload, depth first.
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


## A raid intent packet whose body is `text` as UTF-8, as a forger would write it.
static func _raw(text: String) -> PackedByteArray:
	var b := PackedByteArray([NetIntent.RAID_MAGIC])
	b.append_array(text.to_utf8_buffer())
	return b


func _half_width(p: Player) -> float:
	var cs := p.get_node("CollisionShape2D") as CollisionShape2D
	return ((cs.shape as RectangleShape2D).size.x) / 2.0


# --- helpers -----------------------------------------------------------------------------------------------------------------

func _peer(id: int) -> NetServer.Peer:
	return S.server.peers[id]


## Put `id`'s server avatar at `at` (feet), at rest, and let the clients see it.
func _place(id: int, at: Vector2) -> void:
	var av := H.avatar(id)
	av.global_position = at
	av.velocity = Vector2.ZERO
	await H.ticks(12)


func _rejections(id: int) -> int:
	var n := 0
	for k in _peer(id).raid_rejected:
		n += int(_peer(id).raid_rejected[k])
	return n


## The first stack in `c` whose item none of `avoid` holds (so a take can never merge it away), else null.
func _pick(c: LootContainer, avoid: Array) -> ItemStack:
	for s in c.inventory.items():
		var held := false
		for inv: Inventory in avoid:
			held = held or inv.count_of(s.def.id) > 0
		if not held:
			return s
	return null


func _contents(inv: Inventory) -> Dictionary:
	var out := {}
	if inv == null:
		return out
	for s in inv.items():
		out[s.def.id] = int(out.get(s.def.id, 0)) + s.count
	return out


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


## uid -> count over one client's own mirrors (bag, pouch, armor, hand); its open contents are another grid.
func _mirror_uids(c: NetClient) -> Dictionary:
	var out := {}
	for inv: Inventory in [c.bag, c.pouch]:
		if inv != null:
			for s in inv.items():
				out[s.uid] = int(out.get(s.uid, 0)) + 1
	for s: ItemStack in c.armor_pieces + ([c.hand] if c.hand != null else []):
		out[s.uid] = int(out.get(s.uid, 0)) + 1
	return out


## Every server inventory's stacks as text (uid, item, count, place), so a forged intent that moved, split or merged
## anything shows.
func _world_state() -> String:
	var rows := []
	for p: NetServer.Peer in S.server.peers.values():
		rows.append(["peer", p.id, _rows(p.avatar.inventory), _rows(p.pouch), p.looting.hold.held != null])
	for n in get_nodes_in_group(LootContainer.GROUP):
		if S.is_ancestor_of(n):
			rows.append(["box", (n as LootContainer).uid, _rows((n as LootContainer).inventory)])
	return var_to_str(rows)


func _rows(inv: Inventory) -> Array:
	var out := []
	for s in inv.items():
		out.append([s.uid, s.def.id, s.count, s.pos, s.rotated])
	out.sort()
	return out
