extends SceneTree
## Profile.apply_contract_reward (#739, part of #76): credits plus posting-faction standing with rival loss, refusals.
## Run: godot --headless --path . -s tests/test_profile_contract_reward.gd

var _checks := 0
var _failures := 0


func _initialize() -> void:
	var A := Factions.Faction.AUTHORITY
	var FT := Factions.Faction.FREE_TRADERS
	var P := Factions.Faction.PIRATES
	var K := ContractKinds.Kind

	# Fetch for the Authority: +150 cr, +40 Authority, Pirates lose 4
	var p := Profile.new()
	p.credits = 1000
	p.standing[P] = 100
	var r := p.apply_contract_reward(K.FETCH, A)
	check(r.ok and r.credits == 150 and r.standing == 40, "fetch returns the reward dict")
	check(p.credits == 1150, "fetch pays 150 cr")
	check(p.standing_points(A) == 40, "fetch gives the Authority 40")
	check(p.standing_points(P) == 96, "Pirates (rival) lose 4")
	check(p.standing_points(FT) == 0, "Free Traders untouched")

	# Free Traders contract: no rival loss
	var t := Profile.new()
	t.credits = 0
	t.standing[A] = 50
	t.standing[P] = 50
	r = t.apply_contract_reward(K.TIMED_DELIVERY, FT)
	check(r.ok and t.credits == 300 and t.standing_points(FT) == 60, "timed delivery for Free Traders: +300 cr, +60")
	check(t.standing_points(A) == 50 and t.standing_points(P) == 50, "Free Traders contract: no rival loss")

	# Pirates contract: the Authority is the rival
	var q := Profile.new()
	q.credits = 0
	q.standing[A] = 30
	r = q.apply_contract_reward(K.KILL, P, &"boss")
	check(r.ok and q.credits == 600 and q.standing_points(P) == 100 and q.standing_points(A) == 20, "boss kill for Pirates: Authority loses 10")

	# Kill with an npc pirate target, bounty amount
	var k := Profile.new()
	k.credits = 0
	r = k.apply_contract_reward(K.KILL, A, &"npc_pirate")
	check(r.ok and k.credits == 250 and k.standing_points(A) == 50, "npc pirate kill: +250 cr, +50")
	var b := Profile.new()
	b.credits = 0
	r = b.apply_contract_reward(K.BOUNTY, A, &"", 420)
	check(r.ok and b.credits == 420 and b.standing_points(A) == 40, "bounty pays the bounty amount, +40")

	# refusals change nothing
	for kind in [K.SMUGGLING, K.PASSENGER, 99, -1]:
		var s := Profile.new()
		s.credits = 500
		r = s.apply_contract_reward(kind, A)
		check(not r.ok and s.credits == 500 and s.standing_points(A) == 0 and s.standing_points(P) == 0, "kind %d: ok false, no change" % kind)
	var u := Profile.new()
	u.credits = 500
	r = u.apply_contract_reward(K.KILL, A, &"mystery")
	check(not r.ok and u.credits == 500 and u.standing_points(A) == 0, "kill with unknown target: ok false, no change")
	for f in [-1, 3, 99]:
		var w := Profile.new()
		w.credits = 500
		r = w.apply_contract_reward(K.FETCH, f)
		check(not r.ok and w.credits == 500 and w.standing == Profile.new().standing, "unknown faction %d: ok false, no change" % f)

	var ro := Profile.new()
	ro.read_only = true
	ro.credits = 500
	r = ro.apply_contract_reward(K.FETCH, A)
	check(not r.ok and ro.credits == 500 and ro.standing_points(A) == 0, "read-only mirror: ok false, no change")

	print("profile contract reward tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)
