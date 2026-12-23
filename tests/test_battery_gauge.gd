extends SceneTree
## Headless BatteryGauge presentation tests (#657): bar colour bands, fill clamps, state text, cell_rect at another
## viewport size, and the fitted/unfitted draw gate. Run: godot --headless --path . -s tests/test_battery_gauge.gd

const PLAYER_SCENE := preload("res://scenes/player.tscn")

var _failures := 0
var _checks := 0


## Counts is_low() calls: the real BatteryGauge._draw reaches it (via bar_color, not swapping) only after its
## player/fitted gate, so the counter observes the real draw path.
class ProbeBattery:
	extends FlashlightBattery
	var low_calls := 0

	func is_low() -> bool:
		low_calls += 1
		return super.is_low()


func _initialize() -> void:
	await process_frame
	test_bar_color()
	test_fill()
	test_state_text()
	test_cell_rect()
	await test_unfitted_draws_nothing()
	print("battery gauge tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func near(a: float, b: float, eps := 0.001) -> bool:
	return absf(a - b) <= eps


func make_player(charge: float) -> Player:
	var p: Player = PLAYER_SCENE.instantiate()
	p.battery.charge = charge
	return p


func test_bar_color() -> void:
	var p := make_player(0.3)
	check(not p.battery.is_low(), "0.3 charge is above the low threshold")
	check(BatteryGauge.bar_color(p) == Color(1, 0.85, 0.35), "bar: 0.3 is amber")
	p.battery.charge = 0.5
	check(BatteryGauge.bar_color(p) == Color(0.3, 1.0, 0.5), "bar: 0.5 is green")
	p.battery.charge = 1.0
	check(BatteryGauge.bar_color(p) == Color(0.3, 1.0, 0.5), "bar: 1.0 is green")
	p.battery.charge = 0.05
	check(p.battery.is_low(), "0.05 charge is low")
	check(BatteryGauge.bar_color(p) == Color(1, 0.35, 0.3), "bar: low charge, not swapping, is red")
	p.battery.swapping = true
	check(BatteryGauge.bar_color(p) == Color(1, 0.8, 0.3), "bar: mid-swap colour wins even at low charge")
	p.free()


func test_fill() -> void:
	var p := make_player(1.5)
	check(near(BatteryGauge.fill(p), 1.0), "fill: charge above 1 clamps to 1")
	p.battery.charge = -0.5
	check(near(BatteryGauge.fill(p), 0.0), "fill: negative charge clamps to 0")
	p.battery.charge = 0.9
	p.battery.swapping = true
	p.battery.swap_progress = 0.25
	check(near(BatteryGauge.fill(p), 0.25), "fill: swapping returns swap_progress, not charge")
	p.battery.charge = 0.0
	check(near(BatteryGauge.fill(p), 0.25), "fill: swap_progress is independent of charge")
	p.free()


func test_state_text() -> void:
	var p := make_player(0.5)
	p.battery.swapping = true
	p.flashlight_on = true
	check(BatteryGauge.state_text(p) == "SWP", "state: SWP while swapping, light on")
	p.flashlight_on = false
	check(BatteryGauge.state_text(p) == "SWP", "state: SWP while swapping, light off")
	p.battery.swapping = false
	check(BatteryGauge.state_text(p) == "OFF", "state: OFF once the swap ends with the light off")
	p.free()


func test_cell_rect() -> void:
	var vp := Vector2(960, 540)
	var r := BatteryGauge.cell_rect(vp)
	var w0 := WeaponBar.cell_rect(0, vp)
	check(r.size == BatteryGauge.CELL, "cell_rect: size is CELL at 960x540")
	check(near(r.end.x + WeaponBar.GAP, w0.position.x), "cell_rect: sits GAP left of weapon cell 0")
	check(near(r.position.y, w0.position.y), "cell_rect: shares weapon cell 0's row")
	check(not r.intersects(w0), "cell_rect: does not intersect weapon cell 0 at 960x540")


func test_unfitted_draws_nothing() -> void:
	var p := make_player(0.5)
	var b := ProbeBattery.new()
	b.charge = 0.5
	p.battery = b
	var g := BatteryGauge.new()
	g.player = p
	root.add_child(p)
	root.add_child(g)
	b.fitted = false
	await process_frame
	await process_frame
	check(b.low_calls == 0, "gauge: an unfitted battery does not draw")
	b.fitted = true
	await process_frame
	await process_frame
	check(b.low_calls > 0, "gauge: a fitted battery draws")
	g.player = null
	var before := b.low_calls
	await process_frame
	await process_frame
	check(b.low_calls == before, "gauge: no player does not draw")
	g.queue_free()
	p.queue_free()
	await process_frame
