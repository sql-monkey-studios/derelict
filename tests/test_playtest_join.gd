extends SceneTree
## Join online's first half (#821): the remembered name and code (PlaytestJoin) and the screen that turns the server on
## (PlaytestScreen), with a fake gate and probe; then the real gate request against a local HTTP server and the real probe
## against a local ENet host. Run: godot --headless --path . -s tests/test_playtest_join.gd

const CFG := "user://test_playtest_join.cfg"

var _failures := 0
var _checks := 0
var _gate_answers: Array = [] # [status, body] per call, the last one repeating
var _codes: Array = []
var _probe_answers: Array = []
var _probed: Array = []
var _went: Array = []


func _initialize() -> void:
	await process_frame
	PlaytestJoin.path = CFG
	_wipe()
	test_memory()
	test_config()
	await test_first_time()
	await test_remembered()
	await test_messages()
	await test_give_up()
	await test_versions()
	await test_join_again()
	await test_back()
	await test_real_gate_request()
	await test_real_probe()
	_wipe()
	NetLaunch.pending = {}
	NetLaunch.net_disabled = false
	print("playtest join tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func _wipe() -> void:
	if FileAccess.file_exists(CFG):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(CFG))
	PlaytestJoin.rejoin = false
	PlaytestJoin.ask_again = false


func _sleep(sec: float) -> void:
	var until := Time.get_ticks_msec() + int(sec * 1000.0)
	while Time.get_ticks_msec() < until:
		await process_frame


func _until(cond: Callable, sec := 5.0) -> bool:
	var until := Time.get_ticks_msec() + int(sec * 1000.0)
	while not cond.call():
		if Time.get_ticks_msec() > until:
			return false
		await process_frame
	return true


func _gate(code: String) -> Dictionary:
	_codes.append(code)
	var a: Array = _gate_answers[0] if _gate_answers.size() == 1 else _gate_answers.pop_front()
	return {"status": a[0], "body": a[1]}


func _probe(ip: String, port: int) -> bool:
	_probed.append([ip, port])
	if _probe_answers.is_empty():
		return false
	return _probe_answers[0] if _probe_answers.size() == 1 else _probe_answers.pop_front()


## A screen with the fakes, in the tree. `tune` runs before it enters.
func _screen(tune := Callable()) -> PlaytestScreen:
	_codes.clear()
	_probed.clear()
	_went.clear()
	NetLaunch.pending = {}
	var s: PlaytestScreen = load(PlaytestJoin.SCENE).instantiate()
	s.gate = _gate
	s.probe = _probe
	s.resolve = func(_host: String) -> String: return "10.0.0.7"
	s.scene_changer = func(path: String) -> void: _went.append(path)
	s.retry_sec = 0.05
	if tune.is_valid():
		tune.call(s)
	root.add_child(s)
	await process_frame
	return s


func _drop(s: PlaytestScreen) -> void:
	s.queue_free()
	await process_frame


func _fits(s: PlaytestScreen) -> bool:
	for n in s.find_children("*", "Control", true, false):
		var c := n as Control
		if c.is_visible_in_tree() and (c is Label or c is Button or c is LineEdit) \
				and not Rect2(0, 0, 640, 360).encloses(c.get_global_rect()):
			print("outside the screen: %s %s" % [c, c.get_global_rect()])
			return false
	return true


func test_memory() -> void:
	print("-- remembered name and code")
	check(PlaytestJoin.load_saved() == {"name": "", "code": ""}, "nothing remembered on a new computer")
	PlaytestJoin.save("tom_k", "s3cret")
	check(PlaytestJoin.load_saved() == {"name": "tom_k", "code": "s3cret"}, "name and code come back from the file")
	check(PlaytestJoin.path == CFG and FileAccess.file_exists(CFG), "it is its own file, never the profile")
	check(PlaytestJoin.valid_name("a-B_9") and PlaytestJoin.valid_name("x".repeat(28)), "the dev-login rule: allowed names")
	for bad: String in ["", "two words", "x".repeat(29), "a\n", "é"]:
		check(not PlaytestJoin.valid_name(bad), "%s is not a name" % [bad.c_escape()])
	_wipe()


func test_config() -> void:
	print("-- config")
	var c := PlaytestJoin.config("10.0.0.7", 24600, "tom", "s3cret")
	check(c.mode == NetLaunch.Mode.CLIENT and c.error == "" and c.host == "10.0.0.7" and c.port == 24600
		and c.dev_login == "tom" and c.token == "s3cret" and c.playtest == true, "a client config marked playtest")
	var typed := NetLaunch.parse(PackedStringArray(["--connect", "h", "--playtest"]), false)
	check(not typed.get("playtest", false), "no command line can set playtest")
	check(PlaytestJoin.HOST == "derelict-raid.fly.dev" and PlaytestJoin.PORT == 24600
		and PlaytestJoin.GATE_URL == "https://derelict-raid.fly.dev/join", "the hosted server")
	check(PlaytestJoin.versions_differ("1.2.3", "1.2.4") and not PlaytestJoin.versions_differ("1.2.3", "1.2.3")
		and not PlaytestJoin.versions_differ("", "1.2.3") and not PlaytestJoin.versions_differ("1.2.3", ""),
		"versions are compared only when both sides have one")


func test_first_time() -> void:
	print("-- first time")
	_wipe()
	_gate_answers = [[200, '{"state":"starting","version":""}'], [200, '{"state":"started","version":""}']]
	_probe_answers = [false, true]
	var s := await _screen()
	check(s.state == "form" and s.name_field.is_visible_in_tree() and s.code_field.is_visible_in_tree()
		and _codes.is_empty(), "it asks for a name and the join code, and asks the gate nothing yet")
	check(s.name_field.has_focus() and _fits(s), "the name field has the focus and the form fits 640x360")
	s.name_field.text = "two words"
	s.code_field.text = "s3cret"
	s.join_button.pressed.emit()
	check(s.state == "form" and s.message_label.text.contains("letters") and not FileAccess.file_exists(CFG),
		"a bad name is refused with the rule: \"%s\"" % s.message_label.text)
	s.name_field.text = "tom"
	s.code_field.text = ""
	s.join_button.pressed.emit()
	check(s.state == "form" and s.message_label.text.contains("join code"), "an empty code is asked for")
	s.code_field.text = " s3cret "
	s.join_button.pressed.emit()
	check(s.state == "waiting" and s.message_label.text == "Starting the server..." and _fits(s),
		"then it says \"Starting the server...\"")
	check(PlaytestJoin.load_saved() == {"name": "tom", "code": "s3cret"}, "name and code are remembered")
	check(await _until(func() -> bool: return not _went.is_empty()), "it gets through")
	check(_went == [Boot.NET_SCENE], "to the net scene, once")
	check(_codes.size() >= 3 and _codes[0] == "s3cret", "it asked the gate again until the server answered (%d times)" % _codes.size())
	check(_probed.size() == 2 and _probed[0] == ["10.0.0.7", 24600], "and probed only once the gate said started")
	var c := NetLaunch.pending
	check(c.get("playtest") == true and c.host == "10.0.0.7" and c.dev_login == "tom" and c.token == "s3cret",
		"the net scene gets the playtest config")
	await _drop(s)


func test_remembered() -> void:
	print("-- remembered")
	_gate_answers = [[200, '{"state":"starting","version":""}']]
	var s := await _screen()
	check(s.state == "waiting" and not s.name_field.is_visible_in_tree(), "the next join asks nothing")
	check(s.change_button.is_visible_in_tree() and s.back_button.has_focus(), "with a way to change them, and Back focused")
	s.change_button.pressed.emit()
	check(s.state == "form" and s.name_field.text == "tom" and s.code_field.text == "s3cret", "the form is pre-filled")
	var asked := _codes.size()
	await _sleep(0.3)
	check(_codes.size() == asked and _went.is_empty(), "and nothing keeps asking the gate meanwhile")
	await _drop(s)


func test_messages() -> void:
	print("-- messages")
	_gate_answers = [[403, '{"error":"code"}']]
	var s := await _screen()
	await _until(func() -> bool: return s.state == "form")
	check(s.state == "form" and s.title_label.text == "Wrong join code" and s.code_field.text == ""
		and s.name_field.text == "tom", "a wrong code asks again: \"%s\"" % s.title_label.text)
	check(s.code_field.has_focus() and _codes.size() == 1, "on the code field, after one try")
	await _drop(s)
	_gate_answers = [[429, '{"error":"rate"}']]
	s = await _screen()
	await _until(func() -> bool: return s.state == "failed")
	check(s.message_label.text == "Too many wrong codes. Wait a minute." and s.title_label.text == "Could not join",
		"429: \"%s\"" % s.message_label.text)
	check(s.retry_button.is_visible_in_tree() and s.retry_button.has_focus() and _fits(s), "with Try again, focused")
	_gate_answers = [[200, '{"state":"starting","version":""}']]
	s.retry_button.pressed.emit()
	check(s.state == "waiting", "which tries again")
	await _drop(s)
	# The screen's ask_again one-shot (the server refused the code): the form, not another try.
	PlaytestJoin.ask_again = true
	s = await _screen()
	check(s.state == "form" and s.title_label.text == "Wrong join code" and _codes.is_empty() and not PlaytestJoin.ask_again,
		"after the server refuses the code it asks again")
	await _drop(s)
	check(PlaytestJoin.reject_title("in_use") == "Could not join" and PlaytestJoin.reject_message("in_use")
		== "Your name is already in the raid. If that was you, wait half a minute and join again. If not, use another name.",
		"a name already in the raid says what to do")
	check(PlaytestJoin.reject_message("full") == "This raid is full. Try again later.",
		"a full raid says nothing about docking, which these players cannot do") # #836


func test_give_up() -> void:
	print("-- give up")
	var not_start := "The server will not start. Check your internet, then try again in a minute."
	for answer: Array in [[503, '{"error":"start"}'], [0, ""], [200, "not json"], [200, '{"state":"started","version":""}']]:
		_gate_answers = [answer]
		_probe_answers = []
		var s := await _screen(func(n: PlaytestScreen) -> void: n.give_up_sec = 0.4)
		check(s.state == "waiting", "%s: it keeps trying at first" % [answer])
		await _until(func() -> bool: return s.state == "failed")
		check(s.message_label.text == not_start and _codes.size() > 1 and _went.is_empty(),
			"%s: then gives up: \"%s\"" % [answer, s.message_label.text])
		await _drop(s)
	var hung := await _screen(func(n: PlaytestScreen) -> void:
		n.give_up_sec = 0.3
		n.gate = func(_code: String) -> Dictionary:
			await create_timer(30.0).timeout
			return {})
	await _until(func() -> bool: return hung.state == "failed")
	check(hung.message_label.text == not_start, "a gate that never answers is given up on too")
	await _drop(hung)
	var shipped: PlaytestScreen = load(PlaytestJoin.SCENE).instantiate()
	check(shipped.give_up_sec == 90.0 and shipped.retry_sec == 3.0 and shipped.rejoin_delay == 2.0,
		"the shipped times: 90 s, every 3 s, 2 s before joining again")
	shipped.free()


func test_versions() -> void:
	print("-- versions")
	var had: Variant = ProjectSettings.get_setting("application/config/version", "")
	ProjectSettings.set_setting("application/config/version", "1.2.3")
	_gate_answers = [[200, '{"state":"started","version":"1.3.0"}']]
	_probe_answers = [true]
	var s := await _screen()
	await _until(func() -> bool: return s.state == "failed")
	check(s.title_label.text == "Different versions" and s.message_label.text.contains("1.3.0")
		and s.message_label.text.contains("1.2.3") and _went.is_empty() and _probed.is_empty(),
		"a different version is said before connecting: \"%s\"" % s.message_label.text)
	await _drop(s)
	_gate_answers = [[200, '{"state":"started","version":"1.2.3"}']]
	s = await _screen()
	check(await _until(func() -> bool: return not _went.is_empty()), "the same version joins")
	await _drop(s)
	ProjectSettings.set_setting("application/config/version", had)


func test_join_again() -> void:
	print("-- join again")
	_gate_answers = [[200, '{"state":"started","version":""}']]
	_probe_answers = [true]
	PlaytestJoin.rejoin = true
	var s := await _screen(func(n: PlaytestScreen) -> void: n.rejoin_delay = 0.5)
	check(s.state == "waiting" and not PlaytestJoin.rejoin, "join again starts at once, the flag used up")
	await _sleep(0.25)
	check(_codes.is_empty() and _probed.is_empty(), "but waits before it asks or probes")
	check(await _until(func() -> bool: return not _went.is_empty()), "then joins")
	await _drop(s)


func test_back() -> void:
	print("-- back")
	_gate_answers = [[200, '{"state":"starting","version":""}']]
	NetLaunch.net_disabled = false
	var s := await _screen()
	s.back_button.pressed.emit()
	check(NetLaunch.net_disabled and _went == [PlaytestJoin.MENU_SCENE], "Back returns to single player")
	var asked := _codes.size()
	await _sleep(0.3)
	check(_codes.size() == asked, "and stops asking")
	await _drop(s)
	s = await _screen()
	var e := InputEventAction.new()
	e.action = "ui_cancel"
	e.pressed = true
	Input.parse_input_event(e)
	Input.flush_buffered_events()
	await process_frame
	check(_went == [PlaytestJoin.MENU_SCENE], "so does Esc / B")
	await _drop(s)


func test_real_gate_request() -> void:
	print("-- the gate request over HTTP")
	var http := TCPServer.new()
	var port := 0
	for attempt in 5:
		port = randi_range(20000, 45000)
		if http.listen(port, "127.0.0.1") == OK:
			break
	var s := await _screen(func(n: PlaytestScreen) -> void:
		n.gate = Callable()
		n.gate_url = "http://127.0.0.1:%d/join" % port
		n.retry_sec = 30.0)
	var conn: Array = []
	await _until(func() -> bool: return http.is_connection_available())
	if not http.is_connection_available():
		check(false, "the screen calls the gate")
		await _drop(s)
		return
	conn.append(http.take_connection())
	var got := [""]
	await _until(func() -> bool:
		var peer: StreamPeerTCP = conn[0]
		peer.poll()
		var n := peer.get_available_bytes()
		if n > 0:
			got[0] += (peer.get_data(n)[1] as PackedByteArray).get_string_from_utf8()
		return got[0].ends_with("}"))
	var request: String = got[0]
	check(request.begins_with("POST /join HTTP/1.1\r\n"), "POST /join")
	check(request.contains("Content-Type: application/json"), "as JSON")
	check(not request.to_lower().contains("accept-encoding"),
		"and offering no compression: Fly's edge gzips the answer, which HTTPRequest then reads as empty")
	check(JSON.parse_string(request.get_slice("\r\n\r\n", 1)) == {"code": "s3cret"}, "with the join code as its body")
	var body := '{"error":"code"}'
	(conn[0] as StreamPeerTCP).put_data(("HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: %d\r\n"
		% body.length() + "Connection: close\r\n\r\n" + body).to_utf8_buffer())
	check(await _until(func() -> bool: return s.state == "form"), "the answer's status is read (403: the form again)")
	await _drop(s)
	http.stop()


func test_real_probe() -> void:
	print("-- probe")
	var host := ENetConnection.new()
	var port := 0
	for attempt in 5:
		port = randi_range(20000, 45000)
		if host.create_host_bound("127.0.0.1", port) == OK:
			break
	var pump := func() -> void: host.service(0)
	process_frame.connect(pump)
	check(await DevServer.answers(self, port, 2.0, "127.0.0.1"), "a probe of a named host that is up")
	check(await DevServer.answers(self, port, 2.0), "127.0.0.1 is the default")
	PlaytestJoin.save("tom", "s3cret")
	_gate_answers = [[200, '{"state":"started","version":""}']]
	var s := await _screen(func(n: PlaytestScreen) -> void:
		n.probe = Callable()
		n.resolve = Callable()
		n.host = "localhost"
		n.port = port)
	check(await _until(func() -> bool: return not _went.is_empty(), 10.0), "the screen's own resolve and probe get through")
	check(NetLaunch.pending.get("host") == "127.0.0.1", "to the IPv4 address of the name (%s)" % NetLaunch.pending.get("host"))
	await _drop(s)
	process_frame.disconnect(pump)
	host.destroy()
