class_name PlaytestScreen
extends Control
## The "Join online" screen (#821): asks for a name and the join code the first time (and again after a wrong code), then
## "Starting the server..." while it asks the gate every `retry_sec` (which starts the machine) and, once the gate says
## started, probes the server over UDP; when it answers, the playtest config goes to the net scene (NetLaunch.pending).
## Gives up after `give_up_sec`. Back returns to single player. Writes nothing to the profile.

const FONT := 8
const WIDTH := 320.0
const STARTING := "Starting the server..."
const PROBE_WAIT_SEC := 2.0
const HTTP_TIMEOUT_SEC := 10.0

## Test seams (invalid = the real thing). Each may be a coroutine.
## gate: (code) -> {status: int (0 = no answer), body: String}. probe: (ip, port) -> bool. resolve: (host) -> IPv4 or "".
var gate := Callable()
var probe := Callable()
var resolve := Callable()
var scene_changer := Callable()
var gate_url := PlaytestJoin.GATE_URL
var host := PlaytestJoin.HOST
var port := PlaytestJoin.PORT
var retry_sec := 3.0
var give_up_sec := 90.0
var rejoin_delay := 2.0

## "form", "waiting" or "failed".
var state := ""
var title_label: Label
var message_label: Label
var name_field: LineEdit
var code_field: LineEdit
var join_button: Button
var retry_button: Button
var change_button: Button
var back_button: Button

var _form: VBoxContainer
var _attempt := 0 # a new one, or leaving a wait, ends the running loop
var _elapsed := 0.0
var _http: HTTPRequest


func _ready() -> void:
	MouseCapture.release()
	get_tree().paused = false
	_build()
	var saved := PlaytestJoin.load_saved()
	name_field.text = saved.name
	code_field.text = saved.code
	var delay := rejoin_delay if PlaytestJoin.rejoin else 0.0
	PlaytestJoin.rejoin = false
	if PlaytestJoin.ask_again:
		PlaytestJoin.ask_again = false
		_wrong_code()
	elif PlaytestJoin.valid_name(saved.name) and not saved.code.is_empty():
		_start(delay)
	else:
		_show_form("Join online", PlaytestJoin.NAME_RULE)


func _process(delta: float) -> void:
	if state != "waiting":
		return
	_elapsed += delta
	if _elapsed >= give_up_sec:
		_fail(PlaytestJoin.TITLE_NO_JOIN, PlaytestJoin.WILL_NOT_START)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		back()


## Join: check what was typed, remember it, and start.
func submit() -> void:
	var player_name := name_field.text.strip_edges()
	var code := code_field.text.strip_edges()
	if not PlaytestJoin.valid_name(player_name):
		_show_form("Join online", PlaytestJoin.NAME_RULE)
		name_field.grab_focus()
		return
	if code.is_empty():
		_show_form("Join online", PlaytestJoin.NEED_CODE)
		code_field.grab_focus()
		return
	name_field.text = player_name
	code_field.text = code
	PlaytestJoin.save(player_name, code)
	_start(0.0)


func change() -> void:
	_attempt += 1
	_show_form("Join online", PlaytestJoin.NAME_RULE)


func back() -> void:
	_attempt += 1
	state = ""
	NetLaunch.net_disabled = true # Boot then ignores any net flags: single player
	_go(PlaytestJoin.MENU_SCENE)


# --- joining ----------------------------------------------------------------------------------------------------------

func _start(delay: float) -> void:
	_attempt += 1
	_elapsed = -delay
	state = "waiting"
	title_label.text = "Join online"
	message_label.text = STARTING
	_show_only([change_button, back_button])
	back_button.grab_focus()
	_run(_attempt, delay)


## The join loop. Everything it awaits belongs to this node (or writes into a box, _ask), so a freed screen ends it.
func _run(attempt: int, delay: float) -> void:
	if delay > 0.0 and not await _sleep(attempt, delay):
		return
	var ip := ""
	while attempt == _attempt:
		var code := code_field.text
		var call := gate.bind(code) if gate.is_valid() else PlaytestScreen._post.bind(_new_request(), gate_url, code)
		var res: Variant = await _ask(attempt, call)
		if attempt != _attempt:
			return
		match int(res.get("status", 0)):
			403:
				_wrong_code()
				return
			429:
				_fail(PlaytestJoin.TITLE_NO_JOIN, PlaytestJoin.TOO_MANY)
				return
			200:
				var json := JSON.new() # parse_string() would log an error for a garbled answer
				var data: Variant = json.data if json.parse(str(res.get("body", ""))) == OK else null
				if typeof(data) == TYPE_DICTIONARY:
					var server := str(data.get("version", ""))
					var game := PlaytestJoin.game_version()
					if PlaytestJoin.versions_differ(server, game):
						_fail(PlaytestJoin.TITLE_VERSIONS,
							"The server runs version %s and your game is %s. %s" % [server, game,
							"Update the game, or try again in a few minutes."])
						return
					if data.get("state") == "started":
						if ip.is_empty():
							var found: Variant = await _ask(attempt, resolve.bind(host) if resolve.is_valid()
								else PlaytestScreen._resolve_ipv4.bind(get_tree(), host))
							if attempt != _attempt:
								return
							ip = str(found)
						if not ip.is_empty():
							var up: Variant = await _ask(attempt, probe.bind(ip, port) if probe.is_valid()
								else DevServer.answers.bind(get_tree(), port, PROBE_WAIT_SEC, ip))
							if attempt != _attempt:
								return
							if up:
								_connect(ip)
								return
		if not await _sleep(attempt, retry_sec):
			return


func _connect(ip: String) -> void:
	_attempt += 1
	state = ""
	NetLaunch.pending = PlaytestJoin.config(ip, port, name_field.text, code_field.text)
	_go(Boot.NET_SCENE)


## A timer of this node's own: false when the attempt ended meanwhile.
func _sleep(attempt: int, seconds: float) -> bool:
	var t := Timer.new()
	t.one_shot = true
	add_child(t)
	t.start(seconds)
	await t.timeout
	t.queue_free()
	return attempt == _attempt


## `call`'s result, awaited through a box: the coroutine it may be never holds this node, so leaving the screen while it
## runs is safe. Null once the attempt ended.
func _ask(attempt: int, call: Callable) -> Variant:
	var box := {}
	PlaytestScreen._into(box, call)
	while not box.has("value"):
		if not await _sleep(attempt, 0.02):
			return null
	return box.value


static func _into(box: Dictionary, call: Callable) -> void:
	box.value = await call.call()


func _new_request() -> HTTPRequest:
	if _http != null:
		_http.queue_free() # one request at a time; a dropped one goes with its node
	_http = HTTPRequest.new()
	_http.timeout = HTTP_TIMEOUT_SEC
	_http.accept_gzip = false # Fly's edge compresses the gate's answer, which HTTPRequest then reads as empty
	add_child(_http)
	return _http


static func _post(http: HTTPRequest, url: String, code: String) -> Dictionary:
	if http.request(url, ["Content-Type: application/json"], HTTPClient.METHOD_POST,
			JSON.stringify({"code": code})) != OK:
		return {"status": 0, "body": ""}
	var r: Array = await http.request_completed
	if r[0] != HTTPRequest.RESULT_SUCCESS:
		return {"status": 0, "body": ""}
	return {"status": r[1], "body": (r[3] as PackedByteArray).get_string_from_utf8()}


static func _resolve_ipv4(tree: SceneTree, name_or_ip: String) -> String:
	var id := IP.resolve_hostname_queue_item(name_or_ip, IP.TYPE_IPV4)
	if id == IP.RESOLVER_INVALID_ID:
		return ""
	while IP.get_resolve_item_status(id) == IP.RESOLVER_STATUS_WAITING:
		await tree.process_frame
	var ip := IP.get_resolve_item_address(id) if IP.get_resolve_item_status(id) == IP.RESOLVER_STATUS_DONE else ""
	IP.erase_resolve_item(id)
	return ip


func _go(path: String) -> void:
	if scene_changer.is_valid():
		scene_changer.call(path)
	else:
		get_tree().change_scene_to_file.call_deferred(path)


# --- views ------------------------------------------------------------------------------------------------------------

func _wrong_code() -> void:
	_attempt += 1
	code_field.text = ""
	_show_form(PlaytestJoin.TITLE_WRONG_CODE, PlaytestJoin.WRONG_CODE)
	code_field.grab_focus()


func _show_form(title: String, message: String) -> void:
	state = "form"
	title_label.text = title
	message_label.text = message
	_show_only([_form, join_button, back_button])
	var f := get_viewport().gui_get_focus_owner()
	if f == null or not f.is_visible_in_tree():
		(name_field if name_field.text.is_empty() else code_field if code_field.text.is_empty() else join_button).grab_focus()


func _fail(title: String, message: String) -> void:
	_attempt += 1
	state = "failed"
	title_label.text = title
	message_label.text = message
	_show_only([retry_button, change_button, back_button])
	retry_button.grab_focus()


func _show_only(shown: Array) -> void:
	for c: Control in [_form, join_button, retry_button, change_button, back_button]:
		c.visible = shown.has(c)


func _build() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.color = StashScreen.BACKGROUND
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)
	var box := VBoxContainer.new()
	box.position = Vector2((640.0 - WIDTH) / 2.0, 72)
	box.custom_minimum_size.x = WIDTH
	box.add_theme_constant_override("separation", 6)
	add_child(box)
	title_label = _label(box, "Join online")
	title_label.add_theme_font_size_override("font_size", 16)
	message_label = _label(box, "")
	message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message_label.custom_minimum_size.x = WIDTH
	_form = VBoxContainer.new()
	box.add_child(_form)
	name_field = _field("Name", 28)
	code_field = _field("Join code", 128)
	code_field.secret = true
	join_button = _button(box, "Join", submit)
	retry_button = _button(box, "Try again", func() -> void: _start(0.0))
	change_button = _button(box, "Change name or code", change)
	back_button = _button(box, "Back to single player", back)


func _label(parent: Node, text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", FONT)
	parent.add_child(l)
	return l


func _field(text: String, max_length: int) -> LineEdit:
	var row := HBoxContainer.new()
	var l := _label(row, text)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	l.custom_minimum_size.x = 80
	var field := LineEdit.new()
	field.max_length = max_length
	field.add_theme_font_size_override("font_size", FONT)
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	field.text_submitted.connect(func(_text: String) -> void: submit())
	row.add_child(field)
	_form.add_child(row)
	return field


func _button(parent: Node, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.add_theme_font_size_override("font_size", FONT)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	b.custom_minimum_size.x = 160
	b.pressed.connect(cb)
	parent.add_child(b)
	return b
