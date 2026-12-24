class_name FindingRaid
extends Control
## The "Finding a raid" screen (#801, plan 81 L9; design.md "Director front door and online docking"): what a derelict
## dock opens in an --online session. It asks the raid director for an instance, hands the assigned host and port to the
## networked scene (NetLaunch.pending), and shows the failure screen on a refusal or no answer. Esc / pad B cancels:
## the connection closes and the space map opens again. It reads and writes no profile.

const SCENE := "res://scenes/finding_raid.tscn"
const CANCEL_HINT := "{ui_cancel}: cancel"
const TITLE_REFUSED := "Could not join a raid"
## Refusals about the login itself keep the login screen's titles (PlaytestJoin.reject_title).
const LOGIN_CODES: Array[String] = ["bad_hello", "version", "token", "timeout", "dev_disabled", "bad_name",
		"invalid_ticket", "unavailable", "no_steam"]

## The derelict (the director's pool name) asked for, set by whoever opens the screen.
static var derelict := ""

## Tests set these: spy on the scene changes, stand in for the player's machine, and show failures when headless.
var scene_changer := Callable()
var standalone := true
var fail_screen_headless := false
var client: DirectorClient
var cancel_hint: Label


func _ready() -> void:
	MouseCapture.release()
	if standalone and DisplayServer.get_name() == "headless":
		Engine.max_fps = NetRaid.HEADLESS_MAX_FPS
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_CENTER)
	box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	box.grow_vertical = Control.GROW_DIRECTION_BOTH
	add_child(box)
	for line: String in ["Finding a raid", InputGlyphs.fill(CANCEL_HINT)]:
		var label := Label.new()
		label.text = line
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(label)
		cancel_hint = label # the last line
	InputDevice.hub.device_changed.connect(_on_device_changed)
	client = DirectorClient.new()
	client.assigned.connect(_on_assigned)
	client.refused.connect(_on_refused)
	client.failed.connect(_on_failed)
	client.start(NetLaunch.online, derelict)


func _on_device_changed(_device: int) -> void:
	cancel_hint.text = InputGlyphs.fill(CANCEL_HINT)


func _process(_delta: float) -> void:
	client.step()


func _exit_tree() -> void:
	client.close()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		client.close()
		_go(Boot.SPACE_SCENE)


func _on_assigned(host: String, port: int) -> void:
	var config := NetLaunch.online.duplicate()
	config.merge({"mode": NetLaunch.Mode.CLIENT, "host": host, "port": port, "online": true}, true)
	NetLaunch.pending = config
	_go(Boot.NET_SCENE)


func _on_refused(code: String) -> void:
	_fail(PlaytestJoin.reject_title(code) if code in LOGIN_CODES else TITLE_REFUSED, NetAuth.message_for(code))


func _on_failed(message: String) -> void:
	_fail(PlaytestJoin.TITLE_NO_JOIN, message)


func _fail(title: String, message: String) -> void:
	print("NET: no raid: %s" % message)
	if standalone and DisplayServer.get_name() == "headless" and not fail_screen_headless:
		get_tree().quit(1)
		return
	NetLaunch.net_disabled = true # Boot then opens the title route
	NetLaunch.login_title = title
	NetLaunch.login_error = message
	NetLaunch.rejoin = false
	_go(NetRaid.LOGIN_FAILED_SCENE)


## Deferred: a scene change may be asked for while the screen is still being added.
func _go(path: String) -> void:
	if scene_changer.is_valid():
		scene_changer.call(path)
	else:
		get_tree().change_scene_to_file.call_deferred(path)
