class_name DirectorLink
extends RefCounted
## The director's end of the instance link (#800, plan 81 L6; design.md "Director-mode admission"): a TCP server on
## 127.0.0.1 that turns messages into InstanceDirector.link_* calls and its `send` signal into messages. Messages are a
## u32 length and a JSON object with a `type`. An instance's first message is a `hello` with the link secret and
## VERSION. Every field's type is checked before the director sees it. The secret is never logged. Call poll() each
## frame, then the director's tick().

const VERSION := 1
const MAX_MESSAGE := 4096
const MAX_HELLO := 65536
const HELLO_TIMEOUT := 5.0
const MAX_PENDING := 32
## Instances inherit the secret in this environment variable; it is never on a command line.
const SECRET_ENV := "DERELICT_LINK_SECRET"

## Every accepted message from an instance, its hello included.
signal received(instance_id: int, msg: Dictionary)


## One end of a link socket.
class Channel:
	var tcp: StreamPeerTCP
	var closed := false
	var _buf := PackedByteArray()

	func _init(p_tcp: StreamPeerTCP) -> void:
		tcp = p_tcp

	static func frame(msg: Dictionary) -> PackedByteArray:
		var body := JSON.stringify(msg).to_utf8_buffer()
		var out := PackedByteArray()
		out.resize(4)
		out.encode_u32(0, body.size())
		out.append_array(body)
		return out

	func write(msg: Dictionary) -> void:
		if closed or tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			return
		if tcp.put_data(frame(msg)) != OK:
			close()

	## The messages that have arrived. `closed` after it when the other end is gone, or sent a message that is longer
	## than `limit` (a hello: MAX_HELLO) or is not a JSON object with a type.
	func read(limit: int) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		if closed:
			return out
		tcp.poll()
		if tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			var n := tcp.get_available_bytes()
			if n > 0:
				var got := tcp.get_partial_data(mini(n, 2 * MAX_HELLO))
				if got[0] == OK:
					_buf.append_array(got[1])
		var gone := tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED
		while _buf.size() >= 4:
			var size := _buf.decode_u32(0)
			if size > maxi(limit, MAX_MESSAGE):
				close()
				return out
			if _buf.size() < 4 + size:
				break
			var json := JSON.new()
			if json.parse(_buf.slice(4, 4 + size).get_string_from_utf8()) != OK or not json.data is Dictionary \
					or not json.data.get("type") is String or (size > MAX_MESSAGE and json.data["type"] != "hello"):
				close()
				return out
			_buf = _buf.slice(4 + size)
			out.append(json.data)
		if gone:
			close()
		return out

	func close() -> void:
		closed = true
		_buf.clear()
		tcp.disconnect_from_host()


var director: InstanceDirector
var _secret := ""
var _server: TCPServer
var _pending: Array = [] # [Channel, hello deadline]
var _links := {} # instance id -> Channel
var _hello_id := 0 ## the instance whose hello the director is reading: what it sends it waits for `welcome`
var _after_welcome: Array[Dictionary] = []


func _init(p_director: InstanceDirector) -> void:
	director = p_director
	director.send.connect(_on_send)


## Listen on 127.0.0.1:`port` and put the secret in the environment for the children. "" or why not. Call it after
## InstanceDirector.start and before the first request.
func start(port: int) -> String:
	_secret = director.registry.ensure_secret()
	if _secret == "":
		return "cannot read the link secret"
	OS.set_environment(SECRET_ENV, _secret)
	_server = TCPServer.new()
	if _server.listen(port, "127.0.0.1") != OK:
		_server = null
		return "cannot listen on the instance link port %d" % port
	return ""


func stop() -> void:
	for ch: Channel in _links.values():
		ch.close()
	_links.clear()
	for entry: Array in _pending:
		entry[0].close()
	_pending.clear()
	if _server != null:
		_server.stop()
		_server = null


func poll() -> void:
	if _server == null:
		return
	for id: int in _links.keys():
		_read_link(id)
	while _server.is_connection_available():
		var ch := Channel.new(_server.take_connection())
		if _pending.size() >= MAX_PENDING:
			_pending.pop_front()[0].close() # the oldest goes, so idle connections cannot keep an instance out
		_pending.append([ch, director.clock.call() + HELLO_TIMEOUT])
	for entry: Array in _pending.duplicate():
		_read_pending(entry)


func _read_pending(entry: Array) -> void:
	var ch: Channel = entry[0]
	var msgs := ch.read(MAX_HELLO)
	if msgs.is_empty():
		if ch.closed or director.clock.call() >= entry[1]:
			ch.close()
			_pending.erase(entry)
		return
	_pending.erase(entry)
	var hello: Dictionary = msgs.pop_front()
	if not _accept(ch, hello):
		ch.close()
		return
	var id := int(hello["id"])
	for msg in msgs:
		_handle(id, ch, msg)


func _accept(ch: Channel, hello: Dictionary) -> bool:
	if not _valid_hello(hello) or hello["secret"] != _secret or int(hello["version"]) != VERSION:
		return false
	var id := int(hello["id"])
	_hello_id = id
	_after_welcome.clear()
	var accepted := director.link_hello(hello)
	_hello_id = 0
	if not accepted:
		return false
	var old: Channel = _links.get(id)
	if old != null:
		old.close() # replaced: its close says nothing about the instance
	_links[id] = ch
	ch.write({"type": "welcome", "seq": int(hello["seq"])})
	for msg in _after_welcome:
		ch.write(msg)
	_after_welcome.clear()
	received.emit(id, hello)
	return true


func _read_link(id: int) -> void:
	var ch: Channel = _links.get(id)
	if ch == null:
		return
	for msg in ch.read(MAX_MESSAGE):
		if _links.get(id) != ch:
			return
		_handle(id, ch, msg)
	if ch.closed and _links.get(id) == ch:
		_links.erase(id)
		director.link_closed(id)


func _handle(id: int, ch: Channel, msg: Dictionary) -> void:
	if not _valid_message(msg):
		return
	director.link_message(id, msg)
	received.emit(id, msg)
	if msg["type"] == "status" and _links.get(id) == ch:
		ch.write({"type": "ping", "seq": int(msg["seq"])})


func _on_send(id: int, msg: Dictionary) -> void:
	if msg.get("type") == "close": # the director has declared the loss itself
		var lost: Channel = _links.get(id)
		if lost != null:
			lost.close()
			_links.erase(id)
		return
	if id == _hello_id:
		_after_welcome.append(msg)
		return
	var ch: Channel = _links.get(id)
	if ch != null:
		ch.write(msg)


static func _number(v: Variant) -> bool:
	return (v is float or v is int) and is_finite(v)


static func _whole(v: Variant) -> bool:
	return _number(v) and float(v) == floorf(v)


static func _strings(v: Variant) -> bool:
	return v is Array and v.all(func(s: Variant) -> bool: return s is String)


## An array of {player_id: String, <field>: number}.
static func _timed(v: Variant, field: String) -> bool:
	return v is Array and v.all(func(e: Variant) -> bool:
		return e is Dictionary and e.get("player_id") is String and _number(e.get(field)))


static func _valid_hello(h: Dictionary) -> bool:
	return h.get("type") == "hello" and h.get("secret") is String and h.get("pool") is String \
			and h.get("ready") is bool and h.get("accepting") is bool and _number(h.get("time_left")) \
			and ["seq", "id", "version", "port", "connected", "waiting"].all(
					func(k: String) -> bool: return _whole(h.get(k))) \
			and _strings(h.get("live")) and _strings(h.get("open")) and _strings(h.get("played")) \
			and _timed(h.get("held"), "window_left") and _timed(h.get("seats"), "ttl_left")


static func _valid_message(m: Dictionary) -> bool:
	match m["type"]:
		"status":
			return _number(m.get("time_left")) and m.get("accepting") is bool \
					and ["seq", "live", "held", "connected", "waiting"].all(
							func(k: String) -> bool: return _whole(m.get(k)))
		"seated", "seat_refused", "unseated", "joined", "reattached", "settled", "released":
			return m.get("player_id") is String
		"held":
			return m.get("player_id") is String and _number(m.get("window_left"))
		"retire_refused", "finished":
			return true
	return false
