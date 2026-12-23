extends SceneTree
## Headless tests for the space map's looping synth pad (#330): the generated WAV (format, loop length, clean seam),
## and the recorded Sfx loop calls (one start on entering the space map, a stop on leaving, no stacking, none in a raid).
## Run: godot --headless --path . -s tests/test_space_pad.gd

const SPACE := preload("res://scenes/space_map.tscn")
const WAV := "res://assets/sfx/space_pad.wav"
const SEAM_EPS := 0.05 # full scale 1.0; the pad peaks at 0.6 and its steepest step is well under this

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	SpaceCombat.test_spawn_count = 0 # no pirates (#161)
	test_wav()
	await test_space_map_calls()
	test_not_in_raid_code()
	print("test_space_pad: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_wav() -> void:
	var f := FileAccess.open(WAV, FileAccess.READ)
	check(f != null, "space_pad.wav exists")
	if f == null:
		return
	var b := f.get_buffer(f.get_length())
	check(b.slice(0, 4).get_string_from_ascii() == "RIFF" and b.slice(8, 12).get_string_from_ascii() == "WAVE", "it is a RIFF/WAVE file")
	check(b.decode_u16(20) == 1, "PCM")
	check(b.decode_u16(22) == 1, "mono")
	check(b.decode_u32(24) == 44100, "44.1 kHz")
	check(b.decode_u16(34) == 16, "16-bit")
	var n := b.decode_u32(40) / 2
	check(n == 44100 * 8, "the loop is 8 s (%d samples)" % n)
	var first := b.decode_s16(44) / 32768.0
	var last := b.decode_s16(44 + (n - 1) * 2) / 32768.0
	check(absf(last - first) < SEAM_EPS, "the loop seam is continuous (first %.4f, last %.4f)" % [first, last])
	var peak := 0.0
	var max_step := 0.0
	for i in range(1, n):
		var a := b.decode_s16(44 + i * 2) / 32768.0
		peak = maxf(peak, absf(a))
		max_step = maxf(max_step, absf(a - b.decode_s16(44 + (i - 1) * 2) / 32768.0))
	check(absf(last - first) <= max_step * 1.01 + 0.001, "the seam step is no bigger than any step inside the loop")
	check(peak > 0.2 and peak < 0.7, "the pad is audible but soft (peak %.2f)" % peak)
	check(Sfx.stream(&"space_pad") is AudioStreamWAV, "it imports and loads through Sfx")


func make_space() -> SpaceMap:
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	Profile.current = Profile.new()
	Profile.current.tutorial_done = true
	Profile.current.undock_hint_seen = true
	var m: SpaceMap = SPACE.instantiate()
	m.scene_changer = func(_path: String) -> void: pass
	root.add_child(m)
	return m


func calls(action: String) -> int:
	var n := 0
	for e in Sfx.sink:
		if e.name == &"space_pad" and e.get("action", "") == action:
			n += 1
	return n


func test_space_map_calls() -> void:
	Profile.save_path = "user://test_space_pad_tmp.json"
	Sfx.sink = []
	var m := make_space()
	await process_frame
	check(calls("loop_start") == 1 and calls("loop_stop") == 0, "entering the space map records exactly one pad start")
	var e: Dictionary = Sfx.sink[0]
	check(e.name == &"space_pad" and e.bus == Ambience.BUS and is_equal_approx(e.volume_db, -14.0), "it plays on the Ambience bus at -14 dB")
	check(Sfx.loop_active(&"space_pad"), "the pad is looping")
	Sfx.loop_start(&"space_pad", -14.0, Ambience.BUS)
	check(Sfx.loop_active(&"space_pad"), "starting it again keeps a single loop (no stacking)")
	m.queue_free()
	await process_frame
	check(calls("loop_stop") == 1 and not Sfx.loop_active(&"space_pad"), "leaving the space map records a stop")
	var m2 := make_space()
	await process_frame
	check(Sfx.loop_active(&"space_pad") and calls("loop_start") == 3, "re-entering starts it again (one voice)")
	m2.queue_free()
	await process_frame
	check(not Sfx.loop_active(&"space_pad"), "and leaving stops it again")
	Sfx.sink = null


## Raids, the stash screen and the overlays never ask for the pad: only SpaceMap's scene code names it.
func test_not_in_raid_code() -> void:
	var users: Array[String] = []
	for dir in ["res://scripts", "res://scenes"]:
		_scan(dir, users)
	users.sort()
	check(users == ["res://scripts/overworld/space_map.gd", "res://scripts/sfx.gd"], "only SpaceMap (and the Sfx sound table) names the pad: %s" % str(users))


func _scan(dir: String, users: Array[String]) -> void:
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".gd") or f.ends_with(".tscn"):
			if FileAccess.get_file_as_string(dir + "/" + f).contains("space_pad"):
				users.append(dir + "/" + f)
	for d in DirAccess.get_directories_at(dir):
		_scan(dir + "/" + d, users)
