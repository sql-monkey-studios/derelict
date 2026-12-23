extends SceneTree
## The networked client's presentation (#269 D2, #36 S7; design.md "Networking", "Client presentation").
## Run: godot --headless --path . -s tests/test_net_presentation.gd
## In process on tests/net_harness.gd (server S and clients A and B over real ENet on 127.0.0.1), seed 4242, mobs off.
## A's headless client is given the presentation by calling build_hud(), build_fog() and build_presentation() (a display
## client does it in _on_raid_info); B's is left bare.
##   wire: the puppet entry has 9 fields and the combat own-state 8 (the flashlight bit sixth, then the battery charge and swap progress); protocol 14
##   darkness: the level is dark; A has the tint, the emergency lights, the shadow budget and a Flashlight on its avatar;
##     the server has none of it and build_presentation() does nothing there; calling it again builds nothing twice
##   flashlights: A's puppet of B has a Flashlight that goes out and comes back within a few snapshots of B's V press
##     (the frame's flashlight bit), and A's own avatar follows A's server state
##   ambience and minimap: both exist, the minimap in the net HUD layer
##   feedback: A's shot ejects a casing; B's DAMAGE raises A's hurt vignette; A's bullet that ends in B gives A a hit marker
##     and one that ends in the floor does not
##   pause menu: networked (the raid continues, no freeze, no restart row, Esc ignored under the result screen)
##   refused: a protocol-12 client's hello is refused by the server

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
## Frames (physics ticks) a flashlight change may take to show on a puppet: the server's tick, the snapshot, the render delay.
const FLASH_TICKS := 40
const GAP := 80.0

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var a_id := 0
var b_id := 0
var _abort := false


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(120.0)
	await process_frame
	test_units()
	if await H.start(SEED, false, false):
		S = H.S
		A = H.A
		B = H.B
		a_id = H.a_id
		b_id = H.b_id
		await scenario_build()
		if not _abort:
			await scenario_flashlights()
		if not _abort:
			await scenario_ambience_minimap()
		if not _abort:
			await scenario_feedback()
		if not _abort:
			await scenario_pause_menu()
		if not _abort:
			await scenario_refused()
	H.cleanup()
	print("net presentation tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


func _flashlight_of(p: Node) -> Flashlight:
	for c in p.get_children():
		if c is Flashlight:
			return c
	return null


func _count_nodes(root: Node, type_name: StringName) -> int:
	return root.find_children("*", type_name, true, false).size()


func _press(r: NetRaid, bit: int) -> void:
	r.client.input_override.buttons |= bit
	await physics_frame
	r.client.input_override.buttons &= ~bit


func test_units() -> void:
	print("-- units")
	check(NetRaid.PROTOCOL_VERSION >= 13, "protocol 13 or later (the flashlight bit; %d)" % NetRaid.PROTOCOL_VERSION)
	check(Player.PUPPET_FIELDS == 9 and Player.COMBAT_STATE_FIELDS == 8, "a puppet entry has 9 fields and the combat own-state 8")
	var p := (preload("res://scenes/player.tscn").instantiate() as Player)
	p.flashlight_on = false
	var e := p.puppet_entry(7)
	var c := p.combat_state()
	check(e.size() == 9 and e[8] == false and c.size() == 8 and c[5] == false, "the puppet entry ends in the avatar's flashlight state, the own-state carries it sixth (off)")
	p.flashlight_on = true
	check(p.puppet_entry(7)[8] == true and p.combat_state()[5] == true, "and carry it when on")
	var good_move := [Vector2.ZERO, Vector2.ZERO, true, false, 0.0, false, 0.0, 0.0, 0.0, false, 0.0, true, 0.25]
	check(NetClient.valid_snapshot([1, 0, good_move, [e], c]), "a snapshot with the 9- and 6-field forms is valid")
	check(not NetClient.valid_snapshot([1, 0, good_move, [e.slice(0, 8)], c]) and not NetClient.valid_snapshot([1, 0, good_move, [e], c.slice(0, 5)])
		and not NetClient.valid_snapshot([1, 0, good_move, [e.slice(0, 8) + [1]], c]),
		"the protocol-12 forms and a flashlight field that is not a bool are malformed")
	p.free()


# --- build -------------------------------------------------------------------------------------------------------------

func scenario_build() -> void:
	print("-- build")
	var avatar_b := H.avatar(b_id)
	avatar_b.global_position = H.avatar(a_id).global_position
	check(A.level.dark and A.level.emergency_lights.size() > 0,
		"fixture: seed %d is a dark level with %d emergency lights" % [SEED, A.level.emergency_lights.size()])
	check(A.tint == null and A.minimap == null and A.pause_menu == null and A.hud == null, "before: the headless client has no presentation")
	A.build_hud()
	A.build_fog()
	A.build_presentation()
	var lights := 0
	if A.tint != null:
		lights = (A.tint.get_meta("lights") as Array).size()
	check(A.tint != null and lights == A.level.emergency_lights.size() and A.shadow_budget != null,
		"A: the darkness tint, one light per emergency light (%d) and the shadow budget" % lights)
	check(_flashlight_of(A.client.local) != null, "A: the local avatar has a Flashlight")
	check(A.client.presenting and A.raid_hud.presenting, "A: the client and the HUD present combat feedback")
	var tints := _count_nodes(A, &"CanvasModulate")
	var maps := _count_nodes(A, &"Control")
	var layers := _count_nodes(A, &"CanvasLayer")
	A.build_presentation()
	check(_count_nodes(A, &"CanvasModulate") == tints and _count_nodes(A, &"Control") == maps and _count_nodes(A, &"CanvasLayer") == layers,
		"build_presentation is idempotent: no second tint and no second set of widgets")
	var server_clean := S.tint == null and S.minimap == null and S.pause_menu == null and S.hud == null and S.ambience == null
	S.build_presentation()
	server_clean = server_clean and S.tint == null and S.client == null
	check(server_clean and _count_nodes(S, &"CanvasModulate") == 0 and _count_nodes(S, &"Minimap") == 0
		and _count_nodes(S, &"PauseMenu") == 0 and _count_nodes(S, &"Ambience") == 0 and _count_nodes(S, &"ShadowBudget") == 0,
		"the server has no tint, lights' budget, ambience, minimap or pause menu, and build_presentation does nothing there")
	var server_flash := 0
	for n in S.avatars_node.get_children():
		if n is Player and _flashlight_of(n) != null:
			server_flash += 1
	check(server_flash == 0, "no server avatar has a Flashlight node")
	var b_client_flash := _flashlight_of(B.client.local)
	check(b_client_flash == null and B.tint == null, "B's bare headless client has none either")
	# Walk B away so it is a separate target and in A's sight.
	var av_a := H.avatar(a_id)
	var x_goal := av_a.global_position.x + GAP
	B.client.input_override.move_x = 1.0
	var ok: bool = await H.wait(func() -> bool: return avatar_b.global_position.x >= x_goal, "B to walk %.0f px right" % GAP)
	B.client.input_override.move_x = 0.0
	await H.ticks(30)
	if not check(ok and A.client.puppets.has(b_id), "fixture: B stands %.0f px from A and A has a puppet of B" % GAP):
		_abort = true


# --- flashlights -------------------------------------------------------------------------------------------------------

func scenario_flashlights() -> void:
	print("-- flashlights")
	var puppet := A.client.puppets.get(b_id) as Player
	var fl := _flashlight_of(puppet)
	check(fl != null, "A's puppet of B has a Flashlight")
	if fl == null:
		_abort = true
		return
	var av_b := H.avatar(b_id)
	await H.wait(func() -> bool: return fl.is_lit(), "B's puppet cone lit at the start", 3.0)
	check(av_b.flashlight_on and puppet.flashlight_on and fl.is_lit(), "B's light starts on, on the server, in the puppet's entry and in its cone")
	# B presses V through its input frame.
	var n0 := Engine.get_physics_frames()
	await _press(B, NetInput.FLASHLIGHT_PRESSED)
	var off: bool = await H.wait(func() -> bool: return not fl.is_lit(), "B's puppet cone to go out", 3.0)
	var took := Engine.get_physics_frames() - n0
	check(off and not av_b.flashlight_on and took <= FLASH_TICKS, "B's V press turned its server light off and A's puppet cone out within %d frames (%d)" % [FLASH_TICKS, took])
	check(puppet.battery.charge == 1.0, "the puppet's battery never drained on the client")
	n0 = Engine.get_physics_frames()
	await _press(B, NetInput.FLASHLIGHT_PRESSED)
	var on: bool = await H.wait(func() -> bool: return fl.is_lit(), "B's puppet cone to come back", 3.0)
	took = Engine.get_physics_frames() - n0
	check(on and av_b.flashlight_on and took <= FLASH_TICKS, "a second press brought it back within %d frames (%d)" % [FLASH_TICKS, took])
	# A's own avatar follows A's server state.
	var own := _flashlight_of(A.client.local)
	check(own != null, "A's own avatar has a Flashlight")
	if own == null:
		_abort = true
		return
	var av_a := H.avatar(a_id)
	await _press(A, NetInput.FLASHLIGHT_PRESSED)
	var own_off: bool = await H.wait(func() -> bool: return not own.is_lit(), "A's own cone to go out", 3.0)
	check(own_off and not av_a.flashlight_on and not A.client.local.flashlight_on, "A's own avatar's light followed the server's state off")
	await _press(A, NetInput.FLASHLIGHT_PRESSED)
	var own_on: bool = await H.wait(func() -> bool: return own.is_lit(), "A's own cone to come back", 3.0)
	check(own_on and av_a.flashlight_on and A.client.local.flashlight_on, "and back on")


# --- ambience and minimap -----------------------------------------------------------------------------------------------

func scenario_ambience_minimap() -> void:
	print("-- ambience_minimap")
	check(A.ambience != null and A.ambience.get_parent() == A and A.ambience.listener.call() == A.client.local.global_position,
		"A has an Ambience listening at its avatar")
	check(A.ambience != null and not A.ambience.blackout, "the blackout stays off (seed 4242 rolls no event)")
	check(A.minimap != null and A.minimap.get_parent() == A.hud, "A has a Minimap in the net HUD layer")
	if A.minimap == null:
		_abort = true
		return
	await H.ticks(5)
	var markers: Array = A.minimap.markers()
	var extracts_ok := true
	for m: Dictionary in markers:
		if m.kind != "extract":
			continue
		for e: Dictionary in A.level.extracts:
			if e.name == m.name:
				extracts_ok = extracts_ok and (bool(m.open) == not bool(e.conditional))
	check(extracts_ok, "an extract in the minimap shows open exactly when it is not conditional (%d markers)" % markers.size())


# --- feedback ----------------------------------------------------------------------------------------------------------

## A fires one shot at `aim` and returns the bullet id of its spawn event once A has it, or -1.
func _a_shoots(aim: float) -> int:
	await H.ticks(15) # past the pistol's cooldown
	var seen: Array[int] = []
	for e: Array in A.client.events:
		if e[0] == NetEvent.BULLET_SPAWN and e[3] == a_id:
			seen.append(int(e[2]))
	A.client.input_override.aim = aim
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	A.client.input_override.buttons = 0
	var found := [-1]
	var got := func() -> bool:
		for e: Array in A.client.events:
			if e[0] == NetEvent.BULLET_SPAWN and e[3] == a_id and not seen.has(int(e[2])):
				found[0] = int(e[2])
				return true
		return false
	await H.wait(got, "A's spawn event")
	return int(found[0])


func _ended(id: int) -> int:
	for e: Array in A.client.events:
		if (e[0] == NetEvent.BULLET_HIT or e[0] == NetEvent.BULLET_DESPAWN) and int(e[2]) == id:
			return int(e[0])
	return -1


func scenario_feedback() -> void:
	print("-- feedback")
	CombatFeedback.reset()
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	# Aim at B's body centre, not its feet (global_position): the feet sit on the floor 80 px away, so a shot at them skims
	# the floor and, depending on where the ticks land, strikes it just short of B (#749).
	var to_b := (av_b.damage_center() - (av_a.global_position + av_a.shoulder_local())).angle()
	# A's bullet into B: a hit marker, and a casing for the predicted shot.
	var id := await _a_shoots(to_b)
	check(CombatFeedback.casing_count() >= 1, "A's predicted shot ejected a casing")
	var hit: bool = await H.wait(func() -> bool: return CombatFeedback.hit_marker_active() or _ended(id) == NetEvent.BULLET_DESPAWN,
		"a hit marker or the end of A's bullet", 3.0)
	check(hit and CombatFeedback.hit_marker_active() and _ended(id) != NetEvent.BULLET_DESPAWN,
		"A's own bullet ending in B gave A a hit marker (bullet %d ended with kind %d)" % [id, _ended(id)])
	# The server applies the damage on the tick the bullet ends; wait on that, not on the client's marker (#749).
	var hurt: bool = await H.wait(func() -> bool: return av_b.hp < av_b.max_hp, "the server to hurt B", 3.0)
	check(hurt and av_b.hp < av_b.max_hp, "fixture: the server did hurt B (hp %.0f)" % av_b.hp)
	CombatFeedback.reset()
	await H.ticks(20)
	# A's bullet into the floor: BULLET_HIT too, but no marker.
	var floor_id := await _a_shoots(PI / 2.0)
	var ended: bool = await H.wait(func() -> bool: return _ended(floor_id) != -1, "A's floor shot to end", 3.0)
	var marker_seen := CombatFeedback.hit_marker_active()
	await H.ticks(3)
	check(ended and _ended(floor_id) == NetEvent.BULLET_HIT and not marker_seen and not CombatFeedback.hit_marker_active(),
		"A's bullet ending in the floor (BULLET_HIT kind %d) gave no hit marker" % _ended(floor_id))
	# A BULLET_HIT applied LATE: the cosmetic has flown on past the body (16 px a tick), yet a body hit still marks.
	CombatFeedback.reset()
	var puppet_b := A.client.puppets[b_id] as Player
	var body_at := puppet_b.damage_center()
	var vel_x := 960.0
	var late_ticks := 4
	var overshoot := 60.0 # past the body: the hit tick's position is 4 ticks (64 px) back, at the body
	var hit_tick := int(floor(A.client.est_tick)) - late_ticks
	var late_body := A.client._new_cosmetic(body_at + Vector2(overshoot, 0), Vector2(vel_x, 0), true, -1, a_id)
	late_body.id = 987001
	A.client._apply_event(NetEvent.bullet_end(hit_tick, 987001, true))
	check(CombatFeedback.hit_marker_active(), "a body hit applied %d ticks late, the cosmetic %.0f px past B, still gave a marker" % [late_ticks, overshoot])
	CombatFeedback.reset()
	# The same late hit in empty space (a wall): no marker.
	var far := Vector2(-5000.0, -5000.0)
	var late_wall := A.client._new_cosmetic(far, Vector2(vel_x, 0), true, -1, a_id)
	late_wall.id = 987002
	A.client._apply_event(NetEvent.bullet_end(hit_tick, 987002, true))
	check(not CombatFeedback.hit_marker_active(), "a wall hit applied %d ticks late gave no marker" % late_ticks)
	CombatFeedback.reset()
	# B's bullet into A: the DAMAGE event raises the vignette.
	CombatFeedback.reset()
	await H.ticks(20)
	check(CombatFeedback.vignette_alpha() == 0.0, "fixture: no vignette before B shoots")
	var hp0 := av_a.hp
	B.client.input_override.aim = PI
	B.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	B.client.input_override.buttons = 0
	var vig: bool = await H.wait(func() -> bool: return CombatFeedback.vignette_alpha() > 0.0, "A's hurt vignette", 3.0)
	check(vig and av_a.hp < hp0, "B's bullet hurting A raised A's hurt vignette (alpha %.2f, A hp %.0f of %.0f)" % [CombatFeedback.vignette_alpha(), av_a.hp, hp0])
	var got_damage := false
	for e: Array in A.client.events:
		if e[0] == NetEvent.DAMAGE:
			got_damage = true
	check(got_damage, "A received the DAMAGE event (amount and direction, no attacker)")


# --- pause menu --------------------------------------------------------------------------------------------------------

func scenario_pause_menu() -> void:
	print("-- pause_menu")
	var pm := A.pause_menu
	check(pm != null and pm.net == A, "A has a PauseMenu in networked mode")
	if pm == null:
		_abort = true
		return
	check(pm.status_text().contains("raid continues") and not pm.status_text().contains("Paused"), "its status says the raid continues (\"%s\")" % pm.status_text())
	check(not pm.can_true_pause(), "it offers no true pause")
	pm.set_true_pause(true)
	check(not paused, "asking for one freezes nothing")
	var labels := []
	for r in PauseMenu.controls(false, true):
		labels.append(r[0])
	var offline_labels := []
	for r in PauseMenu.controls(false, false):
		offline_labels.append(r[0])
	check(not labels.has("Restart (result)") and offline_labels.has("Restart (result)") and labels.size() == offline_labels.size() - 1,
		"the networked controls page drops the Restart row; the offline page keeps it")
	var esc := InputEventAction.new()
	esc.action = &"ui_cancel"
	esc.pressed = true
	pm._unhandled_input(esc) # the harness's SubViewport does not get the OS's Esc, so the handler is called as the viewport would
	check(pm.is_open, "Esc opens it while the raid is on")
	pm._unhandled_input(esc)
	check(not pm.is_open, "and closes it")
	A.summary = RaidSummary.new() # the result screen up (a bare one: only its presence is read)
	pm._unhandled_input(esc)
	check(not pm.is_open, "Esc does nothing while the result screen is up")
	A.summary.free()
	A.summary = null


# --- refused -----------------------------------------------------------------------------------------------------------

func scenario_refused() -> void:
	print("-- refused")
	var peers0 := S.server.peers.size()
	var avatars0 := S.avatars_node.get_children().filter(func(n: Node) -> bool: return n is Player).size()
	var c := H.branch("C")
	c.hello_version = 12 # the protocol before the flashlight bit
	check(c.start_client("127.0.0.1", H.port) == OK, "the protocol-12 client starts")
	await H.wait(func() -> bool: return c.connected, "the protocol-12 client to connect", 5.0)
	await H.ticks(45)
	check(S.server.peers.size() == peers0 and S.avatars_node.get_children().filter(func(n: Node) -> bool: return n is Player).size() == avatars0 and c.client == null,
		"the server refused the protocol-12 hello: no peer, no avatar, no raid_info")
	check(S.server.peers.has(a_id) and S.server.peers.has(b_id) and A.client != null and B.client != null, "the matching clients are unaffected")
