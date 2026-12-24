extends SceneTree
## The instance link and director-mode admission (#800, plan 81 C2; design.md "Networking", "Director-mode admission").
## Run: godot --headless --path . -s tests/test_director_link.gd
## In process on tests/net_harness.gd: raid servers and clients over real ENet, a real InstanceDirector and DirectorLink
## over real TCP, a fake InstanceLauncher (the servers are started here, on the port the director chose). The last
## scenarios run real child processes. Long gaps use an injected monotonic clock.
##
## Checks are tagged with the acceptance criterion (C2.x) or the execution plan's decision (P1-P7) they prove.

const NetHarness := preload("res://tests/net_harness.gd")
const WATCHDOG_SEC := 280.0
const POOL := "derelict_a"
const RAID_SEC := 1200.0

var H: NetHarness
var _dir_root := "user://test_director_link_%d" % OS.get_process_id()
var _rigs: Array = []
var _children: Array = [] # [LocalProcessLauncher, pid]
var _results := {} # client branch -> RESULTs received
var _n := 0
var _log := CaptureLog.new()
var _secret := ""
var _outbox_text := ""


class CaptureLog extends Logger:
	var lines := PackedStringArray()
	var _mutex := Mutex.new()

	func _log_message(message: String, _error: bool) -> void:
		_mutex.lock()
		lines.append(message.strip_edges())
		_mutex.unlock()

	func has(part: String, from := 0) -> bool:
		for i in range(from, lines.size()):
			if lines[i].contains(part):
				return true
		return false


class FakeLauncher extends InstanceLauncher:
	var specs: Array[Dictionary] = []
	var dead := {}

	func launch(spec: Dictionary) -> int:
		specs.append(spec)
		return 100 + specs.size()

	func is_running(pid: int) -> bool:
		return not dead.has(pid)

	func exit_code(_pid: int) -> int:
		return 0

	func kill(pid: int) -> void:
		dead[pid] = true


## Keeps the command lines of the real children.
class SpyLauncher extends LocalProcessLauncher:
	var command_lines: Array[String] = []

	func _spawn(args: PackedStringArray) -> int:
		command_lines.append(" ".join(args))
		return super(args)


## One director: InstanceDirector, its DirectorLink and what they said.
class Rig:
	var director: InstanceDirector
	var link: DirectorLink
	var launcher: InstanceLauncher
	var dir: String
	var port := 0
	var running := true ## false: a stalled director (its sockets stay open)
	var offset := 0.0
	var replies := {} # conn -> reply
	var got: Array = [] # [instance id, msg]
	var error := ""
	var _conn := 0

	func _init(p_dir: String, p_launcher: InstanceLauncher, link_port := 0, orphan := 60.0) -> void:
		dir = p_dir
		launcher = p_launcher
		director = InstanceDirector.new(launcher, DirectorRegistry.new(dir))
		director.clock = now
		director.orphan_sec = orphan
		director.reply.connect(func(conn: int, msg: Dictionary) -> void: replies[conn] = msg)
		for attempt in 3:
			director.host_lock_port = randi_range(20000, 45000)
			error = director.start()
			if error == "":
				break
		link = DirectorLink.new(director)
		link.received.connect(func(id: int, msg: Dictionary) -> void: got.append([id, msg]))
		for attempt in 3:
			port = link_port if link_port > 0 else randi_range(20000, 45000)
			error = link.start(port)
			if error == "":
				break

	func now() -> float:
		return Time.get_ticks_msec() / 1000.0 + offset

	func step() -> void:
		if running:
			link.poll()
			director.tick()

	func ask(player_id: String, pool := "derelict_a") -> int:
		_conn += 1
		director.request(_conn, player_id, pool)
		return _conn

	func result(conn: int) -> String:
		var r: Dictionary = replies.get(conn, {})
		return str(r.get("code", r.get("result", "")))

	## The messages of `type` (about `player_id`, when given).
	func of(type: String, player_id := "") -> Array:
		return got.filter(func(e: Array) -> bool:
			return e[1]["type"] == type and (player_id == "" or e[1].get("player_id") == player_id)).map(
					func(e: Array) -> Dictionary: return e[1])

	## The order of the message types about `player_id`.
	func story(player_id: String) -> Array:
		return got.filter(func(e: Array) -> bool: return e[1].get("player_id") == player_id).map(
				func(e: Array) -> String: return e[1]["type"])

	## The link goes down: nothing listens until restore().
	func cut() -> void:
		var ids: Array = link._links.keys()
		link.stop()
		for id: int in ids:
			director.link_closed(id)

	func restore() -> void:
		error = link.start(port)

	func stop() -> void:
		link.stop()
		director.stop()


## A raw socket speaking the link protocol.
class Raw:
	var ch: DirectorLink.Channel
	var got: Array = []

	func _init(port: int) -> void:
		var tcp := StreamPeerTCP.new()
		tcp.connect_to_host("127.0.0.1", port)
		ch = DirectorLink.Channel.new(tcp)

	func read() -> Array:
		got.append_array(ch.read(DirectorLink.MAX_MESSAGE))
		return got

	func connected() -> bool:
		ch.tcp.poll()
		return ch.tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED


## The link's end of an in-memory pipe, for the simulated schedules.
class Pipe extends DirectorLink.Channel:
	var up: Array[Dictionary] = []
	var down: Array[Dictionary] = []

	func _init() -> void:
		super(StreamPeerTCP.new())

	func write(msg: Dictionary) -> void:
		up.append(msg)

	func read(_limit: int) -> Array[Dictionary]:
		var out := down
		down = []
		return out


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	OS.add_logger(_log)
	await process_frame
	for scenario: Callable in [test_units, test_protocol, test_schedules, test_admission, test_open_instance, test_seats,
			test_slow_logins, test_silent_connections, test_stash_full, test_reconnect, test_kick, test_deferred_save,
			test_giver_settles, test_relink_state,
			test_heartbeat, test_restart, test_dropped, test_orphan_save_paths, test_stalls, test_real_processes]:
		var at := Time.get_ticks_msec()
		await scenario.call()
		_teardown()
		print("   (%.1f s)" % ((Time.get_ticks_msec() - at) / 1000.0))
	_check_secret()
	H.cleanup()
	print("director link tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func test_units() -> void:
	print("-- flags, reject codes, save gate, keep_open")
	var cfg := NetLaunch.parse(PackedStringArray(["--server", "--director-link", "24591", "--instance-id", "7",
			"--instance-pool", "derelict_a", "--instance-min-left", "90", "--director-orphan-sec", "3"]), true)
	check(cfg.error == "" and cfg.director_link == 24591 and cfg.instance_id == 7 and cfg.instance_pool == "derelict_a"
			and cfg.instance_min_left == 90.0 and cfg.orphan_sec == 3.0, "flags: the director link flags parse")
	var release := NetLaunch.parse(PackedStringArray(["--server", "--director-link", "24591",
			"--director-orphan-sec", "3"]), false)
	check(release.director_link == 24591 and release.orphan_sec == 0.0, "flags: the orphan hook is debug only")
	check(NetLaunch.parse(PackedStringArray(["--server", "--director-link", "x"]), true).error != "",
			"flags: a bad link port is an error")
	var generic := NetAuth.message_for("nothing")
	check(NetAuth.message_for("no_seat") != generic and NetAuth.message_for("full") != generic, "reject codes")

	var path := _dir_root + "/gate.json"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir_root))
	var store := ProfileStore.new()
	store.dir = _dir_root
	var open := [false]
	store.save_gate = func() -> bool: return open[0]
	var p := store.open("gate")
	p.credits = 5
	check(not p.save() and p.dirty and not FileAccess.file_exists(path), "gate: a shut gate writes nothing, marks dirty")
	p.volatile = true
	check(not p.save() and p.dirty, "gate: the gate comes before volatile")
	p.volatile = false
	check(not FileAccess.file_exists(path + ".tmp"), "gate: no tmp file")
	open[0] = true
	check(p.save() and not p.dirty and Profile.load_profile(path).credits == 5, "gate: an open gate writes, clears dirty")
	check(not p.to_dict().has("save_gate") and not p.to_dict().has("dirty"), "gate: not serialized")
	store.latch()
	check(p.read_only and store.open("other") == null and store.open("gate") == null,
			"latch: cached profiles are read only and nothing opens")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))

	var rules := Raid.new()
	var run := RaidRun.new()
	run.outcome = Raid.Outcome.KIA
	rules.runs.append(run)
	check(rules.is_finished(), "keep_open: off, a raid with every run over is finished")
	rules.keep_open = true
	check(not rules.is_finished(), "keep_open: on, the clock goes on")
	rules.free()


# --- C2.4, P3, P5: the wire --------------------------------------------------

func _hello(spec: Dictionary, extra := {}) -> Dictionary:
	var m := {"type": "hello", "seq": 1, "id": spec["id"], "secret": _secret, "version": DirectorLink.VERSION,
			"port": spec["port"], "pool": spec["pool"], "ready": true, "time_left": RAID_SEC, "live": [], "held": [],
			"connected": 0, "waiting": 0, "accepting": true, "open": [], "seats": [], "played": []}
	m.merge(extra, true)
	return m


func _raw(rig: Rig, bytes: PackedByteArray) -> Raw:
	var raw := Raw.new(rig.port)
	await H.wait(raw.connected, "a raw socket to connect")
	raw.ch.tcp.put_data(bytes)
	return raw


func test_protocol() -> void:
	print("-- the wire")
	var rig := _rig()
	var conn := rig.ask("dev_t_a")
	var spec: Dictionary = (rig.launcher as FakeLauncher).specs[0]
	var huge := PackedByteArray([0, 0, 0, 0])
	huge.encode_u32(0, 70000)
	var junk := PackedByteArray([5, 0, 0, 0, 97, 98, 99, 100, 101])
	var cases := [
		["a wrong secret", _hello(spec, {"secret": "0".repeat(64)})],
		["a wrong version", _hello(spec, {"version": 99})],
		["P5 wrong-typed seats", _hello(spec, {"seats": ["dev_t_x"]})],
		["P5 wrong-typed held", _hello(spec, {"held": [{"player_id": 1, "window_left": 3.0}]})],
		["P5 wrong-typed live", _hello(spec, {"live": "dev_t_a"})],
		["P5 wrong-typed open", _hello(spec, {"open": [1]})],
		["P5 wrong-typed played", _hello(spec, {"played": 3})],
		["a first message that is no hello", {"type": "joined", "player_id": "dev_t_a"}],
		["an oversized message", {"type": "joined", "player_id": "x".repeat(5000)}],
		["an oversized hello", huge],
		["a malformed message", junk],
	]
	for case: Array in cases:
		var raw := await _raw(rig, case[1] if case[1] is PackedByteArray else DirectorLink.Channel.frame(case[1]))
		await H.wait(func() -> bool:
			raw.read()
			return raw.ch.closed, "%s to be refused" % case[0])
		check(raw.got.is_empty() and rig.got.is_empty() and rig.replies.is_empty(),
				"C2.4 %s is refused and changes nothing" % case[0])
	var one := await _raw(rig, DirectorLink.Channel.frame(_hello(spec)))
	await H.wait(func() -> bool: return one.read().size() >= 2, "welcome and seat")
	check(one.got[0]["type"] == "welcome" and int(one.got[0]["seq"]) == 1 and one.got[1]["type"] == "seat"
			and one.got[1]["player_id"] == "dev_t_a", "P3 welcome comes before the seat the hello caused")
	var two := await _raw(rig, DirectorLink.Channel.frame(_hello(spec)))
	await H.wait(func() -> bool:
		one.read()
		return one.ch.closed and not two.read().is_empty(), "the second hello to replace the first socket")
	one.ch.close()
	await _sleep(0.3)
	two.ch.write({"type": "status", "seq": 2, "time_left": RAID_SEC, "live": 0, "held": 0, "connected": 0,
			"waiting": 0, "accepting": true})
	await H.wait(func() -> bool:
		return two.read().any(func(m: Dictionary) -> bool: return m["type"] == "ping" and int(m["seq"]) == 2), "a ping")
	check(not two.ch.closed, "P3 a late close of the replaced socket leaves the new link up")
	two.ch.write({"type": "joined", "player_id": "x".repeat(5000)})
	await H.wait(func() -> bool:
		two.read()
		return two.ch.closed, "the oversized message to close the link")
	check(rig.of("joined").is_empty() and rig.result(rig.ask("dev_t_a")) == "try_again" and conn > 0,
			"C2.4 an oversized message on a live link changes no lock")


# --- C2.7b: clocks and random stalls ------------------------------------------

func test_schedules() -> void:
	print("-- clocks and stalls")
	var reads := []
	for path in ["res://scripts/net/director/director_link.gd", "res://scripts/net/director/instance_link.gd",
			"res://scripts/net/net_instance.gd"]:
		for word in ["unix_time", "datetime", "system_time", "get_date", "get_time_"]:
			if FileAccess.get_file_as_string(path).contains(word):
				reads.append("%s %s" % [path, word])
	check(reads.is_empty(), "C2.7b the link and seat code read no wall clock %s" % [reads])
	var rng := RandomNumberGenerator.new()
	rng.seed = 800
	var released := 0
	var bad := 0
	for n in 200:
		var t := [100.0]
		var clock := func() -> float: return t[0]
		var launcher := FakeLauncher.new()
		var director := InstanceDirector.new(launcher, DirectorRegistry.new(_dir_root.path_join("sim%d" % n)))
		director.clock = clock
		var pipe := Pipe.new()
		director.send.connect(func(_id: int, msg: Dictionary) -> void:
			if msg["type"] == "close":
				pipe.closed = true
			else:
				pipe.down.append(msg))
		director.request(1, "dev_t_a", POOL)
		var link := InstanceLink.new(0, "", 60.0)
		link.clock = clock
		link.echoed_at = t[0]
		link.hello = func() -> Dictionary: return _hello(launcher.specs[0])
		link.message.connect(func(msg: Dictionary) -> void:
			if msg["type"] == "seat":
				link.send({"type": "joined", "player_id": msg["player_id"]}))
		link._channel = pipe
		link._send_hello()
		var stall := [0.0, 0.0] # instance, director: stalled until
		var next_status := 0.0
		for step in 1200:
			t[0] += 0.5
			for side in 2:
				if rng.randf() < 0.01:
					stall[side] = t[0] + rng.randf_range(0.5, 150.0)
			if t[0] >= stall[0]:
				link.tick()
				link._retry_at = INF # this schedule has one socket
				if t[0] >= next_status:
					next_status = t[0] + 1.0
					link.send_status({"time_left": RAID_SEC, "live": 1, "held": 0, "connected": 1, "waiting": 0,
							"accepting": true})
			if t[0] >= stall[1]:
				var up := pipe.up
				pipe.up = []
				for msg in up:
					if msg["type"] == "hello":
						var at := pipe.down.size()
						if director.link_hello(msg):
							pipe.down.insert(at, {"type": "welcome", "seq": msg["seq"]})
					else:
						director.link_message(int(launcher.specs[0]["id"]), msg)
						if msg["type"] == "status":
							pipe.down.append({"type": "ping", "seq": msg["seq"]})
				director.tick()
				if not director._locks.has("dev_t_a"):
					released += 1
					if link.gate_open() or not link.latched:
						bad += 1
					break
	check(released > 50 and bad == 0,
			"C2.7b 200 random stall schedules: the gate latched before every release (%d released, %d bad)"
			% [released, bad])


# --- C2.1, C2.2, C2.5c, C2.4, P4 -----------------------------------------------

func test_admission() -> void:
	print("-- admission, settle, release")
	var a_path := _fixture("dev_t_a", func(p: Profile) -> void: p.loadout.auto_place(_stack(&"rifle")))
	var b_path := _fixture("dev_t_b", func(p: Profile) -> void:
		p.loadout.auto_place(_stack(&"rifle"))
		p.raid_in_progress = true)
	var stop := ProjectSettings.globalize_path(_dir_root.path_join("stop"))
	FileAccess.open(stop, FileAccess.WRITE).store_string("stop")
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a"], {"stop_file": stop, "idle_exit": 0.1, "exit_when_empty": 0.1,
			"restart_when_done": true})
	if s == null:
		return
	var port: int = (rig.launcher as FakeLauncher).specs[0]["port"]
	check(rig.of("seated", "dev_t_a").size() == 1, "C2.1 the director receives seated")
	var filed_b := _text(b_path)
	var b := await _join(s, port, "b")
	check(b.login_error == "no_seat" and s.server.peers.is_empty(),
			"C2.2 no seat (another player's seat is no seat): no_seat and nothing spawned")
	check(_text(b_path) == filed_b and not s.profiles.holds("dev_t_b"),
			"C2.5c a refused hello never opens the profile")
	H.free_branch(b)
	var a := await _join(s, port, "a")
	check(a.client != null, "C2.1 a seated player's hello is admitted")
	await H.wait(func() -> bool: return rig.of("joined", "dev_t_a").size() == 1, "joined")
	check(_log.has("NET: player dev_t_a joined") and _log.has("NET: director link up"), "the instance's log lines")
	a.send_intent(DirectorLink.Channel.frame({"type": "seat", "player_id": "dev_t_b", "ttl": 30.0}))
	a.send_intent(JSON.stringify({"type": "seat", "player_id": "dev_t_b", "ttl": 30.0}).to_utf8_buffer())
	await _sleep(0.3)
	b = await _join(s, port, "b")
	check(b.login_error == "no_seat", "C2.4 a client's forged link message seats nobody")
	H.free_branch(b)
	await _sleep(1.2)
	check(s.requested_exit == -1 and not s.voided and not s.raid_over and s.server.peers.size() == 1,
			"P4 the stop file, idle exit and exit-when-empty flags are ignored")
	_extract(s, "dev_t_a")
	await H.wait(func() -> bool: return rig.of("settled", "dev_t_a").size() == 1, "settled")
	var settled := Time.get_ticks_msec()
	check(rig.result(rig.ask("dev_t_a")) == "try_again", "C2.1 between settled and released a request gets try_again")
	await H.wait(func() -> bool: return rig.of("released", "dev_t_a").size() == 1, "released",
			NetRaid.RESULT_GRACE_SEC + 1.0)
	check(Time.get_ticks_msec() - settled <= 1000.0 * (NetRaid.RESULT_GRACE_SEC + 1.0),
			"C2.1 released within RESULT_GRACE_SEC + 1 s: the connected peer was dropped")
	await H.wait(func() -> bool: return _results.get(a, 0) == 1, "A's RESULT")
	check(rig.story("dev_t_a") == ["seated", "joined", "settled", "released"], "C2.1 seated, joined, settled, released")
	check(not s.profiles.holds("dev_t_a") and s.server.peers.is_empty(), "C2.1 the store no longer holds the id")
	var filed := _text(a_path)
	var item: ItemStack = Profile.load_profile(a_path).stash.items()[0]
	a.send_intent(NetIntent.sell("stash", item.pos))
	await _sleep(0.3)
	check(_text(a_path) == filed, "C2.1 a profile intent after released changes nothing on disk")


# --- C2.5b ----------------------------------------------------------------------

func test_open_instance() -> void:
	print("-- the open instance")
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a"])
	if s == null:
		return
	var spec: Dictionary = (rig.launcher as FakeLauncher).specs[0]
	await _join(s, spec["port"], "a")
	var cb := rig.ask("dev_t_b")
	await H.wait(func() -> bool: return rig.result(cb) == "assigned", "B's seat")
	_extract(s, "dev_t_a")
	await H.wait(func() -> bool: return rig.of("released", "dev_t_a").size() == 1, "A released")
	var left := s.rules.time_left
	await H.ticks(20)
	check(not s.raid_over and s.rules.time_left < left,
			"C2.5b every run over, B seated: the instance stays open and its clock runs")
	var b := await _join(s, spec["port"], "b")
	check(b.client != null and b.client.time_left < left and b.client.time_left > left - 60.0,
			"C2.5b B is admitted with the remaining clock")
	_extract(s, "dev_t_b")
	await H.wait(func() -> bool: return rig.of("released", "dev_t_b").size() == 1, "B released")
	await _sleep(1.2)
	check(not s.raid_over and s.server.peers.is_empty(),
			"C2.5b no run, no profile, no seat and time enough: it stays open")
	var cc := rig.ask("dev_t_c")
	await H.wait(func() -> bool: return rig.result(cc) == "assigned", "C's seat")
	await _join(s, spec["port"], "c")
	s.rules.time_left = 400.0
	await H.ticks(10)
	check(not s.raid_over and _peer(s, "dev_t_c") != null, "C2.5b a newly seated C joins; a live run keeps it open")
	_extract(s, "dev_t_c")
	await H.wait(func() -> bool: return rig.of("finished").size() == 1, "finished")
	check(s.raid_over and s.server.peers.is_empty() and _log.has("NET: raid finished"),
			"C2.5b empty below --instance-min-left: it finishes")
	rig.director.send.emit(spec["id"], {"type": "seat", "player_id": "dev_t_d", "ttl": 30.0})
	await H.wait(func() -> bool: return rig.of("seat_refused", "dev_t_d").size() == 1, "seat_refused")
	check(rig.of("seated", "dev_t_d").is_empty(), "C2.5c a seat after finished gets seat_refused")


# --- C2.2, C2.5c, C2.5d ----------------------------------------------------------

func test_seats() -> void:
	print("-- seats and retire")
	var rig := _rig()
	rig.director.seat_ttl = 1.5
	var s := await _world(rig, ["dev_t_a"])
	if s == null:
		return
	var spec: Dictionary = (rig.launcher as FakeLauncher).specs[0]
	var send := func(msg: Dictionary, answer: String, id := "") -> void:
		var n := rig.of(answer, id).size()
		rig.director.send.emit(spec["id"], msg)
		await H.wait(func() -> bool: return rig.of(answer, id).size() > n, "%s after %s" % [answer, msg["type"]])
	var seat := func(id: String) -> Dictionary: return {"type": "seat", "player_id": id, "ttl": 30.0}
	await _sleep(1.7)
	var a := await _join(s, spec["port"], "a")
	check(a.login_error == "no_seat" and s.server.peers.is_empty(), "C2.2/C2.5c an expired seat admits nobody")
	await send.call(seat.call("dev_t_b"), "seated", "dev_t_b")
	await send.call({"type": "unseat", "player_id": "dev_t_b"}, "unseated", "dev_t_b")
	var b := await _join(s, spec["port"], "b")
	check(b.login_error == "no_seat", "C2.5c unseat removes the seat and is acked")
	s.rules.time_left = 500.0
	await send.call(seat.call("dev_t_c"), "seat_refused", "dev_t_c")
	check(rig.of("seated", "dev_t_c").is_empty(), "C2.5c a seat that would expire below min left is refused")
	s.rules.time_left = RAID_SEC
	await send.call(seat.call("dev_t_c"), "seated", "dev_t_c")
	await send.call({"type": "retire"}, "retire_refused")
	check(not s.raid_over, "C2.5d with a seat, retire is refused and it keeps running")
	await send.call({"type": "unseat", "player_id": "dev_t_c"}, "unseated", "dev_t_c")
	await send.call({"type": "retire"}, "finished")
	check(s.raid_over and _log.has("NET: raid finished (0 runs)"), "C2.5d an idle instance retires with finished")
	await send.call(seat.call("dev_t_d"), "seat_refused", "dev_t_d")
	check(rig.of("seated", "dev_t_d").is_empty(), "C2.5c a seat after a retire is refused")


# --- C2.2b, C2.3 ------------------------------------------------------------------

func test_slow_logins() -> void:
	print("-- slow logins, then a full raid")
	var rig := _rig()
	var validator := StubAuthValidator.new()
	validator.tree = self
	validator.hold = true
	var ids := []
	for i in 4:
		ids.append("steam_7656119800000000%d" % i)
		validator.add(PackedByteArray([1, i]), "7656119800000000%d" % i)
	var conns := ids.map(func(id: String) -> int: return rig.ask(id))
	var spec: Dictionary = (rig.launcher as FakeLauncher).specs[0]
	var s := _server(rig, spec)
	s.auth = validator
	await H.wait(func() -> bool: return conns.all(func(c: int) -> bool: return rig.result(c) == "assigned"), "4 seats")
	var slow: Array[NetRaid] = []
	for i in 4:
		var c := H.branch("P%d" % i)
		c.config["dev_login"] = ""
		c.ticket_provider = func() -> PackedByteArray: return PackedByteArray([1, i])
		check(c.start_client("127.0.0.1", spec["port"]) == OK, "slow client %d starts" % i)
		slow.append(c)
	await H.wait(func() -> bool: return s._validating.size() == 4, "four logins in the Steam check")
	await _sleep(1.2) # the status with waiting = 4 reaches the director
	var fifth := rig.ask("dev_t_e")
	await H.wait(func() -> bool: return rig.result(fifth) == "assigned", "the fifth seat")
	check((rig.launcher as FakeLauncher).specs.size() == 1, "C2.2b the fifth is seated in the same instance")
	await _join(s, spec["port"], "e")
	validator.hold = false
	await H.wait(func() -> bool: return slow.all(func(c: NetRaid) -> bool: return c.client != null), "all four joins")
	check(s.server.peers.size() == 5, "C2.2b all five join")
	for i in 3:
		s.server.add_peer(900 + i, s._spawn_avatar(900 + i, Player.NetRole.SERVER), false)
	rig.director.send.emit(spec["id"], {"type": "seat", "player_id": "dev_t_f", "ttl": 30.0})
	await H.wait(func() -> bool: return rig.of("seated", "dev_t_f").size() == 1, "F's seat")
	var f := await _join(s, spec["port"], "f")
	check(f.login_error == "full" and s.server.peers.size() == 8, "C2.3 8 live runs refuse full even with a seat")


# --- #836 ------------------------------------------------------------------------

func test_silent_connections() -> void:
	print("-- connections that say no hello")
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a"])
	if s == null:
		return
	var port: int = (rig.launcher as FakeLauncher).specs[0]["port"]
	var silent: Array[ENetMultiplayerPeer] = []
	for i in NetRaid.MAX_PEERS:
		silent.append(SmallPackets.join("127.0.0.1", port)[0])
	await H.wait(func() -> bool:
		for p in silent:
			p.poll()
		return s.multiplayer.get_peers().size() == NetRaid.MAX_PEERS, "8 silent connections")
	await _sleep(1.2) # a status sent with them there
	var status: Dictionary = rig.of("status").back()
	check(status["waiting"] == 0.0 and status["connected"] == 0.0,
			"A7 silent connections are not counted in the instance's status (waiting %d)" % status["waiting"])
	var a := await _join(s, port, "a")
	check(a.client != null, "A7 a seated player gets in past them")
	for p in silent:
		p.close()


# --- C2.1b -------------------------------------------------------------------------

## A full stash and two loadout stacks that an extract cannot bank.
func _full_stash(p: Profile) -> void:
	var limit := ItemRegistry.get_def(&"bandage").stack_limit()
	while p.stash.auto_place(_stack(&"bandage", limit)):
		pass
	p.loadout.auto_place(_stack(&"bandage", limit))
	p.loadout.auto_place(_stack(&"bandage", limit))


func test_stash_full() -> void:
	print("-- the stash-full step")
	var a_path := _fixture("dev_t_a", _full_stash)
	var b_path := _fixture("dev_t_b", _full_stash)
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a", "dev_t_b"])
	if s == null:
		return
	s.instance.reconcile_max_sec = 7.0
	var port: int = (rig.launcher as FakeLauncher).specs[0]["port"]
	var a := await _join(s, port, "a")
	await _join(s, port, "b")
	_extract(s, "dev_t_a")
	_extract(s, "dev_t_b")
	await H.wait(func() -> bool: return rig.of("settled").size() == 2, "both settled")
	var settled := Time.get_ticks_msec()
	await _sleep(NetRaid.RESULT_GRACE_SEC + 0.8)
	check(rig.of("released").is_empty() and s.multiplayer.get_peers().size() == 2,
			"C2.1b past RESULT_GRACE_SEC with overflow: still connected, not released")
	s.rules.time_left = 0.0
	await H.ticks(10)
	check(not s.raid_over, "C2.1b the clock running out does not finish an instance with an open profile")
	var p := _peer(s, "dev_t_a").profile
	var filed := _text(a_path)
	var stacks := p.stash.items().size()
	a.send_intent(NetIntent.discard("stash", p.stash.items()[0].pos))
	await H.wait(func() -> bool: return _text(a_path) != filed, "the discard saved")
	check(p.stash.items().size() == stacks - 1, "C2.1b a discard applies and saves")
	filed = _text(a_path)
	a.send_intent(NetIntent.keep("loadout", p.loadout.items()[0].pos))
	await H.wait(func() -> bool: return _text(a_path) != filed, "the keep saved")
	check(p.stash.items().size() == stacks and p.loadout.items().size() == 1, "C2.1b a keep applies and saves")
	var left := Time.get_ticks_msec()
	a.send_intent(NetIntent.leave_overflow())
	await H.wait(func() -> bool: return rig.of("released", "dev_t_a").size() == 1, "A released",
			NetRaid.RESULT_GRACE_SEC + 1.0)
	check(Time.get_ticks_msec() - left <= 1000.0 * (NetRaid.RESULT_GRACE_SEC + 1.0),
			"C2.1b after leave-the-rest it is dropped within RESULT_GRACE_SEC + 1 s")
	check(rig.of("released", "dev_t_b").is_empty() and not s.raid_over, "C2.1b B is still choosing")
	await H.wait(func() -> bool: return rig.of("released", "dev_t_b").size() == 1, "B released at the limit")
	check(Time.get_ticks_msec() - settled >= 6500, "C2.1b a player who does nothing is dropped at RECONCILE_MAX_SEC")
	var next := Profile.load_profile(b_path)
	check(next.overflow_pending, "C2.1b its file still says the choice is pending")
	next.read_only = true
	next.resolve_abandoned_raid()
	check(next.loadout.items().is_empty(), "C2.1b and its next open leaves the overflow behind")
	await H.wait(func() -> bool: return rig.of("finished").size() == 1, "finished after the last release")


# --- C2.1c, C2.1 (Q23) ---------------------------------------------------------------

func test_reconnect() -> void:
	print("-- reconnect")
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a"])
	if s == null:
		return
	var sink := RecordingSink.new()
	s.result_sink = sink
	var spec: Dictionary = (rig.launcher as FakeLauncher).specs[0]
	var a := await _join(s, spec["port"], "a")
	var p := _peer(s, "dev_t_a")
	var avatar := p.avatar
	H.free_branch(a)
	await H.wait(func() -> bool: return rig.of("held", "dev_t_a").size() == 1, "held")
	var window: float = rig.of("held")[0]["window_left"]
	check(window > 115.0 and window <= 120.0, "C2.1c held with a window of about 120 s (%.1f)" % window)
	await H.wait(func() -> bool: return rig.of("status").back()["connected"] == 0.0, "a status")
	check(rig.of("status").back()["held"] == 1.0 and rig.of("status").back()["live"] == 1.0,
			"C2.1c the status counts the held run, which keeps its slot (L3)")
	rig.director.send.emit(spec["id"], {"type": "retire"})
	await H.wait(func() -> bool: return rig.of("retire_refused").size() == 1, "retire_refused")
	check(not s.raid_over, "C2.5d with a live run, retire is refused")
	for i in 7:
		s.server.add_peer(900 + i, s._spawn_avatar(900 + i, Player.NetRole.SERVER), false)
	a = await _join(s, spec["port"], "a")
	check(a.client != null and p.avatar == avatar and not p.disconnected,
			"C2.1c the same login gets the same avatar with no seat, in a full raid")
	await H.wait(func() -> bool: return rig.of("reattached", "dev_t_a").size() == 1, "reattached")
	check(true, "C2.1c the director gets reattached")
	for i in 7:
		var fake := s.server.remove_peer(900 + i)
		fake.queue_free()
	rig.cut()
	await H.wait(func() -> bool: return not s.instance.link.up(), "the link loss")
	H.free_branch(a)
	await H.wait(func() -> bool: return p.disconnected, "the drop")
	a = await _join(s, spec["port"], "a")
	check(a.client != null and p.avatar == avatar, "C2.1c a reconnect works during a link loss")
	H.free_branch(a)
	await H.wait(func() -> bool: return p.disconnected, "the drop")
	p.disconnected_tick -= 121 * Engine.physics_ticks_per_second
	a = await _join(s, spec["port"], "a")
	check(a.login_error == "played", "C2.1c after the window the hello is refused played")
	H.free_branch(a)
	rig.restore()
	await H.wait(func() -> bool: return s.instance.link.up(), "the re-link")
	var n := rig.of("status").size()
	await H.wait(func() -> bool: return rig.of("status").size() > n, "a status")
	check(rig.of("status").back()["live"] == 1.0 and rig.of("status").back()["held"] == 0.0,
			"C2.1c and the run still counts as live")
	s.rules.time_left = 0.05
	await H.wait(func() -> bool: return rig.of("released", "dev_t_a").size() == 1, "released")
	check(sink.outcomes == [Raid.Outcome.KIA] and rig.story("dev_t_a").slice(-2) == ["settled", "released"],
			"C2.1 after a mid-raid disconnect the run ends KIA at the clock, then settled and released")


class RecordingSink extends RaidResultSink:
	var outcomes: Array = []

	func receive(_player_id: String, stats: RaidStats) -> void:
		outcomes.append(stats.outcome)


# --- P2 ------------------------------------------------------------------------------

func test_kick() -> void:
	print("-- kick")
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a"])
	if s == null:
		return
	var spec: Dictionary = (rig.launcher as FakeLauncher).specs[0]
	var a := await _join(s, spec["port"], "a")
	var p := _peer(s, "dev_t_a")
	rig.director.send.emit(spec["id"], {"type": "kick", "player_id": "dev_t_a"})
	await H.wait(func() -> bool: return p.disconnected, "the kick")
	check(p.avatar.is_inside_tree() and _peer(s, "dev_t_a") == p and p.in_raid and s.server.links.is_empty()
			and s.multiplayer.get_peers().is_empty(), "P2 kick disconnects and leaves the avatar held")
	H.free_branch(a)
	a = await _join(s, spec["port"], "a")
	check(a.login_error == "played" and p.disconnected, "P2 a kicked avatar cannot be reattached")
	await _sleep(0.3)
	check(rig.of("held").is_empty(), "P2 no held is sent for it")
	s.rules.time_left = 0.05
	await H.wait(func() -> bool: return rig.of("released", "dev_t_a").size() == 1, "released")
	check(rig.story("dev_t_a") == ["seated", "joined", "settled", "released"], "P2 then settled, then released")


# --- C2.5, C2.5f, P1, P4 ---------------------------------------------------------------

func test_deferred_save() -> void:
	print("-- a link loss: deferred saves")
	var a_path := _fixture("dev_t_a", func(p: Profile) -> void:
		p.loadout.auto_place(_stack(&"rifle"))
		p.pouch.auto_place(_stack(&"medkit")))
	var b_path := _fixture("dev_t_b", func(p: Profile) -> void: p.loadout.auto_place(_stack(&"rifle")))
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a", "dev_t_b"])
	if s == null:
		return
	var port: int = (rig.launcher as FakeLauncher).specs[0]["port"]
	var a := await _join(s, port, "a")
	var b := await _join(s, port, "b")
	await H.wait(func() -> bool: return a.client.own_tick >= 0 and b.client.own_tick >= 0, "both own states")
	var pa := _peer(s, "dev_t_a")
	var pb := _peer(s, "dev_t_b")
	rig.cut()
	await H.wait(func() -> bool: return not s.instance.link.up(), "the link loss")
	check(_log.has("NET: director link lost"), "the lost line")
	var c := await _join(s, port, "c")
	var tick := s.server.tick
	await H.ticks(10)
	check(c.login_error == "no_seat" and s.server.tick > tick and not s.raid_over,
			"C2.5 link down: new hellos are refused and the raid runs on")
	H.free_branch(c)
	var saves := pa.profile.save_count + pb.profile.save_count
	var from := _log.lines.size()
	var filed_a := _text(a_path)
	var filed_b := _text(b_path)
	pb.avatar.global_position = pa.avatar.global_position
	a.send_raid_intent({"action": RaidIntents.BAG, "open": true})
	await H.wait(func() -> bool: return pa.looting.bag_open, "A's bag open")
	var med: ItemStack = pa.pouch.items()[0]
	a.send_raid_intent({"action": RaidIntents.DROP, "item": med.uid, "from": RaidIntents.GRID_POUCH})
	await H.wait(func() -> bool: return pa.pouch.items().is_empty(), "A's drop")
	var pile: LootContainer = pa.looting.last_drop
	b.send_raid_intent({"action": RaidIntents.OPEN, "container": pile.uid})
	await H.wait(func() -> bool: return pb.looting.current == pile, "B's pile")
	b.send_raid_intent({"action": RaidIntents.TRANSFER, "item": med.uid, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return pb.avatar.inventory.count_of(&"medkit") == 1, "B's take")
	# Into B's pouch, so B is in the pouch pass too: a failed write of A's must stop B's, not just B's banking.
	b.send_raid_intent({"action": RaidIntents.CLOSE})
	await H.wait(func() -> bool: return not pb.looting._has_current(), "B's pile closed")
	b.send_raid_intent({"action": RaidIntents.BAG, "open": true})
	await H.wait(func() -> bool: return pb.looting.bag_open, "B's bag open")
	var taken: ItemStack = pb.avatar.inventory.items().filter(func(i: ItemStack) -> bool: return i.def.id == &"medkit")[0]
	b.send_raid_intent({"action": RaidIntents.BAG_MOVE, "item": taken.uid, "from": RaidIntents.GRID_BAG})
	await H.wait(func() -> bool: return pb.pouch.count_of(&"medkit") == 1, "B's pouch")
	check(pa.profile.save_count + pb.profile.save_count == saves and not _log.has("pouch save failed", from),
			"P4 the pouch pass is skipped while the gate is shut, with no warning")
	_extract(s, "dev_t_b")
	await H.ticks(20)
	check(_text(a_path) == filed_a and _text(b_path) == filed_b, "C2.5f a run that extracts writes nothing")
	check(_results.get(b, 0) == 0 and rig.of("settled").is_empty() and s.profiles.holds("dev_t_b")
			and s.multiplayer.get_peers().size() == 2, "C2.5f no RESULT, no settled, the profile stays open")
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(a_path + ".tmp")) # A's save now fails
	var banked := [] # A's medkits on file at each write of B's banked profile
	var inner := pb.profile.save_gate
	pb.profile.save_gate = func() -> bool:
		var ok: bool = inner.call()
		if ok:
			banked.append(Profile.load_profile(a_path).pouch.count_of(&"medkit"))
		return ok
	rig.restore()
	await H.wait(func() -> bool: return s.instance.link.up(), "the re-link")
	await _sleep(0.5)
	check(_text(b_path) == filed_b and banked.is_empty() and _results.get(b, 0) == 0 and rig.of("settled").is_empty(),
			"P1 while A's pouch save fails, B's banking and RESULT stay deferred")
	pb.profile.credits += ExtractZone.SMUGGLER_FEE
	s.rules.pay_smuggler(s.rules.zones[0], pb.profile) # a plain save by a caller that ignores the answer
	check(_text(b_path) == filed_b, "P1 nor is any plain save written until A's pouch is")
	banked.clear()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(a_path + ".tmp"))
	await H.wait(func() -> bool: return rig.of("released", "dev_t_b").size() == 1, "B released")
	check(not banked.is_empty() and banked.all(func(n: int) -> bool: return n == 0),
			"P1 A's file gave the medkit up before B's banked it (%s)" % [banked])
	await H.wait(func() -> bool: return _results.get(b, 0) == 1, "B's RESULT")
	check(rig.story("dev_t_b") == ["seated", "joined", "settled", "released"],
			"C2.5f after the re-link: saved, RESULT, settled, close, released")
	check(Profile.load_profile(a_path).pouch.count_of(&"medkit") == 0
			and Profile.load_profile(b_path).stash.count_of(&"medkit") == 1, "P1 one medkit in two files' worth")
	rig.cut()
	await H.wait(func() -> bool: return not s.instance.link.up(), "a second loss")
	_extract(s, "dev_t_a")
	await H.ticks(5)
	H.free_branch(a)
	await _sleep(0.5)
	check(_peer(s, "dev_t_a") == pa and s.profiles.holds("dev_t_a") and rig.of("released", "dev_t_a").is_empty(),
			"C2.5f a client that leaves while its save is deferred keeps its profile open")
	rig.restore()
	await H.wait(func() -> bool: return rig.of("released", "dev_t_a").size() == 1, "A released")
	check(not Profile.load_profile(a_path).raid_in_progress and rig.story("dev_t_a").slice(-2) == ["settled", "released"]
			and s.server.peers.is_empty(), "C2.5f then it is saved, settled and released")


## P1 with the giver's run over too: its file is put right from the record taken at its result, before the taker banks.
## The giver joins second, so nothing but that order saves it first.
func test_giver_settles() -> void:
	print("-- a link loss: the giver's run ends too")
	var a_path := _fixture("dev_t_a", func(p: Profile) -> void: p.loadout.auto_place(_stack(&"rifle")))
	var b_path := _fixture("dev_t_b", func(p: Profile) -> void:
		p.loadout.auto_place(_stack(&"rifle"))
		p.pouch.auto_place(_stack(&"medkit")))
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a", "dev_t_b"])
	if s == null:
		return
	var port: int = (rig.launcher as FakeLauncher).specs[0]["port"]
	var a := await _join(s, port, "a")
	var b := await _join(s, port, "b")
	await H.wait(func() -> bool: return a.client.own_tick >= 0 and b.client.own_tick >= 0, "both own states")
	var pa := _peer(s, "dev_t_a")
	var pb := _peer(s, "dev_t_b")
	rig.cut()
	await H.wait(func() -> bool: return not s.instance.link.up(), "the link loss")
	pb.avatar.global_position = pa.avatar.global_position
	b.send_raid_intent({"action": RaidIntents.BAG, "open": true})
	await H.wait(func() -> bool: return pb.looting.bag_open, "B's bag open")
	var med: ItemStack = pb.pouch.items()[0]
	b.send_raid_intent({"action": RaidIntents.DROP, "item": med.uid, "from": RaidIntents.GRID_POUCH})
	await H.wait(func() -> bool: return pb.pouch.items().is_empty(), "B's drop")
	var pile: LootContainer = pb.looting.last_drop
	a.send_raid_intent({"action": RaidIntents.OPEN, "container": pile.uid})
	await H.wait(func() -> bool: return pa.looting.current == pile, "A's pile")
	a.send_raid_intent({"action": RaidIntents.TRANSFER, "item": med.uid, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return pa.avatar.inventory.count_of(&"medkit") == 1, "A's take")
	pb.run.end(Raid.Outcome.KIA)
	await H.ticks(3)
	_extract(s, "dev_t_a")
	await H.ticks(5)
	var filed_a := _text(a_path)
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(b_path + ".tmp"))
	var banked := []
	var inner := pa.profile.save_gate
	pa.profile.save_gate = func() -> bool:
		var ok: bool = inner.call()
		if ok:
			banked.append(Profile.load_profile(b_path).pouch.count_of(&"medkit"))
		return ok
	rig.restore()
	await H.wait(func() -> bool: return s.instance.link.up(), "the re-link")
	await _sleep(0.5)
	check(_text(a_path) == filed_a and rig.of("settled").is_empty(),
			"P1 while the settled giver's file cannot be put right, the taker stays deferred")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(b_path + ".tmp"))
	await H.wait(func() -> bool: return rig.of("settled").size() == 2, "both settled")
	check(not banked.is_empty() and banked.all(func(n: int) -> bool: return n == 0),
			"P1 the giver's file gave the medkit up before the taker banked it (%s)" % [banked])
	check(Profile.load_profile(b_path).pouch.count_of(&"medkit") == 0
			and Profile.load_profile(a_path).stash.count_of(&"medkit") == 1, "P1 one medkit")


# --- C2.5: what a re-link carries --------------------------------------------------------

func test_relink_state() -> void:
	print("-- the re-link")
	_fixture("dev_t_b", _full_stash)
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a", "dev_t_b"])
	if s == null:
		return
	var spec: Dictionary = (rig.launcher as FakeLauncher).specs[0]
	var a := await _join(s, spec["port"], "a")
	var b := await _join(s, spec["port"], "b")
	var avatar := _peer(s, "dev_t_a").avatar
	_extract(s, "dev_t_b")
	await H.wait(func() -> bool: return rig.of("settled", "dev_t_b").size() == 1, "B settled, choosing")
	var cc := rig.ask("dev_t_c")
	await H.wait(func() -> bool: return rig.result(cc) == "assigned", "C's seat")
	rig.cut()
	await H.wait(func() -> bool: return not s.instance.link.up(), "the link loss")
	rig.restore()
	rig.running = false # the hello is sent; the welcome is held back
	await H.wait(func() -> bool: return s.instance.link.state == InstanceLink.State.WAITING, "a hello", 4.0)
	H.free_branch(a)
	H.free_branch(b)
	await H.wait(func() -> bool: return s.server.peers.size() == 1 and s.server.links.is_empty(), "both gone")
	var before := rig.got.size()
	rig.running = true
	await H.wait(func() -> bool:
		return rig.of("held", "dev_t_a").size() == 1 and rig.of("released", "dev_t_b").size() == 1,
				"held and released")
	var after: Array = rig.got.slice(before).map(func(e: Array) -> String: return e[1]["type"])
	var hello: Dictionary = rig.of("hello").back()
	check(after[0] == "hello" and after.has("held") and after.has("released"),
			"C2.5 events after the hello and before the welcome arrive in order")
	check(hello["played"].has("dev_t_a") and hello["played"].has("dev_t_b") and hello["live"] == ["dev_t_a"]
			and hello["open"] == ["dev_t_b"] and hello["seats"].size() == 1
			and hello["seats"][0]["player_id"] == "dev_t_c", "C2.5 the hello carries played, live, open and seat ids")
	await H.wait(func() -> bool: return s.instance.link.up(), "the re-link")
	check(_log.has("NET: director link re-linked"), "the re-linked line")
	var ra := rig.ask("dev_t_a")
	check(rig.result(ra) == "assigned" and rig.replies[ra]["port"] == spec["port"],
			"C2.5 the held player is returned to this instance")
	a = await _join(s, spec["port"], "a")
	check(a.client != null and _peer(s, "dev_t_a").avatar == avatar, "C2.5 and can go back in")
	check(rig.result(rig.ask("dev_t_c")) == "try_again", "C2.5 the seated player's lock stands")
	rig.ask("dev_t_b")
	check((rig.launcher as FakeLauncher).specs.size() == 2,
			"C2.5 B's lock was freed by released, and its played set sends it to a new instance")
	H.free_branch(a)
	await H.wait(func() -> bool: return rig.of("held", "dev_t_a").size() == 2, "held again")
	rig.cut()
	await H.wait(func() -> bool: return not s.instance.link.up(), "the link loss")
	var hellos := rig.of("hello").size()
	rig.restore()
	await H.wait(func() -> bool: return rig.of("hello").size() > hellos, "a hello")
	hello = rig.of("hello").back()
	check(hello["held"].size() == 1 and hello["held"][0]["player_id"] == "dev_t_a"
			and hello["held"][0]["window_left"] > 100.0, "C2.5 the hello carries held ids with their window")


# --- C2.5e ----------------------------------------------------------------------------------

func test_heartbeat() -> void:
	print("-- heartbeat")
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a"])
	if s == null:
		return
	var link := s.instance.link
	await _sleep(1.3)
	rig.running = false
	var from := Time.get_ticks_msec()
	await H.wait(func() -> bool: return link.state != InstanceLink.State.LINKED, "the instance's loss", 5.0)
	var took := (Time.get_ticks_msec() - from) / 1000.0
	check(took > 1.5 and took < 3.6, "C2.5e a stalled director: lost 3 s after the last echoed status (%.1f)" % took)
	await H.wait(func() -> bool: return link.state == InstanceLink.State.WAITING, "a retry", 4.0)
	check(true, "C2.5e and it retries")
	rig.running = true
	await H.wait(func() -> bool: return link.up(), "the re-link")
	s.set_physics_process(false)
	await _sleep(3.6)
	var launches := (rig.launcher as FakeLauncher).specs.size()
	rig.ask("dev_t_z")
	check((rig.launcher as FakeLauncher).specs.size() == launches + 1 and rig.link._links.is_empty(),
			"C2.5e a stopped status: the director declares the loss and closes its socket")
	s.set_physics_process(true)
	await H.wait(func() -> bool: return link.up(), "the re-link")


# --- C2.6 -----------------------------------------------------------------------------------

func test_restart() -> void:
	print("-- a director restart")
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a", "dev_t_b"])
	if s == null:
		return
	var spec: Dictionary = (rig.launcher as FakeLauncher).specs[0]
	await _join(s, spec["port"], "a")
	await _join(s, spec["port"], "b")
	_extract(s, "dev_t_b")
	await H.wait(func() -> bool: return rig.of("released", "dev_t_b").size() == 1, "B released")
	var dir := rig.dir
	var port := rig.port
	_drop_rig(rig)
	await _sleep(0.5)
	check(not s.instance.link.up(), "C2.6 the director is gone")
	var again := _rig(dir, null, port)
	var from := Time.get_ticks_msec()
	await H.wait(func() -> bool: return s.instance.link.up(), "the re-link to the new director", 4.0)
	check(Time.get_ticks_msec() - from <= 2500, "C2.6 it re-links within 2 s")
	var launcher := again.launcher as FakeLauncher
	check(again.result(again.ask("dev_t_a")) == "in_raid" and launcher.specs.is_empty(),
			"C2.6 a live player's request gets in_raid")
	var cc := again.ask("dev_t_c")
	await H.wait(func() -> bool: return again.result(cc) == "assigned", "C's seat in the adopted instance")
	check(again.replies[cc]["port"] == spec["port"] and launcher.specs.is_empty(),
			"C2.6 a new player is seated in the adopted instance (ready and clock came with the hello)")
	var c := await _join(s, spec["port"], "c")
	check(c.client != null, "C2.6 and joins it")
	again.ask("dev_t_b")
	check(launcher.specs.size() == 1, "C2.6 the played set came over: B gets a new instance")


# --- C2.6b ------------------------------------------------------------------------------------

func test_dropped() -> void:
	print("-- a dropped instance")
	var rig := _rig("", null, 0, 3.0)
	var s := await _world(rig, ["dev_t_a"], {"orphan_sec": 8.0})
	if s == null:
		return
	await H.wait(func() -> bool: return s.instance.link.up(), "the link")
	rig.cut()
	rig.offset += 20.0
	await H.ticks(5)
	check(not (rig.launcher as FakeLauncher).dead.is_empty(), "C2.6b fixture: the director gave the instance up")
	var from := _log.lines.size()
	rig.restore()
	await _sleep(3.0)
	check(not s.instance.link.up() and rig.of("hello").size() == 1 and not _log.has("director link re-linked", from),
			"C2.6b its later re-link hello is refused")
	await H.wait(func() -> bool: return s.requested_exit == 3, "the orphan end", 10.0)
	check(s.instance.link.latched, "C2.6b and it reaches its orphan end")


# --- C2.7, C2.1c (latched), C2.5f (latched), P4 ----------------------------------------------------

func test_orphan_save_paths() -> void:
	print("-- the orphan end")
	var a_path := _fixture("dev_t_a", func(p: Profile) -> void:
		p.loadout.auto_place(_stack(&"rifle"))
		p.credits = 1000)
	var b_path := _fixture("dev_t_b", _full_stash)
	var c_path := _fixture("dev_t_c", func(p: Profile) -> void: p.loadout.auto_place(_stack(&"rifle")))
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a", "dev_t_b", "dev_t_c"], {"orphan_sec": 3.0})
	if s == null:
		return
	s.instance.reconcile_max_sec = 100.0
	var port: int = (rig.launcher as FakeLauncher).specs[0]["port"]
	var a := await _join(s, port, "a")
	await _join(s, port, "b")
	var c := await _join(s, port, "c")
	_extract(s, "dev_t_b")
	await H.wait(func() -> bool: return rig.of("settled", "dev_t_b").size() == 1, "B settled, choosing")
	var ended := [0]
	s.orphaned.connect(func() -> void: ended[0] += 1)
	await H.ticks(5)
	var filed := [_text(a_path), _text(b_path)]
	var times := [FileAccess.get_modified_time(a_path), FileAccess.get_modified_time(b_path)]
	check(Profile.load_profile(a_path).raid_in_progress, "C2.7 fixture: A's file carries the raid-started mark")
	await _sleep(1.1)
	rig.cut()
	await H.wait(func() -> bool: return s.requested_exit == 3, "the orphan end", 6.0)
	check(ended[0] == 1 and _log.has("NET: director link lost for 3 s; ending without saving")
			and _log.has("NET: exiting with code 3"), "C2.7 the orphan lines and the end signal")
	var pa := _peer(s, "dev_t_a")
	var pb := _peer(s, "dev_t_b")
	_extract(s, "dev_t_a")
	await H.ticks(5)
	s.rules.pay_smuggler(s.rules.zones[0], pa.profile)
	s.server.receive_intent(pb.id, NetIntent.discard("stash", pb.profile.stash.items()[0].pos))
	check(not pa.profile.save() and not pb.profile.save(), "C2.7 every save returns false")
	check([_text(a_path), _text(b_path)] == filed
			and [FileAccess.get_modified_time(a_path), FileAccess.get_modified_time(b_path)] == times,
			"C2.7 extract, pay_smuggler and an intent leave the files' bytes and times unchanged")
	check(s.profiles.open("dev_t_a") == null and s.profiles.open("dev_t_new") == null, "C2.7 nothing opens")
	check(_results.get(a, 0) == 0 and rig.of("settled", "dev_t_a").is_empty(),
			"C2.5f when the gate latches no RESULT is ever sent")
	H.free_branch(c)
	await H.ticks(20)
	c = await _join(s, port, "c")
	check(c.login_error == "no_seat", "C2.1c a reconnect is refused once the gate is latched")
	var filed_c := _text(c_path)
	s.void_raid()
	check(_text(c_path) == filed_c and [_text(a_path), _text(b_path)] == filed,
			"P4 void_raid writes nothing past the gate, the held raider's restore included")


# --- C2.7 stalls, C2.7c ---------------------------------------------------------------------------

## End `player_id`'s run and settle it in this very frame.
func _settle_now(s: NetRaid, player_id: String) -> void:
	_extract(s, player_id)
	s._tick_rules(0.0)


func test_stalls() -> void:
	print("-- stalls and re-links")
	var path := _fixture("dev_t_a", func(p: Profile) -> void: p.loadout.auto_place(_stack(&"rifle")))
	var rig := _rig()
	var s := await _world(rig, ["dev_t_a"])
	if s == null:
		return
	await _join(s, (rig.launcher as FakeLauncher).specs[0]["port"], "a")
	await H.wait(func() -> bool: return s.instance.link.up(), "the link")
	var filed := _text(path)
	s.set_physics_process(false)
	s.instance.link.echoed_at -= 70.0
	_settle_now(s, "dev_t_a")
	check(_text(path) == filed and s.instance.link.latched,
			"C2.7 a stall: the save itself finds the gate latched, before any link code runs")
	_teardown()

	path = _fixture("dev_t_a", func(p: Profile) -> void: p.loadout.auto_place(_stack(&"rifle")))
	rig = _rig()
	s = await _world(rig, ["dev_t_a"])
	await _join(s, (rig.launcher as FakeLauncher).specs[0]["port"], "a")
	await H.wait(func() -> bool: return s.instance.link.up(), "the link")
	filed = _text(path)
	var link := s.instance.link
	s.set_physics_process(false)
	link.send_status({"time_left": s.rules.time_left, "live": 1, "held": 0, "connected": 1, "waiting": 0,
			"accepting": true})
	await H.ticks(4) # the director answers into the socket
	rig.running = false
	OS.delay_msec(3300)
	check(link._channel.tcp.get_available_bytes() > 0, "C2.7 fixture: pings are waiting in the buffer")
	link.orphan_sec = 100.0
	link.tick()
	check(link.orphan_age() >= 3.3 and not link.gate_open(),
			"C2.7 buffered pings echo old numbers: the age stays past the stall (%.1f)" % link.orphan_age())
	link.orphan_sec = 3.0
	s.instance.tick()
	_settle_now(s, "dev_t_a")
	check(link.latched and _text(path) == filed, "C2.7 the gate stays latched and a settle does not save")
	_teardown()

	path = _fixture("dev_t_a", func(p: Profile) -> void: p.loadout.auto_place(_stack(&"rifle")))
	rig = _rig()
	rig.ask("dev_t_a")
	var spec: Dictionary = (rig.launcher as FakeLauncher).specs[0]
	rig.cut()
	s = _server(rig, spec)
	link = s.instance.link
	var offset := [0.0]
	link.clock = func() -> float: return Time.get_ticks_msec() / 1000.0 + offset[0]
	offset[0] = 5.0
	rig.restore()
	await H.wait(func() -> bool: return link.up(), "a first link 5 s after the start")
	check(await _stays_up(link, offset), "C2.7c a late first link stays linked for 10 s more")
	rig.cut()
	await H.wait(func() -> bool: return not link.up(), "the link loss")
	offset[0] += 10.0
	rig.offset += 10.0
	rig.restore()
	await H.wait(func() -> bool: return link.up(), "a re-link 10 s after the loss", 4.0)
	check(await _stays_up(link, offset), "C2.7c a re-link after a gap stays linked for 10 s more")
	var seat := rig.ask("dev_t_a")
	if rig.result(seat) != "assigned": # the first request's seat or lock is still there
		rig.director.send.emit(spec["id"], {"type": "seat", "player_id": "dev_t_a", "ttl": 30.0})
	await H.ticks(10)
	await _join(s, spec["port"], "a")
	filed = _text(path)
	rig.cut()
	await H.wait(func() -> bool: return not link.up(), "the link loss")
	s.set_physics_process(false)
	rig.restore()
	offset[0] += 3.0
	await H.wait(func() -> bool:
		link.tick()
		return link.state == InstanceLink.State.WAITING, "a hello", 4.0)
	await H.ticks(4)
	check(link._channel.tcp.get_available_bytes() > 0, "C2.7c fixture: a welcome is waiting in the buffer")
	offset[0] += 70.0
	s.instance.tick()
	_settle_now(s, "dev_t_a")
	check(link.latched and _text(path) == filed,
			"C2.7c a welcome read after a stall past ORPHAN_SEC leaves the gate latched: no save")


## Ten simulated seconds in half-second steps.
func _stays_up(link: InstanceLink, offset: Array) -> bool:
	for i in 20:
		offset[0] += 0.5
		await H.ticks(5)
		if link.state != InstanceLink.State.LINKED:
			return false
	return true


# --- C2.5d, C2.7, P7, C2.8 with real processes ------------------------------------------------------

func test_real_processes() -> void:
	print("-- real processes")
	var launcher := SpyLauncher.new()
	launcher.first_port = randi_range(20000, 44000)
	launcher.last_port = launcher.first_port + 30
	var rig := _rig("", launcher)
	launcher.link_port = rig.port
	launcher.log_dir = rig.director.registry.dir.path_join("logs")
	launcher.extra_args = PackedStringArray(["--allow-dev-login", "--director-orphan-sec", "3",
			"--net-restart-when-done"])
	rig.director.seat_ttl = 3.0
	var conn := rig.ask("dev_t_r")
	var pid: int = launcher._children.keys()[0]
	_children.append([launcher, pid])
	if not await H.wait(func() -> bool: return rig.result(conn) == "assigned", "a real child to seat R", 40.0):
		return
	var line := launcher.command_lines[0]
	check(line.contains("--director-link %d " % rig.port) and line.contains("--instance-id 1 ")
			and line.contains("--instance-pool %s " % POOL) and line.contains("--instance-min-left")
			and line.contains("--log-file ") and line.contains("instance_1.log"), "P7 the child's flags and log file")
	check(not line.contains(_secret), "C2.8 the secret is not on the command line")
	rig.director.send.emit(1, {"type": "retire"})
	await H.wait(func() -> bool: return rig.of("retire_refused").size() == 1, "retire_refused from the child")
	check(launcher.is_running(pid), "C2.5d a real instance with a seat keeps running")
	await _sleep(3.2)
	rig.director.send.emit(1, {"type": "retire"})
	await H.wait(func() -> bool: return not launcher.is_running(pid), "the retired child to exit", 15.0)
	var text := _text(launcher.log_dir.path_join("instance_1.log"))
	check(rig.of("finished").size() == 1 and text.contains("NET: raid finished") and launcher.exit_code(pid) == 0,
			"C2.5d an idle real instance: finished, the line, exit 0, not 75 (P4) (%d)" % launcher.exit_code(pid))
	check(text.contains("NET: director link up"), "the real instance's link line")

	rig.director.seat_ttl = 30.0
	var who := "c%d" % OS.get_process_id()
	var second := rig.ask("dev_t_" + who)
	var other: int = launcher._children.keys().back()
	_children.append([launcher, other])
	if not await H.wait(func() -> bool: return rig.result(second) == "assigned", "a second child", 40.0):
		return
	var c := H.branch(who)
	c.start_client("127.0.0.1", rig.replies[second]["port"])
	await H.wait(func() -> bool: return c.client != null and rig.of("joined", "dev_t_" + who).size() == 1,
			"the join to the real child", 15.0)
	await _sleep(1.0)
	var path := "user://server_profiles/dev_t_%s.json" % who
	var filed := _text(path)
	rig.cut()
	await H.wait(func() -> bool: return not launcher.is_running(other), "the orphaned child to exit", 15.0)
	text = _text(launcher.log_dir.path_join("instance_2.log"))
	check(launcher.exit_code(other) == 3, "C2.7 the orphaned real instance exits 3 (%d)" % launcher.exit_code(other))
	check(text.contains("NET: director link lost for 3 s; ending without saving")
			and text.contains("NET: exiting with code 3"), "C2.7 and prints the orphan lines")
	check(not filed.is_empty() and _text(path) == filed and Profile.load_profile(path).raid_in_progress,
			"C2.7 the profile file is unchanged and still carries the raid-started mark")


# --- helpers ------------------------------------------------------------------

func _rig(dir := "", launcher: InstanceLauncher = null, link_port := 0, orphan := 60.0) -> Rig:
	_n += 1
	if dir == "":
		dir = _dir_root.path_join("director%d" % _n)
	if launcher == null:
		launcher = FakeLauncher.new()
		launcher.first_port = randi_range(20000, 44000)
		launcher.last_port = launcher.first_port + 30
	var rig := Rig.new(dir, launcher, link_port, orphan)
	_rigs.append(rig)
	physics_frame.connect(rig.step)
	if rig.error != "":
		check(false, "rig: %s" % rig.error)
	_secret = OS.get_environment(DirectorLink.SECRET_ENV)
	return rig


func _drop_rig(rig: Rig) -> void:
	physics_frame.disconnect(rig.step)
	rig.stop()
	_rigs.erase(rig)


func _teardown() -> void:
	for rig: Rig in _rigs.duplicate():
		_drop_rig(rig)
	for raid: NetRaid in H.raids:
		if raid.server != null:
			for p: NetServer.Peer in raid.server.peers.values():
				for entry: Array in p.outbox:
					_outbox_text += var_to_str(entry[2])
	for raid: NetRaid in H.raids.duplicate():
		H.free_branch(raid)
	for child: Array in _children:
		child[0].kill(child[1])
	_results.clear()
	H._wipe_profiles()


## A raid server for `spec` (what the director asked its launcher for), linked to `rig`.
func _server(rig: Rig, spec: Dictionary, extra := {}, min_left := 480.0) -> NetRaid:
	_n += 1
	var s := H.branch("S%d" % _n)
	s.profiles.dir = NetHarness.PROFILE_DIR
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(NetHarness.PROFILE_DIR))
	s.spawn_mobs = false
	s.capture_outbox = true
	s.test_raid_duration = RAID_SEC
	s.config.merge({"director_link": rig.port, "instance_id": spec["id"], "instance_pool": spec["pool"],
			"instance_min_left": min_left}, true)
	s.config.merge(extra, true)
	check(s.start_server("127.0.0.1", spec["port"], NetHarness.SEED) == OK, "server: instance %d starts" % spec["id"])
	return s


## Ask for `ids`, start the server the director launched, and wait for every seat. Null on a failure.
func _world(rig: Rig, ids: Array, extra := {}, min_left := 480.0) -> NetRaid:
	var conns := ids.map(func(id: String) -> int: return rig.ask(id))
	var launcher := rig.launcher as FakeLauncher
	if not check(launcher.specs.size() == 1, "world: one instance is launched"):
		return null
	var s := _server(rig, launcher.specs[0], extra, min_left)
	if not await H.wait(func() -> bool: return conns.all(func(c: int) -> bool: return rig.result(c) == "assigned"),
			"every player to be seated"):
		return null
	return s


## A client logged in as dev_t_<who>, joined or refused.
func _join(s: NetRaid, port: int, who: String, setup := Callable()) -> NetRaid:
	var c := H.branch(who.to_upper())
	if setup.is_valid():
		setup.call(c)
	c.level_ready.connect(func() -> void:
		c.client.result_received.connect(func(_stats: RaidStats) -> void: _results[c] = _results.get(c, 0) + 1))
	c.start_client("127.0.0.1", port)
	await H.wait(func() -> bool: return c.client != null or not c.login_error.is_empty(), "%s to join or be refused" % who)
	if c.client != null:
		await H.wait(func() -> bool: return _peer(s, "dev_t_" + who) != null or c.client == null, "%s on the server" % who)
	return c


func _peer(s: NetRaid, player_id: String) -> NetServer.Peer:
	for p: NetServer.Peer in s.server.peers.values():
		if p.player_id == player_id:
			return p
	return null


func _fixture(player_id: String, fill := Callable()) -> String:
	var p := Profile.new()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(NetHarness.PROFILE_DIR))
	p.path = "%s/%s.json" % [NetHarness.PROFILE_DIR, player_id]
	if fill.is_valid():
		fill.call(p)
	check(p.save(), "fixture: %s is written" % player_id)
	return p.path


func _stack(id: StringName, count := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), count)


func _text(path: String) -> String:
	return FileAccess.get_file_as_string(path)


func _extract(s: NetRaid, player_id: String) -> void:
	_peer(s, player_id).run.end(Raid.Outcome.EXTRACTED)


func _sleep(sec: float) -> void:
	var until := Time.get_ticks_msec() + int(sec * 1000.0)
	while Time.get_ticks_msec() < until:
		await physics_frame


## The secret is in no log line, registry file, command line or payload (C2.8).
func _check_secret() -> void:
	check(_secret.length() == 64, "C2.8 fixture: there is a secret")
	check(not _log.has(_secret), "C2.8 the secret is in no log line (%d lines)" % _log.lines.size())
	check(not _outbox_text.is_empty() and not _outbox_text.contains(_secret), "C2.8 nor in any outbox payload")
	var files := _files(ProjectSettings.globalize_path(_dir_root))
	var bad := files.filter(func(f: String) -> bool:
		return not f.ends_with("link_secret") and _text(f).contains(_secret))
	check(files.any(func(f: String) -> bool: return f.ends_with("instances.json")) and bad.is_empty(),
			"C2.8 nor in any registry or instance log file")


func _files(path: String) -> Array:
	var out := []
	for sub in DirAccess.get_directories_at(path):
		out.append_array(_files(path.path_join(sub)))
	for file in DirAccess.get_files_at(path):
		out.append(path.path_join(file))
	return out


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


func _finalize() -> void:
	OS.remove_logger(_log)
	for child: Array in _children:
		child[0].kill(child[1])
	OS.unset_environment(DirectorLink.SECRET_ENV)
	for who in ["r", "c%d" % OS.get_process_id()]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path("user://server_profiles/dev_t_%s.json" % who))
	_remove_tree(ProjectSettings.globalize_path(_dir_root))


func _remove_tree(path: String) -> void:
	for sub in DirAccess.get_directories_at(path):
		_remove_tree(path.path_join(sub))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)
