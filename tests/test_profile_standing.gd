extends SceneTree
## Profile faction standing (#720): points store, add_standing with rival loss, save round-trip and clamping.
## Run: godot --headless --path . -s tests/test_profile_standing.gd

var _checks := 0
var _failures := 0


func _initialize() -> void:
	var A := Factions.Faction.AUTHORITY
	var F := Factions.Faction.FREE_TRADERS
	var P := Factions.Faction.PIRATES

	var p := Profile.new()
	for f in [A, F, P]:
		check(p.standing_points(f) == 0, "new profile: faction %d at 0" % f)
		check(p.standing_tier(f) == Factions.Tier.UNKNOWN, "new profile: faction %d Unknown" % f)

	p.standing[P] = 50
	p.add_standing(A, 100)
	check(p.standing_points(A) == 100, "Authority +100")
	check(p.standing_tier(A) == Factions.Tier.KNOWN, "Authority Known")
	check(p.standing_points(P) == 40, "Pirates lose 10")
	p.add_standing(A, 1000)
	p.add_standing(A, 0)
	check(p.standing_points(P) == 0, "rival loss floors at 0")

	var q := Profile.new()
	q.standing[A] = 30
	q.standing[P] = 30
	q.add_standing(F, 200)
	check(q.standing_points(F) == 200, "Free Traders gain")
	check(q.standing_points(A) == 30 and q.standing_points(P) == 30, "Free Traders gain loses nobody")
	q.add_standing(F, -50)
	check(q.standing_points(F) == 200, "negative gain ignored")
	q.add_standing(99, 10)
	check(q.standing_points(99) == 0, "unknown faction ignored")

	var cap := Profile.new()
	cap.standing[P] = Profile.MAX_STANDING
	cap.add_standing(A, 9000000000000)
	check(cap.standing_points(A) == Profile.MAX_STANDING, "gain capped at MAX_STANDING")
	check(cap.standing_points(P) == Profile.MAX_STANDING - Standing.rival_loss(Profile.MAX_STANDING), "rival loss uses the capped gain")
	var ro := Profile.new()
	ro.read_only = true
	ro.add_standing(A, 100)
	check(ro.standing_points(A) == 0, "read-only mirror ignores add_standing")

	var back :=Profile.from_dict(JSON.parse_string(JSON.stringify(p.to_dict())))
	check(back != null and back.standing_points(A) == p.standing_points(A) and back.standing_points(P) == 0, "round-trip keeps points")

	var d := Profile.new().to_dict()
	d.erase("standing")
	var old := Profile.from_dict(d)
	check(old != null and old.standing_points(A) == 0 and old.standing_points(P) == 0, "missing key loads as 0")

	d["standing"] = [-5, "abc", 1.0e30]
	var bad := Profile.from_dict(d)
	check(bad.standing_points(A) == 0, "negative clamps to 0")
	check(bad.standing_points(F) == 0, "non-number clamps to 0")
	check(bad.standing_points(P) == Profile.MAX_STANDING, "absurd value clamps to MAX_STANDING")
	d["standing"] = "junk"
	check(Profile.from_dict(d).standing_points(A) == 0, "non-array loads as 0")

	print("profile standing tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)
