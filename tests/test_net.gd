extends SceneTree
## Networked raid, in process (#154, design.md "Networking" N9). Run: godot --headless --path . -s tests/test_net.gd
## Three SubViewport branches (server S, client A, client B), each with its own World2D (separate physics) and its own
## SceneMultiplayer, joined over real ENet on 127.0.0.1 at a random port. Scenarios:
##   units: NetInput, NetLaunch, NetServer buffering, Player movement state, reconciliation, sample_local aim (T3, T4)
##   two_clients_see_each_other: prediction, reconciliation, puppet interpolation both ways, no mobs/loot (T1)
##   forged_position_ignored: malformed input, forged snapshots, oversized axes, an input burst (T2)
##   hardening (#197): a mismatched version is refused by the server, a duplicate or malformed raid_info is handled, a
##   puppet survives one dropped snapshot, and a gone puppet is removed after the interpolation window
## The branches, the random port, the watchdog and cleanup come from tests/net_harness.gd (shared with
## tests/test_net_combat.gd), which also documents the static state the branches share. Every branch uses the same seed
## (so W/H agree), nobody fires here, and the harness never reads the global Input (clients run on input_override).
## Protocol 5 (#264): input frames are v3 and snapshots carry the combat own-state. tests/test_net_processes.gd proves
## the same with three separate processes.

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const DT := NetHarness.DT
const PLAYER_SCENE := preload("res://scenes/player.tscn")
## A well-formed combat own-state (Player.combat_state) for hand-built snapshots.
const OWN_COMBAT := [100.0, 12, false, 0.0, 0, true, 1.0, 0.0, false]

var H: NetHarness
## Unit worlds (not harness branches).
var _branches: Array[SubViewport] = []
var S: NetRaid
var A: NetRaid
var B: NetRaid
var _c: NetRaid
var _d: NetRaid
## Per viewer client: [client tick of the last snapshot arrival, newest_tick then, client ticks spent stalled].
## Sampled once per physics frame (_sample_stalls); a stalled tick is one 6+ client ticks after the last arrival,
## which is when the puppet's render time (est_tick - INTERP_DELAY_TICKS = 6) passes the newest snapshot.
var _stall := {}
var a_id := 0
var b_id := 0
var _seeded: Array[String] = [] # #512: the shared-dir leftovers this run seeded (removed in _cleanup too)


func _initialize() -> void:
	H = NetHarness.new(self) # sets max_physics_steps_per_frame = 1: the multiplayer poll runs between every two ticks
	# Its own watchdog, not H.arm_watchdog: it also frees the unit-world branches the harness does not know.
	create_timer(NetHarness.WATCHDOG_SEC, true, false, true).timeout.connect(func() -> void:
		print("FAIL: watchdog (%.0f s)" % NetHarness.WATCHDOG_SEC)
		_cleanup()
		quit(1))
	await process_frame
	InputDevice.current = InputDevice.KBM
	test_net_input_units()
	test_launch_units()
	test_server_buffer_units()
	test_hardening_units()
	await test_player_units()
	_seeded = _seed_shared_profiles()
	if await _start_harness():
		await scenario_two_clients_see_each_other()
		await scenario_forged_position_ignored()
		await scenario_hardening()
	_remove_seeded(_seeded)
	check(H.profile_untouched(), "S2.7: the sentinel Profile.current is unchanged after the server ran")
	_cleanup()
	print("net tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


## #512: leftovers like a killed test_net_full_raid_processes run's dev_fr_* files, with a last_rooms list, in the shared
## user://server_profiles. The harness server uses its own profile dir, so they must not change its layout or its avoid list
## (checked in _start_harness). Returns the absolute paths written.
func _seed_shared_profiles() -> Array[String]:
	var dir := ProjectSettings.globalize_path(ProfileStore.DIR)
	DirAccess.make_dir_recursive_absolute(dir)
	var out: Array[String] = []
	for who in ["dev_fr_hunter_512000", "dev_fr_victim_512000"]:
		var path := dir.path_join(who + ".json")
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			continue
		f.store_string(JSON.stringify({"last_rooms": ["leftover_room_a", "leftover_room_b"]}))
		f.close()
		out.append(path)
	check(out.size() == 2, "#512: seeded two dev_fr_* leftovers into the shared user://server_profiles")
	return out


func _remove_seeded(paths: Array[String]) -> void:
	for path in paths:
		DirAccess.remove_absolute(path)


func _frame(seq: int, move_x := 0.0, buttons := 0) -> NetInput:
	var f := NetInput.new()
	f.seq = seq
	f.move_x = move_x
	f.buttons = buttons
	return f


# --- units (T3, T4) -------------------------------------------------------------

func test_net_input_units() -> void:
	var f := _frame(7, -0.5, NetInput.JUMP_HELD | NetInput.UP_PRESSED)
	f.move_y = 0.25
	f.aim = 1.0
	var g := NetInput.decode(f.encode())
	check(g != null and g.encode() == f.encode(), "NetInput round trip")
	check(NetInput.decode([1, 0.0, 0.0, 0]) == null, "a 4-field frame is malformed")
	check(NetInput.decode([1, 0.0, 0.0, 0, 0.0, 9999.0, 0.0]) == null, "a 7-field frame is malformed")
	check(NetInput.decode([1, "x", 0.0, 0, 0.0]) == null, "a string axis is malformed")
	check(NetInput.decode([1, NAN, 0.0, 0, 0.0]) == null, "a NaN axis is malformed")
	check(NetInput.decode([1, INF, 0.0, 0, 0.0]) == null, "an infinite axis is malformed")
	check(NetInput.decode([1.0, 0.0, 0.0, 0, 0.0]) == null, "a float seq is malformed")
	check(NetInput.decode([-1, 0.0, 0.0, 0, 0.0]) == null, "a negative seq is malformed")
	check(NetInput.decode({"position": Vector2(9999, 0)}) == null, "a Dictionary is malformed")
	var big := NetInput.decode([1, 50, -9.0, 0xff, 10.0])
	check(big != null and big.move_x == 1.0 and big.move_y == -1.0, "axes clamp to -1..1")
	check(big != null and big.buttons == NetInput.ALL_BUTTONS, "unknown button bits are masked")
	check(big != null and big.aim >= -PI and big.aim <= PI and is_equal_approx(big.aim, wrapf(10.0, -PI, PI)),
		"aim wraps to -PI..PI")
	check(NetInput.decode_packet([]).is_empty(), "an empty packet is rejected")
	var nine := []
	for i in 9:
		nine.append(_frame(i + 1).encode_v3())
	check(NetInput.decode_packet(nine).is_empty(), "a 9-frame packet is rejected")
	check(NetInput.decode_packet([_frame(1).encode_v3(), [2, 0.0]]).is_empty(), "one bad frame rejects the packet")
	check(NetInput.decode_packet([_frame(1).encode_v3(), _frame(2).encode_v3()]).size() == 2, "a good packet decodes")
	var h := _frame(3, 1.0, NetInput.JUMP_HELD | NetInput.JUMP_PRESSED | NetInput.UP_PRESSED).held()
	check(h.jump_held() and not h.jump_pressed() and not h.up_pressed() and h.move_x == 1.0,
		"a held repeat keeps axes and held buttons, clears the pressed edges")
	check(is_equal_approx(NetInput.aim_toward(Vector2(10, -20), Vector2(0, -20), 0.3), 0.0)
		and NetInput.aim_toward(Vector2(0.5, -20), Vector2(0, -20), 0.3) == 0.3,
		"aim_toward points at the target; within 1 px it keeps the current aim")


func test_launch_units() -> void:
	var r := NetLaunch.parse(PackedStringArray())
	check(r.mode == NetLaunch.Mode.OFFLINE and r.error == "", "no flags: OFFLINE")
	r = NetLaunch.parse(PackedStringArray(["--headless", "--path", ".", "--quit-after", "300"]))
	check(r.mode == NetLaunch.Mode.OFFLINE and r.error == "", "engine flags only: OFFLINE")
	r = NetLaunch.parse(PackedStringArray(["--server", "--port", "5000", "--bind", "127.0.0.1", "--seed", "7"]))
	check(r.mode == NetLaunch.Mode.SERVER and r.port == 5000 and r.bind == "127.0.0.1" and r.seed == 7,
		"--server with port, bind and seed")
	r = NetLaunch.parse(PackedStringArray(["--server"]))
	check(r.port == NetLaunch.DEFAULT_PORT and r.port == 24600 and r.bind == "*" and r.seed == -1,
		"server defaults: port 24600, bind *, rolled seed")
	# Both CE4 forms: before `--` (OS.get_cmdline_args) and after it (OS.get_cmdline_user_args), concatenated.
	var before := PackedStringArray(["--headless", "--path", ".", "--connect", "127.0.0.1"])
	var after := PackedStringArray(["--port", "4"])
	var both := before.duplicate()
	both.append_array(after)
	r = NetLaunch.parse(both)
	check(r.mode == NetLaunch.Mode.CLIENT and r.host == "127.0.0.1" and r.port == 4, "--connect before --, --port after")
	r = NetLaunch.parse(PackedStringArray(["--connect", "10.0.0.2", "--port", "24601"]))
	check(r.mode == NetLaunch.Mode.CLIENT and r.host == "10.0.0.2" and r.port == 24601, "--connect with --port")
	check(NetLaunch.parse(PackedStringArray(["--connect"])).error != "", "--connect with no host is an error")
	check(NetLaunch.parse(PackedStringArray(["--connect", "--port", "4"])).error != "", "--connect followed by a flag is an error")
	check(NetLaunch.parse(PackedStringArray(["--server", "--port", "abc"])).error != "", "a bad port is an error")
	check(NetLaunch.parse(PackedStringArray(["--server", "--port", "70000"])).error != "", "an out-of-range port is an error")
	check(NetLaunch.parse(PackedStringArray(["--server", "--port"])).error != "", "a missing port is an error")
	check(NetLaunch.parse(PackedStringArray(["--server", "--connect", "h"])).error != "", "--server with --connect is an error")
	var hooks := PackedStringArray(["--connect", "h", "--net-token", "K", "--net-autopilot", "right:40",
		"--net-report", "r.txt", "--net-quit-after", "3"])
	r = NetLaunch.parse(hooks, false)
	check(r.mode == NetLaunch.Mode.CLIENT and r.host == "h" and r.token == "" and r.autopilot_ticks == 0
		and r.report == "" and r.quit_after == 0.0 and r.error == "", "debug hooks are ignored in a non-debug parse")
	r = NetLaunch.parse(hooks, true)
	check(r.token == "K" and r.autopilot_ticks == 40 and r.report == "r.txt" and r.quit_after == 3.0,
		"debug hooks are read in a debug parse")
	check(NetLaunch.parse(PackedStringArray(["--net-autopilot", "left:4"]), true).error != "", "a bad autopilot is an error")
	# #269: the route flag has a value; the hunt and mob-ignore flags have none and never eat the next flag.
	var s7 := PackedStringArray(["--server", "--net-mob-ignore-peers", "--net-autopilot-hunt", "--net-autopilot-route",
		"res://r.json", "--port", "5000"])
	r = NetLaunch.parse(s7, true)
	check(r.mob_ignore_peers and r.hunt and r.route == "res://r.json" and r.port == 5000 and r.error == ""
		and r.mode == NetLaunch.Mode.SERVER, "debug parse reads route, hunt and mob-ignore-peers; the next flag survives")
	r = NetLaunch.parse(s7, false)
	check(not r.mob_ignore_peers and not r.hunt and r.route == "" and r.port == 5000 and r.error == ""
		and r.mode == NetLaunch.Mode.SERVER, "a non-debug parse ignores them and does not eat the next flag")
	r = NetLaunch.parse(PackedStringArray(["--net-mob-ignore-peers", "--seed", "4242"]), true)
	check(r.mob_ignore_peers and r.seed == 4242, "a valueless flag followed by --seed leaves --seed intact")
	check(NetLaunch.parse(PackedStringArray(["--net-autopilot-route"]), true).error != "", "a route flag with no file is an error")


func test_server_buffer_units() -> void:
	var srv := NetServer.new(null)
	srv.add_peer(5, null, false)
	var p: NetServer.Peer = srv.peers[5]
	srv.receive(6, [_frame(1).encode_v3()])
	check(srv.ignored == 1 and p.buffer.is_empty(), "input from a peer with no avatar is ignored")
	srv.receive(5, [_frame(1).encode_v3(), [2, 0.0, 0.0, 0, 9999.0, 0.0]])
	check(srv.rejected == 1 and p.buffer.is_empty(), "a packet with one bad frame is rejected whole, counted once")
	srv.receive(5, [_frame(1).encode_v3(), _frame(2).encode_v3()])
	srv.receive(5, [_frame(1).encode_v3(), _frame(2).encode_v3(), _frame(3).encode_v3()])
	check(p.buffer.size() == 3 and p.highest_received == 3, "frames at or below the highest seq are ignored")
	var f := srv.next_frame(p)
	check(f.seq == 1 and p.ack == 1, "the oldest buffered frame applies first and is acked")
	srv.next_frame(p)
	srv.next_frame(p)
	var rep_before := p.repeated_ticks
	var held := srv.next_frame(p)
	check(p.repeated_ticks == rep_before + 1 and p.ack == 3 and held.seq == 3, "an empty buffer repeats the held frame without acking")
	# Trim: keep the buffer above TRIM_ABOVE for TRIM_AFTER ticks; a dropped jump press folds forward.
	var srv2 := NetServer.new(null)
	srv2.add_peer(5, null, false)
	var q: NetServer.Peer = srv2.peers[5]
	var seq := 0
	var packet := []
	for i in 8:
		seq += 1
		packet.append(_frame(seq).encode_v3())
	srv2.receive(5, packet)
	var applied: Array[NetInput] = []
	for t in NetServer.TRIM_AFTER:
		seq += 1
		srv2.receive(5, [_frame(seq).encode_v3()])
		if t == NetServer.TRIM_AFTER - 2:
			q.buffer[2].buttons |= NetInput.JUMP_PRESSED # a press deep in the backlog, dropped by next tick's trim
			check(q.buffer.size() > NetServer.TRIM_TO + 3, "fixture: the marked frame is inside the range the trim drops")
		applied.append(srv2.next_frame(q))
		srv2.tick += 1
	check(q.dropped_frames > 0 and q.buffer.size() <= NetServer.TRIM_TO, "a backlog above %d for %d ticks trims to %d (%d dropped)"
		% [NetServer.TRIM_ABOVE, NetServer.TRIM_AFTER, NetServer.TRIM_TO, q.dropped_frames])
	var pressed_before := false
	for a in applied.slice(0, NetServer.TRIM_AFTER - 1):
		pressed_before = pressed_before or a.jump_pressed()
	check(not pressed_before and applied[-1].jump_pressed(),
		"a jump press in the dropped frames is folded into the frame applied at the trim (seq %d)" % applied[-1].seq)
	srv2.receive(5, [_frame(seq + 1, 1.0).encode_v3(), _frame(seq + 2, 1.0).encode_v3()])
	check(q.buffer.size() <= NetServer.TRIM_TO + 2, "the trimmed buffer keeps accepting frames")


## #197 hardening, server and launch units: the seq jump cap (case 2), held-input decay (case 3), bad launch flags
## (case 6). The literals mirror the documented tunables (cap 2 x MAX_BUFFER ahead, decay at 12 empty ticks).
func test_hardening_units() -> void:
	# Case 2: one frame with a huge seq must not make the server ignore the peer's later frames.
	var srv := NetServer.new(null)
	srv.add_peer(7, null, false)
	var p: NetServer.Peer = srv.peers[7]
	srv.receive(7, [_frame(1).encode_v3()])
	srv.receive(7, [_frame(1000000).encode_v3()])
	srv.receive(7, [_frame(2, 1.0).encode_v3(), _frame(3, 1.0).encode_v3()])
	check(p.highest_received == 3 and p.buffer.size() == 3,
		"(2) a frame with a huge seq is dropped and the later frames still apply (highest %d, buffered %d)"
		% [p.highest_received, p.buffer.size()])
	var cap := p.highest_received + 2 * NetServer.MAX_BUFFER
	srv.receive(7, [_frame(cap + 1).encode_v3()])
	check(p.highest_received == 3, "(2) a seq one past the jump cap is dropped (highest %d)" % p.highest_received)
	srv.receive(7, [_frame(cap).encode_v3()])
	check(p.highest_received == cap, "(2) a seq exactly at the jump cap is accepted (highest %d)" % p.highest_received)
	# A client that was silent for N ticks is legitimately N seq ahead: the allowance grows with the silence.
	var srv_s := NetServer.new(null)
	srv_s.add_peer(7, null, false)
	var ps: NetServer.Peer = srv_s.peers[7]
	srv_s.receive(7, [_frame(1).encode_v3()])
	for i in 300:
		srv_s.next_frame(ps)
	srv_s.receive(7, [_frame(301).encode_v3()])
	check(ps.highest_received == 301, "(2) after 300 silent ticks a frame 300 seq ahead is accepted (highest %d)" % ps.highest_received)

	# #819: a server that froze did not tick and lost some of what was sent: the link's real age explains the client's seq,
	# even after older frames it kept were accepted first.
	var srv_g := NetServer.new(null)
	srv_g.add_peer(7, null, false)
	var pg: NetServer.Peer = srv_g.peers[7]
	srv_g.receive(7, [_frame(1).encode_v3()])
	pg.linked_msec -= 11000 # 660 ticks of real time the server ran none of
	srv_g.receive(7, [_frame(2).encode_v3()])
	srv_g.receive(7, [_frame(660).encode_v3()])
	check(pg.highest_received == 660, "(2) after a frozen server a seq the link's age explains is accepted (highest %d)" % pg.highest_received)
	for i in 60:
		srv_g.next_frame(pg)
	srv_g.receive(7, [_frame(1 << 62).encode_v3(), _frame((1 << 62) + 1).encode_v3()])
	check(pg.highest_received == 660, "(2) silence never lets a seq jump further than time explains (highest %d)" % pg.highest_received)
	srv_g.reattach(7, 9)
	srv_g.receive(7, [_frame(660).encode_v3()])
	check(pg.highest_received == 0, "(2) a reattach restarts the link's age (highest %d)" % pg.highest_received)

	# Case 3: held input decays to neutral after 12 ticks without frames, and a new frame applies normally.
	var srv_h := NetServer.new(null)
	srv_h.add_peer(8, null, false)
	var ph: NetServer.Peer = srv_h.peers[8]
	srv_h.receive(8, [_frame(1, 1.0, NetInput.JUMP_HELD).encode_v3()])
	srv_h.next_frame(ph)
	var still_held := true
	for i in 11:
		var r := srv_h.next_frame(ph)
		still_held = still_held and r.move_x == 1.0 and r.jump_held()
	check(still_held, "(3) the held input repeats for the first 11 empty ticks")
	var decayed := srv_h.next_frame(ph)
	check(decayed.move_x == 0.0 and decayed.buttons == 0 and decayed.seq == 1,
		"(3) the 12th empty tick decays the held input to neutral (move_x %.1f, buttons %d)" % [decayed.move_x, decayed.buttons])
	check(srv_h.next_frame(ph).move_x == 0.0, "(3) the input stays neutral while frames stay missing")
	srv_h.receive(8, [_frame(2, -1.0).encode_v3()])
	check(srv_h.next_frame(ph).move_x == -1.0 and srv_h.next_frame(ph).move_x == -1.0,
		"(3) a new frame applies and is held again after a decay")

	# Case 6: a bad net flag falls back to offline, except --server, which still exits.
	var boot := load("res://scripts/meta/boot.gd") as GDScript
	var cases := [
		[["--connect", "h", "--port", "abc"], "offline"], [["--port", "abc"], "offline"], [["--bind"], "offline"],
		[["--server", "--port", "abc"], "exit"], [["--server", "--seed", "x"], "exit"],
		[["--server", "--connect", "h"], "exit"], [["--connect", "h", "--server"], "exit"],
		[["--server", "--port", "5000"], "net"], [["--connect", "h"], "net"], [[], "offline"],
	]
	var has_fn := false
	for m: Dictionary in boot.get_script_method_list():
		has_fn = has_fn or m.name == "net_decision"
	check(has_fn, "(6) Boot.net_decision exists")
	for c: Array in cases if has_fn else []:
		var got: Variant = boot.call(&"net_decision", NetLaunch.parse(PackedStringArray(c[0]), false))
		check(got == c[1], "(6) launch flags %s -> %s (got %s)" % [c[0], c[1], got])


## A unit world: its own SubViewport/World2D with the fixed Level and one avatar.
func _unit_world(role: Player.NetRole) -> Dictionary:
	var vp := SubViewport.new()
	vp.world_2d = World2D.new()
	vp.size = Vector2i(640, 360)
	root.add_child(vp)
	_branches.append(vp)
	var lv := Level.fixed()
	vp.add_child(lv)
	var p := PLAYER_SCENE.instantiate() as Player
	p.net_role = role
	vp.add_child(p)
	p.set_level(lv)
	p.global_position = lv.player_spawn
	return {"vp": vp, "level": lv, "player": p}


func _settle(p: Player, ticks := 20) -> void:
	for i in ticks:
		await physics_frame
		p.step_movement(_frame(0), DT)


func test_player_units() -> void:
	var w := _unit_world(Player.NetRole.SERVER)
	var p: Player = w.player
	check(not p.is_physics_processing() and p.is_in_group(&"damageable"), "SERVER role: physics off, damageable")
	await _settle(p)
	check(p.is_on_floor(), "unit world: the avatar settles on the floor")
	# Round trip: set_move_state(get_move_state()) then a step equals the step alone.
	await physics_frame
	var s0 := p.get_move_state()
	p.step_movement(_frame(1, 1.0, NetInput.JUMP_HELD | NetInput.JUMP_PRESSED), DT)
	var r1 := p.get_move_state()
	p.set_move_state(s0)
	p.step_movement(_frame(1, 1.0, NetInput.JUMP_HELD | NetInput.JUMP_PRESSED), DT)
	var r2 := p.get_move_state()
	check(Player.same_move_state(r1, r2, 0.0001), "state round trip: restore then step equals the step alone")
	check((r1[1] as Vector2).y < 0.0, "the stepped jump press jumps")
	# A folded jump press (trimmed backlog) still jumps.
	await _settle(p)
	await physics_frame
	var folded := _frame(9)
	folded.merge_edges(_frame(8, 0.0, NetInput.JUMP_PRESSED | NetInput.JUMP_HELD))
	p.step_movement(folded, DT)
	check(p.velocity.y < 0.0, "a frame carrying a folded jump press jumps")
	await _settle(p, 60)

	# Reconciliation on a PREDICTED avatar (raid null: no puppets, sending paused).
	var cw := _unit_world(Player.NetRole.PREDICTED)
	var me: Player = cw.player
	check(not me.is_physics_processing() and not me.is_in_group(&"damageable"), "PREDICTED role: physics off, not damageable")
	var cl := NetClient.new(null, me)
	cl.pause_sending = true
	cl.input_override = _frame(0)
	for i in 20:
		await physics_frame
		cl.tick(DT)
	cl.input_override = _frame(0, 1.0)
	for i in 5:
		await physics_frame
		cl.tick(DT)
	var acked := cl.seq - 2
	cl.store_snapshot([1000, acked, cl.predicted[acked], [], OWN_COMBAT])
	var pos_before := me.global_position
	await physics_frame
	cl.tick(DT)
	check(cl.corrections == 0 and cl.reconcile_log[-1][2], "a matching snapshot does not replay")
	check(me.global_position.x > pos_before.x, "prediction keeps running ahead of the ack")
	# Grounded acked state while the prediction is airborne past a ledge: the replay lands on the server's path.
	cl.input_override = _frame(0)
	for i in 30:
		await physics_frame
		cl.tick(DT)
	var grounded_state := me.get_move_state()
	check(bool(grounded_state[2]), "fixture: the client's avatar is grounded")
	var ref := _unit_world(Player.NetRole.SERVER)
	var rp: Player = ref.player
	await physics_frame
	rp.set_move_state(grounded_state)
	var ack_seq := cl.seq
	# The client's own prediction for ack_seq says airborne 40 px up and falling (as if it walked off a ledge).
	var airborne := grounded_state.duplicate()
	airborne[0] = (grounded_state[0] as Vector2) + Vector2(0, -40)
	airborne[1] = Vector2(0, 120)
	airborne[2] = false
	cl.predicted[ack_seq] = airborne
	await physics_frame
	me.set_move_state(airborne)
	check(not me.is_on_floor(), "fixture: the prediction is airborne")
	for i in 3:
		await physics_frame
		cl.tick(DT)
		rp.step_movement(_frame(0), DT)
	var corr0 := cl.corrections
	cl.store_snapshot([2000, ack_seq, grounded_state, [], OWN_COMBAT])
	await physics_frame
	cl.tick(DT)
	rp.step_movement(_frame(0), DT)
	check(cl.corrections == corr0 + 1, "a mismatched snapshot reconciles")
	check(me.global_position.distance_to(rp.global_position) < 0.01 and me.is_on_floor(),
		"reconcile from a grounded ack replays grounded (client %s, server path %s)" % [me.global_position, rp.global_position])
	check(me.draw_offset.length() > 0.5, "the visible correction is drawn as a decaying offset")
	for i in 8:
		await physics_frame
		cl.tick(DT)
	check(me.draw_offset == Vector2.ZERO, "the correction offset decays within 0.1 s")

	# sample_local aim equals today's _update_aim for the same (headless, fixed) mouse point, from two spots.
	var ow := _unit_world(Player.NetRole.OFFLINE)
	var op: Player = ow.player
	op.set_physics_process(false)
	for spot in [Vector2(120, -40), Vector2(-300, 60)]:
		op.global_position = (ow.level as Level).player_spawn + spot
		var sampled := NetInput.sample_local(op).aim
		op._update_aim()
		check(is_equal_approx(sampled, op.aim_angle), "sample_local aim equals _update_aim (%.4f vs %.4f)" % [sampled, op.aim_angle])
	for vp in _branches.duplicate():
		vp.queue_free()
	_branches.clear()
	await process_frame


# --- harness --------------------------------------------------------------------

func _branch(branch_name: String) -> NetRaid:
	return H.branch(branch_name)


func _wait(cond: Callable, what: String, timeout := NetHarness.NET_TIMEOUT_SEC) -> bool:
	return await H.wait(cond, what, timeout)


func _start_harness() -> bool:
	var started: bool = await H.start(SEED)
	S = H.S
	A = H.A
	B = H.B
	if not started:
		return false
	a_id = H.a_id
	b_id = H.b_id
	physics_frame.connect(_sample_stalls)
	check(not S.level.avoid_rooms.has("leftover_room_a") and not S.level.avoid_rooms.has("leftover_room_b"),
		"#512: the harness server ignored the dev_fr_* leftovers in the shared user://server_profiles")
	check(A.level.room_ids == S.level.room_ids and B.level.room_ids == S.level.room_ids and S.level.layout_seed == SEED,
		"both clients built the server's map (seed %d)" % SEED)
	check(_open_floor(S.level, S.level.player_spawn, 96.0), "fixture: 96 px of open floor each side of the spawn")
	return await H.settle()


## Open floor: for every 8 px across `half` each side of `feet`, standing room above and a floor tile below.
func _open_floor(lv: Level, feet: Vector2, half: float) -> bool:
	var dx := -half
	while dx <= half:
		var at := feet + Vector2(dx, 0)
		for up in [-4.0, -12.0, -20.0, -28.0]:
			if lv.get_cell_source_id(lv.local_to_map(lv.to_local(at + Vector2(0, up)))) != -1 \
					and not lv.is_ladder_at(at + Vector2(0, up)):
				print("open floor: blocked at %s" % (at + Vector2(0, up)))
				return false
		if lv.get_cell_source_id(lv.local_to_map(lv.to_local(at + Vector2(0, 4)))) == -1:
			print("open floor: no floor under %s" % at)
			return false
		dx += 8.0
	return true


func _sample_stalls() -> void:
	for c: NetClient in [A.client, B.client]:
		var st: Array = _stall.get(c, [c.client_tick, c.newest_tick, 0])
		if c.newest_tick != st[1]:
			st[0] = c.client_tick
			st[1] = c.newest_tick
		elif c.client_tick - st[0] >= int(NetClient.INTERP_DELAY_TICKS) - 1: # -1: sampling order vs the client tick
			st[2] += 1
		_stall[c] = st


## Client ticks `c` has spent with no snapshot for 6+ ticks so far (the ticks a starved puppet is explained by).
func _stalled(c: NetClient) -> int:
	return (_stall.get(c, [0, 0, 0]) as Array)[2]


func _server_pos(id: int) -> Vector2:
	return (S.server.peers[id] as NetServer.Peer).avatar.global_position


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


## T1(c): every snapshot to `id` in (t0, t1] whose interval had no repeat or drop: prediction at the ack matched.
func _check_reconcile(client: NetClient, id: int, t0: int, t1: int, who: String) -> void:
	var p: NetServer.Peer = S.server.peers[id]
	var checked := 0
	var bad := 0
	var prev_tick := -1
	for e: Array in client.reconcile_log:
		var t: int = e[0]
		if t <= t0 or t > t1:
			prev_tick = t
			continue
		var clean := prev_tick >= 0
		for r: int in p.repeated_at + p.dropped_at:
			if r > prev_tick and r <= t:
				clean = false
		prev_tick = t
		if not clean:
			continue
		checked += 1
		if not e[2]:
			bad += 1
			print("  %s snapshot %d ack %d: prediction off by %.4f px" % [who, t, e[1], e[3]])
	check(checked >= 10 and bad == 0, "%s: prediction at the acked seq equals the server's within 0.01 px (%d snapshots checked, %d off)"
		% [who, checked, bad])


## Worst second difference (px per tick^2) of `id`'s server history over server ticks lo-1 .. hi+1, or -1.0 (and a
## printed reason) when that history is missing: a check that cannot be evaluated must fail, not fall back to a bound.
func _max_accel(id: int, lo: int, hi: int) -> float:
	var worst := 0.0
	var peer: NetServer.Peer = S.server.peers[id]
	for t in range(lo, hi + 1):
		if not (peer.history.has(t - 1) and peer.history.has(t) and peer.history.has(t + 1)):
			print("  _max_accel: no server history around tick %d for peer %d" % [t, id])
			return -1.0
		var d2: Vector2 = peer.history[t + 1] - peer.history[t] * 2.0 + peer.history[t - 1]
		worst = maxf(worst, d2.length())
	return worst


## T1(d): each client tick in [c0, c1], the viewer's puppet of `id` is within 1 px of the server's history at the
## server tick it rendered. The puppet lerps between the snapshots around its render tick. When those arrived on time
## (consecutive snapshot ticks SNAPSHOT_EVERY apart in the viewer's reconcile_log) the bound stays 1 px. Only where the
## log shows a snapshot was skipped or dropped (a wider bracket of g ticks) is it loosened to what a chord of g ticks can
## deviate from a curved path: 1 px or accel * g^2 / 8, whichever is larger. Ticks with no bracket in the log stay at 1 px.
func _check_puppet_path(viewer: NetClient, id: int, c0: int, c1: int, who: String) -> void:
	var snap_ticks: Array[int] = []
	for e: Array in viewer.reconcile_log:
		snap_ticks.append(e[0])
	var checked := 0
	var loosened := 0
	var worst_over := 0.0 # worst (error - bound) over all ticks; <= 0 passes
	var worst := 0.0
	var no_history := false
	for e: Array in viewer.render_log:
		if e[0] < c0 or e[0] > c1 or not (e[2] as Dictionary).has(id):
			continue
		var truth: Variant = S.server.position_at(id, e[1])
		if truth == null:
			continue
		checked += 1
		var bound := 1.0
		for i in range(snap_ticks.size() - 1):
			var lo: int = snap_ticks[i]
			var hi: int = snap_ticks[i + 1]
			if e[1] >= lo and e[1] < hi:
				if hi - lo > NetServer.SNAPSHOT_EVERY:
					var accel := _max_accel(id, lo, hi)
					if accel < 0.0:
						no_history = true
					else:
						bound = maxf(1.0, accel * (hi - lo) * (hi - lo) / 8.0 + 0.01)
						loosened += 1
				break
		var err := (e[2][id] as Vector2).distance_to(truth)
		worst = maxf(worst, err)
		worst_over = maxf(worst_over, err - bound)
	check(checked >= 30 and worst_over <= 0.0 and not no_history,
		"%s: puppet within 1 px of the server's history at its render tick, wider only across a skipped snapshot (%d ticks, %d loosened, worst %.3f px, over bound by %.3f)"
		% [who, checked, loosened, worst, worst_over])


func scenario_two_clients_see_each_other() -> void:
	print("-- two_clients_see_each_other")
	var srv_a0 := _server_pos(a_id)
	var pred_a0 := A.client.local.global_position
	var starved_b0 := B.client.starved_ticks
	var starved_a0 := A.client.starved_ticks
	var stall_b0 := _stalled(B.client)
	var stall_a0 := _stalled(A.client)
	await physics_frame
	var first_seq := A.client.seq + 1
	var run_tick0 := S.server.tick
	var b_c0 := B.client.client_tick
	A.client.input_override = _frame(0, 1.0)
	await physics_frame
	check(A.client.local.global_position.x > pred_a0.x and A.client.last_ack < first_seq,
		"(a) A's prediction moves right on the first tick, before any snapshot acks it (ack %d < seq %d)"
		% [A.client.last_ack, first_seq])
	await _ticks(39)
	A.client.input_override = _frame(0)
	var run_tick1 := S.server.tick
	var b_c1 := B.client.client_tick
	await _ticks(8)
	_check_reconcile(A.client, a_id, run_tick0, run_tick1 + 6, "(c) A")
	await _ticks(52) # N = 60 frames after A stopped
	check(_server_pos(a_id).x - srv_a0.x >= 40.0, "(b) the server's A moved %.1f px right (>= 40)" % (_server_pos(a_id).x - srv_a0.x))
	_check_puppet_path(B.client, a_id, b_c0, b_c1, "(d) B sees A")
	# Starving is allowed only on ticks the log shows no snapshot arrived for 6+ ticks (a real stall under load): 0 otherwise.
	check(B.client.starved_ticks - starved_b0 <= _stalled(B.client) - stall_b0, "(d) B's starved ticks during the move: %d (stalled ticks %d)"
		% [B.client.starved_ticks - starved_b0, _stalled(B.client) - stall_b0])
	var b_sees_a: Vector2 = B.client.puppets[a_id].global_position
	check(b_sees_a.distance_to(_server_pos(a_id)) <= 1.0, "(e) 60 frames after A stops, B sees A within 1.0 px (%.3f)"
		% b_sees_a.distance_to(_server_pos(a_id)))
	check(A.client.local.global_position.distance_to(_server_pos(a_id)) <= 0.5,
		"(e) A's prediction within 0.5 px of the server's A (%.3f)" % A.client.local.global_position.distance_to(_server_pos(a_id)))

	# (f) the other way: B moves left while A is idle.
	var srv_b0 := _server_pos(b_id)
	run_tick0 = S.server.tick
	var a_c0 := A.client.client_tick
	B.client.input_override = _frame(0, -1.0)
	await _ticks(40)
	B.client.input_override = _frame(0)
	run_tick1 = S.server.tick
	var a_c1 := A.client.client_tick
	await _ticks(60)
	check(srv_b0.x - _server_pos(b_id).x >= 40.0, "(f) the server's B moved %.1f px left (>= 40)" % (srv_b0.x - _server_pos(b_id).x))
	_check_reconcile(B.client, b_id, run_tick0, run_tick1 + 6, "(f) B")
	_check_puppet_path(A.client, b_id, a_c0, a_c1, "(f) A sees B")
	check(A.client.starved_ticks - starved_a0 <= _stalled(A.client) - stall_a0, "(f) A's starved ticks: %d (stalled ticks %d)"
		% [A.client.starved_ticks - starved_a0, _stalled(A.client) - stall_a0])
	var a_sees_b: Vector2 = A.client.puppets[b_id].global_position
	check(a_sees_b.distance_to(_server_pos(b_id)) <= 1.0, "(f) 60 frames after B stops, A sees B within 1.0 px (%.3f)"
		% a_sees_b.distance_to(_server_pos(b_id)))
	check(B.client.local.global_position.distance_to(_server_pos(b_id)) <= 0.5,
		"(f) B's prediction within 0.5 px of the server's B (%.3f)" % B.client.local.global_position.distance_to(_server_pos(b_id)))

	# (g) B3: no mobs or projectiles on the server. Since #267 (S5) the server spawns the level's crates and vault
	# crates as offline, and since #267 D2 its doors and vault door: those are its only containers and doors here.
	var found := []
	var crates := 0
	var doors := 0
	for n in S.find_children("*", "", true, false):
		if n is LootContainer and (n as LootContainer).kind == LootContainer.Kind.CRATE and n.get_parent() == S.level:
			crates += 1
		elif n is Door and S.doors.has(n) and n.get_parent() == S.level:
			doors += 1
		elif n is Mob or n is LootContainer or n is Door or n is Projectile:
			found.append(n.name)
	var want_doors := S.level.door_spawns.size() + (1 if S.level.has_vault() else 0)
	check(found.is_empty() and crates == S.level.crate_spawns.size() + S.level.vault_crate_spawns.size()
		and doors == want_doors and S.doors.size() == want_doors,
		"(g) the server raid has no Mob or Projectile; its only containers are the level's %d crates and its only doors the level's %d (%s)"
		% [crates, doors, found])


func scenario_forged_position_ignored() -> void:
	print("-- forged_position_ignored")
	B.client.pause_sending = true
	await _ticks(6) # in-flight packets land
	var sp: NetServer.Peer = S.server.peers[b_id]
	var seq := sp.highest_received + 1
	var b0 := _server_pos(b_id)
	var a_view_b0: Vector2 = A.client.puppets[b_id].global_position
	var rejected0 := S.server.rejected
	# (1) four malformed packets
	B._net_input.rpc_id(1, [seq, 0.0, 0.0, 0, 0.0, 9999.0, 0.0])
	B._net_input.rpc_id(1, [[seq, 0.0, 0.0, 0, 0.0, 9999.0, 0.0]])
	B._net_input.rpc_id(1, {"position": Vector2(9999, 0)})
	var nine := []
	for i in 9:
		nine.append(_frame(seq + i).encode_v3())
	B._net_input.rpc_id(1, nine)
	# (2) B calls the snapshot RPC on the server with its own state at x = 9999
	var forged := sp.avatar.get_move_state()
	forged[0] = Vector2(9999, b0.y)
	B._net_snapshot.rpc_id(1, [S.server.tick, sp.ack, forged, [], OWN_COMBAT])
	# (3) B tries to send A a snapshot putting B at x = 9999 (relay is off)
	var entry := sp.avatar.puppet_entry(b_id)
	entry[1] = Vector2(9999, b0.y)
	B._net_snapshot.rpc_id(a_id, [S.server.tick + 1, 0, A.client.local.get_move_state(), [entry], OWN_COMBAT])
	var worst_view := 0.0
	for i in 30:
		await physics_frame
		worst_view = maxf(worst_view, (A.client.puppets[b_id] as Player).global_position.distance_to(a_view_b0))
	check(_server_pos(b_id).distance_to(b0) <= 0.01, "(1)-(3) the server's B stays at its spawn (moved %.4f px)"
		% _server_pos(b_id).distance_to(b0))
	check(worst_view <= 0.01, "(1)-(3) A's puppet of B never moves (worst %.4f px)" % worst_view)
	check(S.server.rejected - rejected0 == 4, "(1) exactly 4 malformed packets rejected (%d)" % (S.server.rejected - rejected0))
	check((S.multiplayer as SceneMultiplayer).server_relay == false and (A.multiplayer as SceneMultiplayer).server_relay == false
		and (B.multiplayer as SceneMultiplayer).server_relay == false, "server_relay is off on every peer")

	# (4) move_x = 50 frames (one per tick for 30 ticks), then idle frames: no faster than run_speed. Unclamped,
	# the target speed would be 50x and B would keep accelerating (about 175 px in 30 ticks).
	var b1 := _server_pos(b_id)
	var ticks := 0
	for i in 40:
		B._net_input.rpc_id(1, [[seq, 50 if i < 30 else 0, 0.0, 0, 0.0, 0]])
		seq += 1
		await physics_frame
		ticks += 1
	var moved := _server_pos(b_id).distance_to(b1)
	var bound := sp.avatar.run_speed * ticks / 60.0 + 1.0
	check(moved > 30.0 and moved <= bound, "(4) move_x = 50 for 30 ticks moves B %.2f px in %d ticks (<= %.1f)" % [moved, ticks, bound])

	# (5) 8 valid move_x = 1 frames in one packet in one tick, vs a control avatar fed the same frames one per tick.
	await _ticks(20)
	var control := S._spawn_avatar(9001, Player.NetRole.SERVER)
	control.global_position = _server_pos(b_id)
	S.server.add_peer(9001, control, false)
	await _ticks(10)
	var b2 := _server_pos(b_id)
	var c2 := control.global_position
	var burst := []
	for i in 8:
		burst.append(_frame(seq + i, 1.0).encode_v3())
	B._net_input.rpc_id(1, burst)
	var idle_seq := seq + 8
	for i in 8:
		S.server.receive(9001, [_frame(i + 1, 1.0).encode_v3()]) # the control peer counts its own seq from 1 (the jump cap)
		await physics_frame
	S.server.receive(9001, [_frame(9).encode_v3()])
	B._net_input.rpc_id(1, [_frame(idle_seq).encode_v3()])
	await _ticks(30)
	var d_burst := _server_pos(b_id).x - b2.x
	var d_control := control.global_position.x - c2.x
	check(d_control > 10.0 and absf(d_burst - d_control) <= 2.2,
		"(5) an 8-frame burst moves B %.2f px, the one-per-tick control %.2f px (within 2.2)" % [d_burst, d_control])
	S.server.remove_peer(9001)
	control.queue_free()
	B.client.pause_sending = false


## #197 hardening against a real server: cases 1, 4 and 5.
func scenario_hardening() -> void:
	print("-- hardening")
	# Case 1: a client with another protocol version is refused by the SERVER before it gets an avatar or snapshots.
	await _ticks(2) # the control avatar freed at the end of the previous scenario is gone
	var peers0 := S.server.peers.size()
	var avatars0 := S.avatars_node.get_child_count()
	_c = _branch("C")
	_c.set(&"hello_version", 999) # a stale client: the server's own check must catch it
	check(_c.start_client("127.0.0.1", H.port) == OK, "(1) the stale-version client starts")
	await _wait(func() -> bool: return _c.connected, "the stale-version client to connect")
	await _ticks(45)
	check(S.server.peers.size() == peers0 and S.avatars_node.get_child_count() == avatars0,
		"(1) the server spawned no avatar for the mismatched version (peers %d, avatars %d)"
		% [S.server.peers.size(), S.avatars_node.get_child_count()])
	check(_c.client == null, "(1) the mismatched client never got raid_info")
	var c_status: int = _c.multiplayer.multiplayer_peer.get_connection_status() if _c.multiplayer.multiplayer_peer != null else MultiplayerPeer.CONNECTION_DISCONNECTED # a rejected client closes its own side (#156)
	check(c_status != MultiplayerPeer.CONNECTION_CONNECTED, "(1) the server disconnected the mismatched client (status %d)" % c_status)
	check(S.server.peers.has(a_id) and S.server.peers.has(b_id) and A.client != null and B.client != null,
		"(1) the matching clients are unaffected")

	# Case 4: a duplicate raid_info is a no-op.
	var info := [NetRaid.PROTOCOL_VERSION, S.level.layout_seed, a_id, S.server.tick, S.level.room_ids, ""]
	var client0 := A.client
	var level0 := A.level
	var avatars_node0 := A.avatars_node
	var children0 := A.get_child_count()
	var avatars_children0 := A.avatars_node.get_child_count()
	A._on_raid_info(info)
	check(A.client == client0 and A.level == level0 and A.avatars_node == avatars_node0 and A.get_child_count() == children0
		and A.avatars_node.get_child_count() == avatars_children0 and A.my_id == a_id,
		"(4) a duplicate raid_info builds no second level or avatar")
	# Case 4: raid_info is type- and shape-checked; a bad one is refused cleanly (no level, no client, no crash).
	_d = _branch("D")
	_d.mode = NetLaunch.Mode.CLIENT
	var ids: PackedStringArray = S.level.room_ids
	var bad := [
		"not an array", [], [1], [NetRaid.PROTOCOL_VERSION, S.level.layout_seed, 7, 0, ids],
		[NetRaid.PROTOCOL_VERSION, S.level.layout_seed, "7", 0, ids, ""],
		[NetRaid.PROTOCOL_VERSION, 4242.0, 7, 0, ids, ""],
		[NetRaid.PROTOCOL_VERSION, S.level.layout_seed, 7, null, ids, ""],
		[NetRaid.PROTOCOL_VERSION, S.level.layout_seed, 7, 0, [1, 2], ""],
		[NetRaid.PROTOCOL_VERSION, S.level.layout_seed, 7, 0, ids, 5],
		# #411: a 7-element raid_info (no avoid list), an avoid list over the cap, and one holding non-room-id strings.
		[NetRaid.PROTOCOL_VERSION, S.level.layout_seed, 7, 0, ids, "", 12.5],
		[NetRaid.PROTOCOL_VERSION, S.level.layout_seed, 7, 0, ids, "", 12.5, _fake_room_ids(ProfileStore.MAX_AVOID_ROOMS + 1)],
		[NetRaid.PROTOCOL_VERSION, S.level.layout_seed, 7, 0, ids, "", 12.5, ["../escape"]],
		[NetRaid.PROTOCOL_VERSION, S.level.layout_seed, 7, 0, ids, "", 12.5, ["ok_room", ""]],
		[NetRaid.PROTOCOL_VERSION, S.level.layout_seed, 7, 0, ids, "", 12.5, ["x".repeat(40)]],
	]
	for i in bad.size():
		_d._on_raid_info(bad[i])
		check(_d.client == null and _d.level == null, "(4) malformed raid_info #%d is refused without building anything" % i)
		_d.client = null
		_d.level = null

	# Case 5: a puppet survives one snapshot that lacks it, and is the same node afterwards (no flicker).
	var pup: Player = A.client.puppets.get(b_id)
	var good_state: Array = A.client.local.get_move_state()
	var own: Array = A.client.predicted.get(A.client.last_ack, good_state)
	A.client.store_snapshot([A.client.newest_tick + 1, A.client.last_ack, own, [], OWN_COMBAT])
	await _ticks(2)
	check(A.client.puppets.get(b_id) == pup and is_instance_valid(pup) and not pup.is_queued_for_deletion(),
		"(5) the puppet survives one snapshot without it")
	await _ticks(12)
	check(A.client.puppets.get(b_id) == pup, "(5) the same puppet node is still there once real snapshots list it again")

	# Case 4: a malformed snapshot is rejected by the client (and never stored).
	var seen0 := A.client.snapshots_seen
	var tick_bad := A.client.newest_tick + 1
	var bad_snaps := [
		[tick_bad, 0, good_state, [[1, "x"]], OWN_COMBAT], [tick_bad, 0, [], [], OWN_COMBAT],
		[tick_bad, 0, good_state, [[b_id, Vector2.ZERO, 1, 1, 1.0, 0.0, true, true, true]], OWN_COMBAT],
		[tick_bad, 0, [Vector2(NAN, 0), Vector2.ZERO, false, false, 0.0, false, 0.0, 0.0, 0.0, false, 0.0, false, 0.0], [], OWN_COMBAT],
		[tick_bad, 0, good_state, []], # protocol 5: the combat own-state is required
		[tick_bad, 0, good_state, [], [100.0, 12.0, false, 0.0, 0, true, 1.0, 0.0, false]], # ammo must be an int
		[tick_bad, 0, good_state, [], [NAN, 12, false, 0.0, 0, true, 1.0, 0.0, false]], # HP must be finite
		[tick_bad, 0, good_state, [], [100.0, 12, false, 0.0, 0]], # five fields: too short (protocol 23 wants nine)
	]
	var all_rejected := true
	for s in bad_snaps:
		all_rejected = all_rejected and A.client.call(&"store_snapshot", s) == false
	check(all_rejected and A.client.snapshots_seen == seen0, "(4) malformed snapshots are rejected and not stored")

	# Q23 (#268, reconnect #363): a peer that leaves mid-raid leaves its avatar standing in the raid, so A keeps drawing it.
	B.set_physics_process(false)
	B.set_process(false)
	B.multiplayer.multiplayer_peer.close()
	await _wait(func() -> bool: return S.server.peers.has(b_id) and (S.server.peers[b_id] as NetServer.Peer).disconnected,
		"the server to see B's disconnect", 5.0)
	for i in 30:
		await physics_frame
	check(A.client.puppets.has(b_id) and S.server.peers.has(b_id),
		"(5) a peer that disconnects mid-raid keeps its avatar in the raid (#268, Q23): A still draws it")


func _cleanup() -> void:
	if physics_frame.is_connected(_sample_stalls):
		physics_frame.disconnect(_sample_stalls)
	_remove_seeded(_seeded)
	H.cleanup() # A, B, S, _c and _d are harness branches
	for vp in _branches:
		if is_instance_valid(vp):
			vp.queue_free()
	_branches.clear()


## `n` distinct room-id-shaped strings (#411).
func _fake_room_ids(n: int) -> PackedStringArray:
	var out := PackedStringArray()
	for i in n:
		out.append("room_%d" % i)
	return out
