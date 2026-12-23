extends SceneTree
## Profile.charge_dock_fee (#738, part of #74): fee by place and Free Trader tier, short credits, read-only.
## Run: godot --headless --path . -s tests/test_profile_dock_fee.gd

var _checks := 0
var _failures := 0


func _initialize() -> void:
	var F := Factions.Faction.FREE_TRADERS
	var H := Places.Place.HUB
	var FR := Places.Place.FRIENDLY_TOWN
	var LW := Places.Place.LAWLESS_TOWN

	var p := Profile.new()
	p.credits = 1000
	check(p.charge_dock_fee(H) == 0 and p.credits == 1000, "hub is free")
	check(p.charge_dock_fee(FR) == 20 and p.credits == 980, "friendly 20 at Unknown")
	check(p.charge_dock_fee(LW) == 30 and p.credits == 950, "lawless 30 at Unknown")

	var t := Profile.new()
	t.credits = 100
	t.standing[F] = _points_for(Factions.Tier.TRUSTED)
	check(t.standing_tier(F) == Factions.Tier.TRUSTED, "setup: Trusted tier")
	check(t.charge_dock_fee(FR) == 15 and t.credits == 85, "Trusted friendly pays 15")
	check(t.charge_dock_fee(LW) == 23 and t.credits == 62, "Trusted lawless pays 23 (rounded up)")

	var h := Profile.new()
	h.credits = 50
	h.standing[F] = _points_for(Factions.Tier.HONORED)
	check(h.standing_tier(F) == Factions.Tier.HONORED, "setup: Honored tier")
	check(h.charge_dock_fee(FR) == 0 and h.charge_dock_fee(LW) == 0 and h.credits == 50, "Honored pays 0")

	var s := Profile.new()
	s.credits = 19
	check(s.charge_dock_fee(FR) == -1 and s.credits == 19, "short credits friendly: -1, unchanged")
	s.credits = 29
	check(s.charge_dock_fee(LW) == -1 and s.credits == 29, "short credits lawless: -1, unchanged")
	s.credits = 20
	check(s.charge_dock_fee(FR) == 20 and s.credits == 0, "exact credits pays, floors at 0")

	var z := Profile.new()
	z.credits = 0
	check(z.charge_dock_fee(H) == 0 and z.credits == 0, "fee 0 with 0 credits returns 0")

	var ro := Profile.new()
	ro.read_only = true
	ro.credits = 1000
	check(ro.charge_dock_fee(FR) == -1 and ro.credits == 1000, "read-only mirror: -1, unchanged")
	check(ro.charge_dock_fee(H) == -1, "read-only mirror refuses even a free dock")

	print("profile dock fee tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


## Smallest standing points that reach `tier`.
func _points_for(tier: int) -> int:
	var pts := 0
	while Standing.tier_for_points(pts) < tier and pts < Profile.MAX_STANDING:
		pts += 1
	return pts


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)
