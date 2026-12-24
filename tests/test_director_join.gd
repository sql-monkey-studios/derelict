extends SceneTree
## The director's front door and the client join path (#801, plan 81 C3; design.md "Networking", "Director front door
## and online docking"). Run: godot --headless --path . -s tests/test_director_join.gd
##
## Checks are tagged with the acceptance criterion (C3.x) or the execution plan's check (E1-E8) they prove.

const NetHarness := preload("res://tests/net_harness.gd")
const WATCHDOG_SEC := 240.0
const POOL := "derelict_a"

var H: NetHarness
var _dir_root := "user://test_director_join_%d" % OS.get_process_id()
var _directors: Array[DirectorServer] = []
var _askers: Array = []
var _raws: Array = []
var _instances := {} # port -> the harness server the director "launched" there
var _offset := {} # director -> [seconds its clock runs ahead]
var _n := 0
var _save_path := Profile.save_path
var _went := "" ## the scene the screen under test asked for
var _spy := func(path: String) -> void: _went = path


## The director's launcher with the OS call replaced: its "children" are harness server branches, started from the very
## command line a real child would get.
class InProcessLauncher extends LocalProcessLauncher:
	var test: Object
	var lines: Array[PackedStringArray] = []
	var waiting: Array[PackedStringArray] = []
	var hold := false ## true: the child is slow to start
	var dead := {}

	func _spawn(args: PackedStringArray) -> int:
		lines.append(args)
		if hold:
			waiting.append(args)
		else:
			test._start_instance.call_deferred(args)
		return 1000 + lines.size()

	func release() -> void:
		hold = false
		for args in waiting:
			test._start_instance(args)
		waiting.clear()

	func is_running(pid: int) -> bool:
		return not dead.has(pid)

	func exit_code(_pid: int) -> int:
		return 0

	func kill(pid: int) -> void:
		dead[pid] = true


## One request through the real client class.
class Asker:
	var client := DirectorClient.new()
	var result := "" ## "assigned", a reject code, or "failed: <message>"
	var host := ""
	var port := 0

	func _init() -> void:
		client.assigned.connect(func(h: String, p: int) -> void:
			host = h
			port = p
			result = "assigned")
		client.refused.connect(func(code: String) -> void: result = code)
		client.failed.connect(func(message: String) -> void: result = "failed: " + message)


## A raw ENet client, as a forger would be.
class Raw:
	var peer: ENetMultiplayerPeer
	var got: Array[PackedByteArray] = []

	func _init(port: int) -> void:
		peer = SmallPackets.join("127.0.0.1", port)[0]

	func poll() -> void:
		if peer.get_connection_status() == MultiplayerPeer.CONNECTION_DISCONNECTED:
			return
		peer.poll()
		while peer.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED \
				and peer.get_available_packet_count() > 0:
			got.append(peer.get_packet())

	func connected() -> bool:
		return peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED

	func send(bytes: PackedByteArray) -> void:
		peer.set_target_peer(MultiplayerPeer.TARGET_PEER_SERVER)
		peer.transfer_mode = MultiplayerPeer.TRANSFER_MODE_RELIABLE
		peer.put_packet(bytes)

	func reply() -> Dictionary:
		return {} if got.is_empty() else JSON.parse_string(got[0].get_string_from_utf8())


## A front door that answers every request with fixed bytes.
class FakeDoor:
	var peer: ENetMultiplayerPeer
	var port := 0
	var answer := PackedByteArray()

	func _init() -> void:
		for attempt in 3:
			port = randi_range(20000, 45000)
			var hosted := SmallPackets.host("127.0.0.1", port, 8)
			if hosted[1] == OK:
				peer = hosted[0]
				return

	func poll() -> void:
		if peer.get_connection_status() == MultiplayerPeer.CONNECTION_DISCONNECTED:
			return # closed by the test
		peer.poll()
		while peer.get_available_packet_count() > 0:
			var id := peer.get_packet_peer()
			peer.get_packet()
			peer.set_target_peer(id)
			peer.transfer_mode = MultiplayerPeer.TRANSFER_MODE_RELIABLE
			peer.put_packet(answer)


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	physics_frame.connect(_step_clients)
	for scenario: Callable in [test_flags, test_pools, test_forged, test_front_door_limits, test_login_checks,
			test_abuse_limits, test_start_and_args, test_frame_order, test_cancel, test_space_dock, test_net_dock, test_join_path,
			test_failures, test_summary_lost, test_screen_replies, test_frozen_client, test_silent_rejects, test_prompt_and_recording]:
		var at := Time.get_ticks_msec()
		await scenario.call()
		_teardown()
		print("   (%.1f s)" % ((Time.get_ticks_msec() - at) / 1000.0))
	H.cleanup()
	print("director join tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


func _parse(args: Array, debug := true) -> Dictionary:
	return NetLaunch.parse(PackedStringArray(args), debug)


# --- C3.8, C3.9: launch flags -------------------------------------------------

func test_flags() -> void:
	print("-- launch flags")
	var on := _parse(["--online", "h"])
	check(on.error == "" and on.online_host == "h" and on.port == 24590 and on.mode == NetLaunch.Mode.OFFLINE,
			"C3.9 --online without --port uses the director port 24590 and stays on the title path")
	check(_parse(["--port", "30000", "--online", "h"]).port == 30000 and _parse(["--online", "h", "--port", "30000"]).port
			== 30000, "C3.9 --online with --port 30000 uses 30000")
	var d := _parse(["--director"])
	check(d.error == "" and d.mode == NetLaunch.Mode.DIRECTOR and d.bind == "127.0.0.1" and d.port == 24590,
			"C3.9 a bare --director resolves to 127.0.0.1:24590")
	check(d.instance_first == 24601 and d.instance_last == 24640 and d.max_instances == 4,
			"the director's default instance ports and limit")
	var full := _parse(["--director", "--port", "1000", "--bind", "10.0.0.1", "--public-host", "203.0.113.5",
			"--instance-ports", "2000-2007", "--max-instances", "2"])
	check(full.error == "" and full.port == 1000 and full.bind == "10.0.0.1" and full.public_host == "203.0.113.5"
			and full.instance_first == 2000 and full.instance_last == 2007 and full.max_instances == 2,
			"the director's real flags parse")
	for bad: Array in [["--instance-ports", "9-3"], ["--instance-ports", "x"], ["--max-instances", "0"],
			["--public-host"]]:
		check(_parse(["--director"] + bad).error != "", "a bad %s is an error" % bad[0])
	var both := _parse(["--online", "h", "--connect", "x"])
	check(both.error != "" and Boot.net_decision(both) == "offline",
			"C3.9 --online with --connect is an error that starts single-player")
	for args: Array in [["--online", "h", "--server"], ["--server", "--online", "h"], ["--director", "--online", "h"],
			["--online", "h", "--director"], ["--director", "--server"], ["--director", "--connect", "x"]]:
		var p := _parse(args)
		check(p.error != "" and Boot.net_decision(p) == "exit", "C3.9 %s exits non-zero" % " ".join(args))
	check(Boot.net_decision(d) == "director" and Boot.net_decision(on) == "offline",
			"Boot: --director runs the director, --online takes the title path")
	var hooks := ["--director-min-left", "30", "--director-raid-duration", "90", "--director-seat-ttl", "5",
			"--director-orphan-sec", "3", "--director-dir", "user://x", "--director-host-lock-port", "2000",
			"--allow-dev-login", "--net-mob-ignore-peers", "--net-dock", "derelict_a"]
	var h := _parse(["--director"] + hooks)
	check(h.error == "" and h.director_min_left == 30.0 and h.director_raid_duration == 90.0 and h.director_seat_ttl == 5.0
			and h.orphan_sec == 3.0 and h.director_dir == "user://x" and h.director_lock_port == 2000 and h.net_dock
			== "derelict_a" and h.allow_dev_login and h.mob_ignore_peers, "the L11 hooks parse in a debug build")
	hooks.erase("--allow-dev-login") # an error in a release build, as before
	var rel := _parse(["--director"] + hooks, false)
	check(rel.error == "" and rel.mode == NetLaunch.Mode.DIRECTOR and rel.director_min_left == 0.0
			and rel.director_raid_duration == 0.0 and rel.director_seat_ttl == 0.0 and rel.orphan_sec == 0.0
			and rel.director_dir == "" and rel.director_lock_port == 0 and rel.net_dock == "" and not rel.mob_ignore_peers,
			"C3.8 a release build parses --director and ignores every L11 hook")
	var rel_on := _parse(["--online", "h", "--net-dock", "derelict_a"], false)
	check(rel_on.error == "" and rel_on.online_host == "h" and rel_on.port == 24590 and rel_on.net_dock == "",
			"C3.8 a release build parses --online and ignores --net-dock")
	NetLaunch.online = {}
	NetLaunch.mark_online(both)
	NetLaunch.mark_online(PlaytestJoin.config("h", 1, "n", "c"))
	check(NetLaunch.online.is_empty(), "a bad or a playtest config never marks an online session")
	NetLaunch.mark_online(on)
	NetLaunch.mark_online(_parse([]))
	NetLaunch.net_disabled = true
	check(NetLaunch.online.get("online_host") == "h" and not NetLaunch.online.get("playtest", false),
			"the online session is kept through net_disabled and later boots")
	NetLaunch.net_disabled = false
	NetLaunch.online = {}
	var generic := NetAuth.message_for("nothing")
	check(["busy", "in_raid", "try_again", "unknown_derelict"].all(func(c: String) -> bool:
		return NetAuth.message_for(c) != generic and NetAuth.encode_reject(c).size() <= 32), "the director's reject codes")


# --- helpers -------------------------------------------------------------------

func _step_clients() -> void:
	for a: Asker in _askers:
		a.client.step()
	for r: Object in _raws:
		r.poll()


func _start_instance(args: PackedStringArray) -> void:
	var config := NetLaunch.parse(args, true)
	_n += 1
	var s := H.branch("S%d" % _n)
	s.profiles.dir = NetHarness.PROFILE_DIR
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(NetHarness.PROFILE_DIR))
	s.spawn_mobs = false
	s.config.merge(config, true)
	check(config.error == "" and s.start_server(config.bind, config.port, NetHarness.SEED) == OK,
			"server: instance %d starts from the director's command line" % config.instance_id)
	_instances[config.port] = s


## A started director on random ports, with an in-process launcher. `auth` and `debug` as DirectorServer's.
func _director(extra: Array = [], auth: AuthValidator = null, debug := true, allow_dev := true) -> DirectorServer:
	_n += 1
	var error := ""
	for attempt in 3:
		var launcher := InProcessLauncher.new()
		launcher.test = self
		var d := DirectorServer.new(launcher)
		d.debug_build = debug
		d.auth = auth
		if not debug: # the flags that name them are stripped: never the real user://director or lock port
			d.test_dir = _dir_root.path_join("d%d" % _n)
			d.test_lock_port = randi_range(45000, 48000)
		var port := randi_range(20000, 39000)
		var first := randi_range(40000, 44000)
		var args := ["--director", "--port", str(port), "--director-dir", _dir_root.path_join("d%d" % _n),
				"--director-host-lock-port", str(randi_range(45000, 48000)),
				"--instance-ports", "%d-%d" % [first, first + 30]]
		if allow_dev:
			args.append("--allow-dev-login")
		args.append_array(extra)
		root.add_child(d)
		error = d.start(_parse(args))
		if error == "":
			var ahead := [0.0]
			_offset[d] = ahead
			d.director.clock = func() -> float: return Time.get_ticks_msec() / 1000.0 + ahead[0]
			_directors.append(d)
			return d
		d.free()
	check(false, "director: %s" % error)
	return null


func _advance(d: DirectorServer, sec: float) -> void:
	_offset[d][0] += sec


func _launcher(d: DirectorServer) -> InProcessLauncher:
	return d.launcher as InProcessLauncher


func _ask(d: DirectorServer, who: String, pool := POOL, config := {}) -> Asker:
	var a := Asker.new()
	var c := {"online_host": "127.0.0.1", "port": d.port, "dev_login": "t_" + who, "token": ""}
	c.merge(config, true)
	a.client.start(c, pool)
	_askers.append(a)
	return a


## Ask and wait for the answer.
func _answer(d: DirectorServer, who: String, pool := POOL, config := {}) -> Asker:
	var a := _ask(d, who, pool, config)
	await H.wait(func() -> bool: return a.result != "", "%s's answer about %s" % [who, pool])
	return a


func _raw(port: int) -> Raw:
	var r := Raw.new(port)
	_raws.append(r)
	await H.wait(r.connected, "a raw client to connect")
	return r


## Send `bytes` on a new connection; the reply.
func _forge(d: DirectorServer, bytes: PackedByteArray) -> Dictionary:
	var r := await _raw(d.port)
	r.send(bytes)
	await H.wait(func() -> bool: return not r.got.is_empty(), "the front door's reply")
	var reply := r.reply()
	r.peer.close()
	return reply


func _dev_request(who: String, pool := POOL, token := "") -> PackedByteArray:
	return DirectorProtocol.encode_request(NetAuth.KIND_DEV, ("t_" + who).to_utf8_buffer(), pool, token)


func _sleep(sec: float) -> void:
	var until := Time.get_ticks_msec() + int(sec * 1000.0)
	while Time.get_ticks_msec() < until:
		await physics_frame


func _teardown() -> void:
	for a: Asker in _askers:
		a.client.close()
	_askers.clear()
	for r: Object in _raws:
		r.peer.close()
	_raws.clear()
	for d in _directors:
		d.free()
	_directors.clear()
	_offset.clear()
	for raid: NetRaid in H.raids.duplicate():
		H.free_branch(raid)
	_instances.clear()
	NetLaunch.online = {}
	NetLaunch.pending = {}
	NetLaunch.net_disabled = false
	NetLaunch.login_error = ""
	NetLaunch.login_title = ""
	Profile.current = null
	Profile.save_path = _save_path
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	ShipState.raid_dock = &""
	Engine.max_fps = 0
	_went = ""
	H._wipe_profiles()


func _finalize() -> void:
	OS.unset_environment(DirectorLink.SECRET_ENV)
	_remove_tree(ProjectSettings.globalize_path(_dir_root))


func _remove_tree(path: String) -> void:
	for sub in DirAccess.get_directories_at(path):
		_remove_tree(path.path_join(sub))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)


# --- C3.1, C3.4, C3.7 ------------------------------------------------------------

func test_pools() -> void:
	print("-- pools, assignment, reply host")
	var d := _director()
	var a := _ask(d, "a")
	var b := _ask(d, "b")
	await H.wait(func() -> bool: return a.result != "" and b.result != "", "both answers")
	check(a.result == "assigned" and b.result == "assigned" and a.port == b.port and _launcher(d).lines.size() == 1,
			"C3.1 two requests for derelict_a are assigned the same instance")
	for pair: Array in [[a, "a"], [b, "b"]]:
		var config := _online(d.port, pair[1])
		config.merge({"mode": NetLaunch.Mode.CLIENT, "host": pair[0].host, "port": pair[0].port, "online": true}, true)
		NetLaunch.pending = config
		if not await _joined(_join(), "%s to join the assigned instance" % pair[1]):
			return
	var shared: NetRaid = _instances[a.port]
	check(_peer(shared, "dev_t_a") != null and _peer(shared, "dev_t_b") != null, "C3.1 and both join it")
	check(a.host == "127.0.0.1", "C3.7 with --bind 127.0.0.1 the reply host is 127.0.0.1")
	var c := await _answer(d, "c", "derelict_b")
	check(c.result == "assigned" and c.port != a.port, "C3.1 derelict_b gets a different instance")
	var far := _director(["--public-host", "203.0.113.5"])
	var reply := await _forge(far, _dev_request("e"))
	check(reply.get("host") == "203.0.113.5" and reply.keys().size() == 3 and reply.has_all(["result", "host", "port"]),
			"C3.3, C3.7 the reply carries only result, host and port; --public-host is that host")
	var line := " ".join(_launcher(far).lines[0])
	check(line.contains("--bind 127.0.0.1") and not line.contains("203.0.113.5"),
			"C3.7 the instance is launched with the director's --bind")
	var secret := OS.get_environment(DirectorLink.SECRET_ENV)
	check(secret.length() == 64 and not line.contains(secret) and not str(reply).contains(secret),
			"D5 the link secret is in no command line and no reply")


# --- C3.2: forged requests ------------------------------------------------------

func test_forged() -> void:
	print("-- forged requests")
	var d := _director()
	var good := {"v": 1, "kind": 0, "credential": "t_x".to_utf8_buffer().hex_encode(), "derelict": POOL, "token": ""}
	var cases := [["junk", "junk".to_utf8_buffer()], ["broken JSON", "{nope".to_utf8_buffer()],
			["oversized", JSON.stringify(good.merged({"credential": "ab".repeat(3000)}, true)).to_utf8_buffer()],
			["a missing field", JSON.stringify({"v": 1, "kind": 0, "derelict": POOL}).to_utf8_buffer()],
			["a wrong type", JSON.stringify(good.merged({"derelict": 5}, true)).to_utf8_buffer()]]
	for field: String in ["host", "port", "seed", "instance"]:
		cases.append(["a request naming a " + field, JSON.stringify(good.merged({field: 7})).to_utf8_buffer()])
	for case: Array in cases:
		var reply := await _forge(d, case[1])
		check(reply.get("code") == "bad_hello", "C3.2 %s is refused bad_hello" % case[0])
	check((await _forge(d, _dev_request("x", "derelict_zz"))).get("code") == "unknown_derelict",
			"C3.2 an unknown derelict is refused")
	check((await _forge(d, DirectorProtocol.encode_request(0, "t_x".to_utf8_buffer(), POOL, "", 99))).get("code")
			== "version", "another protocol version is refused")
	check((await _forge(d, DirectorProtocol.encode_request(0, "no spaces".to_utf8_buffer(), POOL))).get("code")
			== "bad_name", "C3.2 a bad dev name is refused")
	check(_launcher(d).lines.is_empty(), "C3.2 none of them launched anything")
	_launcher(d).hold = true
	var r := await _raw(d.port)
	r.send(_dev_request("a"))
	await H.wait(func() -> bool: return _launcher(d).lines.size() == 1, "the first request to launch")
	r.send(_dev_request("b", "derelict_b"))
	await H.wait(func() -> bool: return not r.got.is_empty(), "the second request's refusal")
	check(r.reply().get("code") == "bad_hello" and _launcher(d).lines.size() == 1,
			"C3.2 a second request on one connection is refused and launches nothing")
	var closed := _director([], null, true, false)
	check((await _forge(closed, _dev_request("a"))).get("code") == "dev_disabled" and _launcher(closed).lines.is_empty(),
			"C3.2 a dev login without --allow-dev-login is refused")
	var release := _director([], null, false)
	check((await _forge(release, _dev_request("a"))).get("code") == "dev_disabled" and _launcher(release).lines.is_empty(),
			"C3.2 a release build refuses a dev login")


# --- E4, E5, E7: the front door's limits --------------------------------------

func test_front_door_limits() -> void:
	print("-- front door limits")
	var d := _director()
	var answered := 0
	for i in 70:
		var a := await _answer(d, "a", "derelict_zz")
		answered += int(a.result == "unknown_derelict")
		_askers.erase(a)
		if a.result != "unknown_derelict":
			break
	check(answered == 70, "E4 70 requests one after another from one machine are all answered (%d)" % answered)
	await _sleep(1.5) # their places free
	var silent := await _raw(d.port)
	await _sleep(0.2)
	check(silent.got.is_empty(), "E7 a silent connection is left alone at first")
	_advance(d, DirectorServer.REQUEST_TIMEOUT_SEC)
	await H.wait(func() -> bool: return not silent.got.is_empty(), "the silent connection's refusal", 3.0)
	check(silent.reply().get("code") == "bad_hello", "E7 a connection silent for 5 s is refused bad_hello")
	silent.peer.close()
	await _sleep(1.5)
	d.max_per_address = DirectorServer.MAX_CONNECTIONS # all from one address here
	SmallPackets.set_per_address(d._peer, DirectorServer.MAX_CONNECTIONS) # the relay's own cap too (#836)
	var held: Array = []
	for i in DirectorServer.MAX_CONNECTIONS:
		held.append(Raw.new(d.port))
		_raws.append(held[i])
	await H.wait(func() -> bool: return held.all(func(r: Raw) -> bool: return r.connected()), "64 connections", 8.0)
	var over := Raw.new(d.port)
	_raws.append(over)
	await _sleep(1.0)
	check(not over.connected() and DirectorServer.MAX_CONNECTIONS == 64, "E7 a 65th connection at once is not taken")
	var pump := SmallPackets.Pump.new()
	pump.enet_port = d.port
	for port in range(1024, 65536):
		pump.released[port] = 0 # as left by links that timed out before their release was due
	var link := pump._link_for("10.0.0.1", 1, PackedByteArray([0x8F, 0xFF, 0, 0]), 100)
	check(link != null and not pump._released(link, 100), "a new link is not ended by an old link's release of its port")


# --- E2, E3, E5, E6, E7: login checks ------------------------------------------

func test_login_checks() -> void:
	print("-- join code and Steam")
	var coded := _director(["--net-token", "sesame"])
	var good := await _answer(coded, "a", POOL, {"token": "sesame"})
	check(good.result == "assigned" and " ".join(_launcher(coded).lines[0]).contains("--net-token sesame"),
			"E6 the right join code is taken and passed to the instance")
	var wrong := 0
	for i in NetRaid.WRONG_TOKEN_LIMIT:
		var a := await _answer(coded, "b", POOL, {"token": "guess%d" % i})
		wrong += int(a.result == "token")
	check(wrong == 10 and _launcher(coded).lines.size() == 1, "E6 a wrong join code is refused and launches nothing")
	check((await _answer(coded, "c", POOL, {"token": "sesame"})).result == "token",
			"E3 after 10 wrong codes that address is refused for a minute, the right code too")
	var steam := StubAuthValidator.new()
	steam.tree = self
	var ticket := PackedByteArray()
	ticket.resize(900)
	ticket.fill(7)
	steam.add(ticket, "76561198000000001")
	var d := _director([], steam)
	var big := _ask(d, "a", POOL, {"dev_login": ""})
	big.client.close()
	big = Asker.new()
	big.client.ticket_provider = func() -> PackedByteArray: return ticket
	_askers.append(big)
	big.client.start({"online_host": "127.0.0.1", "port": d.port}, POOL)
	check(DirectorProtocol.encode_request(NetAuth.KIND_STEAM, ticket, POOL).size() > SmallPackets.MAX_PACKET,
			"E5 fixture: the request is larger than one packet")
	await H.wait(func() -> bool: return big.result != "", "the Steam player's answer")
	check(big.result == "assigned", "E5 a request over 500 bytes and its reply cross SmallPackets (%s)" % big.result)
	check(d.director._locks.has("steam_76561198000000001"), "L10 the player id is derived from the ticket")
	check((await _forge(d, DirectorProtocol.encode_request(NetAuth.KIND_STEAM, PackedByteArray([1]), POOL))).get("code")
			== "invalid_ticket", "a ticket Steam does not know is refused")
	# E7, E2: a slow Steam.
	steam.hold = true
	var ticket2 := PackedByteArray([2, 2])
	steam.add(ticket2, "76561198000000002")
	var request := DirectorProtocol.encode_request(NetAuth.KIND_STEAM, ticket2, POOL)
	var calls := steam.calls
	var slow := await _raw(d.port)
	slow.send(request)
	await H.wait(func() -> bool: return steam.calls == calls + 1, "the check to start")
	_advance(d, DirectorServer.VALIDATE_TIMEOUT_SEC)
	await H.wait(func() -> bool: return not slow.got.is_empty(), "the check's timeout")
	check(slow.reply().get("code") == "unavailable", "E7 a Steam check is waited for 12 s, then refused unavailable")
	slow.peer.close()
	var gone := await _raw(d.port)
	gone.send(request)
	await H.wait(func() -> bool: return steam.calls == calls + 2, "the second check")
	gone.peer.close()
	await _sleep(0.5)
	steam.hold = false
	await _sleep(0.3)
	check(not d.director._locks.has("steam_76561198000000002"),
			"E2 a client that leaves during the check never becomes a request")
	# E2: the 60 s deadline counts from arrival, the check included.
	steam.hold = true
	d.validate_timeout = 1000.0
	var late := await _raw(d.port)
	_launcher(d).hold = true
	late.send(DirectorProtocol.encode_request(NetAuth.KIND_STEAM, ticket2, "derelict_b"))
	await H.wait(func() -> bool: return steam.calls == calls + 3, "the third check")
	_advance(d, 50.0)
	steam.hold = false
	await H.wait(func() -> bool: return d.director._locks.has("steam_76561198000000002"), "the request to be placed")
	check(late.got.is_empty(), "E2 fixture: the request is waiting for its instance")
	_advance(d, 10.5)
	# Short wait: a launch that is given up after READY_TIMEOUT also answers busy, much later.
	await H.wait(func() -> bool: return not late.got.is_empty(), "the deadline", 3.0)
	check(late.reply().get("code") == "busy", "E2 the request ends 60 s after it arrived at the front door")


# --- limits on Steam checks and on one address ----------------------------------

func _steam_request(ticket: PackedByteArray) -> PackedByteArray:
	return DirectorProtocol.encode_request(NetAuth.KIND_STEAM, ticket, POOL)


func test_abuse_limits() -> void:
	print("-- limits on Steam checks and on one address")
	var steam := StubAuthValidator.new()
	steam.tree = self
	var forged := _steam_request(PackedByteArray([9])) # unknown to the stub: checked, then refused
	var empty := _steam_request(PackedByteArray())
	var long_ticket := PackedByteArray()
	long_ticket.resize(NetAuth.MAX_TICKET_BYTES + 1)
	# 10 checks a minute per address; a ticket of no use is none of them.
	var d := _director([], steam)
	check(d.max_checks == 16 and d.checks_per_window == 10 and d.max_per_address == 8,
			"limits: 16 checks in flight, 10 a minute and 8 connections per address")
	var useless := 0
	for i in 6:
		useless += int((await _forge(d, empty)).get("code") == "invalid_ticket")
		useless += int((await _forge(d, _steam_request(long_ticket))).get("code") == "invalid_ticket")
	check(useless == 12 and steam.calls == 0, "limits: an empty or too long ticket never reaches the validator")
	var checked := 0
	for i in 10:
		checked += int((await _forge(d, forged)).get("code") == "invalid_ticket")
	check(checked == 10 and steam.calls == 10, "limits: and takes none of an address's 10 checks")
	check((await _forge(d, forged)).get("code") == "unavailable" and steam.calls == 10,
			"limits: an 11th check within 60 s is refused unavailable, without calling the validator")
	_advance(d, 60.0)
	check((await _forge(d, forged)).get("code") == "invalid_ticket" and steam.calls == 11,
			"limits: 60 s later that address is checked again")
	# Checks in flight, counted until the validator returns.
	var busy := _director([], steam)
	busy.max_checks = 2
	steam.hold = true
	var calls := steam.calls
	var first := await _raw(busy.port)
	first.send(forged)
	var second := await _raw(busy.port)
	second.send(forged)
	await H.wait(func() -> bool: return steam.calls == calls + 2, "two checks in flight")
	first.peer.close()
	await _sleep(0.5)
	check((await _forge(busy, forged)).get("code") == "unavailable" and steam.calls == calls + 2,
			"limits: with the checks in flight full, a left client's included, the next is refused unavailable")
	check((await _forge(busy, empty)).get("code") == "invalid_ticket", "limits: an empty ticket needs no place")
	steam.hold = false
	await _sleep(0.3)
	check((await _forge(busy, forged)).get("code") == "invalid_ticket" and steam.calls == calls + 3,
			"limits: once the validator returns, the places are free again")
	# Connections at once from one address.
	var crowd := _director()
	var held: Array[Raw] = []
	for i in 8:
		held.append(await _raw(crowd.port))
	await _sleep(0.2)
	var over := await _answer(crowd, "a", "derelict_zz")
	check(over.result.begins_with("failed: "), "limits: a 9th connection from one address is dropped (%s)" % over.result)
	held[0].send(_dev_request("a", "derelict_zz"))
	await H.wait(func() -> bool: return not held[0].got.is_empty(), "a held connection's reply")
	check(held[0].reply().get("code") == "unknown_derelict", "limits: the first 8 are served")
	held[0].peer.close()
	await _sleep(0.5)
	var next := await _answer(crowd, "a", "derelict_zz")
	check(next.result == "unknown_derelict", "limits: a place given up is taken again (%s)" % next.result)


# --- C3.7, C3.11: startup and instance arguments --------------------------------

func test_start_and_args() -> void:
	print("-- startup and instance arguments")
	var open := DirectorServer.new(InProcessLauncher.new())
	root.add_child(open)
	for bind: String in ["0.0.0.0", "::", "*"]:
		var error := open.start(_parse(["--director", "--bind", bind, "--director-dir", _dir_root.path_join("open")]))
		check(error.contains("--public-host"), "C3.7 --bind %s without --public-host refuses to start" % bind)
	open.free()
	var hooks := ["--net-mob-ignore-peers", "--director-raid-duration", "900", "--director-orphan-sec", "33",
			"--director-min-left", "100", "--director-seat-ttl", "5"]
	var d := _director(hooks)
	await _answer(d, "a")
	var line := " ".join(_launcher(d).lines[0])
	check(["--allow-dev-login", "--net-mob-ignore-peers", "--net-raid-duration 900", "--director-orphan-sec 33",
			"--instance-min-left 100"].all(func(flag: String) -> bool: return line.contains(flag)),
			"C3.11 every L11 hook reaches the instance's command line (%s)" % line)
	check(d.director.seat_ttl == 5.0 and d.director.min_left == 100.0 and d.director.raid_duration == 900
			and d.director.orphan_sec == 33.0, "L11 the director's own hooks apply")
	var plain := _director([], null, true, false)
	check((plain.launcher as LocalProcessLauncher).extra_args.is_empty()
			and DirectorServer.instance_args(_parse(["--director"]), true).is_empty(),
			"C3.11 without the hooks none is passed")
	var all := ["--director", "--allow-dev-login"] + hooks + ["--net-token", "t"]
	check(DirectorServer.instance_args(_parse(all), false).is_empty()
			and DirectorServer.instance_args(_parse(all, false), false).is_empty(),
			"C3.11 a release build passes none")
	var release := _director(hooks, null, false)
	check(release.director.seat_ttl == 30.0 and release.director.min_left == 480.0
			and (release.launcher as LocalProcessLauncher).extra_args.is_empty(),
			"C3.11, D4 a release build ignores the hooks even when they are given")
	check(release.director.registry.dir.begins_with(ProjectSettings.globalize_path(_dir_root)) and release.director.host_lock_port != 24589,
			"fixture: a release-build director in this test stays out of user://director and off port 24589")


# --- E1: the frame order ---------------------------------------------------------

func test_frame_order() -> void:
	print("-- the director's frame order")
	var d := _director(["--max-instances", "1"])
	d.set_process(false) # this test steps the director by hand
	_launcher(d).hold = true
	var first := _ask(d, "a")
	await H.wait(func() -> bool:
		d.step()
		return _launcher(d).lines.size() == 1, "the first request to launch")
	# An instance that says hello, ready, and then nothing.
	var spec := NetLaunch.parse(_launcher(d).lines[0], true)
	var tcp := StreamPeerTCP.new()
	tcp.connect_to_host("127.0.0.1", d.port + 1)
	var instance := DirectorLink.Channel.new(tcp)
	await H.wait(func() -> bool:
		tcp.poll()
		return tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED, "the link")
	instance.write({"type": "hello", "seq": 1, "id": spec.instance_id, "secret": OS.get_environment(
			DirectorLink.SECRET_ENV), "version": DirectorLink.VERSION, "port": spec.port, "pool": POOL, "ready": true,
			"time_left": 1200.0, "live": [], "held": [], "connected": 0, "waiting": 0, "accepting": true, "open": [],
			"seats": [], "played": []})
	var sent: Array[Dictionary] = []
	await H.wait(func() -> bool:
		d.step()
		sent.append_array(instance.read(DirectorLink.MAX_MESSAGE))
		return sent.any(func(m: Dictionary) -> bool: return m.type == "seat"), "the seat")
	instance.write({"type": "seated", "player_id": "dev_t_a"})
	await H.wait(func() -> bool:
		d.step()
		return first.result != "", "the first answer")
	check(first.result == "assigned", "E1 fixture: the instance is linked and takes a seat")
	var r := await _raw_stepped(d)
	r.send(_dev_request("b"))
	await _sleep(0.3) # the request waits in the socket
	sent.clear()
	_advance(d, InstanceDirector.LINK_TIMEOUT + 1.0)
	d.step()
	await H.wait(func() -> bool:
		d.step()
		return not r.got.is_empty(), "the second answer")
	sent.append_array(instance.read(DirectorLink.MAX_MESSAGE))
	check(r.reply().get("code") == "busy" and not sent.any(func(m: Dictionary) -> bool: return m.type == "seat"),
			"E1 a request arriving in the frame a link loss falls due is not seated on that instance")
	instance.close()


## A raw client of a director that the test steps itself.
func _raw_stepped(d: DirectorServer) -> Raw:
	var r := Raw.new(d.port)
	_raws.append(r)
	await H.wait(func() -> bool:
		d.step()
		return r.connected(), "a raw client to connect")
	for i in 5:
		d.step()
		await physics_frame
	return r


# --- C3.10: cancel ---------------------------------------------------------------

func test_cancel() -> void:
	print("-- a client that leaves")
	var d := _director(["--director-seat-ttl", "1", "--max-instances", "1"])
	_launcher(d).hold = true
	var a := _ask(d, "a")
	await H.wait(func() -> bool: return d.director._locks.has("dev_t_a"), "the request to wait")
	a.client.close()
	await H.wait(func() -> bool: return d.director._locks.is_empty(), "the cancel", 3.0)
	check(d.director._requests.is_empty(), "C3.10 a client that leaves while waiting leaves no reservation or lock")
	var again := _ask(d, "a")
	await H.wait(func() -> bool: return d.director._locks.has("dev_t_a"), "the next dock")
	_launcher(d).release()
	await H.wait(func() -> bool: return again.result != "", "its answer")
	check(again.result == "assigned", "C3.10 and its next dock is served (%s)" % again.result)
	# Seat already sent: held until the instance acks `unseated` or the hold passes (L5).
	var s: NetRaid = _instances[again.port]
	await H.wait(func() -> bool: return s.instance.link.up(), "the link")
	s.set_physics_process(false) # the instance stops reading: no ack of anything
	var b := _ask(d, "b")
	await H.wait(func() -> bool: return d.director._locks.get("dev_t_b", {}).get("state") == "seat", "a seat for b")
	b.client.close()
	await H.wait(func() -> bool: return d.director._locks["dev_t_b"].state == "unseating", "the cancel")
	check((await _answer(d, "b")).result == "try_again", "C3.10 until the hold passes the next dock is told try_again")
	s.set_physics_process(true)
	await H.wait(func() -> bool: return not d.director._locks.has("dev_t_b"), "unseated")
	var after := await _answer(d, "b")
	check(after.result == "assigned", "C3.10 and afterwards it is not refused (%s)" % after.result)


# --- client helpers ------------------------------------------------------------

## What --online <director> --dev-login t_<who> leaves in NetLaunch.online.
func _online(port: int, who: String) -> Dictionary:
	var c := _parse(["--online", "127.0.0.1", "--port", str(port)])
	c["dev_login"] = "t_" + who
	return c


## A saved profile with the guided raid and the flight prompts done: no gun, no credits, the scav cooldown clear, so a
## local begin_raid() would issue a scav kit.
func _local_profile() -> String:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir_root))
	var p := Profile.new()
	p.path = _dir_root.path_join("local%d.json" % _n)
	_n += 1
	p.tutorial_done = true
	p.flight_prompts_pending = false
	p.undock_hint_seen = true
	p.credits = 0
	check(p.save(), "fixture: the local profile is written")
	Profile.save_path = p.path
	Profile.current = null
	return p.path


func _json(path: String) -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string(path))


## The space map as it opens, its ship put beside `dock_id`.
func _space(dock_id: StringName) -> SpaceMap:
	var m: SpaceMap = load(Boot.SPACE_SCENE).instantiate()
	m.scene_changer = _spy
	root.add_child(m)
	m.ship.place(Sector.dock_by_id(dock_id).position + Vector2(0, 30), 0.0)
	return m


## The "Finding a raid" screen as the scene change opens it, up to the scene it asks for.
func _find() -> String:
	_went = ""
	var f := _screen()
	await H.wait(func() -> bool: return _went != "", "the screen to move on", 15.0)
	f.free()
	return _went


func _screen() -> FindingRaid:
	var f: FindingRaid = load(FindingRaid.SCENE).instantiate()
	f.scene_changer = _spy
	f.fail_screen_headless = true
	root.add_child(f)
	return f


## Dock at `pool` on the space map and follow it through the screen.
func _dock(pool: StringName) -> String:
	ShipState.snapshot = {}
	var m := _space(pool)
	_went = ""
	check(m.dock() and _went == FindingRaid.SCENE, "C3.5b docking at %s online asks the director" % pool)
	m.free()
	return await _find()


## The networked scene as the game starts it: standalone, taking the pending config.
func _join() -> NetRaid:
	_n += 1
	var vp := SubViewport.new()
	vp.name = "C%d" % _n
	vp.world_2d = World2D.new()
	vp.size = Vector2i(640, 360)
	root.add_child(vp)
	H.branches.append(vp)
	set_multiplayer(SceneMultiplayer.new(), vp.get_path())
	var raid := NetRaid.new()
	raid.fail_screen_headless = true
	raid.scene_changer = _spy
	raid.show_summary = true
	raid.level_ready.connect(func() -> void: raid.client.input_override = NetInput.new())
	_went = ""
	vp.add_child(raid)
	H.raids.append(raid)
	return raid


func _joined(c: NetRaid, what: String) -> bool:
	return await H.wait(func() -> bool: return c.client != null, what, 15.0)


func _peer(s: NetRaid, player_id: String) -> NetServer.Peer:
	for p: NetServer.Peer in s.server.peers.values():
		if p.player_id == player_id:
			return p
	return null


func _failure() -> Array:
	return [_went, NetLaunch.login_title, NetLaunch.login_error]


# --- C3.6, L9: the space map's dock --------------------------------------------

func test_space_dock() -> void:
	print("-- the space map's dock")
	var path := _local_profile()
	var d_pos := Sector.dock_by_id(&"derelict_a").position
	var m := _space(&"derelict_a")
	m.ship.fuel = 37.0
	m.persist()
	var before := _json(path)
	m.ship.fuel = 36.0
	_went = ""
	NetLaunch.online = _online(1, "a")
	check(m.dock() and _went == FindingRaid.SCENE and FindingRaid.derelict == "derelict_a",
			"L9 with --online a derelict dock opens the Finding a raid screen")
	m.free()
	var after := _json(path)
	var changed := after.keys().filter(func(k: String) -> bool: return str(after[k]) != str(before.get(k)))
	check(changed == ["ship"], "C3.6, C3.9 the online dock changes only the profile's ship (%s)" % [changed])
	check(not ShipState.raid_from_space and ShipState.raid_dock == &"", "L9 no offline raid is marked")
	ShipState.snapshot = {}
	Profile.current = null
	m = load(Boot.SPACE_SCENE).instantiate()
	root.add_child(m)
	check(m.ship.position.is_equal_approx(d_pos + Sector.UNDOCK_OFFSET) and is_equal_approx(m.ship.fuel, 36.0),
			"C3.9 on return the ship is beside the derelict with the fuel it had")
	m.free()
	NetLaunch.online = {}
	ShipState.snapshot = {}
	path = _local_profile()
	m = _space(&"derelict_a")
	_went = ""
	check(m.dock() and _went == Boot.RAID_SCENE and ShipState.raid_from_space,
			"C3.6 without --online a dock starts the offline raid as before")
	check(_json(path).scav_ready_at > 0, "C3.6 and it boards as before (fixture: a scav kit is issued)")
	m.free()


# --- C3.9: --net-dock ------------------------------------------------------------

func test_net_dock() -> void:
	print("-- --online --net-dock")
	var d := _director()
	Profile.save_path = _dir_root.path_join("never.json")
	Profile.current = null
	var config := _online(d.port, "a")
	config["net_dock"] = "derelict_a"
	NetLaunch.pending = config
	var boot := Boot.new()
	boot.scene_changer = _spy
	root.add_child(boot)
	await H.wait(func() -> bool: return _went != "", "Boot's route", 3.0)
	check(_went == FindingRaid.SCENE and NetLaunch.online.get("port") == d.port,
			"C3.9 --online --net-dock goes to the Finding a raid screen and marks the session online")
	boot.free()
	check(await _find() == Boot.NET_SCENE and NetLaunch.pending.get("port", 0) != 0,
			"C3.9 and reaches the director, which assigns an instance")
	check(Profile.current == null and not FileAccess.file_exists(Profile.save_path),
			"C3.9 without Profile.get_current(): the local profile is neither created nor changed")


# --- C3.3, C3.4, C3.4b, C3.5: join, drop, return, extract, again --------------

func test_join_path() -> void:
	print("-- the join path")
	_local_profile()
	var d := _director()
	NetLaunch.online = _online(d.port, "a")
	check(await _dock(&"derelict_a") == Boot.NET_SCENE, "the dock ends in the networked scene")
	var first_port: int = NetLaunch.pending.get("port", 0)
	check(NetLaunch.pending.get("online") == true and NetLaunch.pending.get("host") == "127.0.0.1"
			and NetLaunch.pending.get("mode") == NetLaunch.Mode.CLIENT and first_port != d.port,
			"L9 the pending config is the assigned instance's")
	var c := _join()
	if not await _joined(c, "A to join its instance"):
		return
	var s: NetRaid = _instances[first_port]
	var p := _peer(s, "dev_t_a")
	var avatar := p.avatar
	var entity := c.my_id
	p.avatar.take_damage(30.0)
	p.raid_inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"alien_alloy"), 1))
	var hp := avatar.hp
	var bag := p.raid_inventory.count_of(&"alien_alloy")
	check(hp < 100.0 and bag == 1, "fixture: A is hurt and carries something")
	check((await _answer(d, "a")).result == "in_raid", "C3.4 asking again while connected gets in_raid")
	c.multiplayer.multiplayer_peer.close()
	H.free_branch(c)
	var held := func() -> bool: return not d.director._locks.get("dev_t_a", {}).get("held", {}).is_empty()
	await H.wait(func() -> bool: return p.disconnected and held.call(), "A's avatar to be held")
	check(await _dock(&"derelict_b") == NetRaid.LOGIN_FAILED_SCENE, "C3.4b the other derelict refuses A")
	check(_failure().slice(1) == [FindingRaid.TITLE_REFUSED, NetAuth.message_for("in_raid")],
			"C3.4b with in_raid, titled as a director refusal (%s)" % [_failure()])
	check(p.avatar == avatar and p.disconnected and avatar.hp == hp, "C3.4b and the avatar is untouched")
	check(await _dock(&"derelict_a") == Boot.NET_SCENE and NetLaunch.pending.get("port") == first_port,
			"C3.4b the same derelict sends A back to its instance")
	c = _join()
	if not await _joined(c, "A to come back"):
		return
	p = _peer(s, "dev_t_a")
	check(c.my_id == entity and p.avatar == avatar and avatar.hp == hp and p.raid_inventory.count_of(&"alien_alloy") == bag,
			"C3.4b A has its own avatar back: same entity id, hp and bag")
	p.run.end(Raid.Outcome.EXTRACTED)
	if not await H.wait(func() -> bool: return c.summary != null, "A's result screen"):
		return
	_went = ""
	c.summary.continue_now()
	check(_went == NetRaid.MENU_SCENE and NetLaunch.net_disabled and not NetLaunch.online.is_empty(),
			"C3.5b Continue leaves for the title route; the session stays online")
	H.free_branch(c)
	await H.wait(func() -> bool: return not d.director._locks.has("dev_t_a"), "the director to free A")
	check(NetLaunch.net_disabled, "fixture: net_disabled is set before the second dock")
	check(await _dock(&"derelict_a") == Boot.NET_SCENE, "C3.5b after Continue the next dock asks the director again")
	var second_port: int = NetLaunch.pending.get("port", 0)
	var inst: Variant = d.director._instances.values().filter(func(i) -> bool: return i.port == first_port)
	check(second_port != first_port and inst.size() == 1 and inst[0].time_left > d.director.min_left,
			"C3.5 it is a different instance, though the first still runs with time left")
	c = _join()
	check(await _joined(c, "A to join its second instance") and c.mode == NetLaunch.Mode.CLIENT,
			"C3.5b and A joins it (not an offline raid)")


# --- C3.5b: busy and a failed connect; L9 Esc -----------------------------------

func test_failures() -> void:
	print("-- busy, a failed connect, cancel")
	var path := _local_profile()
	var d := _director(["--director-seat-ttl", "1"])
	var replies := [0]
	d.director.reply.connect(func(_n2: int, _msg: Dictionary) -> void: replies[0] += 1)
	NetLaunch.online = _online(d.port, "a")
	var max_instances := d.director.max_instances
	d.director.max_instances = 0
	check(await _dock(&"derelict_a") == NetRaid.LOGIN_FAILED_SCENE, "a busy director refuses")
	check(_failure().slice(1) == [FindingRaid.TITLE_REFUSED, NetAuth.message_for("busy")] and NetLaunch.net_disabled,
			"L9 'Could not join a raid' and why, with net_disabled set")
	d.director.max_instances = max_instances
	check(await _dock(&"derelict_a") == Boot.NET_SCENE and replies[0] == 2,
			"C3.5b after a busy refusal the next dock asks the director again")
	NetLaunch.pending["port"] = randi_range(48001, 49000) # nothing listens there
	var c := _join()
	# NetRaid counts frame deltas, which run slower than real time under the harness's one physics step a frame.
	await H.wait(func() -> bool: return _went != "", "the connect to fail", NetRaid.CONNECT_TIMEOUT_SEC * 4.0)
	check(_failure() == [NetRaid.LOGIN_FAILED_SCENE, PlaytestJoin.TITLE_NO_JOIN, "Could not connect to the server."]
			and not NetLaunch.rejoin, "L9 a failed connect to the instance says so, without Join again (%s)" % [_failure()])
	H.free_branch(c)
	await _sleep(1.0)
	var went := await _dock(&"derelict_a")
	check(went == Boot.NET_SCENE and replies[0] == 3,
			"C3.5b after a failed connect the next dock asks the director again")
	check(d.director._locks.keys() == ["dev_t_a"], "C3.5b and with the same login (%s)" % [d.director._locks.keys()])
	check(not ShipState.raid_from_space and _json(path).scav_ready_at == 0,
			"C3.5b none of it started an offline raid or boarded locally")
	# Esc / pad B on the screen.
	NetLaunch.online = _online(d.port, "b")
	_launcher(d).hold = true
	FindingRaid.derelict = "derelict_b"
	_went = ""
	var f := _screen()
	await H.wait(func() -> bool: return d.director._locks.has("dev_t_b"), "b's request to wait")
	var cancel := InputEventAction.new()
	cancel.action = "ui_cancel"
	cancel.pressed = true
	root.push_input(cancel)
	await H.wait(func() -> bool: return _went != "", "the cancel")
	check(_went == Boot.SPACE_SCENE, "L9 Esc on the screen returns to the space map")
	f.free()
	await H.wait(func() -> bool: return d.director._locks.get("dev_t_b", {}).get("state", "") == "", "the director's cancel")
	check(not d.director._locks.has("dev_t_b"), "L9, C3.10 and cancels the request")


# --- C3.4c: the stash-full step and a lost connection ----------------------------

func test_summary_lost() -> void:
	print("-- the stash-full step online")
	var d := _director()
	for online: bool in [true, false]:
		var who := "c" if online else "e"
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(NetHarness.PROFILE_DIR))
		var p := Profile.new()
		p.path = "%s/dev_t_%s.json" % [NetHarness.PROFILE_DIR, who]
		for i in 40:
			p.stash.auto_place(ItemStack.new(ItemRegistry.get_def(&"alien_alloy"), 1))
		p.loadout.place(ItemStack.new(ItemRegistry.get_def(&"rifle"), 1), Vector2i(0, 0))
		check(p.save(), "fixture: a full stash and a rifle")
		NetLaunch.online = _online(d.port, who)
		var a := await _answer(d, who)
		var config := _online(d.port, who)
		config.merge({"mode": NetLaunch.Mode.CLIENT, "host": a.host, "port": a.port, "online": online}, true)
		if not online:
			config.erase("online") # the process is online; this raid is not (M1)
		NetLaunch.pending = config
		var c := _join()
		if not await _joined(c, who + " to join"):
			return
		var s: NetRaid = _instances[a.port]
		_peer(s, "dev_t_" + who).run.end(Raid.Outcome.EXTRACTED)
		if not await H.wait(func() -> bool: return c.summary != null and c.summary.reconciling(), who + "'s step"):
			return
		var head := c.summary.reconcile_head.text
		if online:
			check(head.begins_with("STASH FULL") and head.contains("3 minutes"),
					"C3.4c the online step's heading names the 3-minute limit (%s)" % head)
		else:
			check(head.begins_with("STASH FULL") and not head.contains("minutes"),
					"C3.4c without an online raid the heading is as before (%s)" % head)
		s.multiplayer.multiplayer_peer.disconnect_peer(c.my_id)
		if not await H.wait(func() -> bool: return not c.summary.reconciling(), "the step to close", 4.0):
			return
		var sum := c.summary
		check(sum.box.visible and not sum.continue_button.disabled and sum.lost_label != null
				and sum.lost_label.text == RaidSummary.LOST_OVERFLOW,
				"C3.4c the disconnect closes the step, enables Continue and says what happened")
		_went = ""
		sum.continue_now()
		check(_went == NetRaid.MENU_SCENE, "C3.4c Continue returns to the title route")
		H.free_branch(c)


# --- C3.3, E8: a reply the client must not act on -------------------------------

func test_screen_replies() -> void:
	print("-- the screen and a bad reply")
	var door := FakeDoor.new()
	_raws.append(door)
	NetLaunch.online = _online(door.port, "a")
	FindingRaid.derelict = "derelict_a"
	var long := "h".repeat(DirectorProtocol.MAX_HOST + 1)
	for reply: String in ['{"result":"assigned","host":"","port":5000}',
			'{"result":"assigned","host":"%s","port":5000}' % long, '{"result":"assigned","host":"h","port":0}',
			'{"result":"assigned","host":"h","port":70000}', '{"result":"assigned","host":"h","port":1.5}',
			'{"result":"assigned","host":5,"port":5000}', '{"result":"assigned","host":"h","port":5000,"seed":1}',
			'{"result":"refused","code":""}', 'nonsense']:
		door.answer = reply.to_utf8_buffer()
		NetLaunch.pending = {}
		var went := await _find()
		check(went == NetRaid.LOGIN_FAILED_SCENE and NetLaunch.pending.is_empty()
				and _failure().slice(1) == [PlaytestJoin.TITLE_NO_JOIN, PlaytestJoin.UNREADABLE],
				"C3.3, E8 reply %s reaches the failure screen" % reply.left(60))
	door.answer = '{"result":"assigned","host":"127.0.0.1","port":5000}'.to_utf8_buffer()
	check(await _find() == Boot.NET_SCENE and NetLaunch.pending.port == 5000, "E8 control: a good reply is acted on")
	door.answer = '{"result":"refused","code":"version"}'.to_utf8_buffer()
	await _find()
	check(_failure() == [NetRaid.LOGIN_FAILED_SCENE, PlaytestJoin.reject_title("version"), NetAuth.message_for("version")],
			"L9 a login refusal keeps the login titles")
	door.peer.close()
	NetLaunch.online = _online(randi_range(48001, 49000), "a")
	await _find()
	check(_failure().slice(1) == [PlaytestJoin.TITLE_NO_JOIN, "Could not connect to the server."],
			"an unreachable director says the server cannot be reached")


# --- L3: a client whose game freezes ----------------------------------------------

func test_frozen_client() -> void:
	print("-- a frozen client")
	var d := _director()
	_launcher(d).hold = true
	var a := _ask(d, "a")
	await H.wait(func() -> bool: return d.director._locks.has("dev_t_a"), "a's request")
	_askers.erase(a) # frozen: nothing steps its client
	_launcher(d).release()
	await _sleep(8.0)
	check(a.result == "" and d.director._locks.has("dev_t_a"), "L3 fixture: it was answered while frozen")
	_askers.append(a)
	await H.wait(func() -> bool: return a.result != "", "the frozen client's answer", 3.0)
	check(a.result == "assigned", "L3 a client frozen for 8 s still gets its answer (%s)" % a.result)


# --- limits: a rejected connection that never says goodbye --------------------------

func test_silent_rejects() -> void:
	print("-- rejected connections that go silent")
	var d := _director()
	d.request_timeout = 60.0 # the accepted ones stay
	SmallPackets.set_per_address(d._peer, 20) # all 20 past the relay (#836), so the director's own cap rejects them
	var held: Array[Raw] = []
	for i in 20:
		held.append(Raw.new(d.port))
	await H.wait(func() -> bool:
		for r in held:
			if not r.connected():
				r.poll()
		return held.all(func(r: Raw) -> bool: return r.connected()), "20 connections from one address", 5.0)
	for r in held:
		r.peer.host.flush() # their last word: from here nothing reads or answers
	var used := func() -> int:
		return d._peer.host.get_peers().filter(func(p: ENetPacketPeer) -> bool:
			return p.get_state() != ENetPacketPeer.STATE_DISCONNECTED).size()
	await H.wait(func() -> bool: return used.call() == 20, "the server to have all 20", 3.0)
	await H.wait(func() -> bool: return used.call() <= d.max_per_address, "the rejected ones' places", 8.0)
	check(d._conns.size() == 8 and used.call() == 8,
			"limits: a rejected connection that goes silent frees its place within 8 s (%d of 20 left)" % used.call())


# --- the screen's prompt, and what counts as a player's game ------------------------

func test_prompt_and_recording() -> void:
	print("-- prompt, recording, early failure")
	NetLaunch.online = _online(randi_range(48001, 49000), "a")
	_went = ""
	var f := _screen()
	var press := InputEventJoypadButton.new()
	press.pressed = true
	InputDevice.note(press)
	var pad: String = f.cancel_hint.text
	var key := InputEventKey.new()
	key.pressed = true
	InputDevice.note(key)
	check(pad == "B: cancel" and f.cancel_hint.text == "Escape: cancel",
			"the cancel prompt follows the active device (%s, %s)" % [pad, f.cancel_hint.text])
	f.free()
	check(not CallLink.records_here("Windows", false, PackedStringArray(["--director"])), "a windowed director records nothing")
	var c := DirectorClient.new()
	c.ticket_provider = func() -> PackedByteArray: return PackedByteArray()
	c.start({"online_host": "127.0.0.1", "port": 1}, POOL)
	c.step()
	c.close()
	var ref: WeakRef = weakref(c)
	c = null
	check(ref.get_ref() == null, "a client that failed early is freed")
