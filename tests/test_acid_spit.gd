extends SceneTree
## Direct headless AcidSpit tests (#621): constructor defaults, the pure launch_velocity arc maths and the gravity step.
## Run: godot --headless --path . -s tests/test_acid_spit.gd
## Pure maths and constructor defaults use bare instances. The gravity-step and real-tick cases add a real AcidSpit to the
## root (Projectile's super() ray-casts via get_world_2d()) and call _physics_process by hand, so no engine physics frames
## run. Exits 1 on any failure.

const G := 400.0
const SPEED := 200.0
const EPS := 0.01

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_defaults()
	test_arc_simulation_hits_target()
	test_lands_on_target()
	test_close_target_uses_min_flight()
	test_faster_speed_shortens_flight_to_floor()
	await test_gravity_step()
	test_real_tick_lands_near_target()
	test_real_tick_dx_zero()
	print("acid spit tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _flight_time(from: Vector2, to: Vector2, speed: float) -> float:
	return maxf(absf(to.x - from.x) / speed, AcidSpit.MIN_FLIGHT)


func _land(from: Vector2, v: Vector2, t: float, g: float) -> Vector2:
	return from + v * t + Vector2(0.0, 0.5 * g * t * t)


## Independent arc: step the ballistic motion (velocity Verlet, exact for constant gravity) for up to `max_t` seconds and
## return the closest the glob ever gets to `to`. Shares no flight-time formula with launch_velocity.
func _closest_approach(from: Vector2, v0: Vector2, to: Vector2, g: float, max_t: float) -> float:
	var dt := 1.0 / 240.0
	var p := from
	var v := v0
	var best := p.distance_to(to)
	for i in int(max_t / dt):
		p += v * dt + Vector2(0.0, 0.5 * g * dt * dt)
		v.y += g * dt
		best = minf(best, p.distance_to(to))
	return best


func test_arc_simulation_hits_target() -> void:
	var from := Vector2(100, 100)
	var targets := {
		"right": Vector2(400, 100), "left": Vector2(-200, 120),
		"above": Vector2(300, -80), "below": Vector2(250, 300), "close": Vector2(110, 140),
	}
	for name in targets:
		var to: Vector2 = targets[name]
		var v := AcidSpit.launch_velocity(from, to, SPEED, G)
		var miss := _closest_approach(from, v, to, G, 3.0)
		check(miss < 2.0, "simulated arc passes within 2px of target %s (closest %.2f)" % [name, miss])
	# A different gravity must give a different arc: the sim at the wrong g misses.
	var to2 := Vector2(400, 100)
	var v2 := AcidSpit.launch_velocity(from, to2, SPEED, G)
	check(_closest_approach(from, v2, to2, G * 2.0, 3.0) > 5.0, "arc solved for g does not hit under 2g")


func test_defaults() -> void:
	var s := AcidSpit.new()
	check(is_equal_approx(s.max_life, 3.0), "default max_life is 3.0")
	check(s.color == AcidSpit.COLOR, "default color is AcidSpit.COLOR")
	check(is_equal_approx(s.gravity, 400.0), "default gravity is 400.0")
	# hit_mask: AcidSpit inherits Projectile's world+enemy default (mob shooters retarget it to world+player on spawn).
	check(s.hit_mask == Projectile.HIT_MASK, "default hit_mask is Projectile.HIT_MASK")
	check(s.hit_mask & Layers.WORLD != 0, "default hit_mask includes WORLD")
	check(s.hit_mask & Layers.ENEMY != 0, "default hit_mask includes ENEMY")
	check(s.hit_mask & Layers.PLAYER == 0, "default hit_mask excludes PLAYER")
	s.free()


func test_lands_on_target() -> void:
	var from := Vector2(100, 100)
	var targets := {
		"right": Vector2(400, 100), "left": Vector2(-200, 120),
		"above": Vector2(300, -80), "below": Vector2(250, 300),
	}
	for name in targets:
		var to: Vector2 = targets[name]
		var v := AcidSpit.launch_velocity(from, to, SPEED, G)
		var t := _flight_time(from, to, SPEED)
		var p := _land(from, v, t, G)
		check(p.distance_to(to) < EPS, "arc lands on target %s (got %s, want %s)" % [name, p, to])


func test_close_target_uses_min_flight() -> void:
	var from := Vector2(0, 0)
	for dx in [0.0, 10.0, -10.0, AcidSpit.MIN_FLIGHT * SPEED * 0.5]:
		var to := Vector2(dx, 50)
		var v := AcidSpit.launch_velocity(from, to, SPEED, G)
		check(is_finite(v.x) and is_finite(v.y), "dx=%s velocity is finite" % dx)
		check(is_equal_approx(v.x, dx / AcidSpit.MIN_FLIGHT), "dx=%s vx == dx / MIN_FLIGHT" % dx)
		check(_land(from, v, AcidSpit.MIN_FLIGHT, G).distance_to(to) < EPS, "dx=%s lands on target at MIN_FLIGHT" % dx)


func test_faster_speed_shortens_flight_to_floor() -> void:
	var from := Vector2.ZERO
	var to := Vector2(400, 0)
	var t_slow := _flight_time(from, to, 200.0)
	var t_fast := _flight_time(from, to, 400.0)
	var t_huge := _flight_time(from, to, 4000.0)
	check(t_fast < t_slow, "faster speed gives shorter flight time")
	check(is_equal_approx(t_huge, AcidSpit.MIN_FLIGHT), "flight time floors at MIN_FLIGHT")
	# launch_velocity agrees: vx = dx / t
	check(is_equal_approx(AcidSpit.launch_velocity(from, to, 200.0, G).x, 400.0 / t_slow), "slow vx matches t")
	check(is_equal_approx(AcidSpit.launch_velocity(from, to, 400.0, G).x, 400.0 / t_fast), "fast vx matches t")
	check(is_equal_approx(AcidSpit.launch_velocity(from, to, 4000.0, G).x, 400.0 / AcidSpit.MIN_FLIGHT), "huge speed vx floors at MIN_FLIGHT")


func test_gravity_step() -> void:
	# Projectile's super() ray-casts via get_world_2d(), so a bare instance needs the (empty) root world: add it to the tree.
	var s := AcidSpit.new()
	root.add_child(s)
	var spawn := Vector2(5000, 5000) # far from any map geometry
	s.setup(spawn, spawn, Vector2(50, -100), 0.0, [])
	s.global_position = spawn
	s._physics_process(0.1)
	check(is_equal_approx(s.velocity.y, -100.0 + s.gravity * 0.1), "_physics_process adds gravity * delta to velocity.y")
	check(is_equal_approx(s.velocity.x, 50.0), "_physics_process leaves velocity.x alone")
	check(s.global_position.distance_to(spawn + s.velocity * 0.1) < 0.01, "step moves from the spawn point by the post-gravity velocity")
	s.free()


## Drive a real AcidSpit through `_physics_process(1/60)` ticks (the game's own semi-implicit Euler step) from `from`
## towards `to` for `ticks` ticks, in a single run. Returns {end, best_tick, best_dist}: the position after `record_tick`
## ticks (default: the last tick) and the tick of closest approach over the whole run.
func _drive(from: Vector2, to: Vector2, ticks: int, record_tick: int = -1) -> Dictionary:
	if record_tick < 0:
		record_tick = ticks
	var s := AcidSpit.new()
	root.add_child(s)
	s.gravity = G
	s.setup(from, from, AcidSpit.launch_velocity(from, to, SPEED, G), 0.0, [])
	s.global_position = from
	var best_tick := 0
	var best_dist := from.distance_to(to)
	var end := from
	for i in range(1, ticks + 1):
		s._physics_process(1.0 / 60.0)
		var d := s.global_position.distance_to(to)
		if d < best_dist:
			best_dist = d
			best_tick = i
		if i == record_tick:
			end = s.global_position
	if is_instance_valid(s):
		s.free()
	return {"end": end, "best_tick": best_tick, "best_dist": best_dist}


## Semi-implicit Euler at 60 Hz sags below the continuous parabola by about 0.5 * g * dt * t, so the glob lands a few
## px low. Measured misses (G=400, SPEED=200): level 5.00px, uphill 5.00px, downhill 4.17px, dx=0 1.17px. Each case's
## tolerance sits just above its own measured miss (arcs 5.5, dx=0 1.5), while a wrong gravity term (e.g. dropping the
## 0.5) misses by tens of px.
const ARC_TOLERANCE := 5.5
const DX0_TOLERANCE := 1.5


func test_real_tick_lands_near_target() -> void:
	var from := Vector2(5000, 5000) # far from any map geometry
	var targets := {
		"level": Vector2(5300, 5000), "uphill": Vector2(5300, 4920), "downhill": Vector2(5250, 5200),
	}
	for name in targets:
		var to: Vector2 = targets[name]
		var t := _flight_time(from, to, SPEED)
		var n := int(round(t * 60.0))
		# One longer run (30 extra ticks so the glob can pass the target); the landing is the position at tick n.
		var r := _drive(from, to, n + 30, n)
		var miss: float = (r.end as Vector2).distance_to(to)
		print("measured miss %s: %.3f px" % [name, miss])
		check(miss < ARC_TOLERANCE, "real ticks land within %.1fpx of %s target (miss %.2f)" % [ARC_TOLERANCE, name, miss])
		check(absf(float(r.best_tick) - t * 60.0) <= 1.0,
			"%s closest approach at tick %d, predicted %.1f" % [name, r.best_tick, t * 60.0])


func test_real_tick_dx_zero() -> void:
	var from := Vector2(5000, 5000)
	for to in [Vector2(5000, 4900), Vector2(5000, 5100)]:
		var v := AcidSpit.launch_velocity(from, to, SPEED, G)
		check(v.x == 0.0, "dx=0 launch vx is exactly 0 (%s)" % to)
		check(is_equal_approx(_flight_time(from, to, SPEED), AcidSpit.MIN_FLIGHT), "dx=0 flight time is MIN_FLIGHT")
		var t := _flight_time(from, to, SPEED)
		var n := int(round(t * 60.0))
		var r := _drive(from, to, n + 30, n)
		var end: Vector2 = r.end
		var miss := absf(end.y - to.y)
		print("measured dx=0 miss %s: %.3f px" % [to, miss])
		check(miss < DX0_TOLERANCE, "dx=0 reaches target height within %.1fpx (miss %.2f)" % [DX0_TOLERANCE, miss])
		check(absf(end.x - from.x) < EPS, "dx=0 glob stays on the vertical line")
		check(absf(float(r.best_tick) - t * 60.0) <= 1.0,
			"dx=0 closest approach at tick %d, predicted %.1f" % [r.best_tick, t * 60.0])
