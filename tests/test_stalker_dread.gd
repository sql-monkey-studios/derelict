extends SceneTree
## Headless StalkerDread tests (#622): the presentation rules in the class doc. Run: godot --headless --path . -s tests/test_stalker_dread.gd
## Volume curve bounds, the pure flicker function (determinism, bounds, closer is dippier), the lair `skip` rect,
## silence while the stalker vents, and lights returning to their base colour. Exits 1 on any failed check.

const STALKER_SCENE := preload("res://scenes/stalker.tscn")
const BASE := Color(1, 0.2, 0.2)

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_dread_db_bounds()
	test_flicker_mult_out_of_range_is_one()
	test_flicker_mult_bounds_and_determinism()
	test_closer_dips_more_often()
	await test_skip_rect_lights_are_left_alone()
	await test_venting_is_silent_and_still()
	await test_light_restored_when_stalker_leaves()
	print("stalker dread tests: %d checks, %d failed" % [_checks, _failures])
	Sfx.sink = null
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func frames(n: int) -> void:
	for i in n:
		await physics_frame


## A stalker, a listener and one light beside the stalker under a fresh root; dread is set up and added to the tree.
func make_rig() -> Dictionary:
	var root_node := Node2D.new()
	root.add_child(root_node)
	var s: Stalker = STALKER_SCENE.instantiate()
	root_node.add_child(s)
	s.global_position = Vector2(500, 500)
	var listener := Node2D.new()
	root_node.add_child(listener)
	listener.global_position = s.centre_global() + Vector2(100, 0)
	var near := PointLight2D.new()
	near.color = BASE
	root_node.add_child(near)
	near.global_position = s.centre_global() + Vector2(10, 0)
	var dread := StalkerDread.new()
	dread.setup(s, listener, [near])
	root_node.add_child(dread)
	return {"root": root_node, "stalker": s, "listener": listener, "near": near, "dread": dread}


func teardown(rig: Dictionary) -> void:
	var r: Node = rig.root
	root.remove_child(r)
	r.free()
	Sfx.sink = null
	await frames(1)


func test_dread_db_bounds() -> void:
	check(StalkerDread.dread_db(StalkerDread.RANGE) == StalkerDread.SILENT_DB, "dread_db(RANGE) is silent")
	check(StalkerDread.dread_db(StalkerDread.RANGE + 500.0) == StalkerDread.SILENT_DB, "dread_db beyond RANGE is silent")
	check(is_equal_approx(StalkerDread.dread_db(0.0), StalkerDread.NEAR_DB), "dread_db(0) is NEAR_DB")
	var mid := StalkerDread.dread_db(StalkerDread.RANGE / 2.0)
	check(mid > StalkerDread.FAR_DB and mid < StalkerDread.NEAR_DB, "dread_db(RANGE / 2) is between FAR_DB and NEAR_DB (%.1f)" % mid)


func test_flicker_mult_out_of_range_is_one() -> void:
	var ok := true
	for step in 200:
		ok = ok and StalkerDread.flicker_mult(7, 0, step, StalkerDread.FLICKER_RADIUS) == 1.0
		ok = ok and StalkerDread.flicker_mult(7, 3, step, StalkerDread.FLICKER_RADIUS + 400.0) == 1.0
	check(ok, "flicker_mult is exactly 1.0 at and beyond FLICKER_RADIUS")


func test_flicker_mult_bounds_and_determinism() -> void:
	var in_bounds := true
	var same := true
	var dipped := false
	for step in 200:
		for dist in [0.0, 96.0, StalkerDread.FLICKER_RADIUS - 1.0]:
			var m := StalkerDread.flicker_mult(42, 2, step, dist)
			in_bounds = in_bounds and (m == 1.0 or (m >= 0.05 and m <= 0.4))
			dipped = dipped or m < 1.0
			same = same and m == StalkerDread.flicker_mult(42, 2, step, dist)
	check(in_bounds, "flicker_mult is 1.0 or within [0.05, 0.4] inside the radius")
	check(dipped, "flicker_mult does dip inside the radius")
	check(same, "flicker_mult is identical for identical (seed, light, step, dist)")


func test_closer_dips_more_often() -> void:
	var near_dips := 0
	var edge_dips := 0
	for step in 400:
		if StalkerDread.flicker_mult(9, 1, step, 0.0) < 1.0:
			near_dips += 1
		if StalkerDread.flicker_mult(9, 1, step, StalkerDread.FLICKER_RADIUS - 1.0) < 1.0:
			edge_dips += 1
	check(near_dips > edge_dips, "beside the stalker dips more often than at the edge (%d > %d of 400)" % [near_dips, edge_dips])


func test_skip_rect_lights_are_left_alone() -> void:
	var rig := make_rig()
	var s: Stalker = rig.stalker
	var inside := PointLight2D.new()
	inside.color = BASE
	var outside := PointLight2D.new()
	outside.color = BASE
	var skip := Rect2(s.centre_global() + Vector2(-50, -50), Vector2(100, 100))
	rig.root.add_child(inside)
	rig.root.add_child(outside)
	inside.global_position = s.centre_global() + Vector2(5, 0)
	outside.global_position = s.centre_global() + Vector2(0, 150)
	check(skip.has_point(inside.global_position) and not skip.has_point(outside.global_position), "the test lights sit inside and outside the skip rect")
	var dread := StalkerDread.new()
	dread.setup(s, rig.listener, [inside, outside], skip)
	rig.root.add_child(dread)
	await frames(2)
	var inside_changed := false
	var outside_changed := false
	for i in 120:
		dread.tick(1.0 / StalkerDread.FLICKER_RATE)
		inside_changed = inside_changed or inside.color != BASE
		outside_changed = outside_changed or outside.color != BASE
	check(not inside_changed, "a light inside the skip rect keeps its colour")
	check(outside_changed, "a light outside the skip rect flickers")
	await teardown(rig)


func test_venting_is_silent_and_still() -> void:
	var rig := make_rig()
	var s: Stalker = rig.stalker
	var dread: StalkerDread = rig.dread
	var near: PointLight2D = rig.near
	await frames(2)
	dread.tick(1.0 / StalkerDread.FLICKER_RATE)
	check(dread.current_db > StalkerDread.SILENT_DB, "while not venting and close the cue is audible (%.1f dB)" % dread.current_db)
	s.mode = Stalker.Mode.VENT # no physics frame passes after this, so it stays venting
	check(s.is_venting(), "the stalker is venting")
	var colour_ok := true
	for i in 120:
		dread.tick(1.0 / StalkerDread.FLICKER_RATE)
		colour_ok = colour_ok and near.color == BASE
	check(dread.current_db == StalkerDread.SILENT_DB, "while venting the cue is silent")
	check(colour_ok, "while venting every light stays at its base colour")
	await teardown(rig)


func test_light_restored_when_stalker_leaves() -> void:
	var rig := make_rig()
	var s: Stalker = rig.stalker
	var dread: StalkerDread = rig.dread
	var near: PointLight2D = rig.near
	await frames(2)
	var dipped := false
	for i in 120:
		dread.tick(1.0 / StalkerDread.FLICKER_RATE)
		dipped = dipped or near.color != BASE
	check(dipped, "a light beside the stalker dips")
	s.global_position += Vector2(StalkerDread.FLICKER_RADIUS + 100.0, 0)
	dread.tick(1.0 / StalkerDread.FLICKER_RATE) # a new step, with the stalker now out of range
	check(near.color == BASE, "the light returns to its base colour once the stalker is out of FLICKER_RADIUS")
	await teardown(rig)
