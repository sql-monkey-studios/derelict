extends SceneTree
## Headless tests for ladder camping (#775) against a real Level (the ground-storey ladder in column 96) and real
## Players. Run: godot --headless --path . -s tests/test_ladder_cheese.gd. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const MOB_SCENE := preload("res://scenes/mob.tscn")
const CRAWLER_SCENE := preload("res://scenes/crawler.tscn")
const BRUTE_SCENE := preload("res://scenes/brute.tscn")
const CAPTAIN_SCENE := preload("res://scenes/captain.tscn")
const SCAV_SCENE := preload("res://scenes/scavenger.tscn")
const SPITTER_SCENE := preload("res://scenes/spitter.tscn")
const TILE := 16
const GROUND := 66 # ground storey floor row (feet y = 1056)
const LADDER := 96 # the column of the ground storey's ladder
const HIGH := 64.0 # feet this far up the ladder are out of every melee reach
const LOW := 8.0 # and this far up are within every one

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	for kind: Array in [["crawler", CRAWLER_SCENE], ["brute", BRUTE_SCENE], ["captain", CAPTAIN_SCENE]]:
		await test_shrugs_a_ladder_player_out_of_reach(kind[0], kind[1])
		await test_hurt_from_the_ground_and_from_within_reach(kind[0], kind[1])
		await test_walks_back_to_its_start(kind[0], kind[1])
	for kind: Array in [["crawler", CRAWLER_SCENE], ["brute", BRUTE_SCENE], ["captain", CAPTAIN_SCENE]]:
		await test_no_safe_height_within_reach(kind[0], kind[1])
	await test_targets_a_second_grounded_player(CRAWLER_SCENE)
	for kind: Array in [["crawler", CRAWLER_SCENE], ["brute", BRUTE_SCENE], ["captain", CAPTAIN_SCENE]]:
		await test_hopping_off_the_ladder_is_still_camping(kind[0], kind[1])
	await test_reachable_again_once_on_a_floor()
	await test_server_avatar_hop_is_still_camping()
	await test_captain_swipes_a_camper_off_the_ladder()
	for swarm: bool in [false, true]:
		await test_every_height_within_reach_is_bitten(swarm)
	await test_shrugged_hits_do_not_restart_a_walk_home()
	for kind: Array in [["brute", BRUTE_SCENE], ["captain", CAPTAIN_SCENE]]:
		await test_shrugged_hits_do_not_shield_a_teammate(kind[0], kind[1])
	await test_a_thrown_grenade_from_a_ladder_is_shrugged()
	await test_a_shrugged_hit_sends_a_patrolling_mob_home()
	await test_crawler_hops_a_step_on_the_way_home()
	await test_gives_up_when_it_cannot_get_home()
	await test_gives_up_a_walk_home_that_gets_nowhere()
	await test_brute_does_not_charge_what_it_cannot_hit()
	await test_no_marker_for_a_shrugged_hit()
	await test_ranged_mobs_are_unaffected()
	for kind: Array in [["gunner", MOB_SCENE], ["scavenger", SCAV_SCENE], ["spitter", SPITTER_SCENE]]:
		await test_hits_the_shoulder_when_the_centre_is_hidden(kind[0], kind[1])
	print("ladder cheese tests: %d checks, %d failed" % [_checks, _failures])
	Sfx.sink = null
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


func feet_on(tile_x: int, floor_row: int = GROUND) -> Vector2:
	return Vector2(tile_x * TILE + 8, floor_row * TILE)


func make_world() -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	root.add_child(root_node)
	return {"root": root_node, "level": level}


func add_player(w: Dictionary, at: Vector2) -> Player:
	var p: Player = PLAYER_SCENE.instantiate()
	p.level_path = NodePath("../Level")
	w.root.add_child(p)
	p.global_position = at
	return p


func spawn_mob(w: Dictionary, scene: PackedScene, feet: Vector2) -> Mob:
	var m: Mob = scene.instantiate()
	w.root.add_child(m)
	m.global_position = feet
	return m


## Grabs the ladder with the real input, then puts the player `up` px above the floor; the ladder physics holds it there.
func climb(p: Player, up: float) -> void:
	Input.action_press(&"move_up")
	await frames(3)
	Input.action_release(&"move_up")
	p.global_position = feet_on(LADDER) - Vector2(0, up)
	await frames(3)


## A solid (world-layer) box, like a solid tile.
func add_solid(w: Dictionary, rect: Rect2) -> void:
	var body := StaticBody2D.new()
	body.collision_layer = Layers.WORLD
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = rect.size
	shape.shape = box
	body.add_child(shape)
	w.root.add_child(body)
	body.global_position = rect.get_center()


func teardown(w: Dictionary) -> void:
	var r: Node = w.root
	root.remove_child(r)
	r.free()
	Sfx.sink = null
	await frames(1)


func record() -> Array:
	var sink: Array = []
	Sfx.sink = sink
	return sink


## A mob that has stood on `home` (its starting spot), then been moved to `at` and put in a fight with `p`.
func fighting_away_from_home(w: Dictionary, scene: PackedScene, home: Vector2, at: Vector2, p: Player) -> Mob:
	var m := spawn_mob(w, scene, home)
	await frames(5)
	m.global_position = at
	m.add_target(p)
	m.state = Mob.State.FIGHT
	return m


func test_shrugs_a_ladder_player_out_of_reach(kind: String, scene: PackedScene) -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	check(p.on_ladder, "%s fixture: the player holds the ladder out of reach" % kind)
	var m := spawn_mob(w, scene, feet_on(100))
	m.add_target(p)
	await frames(60)
	check(m.state == Mob.State.PATROL, "%s does not notice an out-of-reach ladder player (%s)" % [kind, Mob.State.keys()[m.state]])
	var sink := record()
	var hp := m.hp
	m.take_damage(20.0, Vector2.RIGHT, m.damage_center(), p) # bullets and melee
	m.take_blast_damage(20.0, Vector2.RIGHT, m.damage_center(), p)
	var g := Grenade.new()
	g.thrower = p
	w.root.add_child(g)
	g.global_position = m.damage_center()
	Grenade.explode(w.root, m.damage_center(), null, g)
	g.queue_free()
	check(m.hp == hp, "%s takes no damage from it, by hit or blast (hp %.1f of %.1f)" % [kind, m.hp, hp])
	check(m.state == Mob.State.PATROL, "%s does not turn to fight from those hits (%s)" % [kind, Mob.State.keys()[m.state]])
	check(sink.any(func(e: Dictionary) -> bool: return e.name == &"impact_wall"), "%s: a shrugged hit sounds like a wall" % kind)
	check(not sink.any(func(e: Dictionary) -> bool: return e.name == &"hit_dummy"), "%s: and not like a hit" % kind)
	await teardown(w)


func test_hurt_from_the_ground_and_from_within_reach(kind: String, scene: PackedScene) -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	var m := spawn_mob(w, scene, feet_on(104))
	await frames(5)
	var hp := m.hp
	m.take_damage(10.0, Vector2.RIGHT, m.damage_center(), p)
	check(m.hp < hp, "%s is hurt by a grounded player" % kind)
	await climb(p, LOW)
	check(p.on_ladder, "%s fixture: low on the ladder" % kind)
	hp = m.hp
	m.take_damage(10.0, Vector2.RIGHT, m.damage_center(), p)
	check(m.hp < hp, "%s is hurt by a ladder player within reach" % kind)
	await teardown(w)


func test_walks_back_to_its_start(kind: String, scene: PackedScene) -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	var home := feet_on(108)
	var m := await fighting_away_from_home(w, scene, home, feet_on(99), p)
	await frames(30)
	check(m.state == Mob.State.FIGHT, "%s keeps fighting for a moment (%s)" % [kind, Mob.State.keys()[m.state]])
	var left := false
	for i in 900:
		await frames(1)
		left = left or m.state == Mob.State.PATROL
		if left and i % 20 == 0:
			m.hear(p.global_position) # noise does not stop it going home
		if left and absf(m.global_position.x - home.x) < 3.0:
			break
	check(left, "%s gives the ladder player up" % kind)
	check(absf(m.global_position.x - home.x) < 3.0, "%s walks back to its start (x %.0f, home %.0f)" % [kind, m.global_position.x, home.x])
	check(m.state == Mob.State.PATROL, "%s patrols there, not flipping back to the fight (%s)" % [kind, Mob.State.keys()[m.state]])
	await frames(5)
	m.hear(p.global_position)
	check(m.state == Mob.State.ALERT, "%s hears again once home" % kind)
	await teardown(w)


func test_targets_a_second_grounded_player(scene: PackedScene) -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	var m := await fighting_away_from_home(w, scene, feet_on(104), feet_on(99), p)
	var other := add_player(w, feet_on(105))
	m.add_target(other)
	await frames(90)
	check(m.target == other, "a second, grounded player is targeted instead")
	check(m.state == Mob.State.FIGHT, "and the fight goes on (%s)" % Mob.State.keys()[m.state])
	await teardown(w)


func test_a_shrugged_hit_sends_a_patrolling_mob_home() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	var home := feet_on(106)
	var m := spawn_mob(w, CRAWLER_SCENE, home)
	await frames(5)
	m.global_position = feet_on(100)
	m.take_damage(10.0, Vector2.RIGHT, m.damage_center(), p)
	var closest := INF
	for i in 300:
		await frames(1)
		closest = minf(closest, absf(m.global_position.x - home.x))
	check(closest < 3.0, "a shrugged hit sends a patrolling mob home (got within %.0f px)" % closest)
	await teardown(w)


func test_crawler_hops_a_step_on_the_way_home() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	add_solid(w, Rect2(104 * TILE, (GROUND - 1) * TILE, 6 * TILE, TILE))
	var home := feet_on(107, GROUND - 1)
	var m := await fighting_away_from_home(w, CRAWLER_SCENE, home, feet_on(100), p)
	for i in 400:
		await frames(1)
		if m.global_position.distance_to(home) < 3.0:
			break
	check(m.global_position.distance_to(home) < 3.0, "a crawler hops a 1-tile step to get home (at %s)" % m.global_position)
	await teardown(w)


func test_gives_up_when_it_cannot_get_home() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	var m := spawn_mob(w, BRUTE_SCENE, feet_on(108))
	await frames(5)
	add_solid(w, Rect2(104 * TILE, (GROUND - 4) * TILE, TILE, 4 * TILE))
	m.global_position = feet_on(100)
	m.add_target(p)
	m.state = Mob.State.FIGHT
	await frames(420)
	check(m.state == Mob.State.PATROL and m.global_position.x < 104 * TILE, "walled off from home, it patrols where it is")
	m.hear(p.global_position)
	check(m.state == Mob.State.ALERT, "and hears again, having given up")
	await teardown(w)


## Home is straight above a 1-tile step it may not hop (no speed to clear it): it must not hop there for ever.
func test_gives_up_a_walk_home_that_gets_nowhere() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	add_solid(w, Rect2(104 * TILE, (GROUND - 1) * TILE, 6 * TILE, TILE))
	var home := feet_on(107, GROUND - 1)
	var m := await fighting_away_from_home(w, CRAWLER_SCENE, home, feet_on(100), p) as Crawler
	m.step_jump_speed = 0.0
	await frames(600)
	check(m.state == Mob.State.PATROL and m.global_position.x < 104 * TILE, "stuck on the way, it patrols where it is")
	m.hear(p.global_position)
	check(m.state == Mob.State.ALERT, "and hears again after a stalled walk home")
	await teardown(w)


## A player on a ladder a brute's height up: near enough to count as its floor, too high for the charge to connect.
func test_brute_does_not_charge_what_it_cannot_hit() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, 35.0)
	var m := spawn_mob(w, BRUTE_SCENE, feet_on(102)) as Brute
	await frames(5)
	m.add_target(p)
	m.state = Mob.State.FIGHT
	var charged := false
	for i in 45:
		await frames(1)
		charged = charged or m.action != Brute.Action.IDLE
	check(p.on_ladder and not charged, "a brute does not wind up at a ladder player it cannot hit")
	await teardown(w)


## Jump off the ladder, fire while airborne, grab it again, for ever: the player never touched a floor, so it is all
## ladder camping.
func test_hopping_off_the_ladder_is_still_camping(kind: String, scene: PackedScene) -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	var home := feet_on(108)
	var m := await fighting_away_from_home(w, scene, home, feet_on(99), p)
	var grab_at := p.global_position.y - 4.0 # a little above where it jumped from, so the hops do not sink
	var hp := m.hp
	var hops := 0
	var airborne := 0
	var grounded := 0
	var left := false
	for i in 900:
		if p.on_ladder:
			Input.action_release(&"move_up")
			if i % 8 == 0:
				Input.action_press(&"jump")
				hops += 1
		else:
			Input.action_release(&"jump")
			airborne += 1
			if p.velocity.y > 0.0 and p.global_position.y >= grab_at:
				Input.action_press(&"move_up")
		await frames(1)
		grounded += 1 if p.is_on_floor() else 0
		m.take_damage(1.0, Vector2.RIGHT, m.damage_center(), p)
		left = left or m.state == Mob.State.PATROL
		if left and absf(m.global_position.x - home.x) < 3.0:
			break
	Input.action_release(&"jump")
	Input.action_release(&"move_up")
	check(hops >= 3 and airborne > 30 and grounded == 0, "%s fixture: hop cycles off the ladder (%d hops, %d airborne)" % [kind, hops, airborne])
	check(m.hp == hp, "%s takes no damage from a hopping ladder camper (hp %.1f of %.1f)" % [kind, m.hp, hp])
	check(left and absf(m.global_position.x - home.x) < 3.0, "%s still leaves for its start (x %.0f, home %.0f)" % [kind, m.global_position.x, home.x])
	await teardown(w)


## Off the ladder and down: camping ends on the floor, and an ordinary jump is never camping.
func test_reachable_again_once_on_a_floor() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	var m := spawn_mob(w, BRUTE_SCENE, feet_on(104))
	m.patrol_speed = 0.0
	await frames(5)
	await climb(p, HIGH)
	Input.action_press(&"jump")
	await frames(1)
	Input.action_release(&"jump")
	await frames(2)
	var hp := m.hp
	m.take_damage(10.0, Vector2.RIGHT, m.damage_center(), p)
	check(not p.on_ladder and not p.is_on_floor() and m.hp == hp, "a shot while falling from a ladder is shrugged")
	for i in 120:
		await frames(1)
		if p.is_on_floor():
			break
	m.take_damage(10.0, Vector2.RIGHT, m.damage_center(), p)
	check(p.is_on_floor() and m.hp < hp, "a player who drops to the floor is reachable at once")
	await frames(2)
	Input.action_press(&"jump")
	var highest := 0.0
	hp = m.hp
	for i in 60:
		await frames(1)
		var up := m.global_position.y - p.global_position.y
		if up > highest:
			highest = up
		if up >= m.melee_reach():
			m.take_damage(10.0, Vector2.RIGHT, m.damage_center(), p)
			break
	Input.action_release(&"jump")
	check(highest >= m.melee_reach() and m.hp < hp, "a jump from the floor above reach still hurts it (%.0f px up)" % highest)
	await teardown(w)


## Online the server is the authority: an avatar it steps from input frames is a camper until it lands.
func test_server_avatar_hop_is_still_camping() -> void:
	var w := make_world()
	var p: Player = PLAYER_SCENE.instantiate()
	p.net_role = Player.NetRole.SERVER
	p.level_path = NodePath("../Level")
	w.root.add_child(p)
	p.global_position = feet_on(LADDER)
	var m := spawn_mob(w, BRUTE_SCENE, feet_on(104))
	m.patrol_speed = 0.0
	var f := NetInput.new()
	var step := func(buttons: int, move_y: float, n: int) -> void:
		for i in n:
			await physics_frame
			f.buttons = buttons
			f.move_y = move_y
			p.step_movement(f, 1.0 / Engine.physics_ticks_per_second)
	await step.call(0, 0.0, 10)
	await step.call(NetInput.UP_HELD, -1.0, 3)
	p.global_position = feet_on(LADDER) - Vector2(0, HIGH)
	await step.call(0, 0.0, 3)
	check(p.on_ladder, "server fixture: the avatar holds the ladder out of reach")
	await step.call(NetInput.JUMP_HELD | NetInput.JUMP_PRESSED, 0.0, 1)
	await step.call(NetInput.JUMP_HELD, 0.0, 2)
	var hp := m.hp
	m.take_damage(10.0, Vector2.RIGHT, m.damage_center(), p)
	check(not p.on_ladder and not p.is_on_floor() and m.hp == hp, "server: a shot after hopping off is shrugged")
	await step.call(0, 0.0, 90)
	m.take_damage(10.0, Vector2.RIGHT, m.damage_center(), p)
	check(p.is_on_floor() and m.hp < hp, "server: the landed avatar is reachable again")
	await teardown(w)


## Hopping within a captain's height but past its swipe's straight-line range: the swipe still comes, as on the ladder.
func test_captain_swipes_a_camper_off_the_ladder() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	var m := spawn_mob(w, CAPTAIN_SCENE, feet_on(LADDER) - Vector2(20, 0)) as Captain
	m.patrol_speed = 0.0
	await frames(5)
	await climb(p, 29.0)
	Input.action_press(&"jump")
	await frames(1)
	Input.action_release(&"jump")
	await frames(1)
	p.set_physics_process(false) # hang it in the air, off the ladder
	p.global_position = feet_on(LADDER) - Vector2(0, 29)
	m.global_position = feet_on(LADDER) - Vector2(20, 0)
	m.add_target(p)
	m.state = Mob.State.FIGHT
	await frames(2)
	check(not p.on_ladder and m.action == Captain.Action.SWIPE, "a captain swipes a hopping ladder camper (%s)" % Captain.Action.keys()[m.action])
	await teardown(w)


## A 1 px sweep of ladder heights under the reach: the bite lands at every one of them.
func test_every_height_within_reach_is_bitten(swarm: bool) -> void:
	var kind := "swarm crawler" if swarm else "crawler"
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	var m: Crawler = CRAWLER_SCENE.instantiate()
	if swarm:
		m.make_swarm_member([])
	m.lunge_cooldown = 0.1
	w.root.add_child(m)
	m.global_position = feet_on(100)
	await frames(5)
	var missed: Array[int] = []
	for up in range(1, ceili(m.melee_reach())):
		m.state = Mob.State.PATROL
		await climb(p, float(up))
		p.hp = p.max_hp
		m.global_position = feet_on(98)
		m.add_target(p)
		m.state = Mob.State.FIGHT
		for i in 120:
			await frames(1)
			if p.hp < p.max_hp:
				break
		if p.hp >= p.max_hp or not p.on_ladder:
			missed.append(up)
	check(missed.is_empty(), "%s bites at every height under its %.0f px reach (missed %s)" % [kind, m.melee_reach(), missed])
	await teardown(w)


## A camper's shots at a mob already walking home must not restart the walk and with it the stall timer.
func test_shrugged_hits_do_not_restart_a_walk_home() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	add_solid(w, Rect2(104 * TILE, (GROUND - 1) * TILE, 6 * TILE, TILE))
	var home := feet_on(107, GROUND - 1)
	var m := await fighting_away_from_home(w, CRAWLER_SCENE, home, feet_on(100), p) as Crawler
	m.step_jump_speed = 0.0
	var heard := false
	for i in 600:
		if i % 20 == 0:
			m.take_damage(5.0, Vector2.RIGHT, m.damage_center(), p)
		await frames(1)
		m.hear(p.global_position)
		heard = m.state == Mob.State.ALERT
		if heard:
			break
	check(heard, "a stuck walk home stalls out despite a camper's shots, and it hears again")
	await teardown(w)


## Every ladder height at which a player's hits count is one at which the mob can hit them back.
func test_no_safe_height_within_reach(kind: String, scene: PackedScene) -> void:
	for part: float in [0.3, 0.65, 0.95]:
		var w := make_world()
		var p := add_player(w, feet_on(LADDER))
		await frames(5)
		var m := spawn_mob(w, scene, feet_on(101))
		await frames(5)
		var up := floorf(m.melee_reach() * part)
		await climb(p, up)
		m.add_target(p)
		m.state = Mob.State.FIGHT
		for i in 600:
			await frames(1)
			if p.hp < p.max_hp:
				break
		check(p.on_ladder and p.hp < p.max_hp, "%s hits a ladder player %.0f px up (reach %.0f)" % [kind, up, m.melee_reach()])
		await teardown(w)


## Player A keeps shooting from the ladder while B stands in view: the mob must still go for B.
func test_shrugged_hits_do_not_shield_a_teammate(kind: String, scene: PackedScene) -> void:
	var w := make_world()
	var a := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(a, HIGH)
	var m := spawn_mob(w, scene, feet_on(101))
	await frames(5)
	var b := add_player(w, feet_on(106))
	await frames(2)
	m.add_target(a)
	m.add_target(b)
	var fought := false
	for i in 300:
		if i % 10 == 0:
			m.take_damage(5.0, Vector2.RIGHT, m.damage_center(), a)
		await frames(1)
		fought = fought or (m.state == Mob.State.FIGHT and m.target == b)
		if fought:
			break
	check(fought, "%s fights the grounded teammate despite the ladder player's shots (%s)" % [kind, Mob.State.keys()[m.state]])
	await teardown(w)


## The real throw: Player.throw_grenade names itself the thrower, so a ladder camper's grenade does nothing.
func test_a_thrown_grenade_from_a_ladder_is_shrugged() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	p.inventory = Inventory.new(6, 6)
	p.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"frag"), 1))
	await climb(p, HIGH)
	var m := spawn_mob(w, BRUTE_SCENE, feet_on(101))
	m.patrol_speed = 0.0
	await frames(5)
	p.aim_angle = 0.0
	var g := p.throw_grenade()
	check(g != null, "fixture: a grenade is thrown from the ladder")
	if g != null:
		var hp := m.hp
		g.set_physics_process(false)
		g.global_position = m.damage_center()
		Grenade.explode(w.root, m.damage_center(), null, g)
		check(m.hp == hp, "a brute takes nothing from a ladder camper's thrown grenade (hp %.1f of %.1f)" % [m.hp, hp])
		g.queue_free()
	await teardown(w)


func test_no_marker_for_a_shrugged_hit() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	var m := spawn_mob(w, CRAWLER_SCENE, feet_on(100))
	m.patrol_speed = 0.0
	await frames(5)
	CombatFeedback.reset()
	CombatFeedback.on_hit(m, m.damage_center(), 10.0, false, p)
	check(not CombatFeedback.hit_marker_active(), "no hit marker for a shrugged hit")
	var b := Projectile.new() # a real bullet: the online server turns `ended` into the client's hit event
	b.shooter = p
	var ends: Array = []
	b.ended.connect(func(hit: bool) -> void: ends.append(hit))
	var from := p.global_position + p.shoulder_local()
	var dir := from.direction_to(m.damage_center())
	b.setup(from, from + dir * 12.0, dir * 500.0, 10.0, [p.get_rid()])
	w.root.add_child(b)
	await frames(30)
	check(ends == [false] and m.hp == m.max_hp, "a shrugged bullet ends without reporting a hit (%s)" % [ends])
	check(not CombatFeedback.hit_marker_active() and not CombatFeedback.kill_marker_active(), "and leaves no marker")
	await climb(p, LOW)
	CombatFeedback.on_hit(m, m.damage_center(), 10.0, false, p)
	check(CombatFeedback.hit_marker_active(), "a hit within reach still marks")
	CombatFeedback.reset()
	await teardown(w)


func test_ranged_mobs_are_unaffected() -> void:
	var w := make_world()
	var p := add_player(w, feet_on(LADDER))
	await frames(5)
	await climb(p, HIGH)
	var m := spawn_mob(w, MOB_SCENE, feet_on(102))
	await frames(5)
	var hp := m.hp
	m.take_damage(10.0, Vector2.RIGHT, m.damage_center(), p)
	check(m.hp < hp and m.state == Mob.State.FIGHT, "a gunner is hurt by a ladder player and fights")
	await teardown(w)


func test_hits_the_shoulder_when_the_centre_is_hidden(kind: String, scene: PackedScene) -> void:
	var w := make_world()
	var p := add_player(w, feet_on(100))
	await frames(5)
	p.set_physics_process(false) # the cover below overlaps its middle, on the side the mob shoots from
	add_solid(w, Rect2(p.global_position + Vector2(-3, -16), Vector2(13, 4)))
	var m := spawn_mob(w, scene, feet_on(107))
	m.patrol_speed = 0.0
	m.spread_deg = 0.0
	m.add_target(p)
	for i in 420:
		await frames(1)
		if m is Scavenger:
			m.global_position.x = feet_on(107).x # held in the open
			(m as Scavenger).tactic = Scavenger.Tactic.PEEK
		if p.hp < p.max_hp:
			break
	check(p.hp < p.max_hp, "%s hits a player whose body centre is hidden but shoulder shows" % kind)
	await teardown(w)
