extends SceneTree
## "Join online" in the menus (#821): the Esc menu (runs the quit's save first; off during a live raid) and the title
## screen. Real nodes, no server. Run: godot --headless --path . -s tests/test_join_online_menu.gd

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_menu()
	await test_live_raid()
	await test_title()
	NetLaunch.net_disabled = false
	print("join online menu tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func _join_button(n: Node) -> Button:
	for b: Button in n.find_children("*", "Button", true, false):
		if b.text == "Join online" and not b.is_queued_for_deletion():
			return b
	return null


func _has_line(n: Node, text: String) -> bool:
	return n.find_children("*", "Label", true, false).any(func(l: Label) -> bool: return l.text == text)


func test_menu() -> void:
	print("-- Esc menu")
	var menu := PauseMenu.new()
	var order: Array = []
	menu.before_quit = func() -> void: order.append("save")
	menu.join_call = func() -> void: order.append("join")
	root.add_child(menu)
	menu.open()
	var b := _join_button(menu)
	check(b != null and not b.disabled and not _has_line(menu, "Finish your raid to join online"), "Join online is there")
	if b != null:
		b.pressed.emit()
	check(order == ["save", "join"], "it saves as a quit does, then joins (%s)" % [order])
	menu.queue_free()
	await process_frame


func test_live_raid() -> void:
	print("-- live raid")
	var menu := PauseMenu.new()
	var raid := Raid.new()
	menu.raid = raid
	var joined: Array = []
	menu.join_call = func() -> void: joined.append(true)
	root.add_child(menu)
	menu.open()
	var b := _join_button(menu)
	check(b != null and b.disabled and b.focus_mode == Control.FOCUS_NONE, "Join online is off during a live raid")
	check(_has_line(menu, "Finish your raid to join online"), "and says why")
	menu.queue_free()
	raid.free()
	await process_frame


func test_title() -> void:
	print("-- title screen")
	var title: TitleScreen = load(Boot.TITLE_SCENE).instantiate()
	root.add_child(title)
	current_scene = title
	await process_frame
	var b := _join_button(title)
	check(b != null and b == title.join_button and not b.disabled, "the title screen has Join online")
	PlaytestJoin.path = "user://test_join_online_menu.cfg"
	title.join_button.pressed.emit()
	for i in 60:
		if current_scene is PlaytestScreen:
			break
		await process_frame
	check(current_scene is PlaytestScreen and (current_scene as PlaytestScreen).state == "form",
		"which opens the join screen")
