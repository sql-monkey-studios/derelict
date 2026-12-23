extends SceneTree
## Headless Player tests against a real Level. Run: godot --headless --path . -s tests/test_player.gd
## Players run under the real physics loop (await physics_frame); inputs go through the Input singleton.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const MAIN_SCENE := preload("res://scenes/main.tscn")
const T := Level.TILE
const LADDER_COL := 96 # ground-storey ladder, rows 44..65; floor top at row 66

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_debug_weight_keys_gated()
	await test_debug_raid_keys_gated()
	await test_hud_hides_debug_readouts()
	await test_collider_is_per_instance()
	await test_embed_helper_detects_overlap()
	await test_layers_from_constants()
	await test_ladder_grab_needs_headroom()
	await test_crouched_ladder_top_climbs_down()
	await test_ladder_snap_respects_collision()
	await test_auto_reload_after_last_round()
	await test_buffered_jump_is_full_jump()
	await test_buffered_ladder_jump()
	await test_stale_ladder_press_ignored()
	await test_down_onto_ladder_top_grabs()
	await test_one_press_one_jump()
	await test_shot_from_inside_hits()
	await test_dummy_stands_on_platform()
	await test_camera_follows_on_physics_tick()
	await test_stashed_gun_keeps_magazine()
	print("player tests: %d checks, %d failed" % [_checks, _failures])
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


func action_event(action: String) -> InputEventAction:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = true
	return e


## Real Level + one Player standing at (x, feet y). Returns {root, level, player}.
func make_world(x: float, y: float) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	var player: Player = PLAYER_SCENE.instantiate()
	player.level_path = NodePath("../Level")
	root_node.add_child(level)
	root_node.add_child(player)
	root.add_child(root_node)
	player.global_position = Vector2(x, y)
	return {"root": root_node, "level": level, "player": player}


func teardown(w: Dictionary) -> void:
	Input.action_release("move_up")
	Input.action_release("move_down")
	Input.action_release("fire")
	Input.action_release("jump")
	root.get_node("/root/Debug").enabled = OS.is_debug_build()
	w.root.queue_free()


## True when the player's live collider overlaps any solid world tile or body. The query shape is
## shrunk 1px so the physics safe-margin skin (a resting player sits ~0.1px into the floor) is not an overlap.
func embedded(p: Player) -> bool:
	var collider: CollisionShape2D = p.get_node("CollisionShape2D")
	var q := PhysicsShapeQueryParameters2D.new()
	var probe := (collider.shape as RectangleShape2D).duplicate() as RectangleShape2D
	probe.size -= Vector2(1, 1)
	q.shape = probe
	q.transform = p.global_transform * Transform2D(0.0, collider.position)
	q.collision_mask = Layers.WORLD
	q.exclude = [p.get_rid()]
	return not p.get_world_2d().direct_space_state.intersect_shape(q, 1).is_empty()


func test_embed_helper_detects_overlap() -> void:
	var w := make_world(6 * T + 8, 66 * T + 8) # feet inside the floor row
	var p: Player = w.player
	p.set_physics_process(false) # keep it from depenetrating before the query
	await frames(1)
	check(embedded(p), "embed helper reports a player with its feet inside a solid tile")
	teardown(w)
	await frames(1)


func test_layers_from_constants() -> void:
	var p: Player = PLAYER_SCENE.instantiate()
	root.add_child(p)
	check(p.collision_layer == Layers.PLAYER, "player layer comes from Layers.PLAYER")
	check(p.collision_mask == (Layers.WORLD | Layers.PLATFORM), "player mask is world + platforms")
	p.queue_free()
	await frames(1)


func test_crouched_ladder_top_climbs_down() -> void:
	var w := make_world(96 * T + 8, 44 * T - 1)
	var p: Player = w.player
	w.level.set_cell(Vector2i(96, 42), 0, Level.T_SOLID)
	await frames(3)
	p.global_position = Vector2(96 * T + 8, 44 * T - 1)
	p.velocity = Vector2.ZERO
	p._set_crouch(true)
	await frames(4)
	check(p.crouching and not p.on_ladder, "control: crouched at the ladder top under a ceiling, not yet on the ladder")
	Input.action_press("move_down")
	await frames(20)
	check(p.on_ladder, "S at a crouched ladder top under a low ceiling grabs the ladder")
	check(p.global_position.y > 44 * T, "player climbed down past the ladder top")
	check(not p.crouching, "player stands up on the ladder")
	check(not embedded(p), "player is not embedded after climbing down")
	Input.action_release("move_down")
	teardown(w)
	await frames(1)


func test_debug_weight_keys_gated() -> void:
	var w := make_world(6 * T + 8, 66 * T)
	var p: Player = w.player
	root.get_node("/root/Debug").enabled = false
	p._unhandled_input(action_event("weight_up"))
	check(p.weight == 0.0, "weight_up is inert when the debug gate is off")
	root.get_node("/root/Debug").enabled = true
	p._unhandled_input(action_event("weight_up"))
	check(p.weight > 0.0, "weight_up works when the debug gate is on")
	for i in 20:
		p._unhandled_input(action_event("weight_up"))
	check(is_equal_approx(p.weight, 1.5), "weight_up runs past the limit and stops at 1.5 (%.2f)" % p.weight)
	p._unhandled_input(action_event("weight_down"))
	check(is_equal_approx(p.weight, 1.4), "weight_down steps back from there (%.2f)" % p.weight)
	root.get_node("/root/Debug").enabled = false
	var before := p.weight
	p._unhandled_input(action_event("weight_down"))
	check(p.weight == before, "weight_down is inert when the debug gate is off")
	teardown(w)
	await frames(1)


func test_debug_raid_keys_gated() -> void:
	var w := make_world(6 * T + 8, 66 * T)
	var raid := Raid.new()
	raid.level_path = NodePath("../Level")
	raid.player_path = NodePath("../Player")
	w.root.add_child(raid)
	var p: Player = w.player
	root.get_node("/root/Debug").enabled = false
	raid._unhandled_input(action_event("debug_damage"))
	raid._unhandled_input(action_event("debug_short_timer"))
	check(p.hp == p.max_hp, "debug hurt key is inert when the gate is off")
	check(raid.time_left > raid.debug_short_time, "debug short-timer key is inert when the gate is off")
	root.get_node("/root/Debug").enabled = true
	raid._unhandled_input(action_event("debug_damage"))
	check(p.hp < p.max_hp, "debug hurt key works when the gate is on")
	raid._unhandled_input(action_event("debug_short_timer"))
	check(raid.time_left <= raid.debug_short_time, "debug short-timer key works when the gate is on")
	teardown(w)
	await frames(1)


func test_hud_hides_debug_readouts() -> void:
	var main: Node = MAIN_SCENE.instantiate()
	root.add_child(main)
	await frames(2)
	var hud: CanvasLayer = main.get_node("HUD")
	var dbg: Label = hud._debug_label
	root.get_node("/root/Debug").enabled = false
	hud._process(0.0)
	check(not dbg.visible and dbg.text == "", "HUD hides every dev readout with the gate off")
	root.get_node("/root/Debug").enabled = true
	hud._process(0.0)
	check(dbg.visible == OS.is_debug_build(), "HUD dev readout follows the build flavour with the gate on")
	if OS.is_debug_build():
		check(dbg.text.contains("A / D run") and dbg.text.contains("jump x") and dbg.text.contains("debug:"), "HUD shows hints and the weight readout with the gate on")
	root.get_node("/root/Debug").enabled = OS.is_debug_build()
	main.queue_free()
	await frames(1)


func test_collider_is_per_instance() -> void:
	var w := make_world(6 * T + 8, 66 * T)
	var a: Player = w.player
	var b: Player = PLAYER_SCENE.instantiate()
	b.level_path = NodePath("../Level")
	w.root.add_child(b)
	b.global_position = Vector2(30 * T, 3 * T) # mid-air for the whole test, so it cannot crouch
	var shape_a: RectangleShape2D = a.get_node("CollisionShape2D").shape
	var shape_b: RectangleShape2D = b.get_node("CollisionShape2D").shape
	shape_a.size = Vector2(4, 4)
	check(shape_b.size == Player.STAND_SIZE, "resizing one player's shape leaves another's untouched")
	shape_a.size = Player.STAND_SIZE
	await frames(5) # a settles on the floor
	Input.action_press("move_down")
	await frames(3)
	check(a.crouching, "grounded player crouches")
	check(not b.crouching, "airborne player does not crouch")
	check(shape_a.size == Player.CROUCH_SIZE and shape_b.size == Player.STAND_SIZE, "crouching one player does not shrink another's collider")
	teardown(w)
	await frames(1)


## Crouches on the foot of the ground-storey ladder, then holds W. Returns the player (world in meta "w").
func crouch_then_climb(ceiling: bool) -> Dictionary:
	var w := make_world(LADDER_COL * T + 8, 66 * T)
	var p: Player = w.player
	if ceiling:
		# Replace the ladder cell two rows up with solid: a crouched player fits under it, a standing one does not.
		w.level.set_cell(Vector2i(LADDER_COL, 64), 0, Level.T_SOLID)
	await frames(3)
	Input.action_press("move_down")
	await frames(3)
	Input.action_release("move_down")
	Input.action_press("move_up")
	await frames(3)
	return w


func test_ladder_grab_needs_headroom() -> void:
	var w := await crouch_then_climb(false)
	check(w.player.on_ladder, "control: crouched player with headroom grabs the ladder")
	teardown(w)
	await frames(1)
	w = await crouch_then_climb(true)
	var p: Player = w.player
	check(p.crouching, "crouched player under a ceiling stays crouched")
	check(not p.on_ladder, "no ladder grab into a ceiling")
	check(not embedded(p), "player is not embedded in the ceiling")
	teardown(w)
	await frames(1)


func test_ladder_snap_respects_collision() -> void:
	var cx := LADDER_COL * T + 8.0
	var w := make_world(cx - 6.0, 66 * T) # inside the ladder column, off its centre line
	# A thin wall just right of the player (1px gap) that the snap to the ladder centre would cross.
	var wall := StaticBody2D.new()
	wall.collision_layer = Layers.WORLD
	var shape := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = Vector2(4, 300)
	shape.shape = rect
	wall.add_child(shape)
	w.root.add_child(wall)
	wall.global_position = Vector2(cx + 3.0, 66 * T - 100.0)
	var p: Player = w.player
	await frames(3)
	Input.action_press("move_up")
	await frames(8)
	check(p.on_ladder, "player grabbed the ladder")
	check(p.global_position.x < cx - 0.5, "ladder snap stops at the wall instead of crossing it")
	check(not embedded(p), "ladder snap does not embed the player in the wall")
	teardown(w)
	await frames(1)


func test_auto_reload_after_last_round() -> void:
	var w := make_world(6 * T + 8, 66 * T)
	var p: Player = w.player
	await frames(2)
	p.ammo = 1
	Input.action_press("fire")
	await frames(1)
	Input.action_release("fire")
	check(p.ammo == 0, "last round was fired")
	check(p.reloading, "magazine starts reloading as soon as it empties, without another trigger pull")
	await frames(int(p.gun.reload_time * 60.0) + 6)
	check(not p.reloading and p.ammo == p.gun.magazine_size, "reload completes and refills the magazine")
	teardown(w)
	await frames(1)


# --- #13 movement/shooting polish -------------------------------------------

## Rise (px) of a jump measured over 70 frames. mode "held": jump held from the ground; "cut": released 2 frames
## after take-off; "buffered": dropped from 3 tiles up, pressed 2 frames before landing and released a frame later.
func jump_rise(mode: String) -> float:
	var floor_y := 66.0 * T
	var w := make_world(6 * T + 8, floor_y - (3.0 * T if mode == "buffered" else 0.0))
	var p: Player = w.player
	var top := p.global_position.y
	if mode == "buffered":
		while p.global_position.y < floor_y - 12.0:
			await frames(1)
		Input.action_press("jump")
		await frames(1)
		Input.action_release("jump")
		top = floor_y - 12.0
		await frames(1)
	else:
		await frames(3)
		Input.action_press("jump")
		if mode == "cut":
			await frames(2)
			Input.action_release("jump")
	for i in 70:
		await frames(1)
		top = minf(top, p.global_position.y)
	teardown(w)
	await frames(1)
	return floor_y - top


func test_buffered_jump_is_full_jump() -> void:
	var held := await jump_rise("held")
	var cut := await jump_rise("cut")
	var buffered := await jump_rise("buffered")
	# 76.9 px is the empty-bag rise test_level.gd measures for the current jump tunables (#58).
	check(absf(held - 76.9) < 2.0, "control A: held jump rises ~76.9 px, as test_level measures (got %.1f)" % held)
	check(cut < held - 15.0, "control B: a jump released 2 frames after take-off is cut (%.1f vs %.1f)" % [cut, held])
	check(absf(buffered - held) < 2.0, "a jump buffered then released before landing is a full jump (%.1f vs %.1f)" % [buffered, held])
	check(buffered > cut + 15.0, "buffered released jump is clearly above the cut jump (%.1f vs %.1f)" % [buffered, cut])


## Falling in the ladder column with no input (row 48), Space pressed, then move_up held `gap` frames later.
## Returns {w, jumped, grabbed, on_ladder}: jumped = a ladder jump (off the ladder, rising) was seen within 3 frames.
func ladder_press(gap: int) -> Dictionary:
	var w := make_world(LADDER_COL * T + 8, 48.0 * T)
	var p: Player = w.player
	await frames(8)
	Input.action_press("jump")
	await frames(1)
	Input.action_release("jump")
	await frames(gap - 1)
	Input.action_press("move_up")
	var jumped := false
	var grabbed := false
	for i in 3:
		await frames(1)
		grabbed = grabbed or p.on_ladder
		jumped = jumped or (not p.on_ladder and p.velocity.y < 0.0)
	return {"w": w, "jumped": jumped, "grabbed": grabbed, "on_ladder": p.on_ladder}


func test_buffered_ladder_jump() -> void:
	var r := await ladder_press(2)
	check(r.grabbed and r.jumped, "Space pressed just before grabbing a ladder jumps off it at once")
	teardown(r.w)
	await frames(1)


func test_stale_ladder_press_ignored() -> void:
	var r := await ladder_press(10)
	check(r.grabbed and not r.jumped and r.on_ladder, "a Space press older than the buffer is ignored on the ladder")
	teardown(r.w)
	await frames(1)


## Space tapped in the air, then landing on the ladder top holding S: the S grab clears the press, so it climbs down.
func test_down_onto_ladder_top_grabs() -> void:
	var top_y := 44.0 * T
	var w := make_world(LADDER_COL * T + 8, top_y - 2.0 * T)
	var p: Player = w.player
	Input.action_press("move_down")
	while p.global_position.y < top_y - 10.0:
		await frames(1)
	Input.action_press("jump")
	await frames(1)
	Input.action_release("jump")
	var grabbed := false
	var thrown := false
	for i in 12:
		await frames(1)
		grabbed = grabbed or p.on_ladder
		thrown = thrown or (grabbed and not p.on_ladder and p.velocity.y < 0.0)
	check(grabbed and not thrown and p.on_ladder, "S onto a ladder top grabs it; a Space tapped before landing does not throw you off")
	teardown(w)
	await frames(1)

func test_one_press_one_jump() -> void:
	var w := make_world(LADDER_COL * T + 8, 66.0 * T)
	var p: Player = w.player
	await frames(3)
	Input.action_press("jump")
	await frames(1)
	Input.action_release("jump")
	await frames(1)
	Input.action_press("move_up")
	var grabbed_at := -1
	for i in 6:
		await frames(1)
		if p.on_ladder:
			grabbed_at = i
			break
	check(grabbed_at >= 0, "the rising player grabs the ladder after the ground jump")
	var stayed := true
	for i in 5:
		await frames(1)
		stayed = stayed and p.on_ladder
	check(stayed, "the press that made the ground jump does not also jump off the ladder")
	teardown(w)
	await frames(1)


## A Dummy with feet at (dummy_x, floor); a bullet fired from player's shoulder along +x. Returns the dummy's hp lost.
func shot_damage(dummy_x: float) -> float:
	var w := make_world(6 * T + 8, 66.0 * T)
	var p: Player = w.player
	var d: Dummy = preload("res://scenes/dummy.tscn").instantiate()
	w.root.add_child(d)
	d.global_position = Vector2(dummy_x, 66.0 * T)
	await frames(2)
	var b := Projectile.new()
	var shoulder := p.global_position + p.shoulder_local()
	b.setup(shoulder, shoulder + Vector2(15, 0), Vector2.RIGHT * 900.0, 10.0, [p.get_rid()])
	b.shooter = p
	w.root.add_child(b)
	await frames(8)
	var lost := d.max_hp - d.hp
	teardown(w)
	await frames(1)
	return lost


func test_shot_from_inside_hits() -> void:
	var inside := await shot_damage(6 * T + 8)
	check(is_equal_approx(inside, 10.0), "a shot fired from inside a dummy hits it (lost %.1f)" % inside)
	var far := await shot_damage(6 * T + 8 + 64)
	check(is_equal_approx(far, 10.0), "control: a dummy in the line of fire is still hit (lost %.1f)" % far)


func test_dummy_stands_on_platform() -> void:
	var w := make_world(30 * T, 66.0 * T)
	var d: Dummy = preload("res://scenes/dummy.tscn").instantiate()
	w.root.add_child(d)
	d.global_position = Vector2(14 * T + 8, 19.0 * T - 2.0)
	await frames(30)
	check(d.is_on_floor(), "a dummy on a one-way platform is on the floor")
	check(absf(d.global_position.y - 19.0 * T) <= 1.0, "dummy feet rest on the platform top (y %.1f)" % d.global_position.y)
	teardown(w)
	await frames(1)


func test_camera_follows_on_physics_tick() -> void:
	var w := make_world(6 * T + 8, 66.0 * T)
	var cam := GameCamera.new()
	cam.target_path = NodePath("../Player")
	w.root.add_child(cam)
	await frames(3)
	check(cam.process_callback == Camera2D.CAMERA2D_PROCESS_PHYSICS, "camera updates on the physics tick")
	cam.set_physics_process(false)
	var before := cam.global_position.x
	w.player.global_position.x += 100.0
	for i in 5:
		await process_frame
	check(absf(cam.global_position.x - before) < 0.01, "camera does not follow from the idle process callback")
	cam.set_physics_process(true)
	await frames(2)
	check(cam.global_position.x > before + 1.0, "camera follows on physics frames")
	teardown(w)
	await frames(1)


## Owner request on #11: a gun item keeps its magazine count. Stash a half-empty pistol in a crate and take it
## back: the magazine must not refill.
func test_stashed_gun_keeps_magazine() -> void:
	var w := make_world(6 * T + 8, 66 * T)
	var p: Player = w.player
	var bag := Inventory.new()
	var crate := Inventory.new(4, 4)
	var pistol := ItemStack.new(ItemRegistry.get_def(&"pistol"))
	bag.auto_place(pistol)
	p.inventory = bag
	bag.changed.connect(func() -> void: p.sync_guns(Main.carried_guns(bag))) # what Main wires up in a raid
	p.equip(Main.carried_guns(bag))
	await frames(1)
	check(p.gun != null and p.gun.id == &"pistol", "pistol equipped from the bag")
	var full := p.gun.magazine_size
	check(p.ammo == full, "a never-fired gun item starts with a full magazine")
	p.ammo = 3
	crate.auto_place(pistol) # stash it in the crate
	check(p.gun == null, "stashed pistol is no longer equipped")
	check(pistol.mag == 3, "the gun item remembers its magazine (3)")
	bag.auto_place(pistol) # pick it back up
	check(p.gun != null and p.gun.id == &"pistol", "picked-up pistol is equipped again")
	check(p.ammo == 3, "picking the gun back up does not refill the magazine (got %d of %d)" % [p.ammo, full])
	teardown(w)
	await frames(1)
