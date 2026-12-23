extends SceneTree
## Direct tests for ShipHull (#635): shield-to-hull spill, the destroyed no-op, regen, boarding prep/repair, from_dict clamp.
## Run: godot --headless --path . -s tests/test_ship_hull.gd

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_spill()
	test_noop_hits()
	test_regen()
	test_prepare_and_repair()
	test_from_dict_clamp()
	test_from_dict_fallback()
	test_from_dict_regen_wait()
	test_from_dict_stall_arm()
	print("ship hull tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		print("FAIL: " + msg)


func test_spill() -> void:
	var h := ShipHull.new(60.0, 100.0)
	h.take_hit(59.0)
	check(is_equal_approx(h.shield, 1.0) and is_equal_approx(h.hull, 100.0), "a hit below the shield only drains the shield")
	check(not h.is_stalled(), "a hit that leaves shield above 0 does not stall")
	h = ShipHull.new(60.0, 100.0)
	h.take_hit(60.0)
	check(is_equal_approx(h.shield, 0.0) and is_equal_approx(h.hull, 100.0), "a hit equal to the shield spills nothing")
	check(is_equal_approx(h.stall_left, ShipHull.STALL_TIME), "shield reaching 0 stalls for STALL_TIME")
	h = ShipHull.new(60.0, 100.0)
	h.take_hit(75.0)
	check(is_equal_approx(h.shield, 0.0) and is_equal_approx(h.hull, 85.0), "damage above the shield spills the remainder into the hull")
	h.take_hit(20.0)
	check(is_equal_approx(h.hull, 65.0), "with the shield down the whole hit goes to the hull")
	h = ShipHull.new(60.0, 100.0)
	h.take_hit(60.0 + 99.0)
	check(is_equal_approx(h.hull, 1.0) and not h.is_destroyed(), "hull 1 left is not destroyed")
	h = ShipHull.new(60.0, 100.0)
	h.take_hit(60.0 + 100.0)
	check(h.hull == 0.0 and h.is_destroyed(), "hull exactly 0 is destroyed")
	h = ShipHull.new(60.0, 100.0)
	h.take_hit(100000.0)
	check(h.hull == 0.0 and h.shield == 0.0, "hull never goes below 0")


func test_noop_hits() -> void:
	var h := ShipHull.new(60.0, 100.0)
	h.take_hit(60.0)
	h.step(1.0)
	var stall := h.stall_left
	check(is_equal_approx(stall, ShipHull.STALL_TIME - 1.0), "stall ticks down in step")
	h.take_hit(0.0)
	check(h.stall_left == stall and h.shield == 0.0 and h.hull == 100.0, "take_hit(0) changes nothing")
	h.take_hit(-10.0)
	check(h.stall_left == stall and h.shield == 0.0 and h.hull == 100.0, "a negative hit does not heal or change anything")
	var s := ShipHull.new(60.0, 100.0)
	s.take_hit(-10.0)
	check(s.shield == 60.0 and s.hull == 100.0, "a negative hit does not push shield above its current value")
	# A destroyed ship with a live shield and a pending stall: further hits change nothing.
	var d := ShipHull.new(60.0, 100.0)
	d.from_dict({"shield": 30.0, "hull": 0.0})
	d.stall_left = 2.0
	check(d.is_destroyed(), "hull 0 loaded is destroyed")
	d.take_hit(10.0)
	check(d.shield == 30.0 and d.hull == 0.0 and d.stall_left == 2.0, "a hit on a destroyed hull changes nothing, stall included")
	d.take_hit(1000.0)
	check(d.shield == 30.0 and d.stall_left == 2.0, "a huge hit on a destroyed hull changes nothing")


func test_regen() -> void:
	var h := ShipHull.new(60.0, 100.0)
	h.take_hit(30.0)
	h.step(ShipHull.REGEN_DELAY - 0.5)
	check(is_equal_approx(h.shield, 30.0), "no regen before REGEN_DELAY has passed")
	h.step(1.0)
	check(is_equal_approx(h.shield, 30.0 + ShipHull.REGEN_RATE * 1.0), "after the delay the shield regens at REGEN_RATE")
	h.take_hit(5.0)
	var after_hit := h.shield
	h.step(ShipHull.REGEN_DELAY - 0.1)
	check(is_equal_approx(h.shield, after_hit), "a new hit restarts the regen delay")
	h = ShipHull.new(60.0, 100.0)
	h.take_hit(10.0)
	h.step(ShipHull.REGEN_DELAY)
	h.step(100.0)
	check(h.shield == 60.0, "regen caps at shield_max")
	var d := ShipHull.new(60.0, 100.0)
	d.from_dict({"shield": 10.0, "hull": 0.0})
	d.step(100.0)
	check(d.shield == 10.0, "a destroyed ship does not regenerate")
	# Stall re-arms only after the shield is above 0 again.
	h = ShipHull.new(60.0, 100.0)
	h.take_hit(60.0)
	h.step(ShipHull.REGEN_DELAY + 1.0)
	check(h.shield > 0.0, "shield is back above 0 after the delay")
	h.take_hit(h.shield)
	check(is_equal_approx(h.stall_left, ShipHull.STALL_TIME), "the stall re-arms once the shield was above 0 again")


func test_prepare_and_repair() -> void:
	var h := ShipHull.new(60.0, 100.0)
	h.take_hit(90.0)
	check(h.stall_left > 0.0 and h.shield == 0.0 and is_equal_approx(h.hull, 70.0), "setup: stalled, shield 0, hull 70")
	h.prepare_for_boarding()
	check(h.shield == 60.0, "prepare_for_boarding refills the shield")
	check(h.stall_left == 0.0 and not h.is_stalled(), "prepare_for_boarding clears the stall")
	check(is_equal_approx(h.hull, 70.0), "prepare_for_boarding keeps the hull")
	# Stalled (stall armed=false) before prepare: prepare must re-arm so the next break stalls again.
	h.take_hit(60.0)
	check(is_equal_approx(h.stall_left, ShipHull.STALL_TIME), "prepare_for_boarding re-arms the stall (next break stalls)")
	var w := ShipHull.new(60.0, 100.0)
	w.take_hit(5.0)
	check(is_equal_approx(w._regen_wait, ShipHull.REGEN_DELAY), "setup: a hit starts the regen wait")
	w.prepare_for_boarding()
	check(w._regen_wait == 0.0, "prepare_for_boarding clears the regen wait")
	w.take_hit(1.0)
	w.prepare_for_boarding()
	w.take_hit(0.0)
	check(w.shield == 60.0 and w._regen_wait == 0.0, "no pending delay after prepare, even after a zero hit")
	h.repair()
	check(h.shield == 60.0 and h.hull == 100.0 and h.stall_left == 0.0, "repair refills shield and hull and clears the stall")
	h.take_hit(60.0)
	check(is_equal_approx(h.stall_left, ShipHull.STALL_TIME) and is_equal_approx(h.hull, 100.0), "a repaired ship stalls again when its shield breaks")
	h.take_hit(160.0)
	check(h.is_destroyed(), "setup: destroyed")
	h.restore()
	check(h.shield == 60.0 and h.hull == 100.0 and h.stall_left == 0.0 and not h.is_destroyed(), "restore revives a destroyed ship at full")
	h.take_hit(60.0)
	check(is_equal_approx(h.stall_left, ShipHull.STALL_TIME), "a restored ship stalls again when its shield breaks")


func test_from_dict_clamp() -> void:
	var h := ShipHull.new(60.0, 100.0)
	h.from_dict({"shield": 60.5, "hull": 100.5})
	check(h.shield == 60.0 and h.hull == 100.0, "values just above the maxima clamp down")
	h.from_dict({"shield": 59.5, "hull": 99.5})
	check(is_equal_approx(h.shield, 59.5) and is_equal_approx(h.hull, 99.5), "values just inside the maxima are kept")
	h.from_dict({"shield": -0.5, "hull": -0.5})
	check(h.shield == 0.0 and h.hull == 0.0, "values just below 0 clamp up to 0")
	h.from_dict({"shield": 0.5, "hull": 0.5})
	check(is_equal_approx(h.shield, 0.5) and is_equal_approx(h.hull, 0.5), "values just above 0 are kept")
	h.from_dict({"shield": 25, "hull": 40})
	check(h.shield == 25.0 and h.hull == 40.0, "ints load as floats")
	h.from_dict({"shield": 9999.0, "hull": 9999.0})
	check(h.shield == 60.0 and h.hull == 100.0, "huge values clamp to max")
	check(h.to_dict() == {"shield": 60.0, "hull": 100.0}, "to_dict round trips the loaded values")


func test_from_dict_fallback() -> void:
	var h := ShipHull.new(60.0, 100.0)
	h.from_dict({})
	check(h.shield == 60.0 and h.hull == 100.0, "missing keys fall back to full")
	for bad in [NAN, INF, -INF, "50", null]:
		h.take_hit(70.0)
		h.from_dict({"shield": bad, "hull": bad})
		check(h.shield == 60.0 and h.hull == 100.0, "non-finite or non-numeric %s falls back to full" % str(bad))
	h.from_dict({"shield": 20.0, "hull": NAN})
	check(h.shield == 20.0 and h.hull == 100.0, "each field falls back on its own")
	h.from_dict({"shield": "x", "hull": 30.0})
	check(h.shield == 60.0 and h.hull == 30.0, "a bad shield does not affect a good hull")


func test_from_dict_regen_wait() -> void:
	var h := ShipHull.new(60.0, 100.0)
	h.take_hit(10.0)
	h.from_dict({"shield": 10, "hull": 50})
	h.step(0.1)
	check(is_equal_approx(h.shield, 10.0 + ShipHull.REGEN_RATE * 0.1), "from_dict clears the regen wait: shield regens on the next step")
	h.step(0.25)
	check(is_equal_approx(h.shield, 10.0 + ShipHull.REGEN_RATE * 0.35), "a sub-second step regens proportionally")
	var q := ShipHull.new(60.0, 100.0)
	q.from_dict({"shield": 30.0, "hull": 100.0})
	q.step(0.25)
	check(is_equal_approx(q.shield, 30.0 + ShipHull.REGEN_RATE * 0.25), "step(0.25) adds 2 shield")


func test_from_dict_stall_arm() -> void:
	var h := ShipHull.new(60.0, 100.0)
	h.take_hit(60.0)
	check(h.stall_left > 0.0, "setup: stalled")
	h.from_dict({"shield": 0.0, "hull": 50.0})
	check(h.stall_left == 0.0 and h.shield == 0.0, "loading clears the stall")
	h.take_hit(5.0)
	check(h.stall_left == 0.0 and is_equal_approx(h.hull, 45.0), "a hit on a loaded 0 shield does not stall")
	h.step(ShipHull.REGEN_DELAY + 1.0)
	check(h.stall_left == 0.0 and h.shield > 0.0, "stepping regens the shield without a stall")
	h.take_hit(h.shield)
	check(is_equal_approx(h.stall_left, ShipHull.STALL_TIME), "once the shield was above 0 the stall is armed again")
	h.from_dict({"shield": 10.0, "hull": 50.0})
	h.take_hit(10.0)
	check(is_equal_approx(h.stall_left, ShipHull.STALL_TIME), "a loaded shield above 0 arms the stall")
