extends SceneTree
## Headless PowerSwitch tests (#610). Run: godot --headless --path . -s tests/test_power_switch.gd
## Covers try_flip reach, the flipped signal, the silent flip(false) server path and the [E] POWER prompt state.
## Sfx.sink records every Sfx call, so nothing depends on audio output. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")

var _failures := 0
var _checks := 0
var _flips := 0


func _initialize() -> void:
	await process_frame # let the root enter the tree before building nodes
	test_reach_prompt_and_flip()
	test_repeat_flip_is_a_no_op()
	test_silent_flip()
	test_flip_is_independent_of_reach()
	print("power switch tests: %d checks, %d failed" % [_checks, _failures])
	Sfx.sink = null
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_switch() -> PowerSwitch:
	var sw := PowerSwitch.new()
	root.add_child(sw)
	_flips = 0
	sw.flipped.connect(func() -> void: _flips += 1)
	return sw


func make_player() -> Player:
	var p: Player = PLAYER_SCENE.instantiate()
	root.add_child(p)
	return p


func prompt_shown(sw: PowerSwitch) -> bool:
	return sw._prompt.shown


func test_reach_prompt_and_flip() -> void:
	var sink: Array = []
	Sfx.sink = sink
	var sw := make_switch()
	var p := make_player()
	check(not sw.try_flip() and not sw.is_on, "try_flip with no player near returns false and leaves the switch off")
	check(_flips == 0 and sink.is_empty(), "an out-of-reach flip emits nothing and plays no sound")
	check(not prompt_shown(sw), "the prompt is hidden with no player near")
	sw._on_body(p, true)
	check(sw.player_near(), "a Player entering makes player_near true")
	check(prompt_shown(sw), "the [E] POWER prompt shows while a player is near and the switch is off")
	check(sw.try_flip(), "try_flip with a player near returns true")
	check(sw.is_on, "the switch is on after the flip")
	check(_flips == 1, "flipped is emitted exactly once (got %d)" % _flips)
	check(not prompt_shown(sw), "the prompt is hidden after the flip even with the player still near")
	check(sink.size() == 1 and sink[0].name == &"power_switch", "an interact flip plays the power_switch sound")
	sw._on_body(p, false)
	check(not sw.player_near(), "leaving clears player_near")
	sw.queue_free()
	p.queue_free()


func test_repeat_flip_is_a_no_op() -> void:
	var sink: Array = []
	Sfx.sink = sink
	var sw := make_switch()
	var p := make_player()
	sw._on_body(p, true)
	check(sw.try_flip(), "first try_flip flips")
	sink.clear()
	check(not sw.try_flip(), "a second try_flip returns false")
	check(not sw.flip(), "a repeat flip() returns false")
	check(not sw.flip(false), "a repeat silent flip() returns false")
	check(_flips == 1 and sink.is_empty(), "a repeat emits nothing and plays no sound (flips %d)" % _flips)
	check(sw.is_on, "the switch stays on")
	sw.queue_free()
	p.queue_free()


func test_silent_flip() -> void:
	var sink: Array = []
	Sfx.sink = sink
	var sw := make_switch()
	check(sw.flip(false), "flip(false) on a fresh switch flips it")
	check(sw.is_on and _flips == 1, "the silent flip sets is_on and emits flipped once")
	check(sink.is_empty(), "flip(false) records no Sfx (got %s)" % [sink])
	check(not prompt_shown(sw), "the prompt stays hidden after a silent flip")
	sw.queue_free()


func test_flip_is_independent_of_reach() -> void:
	Sfx.sink = []
	var sw := make_switch()
	var p := make_player()
	sw._on_body(p, true)
	sw._on_body(p, true) # a repeated enter is idempotent
	check(sw.player_near() and prompt_shown(sw), "a repeated enter keeps the prompt shown")
	sw._on_body(p, false)
	check(not sw.player_near() and not prompt_shown(sw), "leaving hides the prompt")
	check(not sw.try_flip() and not sw.is_on, "try_flip after leaving returns false")
	check(sw.flip() and sw.is_on, "flip() itself needs no player near (the server checks reach)")
	sw.queue_free()
	p.queue_free()
