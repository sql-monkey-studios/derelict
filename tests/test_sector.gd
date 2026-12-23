extends SceneTree
## Direct Sector tests (#634): the dock list (ids, kinds, bounds), dock_by_id, the nearest_dock radius edge, and the
## pirate anchors staying clear of every dock. Run: godot --headless --path . -s tests/test_sector.gd

const ANCHOR_CLEARANCE := 900.0

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_docks_are_hub_plus_two_derelicts()
	test_dock_ids_are_unique()
	test_docks_are_inside_the_sector()
	test_dock_by_id()
	test_nearest_dock_at_each_dock()
	test_nearest_dock_radius_edge()
	test_nearest_dock_far_away()
	test_pirate_anchors_clear_of_docks()
	print("test_sector: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_docks_are_hub_plus_two_derelicts() -> void:
	var ds := Sector.docks()
	check(ds.size() == 3, "three docks (got %d)" % ds.size())
	var hubs := 0
	var derelicts := 0
	for d in ds:
		if d.kind == Sector.HUB:
			hubs += 1
		elif d.kind == Sector.DERELICT:
			derelicts += 1
	check(hubs == 1, "exactly one HUB dock (got %d)" % hubs)
	check(derelicts == 2, "exactly two DERELICT docks (got %d)" % derelicts)
	check(ds[0].kind == Sector.HUB and ds[0].id == &"hub", "the hub comes first and is id hub")


func test_dock_ids_are_unique() -> void:
	var seen := {}
	for d in Sector.docks():
		seen[d.id] = true
	check(seen.size() == Sector.docks().size(), "dock ids are unique (%d distinct)" % seen.size())


func test_docks_are_inside_the_sector() -> void:
	var bounds := Rect2(Vector2.ZERO, Sector.SIZE)
	for d in Sector.docks():
		check(bounds.has_point(d.position), "dock %s at %s is inside the sector" % [d.id, d.position])


func test_dock_by_id() -> void:
	for d in Sector.docks():
		var got := Sector.dock_by_id(d.id)
		check(got != null and got.id == d.id and got.position == d.position, "dock_by_id(%s) returns that dock" % d.id)
	check(Sector.dock_by_id(&"derelict_a").kind == Sector.DERELICT, "dock_by_id(derelict_a) is a derelict")
	check(Sector.dock_by_id(&"nope") == null, "dock_by_id of an unknown id is null")
	check(Sector.dock_by_id(&"") == null, "dock_by_id of an empty id is null")


func test_nearest_dock_at_each_dock() -> void:
	for d in Sector.docks():
		var got := Sector.nearest_dock(d.position)
		check(got != null and got.id == d.id, "nearest_dock on top of %s is that dock" % d.id)


func test_nearest_dock_radius_edge() -> void:
	for d in Sector.docks():
		var exact := Sector.nearest_dock(d.position + Vector2(Sector.DOCK_RADIUS, 0))
		check(exact != null and exact.id == d.id, "exactly DOCK_RADIUS from %s still finds it" % d.id)
		var inside := Sector.nearest_dock(d.position + Vector2(0, Sector.DOCK_RADIUS - 0.5))
		check(inside != null and inside.id == d.id, "just inside DOCK_RADIUS of %s finds it" % d.id)
		var outside := Sector.nearest_dock(d.position + Vector2(Sector.DOCK_RADIUS + 0.5, 0))
		check(outside == null, "just beyond DOCK_RADIUS of %s finds nothing" % d.id)
		var outside_up := Sector.nearest_dock(d.position - Vector2(0, Sector.DOCK_RADIUS + 0.5))
		check(outside_up == null, "just beyond DOCK_RADIUS above %s finds nothing" % d.id)


func test_nearest_dock_far_away() -> void:
	check(Sector.nearest_dock(Vector2.ZERO) == null, "the sector corner is near no dock")
	check(Sector.nearest_dock(Sector.SIZE) == null, "the far sector corner is near no dock")
	check(Sector.nearest_dock(Sector.SIZE / 2.0) == null, "the sector centre is near no dock")
	check(Sector.nearest_dock(Vector2(-5000, -5000)) == null, "far outside the sector is near no dock")


func test_pirate_anchors_clear_of_docks() -> void:
	var anchors := Sector.pirate_anchors()
	var bounds := Rect2(Vector2.ZERO, Sector.SIZE)
	check(anchors.size() == 3, "three pirate anchors (got %d)" % anchors.size())
	var closest := INF
	for a in anchors:
		check(bounds.has_point(a), "anchor %s is inside the sector" % a)
		for d in Sector.docks():
			var dist := a.distance_to(d.position)
			closest = minf(closest, dist)
			check(dist >= ANCHOR_CLEARANCE, "anchor %s is %.0f px from %s (>= %.0f)" % [a, dist, d.id, ANCHOR_CLEARANCE])
	check(closest < INF and closest >= ANCHOR_CLEARANCE, "closest anchor-to-dock gap is %.0f px" % closest)
