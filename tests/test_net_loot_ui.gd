extends SceneTree
## The client loot UI, quick-use intents, grenades and door feedback (#267 D3, #36 S5; design.md "Networking": "Client
## loot UI", "Quick-use intents", "Server grenades", "Door feedback"). Run: godot --headless --path . -s tests/test_net_loot_ui.gd
## In process on tests/net_harness.gd (server S, clients A, B and a third client C over real ENet on 127.0.0.1), seed
## 4242, the server's N7a outbox on, no mobs. A logs in with a loadout fixture (a medkit and two frag grenades); B and C
## carry the N15 kit. A's client builds the real loot UI (NetRaid.build_loot_ui, as a client with a display does); the
## test drives its LootPanel with mouse events and its Looting with the E key's own calls, and records every intent the
## session sends. The test moves server avatars (and once the server's grenade) directly: the server is the authority.
##   units: the MED and THROW intent shapes, the protocol-10 event shapes (grenade spawn and entry, EXPLOSION, BLAST,
##     REFUSED; malformed ones refused), protocol 10
##   S5.1 through the UI: E opens the crate only when the server says so; A's panel shows the crate's contents from
##     CONTENTS; a shift-click sends the TRANSFER intent; A's mirrors and panel stay unchanged until the server applied it,
##     then A's bag view shows the item and the crate view does not; a click holds a stack (the hand mirror) and a click
##     on the bag places it; the bag opens and closes on the server's word; the session never applied an intent itself
##   meds: a quick-use MED heals on the server over the medkit's use time; a hit cancels B's bandage, and so does a jump
##     in B's own input frame (the server's frame); the item is kept
##   forged: a med from B's bag, a non-med, a med while reloading or at full HP, a throw with no grenade (a non-throwable,
##     no stack) and a mistyped speed are rejected, counted by reason, and change nothing
##   grenades: A, out of B's and C's sight, throws (a THROW intent); A's client gets the spawn; the grenade, moved beside
##     B and C, enters their sight as an entry with no thrower id, explodes as an EXPLOSION to them (not to A, out of
##     sight of it), damages B and C on the server, and B's client gets DAMAGE with the amount and direction only; the
##     leak checker finds nothing of A in B's or C's outbox or received record
##   doors: E at the locked vault door sends the DOOR intent; the REFUSED reply reaches A only (A's vault door shows its
##     message, B's does not, though B stands beside it); A closes a normal door and both clients, in sight of it, play
##     its closing sound
##   #409: a vest picked up from A's pouch and dropped on the chest slot sends WEAR_HELD; the server starts the timed
##     swap from the pouch and the vest ends up worn (scenario_wear_held_pouch)
## The #267 review fixes (R1): F8, a drag across a new OWN mirror still sends every cell it covered (the panel names its
## grids at send time); F2, a mob killed by A's grenade credits A's run; F4, the forged speed is a string (raid intents
## are JSON on the wire, where 200 and 200.0 are one number).

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 240.0
## A crate counts as far from another when its x is this far off: past the N13 sight rect's half width (320 + 112).
const FAR_X := 520.0
## Px of open floor beside a door (test_net_doors' rule) and where A and B stand on that side.
const SIDE := 64.0
const A_OFF := 20.0
const B_OFF := 40.0

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var C: NetRaid
var a_id := 0
var b_id := 0
var c_id := 0
var near: LootContainer
var far: LootContainer
## Every intent A's loot session sent, as it sent it.
var sent: Array = []


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	test_units()
	H.loadouts["a"] = _fixture_a
	if await _start():
		if _pick_crates():
			await scenario_panel()
			await scenario_wear_held_pouch()
			await scenario_meds()
			await scenario_forged()
			await scenario_grenade()
			await scenario_grenade_kill()
		await scenario_doors()
	H.cleanup()
	print("net loot ui tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


## A's profile fixture: a pistol (no spare ammo), a medkit and two frag grenades.
func _fixture_a(p: Profile) -> void:
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"pistol")))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"medkit")))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"frag"), 2))


# --- units ------------------------------------------------------------------------------------------------------------

func test_units() -> void:
	print("-- units")
	var lt := Looting.new() # no player: a well-formed intent stops at NO_ACTOR, a malformed one before
	var shapes := [
		[{"action": RaidIntents.MED, "item": 3}, RaidIntents.NO_ACTOR],
		[{"action": RaidIntents.THROW, "item": 3, "speed": 200.0}, RaidIntents.NO_ACTOR],
		[{"action": RaidIntents.MED}, RaidIntents.MALFORMED],
		[{"action": RaidIntents.MED, "item": 3, "count": 1}, RaidIntents.MALFORMED],
		[{"action": RaidIntents.THROW, "item": 3, "speed": 200}, RaidIntents.MALFORMED],
		[{"action": RaidIntents.THROW, "item": 3}, RaidIntents.MALFORMED],
		[{"action": RaidIntents.THROW, "item": 3, "speed": 200.0, "dir": Vector2.RIGHT}, RaidIntents.MALFORMED],
	]
	var ok := true
	for s: Array in shapes:
		var why := RaidIntents.validate(lt, s[0])
		if why != s[1]:
			ok = false
			print("  %s -> %s, want %s" % [s[0], why, s[1]])
	lt.free()
	check(ok, "MED is [item]; THROW is [item, speed: float]; a missing, extra or mistyped field is malformed")

	var v := Vector2(5, 6)
	var spawn := NetEvent.grenade_spawn(10, 4, 77, v, Vector2(200, -50), 600.0)
	check(spawn == [NetEvent.BULLET_SPAWN, 10, 4, 77, 0, v, Vector2(200, -50), NetEvent.NS_AVATAR, NetEvent.PROJ_GRENADE, 600.0]
		and NetEvent.valid(spawn) and NetEvent.projectile_kind(spawn) == NetEvent.PROJ_GRENADE
		and NetEvent.shooter_ns(spawn) == NetEvent.NS_AVATAR and NetEvent.gravity_of(spawn) == 600.0,
		"a grenade's spawn names its thrower (NS_AVATAR), seq 0, PROJ_GRENADE and its gravity")
	var enter := NetEvent.bullet_enter(11, 4, v, Vector2(200, 0), NetEvent.PROJ_GRENADE, 600.0)
	check(enter == [NetEvent.BULLET_ENTER, 11, 4, v, Vector2(200, 0), NetEvent.PROJ_GRENADE, 600.0] and NetEvent.valid(enter),
		"a grenade's entry carries no thrower: [kind, tick, id, position, velocity, PROJ_GRENADE, gravity]")
	check(NetEvent.explosion(12, 4, v) == [NetEvent.EXPLOSION, 12, 4, v] and NetEvent.valid(NetEvent.explosion(12, 4, v))
		and NetEvent.valid(NetEvent.sound(12, NetEvent.BLAST, v)) and NetEvent.valid(NetEvent.refused(12, NetEvent.REFUSED_LOCKED, 9)),
		"EXPLOSION [kind, tick, id, position], the positional BLAST cue and REFUSED [kind, tick, reason, door] are valid")
	var bad := [
		[NetEvent.BULLET_SPAWN, 1, 4, 77, 0, v, v, NetEvent.NS_AVATAR, NetEvent.PROJ_BULLET, 600.0],
		[NetEvent.BULLET_SPAWN, 1, 4, 77, 0, v, v, NetEvent.NS_AVATAR, NetEvent.PROJ_GRENADE],
		[NetEvent.BULLET_SPAWN, 1, 4, 77, 0, v, v, NetEvent.NS_AVATAR, NetEvent.PROJ_GRENADE, NAN],
		[NetEvent.BULLET_SPAWN, 1, 4, 77, 0, v, v, NetEvent.NS_MOB, NetEvent.PROJ_GRENADE, 600.0],
		[NetEvent.BULLET_ENTER, 1, 4, v, v, NetEvent.PROJ_GRENADE], [NetEvent.BULLET_ENTER, 1, 4, v, v, NetEvent.PROJ_GRENADE, -1.0],
		[NetEvent.EXPLOSION, 1, 4], [NetEvent.EXPLOSION, 1, 4, v, 77], [NetEvent.EXPLOSION, 1, 4.0, v], [NetEvent.EXPLOSION, 1, 4, 5],
		[NetEvent.SOUND, 1, NetEvent.BLAST], [NetEvent.REFUSED, 1, 9, 3], [NetEvent.REFUSED, 1, NetEvent.REFUSED_LOCKED, 0],
		[NetEvent.REFUSED, 1, NetEvent.REFUSED_LOCKED], [NetEvent.REFUSED, 1, NetEvent.REFUSED_LOCKED, 3, 77],
	]
	var all_bad := true
	for e: Variant in bad:
		if NetEvent.valid(e):
			all_bad = false
			print("  accepted a malformed event: %s" % [e])
	check(all_bad, "%d malformed protocol-10 events are all refused" % bad.size())
	check(NetRaid.PROTOCOL_VERSION >= 10, "protocol 10 or later (grenades, EXPLOSION, BLAST, REFUSED, MED and THROW; %d)" % NetRaid.PROTOCOL_VERSION)


# --- start -------------------------------------------------------------------------------------------------------------

func _start() -> bool:
	var started: bool = await H.start(SEED, true)
	S = H.S
	A = H.A
	B = H.B
	if not started:
		return false
	a_id = H.a_id
	b_id = H.b_id
	C = H.branch("C")
	check(C.start_client("127.0.0.1", H.port) == OK, "client C starts")
	if not await H.wait(func() -> bool: return C.client != null, "C to join"):
		return false
	c_id = C.my_id
	A.build_loot_ui()
	check(A.loot_panel != null and A.looting != null and A.looting.is_networked() and B.loot_panel == null and S.loot_panel == null,
		"a test builds A's loot UI (a networked Looting session and the real LootPanel); B, headless, and the server have none")
	A.looting.net_send = func(i: Dictionary) -> void:
		sent.append(i.duplicate(true))
		A.send_raid_intent(i)
	return await H.wait(func() -> bool:
		return A.client.own_tick >= 0 and B.client.own_tick >= 0 and C.client.own_tick >= 0 and A.looting.bag() == A.client.bag,
		"every own-state mirror, and A's session holding A's")


## The crate nearest the spawn holding at least two stacks, and one whose x is FAR_X off it.
func _pick_crates() -> bool:
	var spawn := S.level.player_spawn
	var crates: Array[LootContainer] = []
	for c in S.level.get_children():
		if c is LootContainer and (c as LootContainer).kind == LootContainer.Kind.CRATE:
			crates.append(c)
	crates.sort_custom(func(p: LootContainer, q: LootContainer) -> bool:
		return p.global_position.distance_to(spawn) < q.global_position.distance_to(spawn))
	for c in crates:
		if c.inventory.items().size() >= 2:
			near = c
			break
	for c in crates:
		if near != null and absf(c.global_position.x - near.global_position.x) > FAR_X:
			far = c
			break
	check(near != null and far != null, "fixture: a crate with loot near the spawn and one far from it")
	return near != null and far != null


# --- S5.1 through the UI ------------------------------------------------------------------------------------------------

func scenario_panel() -> void:
	print("-- S5.1 through A's loot panel")
	var panel := A.loot_panel
	await _place(a_id, near.global_position)
	await H.wait(func() -> bool: return A.client.container_views.has(near.uid), "the crate's view on A's client")
	var view: LootContainer = A.client.container_views.get(near.uid)
	check(view != null and view.uid == near.uid and view.global_position == near.global_position and view.is_inside_tree()
		and not view.is_in_group(LootContainer.GROUP) and view.get_world_2d() == A.level.get_world_2d(),
		"A's client draws the crate as a view node: the server's uid, its place, in A's world, never a real container")
	check(not panel.visible and A.looting.current == null, "control: A's panel is closed")
	sent.clear()
	A.looting.interact() # the E key
	check(sent == [{"action": RaidIntents.OPEN, "container": near.uid}],
		"E on A's client sends the OPEN intent naming the crate's server uid (%s)" % [sent])
	check(not panel.visible and A.looting.current == null and A.client.contents_id == 0, "nothing opens before the server says so")
	await H.wait(func() -> bool: return panel.visible and is_same(A.looting.current, view), "A's panel to open on the server's word")
	var g: Array = panel.grids()
	check(g[0] == A.client.contents and g[1] == A.client.bag and _uids(g[0]) == _uids(near.inventory) and view.inventory == A.client.contents,
		"S5.1: A's panel shows the crate's contents from CONTENTS (the server's uids) beside A's own bag mirror")

	# A shift-click on a crate stack: the TRANSFER intent, and nothing changes until the server applied it.
	var s := _pick(near, [H.avatar(a_id).inventory])
	var u := s.uid
	var ms: ItemStack = A.client.contents.with_uid(u)[0]
	var bag_before := _uids(A.client.bag)
	var crate_before := _uids(A.client.contents)
	var bag_obj := A.client.bag
	var applied0 := _peer(a_id).raid_applied
	sent.clear()
	_click(panel, 0, ms.pos, MOUSE_BUTTON_LEFT, true)
	check(sent == [{"action": RaidIntents.TRANSFER, "item": u, "from": RaidIntents.GRID_CONTAINER}],
		"S5.1: a shift-click on the %s in A's panel sends the TRANSFER intent (%s)" % [s.def.id, sent])
	var frames := 0
	var clean := true
	while _peer(a_id).raid_applied == applied0 and frames < 600:
		clean = clean and is_same(A.client.bag, bag_obj) and _uids(A.client.bag) == bag_before \
			and _uids(A.client.contents) == crate_before and _uids(panel.grids()[0]) == crate_before \
			and _uids(panel.grids()[1]) == bag_before
		frames += 1
		await physics_frame
	check(clean and frames > 0 and frames < 600,
		"the panel applied nothing itself: A's mirrors and panel were unchanged for the %d frames until the server applied it" % frames)
	check(H.avatar(a_id).inventory.with_uid(u).size() == 1 and near.inventory.with_uid(u).is_empty(),
		"S5.1: the server applied it: the %s is in A's server bag and gone from the crate" % s.def.id)
	await H.wait(func() -> bool:
		return panel.grids()[1].with_uid(u).size() == 1 and panel.grids()[0].with_uid(u).is_empty(), "A's panel to show the take")
	check(panel.grids()[1].with_uid(u).size() == 1 and panel.grids()[0].with_uid(u).is_empty()
		and _uids(panel.grids()[1]) == _uids(H.avatar(a_id).inventory) and _uids(panel.grids()[0]) == _uids(near.inventory),
		"S5.1: after the server's reply A's bag view shows the item and the crate view no longer does")

	# A plain click holds a stack (the hand is the server's), a click on a free bag cell places it.
	if near.inventory.items().is_empty():
		check(false, "fixture: the crate still holds a stack to pick up")
		return
	var u2: int = (near.inventory.items()[0] as ItemStack).uid
	var ms2: ItemStack = A.client.contents.with_uid(u2)[0]
	sent.clear()
	_click(panel, 0, ms2.pos, MOUSE_BUTTON_LEFT)
	check(sent == [{"action": RaidIntents.CELL, "grid": RaidIntents.GRID_CONTAINER, "cell": ms2.pos, "right": false, "item": u2,
		"held": 0}], "a click on a crate stack sends a CELL intent with an empty hand (%s)" % [sent])
	check(panel.cursor.held == null, "the hand stays empty until the server says otherwise")
	await H.wait(func() -> bool: return panel.cursor.held != null and panel.cursor.held.uid == u2, "the hand mirror")
	check(_peer(a_id).looting.hold.held != null and _peer(a_id).looting.hold.held.uid == u2 and panel.grids()[0].with_uid(u2).is_empty(),
		"the server holds it on A's hand; A's panel draws it on the cursor and no longer in the crate")
	var cell := _free_cell(A.client.bag, panel.cursor.held)
	check(cell.x >= 0, "fixture: a free bag cell for the held stack")
	sent.clear()
	_click(panel, 1, cell, MOUSE_BUTTON_LEFT)
	check(sent.size() == 1 and sent[0].action == RaidIntents.CELL and sent[0].grid == RaidIntents.GRID_BAG and sent[0].held == u2,
		"a click on a free bag cell sends a CELL intent holding that stack (%s)" % [sent])
	await H.wait(func() -> bool: return panel.cursor.held == null and panel.grids()[1].with_uid(u2).size() == 1, "the placed stack")
	check(H.avatar(a_id).inventory.with_uid(u2).size() == 1 and _peer(a_id).looting.hold.held == null,
		"the server placed it in A's bag; A's panel shows it there and an empty hand")

	sent.clear()
	A.looting.close()
	check(sent == [{"action": RaidIntents.CLOSE}] and panel.visible, "closing sends CLOSE; the panel stays until the server says")
	await H.wait(func() -> bool: return not panel.visible and A.looting.current == null and A.client.contents_id == 0, "A's panel to close")
	sent.clear()
	A.looting.open_bag()
	check(sent == [{"action": RaidIntents.BAG, "open": true}] and not A.looting.bag_open, "Tab sends BAG open; nothing opens yet")
	await H.wait(func() -> bool: return panel.visible and A.looting.bag_open, "A's bag to open")
	check(panel.grids()[0] == A.client.bag and panel.grids()[1] == A.client.pouch and _peer(a_id).looting.bag_open,
		"the bag view shows the bag and pouch mirrors, open on the server")
	await _drag_across_mirror_update(panel, u2)
	# A click in the open bag is the fire button too: the client predicts no shot, as the server fires none.
	var local := A.client.local
	check(local.gun != null and local.ammo > 0 and not local.reloading and local.looting,
		"fixture: A's client holds a loaded pistol and its session is looting (the bag open)")
	var shots0 := A.client.cosmetic_log.size()
	var bullets0 := S.server.bullets
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	A.client.input_override.buttons = 0
	await H.ticks(6)
	check(A.client.cosmetic_log.size() == shots0 and S.server.bullets == bullets0,
		"a fire press while A's bag is open draws no predicted shot, and the server fires none")
	A.looting.close_bag()
	await H.wait(func() -> bool: return not panel.visible and not A.looting.bag_open, "A's bag to close")
	check(A.looting.intents_applied == 0 and A.looting.intents_rejected == 0 and _rejections(a_id) == 0,
		"A's client session applied no intent itself; the server applied every one and rejected none")


## #409: A holds armor picked up from its pouch and drops it on its slot: the server starts the timed swap, as for a
## bag piece. A stays armored afterwards (the vest is worn); only its pouch is put back as it was.
func scenario_wear_held_pouch() -> void:
	print("-- pouch armor dropped on its slot (#409)")
	var panel := A.loot_panel
	var av := H.avatar(a_id)
	if av.armor == null:
		av.armor = ArmorSet.new()
	var vest := ItemStack.new(ItemRegistry.get_def(&"vest"))
	var pouch := _peer(a_id).pouch
	var aside: Array[ItemStack] = pouch.items() # the 2x2 pouch needs room for the 2x2 vest: park what it holds
	for it in aside:
		pouch.remove(it)
	check(pouch.auto_place(vest), "fixture: a vest in A's server-side pouch")
	await H.wait(func() -> bool: return not A.client.pouch.with_uid(vest.uid).is_empty(), "the vest in A's pouch mirror")
	if not A.looting.bag_open:
		A.looting.open_bag()
		await H.wait(func() -> bool: return panel.visible and A.looting.bag_open, "A's bag to open")
	var ms: ItemStack = A.client.pouch.with_uid(vest.uid)[0]
	_click(panel, 1, ms.pos, MOUSE_BUTTON_LEFT)
	await H.wait(func() -> bool: return panel.cursor.held != null and panel.cursor.held.uid == vest.uid,
		"the hand mirror (a pouch vest)")
	sent.clear()
	check(not av.equipping and A.looting.wear_held(panel.cursor, &"chest") and sent.size() == 1
		and sent[0].action == RaidIntents.WEAR_HELD and sent[0].held == vest.uid and sent[0].slot == &"chest",
		"the drop on the chest slot sends WEAR_HELD naming the held vest (%s)" % [sent])
	await H.wait(func() -> bool: return av.equipping, "the server avatar to start equipping")
	check(av.equipping and _peer(a_id).looting.hold.held == null and vest.owner_inventory == pouch,
		"the server avatar is equipping the pouch vest, still in the pouch, and its hand is empty")
	await H.wait(func() -> bool: return panel.cursor.held == null, "A's hand empty")
	A.looting.close_bag()
	await H.wait(func() -> bool: return not A.looting.bag_open, "A's bag to close")
	await H.wait(func() -> bool: return not av.equipping, "the swap to finish")
	check(av.armor.piece(&"chest") == vest and pouch.with_uid(vest.uid).is_empty(),
		"the vest is worn on the server and left the pouch")
	for it in aside: # leave A's pouch as it was for the scenarios after this one
		check(pouch.auto_place(it), "A's parked pouch item is back (%s)" % it.def.id)


## F8: A holds a bag stack and drags it over two free bag cells; a new OWN mirror (a server-side change to A's pouch)
## replaces every grid object mid-drag. The release still sends both cells: the panel names its grids, not the objects.
func _drag_across_mirror_update(panel: LootPanel, uid: int) -> void:
	var st: Array = A.client.bag.with_uid(uid)
	check(not st.is_empty(), "fixture: the placed stack is in A's bag mirror")
	if st.is_empty():
		return
	sent.clear()
	_click(panel, 0, (st[0] as ItemStack).pos, MOUSE_BUTTON_LEFT)
	await H.wait(func() -> bool: return panel.cursor.held != null and panel.cursor.held.uid == uid, "the hand mirror (a bag stack)")
	var c1 := _free_cell(A.client.bag, panel.cursor.held)
	var c2 := c1 + (Vector2i(1, 0) if c1.x + 1 < A.client.bag.width else Vector2i(-1, 0))
	check(c1.x >= 0, "fixture: a free bag cell to drag over")
	if c1.x < 0:
		return
	var old_bag := A.client.bag
	_mouse(panel, 0, c1, true)
	_motion(panel, 0, c2)
	_peer(a_id).pouch.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage"))) # a server change: a new OWN
	await H.wait(func() -> bool: return not is_same(A.client.bag, old_bag), "a new own-state mirror mid-drag")
	sent.clear()
	_mouse(panel, 0, c2, false)
	check(sent == [{"action": RaidIntents.PAINT, "targets": [[RaidIntents.GRID_BAG, c1], [RaidIntents.GRID_BAG, c2]],
		"one_each": false, "held": uid}], "F8: a drag across a mirror update keeps both its cells (%s)" % [sent])
	await H.ticks(6)
	A.looting.release_hold()
	await H.wait(func() -> bool: return panel.cursor.held == null and _peer(a_id).looting.hold.held == null, "A's hand empty")


# --- meds ---------------------------------------------------------------------------------------------------------------

func scenario_meds() -> void:
	print("-- quick-use meds as intents")
	var av := H.avatar(a_id)
	av.hp = 40.0
	check(A.client.quick_intent(ItemDef.QUICK_HEAL) == {"action": RaidIntents.MED, "item": 0},
		"Heal on Auto names no stack (0): the server picks its best med")
	A.client.local.quick.select(ItemDef.QUICK_HEAL, &"medkit")
	var kit: ItemStack = QuickSlots.stack_of(A.client.bag, &"medkit")
	check(kit != null and A.client.quick_intent(ItemDef.QUICK_HEAL) == {"action": RaidIntents.MED, "item": kit.uid},
		"Heal with the medkit selected names its stack's uid")
	check(A.client.use_quick(ItemDef.QUICK_HEAL), "A's client sends the MED intent")
	await H.wait(func() -> bool: return av.med_using, "A's med to start on the server")
	var t0 := S.server.tick
	check(av.med_using and av.hp == 40.0, "the use is timed: it started, nothing healed yet")
	await H.wait(func() -> bool: return not av.med_using, "A's med to finish")
	var took := S.server.tick - t0
	var want := int(ItemRegistry.get_def(&"medkit").use_time * Engine.physics_ticks_per_second)
	check(av.hp == av.max_hp and av.inventory.count_of(&"medkit") == 0 and took >= want - 3,
		"the medkit heals on the server over its use time (%d ticks, use time %d): HP %.0f, the medkit used" % [took, want, av.hp])
	await H.wait(func() -> bool: return A.client.local.hp == av.max_hp and A.client.bag.count_of(&"medkit") == 0, "A's client")
	check(A.client.local.hp == av.max_hp and A.client.bag.count_of(&"medkit") == 0, "A's client shows the heal and the medkit gone")

	var bv := H.avatar(b_id)
	bv.hp = 50.0
	check(B.client.use_quick(ItemDef.QUICK_HEAL), "B's client sends its MED intent (Auto: the bandage)")
	await H.wait(func() -> bool: return bv.med_using, "B's med to start")
	bv.take_damage(5.0, Vector2.LEFT, bv.global_position, null)
	check(not bv.med_using and bv.inventory.count_of(&"bandage") == 1 and bv.hp == 45.0, "a hit cancels B's med; the bandage is kept")
	await H.ticks(int(ItemRegistry.get_def(&"bandage").use_time * Engine.physics_ticks_per_second) + 10)
	check(bv.hp == 45.0 and bv.inventory.count_of(&"bandage") == 1, "no heal after the use time: the cancelled use did nothing")
	check(B.client.use_quick(ItemDef.QUICK_HEAL), "B uses it again")
	await H.wait(func() -> bool: return bv.med_using, "B's med to start again")
	B.client.input_override.buttons = NetInput.JUMP_PRESSED | NetInput.JUMP_HELD
	await physics_frame
	B.client.input_override.buttons = 0
	await H.wait(func() -> bool: return not bv.med_using, "B's jump to reach the server")
	await H.ticks(10)
	check(bv.hp == 45.0 and bv.inventory.count_of(&"bandage") == 1,
		"a jump in B's own input frame cancels it on the server's tick, as offline: no heal, the bandage kept")


# --- forged -------------------------------------------------------------------------------------------------------------

func scenario_forged() -> void:
	print("-- forged quick-use intents")
	var av := H.avatar(a_id)
	av.hp = 50.0
	await _fresh_window()
	var bandage: int = QuickSlots.stack_of(H.avatar(b_id).inventory, &"bandage").uid
	var frag: int = QuickSlots.stack_of(av.inventory, &"frag").uid
	await _forge(a_id, {"action": RaidIntents.MED, "item": bandage}, RaidIntents.NOT_OWNED, "a MED naming a stack of B's bag")
	await _forge(a_id, {"action": RaidIntents.MED, "item": frag}, RaidIntents.NOT_USABLE, "a MED naming a grenade")
	av.reloading = true
	await _forge(a_id, {"action": RaidIntents.MED, "item": 0}, RaidIntents.STATE, "a MED while reloading")
	av.reloading = false
	await _forge(a_id, {"action": RaidIntents.THROW, "item": frag, "speed": "200"}, RaidIntents.MALFORMED,
		"a THROW with a string speed")
	av.hp = av.max_hp
	await _forge(a_id, {"action": RaidIntents.MED, "item": 0}, RaidIntents.STATE, "a MED at full HP")
	await _forge(b_id, {"action": RaidIntents.THROW, "item": bandage, "speed": 200.0}, RaidIntents.NOT_USABLE,
		"B (no grenade) throwing its bandage")
	await _forge(b_id, {"action": RaidIntents.THROW, "item": 0, "speed": 200.0}, RaidIntents.NOT_OWNED, "B throwing no stack")
	await _forge(b_id, {"action": RaidIntents.THROW, "item": frag, "speed": 200.0}, RaidIntents.NOT_OWNED, "B throwing A's grenade")


## Send `intent` to the server's packet handler for `id`: rejected for `why`, counted, nothing changed.
func _forge(id: int, intent: Dictionary, why: StringName, what: String) -> void:
	var p := _peer(id)
	var n0 := int(p.raid_rejected.get(why, 0))
	var applied0 := p.raid_applied
	var before := _state()
	S._on_peer_packet(id, NetIntent.encode_raid(intent))
	await physics_frame
	await H.ticks(2)
	check(int(p.raid_rejected.get(why, 0)) == n0 + 1 and p.raid_applied == applied0 and _state() == before,
		"forged: %s is rejected (%s), counted, and changes nothing" % [what, why])


## Every avatar's bag, HP and med use, and the grenades in the server's world.
func _state() -> String:
	var rows := []
	for p: NetServer.Peer in S.server.peers.values():
		var inv := []
		for s in p.avatar.inventory.items():
			inv.append([s.uid, s.def.id, s.count])
		inv.sort()
		rows.append([p.id, inv, p.avatar.hp, p.avatar.med_using])
	rows.append(_grenades().size())
	return var_to_str(rows)


# --- grenades -------------------------------------------------------------------------------------------------------------

func scenario_grenade() -> void:
	print("-- a grenade: a server projectile through N6")
	var av := H.avatar(a_id)
	var bv := H.avatar(b_id)
	var cv := H.avatar(c_id)
	bv.hp = bv.max_hp
	cv.hp = cv.max_hp
	await _place(a_id, near.global_position)
	cv.global_position = far.global_position + Vector2(-4, 0)
	cv.velocity = Vector2.ZERO
	await _place(b_id, far.global_position)
	check(not S.server.relevant(b_id, a_id) and not S.server.relevant(c_id, a_id) and S.server.relevant(c_id, b_id),
		"fixture: neither B nor C can see A; C sees B")
	var frags := av.inventory.count_of(&"frag")
	var t0 := S.server.tick
	check(A.client.use_quick(ItemDef.QUICK_THROW), "A's client sends its THROW intent (the selected frag)")
	await H.wait(func() -> bool: return not _grenades().is_empty(), "A's grenade on the server")
	var g: Grenade = _grenades()[0] if not _grenades().is_empty() else null
	if g == null:
		return
	check(av.inventory.count_of(&"frag") == frags - 1, "the throw used one frag from A's server bag")
	var ids := []
	for id: int in S.server._live:
		if S.server._live[id].node == g:
			ids.append(id)
	check(ids.size() == 1 and int(S.server._live[ids[0]].kind) == NetEvent.PROJ_GRENADE, "the grenade is a live server projectile")
	var gid: int = ids[0] if not ids.is_empty() else -1
	await H.wait(func() -> bool: return _events(A.client, NetEvent.BULLET_SPAWN, t0).any(func(e: Array) -> bool: return int(e[2]) == gid),
		"A's spawn event")
	var spawn: Array = _events(A.client, NetEvent.BULLET_SPAWN, t0).filter(func(e: Array) -> bool: return int(e[2]) == gid)
	check(spawn.size() == 1 and int(spawn[0][3]) == a_id and NetEvent.projectile_kind(spawn[0]) == NetEvent.PROJ_GRENADE,
		"A, who sees itself, gets the grenade's spawn naming A as thrower, PROJ_GRENADE")
	# The server's grenade goes beside B and C (a fixture move, as the tests move avatars): it enters their sight there.
	g.global_position = bv.global_position + Vector2(6, -10)
	g.velocity = Vector2.ZERO
	var boom := [false]
	g.detonated.connect(func(_at: Vector2) -> void: boom[0] = true)
	g = null # freed after its blast
	await H.wait(func() -> bool: return bool(boom[0]), "the grenade's fuse")
	await H.ticks(12)
	var t1 := S.server.tick
	check(bv.hp < bv.max_hp and cv.hp < cv.max_hp,
		"the grenade A threw damages B and C on the server (B %.1f, C %.1f)" % [bv.hp, cv.hp])
	var dmg := _events(B.client, NetEvent.DAMAGE, t0)
	check(not dmg.is_empty() and dmg.all(func(e: Array) -> bool: return e.size() == 4 and NetEvent.valid(e)),
		"B's client gets DAMAGE carrying the amount and direction only (%s)" % [dmg])
	for x: NetRaid in [B, C]:
		var enters := _events(x.client, NetEvent.BULLET_ENTER, t0).filter(func(e: Array) -> bool: return int(e[2]) == gid)
		var spawns := _events(x.client, NetEvent.BULLET_SPAWN, t0).filter(func(e: Array) -> bool: return int(e[2]) == gid)
		var booms := _events(x.client, NetEvent.EXPLOSION, t0).filter(func(e: Array) -> bool: return int(e[2]) == gid)
		check(enters.size() == 1 and enters[0].size() == 7 and NetEvent.projectile_kind(enters[0]) == NetEvent.PROJ_GRENADE
			and spawns.is_empty(), "%s gets the grenade as an entry with no thrower id, never its spawn" % x.get_parent().name)
		check(booms.size() == 1 and x.client.explosion_log.any(func(r: Array) -> bool: return int(r[1]) == gid),
			"%s, in sight of the blast, gets the EXPLOSION and draws it" % x.get_parent().name)
		var rec: Array = x.client.cosmetic_log.filter(func(r: Dictionary) -> bool: return int(r.id) == gid)
		check(rec.size() == 1 and bool(rec[0].entered) and int(rec[0].kind) == NetEvent.PROJ_GRENADE and rec[0].removed_by == "explosion",
			"%s drew a cosmetic grenade from the entry and removed it at the explosion (%s)" % [x.get_parent().name, rec])
		var truth := H.avatar_truth(a_id)
		var out_leaks := NetHarness.leaks(_peer(x.my_id).outbox, a_id, truth, t0, t1)
		var rec_leaks := NetHarness.leaks(NetHarness.received_record(x.client), a_id, truth, t0, t1)
		check(out_leaks.is_empty() and rec_leaks.is_empty(),
			"N7a: nothing of the hidden thrower A reaches %s (outbox %s, received %s)" % [x.get_parent().name, out_leaks, rec_leaks])
	var a_booms := _peer(a_id).outbox.filter(func(e: Array) -> bool:
		return int(e[0]) >= t0 and e[2] is Array and int(e[2][0]) == NetEvent.EXPLOSION)
	var far_away := av.global_position.distance_to(bv.global_position) > Sfx.MAX_DISTANCE
	var a_cues := _peer(a_id).outbox.filter(func(e: Array) -> bool:
		return int(e[0]) >= t0 and e[2] is Array and int(e[2][0]) == NetEvent.SOUND and e[2].size() == 4 and int(e[2][2]) == NetEvent.BLAST)
	check(a_booms.is_empty() and (a_cues.size() == 1 or far_away),
		"A, out of sight of the blast, gets no EXPLOSION, only a BLAST cue within hearing (%d)" % a_cues.size())


## F2: a mob killed by A's grenade credits A's run (Mob.killer() names only a player; the server resolves the thrower).
func scenario_grenade_kill() -> void:
	print("-- F2: a grenade kill is its thrower's")
	for id: int in [a_id, b_id, c_id]:
		H.avatar(id).hp = H.avatar(id).max_hp
	await _place(a_id, far.global_position + Vector2(-8, 0)) # A by B and C, away from the mob
	var m := MobSpawner.MOB_SCENE.instantiate() as Mob
	S.avatars_node.add_child(m)
	m.global_position = near.global_position
	m.process_mode = Node.PROCESS_MODE_DISABLED # a target only: no AI, no shots
	S.server.add_mob(m)
	m.hp = 1.0
	var run := _peer(a_id).run
	var kills0 := run.stats.total_kills()
	var xp0 := run.kill_xp
	var by_grenade := [false]
	m.died.connect(func(_at: Vector2) -> void: by_grenade[0] = is_instance_valid(m.last_damage_source) and m.last_damage_source is Grenade)
	check(A.client.use_quick(ItemDef.QUICK_THROW), "A's client sends a THROW intent (its last frag)")
	await H.wait(func() -> bool: return not _grenades().is_empty(), "A's grenade on the server")
	if _grenades().is_empty():
		return
	var g: Grenade = _grenades()[0]
	g.global_position = m.global_position + Vector2(0, -6) # a fixture move, beside the mob
	g.velocity = Vector2.ZERO
	g = null
	await H.wait(func() -> bool: return m.state == Mob.State.DEAD, "the mob to die in the blast")
	check(m.state == Mob.State.DEAD and bool(by_grenade[0]), "fixture: A's grenade killed the mob")
	check(run.stats.total_kills() == kills0 + 1 and run.kill_xp == xp0 + m.xp_reward(),
		"F2: the grenade kill credits A's run (kills +%d, kill XP +%d)" % [run.stats.total_kills() - kills0, run.kill_xp - xp0])


# --- doors ----------------------------------------------------------------------------------------------------------------

func scenario_doors() -> void:
	print("-- door feedback: the vault's refusal to its actor only, a door's sound")
	var vault: VaultDoor = null
	for d: Door in S.doors:
		if d is VaultDoor:
			vault = d
	check(vault != null, "fixture: the level has a vault door")
	if vault == null:
		return
	var space := S.level.get_world_2d().direct_space_state
	var side := -1.0 if _side_free(space, vault, -1.0) else 1.0
	await _place(b_id, vault.global_position + Vector2(side * 30.0, 0))
	await _place(a_id, vault.global_position + Vector2(side * 14.0, 0))
	var a_vault := A.local_door_at(vault.global_position) as VaultDoor
	var b_vault := B.local_door_at(vault.global_position) as VaultDoor
	await H.wait(func() -> bool: return A.client.door_uids.get(a_vault, 0) == vault.uid and B.client.doors.has(vault.uid),
		"the vault door's entry on both clients")
	var t0 := S.server.tick
	sent.clear()
	A.looting.interact() # E
	check(sent == [{"action": RaidIntents.DOOR, "door": vault.uid, "open": true}],
		"E at the vault door sends the DOOR intent naming the server's door (%s)" % [sent])
	await H.wait(func() -> bool: return not _events(A.client, NetEvent.REFUSED, t0).is_empty(), "A's refusal")
	await H.ticks(12)
	var refusals := _events(A.client, NetEvent.REFUSED, t0)
	check(refusals.size() == 1 and int(refusals[0][2]) == NetEvent.REFUSED_LOCKED and int(refusals[0][3]) == vault.uid
		and a_vault.message_visible() and vault.is_locked(),
		"the locked vault door's refusal reaches A, whose client shows its LOCKED message; the door stays locked")
	var b_out := _peer(b_id).outbox.filter(func(e: Array) -> bool: return int(e[0]) >= t0 and e[2] is Array and int(e[2][0]) == NetEvent.REFUSED)
	check(b_out.is_empty() and _events(B.client, NetEvent.REFUSED, t0).is_empty() and not b_vault.message_visible()
		and B.client.doors.has(vault.uid), "B, beside the same door and seeing it, gets no refusal and shows no message")

	var door: Door = null
	var dir := -1.0
	for d: Door in S.doors:
		if d is VaultDoor:
			continue
		for sd: float in [-1.0, 1.0]:
			if door == null and _side_free(space, d, sd):
				door = d
				dir = sd
	check(door != null, "fixture: a door with open floor beside it")
	if door == null:
		return
	await _place(a_id, door.global_position + Vector2(dir * A_OFF, 0))
	await _place(b_id, door.global_position + Vector2(dir * B_OFF, 0))
	var a_door := A.local_door_at(door.global_position)
	var seen := func() -> bool:
		return A.client.door_uids.get(a_door, 0) == door.uid and B.client.doors.has(door.uid) and door.is_open
	await H.wait(seen, "the open door's entry on both clients")
	var a_n := A.client.door_sound_log.size()
	var b_n := B.client.door_sound_log.size()
	sent.clear()
	A.looting.interact() # E
	check(sent == [{"action": RaidIntents.DOOR, "door": door.uid, "open": false}], "E at the open door sends DOOR close (%s)" % [sent])
	await H.wait(func() -> bool: return not door.is_open and not door.target_open, "the server door to close")
	await H.wait(func() -> bool: return int(B.client.doors.get(door.uid, [0, -1])[1]) == NetDoors.CLOSED, "B to see it closed")
	var closes := func(rows: Array, from: int) -> bool:
		return rows.slice(from).any(func(r: Array) -> bool: return int(r[1]) == door.uid and r[2] == &"door_close")
	check(closes.call(A.client.door_sound_log, a_n) and closes.call(B.client.door_sound_log, b_n),
		"A's and B's clients, in sight of the door, play its closing sound when its state changes")


# --- helpers -----------------------------------------------------------------------------------------------------------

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


func _fresh_window() -> void:
	await H.wait(func() -> bool: return S.server.tick % NetServer.INTENT_WINDOW_TICKS == 0, "a fresh intent window")


## The first stack in `c` whose item none of `avoid` holds (so a take can never merge it away), else the first stack.
func _pick(c: LootContainer, avoid: Array) -> ItemStack:
	for s in c.inventory.items():
		var held := false
		for inv: Inventory in avoid:
			held = held or inv.count_of(s.def.id) > 0
		if not held:
			return s
	return c.inventory.items()[0]


func _uids(inv: Inventory) -> Array:
	var out := []
	if inv != null:
		for s in inv.items():
			out.append(s.uid)
	out.sort()
	return out


## A mouse press and release on `cell` of the panel's grid `grid_i` (0: the container or bag, 1: the bag or pouch).
func _click(panel: LootPanel, grid_i: int, cell: Vector2i, button: int, shift := false) -> void:
	for pressed: bool in [true, false]:
		_mouse(panel, grid_i, cell, pressed, button, shift)


## One mouse press (or release) on `cell` of the panel's grid `grid_i`.
func _mouse(panel: LootPanel, grid_i: int, cell: Vector2i, pressed: bool, button := MOUSE_BUTTON_LEFT, shift := false) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = button
	e.pressed = pressed
	e.position = _cell_pos(panel, grid_i, cell)
	e.shift_pressed = shift
	panel._gui_input(e)


## The mouse moving onto `cell` of the panel's grid `grid_i`.
func _motion(panel: LootPanel, grid_i: int, cell: Vector2i) -> void:
	var e := InputEventMouseMotion.new()
	e.position = _cell_pos(panel, grid_i, cell)
	panel._gui_input(e)


func _cell_pos(panel: LootPanel, grid_i: int, cell: Vector2i) -> Vector2:
	return panel.grid_origin(grid_i) + (Vector2(cell) + Vector2(0.5, 0.5)) * LootPanel.CELL


## The first cell of `inv` where `stack` fits as it is turned, or (-1, -1).
func _free_cell(inv: Inventory, stack: ItemStack) -> Vector2i:
	for y in inv.height:
		for x in inv.width:
			if inv.can_place(stack, Vector2i(x, y), stack.rotated):
				return Vector2i(x, y)
	return Vector2i(-1, -1)


## Client `c`'s accepted events of `kind` stamped at or after `t0`.
func _events(c: NetClient, kind: int, t0: int) -> Array:
	return c.events.filter(func(e: Array) -> bool: return int(e[0]) == kind and int(e[1]) >= t0)


func _grenades() -> Array:
	var out := []
	for n in S.avatars_node.get_children():
		if n is Grenade and not (n as Grenade).exploded:
			out.append(n)
	return out


## True when SIDE px beside `d` on side `dir` are clear of solid tiles at body height, with floor under (test_net_doors).
func _side_free(space: PhysicsDirectSpaceState2D, d: Door, dir: float) -> bool:
	var q := PhysicsShapeQueryParameters2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(SIDE, 40.0)
	q.shape = box
	var x0 := d.global_position.x + dir * (Door.SIZE.x / 2.0 + 1.0 + SIDE / 2.0)
	q.transform = Transform2D(0.0, Vector2(x0, d.global_position.y - 22.0))
	q.collision_mask = Layers.WORLD
	q.exclude = [d.get_rid()]
	if not space.intersect_shape(q, 1).is_empty():
		return false
	var fq := PhysicsPointQueryParameters2D.new()
	fq.collision_mask = Layers.WORLD | Layers.PLATFORM
	for x: float in [x0 - SIDE / 2.0 + 2.0, x0, x0 + SIDE / 2.0 - 2.0]:
		fq.position = Vector2(x, d.global_position.y + 4.0)
		if space.intersect_point(fq, 1).is_empty():
			return false
	return true
