extends SceneTree
## Headless frag grenade tests (#42). Run: godot --headless --path . -s tests/test_grenades.gd
## Grenade flight and explosion run in the real physics world (bodies on the world layer); the throw goes through the
## real Player, inventory and Input. Expected numbers come from the issue's AC, not from the code.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const MOB_SCENE := preload("res://scenes/mob.tscn")
const DT := 1.0 / 60.0

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_item()
	await test_throw_strength()
	await test_lob_over_wall()
	await test_hold_charges_and_cancels()
	await test_arc()
	await test_bounce()
	await test_platforms_are_ignored()
	await test_advance()
	await test_fuse()
	await test_falloff()
	await test_cover_blocks()
	await test_self_damage()
	await test_mob_alert()
	await test_throw_consumes_one_and_is_gated()
	await test_explosion_effects()
	await test_loot_table()
	print("grenade tests: %d checks, %d failed" % [_checks, _failures])
	Sfx.sink = null
	Input.flush_buffered_events()
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func frames(n: int) -> void:
	for i in n:
		await physics_frame


## An empty world with a solid floor whose top is y = 0 (x -400..400).
func make_world() -> Node2D:
	var r := Node2D.new()
	root.add_child(r)
	add_box(r, Rect2(-400, 0, 800, 20), Layers.WORLD)
	return r


func add_box(parent: Node, rect: Rect2, layer: int) -> void:
	var body := StaticBody2D.new()
	body.collision_layer = layer
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = rect.size
	shape.shape = box
	body.add_child(shape)
	parent.add_child(body)
	body.global_position = rect.get_center()


func spawn_grenade(w: Node2D, at: Vector2, vel: Vector2) -> Grenade:
	var g := Grenade.new()
	w.add_child(g)
	g.global_position = at
	g.velocity = vel
	return g


func spawn_mob(w: Node2D, feet: Vector2) -> Mob:
	var m: Mob = MOB_SCENE.instantiate()
	w.add_child(m)
	m.global_position = feet
	return m


func spawn_player(w: Node2D, feet: Vector2) -> Player:
	var p: Player = PLAYER_SCENE.instantiate()
	w.add_child(p)
	p.global_position = feet
	p.inventory = Inventory.new(6, 6)
	return p


func teardown(w: Node) -> void:
	for a in ["throw_grenade", "use_med", "reload"]:
		Input.action_release(a)
	Sfx.sink = null
	root.get_node("/root/Debug").enabled = OS.is_debug_build()
	w.queue_free()
	await frames(2)


func sink_of(name: StringName) -> Array:
	return (Sfx.sink as Array).filter(func(e: Dictionary) -> bool: return e.name == name)


func count_frag(inv: Inventory) -> int:
	var n := 0
	for s in inv.items():
		if s.def.id == &"frag":
			n += s.count
	return n


func press_g() -> void:
	Input.action_press("throw_grenade")
	await frames(2)
	Input.action_release("throw_grenade")
	await frames(1)


# --- item ---------------------------------------------------------------------

func test_item() -> void:
	var d := ItemRegistry.get_def(&"frag")
	check(d != null and d.size == Vector2i(1, 1) and is_equal_approx(d.weight, 0.4) and d.max_stack == 3,
		"frag is a 1x1, 0.4 kg item that stacks to 3")
	check(InputMap.has_action("throw_grenade"), "G is bound to a throw_grenade action")


# --- throw strength ------------------------------------------------------------

func test_throw_strength() -> void:
	check(is_equal_approx(Grenade.throw_speed(0.0), Grenade.MIN_SPEED), "no hold: the minimum throw, 120 px/s")
	check(is_equal_approx(Grenade.throw_speed(Grenade.CHARGE_TIME), Grenade.MAX_SPEED), "a full charge throws at MAX_SPEED")
	check(is_equal_approx(Grenade.throw_speed(5.0), Grenade.MAX_SPEED), "holding longer clamps to MAX_SPEED")
	check(is_equal_approx(Grenade.throw_speed(-1.0), Grenade.MIN_SPEED), "a negative hold clamps to MIN_SPEED")
	var prev := -1.0
	var rising := true
	for i in 13:
		var s := Grenade.throw_speed(i * 0.05)
		rising = rising and s >= prev
		prev = s
	check(rising, "speed grows monotonically with hold time")
	check(is_equal_approx(Grenade.throw_speed(Grenade.CHARGE_TIME / 2.0), (Grenade.MIN_SPEED + Grenade.MAX_SPEED) / 2.0), "half the charge time is half way")


## A 4-tile (64 px) wall at x 0..16 with the thrower beside it; the grenade is thrown 60 degrees up (#183).
func lob_x_after(speed: float, frames_n: int) -> float:
	var w := make_world()
	add_box(w, Rect2(0, -64, 16, 64), Layers.WORLD)
	var p := spawn_player(w, Vector2(-30, 0))
	p.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"frag"), 1))
	await frames(2)
	p.aim_angle = -PI / 3.0
	var g := p.throw_grenade(speed)
	var x := -9999.0
	if g != null:
		await frames(frames_n)
		x = g.global_position.x if is_instance_valid(g) else 9999.0
	await teardown(w)
	return x


func test_lob_over_wall() -> void:
	var full := await lob_x_after(Grenade.throw_speed(Grenade.CHARGE_TIME), 60)
	check(full > 16.0, "a full-charge throw 60 degrees up clears a 4-tile wall (x %.1f)" % full)
	var tap := await lob_x_after(Grenade.throw_speed(0.0), 60)
	check(tap > -9000.0 and tap < 16.0, "a tap throw at the same angle does not clear it (x %.1f)" % tap)


func test_hold_charges_and_cancels() -> void:
	var w := make_world()
	var p := spawn_player(w, Vector2(0, 0))
	p.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"frag"), 3))
	await frames(2)
	await press_g() # a tap
	var g1: Grenade = w.get_children().filter(func(n: Node) -> bool: return n is Grenade)[0]
	check(g1.velocity.length() < Grenade.MIN_SPEED + 40.0, "a tap throws at about the minimum (%.1f)" % g1.velocity.length())
	Input.action_press("throw_grenade")
	await frames(10)
	check(p.throw_charge_progress() > 0.1 and p.throw_charge_progress() < 0.6, "the charge bar fills while held (%.2f)" % p.throw_charge_progress())
	Input.action_release("throw_grenade")
	await frames(2)
	var gs := w.get_children().filter(func(n: Node) -> bool: return n is Grenade)
	var mid: Grenade = gs[gs.size() - 1]
	check(mid.velocity.length() > g1.velocity.length() + 40.0, "a longer hold throws harder (%.1f vs %.1f)" % [mid.velocity.length(), g1.velocity.length()])
	check(count_frag(p.inventory) == 1, "two throws consumed two frags")
	Input.action_press("throw_grenade")
	await frames(12)
	p.hp = 50.0
	p.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	p.start_med() # entering a refused state while charging
	await frames(2)
	check(is_zero_approx(p.throw_charge_progress()), "starting a med cancels the charge")
	Input.action_release("throw_grenade")
	await frames(3)
	check(count_frag(p.inventory) == 1, "the cancelled charge keeps the frag")
	await teardown(w)


# --- arc and bounce ---------------------------------------------------------------

func test_arc() -> void:
	var w := make_world()
	await frames(2)
	var g := spawn_grenade(w, Vector2(0, -200), Vector2(200, 0))
	for i in 30:
		g.step(DT) # 0.5 s of flight
	check(absf(g.global_position.x - 100.0) < 0.01, "no drag: 200 px/s for 0.5 s is 100 px across (x %.2f)" % g.global_position.x)
	var drop := g.global_position.y + 200.0
	check(drop > 74.0 and drop < 82.0, "gravity drops it about 1/2 g t^2 = 75 px in 0.5 s (dropped %.1f)" % drop)
	check(g.velocity.y > 280.0 and g.velocity.y < 320.0, "downward speed is about g t = 300 px/s (%.1f)" % g.velocity.y)
	g.queue_free()
	await teardown(w)


func test_bounce() -> void:
	var w := make_world()
	await frames(2)
	var g := spawn_grenade(w, Vector2(0, -30), Vector2(0, 100))
	g.gravity = 0.0
	var bounced := false
	for i in 60:
		g.step(DT)
		if g.velocity.y < 0.0:
			bounced = true
			break
	check(bounced, "a grenade dropped on the floor bounces")
	check(is_equal_approx(g.velocity.y, -40.0), "restitution 0.4: 100 px/s down leaves at 40 px/s up (%.2f)" % g.velocity.y)
	check(g.global_position.y < 0.0, "it stays above the floor (y %.2f)" % g.global_position.y)
	g.queue_free()
	var g2 := spawn_grenade(w, Vector2(-100, -20), Vector2(150, 0))
	g2.gravity = 0.0
	add_box(w, Rect2(0, -100, 20, 100), Layers.WORLD) # a wall at x 0..20
	await frames(2)
	for i in 45:
		g2.step(DT)
	check(is_equal_approx(g2.velocity.x, -60.0), "a wall bounces it back at 0.4 of the speed (%.2f)" % g2.velocity.x)
	g2.queue_free()
	await teardown(w)


func test_platforms_are_ignored() -> void:
	var w := make_world()
	add_box(w, Rect2(-50, -60, 100, 4), Layers.PLATFORM)
	await frames(2)
	var g := spawn_grenade(w, Vector2(0, -120), Vector2(0, 0))
	for i in 30: # 0.5 s: falls about 75 px, past the platform's top (60 px down)
		g.step(DT)
	check(g.global_position.y > -60.0 and g.velocity.y > 0.0, "it falls through a one-way platform (y %.1f, vy %.1f)" % [g.global_position.y, g.velocity.y])
	g.queue_free()
	await teardown(w)


# --- fuse -----------------------------------------------------------------------

func test_fuse() -> void:
	var w := make_world()
	await frames(2)
	Sfx.sink = []
	var g := spawn_grenade(w, Vector2(0, -2), Vector2.ZERO)
	await frames(110) # 1.83 s
	check(is_instance_valid(g) and sink_of(&"explosion").is_empty(), "still ticking before 2.0 s")
	await frames(20) # 2.17 s
	check(not is_instance_valid(g) or g.is_queued_for_deletion(), "gone after the 2.0 s fuse")
	check(sink_of(&"explosion").size() == 1, "it exploded exactly once (%d)" % sink_of(&"explosion").size())
	await teardown(w)


# --- explosion damage ---------------------------------------------------------------

func test_falloff() -> void:
	var w := make_world()
	var dummy_script := load("res://scenes/dummy.tscn")
	await frames(2)
	var at := Vector2(0, -15)
	var cases := [[0.0, 80.0], [24.0, 45.0], [47.0, 10.0 + 70.0 / 48.0], [49.0, 100.0]]
	for c in cases:
		var d: Dummy = dummy_script.instantiate()
		w.add_child(d)
		d.global_position = Vector2(c[0], 0) # centre is 15 px above the feet: level with `at`
		await frames(1)
		d.global_position = Vector2(c[0], 0)
		d.hp = 100.0
		Grenade.explode(w, at)
		var dealt := 100.0 - d.hp
		if c[0] < 48.0:
			check(absf(dealt - c[1]) < 0.5, "%d px from the centre deals about %.1f (dealt %.2f)" % [c[0], c[1], dealt])
		else:
			check(dealt == 0.0, "%d px away is outside the 48 px radius (dealt %.2f)" % [c[0], dealt])
		d.free()
	await teardown(w)


func test_cover_blocks() -> void:
	var w := make_world()
	var m := spawn_mob(w, Vector2(30, 0))
	var m2 := spawn_mob(w, Vector2(-30, 0))
	add_box(w, Rect2(-20, -40, 4, 40), Layers.WORLD) # a solid wall between the blast and the left mob
	await frames(2)
	m.hp = 60.0
	m2.hp = 60.0
	Grenade.explode(w, Vector2(0, -15))
	check(m.hp < 60.0, "the open mob is hurt (hp %.1f)" % m.hp)
	check(m2.hp == 60.0, "a mob behind a solid tile takes nothing (hp %.1f)" % m2.hp)
	await teardown(w)


func test_self_damage() -> void:
	var w := make_world()
	var p := spawn_player(w, Vector2(0, 0))
	await frames(2)
	var start := p.hp
	Grenade.explode(w, p.global_position + Vector2(0, -14)) # at the player's centre
	check(is_equal_approx(start - p.hp, 80.0), "a blast on your own centre deals the full 80 (hp %.1f -> %.1f)" % [start, p.hp])
	p.hp = 50.0
	Grenade.explode(w, p.global_position + Vector2(0, -14))
	check(p.hp <= 0.0, "you can kill yourself (hp %.1f)" % p.hp)
	await teardown(w)


# --- alert ---------------------------------------------------------------------------

func test_mob_alert() -> void:
	var w := make_world()
	var near := spawn_mob(w, Vector2(190, 0))
	var far := spawn_mob(w, Vector2(260, 0))
	var wall := spawn_mob(w, Vector2(-150, 0)) # heard through a wall: sound ignores cover
	var dead := spawn_mob(w, Vector2(100, 0))
	add_box(w, Rect2(-110, -80, 4, 80), Layers.WORLD)
	await frames(2)
	dead.take_damage(1000.0)
	Grenade.explode(w, Vector2(0, -15))
	check(near.state == Mob.State.ALERT, "a mob 190 px away is alerted (state %d)" % near.state)
	check(wall.state == Mob.State.ALERT, "a mob behind a wall within 200 px still hears it")
	check(far.state == Mob.State.PATROL, "a mob 260 px away does not hear it (state %d)" % far.state)
	check(dead.state == Mob.State.DEAD, "a dead mob stays dead")
	await frames(30)
	check(near.state == Mob.State.ALERT, "the alert is not dropped the next moment (state %d)" % near.state)
	await teardown(w)


# --- throwing ----------------------------------------------------------------------------

func test_throw_consumes_one_and_is_gated() -> void:
	var w := make_world()
	var p := spawn_player(w, Vector2(0, 0))
	p.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"frag"), 3))
	await frames(2)
	check(count_frag(p.inventory) == 3, "fixture: three frags")
	await press_g()
	check(count_frag(p.inventory) == 2, "G throws one and consumes one frag (%d left)" % count_frag(p.inventory))
	var thrown := w.get_children().filter(func(n: Node) -> bool: return n is Grenade)
	check(thrown.size() == 1, "one grenade is in flight")
	if thrown.size() == 1:
		var g: Grenade = thrown[0]
		p.aim_angle = 0.0
		check(g.velocity.length() >= 119.0 and g.velocity.length() <= 421.0, "thrown at 120..420 px/s (%.1f)" % g.velocity.length())
	p.looting = true
	await press_g()
	check(count_frag(p.inventory) == 2, "no throw while looting")
	p.looting = false
	p.take_damage(1.0)
	p.hp = 50.0
	var inv_med := ItemStack.new(ItemRegistry.get_def(&"bandage"))
	p.inventory.auto_place(inv_med)
	p.start_med()
	check(p.med_using, "fixture: using a med")
	await press_g()
	check(count_frag(p.inventory) == 2, "no throw while using a med")
	p.cancel_med()
	root.get_node("/root/Debug").enabled = true
	p.ammo = 1
	Input.action_press("reload")
	await frames(2)
	Input.action_release("reload")
	check(p.reloading, "fixture: reloading")
	await press_g()
	check(count_frag(p.inventory) == 2, "no throw while reloading")
	p.reloading = false
	p.hp = 0.0
	await press_g()
	check(count_frag(p.inventory) == 2, "no throw while dead")
	p.hp = 100.0
	var q := spawn_player(w, Vector2(100, 0))
	await press_g()
	check(count_frag(q.inventory) == 0, "no frag, no throw")
	await teardown(w)


# --- effects --------------------------------------------------------------------------------

func test_explosion_effects() -> void:
	var w := make_world()
	await frames(2)
	var cam := GameCamera.new()
	w.add_child(cam)
	CombatFeedback.shake_enabled = true
	Sfx.sink = []
	var fx_before := w.get_children().filter(func(n: Node) -> bool: return n is Fx).size()
	Grenade.explode(w, Vector2(0, -15), cam)
	check(sink_of(&"explosion").size() == 1 and sink_of(&"explosion")[0].positional, "a positional explosion sound")
	check(is_equal_approx(cam.current_shake(), cam.max_shake) or cam.current_shake() >= 4.0, "a big camera shake (%.1f)" % cam.current_shake())
	var fx_after := w.get_children().filter(func(n: Node) -> bool: return n is Fx).size()
	check(fx_after >= fx_before + 2, "a particle burst and a fog-proof ping spawn (%d new)" % (fx_after - fx_before))
	var cam2 := GameCamera.new()
	w.add_child(cam2)
	CombatFeedback.shake_enabled = false
	Grenade.explode(w, Vector2(0, -15), cam2)
	check(cam2.current_shake() == 0.0, "with shake off the camera stays still")
	CombatFeedback.shake_enabled = true
	await teardown(w)


func test_loot_table() -> void:
	var found := false
	for e in LootTable.CRATE:
		if e.id == &"frag":
			found = true
			check(int(e.weight) == 6, "frag sits in the crate table at weight 6")
	check(found, "frag is in the crate loot table")


# --- Grenade.advance, the shared flight step (#638) -----------------------------------

func test_advance() -> void:
	var w := make_world()
	add_box(w, Rect2(0, -100, 20, 100), Layers.WORLD) # a wall at x 0..20, standing on the floor
	await frames(2)
	var space := w.get_world_2d().direct_space_state
	var grav := 600.0

	# Free space: semi-implicit Euler. Gravity is added to the velocity first, then the point moves by the NEW velocity.
	var free := Grenade.advance(space, Vector2(-200, -200), Vector2(100, -50), grav, DT)
	var want_v := Vector2(100, -50 + grav * DT)
	check((free[1] as Vector2).is_equal_approx(want_v), "free flight: vy gains g*dt, vx is untouched (%s)" % free[1])
	check((free[0] as Vector2).is_equal_approx(Vector2(-200, -200) + want_v * DT), "free flight: moves by the updated velocity * dt (%s)" % free[0])
	check(not (free[0] as Vector2).is_equal_approx(Vector2(-200, -200) + Vector2(100, -50) * DT), "free flight: the old-velocity position would differ, so the order is observable")

	# Floor at MAX_SPEED with a typical physics delta: reflect the normal part scaled by RESTITUTION, stay SKIN off, no tunnelling.
	var down := Vector2(0, Grenade.MAX_SPEED)
	var hit := Grenade.advance(space, Vector2(-100, -1), down, grav, DT)
	var vy_in := Grenade.MAX_SPEED + grav * DT
	check(is_equal_approx((hit[1] as Vector2).y, -Grenade.RESTITUTION * vy_in), "floor: normal speed %.1f leaves scaled by RESTITUTION (got %.2f)" % [vy_in, (hit[1] as Vector2).y])
	check(is_equal_approx((hit[0] as Vector2).y, -Grenade.SKIN), "floor: rests exactly SKIN above the surface (y %.3f)" % (hit[0] as Vector2).y)
	check(is_equal_approx((hit[1] as Vector2).x, 0.0) and is_equal_approx((hit[0] as Vector2).x, -100.0), "floor: a vertical drop gains no sideways motion")
	var slide := Grenade.advance(space, Vector2(-100, -1), Vector2(80, Grenade.MAX_SPEED), grav, DT)
	check(is_equal_approx((slide[1] as Vector2).x, 80.0), "floor: the tangential component is kept at full speed (%.2f)" % (slide[1] as Vector2).x)
	var tunnelled := false
	for i in 40: # start heights 0.2..8 px above the floor, the far end beyond one step's reach (7.2 px)
		var r := Grenade.advance(space, Vector2(-100, -float(i + 1) * 0.2), down, grav, DT)
		if (r[0] as Vector2).y >= 0.0: # ended on or below the surface
			tunnelled = true
	check(not tunnelled, "floor: no start height within a step's reach lets it pass through at MAX_SPEED")

	# Wall: the horizontal normal part flips and is scaled by RESTITUTION too; the vertical part (plus gravity) is kept.
	var wall := Grenade.advance(space, Vector2(-1, -50), Vector2(Grenade.MAX_SPEED, 30), grav, DT)
	check(is_equal_approx((wall[1] as Vector2).x, -Grenade.RESTITUTION * Grenade.MAX_SPEED), "wall: vx reflects scaled by RESTITUTION (%.2f)" % (wall[1] as Vector2).x)
	check(is_equal_approx((wall[1] as Vector2).y, 30.0 + grav * DT), "wall: vy keeps its value, gravity included (%.2f)" % (wall[1] as Vector2).y)
	check(is_equal_approx((wall[0] as Vector2).x, -Grenade.SKIN), "wall: rests SKIN off the face (x %.3f)" % (wall[0] as Vector2).x)

	# Pure function: same inputs, same outputs, for a hit and a miss.
	for case in [[Vector2(-100, -1), down], [Vector2(-200, -200), Vector2(100, -50)]]:
		var a := Grenade.advance(space, case[0], case[1], grav, DT)
		var b := Grenade.advance(space, case[0], case[1], grav, DT)
		check(a[0] == b[0] and a[1] == b[1], "identical inputs give identical results (%s)" % [a])
	await teardown(w)
