class_name CallLink
extends Node
## Sends the game's state to a recorded dev call (#778), ported from match3's CallLink. A tester types a call code on the
## pause menu's "Dev call" page (that is the consent); while joined, game events (join, scene, round_start, ...) are
## batched and POSTed to the hive hub at /calls/game/<CODE>, where they land as [game] lines beside the call notes. Wire
## contract: claude-hive docs/plans/536-call-telemetry.md (TD2/TD3). The CallFeed autoload is an instance of this script;
## its CallState child reads the game. Nothing is sent until a code is typed, and the code is never saved to disk.
##
## The rules (codes, batching, answers, back-off) are pure statics. The node adds the queue, a 5 s timer and one
## HTTPRequest. The transport seam is `_send` (out) and `_deliver` (in): tests/fake_call_link.gd overrides `_send` and
## feeds `_deliver` by hand, on the clock in `now_ms_override`.
##
## Screen recording (#790) is the shared desktop recorder (claude-hive game-recorder), fetched by
## tools/fetch_call_recorder.sh and never committed: without it there is no recorder and nothing here changes. The link
## makes it as its own child (it must live as long as the game), tells it when a call is confirmed and when it ends, and
## holds its uploads during a raid of an online match. Seam: `adopt_recorder` (tests give it a fake).

## A change of the status line (status_line()), with its text.
signal status_changed(text: String)
## Joined, left or confirmed.
signal state_changed()

const HUB_URL: String = "https://hive-hub.fly.dev"
const GAME: String = "derelict"
## The hub's code alphabet: no 0, 1, O, I or L.
const CODE_ALPHABET: String = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"
const CODE_LENGTH: int = 6
const NAME_MAX: int = 40
const DEFAULT_NAME: String = "player"
const MAX_BATCH_EVENTS: int = 50
## The hub refuses a body over 16 KB; stay clear of the edge.
const MAX_BODY_BYTES: int = 15000
const MAX_QUEUE: int = 200
## The hub drops an event more than 10 minutes behind sentAt; drop ours at 9.
const MAX_AGE_MS: int = 9 * 60 * 1000
const SEND_INTERVAL_S: float = 5.0
const LIVENESS_MS: int = 30000
const BACKOFF_SECONDS: Array = [5, 10, 20, 40, 60]
const DEFAULT_RETRY_AFTER_S: int = 10
const MAX_RETRY_AFTER_S: int = 3600
const REQUEST_TIMEOUT_S: float = 15.0
const RECORDER_PATH: String = "res://addons/call_recorder/call_recorder.gd"
## Where the recorder's REC and Stop start: under the raid timer and the minimap, which the addon's corner would cover.
const BADGE_TOP: float = 68.0

const TEXT_OFF: String = "Not in a call"
const TEXT_JOINING: String = "Joining..."
const TEXT_IN_CALL: String = "In the call"
const TEXT_NOT_FOUND: String = "call code not found, check it"
const TEXT_ENDED: String = "call ended"
const TEXT_FULL: String = "this call is full"
const TEXT_REFUSED: String = "couldn't join the call (check your device clock)"

## Test hook: when >= 0 it is the clock (epoch ms) instead of the system time.
var now_ms_override: int = -1
## Test hooks: where the recorder's script is, and the DisplayServer's name (unset = the real one).
var recorder_path: String = RECORDER_PATH
var display_override: String = ""
## The screen recorder, a child of this node; null until it is first needed, and always without the addon.
var recorder: Node = null
## The recorder's last line for the tester (why the video stopped), "" for none.
var recorder_note: String = ""

var _told_code: String = ""        # the call the recorder was last told of
var _joined: bool = false
var _confirmed: bool = false
var _code: String = ""
var _name: String = DEFAULT_NAME
var _version: String = ""
var _session: int = 0              # bumped on every join and leave; stale answers are dropped
var _last_status: String = TEXT_OFF # the line shown while not joined
var _next_id: int = 0
var _queue: Array = []             # [{id, at, kind, state}], oldest first
var _in_flight: Array = []         # the events of the batch awaiting an answer
var _in_flight_active: bool = false
var _in_flight_session: int = 0
var _in_flight_is_join: bool = false
var _wait_until_ms: int = 0        # no send before this (429 wait or back-off)
var _backoff_step: int = 0
var _last_send_ms: int = 0
var _request: HTTPRequest = null


func _init() -> void:
	state_changed.connect(_tell_recorder) # first: the recorder knows before the menu redraws


func _process(_delta: float) -> void:
	if recorder != null:
		update_upload_hold(get_tree().current_scene)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS # the result screen pauses the tree
	_request = HTTPRequest.new()
	_request.timeout = REQUEST_TIMEOUT_S
	add_child(_request)
	_request.request_completed.connect(_deliver)
	var timer := Timer.new()
	timer.wait_time = SEND_INTERVAL_S
	timer.autostart = true
	timer.ignore_time_scale = true
	timer.timeout.connect(tick)
	add_child(timer)
	var sampler := CallState.new() # reads the game while joined
	sampler.link = self
	add_child(sampler)


# --- Pure rules ---------------------------------------------------------------

## The code upper-cased and trimmed, or "" when it is not 6 characters of the alphabet.
static func normalize_code(raw: String) -> String:
	var out: String = raw.strip_edges().to_upper()
	if out.length() != CODE_LENGTH:
		return ""
	for i in range(out.length()):
		if not CODE_ALPHABET.contains(out[i]):
			return ""
	return out


static func clean_name(raw: String) -> String:
	var n: String = raw.strip_edges().left(NAME_MAX).strip_edges()
	return DEFAULT_NAME if n.is_empty() else n


## Drops events older than 9 minutes, then keeps only the newest 200.
static func prune(events: Array, now: int) -> Array:
	var out: Array = []
	for e in events:
		if int(e.at) >= now - MAX_AGE_MS:
			out.append(e)
	if out.size() > MAX_QUEUE:
		out = out.slice(out.size() - MAX_QUEUE)
	return out


## The oldest events that fit one batch: at most 50 and, with the body around them, at most 15,000 bytes. Always at least
## one event if there is one.
static func next_batch(events: Array, player: String, version: String, sent_at: int) -> Array:
	var batch: Array = []
	var size: int = body_text(version, player, sent_at, []).to_utf8_buffer().size()
	for e in events:
		if batch.size() >= MAX_BATCH_EVENTS:
			break
		var piece: int = JSON.stringify(_wire_event(e, sent_at)).to_utf8_buffer().size() + 1
		if not batch.is_empty() and size + piece > MAX_BODY_BYTES:
			break
		size += piece
		batch.append(e)
	return batch


## The newest events that fit one batch, kept in order (the leave batch: the last event, `leave`, must make it).
static func last_batch(events: Array, player: String, version: String, sent_at: int) -> Array:
	var newest_first: Array = events.duplicate()
	newest_first.reverse()
	var batch: Array = next_batch(newest_first, player, version, sent_at)
	batch.reverse()
	return batch


## One event as the hub reads it. `at` never passes sentAt (a clock that stepped back must not make the hub drop the
## event), and both are integers.
static func _wire_event(e: Dictionary, sent_at: int) -> Dictionary:
	return {"at": mini(int(e.at), sent_at), "kind": str(e.kind), "state": e.state}


## The request body.
static func body_text(version: String, player: String, sent_at: int, events: Array) -> String:
	var wire: Array = []
	for e in events:
		wire.append(_wire_event(e, sent_at))
	return JSON.stringify({"game": GAME, "version": version, "player": player, "sentAt": sent_at, "events": wire})


## What to do with the hub's answer to a batch.
##   {action: "ok"|"wait"|"backoff"|"drop"|"not_found"|"ended"|"full"|"refused", wait_s: int, text: String}
## `retry_after` is already parsed (retry_after_seconds), `accepted` is the hub's count or -1 when unreadable,
## `confirmed` says an earlier batch already got a 2xx, `is_join` says this batch held the join event.
static func decide(result: int, status: int, retry_after: int, accepted: int, confirmed: bool, is_join: bool) -> Dictionary:
	if result != HTTPRequest.RESULT_SUCCESS:
		return {"action": "backoff", "wait_s": 0, "text": ""}
	if status >= 200 and status < 300:
		if is_join and accepted == 0:
			return {"action": "full", "wait_s": 0, "text": TEXT_FULL}
		return {"action": "ok", "wait_s": 0, "text": ""}
	if status == 404:
		if confirmed:
			return {"action": "ended", "wait_s": 0, "text": TEXT_ENDED}
		return {"action": "not_found", "wait_s": 0, "text": TEXT_NOT_FOUND}
	if status == 410:
		return {"action": "ended", "wait_s": 0, "text": TEXT_ENDED}
	if status == 429:
		return {"action": "wait", "wait_s": retry_after, "text": ""}
	if status >= 500:
		return {"action": "backoff", "wait_s": 0, "text": ""}
	# 400, 413 and anything else: the batch is bad. On the join batch a 400 means the hub refused us (e.g. the device
	# clock is over 12 hours off).
	if is_join and status == 400:
		return {"action": "refused", "wait_s": 0, "text": TEXT_REFUSED}
	return {"action": "drop", "wait_s": 0, "text": ""}


static func backoff_seconds(step: int) -> int:
	return int(BACKOFF_SECONDS[clampi(step, 0, BACKOFF_SECONDS.size() - 1)])


## Retry-After from the response headers (name matched case-insensitively), or 10.
static func retry_after_seconds(headers: PackedStringArray) -> int:
	for h in headers:
		var colon: int = h.find(":")
		if colon <= 0 or h.substr(0, colon).strip_edges().to_lower() != "retry-after":
			continue
		var v: String = h.substr(colon + 1).strip_edges()
		if v.is_valid_int() and int(v) > 0:
			return mini(int(v), MAX_RETRY_AFTER_S)
	return DEFAULT_RETRY_AFTER_S


# --- Screen recording (#790) ------------------------------------------------------

## False on a dedicated server and on any headless run: there is no picture there, and a server or raid director never records.
static func records_here(display: String, dedicated_build: bool, args: PackedStringArray) -> bool:
	return display != "headless" and not dedicated_build \
			and NetLaunch.parse(args).mode not in [NetLaunch.Mode.SERVER, NetLaunch.Mode.DIRECTOR]


## The recorder, made on first use. Null without the addon, and where nothing records.
func screen_recorder() -> Node:
	if recorder != null:
		return recorder
	var display: String = DisplayServer.get_name() if display_override.is_empty() else display_override
	var args: PackedStringArray = OS.get_cmdline_args()
	args.append_array(OS.get_cmdline_user_args())
	if not records_here(display, OS.has_feature("dedicated_server"), args) or not ResourceLoader.exists(recorder_path):
		return null
	var script := load(recorder_path) as GDScript # never preload: a clone without the addon must still parse
	if script != null and script.can_instantiate():
		adopt_recorder(script.new() as Node)
	return recorder


## Takes `node` as the recorder. It is added as a child here, so set its outside parts before.
func adopt_recorder(node: Node) -> void:
	recorder = node
	recorder.name = "CallRecorder"
	recorder.connect("status_changed", _on_recorder_status)
	recorder.connect("recording_changed", _on_recording_changed)
	add_child(recorder)
	_fit_badge(recorder)
	if _joined:
		_tell_recorder()


## The addon's badge, moved clear of the HUD; its Stop takes the click, so that pressing it never fires the gun.
static func _fit_badge(node: Node) -> void:
	var stop := node.find_child("RecStop", true, false) as Button
	if stop == null:
		return # a fake, or an addon without the badge
	stop.button_down.connect(MouseCapture.take_click)
	var corner := (node.find_child("RecBadge", true, false) as Control).get_parent() as Control
	corner.offset_bottom += BADGE_TOP - corner.offset_top
	corner.offset_top = BADGE_TOP


## Uploads wait while this client is in a raid of an online match, so they do not take the line the match is using.
func update_upload_hold(scene: Node) -> void:
	if recorder != null:
		recorder.hold_uploads(CallState.in_online_round(scene))


## Joined and confirmed: that call. Not joined: no call. Another code than the one it was told of ends that one first.
## A join not yet confirmed says nothing, so a box ticked before Join stays ticked.
func _tell_recorder() -> void:
	if recorder == null:
		if _confirmed:
			screen_recorder() # a new one is told in adopt_recorder
		return
	if not _joined or (not _told_code.is_empty() and _told_code != _code):
		_told_code = ""
		recorder.call_ended()
	if _confirmed:
		_told_code = _code
		recorder.call_confirmed(_code, _name)


func _on_recorder_status(text: String) -> void:
	recorder_note = text
	status_changed.emit(status_line())


## The box ticked again: the line saying why the last video stopped goes.
func _on_recording_changed() -> void:
	if not recorder_note.is_empty() and recorder.consented():
		recorder_note = ""
		status_changed.emit(status_line())


# --- The session ----------------------------------------------------------------

func now_ms() -> int:
	if now_ms_override >= 0:
		return now_ms_override
	return int(Time.get_unix_time_from_system() * 1000.0)


func is_joined() -> bool:
	return _joined


## True once the hub took a batch with at least one event: the tester is in the call.
func is_confirmed() -> bool:
	return _confirmed


## The last code joined this launch ("" = none). Memory only.
func code() -> String:
	return _code


func player_name() -> String:
	return _name


## Changes on every join and leave, so a reader can tell a new session from the last one.
func session_id() -> int:
	return _session


func queued_count() -> int:
	return _queue.size()


## The line the menu shows.
func status_line() -> String:
	if _joined:
		return TEXT_IN_CALL if _confirmed else TEXT_JOINING
	return _last_status


## Start a session and send the join batch at once. `state` is the `join` event's state. A bad code is refused with a
## status line and nothing is sent.
func join(raw_code: String, player: String, version: String, state: Dictionary) -> void:
	var normalized: String = normalize_code(raw_code)
	if normalized == "":
		_last_status = TEXT_NOT_FOUND
		status_changed.emit(TEXT_NOT_FOUND)
		return
	if _joined:
		_end_session()
	_session += 1
	_joined = true
	_confirmed = false
	_code = normalized
	_name = clean_name(player)
	_version = version
	_last_send_ms = now_ms()
	recorder_note = ""
	status_changed.emit(TEXT_JOINING)
	state_changed.emit()
	queue_event("join", state, true)


## Queue an event (ignored when not joined). `flush` asks for an immediate send (when nothing is in flight and no wait is
## pending); otherwise the next tick sends it.
func queue_event(kind: String, state: Dictionary, flush: bool) -> void:
	if not _joined:
		return
	_queue.append({"id": _next_id, "at": now_ms(), "kind": kind, "state": state.duplicate(true)})
	_next_id += 1
	if _queue.size() > MAX_QUEUE:
		_queue = _queue.slice(_queue.size() - MAX_QUEUE)
	if flush:
		send_now()


## Send what is queued now, not at the next tick (when nothing is in flight and no wait is pending).
func send_now() -> void:
	_try_send(false)


## Leave: the session ends at once. If the call was confirmed and no wait is pending, the queued events plus `leave` go
## out on a one-shot request (its answer is ignored), so a pending round_end is not lost.
func leave(state: Dictionary) -> void:
	if not _joined:
		return
	var body: String = ""
	if _confirmed and now_ms() >= _wait_until_ms:
		var now: int = now_ms()
		var events: Array = prune(_queue, now)
		events.append({"id": _next_id, "at": now, "kind": "leave", "state": state.duplicate(true)})
		body = body_text(_version, _name, now, last_batch(events, _name, _version, now))
	var url: String = _url()
	_end_session()
	_last_status = TEXT_OFF
	status_changed.emit(TEXT_OFF)
	state_changed.emit()
	if body != "":
		_send(url, _headers(), body, true)


## Called by the 5 s Timer (and by tests).
func tick() -> void:
	if not _joined:
		return
	if _queue.is_empty():
		# Liveness poll: an empty batch, so a closed code answers 410 even for an idle tester. It stores nothing on the hub.
		if _confirmed and not _in_flight_active and now_ms() - _last_send_ms >= LIVENESS_MS:
			_try_send(true)
		return
	_try_send(false)


func _url() -> String:
	return HUB_URL + "/calls/game/" + _code


func _headers() -> PackedStringArray:
	return PackedStringArray(["Content-Type: application/json"])


func _try_send(liveness: bool) -> void:
	if not _joined or _in_flight_active or now_ms() < _wait_until_ms:
		return
	var now: int = now_ms()
	_queue = prune(_queue, now)
	var batch: Array = [] if liveness else next_batch(_queue, _name, _version, now)
	if batch.is_empty() and not liveness:
		return
	_in_flight = batch
	_in_flight_active = true
	_in_flight_session = _session
	_in_flight_is_join = batch.any(func(e: Dictionary) -> bool: return e.kind == "join")
	_last_send_ms = now
	var err: int = _send(_url(), _headers(), body_text(_version, _name, now, batch), false)
	if err != OK:
		_apply(decide(HTTPRequest.RESULT_CANT_CONNECT, 0, DEFAULT_RETRY_AFTER_S, -1, _confirmed, _in_flight_is_join), 0, -1)


## The transport. Tests override it. `oneshot` sends on a fresh request that frees itself (the leave batch); otherwise on
## the session's request. Returns the Godot error.
func _send(url: String, headers: PackedStringArray, body: String, oneshot: bool) -> int:
	if oneshot:
		if not is_inside_tree():
			return ERR_UNCONFIGURED
		var once := HTTPRequest.new()
		once.timeout = REQUEST_TIMEOUT_S
		add_child(once)
		once.request_completed.connect(func(_r: int, _c: int, _h: PackedStringArray, _b: PackedByteArray) -> void: once.queue_free())
		var once_err: int = once.request(url, headers, HTTPClient.METHOD_POST, body)
		if once_err != OK:
			once.queue_free()
		return once_err
	if _request == null:
		return ERR_UNCONFIGURED
	return _request.request(url, headers, HTTPClient.METHOD_POST, body)


## The main request's answer (all four request_completed arguments).
func _deliver(result: int, status: int, headers: PackedStringArray, body: PackedByteArray) -> void:
	if not _in_flight_active or _in_flight_session != _session:
		return # an answer from before a leave or rejoin
	var accepted: int = -1
	var json := JSON.new() # parse_string would log an error for a failed request's empty body
	if json.parse(body.get_string_from_utf8()) == OK and json.data is Dictionary and json.data.get("accepted") is float:
		accepted = int(json.data["accepted"])
	_apply(decide(result, status, retry_after_seconds(headers), accepted, _confirmed, _in_flight_is_join), status, accepted)


func _apply(d: Dictionary, status: int, accepted: int) -> void:
	var sent_ids: Dictionary = {}
	for e in _in_flight:
		sent_ids[e.id] = true
	_in_flight = []
	_in_flight_active = false
	match str(d.action):
		"ok":
			_drop_sent(sent_ids)
			_backoff_step = 0
			_wait_until_ms = 0
			# accepted 0 on a later batch (dedupe, or the call's caps) is not a stop.
			if not _confirmed and accepted != 0:
				_confirmed = true
				status_changed.emit(TEXT_IN_CALL)
				state_changed.emit()
		"wait":
			_wait_until_ms = now_ms() + int(d.wait_s) * 1000
		"backoff":
			_wait_until_ms = now_ms() + backoff_seconds(_backoff_step) * 1000
			_backoff_step += 1
		"drop":
			_drop_sent(sent_ids)
			_backoff_step = 0
			_wait_until_ms = 0
			push_warning("[CallLink] a batch was refused with HTTP %d and dropped" % status)
		_:
			# not_found, ended, full, refused: the session is over.
			_end_session()
			_last_status = str(d.text)
			state_changed.emit()
			status_changed.emit(_last_status)


func _drop_sent(sent_ids: Dictionary) -> void:
	_queue = _queue.filter(func(e: Dictionary) -> bool: return not sent_ids.has(e.id))


## Stop sending: cancel the request, forget the queue, bump the session.
func _end_session() -> void:
	if _request != null and is_instance_valid(_request):
		_request.cancel_request()
	_session += 1
	_joined = false
	_confirmed = false
	_queue = []
	_in_flight = []
	_in_flight_active = false
	_wait_until_ms = 0
	_backoff_step = 0
