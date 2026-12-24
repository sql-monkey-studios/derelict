class_name DirectorClient
extends RefCounted
## An online client's one request to the raid director (#801, plan 81 L9/L10; design.md "Director front door and online
## docking"): connect, send the login and the derelict, take the reply, close. One signal follows start(), from step().

signal assigned(host: String, port: int)
signal refused(code: String)
## No answer: `message` is what the player reads.
signal failed(message: String)

const CONNECT_TIMEOUT_SEC := NetRaid.CONNECT_TIMEOUT_SEC
## Longer than the director's request deadline (60 s), so its answer always arrives first.
const REPLY_TIMEOUT_SEC := 75.0
const NO_CONNECTION := "Could not connect to the server."
const NO_ANSWER := "The raid server did not answer. Dock again."

var debug_build := OS.is_debug_build()
var ticket_provider := Callable()
var _peer: ENetMultiplayerPeer
var _request := PackedByteArray()
var _sent := false
var _connected := false
var _done := false
var _since := 0 ## msec; both timeouts are real time, as the director's deadline is
var _early := Callable() # a failure found in start(), reported by the first step


## `config` is the parsed flags of the online session (online_host, port, dev_login, token).
func start(config: Dictionary, derelict: String) -> void:
	_since = Time.get_ticks_msec()
	var dev := str(config.get("dev_login", ""))
	var kind := NetAuth.KIND_DEV
	var credential := dev.to_utf8_buffer()
	if not debug_build or dev.is_empty():
		kind = NetAuth.KIND_STEAM # a fresh ticket: the raid's own hello fetches another
		credential = ticket_provider.call() if ticket_provider.is_valid() else SteamTicket.fetch()
		if credential.is_empty() or credential.size() > NetAuth.MAX_TICKET_BYTES:
			_early = func() -> void: refused.emit("no_steam")
			return
	_request = DirectorProtocol.encode_request(kind, credential, derelict,
			str(config.get("token", "")) if debug_build else "")
	var joining := SmallPackets.join(config.online_host, int(config.port))
	if joining[1] != OK:
		_early = func() -> void: failed.emit(NO_CONNECTION)
		return
	_peer = joining[0]


func step() -> void:
	if _done:
		return
	if _early.is_valid():
		var report := _early
		close()
		report.call()
		return
	if _peer == null:
		return
	var elapsed := (Time.get_ticks_msec() - _since) / 1000.0
	if _peer.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED:
		_peer.poll()
	var status := _peer.get_connection_status()
	if status != MultiplayerPeer.CONNECTION_DISCONNECTED and _peer.get_available_packet_count() > 0:
		_on_reply(DirectorProtocol.decode_reply(_peer.get_packet()))
		return
	if status == MultiplayerPeer.CONNECTION_CONNECTED:
		_connected = true
		if not _sent:
			_sent = true
			_peer.set_target_peer(MultiplayerPeer.TARGET_PEER_SERVER)
			_peer.transfer_mode = MultiplayerPeer.TRANSFER_MODE_RELIABLE
			_peer.put_packet(_request)
	if status == MultiplayerPeer.CONNECTION_DISCONNECTED or (not _connected and elapsed >= CONNECT_TIMEOUT_SEC):
		_fail(NO_ANSWER if _connected else NO_CONNECTION)
	elif elapsed >= REPLY_TIMEOUT_SEC:
		_fail(NO_ANSWER)


## Close the connection; the director cancels a request that is still waiting. No signal follows.
func close() -> void:
	_done = true
	_early = Callable() # it holds this object: kept, neither would be freed
	if _peer != null:
		_peer.close()
		_peer = null


func _fail(message: String) -> void:
	close()
	failed.emit(message)


func _on_reply(reply: Dictionary) -> void:
	close()
	if reply.is_empty():
		failed.emit(PlaytestJoin.UNREADABLE)
	elif reply.result == "assigned":
		assigned.emit(reply.host, reply.port)
	else:
		refused.emit(reply.code)
