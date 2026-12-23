extends SceneTree
## Headless tests for the overload jump penalty (#774): the jump keeps shrinking past the carry limit up to
## Player.OVERLOAD_WEIGHT, while climb and run stop getting worse at the limit.
## Run: godot --headless --path . -s tests/test_overload.gd

const Reach := preload("res://tests/level_reach.gd")

## sqrt(2 * gravity 950 * jump_height 80): the empty-handed take-off speed, px/s.
const EMPTY_JUMP := 389.872
## The worst-case take-off speed: heavy_jump_factor 0.7 of the empty one (a full load's, before #774).
const WORST_JUMP := 272.910

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_jump_cost_by_weight()
	test_climb_and_run_stop_at_the_limit()
	await test_measured_apex_shrinks_past_the_limit()
	test_protocol_version()
	print("overload tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


## Apex height lost against an empty-handed jump, in whole percent.
func apex_cost(p: Player) -> int:
	return roundi((1.0 - pow(p.jump_velocity() / EMPTY_JUMP, 2.0)) * 100.0)


func test_jump_cost_by_weight() -> void:
	var p := Player.new()
	for row: Array in [[0.0, 0], [0.5, 19], [1.0, 36], [1.25, 44], [1.5, 51], [2.0, 51]]:
		p.weight = row[0]
		check(apex_cost(p) == row[1], "weight %.2f costs %d%% of the jump apex (%d%%)" % [row[0], row[1], apex_cost(p)])
	p.weight = 1.5
	check(absf(p.jump_velocity() - WORST_JUMP) < 0.01, "at weight 1.5 the take-off speed is the worst case (%.3f)" % p.jump_velocity())
	p.free()


func test_climb_and_run_stop_at_the_limit() -> void:
	var p := Player.new()
	for w: float in [1.0, 1.25, 1.5, 2.0]:
		p.weight = w
		check(is_equal_approx(p.climb_velocity(), 36.0), "weight %.2f climbs at 36 px/s (%.2f)" % [w, p.climb_velocity()])
		check(is_equal_approx(p.max_run_speed(), 110.5), "weight %.2f runs at 110.5 px/s (%.2f)" % [w, p.max_run_speed()])
	p.free()


## The real Player on a flat floor, jump held.
func test_measured_apex_shrinks_past_the_limit() -> void:
	var rises: Array[float] = []
	for w: float in [0.0, 1.0, 1.25, 1.5, 2.0]:
		rises.append((await Reach.measure_jump(self, w)).rise)
	check(rises[0] > rises[1], "a load at the limit jumps lower than empty hands (%.1f < %.1f px)" % [rises[1], rises[0]])
	check(rises[1] > rises[2] and rises[2] > rises[3], "the apex keeps shrinking from weight 1.0 to 1.5 (%.1f > %.1f > %.1f px)"
		% [rises[1], rises[2], rises[3]])
	check(is_equal_approx(rises[3], rises[4]), "and stays flat past 1.5 (%.1f, %.1f px)" % [rises[3], rises[4]])


func test_protocol_version() -> void:
	check(NetRaid.PROTOCOL_VERSION >= 20,
		"protocol 20 or later (#774: client and server must agree on the jump; %d)" % NetRaid.PROTOCOL_VERSION)
