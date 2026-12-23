extends SceneTree
## CosmeticGrenade in the tree (#656): the client-side arc really flies (Grenade.advance against the world's physics
## space), matching the server's (design.md Networking N6). The outside-the-tree case stays in test_net_small.gd (#365).
## Run: godot --headless --path . -s tests/test_cosmetic_grenade.gd

const DT := 1.0 / 60.0
const EPS := 0.001

var _checks := 0
var _failures := 0


func _initialize() -> void:
	var w := Node2D.new()
	root.add_child(w)
	# A solid floor whose top is y = 0 (x -400..400), on the world layer.
	var body := StaticBody2D.new()
	body.collision_layer = Layers.WORLD
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(800, 20)
	shape.shape = box
	body.add_child(shape)
	w.add_child(body)
	body.global_position = Vector2(0, 10)
	await physics_frame
	await physics_frame
	test_zero_gravity_free_air(w)
	test_gravity_matches_hand_stepped(w)
	test_bounce_off_floor(w)
	test_fog_sample_points(w)
	print("cosmetic grenade tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		printerr("FAIL: %s" % what)


func spawn(w: Node2D, at: Vector2, vel: Vector2, grav: float) -> CosmeticGrenade:
	var g := CosmeticGrenade.new()
	w.add_child(g)
	g.global_position = at
	g.velocity = vel
	g.gravity = grav
	return g


func test_zero_gravity_free_air(w: Node2D) -> void:
	var v := Vector2(60, -30)
	var g := spawn(w, Vector2(0, -200), v, 0.0)
	var ok := true
	var expect := g.global_position
	for i in 30:
		g.advance(DT)
		expect += v * DT
		ok = ok and g.global_position.distance_to(expect) < EPS and g.velocity == v
	check(ok, "gravity 0 in free air: position advances by velocity*delta each tick, velocity unchanged")
	check(is_equal_approx(g.age, 30 * DT), "age accumulates in the tree (%.4f)" % g.age)
	g.free()


func test_gravity_matches_hand_stepped(w: Node2D) -> void:
	var start := Vector2(-100, -300)
	var v0 := Vector2(80, -50)
	var grav := 600.0
	var g := spawn(w, start, v0, grav)
	var p := start
	var v := v0
	var ok := true
	var vy_ok := true
	for i in 40:
		var before_vy := g.velocity.y
		g.advance(DT)
		var moved := Grenade.advance(w.get_world_2d().direct_space_state, p, v, grav, DT)
		p = moved[0]
		v = moved[1]
		vy_ok = vy_ok and absf(g.velocity.y - (before_vy + grav * DT)) < EPS
		ok = ok and g.global_position.distance_to(p) < EPS and g.velocity.distance_to(v) < EPS
	check(vy_ok, "gravity > 0 in free air: velocity.y grows by gravity*delta per tick")
	check(ok, "gravity arc matches a hand-stepped Grenade.advance run from the same start")
	check(g.global_position.y < 0.0, "free-air arc stayed above the floor (y %.1f)" % g.global_position.y)
	g.free()


func test_bounce_off_floor(w: Node2D) -> void:
	var g := spawn(w, Vector2(0, -60), Vector2.ZERO, 600.0)
	var bounced := false
	var below := false
	var prev_vy := 0.0
	for i in 120:
		g.advance(DT)
		if g.global_position.y > 0.0:
			below = true
		if not bounced and prev_vy > 0.0 and g.velocity.y < 0.0:
			bounced = true
			check(absf(g.velocity.y) < prev_vy, "bounce shrinks vertical speed (%.1f -> %.1f)" % [prev_vy, g.velocity.y])
		prev_vy = g.velocity.y
	check(bounced, "dropped onto the floor, velocity.y flips sign")
	check(not below, "never ends below the floor surface")
	g.free()


func test_fog_sample_points(w: Node2D) -> void:
	var g := spawn(w, Vector2(10, -100), Vector2(50, 0), 0.0)
	check(g.fog_sample_points() == PackedVector2Array([g.global_position]), "fog_sample_points is [global_position]")
	g.advance(DT)
	g.advance(DT)
	check(g.fog_sample_points() == PackedVector2Array([g.global_position]) and g.global_position != Vector2(10, -100),
		"fog_sample_points follows the node after it moves")
	g.free()
