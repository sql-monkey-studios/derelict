extends SceneTree
## Weapon attachments over the network (#380 D3; design.md "Weapon attachments (#380)", "Networking" N13).
## Run: godot --headless --path . -s tests/test_net_attachments.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1), seed 4242, no mobs. A logs
## in with a loadout of a pistol and an SMG (its input selects the SMG, slot 1), a stack of ammo, a scope, a suppressor
## and an extended mag; B's loadout is empty (the N15 pistol kit). The pistol keeps A's predicted avatar on the gun it
## spawned with, so the SMG is reached by slot (not a gun change on the OWN mirror, which would leave the client's
## switch timer running: it never ticks gun timers).
##   units: protocol 16; a stack entry's seventh field (the mounted attachment ids, in slot order) and its shape checks;
##     the mirror keeps only real attachments that fit the gun, one per slot; BUSY_ATTACH in the own state; the ATTACH
##     packet round trip; a sell intent for a fitted gun sells it with its attachments
##   AC8 swap: A's ATTACH reaches the server and is applied there; A's client learns of the swap from OWN (BUSY_ATTACH),
##     and its own-bag mirror shows the scope mounted only after the server applied it, ATTACH_TIME after the start
##   N13 (O8): the scope on A's gun in hand grows A's server sight rect by the scope's look-ahead; B's (a pistol) does not
##   AC8 prediction: with fire held through a swap neither the server nor A's client (BUSY_ATTACH set) fires a shot; once
##     the swap is over both do; a second ATTACH while the swap runs (a busy actor) is STATE and changes nothing
##   AC8 forged: a gun of B's, an attachment in a slot made for another, a slot the gun lacks, a non-attachment, a
##     removal from an empty slot and a closed bag are each rejected, counted, and change nothing
##   AC8 removal: an ATTACH with item 0 takes the scope off; only the server applies it, ATTACH_TIME after the start, and
##     A's own-bag mirror shows the scope loose only from an OWN built after that
##   AC8 pouch: A moves the scope into its own pouch (BAG_MOVE) and mounts it from there; it leaves the server pouch and
##     A's pouch mirror only when the server applies the swap
##   AC8 spare rounds: with the extended mag on and a known magazine count of 45, removing it puts the 15 spare rounds
##     into A's server bag (and so its own-bag mirror), the magazine reading 30 of 30
##   AC3 (network): A dies; a dead actor's ATTACH is ignored; its body's CONTENTS (to B) carry the mounted attachments;
##     B takes the gun and its own-bag mirror carries them too, with no attachment duplicated anywhere

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 150.0
## The server's ticks per second (one swap is Player.ATTACH_TIME of them).
const TPS := 60

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var a_id := 0
var b_id := 0
## Loose attachments the level's own loot rolled into its containers at the start (crates and vault crates roll them,
## LootTable.ATTACHMENTS): _loose counts only the ones the scenarios moved.
var _level_loose := {}


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	test_units()
	H.loadouts["a"] = _fixture_a
	if await _start():
		if await check_arming():
			await scenario_swap()
			check_scoped_sight()
			await scenario_fire_held_through_swap()
			await scenario_forged()
			await scenario_removal()
			await scenario_pouch_mount()
			await scenario_ext_mag_spare_rounds()
			await scenario_body()
	H.cleanup()
	print("net attachments tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


## A's profile fixture: a pistol, an SMG, ammo, and one of each attachment, all in the loadout.
func _fixture_a(p: Profile) -> void:
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"pistol")))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"smg")))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), 60))
	for id: StringName in [&"scope", &"suppressor", &"ext_mag"]:
		p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(id)))


# --- units ------------------------------------------------------------------------------------------------------------

func test_units() -> void:
	print("-- units")
	check(NetRaid.PROTOCOL_VERSION >= 16,
		"protocol 16 or later (a stack entry carries its mounted attachments; BUSY_ATTACH; %d)"
		% NetRaid.PROTOCOL_VERSION)
	check(NetLoot.STACK_FIELDS == 7, "a stack entry has 7 fields")
	var smg := _gun(&"smg", [&"suppressor", &"scope"])
	var row := NetLoot.stack_entry(smg)
	check(row.size() == 7 and row[6] == ["suppressor", "scope"],
		"a stack entry's seventh field lists the mounted attachment ids as Strings, muzzle, optic, mag (%s)" % [row])
	check(NetLoot.stack_entry(ItemStack.new(ItemRegistry.get_def(&"bandage")))[6] == [],
		"a stack with nothing mounted carries an empty list")
	var m := NetLoot.mirror_stack(row)
	check(m != null and m.uid == smg.uid and _key(m) == "suppressor,scope"
		and m.attachments.get(Attachments.OPTIC) == ItemRegistry.get_def(&"scope"),
		"the mirror of that entry carries the same attachments in the same slots")
	var odd := [
		[&"pistol", ["scope", "suppressor"], "suppressor", "a pistol's optic is dropped (it has no optic slot)"],
		[&"rifle", ["scope", "scope"], "scope", "a second id for one slot is dropped"],
		[&"rifle", ["bandage", "no_such_item", "ext_mag"], "ext_mag", "a non-attachment and an unknown id are dropped"],
		[&"bandage", ["scope"], "", "a non-gun keeps nothing"],
	]
	for o: Array in odd:
		var e: Array = [77, str(o[0]), 1, 0, 0, false, o[1]]
		var ms := NetLoot.mirror_stack(e)
		check(NetEvent.valid(_contents_with(e)) and ms != null and _key(ms) == o[2],
			"mirror: %s (%s -> \"%s\")" % [o[3], o[1], _key(ms) if ms != null else "null"])
	var bad := [
		[[1, "smg", 1, 0, 0, false], "six fields"],
		[[1, "smg", 1, 0, 0, false, "scope"], "a seventh field that is not an Array"],
		[[1, "smg", 1, 0, 0, false, ["scope", "suppressor", "ext_mag", "scope"]], "four ids"],
		[[1, "smg", 1, 0, 0, false, [3]], "an id that is not a String"],
		[[1, "smg", 1, 0, 0, false, [&"scope"]], "an id sent as a StringName"],
		[[1, "smg", 1, 0, 0, false, [""]], "an empty id"],
		[[1, "smg", 1, 0, 0, false, ["x".repeat(NetLoot.MAX_ID_CHARS + 1)]], "an id over MAX_ID_CHARS"],
	]
	var accepted := []
	for b: Array in bad:
		if NetEvent.valid(_contents_with(b[0])):
			accepted.append(b[1])
	check(accepted.is_empty(), "%d malformed stack entries are refused (accepted: %s)" % [bad.size(), accepted])
	check(NetEvent.valid(_contents_with([1, "smg", 1, 0, 0, false, ["suppressor", "scope", "ext_mag"]])),
		"three ids are a valid stack entry")
	# OWN's busy bits: an attachment swap in progress
	var p := (preload("res://scenes/player.tscn").instantiate() as Player)
	p.attaching = true
	check(NetLoot.BUSY_ATTACH == 4 and NetLoot.busy_of(p) == NetLoot.BUSY_ATTACH and NetLoot.BUSY_MAX == 7,
		"BUSY_ATTACH is 4, set while Player.attaching")
	p.free()
	var bag := Inventory.new(10, 6)
	bag.auto_place(smg)
	var own := NetLoot.own(5, true, 0, bag, Inventory.secure_pouch(2, 2), ArmorSet.new(), null, NetLoot.BUSY_ATTACH)
	var mo := NetLoot.mirror_own(own)
	check(NetEvent.valid(own) and int(mo.get("busy", -1)) == NetLoot.BUSY_ATTACH
		and _key(_mirror(mo.get("bag"), smg.uid)) == "suppressor,scope",
		"an own state carries BUSY_ATTACH and the bag's mounted attachments")
	# the ATTACH raid intent on the wire: RaidIntents.FIELDS alone rebuilds it
	var att := {"action": RaidIntents.ATTACH, "gun": 12, "item": 34, "slot": Attachments.OPTIC}
	var d: Variant = NetIntent.decode_raid(NetIntent.encode_raid(att))
	check(d is Dictionary and d == att and typeof(d.slot) == TYPE_STRING_NAME and typeof(d.gun) == TYPE_INT,
		"an ATTACH survives the raid intent packet, its slot a StringName")
	check(NetIntent.decode_raid(_raw('{"action":"attach","gun":12,"item":0,"slot":3}')) == null
		and NetIntent.decode_raid(_raw('{"action":"attach","gun":12,"item":0,"slot":"mag","count":1}')) == null
		and NetIntent.decode_raid(_raw('{"action":"attach","gun":12,"slot":"mag"}')) == null,
		"an ATTACH with a slot that is not a String, an extra field or a missing field decodes to nothing")
	# selling a gun with attachments mounted (#687): the server-side intent sells it with its attachments
	var prof := Profile.new()
	prof.read_only = true
	var gun := _gun(&"rifle", [&"scope"])
	prof.stash.auto_place(gun)
	var credits := prof.credits
	var price := Profile.sell_price(gun)
	check(price == Profile.sell_price(ItemStack.new(ItemRegistry.get_def(&"rifle"))) + 100, "the combined price counts the scope at 40%")
	check(NetIntent.apply(prof, {"t": "sell", "inv": "stash", "cell": gun.pos}) and gun.owner_inventory == null
		and prof.credits == credits + price, "a sell intent for a fitted gun sells it with its attachments, priced server-side")


## A fresh stack of gun `id` with `atts` (attachment ids) mounted.
func _gun(id: StringName, atts: Array) -> ItemStack:
	var s := ItemStack.new(ItemRegistry.get_def(id))
	for a: StringName in atts:
		var def := ItemRegistry.get_def(a)
		s.attachments[def.attach_slot] = def
	return s


func _contents_with(e: Array) -> Array:
	return [NetEvent.CONTENTS, 6, 99, true, [10, 6, [e]]]


static func _raw(text: String) -> PackedByteArray:
	var b := PackedByteArray([NetIntent.RAID_MAGIC])
	b.append_array(text.to_utf8_buffer())
	return b


# --- network ------------------------------------------------------------------------------------------------------------

func _start() -> bool:
	var started: bool = await H.start(SEED, false)
	S = H.S
	A = H.A
	B = H.B
	if not started:
		return false
	a_id = H.a_id
	b_id = H.b_id
	if not await H.wait(func() -> bool: return A.client.own_tick >= 0 and B.client.own_tick >= 0, "both own-state mirrors"):
		return false
	if not await H.settle():
		return false
	for id in Attachments.ids():
		var n := 0
		for n_c in S.get_tree().get_nodes_in_group(LootContainer.GROUP):
			var c := n_c as LootContainer
			if c != null and S.is_ancestor_of(c):
				for s in c.inventory.items():
					if s.def.id == id:
						n += s.count
		_level_loose[id] = n
	return true


func check_arming() -> bool:
	print("-- arming")
	var av := H.avatar(a_id)
	var smg := _stack(av.inventory, &"smg")
	A.client.input_override.slot = 1 # pistol, smg: the SMG
	await H.wait(func() -> bool: return (av.gun != null and av.gun.id == &"smg" and not av.switching
		and A.client.local.gun != null and A.client.local.gun.id == &"smg"), "A's SMG in hand on both sides")
	return check(av.gun != null and av.gun.id == &"smg" and smg != null and smg.attachments.is_empty()
		and _stack(av.inventory, &"ammo") != null and _stack(av.inventory, &"scope") != null
		and _stack(av.inventory, &"suppressor") != null and _stack(av.inventory, &"ext_mag") != null
		and _mirror(A.client.bag, smg.uid) != null and not A.client.local.switching,
		"fixture: A holds its bare SMG (server and predicted avatar) and carries ammo, a scope, a suppressor and an extended mag")


## AC8: a client's ATTACH is applied on the server, timed there; the client's mirror follows OWN, after the swap.
func scenario_swap() -> void:
	print("-- AC8 a swap is a server intent")
	var av := H.avatar(a_id)
	var pa := _peer(a_id)
	var smg := _stack(av.inventory, &"smg")
	var scope := _stack(av.inventory, &"scope")
	await _bag(A, a_id, true)
	var applied0 := pa.raid_applied
	A.send_raid_intent({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": scope.uid, "slot": Attachments.OPTIC})
	if not await H.wait(func() -> bool: return av.attaching, "the server to start A's swap"):
		return
	var t_start: int = S.server.tick
	check(pa.raid_applied == applied0 + 1 and smg.attachments.is_empty() and av.inventory.with_uid(scope.uid).size() == 1,
		"AC8: A's ATTACH reached the server and started a timed swap there; nothing has moved yet")
	var t_apply := -1
	var t_mirror := -1
	var own_at := -1
	var early := false
	var busy_seen := false
	var bare_while_busy := true
	var until := Time.get_ticks_msec() + 10000
	while (t_apply < 0 or t_mirror < 0) and Time.get_ticks_msec() < until:
		await physics_frame
		var mg := _mirror(A.client.bag, smg.uid)
		var mounted := mg != null and mg.attachments.has(Attachments.OPTIC)
		if A.client.local.attaching:
			busy_seen = true
			bare_while_busy = bare_while_busy and not mounted and A.client.bag.with_uid(scope.uid).size() == 1
		if mounted and t_apply < 0 and not smg.attachments.has(Attachments.OPTIC):
			early = true
		if t_apply < 0 and smg.attachments.has(Attachments.OPTIC):
			t_apply = S.server.tick
		if t_mirror < 0 and mounted:
			t_mirror = S.server.tick
			own_at = A.client.own_tick
	var ticks := t_apply - t_start
	var want := int(Player.ATTACH_TIME * TPS)
	check(t_apply >= 0 and ticks >= want - 2 and ticks <= want + 3,
		"AC8: the server applied the scope %d ticks after the swap started (ATTACH_TIME is %d ticks)" % [ticks, want])
	check(busy_seen and bare_while_busy, "AC8: A's client got BUSY_ATTACH from OWN, and while it was set its mirror showed the SMG bare and the scope in the bag")
	check(t_mirror >= 0 and not early and t_mirror >= t_apply and own_at >= t_apply,
		"AC8: A's own-bag mirror showed the scope only after the server applied it, from an OWN built then (applied %d, mirrored %d, OWN tick %d)"
		% [t_apply, t_mirror, own_at])
	check(_key(smg) == "scope" and av.inventory.with_uid(scope.uid).is_empty() and A.client.bag.with_uid(scope.uid).is_empty(),
		"the scope is on the server's SMG and gone from the server bag and A's mirror")
	await H.wait(func() -> bool: return not A.client.local.attaching, "BUSY_ATTACH to clear on A's client")
	check(not av.attaching and not A.client.local.attaching and av.look_ahead_cap() == 160.0
		and A.client.local.look_ahead_cap() == 160.0,
		"after the swap: neither side busy; the server avatar and A's predicted avatar both lead 160 px (the scope)")


## O8 / N13: the server grows a viewer's sight rect for the scope on the gun in its hand, on the server's own copy.
func check_scoped_sight() -> void:
	print("-- N13 scoped sight")
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	var eye_a := av_a.global_position + av_a.shoulder_local()
	var eye_b := av_b.global_position + av_b.shoulder_local()
	check(NetServer.sight_rect(av_a) == Rect2(eye_a - Vector2(512, 372), Vector2(1024, 744)),
		"N13: A's scoped SMG grows its server sight rect to 640x360 + (32 + 160) px on each side (%s)" % NetServer.sight_rect(av_a))
	check(NetServer.sight_rect(av_b) == Rect2(eye_b - Vector2(432, 292), Vector2(864, 584)),
		"N13: B's pistol (no scope) keeps the 640x360 + (32 + 80) px rect (%s)" % NetServer.sight_rect(av_b))


## AC8 / DoD4: fire held through a whole swap fires nothing, on the server or as a prediction on A's client.
func scenario_fire_held_through_swap() -> void:
	print("-- AC8 no shot during a swap, server or predicted")
	var av := H.avatar(a_id)
	var smg := _stack(av.inventory, &"smg")
	var sup := _stack(av.inventory, &"suppressor")
	var ext := _stack(av.inventory, &"ext_mag")
	await _bag(A, a_id, true)
	var b_open0: int = S.server.bullets
	A.client.input_override.buttons = NetInput.FIRE_HELD
	await H.ticks(10)
	check(S.server.bullets == b_open0 and av.ammo > 0, "fixture: fire held with the bag open fires nothing (the bag is open)")
	A.send_raid_intent({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": sup.uid, "slot": Attachments.MUZZLE})
	if not await H.wait(func() -> bool: return av.attaching, "the server to start the suppressor swap"):
		A.client.input_override.buttons = 0
		return
	await _forge({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": ext.uid, "slot": Attachments.MAG},
		RaidIntents.STATE, "a second ATTACH while a swap runs (a busy actor)")
	A.send_raid_intent({"action": RaidIntents.BAG, "open": false})
	await H.wait(func() -> bool: return A.client.local.attaching and not A.client.bag_open and not av.looting,
		"A's bag closed and BUSY_ATTACH on A's client")
	var shots := [0]
	var count := func(_dir: Vector2) -> void: shots[0] += 1
	A.client.local.shot_fired.connect(count)
	var b0: int = S.server.bullets
	# Counted only over frames that end with the swap still running on that side: the tick a swap ends on the server,
	# the held trigger fires (the server's swap is over); a client learns it from the next OWN.
	var server_shots := 0
	var client_shots := 0
	var busy_ticks := 0
	while av.attaching and A.client.local.attaching and busy_ticks < 400:
		await physics_frame
		busy_ticks += 1
		if av.attaching:
			server_shots = S.server.bullets - b0
		if A.client.local.attaching:
			client_shots = shots[0]
	check(busy_ticks >= 60 and client_shots == 0 and server_shots == 0,
		"AC8: fire held for %d ticks of the swap, bag closed: the server fired %d and A's client predicted %d (none)"
		% [busy_ticks, server_shots, client_shots])
	await H.wait(func() -> bool: return not av.attaching and not A.client.local.attaching, "the swap to end on both sides")
	shots[0] = 0
	var b1: int = S.server.bullets
	await H.ticks(30)
	check(shots[0] > 0 and S.server.bullets > b1,
		"control: once the swap is over, the same held fire shoots on the server (%d) and is predicted on A's client (%d)"
		% [S.server.bullets - b1, shots[0]])
	A.client.local.shot_fired.disconnect(count)
	A.client.input_override.buttons = 0
	await H.ticks(10)
	check(_key(smg) == "suppressor,scope" and _key(_mirror(A.client.bag, smg.uid)) == "suppressor,scope",
		"the suppressor went on on the server, and A's mirror shows both")


## AC8: forged ATTACH intents (the S5.3 style: straight into the server's packet handler as A) change nothing.
func scenario_forged() -> void:
	print("-- AC8 forged ATTACH intents")
	var av := H.avatar(a_id)
	var smg := _stack(av.inventory, &"smg")
	var ext := _stack(av.inventory, &"ext_mag")
	var ammo := _stack(av.inventory, &"ammo")
	var b_pistol := _stack(H.avatar(b_id).inventory, &"pistol")
	await _bag(A, a_id, true)
	await _forge({"action": RaidIntents.ATTACH, "gun": b_pistol.uid, "item": ext.uid, "slot": Attachments.MAG},
		RaidIntents.NOT_OWNED, "an ATTACH naming B's pistol")
	await _forge({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": ext.uid, "slot": Attachments.OPTIC},
		RaidIntents.NOT_ATTACHABLE, "an extended mag into the optic slot")
	await _forge({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": ext.uid, "slot": &"barrel"},
		RaidIntents.NOT_ATTACHABLE, "a slot the gun does not have")
	await _forge({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": ammo.uid, "slot": Attachments.MAG},
		RaidIntents.NOT_ATTACHABLE, "ammo (not an attachment) into the mag slot")
	await _forge({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": 0, "slot": Attachments.MAG},
		RaidIntents.STATE, "a removal from the empty mag slot")
	await _bag(A, a_id, false)
	await _forge({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": ext.uid, "slot": Attachments.MAG},
		RaidIntents.STATE, "an ATTACH with the bag closed")


## AC8: a removal (ATTACH, item 0) is a server intent too: timed and applied there, mirrored to A after the OWN.
func scenario_removal() -> void:
	print("-- AC8 a removal is a server intent")
	var av := H.avatar(a_id)
	var pa := _peer(a_id)
	var smg := _stack(av.inventory, &"smg")
	await _bag(A, a_id, true)
	var applied0 := pa.raid_applied
	A.send_raid_intent({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": 0, "slot": Attachments.OPTIC})
	if not await H.wait(func() -> bool: return av.attaching, "the server to start A's removal"):
		return
	var t_start: int = S.server.tick
	check(pa.raid_applied == applied0 + 1 and _key(smg) == "suppressor,scope" and _stack(av.inventory, &"scope") == null,
		"AC8: A's removal ATTACH (item 0) reached the server and started a timed swap; the scope is still on the SMG")
	var on_server := func() -> bool: return not smg.attachments.has(Attachments.OPTIC)
	var on_mirror := func(mg: ItemStack) -> bool:
		return mg != null and not mg.attachments.has(Attachments.OPTIC) and _stack(A.client.bag, &"scope") != null
	var r := await _watch_swap(smg.uid, on_server, on_mirror)
	var want := int(Player.ATTACH_TIME * TPS)
	var ticks: int = r.t_apply - t_start
	check(r.t_apply >= 0 and ticks >= want - 2 and ticks <= want + 3,
		"AC8: the server took the scope off %d ticks after the removal started (ATTACH_TIME is %d ticks)" % [ticks, want])
	check(r.t_mirror >= 0 and not r.early and r.t_mirror >= r.t_apply and r.own_at >= r.t_apply,
		"AC8: A's own-bag mirror showed the scope off only after the server applied it, from an OWN built then (applied %d, mirrored %d, OWN tick %d)"
		% [r.t_apply, r.t_mirror, r.own_at])
	check(_key(smg) == "suppressor" and _stack(av.inventory, &"scope") != null and _loose(&"scope") == 1,
		"the scope is loose in A's server bag, once, and the suppressor stays on")


## AC8: a mount from the actor's own pouch: the attachment leaves the server pouch (and A's mirror of it) at the swap's end.
func scenario_pouch_mount() -> void:
	print("-- AC8 a mount from A's own pouch")
	var av := H.avatar(a_id)
	var pa := _peer(a_id)
	var smg := _stack(av.inventory, &"smg")
	var scope := _stack(av.inventory, &"scope")
	await _bag(A, a_id, true) # a started swap closes the bag (#444)
	A.send_raid_intent({"action": RaidIntents.BAG_MOVE, "item": scope.uid, "from": RaidIntents.GRID_BAG})
	if not await H.wait(func() -> bool: return (pa.pouch.with_uid(scope.uid).size() == 1 and A.client.pouch != null
			and A.client.pouch.with_uid(scope.uid).size() == 1), "the scope in A's pouch (server and mirror)"):
		return
	await _bag(A, a_id, true) # a started swap closes the bag (#444)
	A.send_raid_intent({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": scope.uid, "slot": Attachments.OPTIC})
	if not await H.wait(func() -> bool: return av.attaching, "the server to start the mount from the pouch"):
		return
	check(pa.pouch.with_uid(scope.uid).size() == 1 and _key(smg) == "suppressor",
		"AC8: the mount from A's own pouch started on the server; the scope is still in the pouch")
	var on_server := func() -> bool: return smg.attachments.has(Attachments.OPTIC)
	var on_mirror := func(mg: ItemStack) -> bool:
		return mg != null and mg.attachments.has(Attachments.OPTIC) and A.client.pouch.with_uid(scope.uid).is_empty()
	var r := await _watch_swap(smg.uid, on_server, on_mirror)
	check(r.t_apply >= 0 and r.t_mirror >= r.t_apply and not r.early and r.own_at >= r.t_apply,
		"AC8: the server mounted the pouch's scope, and A's mirrors (bag and pouch) followed only after (applied %d, mirrored %d)"
		% [r.t_apply, r.t_mirror])
	check(_key(smg) == "suppressor,scope" and pa.pouch.with_uid(scope.uid).is_empty() and _loose(&"scope") == 0,
		"the scope is on the SMG, gone from A's server pouch, and loose nowhere")


## AC8: an extended mag removed from a known, full count of 45: the 15 spare rounds come back through the server's bag.
func scenario_ext_mag_spare_rounds() -> void:
	print("-- AC8 an extended mag's spare rounds come back through the server's bag")
	var av := H.avatar(a_id)
	var smg := _stack(av.inventory, &"smg")
	var ext := _stack(av.inventory, &"ext_mag")
	await _bag(A, a_id, true) # a started swap closes the bag (#444)
	A.send_raid_intent({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": ext.uid, "slot": Attachments.MAG})
	if not await H.wait(func() -> bool: return av.attaching, "the server to start the extended mag mount"):
		return
	if not await H.wait(func() -> bool: return not av.attaching and _key(smg) == "suppressor,scope,ext_mag",
			"the extended mag on the server's SMG"):
		return
	av.ammo = 45 # server fixture: the SMG in hand holds a full extended magazine, its count known
	check(av.gun.id == &"smg" and av.gun.magazine_size == 45 and smg.mag == 45,
		"fixture: A's server SMG holds 45 of 45 with the extended mag (a known count, %d)" % smg.mag)
	var ammo0 := av.inventory.count_of(&"ammo")
	await H.wait(func() -> bool: return A.client.bag.count_of(&"ammo") == ammo0, "A's mirror of its ammo")
	await _bag(A, a_id, true) # a started swap closes the bag (#444)
	A.send_raid_intent({"action": RaidIntents.ATTACH, "gun": smg.uid, "item": 0, "slot": Attachments.MAG})
	if not await H.wait(func() -> bool: return av.attaching, "the server to start the extended mag removal"):
		return
	check(av.inventory.count_of(&"ammo") == ammo0 and av.ammo == 45, "while the removal runs no round has moved")
	if not await H.wait(func() -> bool: return not av.attaching, "the removal to end on the server"):
		return
	check(_key(smg) == "suppressor,scope" and _stack(av.inventory, &"ext_mag") != null
		and av.inventory.count_of(&"ammo") == ammo0 + 15 and av.ammo == 30 and av.gun.magazine_size == 30,
		"AC8: the server took the extended mag off into A's bag with the 15 spare rounds (%d -> %d ammo), the SMG at 30 of 30 (%d)"
		% [ammo0, av.inventory.count_of(&"ammo"), av.ammo])
	var mirrored := await H.wait(func() -> bool: return (A.client.bag.count_of(&"ammo") == ammo0 + 15
		and _stack(A.client.bag, &"ext_mag") != null and _key(_mirror(A.client.bag, smg.uid)) == "suppressor,scope"),
		"A's own-bag mirror of the spare rounds")
	check(mirrored, "A's own-bag mirror shows the 15 spare rounds and the extended mag loose, from the server's bag")
	await _bag(A, a_id, false)


## Steps physics frames until the server's swap on gun `uid` is applied (`server_done`) and A's own-bag mirror shows it
## (`mirror_done`, given the mirrored gun): {t_apply, t_mirror (server ticks), own_at (A's OWN tick then), early (the
## mirror showed it before the server applied it)}.
func _watch_swap(uid: int, server_done: Callable, mirror_done: Callable) -> Dictionary:
	var r := {"t_apply": -1, "t_mirror": -1, "own_at": -1, "early": false}
	var until := Time.get_ticks_msec() + 10000
	while (r.t_apply < 0 or r.t_mirror < 0) and Time.get_ticks_msec() < until:
		await physics_frame
		var shown: bool = mirror_done.call(_mirror(A.client.bag, uid))
		if shown and r.t_apply < 0 and not server_done.call():
			r.early = true
		if r.t_apply < 0 and server_done.call():
			r.t_apply = S.server.tick
		if r.t_mirror < 0 and shown:
			r.t_mirror = S.server.tick
			r.own_at = A.client.own_tick
	return r


## AC3 over the network: the body's CONTENTS and the looter's own-bag mirror carry the mounted attachments.
func scenario_body() -> void:
	print("-- AC3 a body's contents and the looter's bag carry the attachments")
	var pa := _peer(a_id)
	var av_a := H.avatar(a_id)
	var smg := _stack(av_a.inventory, &"smg")
	var uid := smg.uid
	av_a.take_damage(1.0e6, Vector2.LEFT, av_a.global_position, null)
	if not await H.wait(func() -> bool: return pa.kia and pa.body != null, "A's death on the server"):
		return
	var body := pa.body
	var on_body := _mirror(body.inventory, uid)
	check(on_body == smg and _key(on_body) == "suppressor,scope", "A's body holds its SMG with the suppressor and scope on it")
	var applied0 := pa.raid_applied
	var queued := S.server.receive_raid_intent(a_id,
		NetIntent.encode_raid({"action": RaidIntents.ATTACH, "gun": uid, "item": 0, "slot": Attachments.OPTIC}))
	await H.ticks(3)
	check(not queued and pa.raid_queue.is_empty() and pa.raid_applied == applied0 and _key(smg) == "suppressor,scope"
		and _loose(&"scope") == 0, "AC8: a dead actor's ATTACH (remove the scope) is ignored, never queued, and changes nothing")
	await _place(b_id, body.global_position + Vector2(6, 0))
	B.send_raid_intent({"action": RaidIntents.OPEN, "container": body.uid})
	if not await H.wait(func() -> bool: return B.client.contents_id == body.uid, "B's view of A's body"):
		return
	check(_key(_mirror(B.client.contents, uid)) == "suppressor,scope",
		"AC3: the body's CONTENTS to B carry the SMG's suppressor and scope")
	B.send_raid_intent({"action": RaidIntents.TRANSFER, "item": uid, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return _mirror(B.client.bag, uid) != null, "the SMG in B's own-bag mirror")
	var av_b := H.avatar(b_id)
	check(_key(_mirror(av_b.inventory, uid)) == "suppressor,scope" and _key(_mirror(B.client.bag, uid)) == "suppressor,scope"
		and body.inventory.with_uid(uid).is_empty(),
		"AC3: B took the SMG with its attachments: on B's server bag and in B's own-bag mirror, gone from the body")
	check(_loose(&"scope") == 0 and _loose(&"suppressor") == 0 and _loose(&"ext_mag") == 1 and _mounted_count() == 2,
		"no attachment is duplicated: the scope and suppressor only on the one SMG, the unused extended mag loose once")
	check(NetServer.sight_rect(av_b).size == Vector2(864, 584) and av_b.gun.id == &"pistol",
		"N13: a scope in B's bag (not on the gun in hand) grows nothing")
	B.send_raid_intent({"action": RaidIntents.CLOSE})
	await H.wait(func() -> bool: return B.client.contents_id == 0, "B's view of the body closed")


# --- helpers -----------------------------------------------------------------------------------------------------------------

func _peer(id: int) -> NetServer.Peer:
	return S.server.peers[id]


func _rejected(id: int, why: StringName) -> int:
	return int(_peer(id).raid_rejected.get(why, 0))


## Open or close `r`'s bag through the intent, and wait for the server and the client to say so.
func _bag(r: NetRaid, id: int, open: bool) -> void:
	r.send_raid_intent({"action": RaidIntents.BAG, "open": open})
	await H.wait(func() -> bool: return _peer(id).looting.bag_open == open and r.client.bag_open == open,
		"the bag %s" % ("open" if open else "closed"))


## Send `intent` to the server's packet handler as A and expect it rejected for `why`, counted, with nothing changed.
func _forge(intent: Dictionary, why: StringName, what: String) -> void:
	var pa := _peer(a_id)
	var av := H.avatar(a_id)
	var n0 := _rejected(a_id, why)
	var applied0 := pa.raid_applied
	var busy0 := av.attaching
	var before := _world()
	S._on_peer_packet(a_id, NetIntent.encode_raid(intent))
	await H.ticks(2)
	check(_rejected(a_id, why) == n0 + 1 and pa.raid_applied == applied0 and av.attaching == busy0 and _world() == before,
		"AC8 forged: %s is rejected (%s), counted, and changes nothing" % [what, why])


## Every server stack of A's and B's bags and pouches: uid, item, place and what is mounted, sorted.
func _world() -> String:
	var rows: PackedStringArray = []
	for id: int in [a_id, b_id]:
		for inv: Inventory in [H.avatar(id).inventory, _peer(id).pouch]:
			for s in inv.items():
				rows.append("%d:%s:%s:%s" % [s.uid, s.def.id, s.pos, _key(s)])
	rows.sort()
	return ";".join(rows)


## Loose units of item `id` in every server inventory (avatars' bags and pouches, every container), less the ones the
## level's loot rolled into its containers (_level_loose, counted at the start).
func _loose(id: StringName) -> int:
	var n: int = -_level_loose.get(id, 0)
	for inv: Inventory in _server_inventories():
		for s in inv.items():
			if s.def.id == id:
				n += s.count
	return n


## Attachments mounted on a gun anywhere on the server.
func _mounted_count() -> int:
	var n := 0
	for inv: Inventory in _server_inventories():
		for s in inv.items():
			n += s.attachments.size()
	return n


func _server_inventories() -> Array:
	var out := []
	for p: NetServer.Peer in S.server.peers.values():
		if is_instance_valid(p.avatar) and p.avatar.inventory != null:
			out.append(p.avatar.inventory)
		if p.pouch != null:
			out.append(p.pouch)
	for n in S.get_tree().get_nodes_in_group(LootContainer.GROUP):
		var c := n as LootContainer
		if c != null and S.is_ancestor_of(c):
			out.append(c.inventory)
	return out


## Put `id`'s server avatar at `at` (feet), at rest, and let the clients see it.
func _place(id: int, at: Vector2) -> void:
	var av := H.avatar(id)
	av.global_position = at
	av.velocity = Vector2.ZERO
	await H.ticks(12)


## The first stack of item `id` in `inv`, or null.
func _stack(inv: Inventory, id: StringName) -> ItemStack:
	for s in inv.items():
		if s.def.id == id:
			return s
	return null


## The stack with `uid` in `inv`, or null.
func _mirror(inv: Inventory, uid: int) -> ItemStack:
	if inv == null:
		return null
	var found := inv.with_uid(uid)
	return found[0] if not found.is_empty() else null


func _key(s: ItemStack) -> String:
	return Attachments.key(s) if s != null else "<none>"
