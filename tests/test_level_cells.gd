extends SceneTree
## Headless Level.is_platform_at / column_center_x / is_ladder_at tests (#573). Run:
## godot --headless --path . -s tests/test_level_cells.gd
## Sample points are tiles of the fixed debug map (platform at 10..18,19; ladder column 40, top row 22, body 23..43),
## each asserted to be the expected atlas tile first so the fixture cannot drift silently. A second Level sits at a
## non-zero global_position, and a seeded assembled Level is swept cell by cell. Exits 1 on any failed check.

const T := Level.TILE

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_fixed_map()
	test_offset_level()
	test_out_of_map()
	test_assembled_sweep()
	print("level cells tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_fixed(pos := Vector2.ZERO) -> Level:
	var level := Level.fixed()
	level.position = pos
	root.add_child(level)
	return level


## Global centre of tile cell c.
func centre(level: Level, c: Vector2i) -> Vector2:
	return level.to_global(level.map_to_local(c))


func test_fixed_map() -> void:
	var level := make_fixed()
	var plat := Vector2i(12, 19)
	var top := Vector2i(40, 22)
	var body := Vector2i(40, 30)
	var wall := Vector2i(0, 0)
	var air := Vector2i(30, 10)
	check(level.get_cell_atlas_coords(plat) == Level.T_PLATFORM, "fixture: platform tile is T_PLATFORM")
	check(level.get_cell_atlas_coords(top) == Level.T_LADDER_TOP, "fixture: ladder top tile is T_LADDER_TOP")
	check(level.get_cell_atlas_coords(body) == Level.T_LADDER, "fixture: ladder body tile is T_LADDER")
	check(level.get_cell_atlas_coords(wall) == Level.T_SOLID, "fixture: wall tile is T_SOLID")
	check(level.get_cell_source_id(air) == -1, "fixture: air tile is empty")

	check(level.is_platform_at(centre(level, plat)), "is_platform_at true on a one-way platform tile")
	check(level.is_platform_at(centre(level, top)), "is_platform_at true on a ladder-top tile")
	check(not level.is_platform_at(centre(level, wall)), "is_platform_at false on a solid wall tile")
	check(not level.is_platform_at(centre(level, air)), "is_platform_at false on an empty air tile")
	check(not level.is_platform_at(centre(level, body)), "is_platform_at false on a plain ladder body tile")

	check(level.is_ladder_at(centre(level, body)), "is_ladder_at true on a ladder body tile")
	check(level.is_ladder_at(centre(level, top)), "is_ladder_at true on a ladder top tile")
	check(not level.is_ladder_at(centre(level, plat)), "is_ladder_at false on a platform tile")
	check(not level.is_ladder_at(centre(level, wall)), "is_ladder_at false on a solid wall tile")
	check(not level.is_ladder_at(centre(level, air)), "is_ladder_at false on an empty air tile")

	# column_center_x: constant across one column, the tile centre, one tile width per column.
	var col := 40
	var left := float(col * T)
	var cx := left + T / 2.0
	var y := float(30 * T + 4)
	check(is_equal_approx(level.column_center_x(Vector2(left, y)), cx), "column_center_x at the left edge is the tile centre")
	check(is_equal_approx(level.column_center_x(Vector2(left + T / 2.0, y)), cx), "column_center_x at the middle is the tile centre")
	check(is_equal_approx(level.column_center_x(Vector2(left + T - 1, y)), cx), "column_center_x at the right edge minus 1 is the tile centre")
	check(is_equal_approx(level.column_center_x(centre(level, Vector2i(col, 30))), cx), "column_center_x at the tile centre is itself")
	check(is_equal_approx(level.column_center_x(Vector2(left + T, y)) - cx, T), "column_center_x one column right shifts by one tile width")
	check(is_equal_approx(level.column_center_x(Vector2(left - 1, y)) - cx, -T), "column_center_x one column left shifts by minus one tile width")
	level.queue_free()


func test_offset_level() -> void:
	var off := Vector2(100, 50)
	var level := make_fixed(off)
	var plat := Vector2i(12, 19)
	var body := Vector2i(40, 30)
	var wall := Vector2i(0, 0)
	var p := off + Vector2(plat) * T + Vector2(T / 2.0, T / 2.0)
	var b := off + Vector2(body) * T + Vector2(T / 2.0, T / 2.0)
	check(level.is_platform_at(p), "offset level: is_platform_at true on its platform at the shifted position")
	check(not level.is_platform_at(Vector2(plat) * T + Vector2(T / 2.0, T / 2.0)), "offset level: the unshifted position is not the platform")
	check(level.is_ladder_at(b), "offset level: is_ladder_at true on its ladder at the shifted position")
	check(not level.is_platform_at(off + Vector2(wall) * T + Vector2(8, 8)), "offset level: wall tile is not a platform")
	var cx := off.x + body.x * T + T / 2.0
	check(is_equal_approx(level.column_center_x(b), cx), "offset level: column_center_x is a global x including the offset")
	check(is_equal_approx(level.column_center_x(Vector2(off.x + body.x * T, b.y)), cx), "offset level: left edge maps to the same centre")
	check(is_equal_approx(level.column_center_x(Vector2(off.x + body.x * T + T - 1, b.y)), cx), "offset level: right edge minus 1 maps to the same centre")
	check(is_equal_approx(level.column_center_x(b + Vector2(T, 0)) - cx, T), "offset level: next column shifts by one tile width")
	level.queue_free()


func test_assembled_sweep() -> void:
	var level := Level.new()
	level.layout_seed = 12345
	level.position = Vector2(48, 32)
	root.add_child(level)
	var plats := 0
	var ladders := 0
	var mismatches := 0
	for y in Level.H:
		for x in Level.W:
			var c := Vector2i(x, y)
			var coords := level.get_cell_atlas_coords(c)
			var want_plat := coords == Level.T_PLATFORM or coords == Level.T_LADDER_TOP
			var want_ladder := coords == Level.T_LADDER or coords == Level.T_LADDER_TOP
			var pt := centre(level, c)
			if want_plat:
				plats += 1
			if want_ladder:
				ladders += 1
			if level.is_platform_at(pt) != want_plat or level.is_ladder_at(pt) != want_ladder:
				mismatches += 1
			if not is_equal_approx(level.column_center_x(pt + Vector2(T / 2.0 - 1, 0)), pt.x):
				mismatches += 1
	check(plats > 0 and ladders > 0, "assembled map has platforms (%d) and ladders (%d) to sweep" % [plats, ladders])
	check(mismatches == 0, "assembled map: is_platform_at / is_ladder_at / column_center_x agree with the tiles in every cell (%d mismatches)" % mismatches)
	level.queue_free()


func test_out_of_map() -> void:
	var level := make_fixed()
	var far_x := float((Level.W + 50) * T)
	var far_y := float((Level.H + 50) * T)
	var pts := {
		"negative x": Vector2(-1, 10 * T),
		"negative y": Vector2(12 * T + 8, -1),
		"both negative": Vector2(-40, -40),
		"far right": Vector2(far_x, 19 * T),
		"far below": Vector2(12 * T + 8, far_y),
		"far right and below": Vector2(far_x, far_y),
	}
	for name_ in pts:
		var pt: Vector2 = pts[name_]
		var cell := level.local_to_map(level.to_local(pt))
		check(level.get_cell_atlas_coords(cell) == Vector2i(-1, -1), "fixture: %s cell is empty (-1,-1)" % name_)
		check(not level.is_platform_at(pt), "is_platform_at false %s" % name_)
		check(not level.is_ladder_at(pt), "is_ladder_at false %s" % name_)
	# column_center_x floors: x in [-T, 0) is column -1 (centre -T/2), not column 0.
	check(is_equal_approx(level.column_center_x(Vector2(-1, 0)), -T / 2.0), "column_center_x(-1) is the centre of column -1")
	check(is_equal_approx(level.column_center_x(Vector2(0, 0)), T / 2.0), "column_center_x(0) is the centre of column 0")
	check(is_equal_approx(level.column_center_x(Vector2(-T, 0)), -T / 2.0), "column_center_x(-T) is the centre of column -1")
	check(is_equal_approx(level.column_center_x(Vector2(-T - 1, 0)), -1.5 * T), "column_center_x(-T-1) is the centre of column -2")
	check(is_equal_approx(level.column_center_x(Vector2(-3 * T + 5, -2 * T)), -2.5 * T), "column_center_x negative x and y")
	check(is_equal_approx(level.column_center_x(Vector2(far_x + 3, far_y)), far_x + T / 2.0), "column_center_x far right and below is still the tile centre")
	level.queue_free()
