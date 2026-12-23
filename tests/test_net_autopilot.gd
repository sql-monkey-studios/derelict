extends SceneTree
## Headless NetAutopilot helper tests (#615). Run: godot --headless --path . -s tests/test_net_autopilot.gd
## Covers load_route's reject cases, the good fixture, and setup()'s phase choice. No sockets, no net harness:
## setup() gets a bare NetRaid (never added to the tree, so _ready does not run; its client stays null).

const GOOD_ROUTE := "res://tests/data/net_route_4242.json"

var _failures := 0
var _checks := 0
var _tmp: Array[String] = []


func _initialize() -> void:
	test_load_route_rejects()
	test_load_route_good_fixture()
	test_setup_phase()
	for p in _tmp:
		DirAccess.remove_absolute(p)
	print("net autopilot tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func write_tmp(name: String, text: String) -> String:
	var path := "user://autopilot_test_%d_%s" % [OS.get_process_id(), name]
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()
	_tmp.append(path)
	return path


func test_load_route_rejects() -> void:
	check(NetAutopilot.load_route("").is_empty(), "empty path -> {}")
	check(NetAutopilot.load_route("user://autopilot_test_missing_file.json").is_empty(), "missing file -> {}")
	check(NetAutopilot.load_route(write_tmp("garbage.json", "this is not json {")).is_empty(), "non-JSON file -> {}")
	check(NetAutopilot.load_route(write_tmp("array.json", "[1, 2, 3]")).is_empty(), "JSON array -> {}")
	check(NetAutopilot.load_route(write_tmp("nowp.json", '{"seed": 1, "zone": "z"}')).is_empty(), "no waypoints key -> {}")
	check(NetAutopilot.load_route(write_tmp("wpstr.json", '{"waypoints": "nope"}')).is_empty(), "non-array waypoints -> {}")
	check(NetAutopilot.load_route(write_tmp("wpdict.json", '{"waypoints": {"x": 1}}')).is_empty(), "dictionary waypoints -> {}")


func test_load_route_good_fixture() -> void:
	var r := NetAutopilot.load_route(GOOD_ROUTE)
	check(not r.is_empty(), "good fixture loads non-empty")
	check(r.has("seed"), "fixture has seed")
	check(r.has("zone"), "fixture has zone")
	check(r.get("waypoints") is Array and not (r.get("waypoints") as Array).is_empty(), "fixture waypoints is a non-empty Array")
	var ok := write_tmp("ok.json", '{"waypoints": []}')
	check(NetAutopilot.load_route(ok).has("waypoints"), "empty waypoints array is still a valid route file")


func test_setup_phase() -> void:
	var raid := NetRaid.new()
	var route := {"waypoints": [{"x": 1, "y": 2}, {"x": 3, "y": 2}]}

	var ap := NetAutopilot.new()
	ap.setup(raid, true, route)
	check(ap.phase == "hunt", "hunt on -> phase hunt")
	check(ap.hunt, "hunt flag stored")

	ap = NetAutopilot.new()
	ap.wp = 5
	ap.setup(raid, false, route)
	check(ap.phase == "route", "hunt off + waypoints -> phase route")
	check(ap.wp == 0, "route phase starts at waypoint 0")
	check(ap.waypoints.size() == 2, "waypoints copied from route")

	ap = NetAutopilot.new()
	ap.setup(raid, false, {"waypoints": []})
	check(ap.phase == "done", "hunt off + empty route -> phase done")

	ap = NetAutopilot.new()
	ap.setup(raid, false, {})
	check(ap.phase == "done", "hunt off + no route -> phase done")

	raid.free()
