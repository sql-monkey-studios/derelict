extends SceneTree
## Headless tests for the Hud weight helpers (#677): over_weight_limit, weight_penalty_text, weight_label_text.
## Run: godot --headless --path . -s tests/test_hud_weight.gd

const Hud := preload("res://scripts/hud.gd")

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_over_weight_limit()
	test_penalty_text()
	test_label_text()
	test_zero_capacity()
	print("hud weight tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_player(weight: float) -> Player:
	var p := Player.new()
	p.weight = weight
	return p


func test_over_weight_limit() -> void:
	var p := make_player(1.0)
	check(Hud.over_weight_limit(p), "exactly at the limit counts as over")
	p.weight = 0.95
	check(not Hud.over_weight_limit(p), "just under the limit is not over")
	p.weight = 0.0
	check(not Hud.over_weight_limit(p), "empty is not over")
	p.free()


func test_penalty_text() -> void:
	var p := make_player(Player.OVERLOAD_WEIGHT)
	check(Hud.weight_penalty_text(p) == "jump -51%, climb -55%, run -15%", "the worst load lists jump, climb and run: '%s'" % Hud.weight_penalty_text(p))
	p.weight = 1.0
	check(Hud.weight_penalty_text(p) == "jump -36%, climb -55%, run -15%", "at the limit the jump costs less: '%s'" % Hud.weight_penalty_text(p))
	p.weight = 0.0
	check(Hud.weight_penalty_text(p) == "", "no load, no penalty text")
	p.weight = 1.0
	p.heavy_run_factor = 1.0
	check(Hud.weight_penalty_text(p) == "jump -36%, climb -55%", "a 0%% run term is left out: '%s'" % Hud.weight_penalty_text(p))
	p.heavy_climb_factor = 1.0
	check(Hud.weight_penalty_text(p) == "jump -36%", "a 0%% climb term is left out too: '%s'" % Hud.weight_penalty_text(p))
	p.heavy_jump_factor = 1.0
	check(Hud.weight_penalty_text(p) == "", "all terms 0% gives empty text")
	p.free()
	# At half load the penalty is already non-empty, and each term is a whole percent.
	var half := make_player(Hud.HEAVY_SHOW_WEIGHT)
	var text := Hud.weight_penalty_text(half)
	check(text == "jump -19%, climb -28%, run -7%", "half load shows all three terms: '%s'" % text)
	half.free()


func test_label_text() -> void:
	var p := make_player(0.45)
	check(Hud.weight_label_text(p) == "", "just under the 0.5 boundary shows nothing")
	p.weight = Hud.HEAVY_SHOW_WEIGHT
	var heavy := Hud.weight_label_text(p)
	check(heavy.begins_with("HEAVY  jump -19%") and heavy.ends_with("  0.0/40.0 kg"), "at 0.5 it reads HEAVY with penalty and kg: '%s'" % heavy)
	p.weight = 1.0
	check(Hud.weight_label_text(p) == "OVERLOADED  jump -36%, climb -55%, run -15%  0.0/40.0 kg", "at the limit it reads OVERLOADED: '%s'" % Hud.weight_label_text(p))
	p.weight = Player.OVERLOAD_WEIGHT
	check(Hud.weight_label_text(p) == "OVERLOADED  jump -51%, climb -55%, run -15%  0.0/40.0 kg", "past the limit it shows the deeper jump cost: '%s'" % Hud.weight_label_text(p))
	p.weight = 0.9
	check(Hud.weight_label_text(p).begins_with("HEAVY"), "0.9 is still only HEAVY")
	p.free()


func test_zero_capacity() -> void:
	var p := make_player(Player.OVERLOAD_WEIGHT)
	p.max_carry_kg = 0.0
	check(is_equal_approx(p.carry_capacity(), 0.0), "capacity is 0")
	check(Hud.over_weight_limit(p), "over the limit with zero capacity")
	var text := Hud.weight_label_text(p)
	check(text == "OVERLOADED  jump -51%, climb -55%, run -15%", "zero capacity drops the kg readout: '%s'" % text)
	check(not text.contains("kg"), "no kg text when capacity is 0")
	p.free()
