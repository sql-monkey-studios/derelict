class_name DirectorServer
extends Node
## The raid director process (--director, #801, plan 81 L9-L11; design.md "Director front door and online docking"):
## it wires InstanceDirector to its instance link and to the front door, an ENet listener behind SmallPackets that takes
## one request per connection, checks the login by the raid server's own rules and answers with a host and port, or a
## reject code.
##
## Each frame (step): link events, then the director's timers, then front-door cancels and requests. Every time here is
## on the director's clock. Nothing a client sends is used as a path, a host, a port or a seed.

const MAX_CONNECTIONS := 64
const REQUEST_TIMEOUT_SEC := NetRaid.HELLO_TIMEOUT_SEC
const VALIDATE_TIMEOUT_SEC := NetRaid.VALIDATE_TIMEOUT_SEC
## A client closes as soon as it has its answer; one that does not is dropped after this. Long, because a drop takes back
## an answer the client has not read yet, and a game can freeze for longer than 5 s (#819).
const REPLY_GRACE_SEC := 12.0
## ENet's patience with a front-door connection, as long for the same reason; a client that vanished then frees its place.
const PEER_TIMEOUT_MIN_MSEC := 12000
const PEER_TIMEOUT_MAX_MSEC := 15000
## The same for one over MAX_PER_ADDRESS; its relay place goes after 1 s too.
const REJECTED_TIMEOUT_MIN_MSEC := 500
const REJECTED_TIMEOUT_MAX_MSEC := 1000
## Connections at once from one remote address; one more is dropped.
const MAX_PER_ADDRESS := 8
## Steam checks cost Web API quota: at most this many in flight, and this many per address in CHECK_WINDOW_SEC.
const MAX_CHECKS := 16
const CHECKS_PER_WINDOW := 10
const CHECK_WINDOW_SEC := 60.0
## Addresses the rate limit remembers at once; with all taken, a new one is refused.
const MAX_CHECK_ADDRESSES := 1024

enum State { SILENT, CHECKING, WAITING, ANSWERED }


class Conn:
	var n := 0 ## the director's name for it: ENet may hand a peer id out again
	var state := State.SILENT
	var since := 0.0 ## silent: connected at; checking: the check began; answered: answered at
	var relay_port := 0 ## the port ENet sees it on (SmallPackets)
	var address := "" ## its real address (SmallPackets)


var launcher: InstanceLauncher
var director: InstanceDirector
var link: DirectorLink
var auth: AuthValidator ## the Steam check; tests set a stub before start()
var debug_build := OS.is_debug_build()
var request_timeout := REQUEST_TIMEOUT_SEC
var validate_timeout := VALIDATE_TIMEOUT_SEC
var max_per_address := MAX_PER_ADDRESS
var max_checks := MAX_CHECKS
var checks_per_window := CHECKS_PER_WINDOW
## Tests only: the director's directory and host lock port, in a release build too (which strips the flags for them).
var test_dir := ""
var test_lock_port := 0
var port := 0
var _peer: ENetMultiplayerPeer
var _conns := {} # ENet peer id -> Conn
var _ids := {} # Conn.n -> ENet peer id
var _next := 1
var _checked: Array[Array] = [] # [n, validator result, derelict, arrival time]
var _allow_dev := false
var _token := ""
var _wrong_tokens := {}
var _checking := 0 # Steam checks the validator has not returned from, their clients gone or not
var _check_times := {} # address -> director times of its checks within the window


func _init(p_launcher: InstanceLauncher = null) -> void:
	launcher = p_launcher if p_launcher != null else LocalProcessLauncher.new()


## Why the flags cannot start a director, or "".
static func startup_error(config: Dictionary) -> String:
	if str(config.public_host) == "" and str(config.bind) in ["0.0.0.0", "::", "*"]:
		return "--bind %s is every address: give --public-host, the address clients are told to join" % config.bind
	return ""


## The debug flags the director passes on to every instance; none in a release build.
static func instance_args(config: Dictionary, debug: bool) -> PackedStringArray:
	var args := PackedStringArray()
	if not debug:
		return args
	if config.get("allow_dev_login", false):
		args.append("--allow-dev-login")
	if config.get("mob_ignore_peers", false):
		args.append("--net-mob-ignore-peers")
	if float(config.get("director_raid_duration", 0.0)) > 0.0:
		args.append_array(["--net-raid-duration", str(config.director_raid_duration)])
	if float(config.get("orphan_sec", 0.0)) > 0.0:
		args.append_array(["--director-orphan-sec", str(config.orphan_sec)])
	if str(config.get("token", "")) != "":
		args.append_array(["--net-token", str(config.token)])
	return args


## Start the director from the parsed flags (NetLaunch.parse). "" or why it must not run.
func start(config: Dictionary) -> String:
	var error := startup_error(config)
	if error != "":
		return error
	var hooks := config if debug_build else NetLaunch.parse(PackedStringArray(), false)
	_allow_dev = bool(hooks.allow_dev_login)
	_token = str(hooks.token)
	port = int(config.port)
	var dir: String = hooks.director_dir if hooks.director_dir != "" else "user://director"
	if test_dir != "":
		dir = test_dir
	director = InstanceDirector.new(launcher, DirectorRegistry.new(dir))
	director.host = config.public_host if config.public_host != "" else config.bind
	director.max_instances = int(config.max_instances)
	if float(hooks.director_min_left) > 0.0:
		director.min_left = hooks.director_min_left
	if float(hooks.director_raid_duration) > 0.0:
		director.raid_duration = hooks.director_raid_duration
	if float(hooks.director_seat_ttl) > 0.0:
		director.seat_ttl = hooks.director_seat_ttl
	if float(hooks.orphan_sec) > 0.0:
		director.orphan_sec = hooks.orphan_sec
	if int(hooks.director_lock_port) > 0:
		director.host_lock_port = hooks.director_lock_port
	if test_lock_port > 0:
		director.host_lock_port = test_lock_port
	launcher.first_port = int(config.instance_first)
	launcher.last_port = int(config.instance_last)
	if launcher is LocalProcessLauncher:
		var local := launcher as LocalProcessLauncher
		local.bind = config.bind
		local.link_port = port + 1
		local.log_dir = director.registry.dir.path_join("logs")
		local.min_left = director.min_left
		local.extra_args = instance_args(config, debug_build)
	director.reply.connect(_on_reply)
	error = director.start()
	if error != "":
		return error
	link = DirectorLink.new(director)
	error = link.start(port + 1)
	if error == "":
		var hosted := SmallPackets.host(config.bind, port, MAX_CONNECTIONS)
		if hosted[1] != OK:
			error = "cannot listen on %s:%d (%s)" % [config.bind, port, error_string(hosted[1])]
		else:
			_peer = hosted[0]
	if error != "":
		stop()
		return error
	_peer.peer_connected.connect(_on_connected)
	_peer.peer_disconnected.connect(_on_disconnected)
	if auth == null:
		var web := SteamWebValidator.from_env(self)
		if not web.is_configured():
			print("NET: steam login is not configured (set %s and %s); every Steam ticket is refused"
					% [SteamWebValidator.ENV_APP_ID, SteamWebValidator.ENV_KEY])
		auth = web
	print("NET: director listening on %s:%d" % [config.bind, port])
	return ""


func stop() -> void:
	if _peer != null:
		_peer.close()
		_peer = null
	if link != null:
		link.stop()
	if director != null:
		director.stop()
	_conns.clear()
	_ids.clear()
	_checked.clear()


func _process(_delta: float) -> void:
	step()


func _exit_tree() -> void:
	stop()


## One director frame.
func step() -> void:
	if _peer == null:
		return
	link.poll()
	director.tick()
	_peer.poll() # connections that came and went: a waiting request whose client left is cancelled here
	while _peer.get_available_packet_count() > 0:
		var id := _peer.get_packet_peer()
		_on_packet(id, _peer.get_packet())
	var checked := _checked
	_checked = []
	for c: Array in checked:
		_on_checked(c[0], c[1], c[2], c[3])
	_timers()


func _now() -> float:
	return director.clock.call()


func _on_connected(id: int) -> void:
	var peer := _peer.get_peer(id)
	if peer == null:
		return
	var relay_port := peer.get_remote_port()
	var address := SmallPackets.remote_ip(_peer, relay_port)
	peer.set_timeout(0, PEER_TIMEOUT_MIN_MSEC, PEER_TIMEOUT_MAX_MSEC)
	var same := 0
	for other: Conn in _conns.values():
		same += int(other.address == address)
	if same >= max_per_address: # never a Conn: the client sees a lost connection
		SmallPackets.release(_peer, relay_port)
		# One that never answers the goodbye must not keep its place for the long timeout: it could take all of them.
		peer.set_timeout(0, REJECTED_TIMEOUT_MIN_MSEC, REJECTED_TIMEOUT_MAX_MSEC)
		_peer.disconnect_peer(id)
		return
	var c := Conn.new()
	c.n = _next
	_next += 1
	c.since = _now()
	c.relay_port = relay_port
	c.address = address
	_conns[id] = c
	_ids[c.n] = id


func _on_disconnected(id: int) -> void:
	var c: Conn = _conns.get(id)
	if c != null:
		_cancel(c)
		_forget(id, c)


func _forget(id: int, c: Conn) -> void:
	_conns.erase(id)
	_ids.erase(c.n)
	SmallPackets.release(_peer, c.relay_port)


func _cancel(c: Conn) -> void:
	if c.state == State.WAITING:
		director.cancel(c.n)


func _on_packet(id: int, bytes: PackedByteArray) -> void:
	var c: Conn = _conns.get(id)
	if c == null or c.state == State.ANSWERED:
		return
	if c.state != State.SILENT: # one request per connection
		_cancel(c)
		_refuse(id, c, "bad_hello")
		return
	var request := DirectorProtocol.decode_request(bytes)
	if request.is_empty():
		_refuse(id, c, "bad_hello")
		return
	if request.version != DirectorProtocol.VERSION:
		_refuse(id, c, "version")
		return
	if _token != "" and not NetRaid.token_gate(_wrong_tokens, c.address, request.token == _token):
		_refuse(id, c, "token")
		return
	var arrived := _now()
	c.state = State.CHECKING
	c.since = arrived
	if request.kind == NetAuth.KIND_DEV:
		var dev := NetAuth.dev_login(request.credential.get_string_from_utf8(), _allow_dev, debug_build)
		if dev.ok:
			_login(id, c, dev.player_id, request.derelict, arrived)
		else:
			_refuse(id, c, dev.error)
	elif request.kind == NetAuth.KIND_STEAM:
		if request.credential.is_empty() or request.credential.size() > NetAuth.MAX_TICKET_BYTES:
			_refuse(id, c, "invalid_ticket")
		elif not _take_check(c.address):
			_refuse(id, c, "unavailable")
		else:
			_check_ticket(c.n, request.credential, request.derelict, arrived)
	else:
		_refuse(id, c, "bad_hello")


## Whether `address` may start a Steam check now; a yes is counted against it. Old entries go first, so the map holds
## only addresses checked within the window.
func _take_check(address: String) -> bool:
	if _checking >= max_checks:
		return false
	var now := _now()
	for known: String in _check_times.keys():
		var recent: Array = _check_times[known].filter(func(t: float) -> bool: return now - t < CHECK_WINDOW_SEC)
		if recent.is_empty():
			_check_times.erase(known)
		else:
			_check_times[known] = recent
	if not _check_times.has(address) and _check_times.size() >= MAX_CHECK_ADDRESSES:
		return false
	var times: Array = _check_times.get(address, [])
	if times.size() >= checks_per_window:
		return false
	times.append(now)
	_check_times[address] = times
	return true


## The Steam check may take a while: the answer is taken up in a later step (or this one, from a validator that does not
## wait).
func _check_ticket(n: int, ticket: PackedByteArray, derelict: String, arrived: float) -> void:
	var result := {"ok": false, "error": "invalid_ticket"}
	_checking += 1
	var got: Variant = await auth.validate(ticket)
	_checking -= 1
	if got is Dictionary:
		result = got
	_checked.append([n, result, derelict, arrived])


func _on_checked(n: int, result: Dictionary, derelict: String, arrived: float) -> void:
	if not _ids.has(n):
		return # it left during the check: never a request
	var id: int = _ids[n]
	var c: Conn = _conns[id]
	if c.state != State.CHECKING:
		return # timed out meanwhile
	if not result.get("ok", false):
		_refuse(id, c, str(result.get("error", "invalid_ticket")))
		return
	_login(id, c, NetAuth.steam_player_id(result.get("steam_id", "")), derelict, arrived)


func _login(id: int, c: Conn, player_id: String, derelict: String, arrived: float) -> void:
	if not ProfileStore.valid_id(player_id):
		_refuse(id, c, "bad_hello")
		return
	c.state = State.WAITING
	director.request(c.n, player_id, derelict, arrived)


func _on_reply(n: int, msg: Dictionary) -> void:
	if _ids.has(n):
		_answer(_ids[n], _conns[_ids[n]], msg)


func _refuse(id: int, c: Conn, code: String) -> void:
	print("NET: refused - %s" % code)
	_answer(id, c, {"result": "refused", "code": code})


func _answer(id: int, c: Conn, msg: Dictionary) -> void:
	c.state = State.ANSWERED
	c.since = _now()
	_peer.set_target_peer(id)
	_peer.transfer_mode = MultiplayerPeer.TRANSFER_MODE_RELIABLE
	_peer.put_packet(DirectorProtocol.encode_reply(msg))


func _timers() -> void:
	var now := _now()
	for id: int in _conns.keys():
		var c: Conn = _conns[id]
		if c.state == State.SILENT and now - c.since >= request_timeout:
			_refuse(id, c, "bad_hello")
		elif c.state == State.CHECKING and now - c.since >= validate_timeout:
			_refuse(id, c, "unavailable")
		elif c.state == State.ANSWERED and now - c.since >= REPLY_GRACE_SEC:
			_forget(id, c)
			_peer.disconnect_peer(id)
