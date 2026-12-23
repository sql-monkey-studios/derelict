extends "res://scripts/meta/call_link.gd"
## Recording CallLink for the headless tests (#778): it never touches the network. `_send` records (url, body, oneshot)
## and returns OK; `queue_event` also records (kind, state, flush) so a test can see what the game asked for. Answers
## are fed by hand through `_deliver`. Not a test itself (no test_ prefix).

var sent: Array = []
var recorded: Array = []
## Set before add_child to run the real _ready (the timers and the sampler); `_send` stays faked either way.
var real_ready := false


func _ready() -> void:
	if real_ready:
		super._ready()


func _send(url: String, _headers: PackedStringArray, body: String, oneshot: bool) -> int:
	sent.append({"url": url, "body": body, "oneshot": oneshot})
	return OK


func queue_event(kind: String, state: Dictionary, flush: bool) -> void:
	if is_joined():
		recorded.append({"kind": kind, "state": state.duplicate(true), "flush": flush})
	super.queue_event(kind, state, flush)


## Join without sending anything: the session starts confirmed, as if the hub had taken the join batch.
func pretend_joined() -> void:
	_joined = true
	_confirmed = true
	_code = "ABC234"
	_name = "test"
	_version = "0.test"
	_session += 1
	_last_send_ms = now_ms()


func kinds() -> Array:
	return recorded.map(func(e: Dictionary) -> String: return e.kind)
