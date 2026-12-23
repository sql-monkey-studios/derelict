extends SceneTree
## ProfileStore (#155, #623): path_for, open (cache, persist true/false, invalid id) and close, checked directly.
## Run: godot --headless --path . -s tests/test_profile_store.gd
## Uses its own throwaway dir user://test_profile_store_<pid>/ (never ProfileStore.DIR), removed at the end.

var _checks := 0
var _failures := 0
var _dir := "user://test_profile_store_%d" % OS.get_process_id()


func _initialize() -> void:
	_wipe()
	var store := ProfileStore.new()
	store.dir = _dir
	test_path(store)
	test_invalid_ids(store)
	test_open_cache(store)
	test_close_reopen(store)
	test_missing_and_corrupt(store)
	test_bak_not_clobbered(store)
	test_volatile(store)
	test_bak_survives_save(store)
	test_tmp_rescue(store)
	_wipe()
	print("profile store tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func _wipe() -> void:
	var abs_dir := ProjectSettings.globalize_path(_dir)
	if DirAccess.dir_exists_absolute(abs_dir):
		for f in DirAccess.get_files_at(abs_dir):
			DirAccess.remove_absolute(abs_dir.path_join(f))
		DirAccess.remove_absolute(abs_dir)


func test_path(store: ProfileStore) -> void:
	check(store.path_for("dev_a") == _dir + "/dev_a.json", "path_for gives <dir>/<id>.json")
	check(ProfileStore.new().path_for("dev_a") == ProfileStore.DIR + "/dev_a.json", "path_for uses DIR by default")


func test_invalid_ids(store: ProfileStore) -> void:
	check(not ProfileStore.valid_id("a\n"), "valid_id rejects a trailing newline (the \\z anchor)")
	check(ProfileStore.valid_id("a"), "valid_id accepts the same id without the newline")
	for bad in ["", "x".repeat(33), "../x", "a/b", "a\n"]:
		check(store.open(bad) == null, "open(%s) is null" % JSON.stringify(bad))
		check(store.open(bad, false) == null, "open(%s, false) is null" % JSON.stringify(bad))
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(_dir)), "invalid ids create no directory or file")
	check(store._loaded.is_empty(), "invalid ids leave no cache entry")
	check(store.open("x".repeat(32)) != null, "a 32-char id is valid")
	store.close("x".repeat(32))
	_wipe()


func test_open_cache(store: ProfileStore) -> void:
	var p := store.open("dev_a")
	check(p != null and p is Profile, "open returns a Profile")
	check(DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(_dir)), "open creates the directory")
	check(not p.volatile and p.path == store.path_for("dev_a"), "a persisted profile is not volatile and saves to its own path")
	check(store.open("dev_a") == p, "a second open returns the same instance")
	check(store.open("dev_b") != p, "a different id gets a different profile")
	store.close("dev_a")
	store.close("dev_b")


func test_close_reopen(store: ProfileStore) -> void:
	var p := store.open("dev_c")
	p.credits = 1234
	p.xp = 77
	p.finish_tutorial()
	check(p.save(), "save succeeds")
	check(FileAccess.file_exists(store.path_for("dev_c")), "save wrote <dir>/dev_c.json")
	store.close("dev_c")
	check(FileAccess.file_exists(store.path_for("dev_c")), "the file stays after close")
	var q := store.open("dev_c")
	check(q != p, "open after close is a new instance")
	check(q.credits == 1234 and q.xp == 77, "the reopened profile carries the saved values")
	check(q.tutorial_done, "the reopened profile carries the saved tutorial_done")
	store.close("dev_c")
	store.close("never_opened") # closing an unknown id is harmless
	check(true, "close of an unknown id does not crash")


func test_missing_and_corrupt(store: ProfileStore) -> void:
	var m := store.open("dev_missing")
	check(m != null and m.credits == Profile.STARTING_CREDITS and not m.tutorial_done, "a missing file gives a fresh profile")
	check(m.path == store.path_for("dev_missing"), "a fresh profile from a missing file carries its own path")
	store.close("dev_missing")
	for case in [["dev_junk", "{not json"], ["dev_empty", ""], ["dev_array", "[1,2]"]]:
		var f := FileAccess.open(store.path_for(case[0]), FileAccess.WRITE)
		f.store_string(case[1])
		f.close()
		var c := store.open(case[0])
		check(c != null and c.credits == Profile.STARTING_CREDITS and not c.tutorial_done,
			"a corrupt file (%s) gives a fresh profile" % case[0])
		if c == null:
			continue
		check(c.path == store.path_for(case[0]), "the fresh profile from a corrupt file (%s) carries its own path" % case[0])
		var bak := store.path_for(case[0]) + ".bak"
		if case[1].is_empty():
			check(not FileAccess.file_exists(bak), "an empty file (%s) creates no .bak" % case[0])
		else:
			check(FileAccess.file_exists(bak) and FileAccess.get_file_as_bytes(bak) == case[1].to_utf8_buffer(),
				"a corrupt file (%s) is kept as .bak with its original bytes" % case[0])
		check(store.open(case[0]) == c, "the fresh profile for %s is cached" % case[0])
		store.close(case[0])


## An empty save never replaces an existing .bak (#654); a non-empty corrupt one still refreshes it.
func test_bak_not_clobbered(store: ProfileStore) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir))
	var cases := [["dev_bak_empty", "", "kept newer-build save", "kept newer-build save"],
		["dev_bak_junk", "{not json", "old bak bytes", "{not json"]]
	for case in cases:
		var src: String = store.path_for(case[0])
		var bak := src + ".bak"
		var f := FileAccess.open(bak, FileAccess.WRITE)
		check(f != null, "can seed %s" % bak)
		if f == null:
			continue
		f.store_string(case[2])
		f.close()
		var g := FileAccess.open(src, FileAccess.WRITE)
		check(g != null, "can write %s" % src)
		if g == null:
			continue
		g.store_string(case[1])
		g.close()
		var c := store.open(case[0])
		check(c != null, "%s opens" % case[0])
		if c == null:
			continue
		check(FileAccess.get_file_as_bytes(bak) == String(case[3]).to_utf8_buffer(),
			"%s: .bak holds the expected bytes after open" % case[0])
		store.close(case[0])


func test_volatile(store: ProfileStore) -> void:
	var v := store.open("dev_vol", false)
	check(v != null and v.volatile, "open(id, false) returns a volatile profile")
	check(not v.tutorial_done, "a volatile profile has the tutorial pending")
	check(not FileAccess.file_exists(store.path_for("dev_vol")), "no file is written on open")
	v.credits = 999
	check(v.save(), "saving a volatile profile reports success")
	check(not FileAccess.file_exists(store.path_for("dev_vol")), "saving a volatile profile writes no file")
	check(store.open("dev_vol", false) == v and store.open("dev_vol") == v, "it is cached until close")
	store.close("dev_vol")
	var w := store.open("dev_vol", false)
	check(w != v and w.credits == Profile.STARTING_CREDITS, "after close a new volatile profile is made")
	store.close("dev_vol")


## A later save() must write the real file and leave the kept .bak untouched (#650), then round-trip through close/open.
func test_bak_survives_save(store: ProfileStore) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir)) # standalone-safe: do not rely on an earlier test creating it
	var cases := [
		["dev_bak_junk", "{not json"],
		["dev_bak_newer", JSON.stringify({"version": 999, "credits": 5})],
	]
	for case in cases:
		var id: String = case[0]
		var original: String = case[1]
		var f := FileAccess.open(store.path_for(id), FileAccess.WRITE)
		check(f != null, "%s: test can write the source file" % id)
		if f == null:
			continue
		f.store_string(original)
		f.close()
		var bak := store.path_for(id) + ".bak"
		var p := store.open(id)
		check(p != null, "%s: open returns a profile" % id)
		if p == null:
			continue
		check(p.credits == Profile.STARTING_CREDITS, "%s: open gives a fresh profile" % id)
		check(FileAccess.get_file_as_bytes(bak) == original.to_utf8_buffer(), "%s: .bak holds the original bytes after open" % id)
		p.credits = 4321
		check(p.save(), "%s: save succeeds" % id)
		var parsed = JSON.parse_string(FileAccess.get_file_as_string(store.path_for(id)))
		check(typeof(parsed) == TYPE_DICTIONARY and int(parsed.get("credits", -1)) == 4321,
			"%s: the real file now parses and holds the new value" % id)
		check(FileAccess.get_file_as_bytes(bak) == original.to_utf8_buffer(), "%s: .bak still holds the original bytes after save" % id)
		store.close(id)
		var q := store.open(id)
		check(q != null and q.credits == 4321, "%s: close then open reads the saved value back" % id)
		check(FileAccess.get_file_as_bytes(bak) == original.to_utf8_buffer(), "%s: .bak unchanged after the reopen" % id)
		store.close(id)


func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()


func _profile_json(credits: int) -> String:
	var p := Profile.new()
	p.credits = credits
	return JSON.stringify(p.to_dict())


## Profile.load_profile's .tmp rescue (#655): a missing main file with a leftover .tmp.
func test_tmp_rescue(store: ProfileStore) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir))
	# 1. valid .tmp, no main: loaded and promoted.
	var main := store.path_for("dev_rescue")
	_write(main + ".tmp", _profile_json(4242))
	var p := Profile.load_profile(main)
	check(p.credits == 4242, "rescue: a valid .tmp with no main file loads its data")
	check(FileAccess.file_exists(main), "rescue: the .tmp is promoted to the main file")
	check(not FileAccess.file_exists(main + ".tmp"), "rescue: the .tmp is gone after promotion")
	check(not FileAccess.file_exists(main + ".bak"), "rescue: a clean promotion writes no .bak")
	check(Profile.load_profile(main).credits == 4242, "rescue: a second load reads the promoted file")

	# 2. invalid JSON in .tmp: fresh profile, main not created.
	var bad := store.path_for("dev_rescue_junk")
	_write(bad + ".tmp", "{not json")
	var f1 := Profile.load_profile(bad)
	check(f1.credits == Profile.STARTING_CREDITS and not f1.tutorial_done, "rescue: junk .tmp gives a fresh profile")
	check(not FileAccess.file_exists(bad), "rescue: junk .tmp is not promoted")
	check(FileAccess.file_exists(bad + ".tmp"), "rescue: junk .tmp is left in place")

	# 3. valid JSON but not a valid profile (bad version, and a non-dict).
	for case in [["dev_rescue_ver", JSON.stringify({"version": 999, "credits": 5})], ["dev_rescue_arr", "[1,2]"]]:
		var id: String = case[0]
		var pth := store.path_for(id)
		_write(pth + ".tmp", case[1])
		var f2 := Profile.load_profile(pth)
		check(f2.credits == Profile.STARTING_CREDITS, "rescue: %s .tmp gives a fresh profile" % id)
		check(not FileAccess.file_exists(pth), "rescue: %s .tmp is not promoted" % id)
		check(FileAccess.file_exists(pth + ".tmp"), "rescue: %s .tmp is left in place" % id)

	# 4. leftover .tmp beside a valid main: main wins, .tmp untouched.
	var both := store.path_for("dev_rescue_both")
	_write(both, _profile_json(111))
	_write(both + ".tmp", _profile_json(999))
	check(Profile.load_profile(both).credits == 111, "rescue: a leftover .tmp beside a valid main is ignored")
	check(FileAccess.file_exists(both + ".tmp"), "rescue: the ignored .tmp is left alone")

	# 5. failed promotion, forced by a directory at the main path (file_exists is false for it, rename onto it fails).
	var blocked := store.path_for("dev_rescue_blocked")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(blocked))
	_write(blocked + ".tmp", _profile_json(3030))
	var p5 := Profile.load_profile(blocked)
	check(not FileAccess.file_exists(blocked), "rescue: promotion onto a blocked path fails (no file at main)")
	check(p5.credits == 3030, "rescue: failed promotion still loads from the .tmp")
	check(FileAccess.file_exists(blocked + ".bak"), "rescue: failed promotion keeps a .bak copy")
	var bak = JSON.parse_string(FileAccess.get_file_as_string(blocked + ".bak"))
	check(typeof(bak) == TYPE_DICTIONARY and int(bak.get("credits", -1)) == 3030, "rescue: the .bak holds the rescued profile")
	check(FileAccess.file_exists(blocked + ".tmp"), "rescue: the .tmp is still there after a failed promotion")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(blocked))
