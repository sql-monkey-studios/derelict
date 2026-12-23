extends SceneTree
## Ship roster data (#416): hauler, interceptor, gunship and starter keep the decided ordering, slot counts and schemes.
## Numbers are placeholders, so only the ordering is asserted. Run: godot --headless --path . -s tests/test_ship_data.gd

const DT := 1.0 / 60.0
var _failures := 0
var _checks := 0


func _initialize() -> void:
	var st := ShipData.get_ship(ShipData.STARTER)
	var ha := ShipData.get_ship(ShipData.HAULER)
	var ic := ShipData.get_ship(ShipData.INTERCEPTOR)
	var gu := ShipData.get_ship(ShipData.GUNSHIP)
	for d in [st, ha, ic, gu]:
		for k in ["id", "title", "scheme", "weight", "module_slots", "turret_seats", "hold"]:
			check(d.has(k), "%s has %s" % [d.get("id"), k])
		check(d.hold is Vector2i, "%s hold is a Vector2i" % d.id)
	check(st.id == &"starter" and st.title == "Starter Shuttle" and st.scheme == ShipData.SCHEME_FOUR_JET and st.weight == 1.0, "the starter keeps its values")
	check(ha.id == &"hauler" and ic.id == &"interceptor" and gu.id == &"gunship", "ids match")
	check(_area(ha) > _area(gu) and _area(gu) > _area(st) and _area(st) > _area(ic), "hold: hauler > gunship > starter > interceptor")
	check(ha.weight > 1.0 and gu.weight > 1.0 and ic.weight < 1.0, "weights: hauler and gunship heavy, interceptor light")
	check(ic.scheme == ShipData.SCHEME_ROTATE_THRUST, "interceptor rotates and thrusts")
	check(ha.scheme == ShipData.SCHEME_FOUR_JET and gu.scheme == ShipData.SCHEME_FOUR_JET, "hauler and gunship fly four-jet")
	check(st.module_slots == 2 and ic.module_slots == 1 and gu.module_slots == 3 and ha.module_slots == 4, "module slots 2/1/3/4")
	check(gu.turret_seats == 3 and st.turret_seats == 1 and ha.turret_seats == 1 and ic.turret_seats == 1, "turret seats: gunship 3, others 1")
	check(ShipData.get_ship(&"nonsense").id == &"starter", "unknown id falls back to the starter")

	var s := ShipState.new()
	s.apply_data(ic)
	s.place(Vector2(2000, 1500), 0.0)
	var h0 := s.heading
	s.step(DT, 0.0, 1.0)
	check(s.scheme == ShipData.SCHEME_ROTATE_THRUST and not is_equal_approx(s.heading, h0), "the interceptor takes rotate_thrust and turns under step()")
	s.free()
	var ticks := {}
	for d in [st, gu]:
		var f := ShipState.new()
		f.apply_data(d)
		f.place(Vector2(2000, 1500), 0.0)
		f.flight_assist = true
		f.velocity = Vector2(80, 0)
		var n := 0
		while f.velocity.length() > 0.0 and n < 2000:
			f.step_jets(DT, 0.0, 0.0, 0.0, 0.0)
			n += 1
		ticks[d.id] = n
		f.free()
	check(ticks[&"gunship"] > ticks[&"starter"], "the gunship brakes slower than the starter (%d vs %d ticks)" % [ticks[&"gunship"], ticks[&"starter"]])
	print("ship data tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _area(d: Dictionary) -> int:
	return d.hold.x * d.hold.y


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)
