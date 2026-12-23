extends SceneTree
## Pad View button (#347): a tap opens the bag (acted on at release), holding it toggles the minimap. Keyboard Tab is
## unchanged. Run: godot --headless --path . -s tests/test_view_hold.gd. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")

var _failures := 0
var _checks := 0
var minimap_toggles := 0


class Probe:
	extends Node
	var owner_test


	func _unhandled_input(event: InputEvent) -> void:
		if event.is_action_pressed("toggle_minimap"):
			owner_test.minimap_toggles += 1


func _initialize() -> void:
	await process_frame
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var player: Player = PLAYER_SCENE.instantiate()
	player.level_path = NodePath("../Level")
	player.inventory = Inventory.new(10, 6)
	root_node.add_child(player)
	var looting := Looting.new()
	looting.setup(player)
	root_node.add_child(looting)
	var probe := Probe.new()
	probe.owner_test = self
	root_node.add_child(probe)
	root.add_child(root_node)
	player.global_position = Vector2(6 * Level.TILE + 8, 66 * Level.TILE)
	await process_frame

	check(InputGlyphs.label_for(&"inventory", true) == "View", "pad: the bag prompt is View")
	check(InputGlyphs.label_for(&"toggle_minimap", true) == "Hold View", "pad: the minimap prompt is Hold View")
	check(InputGlyphs.label_for(&"toggle_minimap", false) == "M", "keyboard: the minimap prompt is M")

	# Tap: release before the hold time opens the bag.
	looting._unhandled_input(view(true))
	Input.action_press("inventory")
	check(not looting.bag_open, "a View press alone does not open the bag yet")
	looting._process(0.1)
	Input.action_release("inventory")
	looting._unhandled_input(view(false))
	check(looting.bag_open, "a View tap opens the bag on release")
	check(minimap_toggles == 0, "a tap does not toggle the minimap")
	looting.close_bag()
	await process_frame

	# Hold: the minimap toggles once, and the release does not open the bag.
	looting._unhandled_input(view(true))
	Input.action_press("inventory") # the button really is down
	looting._process(Looting.VIEW_HOLD_SEC + 0.05)
	Input.flush_buffered_events()
	await process_frame
	check(minimap_toggles == 1, "holding View toggles the minimap (%d)" % minimap_toggles)
	looting._process(1.0)
	Input.flush_buffered_events()
	await process_frame
	check(minimap_toggles == 1, "it toggles once per hold")
	looting._unhandled_input(view(false))
	check(not looting.bag_open, "releasing a hold does not open the bag")
	Input.action_release("inventory")

	# Swallowed release: the button is up but Looting never saw the release; nothing toggles.
	looting._unhandled_input(view(true))
	Input.action_press("inventory")
	looting._process(0.1)
	Input.action_release("inventory")
	looting._process(Looting.VIEW_HOLD_SEC + 0.5)
	Input.flush_buffered_events()
	await process_frame
	check(minimap_toggles == 1, "a swallowed release does not toggle the minimap (%d)" % minimap_toggles)
	looting._unhandled_input(view(false))
	check(not looting.bag_open, "and the late release opens no bag")

	# Focus loss clears the hold too.
	looting._unhandled_input(view(true))
	looting._notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
	Input.action_press("inventory")
	looting._process(Looting.VIEW_HOLD_SEC + 0.5)
	Input.action_release("inventory")
	Input.flush_buffered_events()
	await process_frame
	check(minimap_toggles == 1, "focus loss mid-hold cancels the toggle (%d)" % minimap_toggles)

	# Keyboard Tab still opens the bag on press.
	var tab := InputEventKey.new()
	tab.physical_keycode = KEY_TAB
	tab.pressed = true
	looting._unhandled_input(tab)
	check(looting.bag_open, "keyboard Tab opens the bag on press")

	print("view hold tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func view(down: bool) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.button_index = JOY_BUTTON_BACK
	e.pressed = down
	return e


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)
