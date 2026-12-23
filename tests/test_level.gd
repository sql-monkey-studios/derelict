extends SceneTree
## Headless level reachability test on the fixed debug layout (Level.fixed()). Run: godot --headless --path . -s tests/test_level.gd
## First measures the real jump: a Player on a flat floor jumps with jump held, once standing still
## (max rise) and once at full run (horizontal reach at every height), at weight 0 and weight
## Player.OVERLOAD_WEIGHT (the worst load, which a "full bag" means here).
## Then flood-fills standing cells over a grid model of the TileMap using those measurements
## (with a SAFETY_PX margin): with an empty bag every standable surface must be reachable from
## player_spawn; with a full bag every extract and the power switch must be reachable, and the
## player must be able to get back out (extract from anywhere, spawn from the ground storey).
## The model lives in level_reach.gd; test_chunks.gd runs the same rule on assembled maps (#35).

const Reach := preload("res://tests/level_reach.gd")

var _failures := 0
var _checks := 0
var _level: Level
var _model: Reach
var _reach := {}
var _spawn := Vector2i.ZERO


func _initialize() -> void:
	await process_frame
	var empty := await Reach.measure_jump(self, 0.0)
	var full := await Reach.measure_jump(self, Player.OVERLOAD_WEIGHT)
	test_jump_targets(empty, full)

	_level = Level.fixed()
	root.add_child(_level)
	_model = Reach.new(_level)
	_spawn = Reach.cell_of(_level.player_spawn)

	_model.use_profile(empty)
	_reach = _model.flood(_spawn)
	print("empty bag: reachable cells %d" % _reach.size())
	test_every_surface_reachable_empty()

	_model.use_profile(full)
	_reach = _model.flood(_spawn)
	print("full bag: reachable cells %d" % _reach.size())
	test_spawn_is_standing_cell()
	test_extracts_reachable()
	test_power_switch_reachable()
	test_extract_reachable_from_every_cell()
	test_spawn_reachable_from_ground_storey()
	print("level tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func test_jump_targets(empty: Dictionary, full: Dictionary) -> void:
	check(empty.rise >= 3 * Level.TILE + Reach.SAFETY_PX, "empty-bag jump clears 3 tiles (%.1f px)" % empty.rise)
	check(full.rise >= 2 * Level.TILE + Reach.SAFETY_PX, "full-bag jump clears 2 tiles (%.1f px)" % full.rise)
	check(full.rise < empty.rise, "a full bag jumps lower than an empty one")


func test_every_surface_reachable_empty() -> void:
	var missing := _model.unreachable_surfaces(_reach)
	for run in Reach.runs(missing):
		printerr("unreachable surface (empty bag): row %d, x %d..%d" % [run.y, run.x, run.z])
	check(missing.is_empty(), "every standable surface is reachable from spawn with an empty bag (%d cells unreachable)" % missing.size())


func test_spawn_is_standing_cell() -> void:
	check(_reach.has(_spawn) and _model.is_standing(_spawn), "spawn cell is a standing cell")


func test_extracts_reachable() -> void:
	for e in _level.extracts:
		check(_model.rect_reached(_reach, e.rect), "extract '%s' reachable with a full bag" % e.name)


func test_power_switch_reachable() -> void:
	var sw := Reach.cell_of(_level.power_switch_pos)
	check(_reach.has(sw) and _model.is_standing(sw), "power switch reachable with a full bag")


func test_extract_reachable_from_every_cell() -> void:
	var stuck := _model.stuck_cells(_reach)
	if not stuck.is_empty():
		printerr("cells with no route to an extract (first 10 of %d): %s" % [stuck.size(), stuck.slice(0, 10)])
	check(stuck.is_empty(), "an extract is reachable from every reachable cell")


func test_spawn_reachable_from_ground_storey() -> void:
	var back := _model.reverse_reach([_spawn])
	var stuck: Array[Vector2i] = []
	for c in _reach:
		# Ground storey: rows 46+, west of the shaft (x < 116).
		if c.y >= 46 and c.x < 116 and not back.has(c):
			stuck.append(c)
	if not stuck.is_empty():
		printerr("ground-storey cells with no route back to spawn (first 10 of %d): %s" % [stuck.size(), stuck.slice(0, 10)])
	check(stuck.is_empty(), "spawn is reachable from every ground-storey cell west of the shaft")


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)
