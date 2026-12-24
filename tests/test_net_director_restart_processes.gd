extends "res://tests/director_process_rig.gd"
## A director restart with real processes (#803, plan 81 C5.2; design.md "Director process tests").
## Run: godot --headless --path . -s tests/test_net_director_restart_processes.gd
##
## A's server profile is written first, with a loadout the loaner kit has none of. A joins instance 1; the director is
## killed and a second one started on the same directory and ports: the instance re-links and a second client with A's
## login is refused in_raid. That director is killed too: after 10 s (--director-orphan-sec) instance 1 ends without
## saving. A third director drops it when its 20 s adoption window closes and seats A in instance 2, where the abandoned
## raid resolves as a death: the seeded loadout is gone. Peak: four Godot children.
##
## Before all that, the rig's safety net is checked: a director given --net-quit-after quits by itself.

const WATCHDOG_SEC := 120.0
const ORPHAN_SEC := 10
## The adoption window: the orphan time plus the director's 10 s margin.
const ADOPT_SEC := ORPHAN_SEC + 10
const SEEDED: Array[StringName] = [&"rifle", &"medkit", &"alien_alloy"]
const PLAYER := "dev_t_a"


func _title() -> String:
	return "net director restart process tests"


func _watchdog_sec() -> float:
	return WATCHDOG_SEC


func _run() -> bool:
	var profile_path := child_user_dir().path_join("server_profiles/%s.json" % PLAYER)
	if not _seed_profile(profile_path):
		return false
	var spare := await start_director("director0", ["--net-quit-after", "2"])
	if not check(spare > 0, "a director with --net-quit-after started"):
		return false
	if not check(await wait_until(func() -> bool: return not running(spare), 15.0), "it quit by itself"):
		return false
	var extra := ["--net-mob-ignore-peers", "--director-orphan-sec", str(ORPHAN_SEC)]
	var first := await start_director("director1", extra)
	if not check(first > 0, "the first director started (port %d)" % director_port):
		return false
	var log1 := director_log

	start_client("client_a1", "t_a")
	var one := instance_log(1)
	if not check(await wait_text(one, "NET: player %s joined" % PLAYER, 30.0), "A joined instance 1"):
		return false
	check(count(log1, "NET: assigned %s to instance 1" % PLAYER) == 1, "the first director assigned A to instance 1")
	var game_port: int = launched().get(1, {}).get("port", 0)
	check(game_port > 0 and not port_free(game_port), "instance 1 serves on its game port")
	check(_loadout(profile_path) == _sorted(SEEDED) and _mid_raid(profile_path),
			"A is in the raid with the seeded loadout, its profile marked raid-started")

	# Restart: the same directory, port and host lock port.
	kill_child(first)
	var second := await start_director("director2", extra, false)
	if not check(second > 0, "the second director took the first one's ports"):
		return false
	var log2 := director_log
	check(await wait_text(one, "NET: director link re-linked", 15.0), "instance 1 logged the re-link")
	if not check(await wait_text(log2, "NET: instance 1 re-linked", 5.0), "the second director adopted instance 1"):
		return false
	var again := start_client("client_a2", "t_a")
	check(await wait_text(log2, "NET: refused %s in_raid" % PLAYER, 15.0), "A's login is refused in_raid")
	check(await wait_until(func() -> bool: return not running(again), 10.0), "the refused client exited")
	check(count(log2, " launched pid ") == 0 and count(log2, "NET: assigned ") == 0,
			"the second director launched and assigned nothing")

	# No director: the instance ends itself without saving.
	kill_child(second)
	if not check(await wait_text(one, "NET: director link lost for %d s; ending without saving" % ORPHAN_SEC,
			ORPHAN_SEC + 10.0), "instance 1 logged the orphan line"):
		return false
	check(await wait_text(one, "NET: exiting with code 3", 5.0), "instance 1 is exiting with code 3")
	if not check(await wait_until(func() -> bool: return port_free(game_port), 10.0),
			"instance 1 is gone: its game port binds"):
		return false
	_gone[1] = true
	check(_loadout(profile_path) == _sorted(SEEDED) and _mid_raid(profile_path),
			"the orphan end saved nothing: the seeded loadout and the raid-started mark are on disk")

	# A third director: it waits out its adoption window, then seats A in a new instance.
	if not check(await start_director("director3", extra, false) > 0, "the third director started"):
		return false
	var log3 := director_log
	var waited_from := Time.get_ticks_msec()
	if not check(await wait_text(log3, "NET: instance 1 dropped", ADOPT_SEC + 10.0),
			"the third director dropped instance 1"):
		return false
	check((Time.get_ticks_msec() - waited_from) / 1000.0 >= ADOPT_SEC - 1.0,
			"its adoption window closed after %d s, not before" % ADOPT_SEC)
	start_client("client_a3", "t_a")
	check(await wait_text(log3, "NET: assigned %s to instance 2" % PLAYER, 20.0),
			"A was assigned to instance 2: ids go on after restarts")
	if not check(await wait_text(instance_log(2), "NET: player %s joined" % PLAYER, 30.0), "A joined instance 2"):
		return false
	var loadout := _loadout(profile_path)
	check(FileAccess.file_exists(profile_path) and not SEEDED.any(func(id: StringName) -> bool: return String(id) in loadout),
			"the abandoned raid resolved as a death: no seeded item is in A's loadout %s" % str(loadout))
	check(not SEEDED.any(func(id: StringName) -> bool:
				return String(id) in _ids(profile_path, "stash") or String(id) in _ids(profile_path, "pouch")),
			"and none was moved to the stash or the pouch")
	check(_mid_raid(profile_path), "the same file carries instance 2's raid-started mark")
	var saved := find_files(_home, "%s.json" % PLAYER)
	check(saved.size() == 1 and saved[0] == profile_path, "the instances used the seeded profile file")
	return true


## A's profile as the server keeps it, written before any process starts.
func _seed_profile(path: String) -> bool:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var profile := Profile.new()
	profile.path = path
	var placed := true
	for id in SEEDED:
		placed = profile.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(id))) and placed
	var kit := NetServer.kit_inventory().items().map(func(s: ItemStack) -> StringName: return s.def.id)
	return check(placed and profile.save() and not SEEDED.any(func(id: StringName) -> bool: return id in kit)
			and _loadout(path) == _sorted(SEEDED), "A's profile is seeded with items the loaner kit has none of")


func _profile(path: String) -> Dictionary:
	var data: Variant = JSON.parse_string(read(path))
	return data if data is Dictionary else {}


func _mid_raid(path: String) -> bool:
	return bool(_profile(path).get("raid_in_progress", false))


## The item ids in one grid of the saved profile, sorted.
func _ids(path: String, grid: String) -> Array:
	var out := []
	for row: Dictionary in _profile(path).get(grid, []):
		out.append(str(row.get("id", "")))
	out.sort()
	return out


func _loadout(path: String) -> Array:
	return _ids(path, "loadout")


func _sorted(ids: Array[StringName]) -> Array:
	var out := []
	for id in ids:
		out.append(String(id))
	out.sort()
	return out
