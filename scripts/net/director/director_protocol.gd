class_name DirectorProtocol
extends RefCounted
## The two packets between an online client and the raid director's front door (#801, plan 81 L9/L10; design.md
## "Director front door and online docking"): one request and one reply, each a JSON object. A request names a
## derelict and nothing else about the raid; an `assigned` reply carries only a host and a port. Both ends treat the
## other's packet as untrusted: a packet with anything missing, extra or out of range decodes as {}.

const VERSION := 1
## A Steam ticket (NetAuth.MAX_TICKET_BYTES) travels as hex, so a request can be a little over 2 KB.
const MAX_REQUEST := 4096
const MAX_REPLY := 512
const MAX_DERELICT := 32
const MAX_TOKEN := 256
const MAX_HOST := 253
const MAX_CODE := 31
const REQUEST_KEYS := ["v", "kind", "credential", "derelict", "token"]


static func encode_request(kind: int, credential: PackedByteArray, derelict: String, token := "",
		version := VERSION) -> PackedByteArray:
	return JSON.stringify({"v": version, "kind": kind, "credential": credential.hex_encode(), "derelict": derelict,
			"token": token}).to_utf8_buffer()


## {version, kind, credential: PackedByteArray, derelict, token}, or {} when it is oversized or malformed.
static func decode_request(bytes: PackedByteArray) -> Dictionary:
	var d := _object(bytes, MAX_REQUEST)
	if d.size() != REQUEST_KEYS.size() or not d.has_all(REQUEST_KEYS):
		return {}
	if not (_whole(d.v) and _whole(d.kind) and d.credential is String and d.derelict is String and d.token is String):
		return {}
	var hex: String = d.credential
	if hex.length() % 2 != 0 or not (hex.is_empty() or hex.is_valid_hex_number()) or hex.begins_with("-") \
			or hex.begins_with("+") or d.derelict.length() > MAX_DERELICT or d.token.length() > MAX_TOKEN:
		return {}
	return {"version": int(d.v), "kind": int(d.kind), "credential": hex.hex_decode(), "derelict": d.derelict,
			"token": d.token}


## `msg` is {result: "assigned", host, port} or {result: "refused", code}.
static func encode_reply(msg: Dictionary) -> PackedByteArray:
	return JSON.stringify(msg).to_utf8_buffer()


## The reply, or {} unless it is exactly a refusal with a short code, or `assigned` with a non-empty host of bounded
## length and a whole port 1-65535.
static func decode_reply(bytes: PackedByteArray) -> Dictionary:
	var d := _object(bytes, MAX_REPLY)
	if d.get("result") is String and d.result == "refused":
		if d.size() == 2 and d.get("code") is String and not d.code.is_empty() and d.code.length() <= MAX_CODE:
			return {"result": "refused", "code": d.code}
		return {}
	if not (d.get("result") is String and d.result == "assigned" and d.size() == 3 and d.get("host") is String
			and _whole(d.get("port"))):
		return {}
	if d.host.is_empty() or d.host.length() > MAX_HOST or d.port < 1 or d.port > 65535:
		return {}
	return {"result": "assigned", "host": d.host, "port": int(d.port)}


static func _object(bytes: PackedByteArray, limit: int) -> Dictionary:
	if bytes.is_empty() or bytes.size() > limit or bytes[0] != 0x7B: # "{"
		return {}
	var json := JSON.new()
	if json.parse(bytes.get_string_from_utf8()) != OK or not json.data is Dictionary:
		return {}
	return json.data


static func _whole(v: Variant) -> bool:
	return (v is float or v is int) and is_finite(v) and float(v) == floorf(v)
