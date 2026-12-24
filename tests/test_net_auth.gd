extends SceneTree
## Login (#156, design.md "Login (#156)"). Run: godot --headless --path . -s tests/test_net_auth.gd
## In-process like tests/test_net_profile.gd: server branches and client branches over real ENet on 127.0.0.1. The headless
## tests log in with the debug login; Steam is a stubbed validator (tests/stub_auth_validator.gd). Scenarios:
##   units: ids, the dev-login rule (flag AND debug build), reject codec, hello with a ticket, launch flags, Steam reply parsing
##   (a) a server WITHOUT --allow-dev-login rejects a dev login: reject code, message, no avatar, no profile
##   (b) a server with it accepts a dev login: the id is dev_<name>, and a dev name cannot pose as a Steam id
##   (c) stubbed Steam: an invalid ticket is rejected; a valid one maps to a stable steam_<id> and the same stored profile; (#363) a held avatar is reattached by a valid ticket of the same account, not by a bad one
##   (d) no Steam validator configured: tickets are refused as unavailable; a client with no credential never connects
##   (e) a peer that drops while its ticket is being validated gets no avatar and breaks nothing
## Server profiles are written under a per-run dir user://test_net_auth_profiles_<pid>/ (#512) and removed at the end.

const SEED := 4242
const WATCHDOG_SEC := 60.0
const NET_TIMEOUT_SEC := 10.0
const STEAM_A := "76561198000000001"
const STEAM_B := "76561198000000002"
const TICKET_A1 := [1, 2, 3, 4, 5]
const TICKET_A2 := [9, 9, 9] # a second, different ticket for the same Steam account
const TICKET_B := [7, 7, 7, 7]
const TICKET_BAD := [6, 6]

var _checks := 0
var _failures := 0
var _branches: Array[SubViewport] = []
var _raids: Array[NetRaid] = []
var _stub := StubAuthValidator.new()
var _pdir := "user://test_net_auth_profiles_%d" % OS.get_process_id() # #512: this run's own profile dir


func _initialize() -> void:
	Engine.max_physics_steps_per_frame = 1
	create_timer(WATCHDOG_SEC, true, false, true).timeout.connect(func() -> void:
		print("FAIL: watchdog (%.0f s)" % WATCHDOG_SEC)
		_cleanup()
		quit(1))
	await process_frame
	_cleanup_files()
	await test_units()
	await scenario_dev_refused()
	await scenario_dev_accepted()
	await scenario_steam()
	await scenario_unconfigured()
	await scenario_drop_during_validation()
	_cleanup()
	print("net auth tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func _bytes(a: Array) -> PackedByteArray:
	return PackedByteArray(a)


# --- units ----------------------------------------------------------------------

func test_units() -> void:
	check(NetAuth.dev_player_id("alice") == "dev_alice" and NetAuth.dev_player_id("A".repeat(28)) == "dev_" + "A".repeat(28),
		"a dev name gives dev_<name>, up to 28 characters")
	for bad in ["", "A".repeat(29), "a b", "../x", "a.b", "é", "a\n", 5, null]:
		check(NetAuth.dev_player_id(bad) == "", "dev name %s is invalid" % [bad])
	check(ProfileStore.valid_id(NetAuth.dev_player_id("A".repeat(28))), "the longest dev id is a valid profile id")
	check(NetAuth.steam_player_id(STEAM_A) == "steam_" + STEAM_A and ProfileStore.valid_id("steam_" + STEAM_A),
		"a SteamID64 gives steam_<id>, a valid profile id")
	for bad in ["", "1234", STEAM_A + "0", "7656119800000000x", "../../../x", STEAM_A + "\n", 7, null]:
		check(NetAuth.steam_player_id(bad) == "", "steam id %s is invalid" % [bad])
	# The dev-login rule: the server flag AND a debug build. A release build refuses whatever the flag says.
	check(NetAuth.dev_login("alice", true, true).ok and NetAuth.dev_login("alice", true, true).player_id == "dev_alice",
		"dev login: flag on, debug build -> accepted")
	check(NetAuth.dev_login("alice", false, true).error == "dev_disabled", "dev login: flag off -> dev_disabled")
	check(NetAuth.dev_login("alice", true, false).error == "dev_disabled", "dev login: release build, flag on -> dev_disabled")
	check(NetAuth.dev_login("alice", false, false).error == "dev_disabled", "dev login: release build, flag off -> dev_disabled")
	check(NetAuth.dev_login("bad name", true, true).error == "bad_name", "dev login: a bad name -> bad_name")
	# Reject packets.
	check(NetAuth.decode_reject(NetAuth.encode_reject("invalid_ticket")) == "invalid_ticket", "reject codec round trip")
	check(NetAuth.decode_reject(PackedByteArray([0x48, 65, 66])) == "" and NetAuth.decode_reject(PackedByteArray([0x52])) == "",
		"a non-reject or empty reject packet decodes to nothing")
	for code: String in NetAuth.MESSAGES:
		check(not NetAuth.message_for(code).is_empty(), "reject code %s has a message" % code)
	check(NetAuth.message_for("???") == "The server refused the login.", "an unknown reject code gets a generic message")
	# The hello carries a ticket of the maximum size, and refuses one past it.
	var big := PackedByteArray()
	big.resize(NetAuth.MAX_TICKET_BYTES)
	var h := NetRaid.decode_hello(NetRaid.encode_hello(NetRaid.PROTOCOL_VERSION, "tok", NetAuth.KIND_STEAM, big))
	check(h.size() == 4 and h[1] == NetAuth.KIND_STEAM and (h[2] as PackedByteArray).size() == NetAuth.MAX_TICKET_BYTES
		and h[3] == "tok", "a hello carries a maximum-size Steam ticket and the token")
	big.resize(NetAuth.MAX_TICKET_BYTES + 100)
	check(NetRaid.decode_hello(NetRaid.encode_hello(NetRaid.PROTOCOL_VERSION, "", NetAuth.KIND_STEAM, big)).is_empty(),
		"a hello past the size cap is malformed")
	# Launch flags: debug builds read the dev-login flags; a release build reports an error instead.
	var r := NetLaunch.parse(PackedStringArray(["--connect", "h", "--dev-login", "alice"]), true)
	check(r.dev_login == "alice" and r.error == "" and not r.allow_dev_login, "--dev-login <name> is read in a debug build")
	r = NetLaunch.parse(PackedStringArray(["--server", "--allow-dev-login"]), true)
	check(r.allow_dev_login and r.error == "", "--allow-dev-login is read in a debug build")
	r = NetLaunch.parse(PackedStringArray(["--server"]), true)
	check(not r.allow_dev_login, "a server has dev login off unless --allow-dev-login is given")
	r = NetLaunch.parse(PackedStringArray(["--connect", "h", "--dev-login", "alice"]), false)
	check(r.error != "" and r.dev_login == "", "--dev-login in a release build is an error and is not honoured")
	r = NetLaunch.parse(PackedStringArray(["--server", "--allow-dev-login"]), false)
	check(r.error != "" and not r.allow_dev_login, "--allow-dev-login in a release build is an error and is not honoured")
	check(Boot.net_decision(r) == "exit", "a release server given --allow-dev-login exits instead of running")
	check(NetLaunch.parse(PackedStringArray(["--connect", "h", "--dev-login"]), true).error != "", "--dev-login needs a name")
	check(NetLaunch.parse(PackedStringArray(["--connect", "h", "--dev-login", "bad name!"]), true).error != "", "--dev-login rejects a bad name")
	# Steam Web API replies.
	var ok_body := '{"response":{"params":{"result":"OK","steamid":"%s","ownersteamid":"%s","vacbanned":false,"publisherbanned":false}}}' % [STEAM_A, STEAM_A]
	var res := SteamWebValidator.parse_response(ok_body)
	check(res.ok and res.steam_id == STEAM_A, "an OK reply maps to its SteamID")
	for body in ['{"response":{"error":{"errorcode":3,"errordesc":"Invalid ticket"}}}',
			'{"response":{"params":{"result":"Failure"}}}',
			'{"response":{"params":{"result":"OK","steamid":"abc"}}}',
			'{"response":{"params":{"result":"OK","steamid":"%s","publisherbanned":true}}}' % STEAM_A,
			'{"response":{"params":{"result":"OK"}}}']:
		res = SteamWebValidator.parse_response(body)
		check(not res.ok and res.error == "invalid_ticket", "a bad reply is an invalid ticket: %s" % body.left(48))
	for body in ["", "not json", "[]", '{"x":1}', '{"response":5}']:
		res = SteamWebValidator.parse_response(body)
		check(not res.ok and res.error == "unavailable", "an unreadable reply is unavailable: '%s'" % body)
	# Configuration: no app id or key -> every ticket is unavailable; the key only ever appears in the request URL.
	var web := SteamWebValidator.new()
	check(not web.is_configured(), "a validator with no app id or key is not configured")
	res = await web.validate(_bytes(TICKET_A1))
	check(not res.ok and res.error == "unavailable", "an unconfigured validator refuses every ticket as unavailable")
	web.app_id = "480"
	web.web_key = "KEY-SECRET"
	check(web.is_configured(), "a validator with an app id and key is configured")
	var url := web.build_url(_bytes(TICKET_A1))
	check(url.begins_with(SteamWebValidator.ENDPOINT) and "appid=480" in url and "ticket=0102030405" in url,
		"the request names the app and the hex ticket")
	# (#583) Configuration is strict: a positive integer app id and a non-blank key. Fields are set directly, never from the environment.
	for bad_id in ["0", "-5", "abc", ""]:
		web.app_id = bad_id
		web.web_key = "KEY-SECRET"
		check(not web.is_configured(), "app id '%s' is not configured" % bad_id)
	for bad_key in ["", " \n", "   ", "\t"]:
		web.app_id = "480"
		web.web_key = bad_key
		check(not web.is_configured(), "a blank key (%d chars) is not configured" % bad_key.length())
	web.app_id = "480"
	web.web_key = "KEY-SECRET"
	check(web.is_configured(), "app id 480 with a real-looking key is configured")
	# validate() guard paths return before any HTTPRequest is created: no network, no child added to the host.
	var host := Node.new()
	root.add_child(host)
	var unconf := SteamWebValidator.new()
	unconf._host = host
	res = await unconf.validate(_bytes(TICKET_A1))
	check(not res.ok and res.error == "unavailable" and host.get_child_count() == 0, "unconfigured with a host: unavailable, no request")
	var nohost := SteamWebValidator.new()
	nohost.app_id = "480"
	nohost.web_key = "KEY-SECRET"
	res = await nohost.validate(_bytes(TICKET_A1))
	check(not res.ok and res.error == "unavailable", "configured but no host: unavailable")
	var orphan := Node.new() # not in the tree
	var offtree := SteamWebValidator.new()
	offtree.app_id = "480"
	offtree.web_key = "KEY-SECRET"
	offtree._host = orphan
	res = await offtree.validate(_bytes(TICKET_A1))
	check(not res.ok and res.error == "unavailable" and orphan.get_child_count() == 0, "configured, host outside the tree: unavailable")
	orphan.free()
	var live := SteamWebValidator.new()
	live.app_id = "480"
	live.web_key = "KEY-SECRET"
	live._host = host
	res = await live.validate(PackedByteArray())
	check(not res.ok and res.error == "invalid_ticket" and host.get_child_count() == 0, "an empty ticket is invalid_ticket, no request")
	var huge := PackedByteArray()
	huge.resize(NetAuth.MAX_TICKET_BYTES + 1)
	res = await live.validate(huge)
	check(not res.ok and res.error == "invalid_ticket" and host.get_child_count() == 0, "an oversize ticket is invalid_ticket, no request")
	host.free()


# --- harness --------------------------------------------------------------------

func _branch(branch_name: String, config := {}) -> NetRaid:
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
	for k in config:
		raid.config[k] = config[k]
	vp.add_child(raid)
	_raids.append(raid)
	return raid


func _server(branch_name: String, config := {}, validator: AuthValidator = null) -> NetRaid:
	var s := _branch(branch_name, config)
	s.auth = validator
	s.spawn_mobs = false # a login test: no mobs (#266)
	s.profiles.dir = _pdir # #512: before start_server, which reads the dir for the avoid list
	for attempt in 2:
		var port := randi_range(20000, 45000)
		if s.start_server("127.0.0.1", port, SEED) == OK:
			s.set_meta(&"port", port)
			return s
	check(false, "server %s binds a port" % branch_name)
	return s


func _client(branch_name: String, s: NetRaid, config := {}, ticket := []) -> NetRaid:
	var c := _branch(branch_name, config)
	if not ticket.is_empty():
		var t := _bytes(ticket)
		c.ticket_provider = func() -> PackedByteArray: return t
	return c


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


func _stored(s: NetRaid, id: String) -> Profile:
	return Profile.load_profile(s.profiles.path_for(id))


# --- (a) ------------------------------------------------------------------------

func scenario_dev_refused() -> void:
	print("-- (a) a server without --allow-dev-login rejects the dev login")
	var s := _server("Sa") # allow_dev_login stays false
	var c := _client("Ca", s, {"dev_login": "t156_mallory"})
	var codes := []
	c.login_failed.connect(func(code: String) -> void: codes.append(code))
	check(c.start_client("127.0.0.1", s.get_meta(&"port")) == OK, "the dev-login client starts")
	await _wait(func() -> bool: return s.refused > 0 and not codes.is_empty(), "the server to refuse and the client to hear why")
	await _ticks(10)
	check(codes == ["dev_disabled"] and c.login_error == "dev_disabled", "the client is told dev_disabled")
	check(NetAuth.message_for(c.login_error) == "This server does not allow the debug login.", "the client has a clear message to show")
	check(s.server.peers.is_empty() and s.avatars_node.get_child_count() == 0, "no avatar was spawned")
	check(c.client == null and c.profile == null, "the client got no raid_info and no profile")
	check(not FileAccess.file_exists(s.profiles.path_for("dev_t156_mallory")), "no profile was created for the refused name")
	check(c.multiplayer.multiplayer_peer == null, "the failed client closed its connection (it returns to the title)")


# --- (b) ------------------------------------------------------------------------

func scenario_dev_accepted() -> void:
	print("-- (b) the debug login on a server that allows it")
	var s := _server("Sb", {"allow_dev_login": true})
	var c := _client("Cb", s, {"dev_login": "t156_alice"})
	check(c.start_client("127.0.0.1", s.get_meta(&"port")) == OK, "the dev client starts")
	await _wait(func() -> bool: return c.profile != null, "the dev client to receive its profile")
	check(s.server.peers[c.my_id].player_id == "dev_t156_alice", "the server derived the id dev_t156_alice")
	# A dev name cannot pose as a Steam id: the namespaces differ.
	var d := _client("Db", s, {"dev_login": "steam_" + STEAM_A})
	check(d.start_client("127.0.0.1", s.get_meta(&"port")) == OK, "a client with a steam-looking dev name starts")
	await _wait(func() -> bool: return d.profile != null, "it to be accepted as a dev login")
	check(s.server.peers[d.my_id].player_id == "dev_steam_" + STEAM_A, "it is dev_steam_<id>, never steam_<id>")
	# Two connections cannot share one dev id.
	var e := _client("Eb", s, {"dev_login": "t156_alice"})
	var refused0 := s.refused
	e.start_client("127.0.0.1", s.get_meta(&"port"))
	await _wait(func() -> bool: return s.refused > refused0 and e.login_error != "", "the duplicate dev login to be refused and the client to hear why")
	check(e.login_error == "in_use" and e.profile == null, "the duplicate is refused (in_use) and gets no profile")


# --- (c) ------------------------------------------------------------------------

func scenario_steam() -> void:
	print("-- (c) stubbed Steam validation")
	_stub.tree = self
	_stub.add(_bytes(TICKET_A1), STEAM_A)
	_stub.add(_bytes(TICKET_A2), STEAM_A)
	_stub.add(_bytes(TICKET_B), STEAM_B)
	var s := _server("Sc", {}, _stub) # no --allow-dev-login: Steam is the only way in
	var port: int = s.get_meta(&"port")
	# An invalid ticket is rejected.
	var bad := _client("Cbad", s, {}, TICKET_BAD)
	var refused0 := s.refused
	check(bad.start_client("127.0.0.1", port) == OK, "the client with an unknown ticket starts")
	await _wait(func() -> bool: return bad.login_error != "", "the invalid ticket to be rejected")
	check(bad.login_error == "invalid_ticket" and s.refused == refused0 + 1, "the invalid ticket is rejected with invalid_ticket")
	check(s.server.peers.is_empty() and bad.profile == null and bad.client == null, "no avatar, raid_info or profile for it")
	# A valid ticket maps to the Steam id.
	var a1 := _client("Ca1", s, {}, TICKET_A1)
	check(a1.start_client("127.0.0.1", port) == OK, "the client with a valid ticket starts")
	await _wait(func() -> bool: return a1.profile != null, "the valid ticket to be accepted")
	var pid := "steam_" + STEAM_A
	check(s.server.peers[a1.my_id].player_id == pid, "the valid ticket maps to the player id %s" % pid)
	# Make the profile distinctive on the server, save it, then leave.
	var sp: Profile = s.server.peers[a1.my_id].profile
	sp.credits = 4321
	sp.save()
	check(_stored(s, pid).credits == 4321, "the server stored the profile under the Steam id")
	# #268 (Q23): a peer that leaves mid-raid keeps its id in use; its run ends first (killed: KIA), so it leaves as today.
	var av1: Player = s.server.peers[a1.my_id].avatar
	av1.take_damage(1.0e6, Vector2.LEFT, av1.global_position, null)
	await _wait(func() -> bool: return not s.server.peers[a1.my_id].in_raid, "the first session's raid result")
	a1.multiplayer.multiplayer_peer.close()
	await _wait(func() -> bool: return s.server.peers.is_empty(), "the server to drop the first session")
	# #268 F2 (T1): one run per player per raid: the same account (another ticket) cannot come back into this raid.
	var again := _client("Ca1b", s, {}, TICKET_A2)
	again.start_client("127.0.0.1", port)
	await _wait(func() -> bool: return again.login_error != "", "the same account's rejoin to this raid to be refused")
	check(again.login_error == "played" and s.server.peers.is_empty(), "the same account cannot rejoin the raid it already played (played)")
	# The next raid (a new server process, the same profile store): the same account is welcome there.
	s = _server("Sc2", {}, _stub)
	port = s.get_meta(&"port")
	# Stable: the same account, even with a different ticket, gets the same id and profile.
	var a2 := _client("Ca2", s, {}, TICKET_A2)
	a2.start_client("127.0.0.1", port)
	await _wait(func() -> bool: return a2.profile != null, "the second ticket of the same account to be accepted")
	check(s.server.peers[a2.my_id].player_id == pid and a2.profile.credits == 4321,
		"a later session (another ticket, same account) is the same player id with the same stored profile")
	# A different account is a different player and a fresh profile.
	var b := _client("Cb2", s, {}, TICKET_B)
	b.start_client("127.0.0.1", port)
	await _wait(func() -> bool: return b.profile != null, "the other account to be accepted")
	check(s.server.peers[b.my_id].player_id == "steam_" + STEAM_B and b.profile.credits == Profile.STARTING_CREDITS,
		"another Steam account is another player id with a fresh profile")
	# The same account twice at once is refused.
	var dup := _client("Cdup", s, {}, TICKET_A1)
	dup.start_client("127.0.0.1", port)
	await _wait(func() -> bool: return dup.login_error != "", "the concurrent duplicate to be refused")
	check(dup.login_error == "in_use" and s.server.peers.size() == 2, "the same account twice at once is refused (in_use)")
	# #363: the account's avatar is held after its drop; a bad ticket cannot take it, another valid ticket of the same
	# account (the validated id is the only identity) gets it back.
	var a2_id := a2.my_id
	var pa2: NetServer.Peer = s.server.peers[a2_id]
	a2.multiplayer.multiplayer_peer.close()
	await _wait(func() -> bool: return pa2.disconnected, "the server to hold the second session's avatar")
	var rbad := _client("Crbad", s, {}, TICKET_BAD)
	rbad.start_client("127.0.0.1", port)
	await _wait(func() -> bool: return rbad.login_error != "", "the bad ticket's reconnect to be refused")
	check(rbad.login_error == "invalid_ticket" and pa2.disconnected and s.server.peers.has(a2_id),
		"#363: an invalid ticket cannot take the held avatar (invalid_ticket), which stays held")
	var back := _client("Ca1c", s, {}, TICKET_A1)
	back.start_client("127.0.0.1", port)
	await _wait(func() -> bool: return back.profile != null and not pa2.disconnected, "the same account to reattach")
	check(back.my_id == a2_id and s.server.peers.size() == 2 and s.server.peers[a2_id] == pa2 and pa2.remote,
		"#363: the same Steam account logging in again within the window reattaches to its held avatar")
	# A dev login cannot get in here, and the validator never saw it.
	var calls0 := _stub.calls
	var dev := _client("Cdev", s, {"dev_login": "t156_x"})
	dev.start_client("127.0.0.1", port)
	await _wait(func() -> bool: return dev.login_error != "", "the dev login to be refused on a Steam-only server")
	check(dev.login_error == "dev_disabled" and _stub.calls == calls0, "a dev login on a server without the flag is refused without asking Steam")


# --- (d) ------------------------------------------------------------------------

func scenario_unconfigured() -> void:
	print("-- (d) no Steam validator / no credential")
	var s := _server("Sd") # auth stays the environment-configured validator; the test env has no key
	check(not (s.auth as SteamWebValidator).is_configured(), "the default server validator is unconfigured without the environment")
	var c := _client("Cd", s, {}, TICKET_A1)
	c.start_client("127.0.0.1", s.get_meta(&"port"))
	await _wait(func() -> bool: return c.login_error != "", "the ticket to be refused")
	check(c.login_error == "unavailable" and s.server.peers.is_empty(), "an unconfigured server refuses every ticket as unavailable")
	# A client with neither a debug login nor a Steam ticket never connects.
	var n := _branch("Nd")
	var codes := []
	n.login_failed.connect(func(code: String) -> void: codes.append(code))
	check(n.start_client("127.0.0.1", s.get_meta(&"port")) == ERR_UNAUTHORIZED, "a client with no credential does not start")
	await _ticks(3)
	check(codes == ["no_steam"] and n.multiplayer.multiplayer_peer == null,
		"it reports no_steam and never connects (message: %s)" % NetAuth.message_for("no_steam"))


# --- (e) ------------------------------------------------------------------------

func scenario_drop_during_validation() -> void:
	print("-- (e) a peer that drops while Steam is being asked")
	_stub.hold = true
	var s := _server("Se", {}, _stub)
	var c := _client("Ce", s, {}, TICKET_A1)
	var calls0 := _stub.calls
	c.start_client("127.0.0.1", s.get_meta(&"port"))
	await _wait(func() -> bool: return _stub.calls > calls0, "the server to start validating")
	var gone := [false]
	s.multiplayer.peer_disconnected.connect(func(_id: int) -> void: gone[0] = true)
	c.multiplayer.multiplayer_peer.close()
	await _wait(func() -> bool: return gone[0], "the server to see the peer leave while it is still validating")
	await _ticks(30)
	_stub.hold = false
	await _ticks(30)
	check(s.server.peers.is_empty() and s.avatars_node.get_child_count() == 0, "no avatar appeared for the peer that left")
	var d := _client("De", s, {}, TICKET_B)
	d.start_client("127.0.0.1", s.get_meta(&"port"))
	await _wait(func() -> bool: return d.profile != null, "a later client to log in normally")
	check(s.server.peers.size() == 1, "the server carried on")


# --- cleanup --------------------------------------------------------------------

func _cleanup_files() -> void:
	var dir := ProjectSettings.globalize_path(_pdir) # #512: this run's own dir, never the shared user://server_profiles
	if not DirAccess.dir_exists_absolute(dir):
		return
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	DirAccess.remove_absolute(dir)


func _cleanup() -> void:
	for raid in _raids:
		if is_instance_valid(raid):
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
