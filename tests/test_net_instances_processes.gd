extends "res://tests/director_process_rig.gd"
## The raid director with real processes (#803, plan 81 C5.1; design.md "Director process tests").
## Run: godot --headless --path . -s tests/test_net_instances_processes.gd
##
## A real debug director (two instances at most, 90 s raids, mobs ignoring peers, an instance takes seats until under
## 30 + 5 + 2 = 37 s are left) and headless --online clients. A joins: instance 1 is launched. B joins the same instance,
## quits mid-raid, and a second process with B's login goes back to its avatar, then quits too. Once instance 1 is under
## 37 s, C joins: instance 2 is launched. Both instances end by themselves and exit 0. Peak: five Godot children (the
## director, two instances, A, C). Ends about 165 s in.

const WATCHDOG_SEC := 200.0
const RAID_SEC := 90
const MIN_LEFT := 30
const SEAT_TTL := 5
## Real seconds after instance 1 listens at which C docks: under the 37 s a seat needs are left of its raid then (30 s
## by the wall clock), with room for a status report up to 1 s old and for a raid clock that a busy machine runs up to a
## tenth slow. Later would leave instance 2 too little of the watchdog.
const C_DOCKS_AT_SEC := 60.0
## B's client quits this long after it enters the networked scene.
const B_PLAYS_SEC := 5
const LEFT_LINE := "left mid-raid; its avatar stays in the raid"


func _title() -> String:
	return "net instances process tests"


func _watchdog_sec() -> float:
	return WATCHDOG_SEC


func _run() -> bool:
	var started := Time.get_ticks_msec()
	var director := await start_director("director", ["--net-mob-ignore-peers", "--max-instances", "2",
			"--director-raid-duration", str(RAID_SEC), "--director-min-left", str(MIN_LEFT),
			"--director-seat-ttl", str(SEAT_TTL)])
	if not check(director > 0, "the director started (port %d)" % director_port):
		return false

	# A: the first request launches instance 1.
	start_client("client_a", "t_a")
	var one := instance_log(1)
	if not check(await wait_text(one, "NET: server listening", 30.0), "instance 1 is listening"):
		return false
	var listening_at := Time.get_ticks_msec()
	if not check(await wait_text(one, "NET: player dev_t_a joined", 20.0), "A joined instance 1"):
		return false
	var first_port: int = launched().get(1, {}).get("port", 0)
	check(first_port > 0 and not port_free(first_port), "instance 1 serves on its game port")

	# B: the same instance, then a drop mid-raid.
	await sleep(5.0)
	var quit_after := ["--net-quit-after", str(B_PLAYS_SEC)]
	start_client("client_b", "t_b", quit_after)
	if not check(await wait_text(one, "NET: player dev_t_b joined", 20.0), "B joined instance 1"):
		return false
	if not check(await wait_text(one, LEFT_LINE, 40.0), "instance 1 saw B leave mid-raid"):
		return false

	# B again: back to its own avatar, then gone again.
	start_client("client_b2", "t_b", quit_after)
	if not check(await wait_text(director_log, "NET: returned dev_t_b to instance 1", 15.0),
			"the director returned B to instance 1"):
		return false
	check(await wait_text(one, "reattached to its avatar", 20.0), "instance 1 reattached B to its avatar")

	# C: instance 1 is still running, but too little of its raid is left.
	await sleep(maxf(0.0, C_DOCKS_AT_SEC - (Time.get_ticks_msec() - listening_at) / 1000.0))
	check(not port_free(first_port) and count(director_log, "NET: instance 1 exited") == 0,
			"instance 1 is still running when C docks")
	start_client("client_c", "t_c")
	if not check(await wait_text(director_log, "NET: assigned dev_t_c to instance 2", 30.0),
			"C was assigned to a new instance 2"):
		return false
	check(await wait_text(instance_log(2), "NET: player dev_t_c joined", 20.0), "C joined instance 2")

	# Both instances end by themselves. Capped so the clean-up stays under the watchdog.
	var left := WATCHDOG_SEC - 20.0 - (Time.get_ticks_msec() - started) / 1000.0
	if not check(await wait_until(func() -> bool: return count(director_log, "exited code 0") >= 2, left),
			"both instances exited with code 0 (director log)"):
		return false

	for line: String in ["NET: assigned dev_t_a to instance 1", "NET: assigned dev_t_b to instance 1",
			"NET: assigned dev_t_c to instance 2"]:
		check(count(director_log, line) == 1, "director log: %s" % line)
	check(count(director_log, "NET: assigned ") == 3, "exactly three assignments")
	check(count(director_log, "NET: returned ") == 1, "exactly one return")
	check(count(director_log, " launched pid ") == 2, "exactly two instances launched")
	check(count(director_log, "exited code ") == 2 and count(director_log, "exited code 0") == 2,
			"exactly two exits, both code 0")
	check(count(director_log, "NET: refused") == 0 and count(director_log, "NET: ERROR") == 0,
			"the director refused nothing and logged no error")
	check(count(one, "NET: player dev_t_a joined") == 1 and count(one, "NET: player dev_t_b joined") == 1,
			"instance 1 admitted A and B once each")
	check(count(one, LEFT_LINE) == 2, "B left instance 1 mid-raid both times")
	check(count(one, "reattached to its avatar") == 1, "one reattach")
	for n in [1, 2]:
		check(count(instance_log(n), "NET: raid finished") == 1, "instance %d logged raid finished" % n)
	return true
