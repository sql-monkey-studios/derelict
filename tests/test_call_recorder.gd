extends SceneTree
## Headless tests for screen recording in a dev call (#790) with the real recorder addon on a fake encoder and a fake
## upload: the unticked default, the Stop button, a call that ends and a full hub, driven from the pause menu's Dev call
## page. The addon is fetched by tools/fetch_call_recorder.sh and never committed: without it this file skips. Nothing
## reaches the hub.
## Run: godot --headless --path . -s tests/test_call_recorder.gd

const FakeLink := preload("res://tests/fake_call_link.gd")
const TMP := "user://test_call_recorder_profile.json"
const FOLDER := "user://test_call_recorder"
const TEXT_FULL := "screen recording stopped: the call's limit was reached"

var _failures := 0
var _checks := 0
var _scene: Node
var _menu: PauseMenu
var _link: FakeLink
var _rec: Node
var _native: Native
var _transport: Transport


## The encoder: every recorder it makes writes a segment only when the test asks for one.
class Native extends RefCounted:
	var made: Array = []

	func available() -> bool:
		return true

	func make() -> Object:
		var r := Encoder.new()
		made.append(r)
		return r

	func game_picture(_node: Node) -> Dictionary:
		return {"handle": 1, "width": 640, "height": 360}

	func blank_picture() -> Dictionary:
		return {"handle": 2, "width": 854, "height": 480}


class Encoder extends RefCounted:
	var folder := ""
	var running := false
	var captured := 0
	var out: Array = []

	func start(p_folder: String, _w: int, _h: int, _fps: int, _kbps: int) -> bool:
		folder = p_folder
		running = true
		DirAccess.make_dir_recursive_absolute(folder)
		return true

	func capture(_handle: int, _w: int, _h: int) -> void:
		captured += 1

	func segment() -> void:
		var path := folder.path_join("seg.mp4")
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_32(0)
		f.close()
		out.append({"path": path, "at": int(Time.get_unix_time_from_system() * 1000.0), "dur": 60000, "bytes": 4, "error": ""})

	func poll() -> Array:
		var got := out
		out = []
		return got

	func stop() -> void:
		running = false

	func stats() -> Dictionary:
		return {"finished": not running, "captured": captured, "dropped": 0, "encoded": captured, "main_us": 0,
				"encoder_cpu_us": 0, "gpu_us": 0, "gpu_timed": 0}


class Transport extends RefCounted:
	var sent: Array = []
	var answer := {}

	func send(request: Dictionary) -> int:
		sent.append(request)
		return OK

	func poll() -> Dictionary:
		var got := answer
		answer = {}
		return got

	func cancel() -> void:
		pass


func _initialize() -> void:
	await process_frame
	if not ResourceLoader.exists(CallLink.RECORDER_PATH):
		print("SKIP: the call recorder addon is not fetched (bash tools/fetch_call_recorder.sh)")
		quit(0)
		return
	Profile.save_path = TMP
	await test_unticked_by_default()
	await test_stop_button()
	await test_stop_click_is_not_a_shot()
	await test_badge_clear_of_the_hud()
	await test_call_that_ends()
	await test_hub_full()
	await test_call_full()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("call recorder tests: %d checks, %d failed" % [_checks, _failures])
	Input.flush_buffered_events()
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func click(c: Control) -> void:
	for pressed in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = pressed
		e.position = root.get_final_transform() * c.get_global_rect().get_center()
		e.global_position = e.position
		Input.parse_input_event(e)
		Input.flush_buffered_events()


func mouse(at: Vector2, pressed: bool) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = pressed
	e.position = at
	e.global_position = at
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func settle() -> void:
	await process_frame
	await process_frame


## A raid on the Dev call page, with the real recorder on the fakes.
func setup() -> void:
	Profile.current = Profile.new()
	Profile.current.tutorial_done = true
	_link = FakeLink.new()
	root.add_child(_link)
	_native = Native.new()
	_transport = Transport.new()
	_rec = (load(CallLink.RECORDER_PATH) as GDScript).new()
	_rec.auto_drive = false # drive() below calls frame() and tick()
	_rec.folder_root = FOLDER
	_rec.hub_url = "http://127.0.0.1:9" # never the real hub, whatever happens to the fake transport
	_rec.native = _native
	_rec.transport = _transport
	_link.adopt_recorder(_rec)
	_scene = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_scene)
	current_scene = _scene
	await settle()
	for c in _scene.get_children():
		if c is PauseMenu:
			_menu = c
	_menu.call_link = _link
	_menu.open()
	await settle()
	button("Dev call").pressed.emit()
	await settle()


func teardown() -> void:
	paused = false
	_scene.queue_free()
	_link.queue_free()
	await settle()


func button(text: String) -> Button:
	for b: Button in _menu.find_children("*", "Button", true, false):
		if b.text == text:
			return b
	return null


func box() -> CheckBox:
	return _menu.find_children("*", "CheckBox", true, false)[0]


func stop_button() -> Button:
	return _rec.find_child("RecStop", true, false)


func shows(text: String) -> bool:
	return _menu.find_children("*", "Label", true, false).any(func(l: Label) -> bool: return l.text == text)


func drive(frames := 12) -> void:
	for i in frames:
		_rec.frame()
		_rec.tick()


func join(accepted := 1) -> void:
	(_menu.find_children("*", "LineEdit", true, false)[1] as LineEdit).text = "ABC234"
	click(button("Join"))
	_link._deliver(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(),
			JSON.stringify({"ok": true, "accepted": accepted}).to_utf8_buffer())
	await settle()


## The encoder recording the game now, or null (the warm-up's is in its own folder).
func live() -> Encoder:
	for r: Encoder in _native.made:
		if r.running and not r.folder.ends_with("warm"):
			return r
	return null


func record() -> void:
	click(box())
	await join()
	drive()
	await settle()


func test_unticked_by_default() -> void:
	await setup()
	check(box().text == "Also record the game screen (only the game, no sound)" and not box().button_pressed,
			"the page shows the box, unticked, with the recorder's label")
	await join()
	drive(30)
	check(not _rec.is_recording() and _native.made.is_empty(), "in the call with the box unticked: nothing is recorded")
	check(not stop_button().is_visible_in_tree(), "and no REC badge")
	await teardown()


func test_stop_button() -> void:
	await setup()
	await record()
	check(_rec.is_recording() and box().button_pressed and stop_button().is_visible_in_tree(),
			"ticked before Join: recording, REC and Stop showing")
	var first := live()
	click(stop_button())
	await settle()
	check(not _rec.is_recording() and not first.running, "Stop: recording stops")
	check(not box().button_pressed and not _rec.consented() and not stop_button().is_visible_in_tree(),
			"the box unticks and the badge goes")
	check(_link.is_confirmed(), "the call itself goes on")
	await teardown()


## Fire is polled from Input, which a button taking the click does not stop: the Stop click must be kept off the gun.
func test_stop_click_is_not_a_shot() -> void:
	await setup()
	await record()
	_menu.close()
	await settle()
	var player: Player = _scene.get_node("Player")
	var fire_bits := NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	var ammo := player.ammo
	var at := root.get_final_transform() * stop_button().get_global_rect().get_center()
	mouse(at, true)
	check(NetInput.sample_controls(player).buttons & fire_bits == 0, "pressing Stop: the frame carries no fire")
	for i in 10:
		await physics_frame
	check(player.ammo == ammo, "and no shot while it is held")
	mouse(at, false)
	await settle()
	check(not _rec.is_recording(), "the click still stops the recording")
	for i in 3:
		await physics_frame
	mouse(root.get_final_transform() * Vector2(100, 200), true)
	check(NetInput.sample_controls(player).buttons & NetInput.FIRE_HELD != 0, "the next click fires again")
	mouse(root.get_final_transform() * Vector2(100, 200), false)
	await teardown()


func test_badge_clear_of_the_hud() -> void:
	await setup()
	await record()
	check(stop_button().get_global_rect().position.y >= CallLink.BADGE_TOP,
			"REC and Stop sit below the timer and the minimap")
	await teardown()


func test_call_that_ends() -> void:
	await setup()
	await record()
	var first := live()
	_link.queue_event("scene", {}, true)
	_link._deliver(HTTPRequest.RESULT_SUCCESS, 410, PackedStringArray(), PackedByteArray())
	await settle()
	var taken := first.captured
	drive(30)
	check(not _rec.is_recording() and not first.running and first.captured == taken, "the call ends: recording stops")
	check(not box().button_pressed and not _rec.consented(), "and the box is cleared")
	await teardown()


func test_hub_full() -> void:
	await setup()
	await record()
	var first := live()
	first.segment()
	drive(2)
	check(_transport.sent.size() == 1 and _transport.sent[0].url.begins_with("http://127.0.0.1:9/calls/screen/ABC234"),
			"a finished segment is uploaded for the call")
	_transport.answer = {"result": HTTPRequest.RESULT_SUCCESS, "code": 507, "retry_after": 0}
	drive(2)
	await settle()
	check(not _rec.is_recording() and not first.running, "HTTP 507, a full hub: recording stops")
	check(not box().button_pressed and not _rec.consented(), "the box unticks")
	check(shows(TEXT_FULL), "and the page says why")
	drive(30)
	check(_transport.sent.size() == 1, "nothing more is sent")
	click(box())
	await settle()
	check(not shows(TEXT_FULL), "ticking it again clears the line")
	await teardown()


func test_call_full() -> void:
	await setup()
	click(box())
	await join(0)
	drive(30)
	check(shows("this call is full") and not box().button_pressed and not _rec.consented(), "the call is full: the box is cleared")
	check(not _rec.is_recording() and live() == null, "and the game is never recorded")
	await teardown()
