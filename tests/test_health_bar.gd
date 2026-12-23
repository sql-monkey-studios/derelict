extends SceneTree
## Direct edge checks for HealthBar (#618). Run: godot --headless --path . -s tests/test_health_bar.gd
## Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_fill_ratio()
	test_segment_fill_clamps()
	test_step_null_player()
	test_first_step_seeds()
	test_damage_during_tick()
	test_second_heal_during_tick()
	test_ghost_floor()
	test_fill_color_bands()
	await process_frame
	print("health bar tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_bar(hp: float, max_hp: float) -> Array:
	var p := Player.new()
	p.max_hp = max_hp
	p.hp = hp
	var bar := HealthBar.new()
	bar.player = p
	return [bar, p]


func test_fill_ratio() -> void:
	var bar := HealthBar.new()
	check(bar.fill_ratio() == 0.0, "fill_ratio is 0 with a null player")
	var pair := make_bar(50.0, 100.0)
	var b: HealthBar = pair[0]
	var p: Player = pair[1]
	p.max_hp = 0.0
	check(b.fill_ratio() == 0.0, "fill_ratio is 0 when max_hp is 0")
	p.max_hp = -5.0
	check(b.fill_ratio() == 0.0, "fill_ratio is 0 when max_hp is negative")
	p.max_hp = 100.0
	p.hp = 150.0
	check(b.fill_ratio() == 1.0, "fill_ratio clamps to 1 when hp > max_hp")
	p.hp = -10.0
	check(b.fill_ratio() == 0.0, "fill_ratio clamps to 0 when hp < 0")
	bar.free()
	b.free()
	p.free()


func test_segment_fill_clamps() -> void:
	var neg_ok := true
	var over_ok := true
	for i in HealthBar.SEGMENTS:
		neg_ok = neg_ok and HealthBar.segment_fill(i, -0.5) == 0.0
		over_ok = over_ok and HealthBar.segment_fill(i, 1.5) == 1.0
	check(neg_ok, "negative ratio gives 0 for every segment")
	check(over_ok, "ratio > 1 gives 1 for every segment")


func test_step_null_player() -> void:
	var bar := HealthBar.new()
	bar.step(0.5)
	check(bar.flash_left == 0.0 and bar.tick_left == 0.0 and bar.ghost_hp == 0.0 and bar.tick_from == 0.0, "step with a null player changes no state")
	bar.free()


func test_first_step_seeds() -> void:
	var pair := make_bar(60.0, 100.0)
	var b: HealthBar = pair[0]
	b.step(0.0)
	check(is_equal_approx(b.ghost_hp, 60.0), "first step seeds ghost_hp to current hp")
	check(b.flash_left == 0.0 and b.tick_left == 0.0, "first step starts no flash and no tick")
	b.free()
	(pair[1] as Player).free()


func test_damage_during_tick() -> void:
	var pair := make_bar(50.0, 100.0)
	var b: HealthBar = pair[0]
	var p: Player = pair[1]
	b.step(0.0)
	p.hp = 70.0
	b.step(0.0)
	check(b.tick_left > 0.0, "heal starts a tick")
	p.hp = 40.0
	b.step(0.0)
	check(b.tick_left == 0.0, "damage during a tick cancels it")
	check(b.flash_left > 0.0, "damage during a tick starts the flash")
	b.free()
	p.free()


func test_second_heal_during_tick() -> void:
	var pair := make_bar(50.0, 100.0)
	var b: HealthBar = pair[0]
	var p: Player = pair[1]
	b.step(0.0)
	p.hp = 60.0
	b.step(0.0)
	check(is_equal_approx(b.tick_from, 50.0), "first heal records tick_from")
	b.step(0.3)
	var partial := b.tick_left
	p.hp = 80.0
	b.step(0.0)
	check(is_equal_approx(b.tick_from, 50.0), "second heal keeps the lower tick_from")
	check(is_equal_approx(b.tick_left, HealthBar.TICK_TIME) and b.tick_left > partial, "second heal refreshes tick_left")
	b.free()
	p.free()


func test_ghost_floor() -> void:
	var pair := make_bar(100.0, 100.0)
	var b: HealthBar = pair[0]
	var p: Player = pair[1]
	b.step(0.0)
	p.hp = 40.0
	b.step(0.0)
	check(b.ghost_hp >= p.hp, "ghost_hp starts at or above hp after damage")
	var ok := true
	for i in 40:
		b.step(0.05)
		ok = ok and b.ghost_hp >= p.hp
	check(ok, "ghost_hp never drops below current hp while draining")
	check(is_equal_approx(b.ghost_hp, p.hp), "ghost_hp settles at hp")
	b.free()
	p.free()


func test_fill_color_bands() -> void:
	var bar := HealthBar.new()
	var green := bar._fill_color(0.9)
	var amber := bar._fill_color(0.4)
	var red := bar._fill_color(0.1)
	check(green != amber and amber != red and green != red, "three distinct colour bands")
	check(bar._fill_color(0.5) == amber, "0.5 falls in the amber band")
	check(bar._fill_color(0.25) == red, "0.25 falls in the red band")
	check(bar._fill_color(0.51) == green, "just above 0.5 is green")
	bar.free()
