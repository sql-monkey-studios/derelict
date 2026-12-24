extends SceneTree
## The instance link and director-mode admission (#800, plan 81 C2; design.md "Networking", "Director-mode admission").
## Run: godot --headless --path . -s tests/test_director_link.gd

const NetHarness := preload("res://tests/net_harness.gd")
const WATCHDOG_SEC := 280.0

var H: NetHarness
var _dir_root := "user://test_director_link_%d" % OS.get_process_id()


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	test_units()
	H.cleanup()
	print("director link tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


func test_units() -> void:
	print("-- flags, reject codes, save gate, keep_open")
	var cfg := NetLaunch.parse(PackedStringArray(["--server", "--director-link", "24591", "--instance-id", "7",
			"--instance-pool", "derelict_a", "--instance-min-left", "90", "--director-orphan-sec", "3"]), true)
	check(cfg.error == "" and cfg.director_link == 24591 and cfg.instance_id == 7 and cfg.instance_pool == "derelict_a"
			and cfg.instance_min_left == 90.0 and cfg.orphan_sec == 3.0, "flags: the director link flags parse")
	var release := NetLaunch.parse(PackedStringArray(["--server", "--director-link", "24591",
			"--director-orphan-sec", "3"]), false)
	check(release.director_link == 24591 and release.orphan_sec == 0.0, "flags: the orphan hook is debug only")
	check(NetLaunch.parse(PackedStringArray(["--server", "--director-link", "x"]), true).error != "",
			"flags: a bad link port is an error")
	var generic := NetAuth.message_for("nothing")
	check(NetAuth.message_for("no_seat") != generic and NetAuth.message_for("full") != generic, "reject codes")

	var path := _dir_root + "/gate.json"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir_root))
	var store := ProfileStore.new()
	store.dir = _dir_root
	var open := [false]
	store.save_gate = func() -> bool: return open[0]
	var p := store.open("gate")
	p.credits = 5
	check(not p.save() and p.dirty and not FileAccess.file_exists(path), "gate: a shut gate writes nothing, marks dirty")
	p.volatile = true
	check(not p.save() and p.dirty, "gate: the gate comes before volatile")
	p.volatile = false
	check(not FileAccess.file_exists(path + ".tmp"), "gate: no tmp file")
	open[0] = true
	check(p.save() and not p.dirty and Profile.load_profile(path).credits == 5, "gate: an open gate writes, clears dirty")
	check(not p.to_dict().has("save_gate") and not p.to_dict().has("dirty"), "gate: not serialized")
	store.latch()
	check(p.read_only and store.open("other") == null and store.open("gate") == null,
			"latch: cached profiles are read only and nothing opens")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))

	var rules := Raid.new()
	var run := RaidRun.new()
	run.outcome = Raid.Outcome.KIA
	rules.runs.append(run)
	check(rules.is_finished(), "keep_open: off, a raid with every run over is finished")
	rules.keep_open = true
	check(not rules.is_finished(), "keep_open: on, the clock goes on")
	rules.free()


func _finalize() -> void:
	_remove_tree(ProjectSettings.globalize_path(_dir_root))


func _remove_tree(path: String) -> void:
	for sub in DirAccess.get_directories_at(path):
		_remove_tree(path.path_join(sub))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)
