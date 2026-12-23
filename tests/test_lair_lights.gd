extends SceneTree
## LairLights (#34, #629): the phase gate, in-lair switch-off, distance fade, dead captain and freed nodes, checked
## directly with a real Captain and bare PointLight2Ds (no Main). Run: godot --headless --path . -s tests/test_lair_lights.gd
## Exits 1 on any failed check. _process is called by hand so the checks do not depend on frame timing.

const CAPTAIN_SCENE := preload("res://scenes/captain.tscn")
const BASE := Color(0.8, 0.6, 0.4, 0.5)
const LAIR := Rect2(0, 0, 400, 400)

var _checks := 0
var _failures := 0


func _initialize() -> void:
	test_phases_1_and_2_change_nothing()
	test_phase_3_disables_only_lair_lights()
	test_distance_fade()
	test_dead_captain_restores_colour()
	test_freed_nodes_do_not_crash()
	print("lair lights tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func rig(positions: Array) -> Dictionary:
	var host := Node2D.new()
	root.add_child(host)
	var c: Captain = CAPTAIN_SCENE.instantiate()
	host.add_child(c)
	c.set_physics_process(false)
	c.set_process(false)
	c.global_position = Vector2(200, 200)
	var lights: Array = []
	for p in positions:
		var l := PointLight2D.new()
		l.color = BASE
		host.add_child(l)
		l.global_position = p
		lights.append(l)
	var ll := LairLights.new()
	host.add_child(ll)
	ll.setup(c, lights, LAIR)
	return {"host": host, "c": c, "lights": lights, "ll": ll}


func drop(w: Dictionary) -> void:
	(w.host as Node).free()


func set_phase(c: Captain, p: int) -> void:
	c.phase = p
	c.phase_changed.emit(p)


func test_phases_1_and_2_change_nothing() -> void:
	var w := rig([Vector2(100, 100), Vector2(900, 900)])
	for p in [1, 2]:
		set_phase(w.c, p)
		w.ll._process(0.0)
		check(w.lights.all(func(l: PointLight2D) -> bool: return l.enabled and l.color == BASE),
			"phase %d leaves every light enabled with its colour" % p)
	drop(w)


func test_phase_3_disables_only_lair_lights() -> void:
	var w := rig([Vector2(100, 100), Vector2(350, 350), Vector2(900, 900), Vector2(-50, 10)])
	set_phase(w.c, 3)
	var l: Array = w.lights
	check(not l[0].enabled and not l[1].enabled, "phase 3 disables lights inside the lair rect")
	check(l[2].enabled and l[3].enabled, "phase 3 leaves lights outside the lair rect enabled")
	drop(w)


func test_distance_fade() -> void:
	var w := rig([])
	var c: Captain = w.c
	var at := c.centre_global()
	var host: Node2D = w.host
	var mk := func(offset: Vector2) -> PointLight2D:
		var l := PointLight2D.new()
		l.color = BASE
		host.add_child(l)
		l.global_position = at + offset
		return l
	var on := mk.call(Vector2.ZERO) as PointLight2D
	var half := mk.call(Vector2(LairLights.FADE_RADIUS * 0.5, 0)) as PointLight2D
	var edge := mk.call(Vector2(LairLights.FADE_RADIUS, 0)) as PointLight2D
	var far := mk.call(Vector2(LairLights.FADE_RADIUS * 3.0, 0)) as PointLight2D
	var ll := LairLights.new()
	host.add_child(ll)
	ll.setup(c, [on, half, edge, far], Rect2())
	set_phase(c, 3)
	ll._process(0.0)
	check(on.color.is_equal_approx(Color(0, 0, 0, BASE.a)), "at distance 0 the rgb is black")
	check(half.color.is_equal_approx(Color(BASE.r * 0.5, BASE.g * 0.5, BASE.b * 0.5, BASE.a)), "halfway the rgb is half")
	check(edge.color.is_equal_approx(BASE), "at FADE_RADIUS it is the base colour")
	check(far.color.is_equal_approx(BASE), "beyond FADE_RADIUS it is the base colour")
	check(is_equal_approx(on.color.a, BASE.a) and is_equal_approx(half.color.a, BASE.a), "alpha is never changed")
	drop(w)


func test_dead_captain_restores_colour() -> void:
	var w := rig([Vector2(200, 200), Vector2(210, 200)])
	set_phase(w.c, 3)
	w.ll._process(0.0)
	check(w.lights.any(func(l: PointLight2D) -> bool: return l.color != BASE), "an alive phase-3 captain dims nearby lights")
	w.c.state = Mob.State.DEAD
	w.ll._process(0.0)
	check(w.lights.all(func(l: PointLight2D) -> bool: return l.color.is_equal_approx(BASE)),
		"a dead captain restores the base colour for every light")
	drop(w)


func test_freed_nodes_do_not_crash() -> void:
	var w := rig([Vector2(100, 100), Vector2(150, 150)])
	w.lights[0].free()
	set_phase(w.c, 3)
	w.ll._process(0.0)
	check(is_instance_valid(w.lights[1]) and not w.lights[1].enabled, "a freed light does not crash _on_phase_changed or _process")
	w.c.free()
	w.ll._process(0.0)
	check(true, "a freed captain does not crash _process")
	w.ll._on_phase_changed(3)
	check(true, "_on_phase_changed with a freed light still works")
	drop(w)
