extends SceneTree
## Headless Crawler tests (#43) against a real Level and a real Player. Run: godot --headless --path . -s tests/test_crawler.gd
## The crawler is a fast melee Mob: it shares the gunner's patrol, notice and death, and rushes and lunges instead of
## shooting. Crawlers run under the real physics loop (await physics_frame). Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const CRAWLER_SCENE := preload("res://scenes/crawler.tscn")
const TILE := 16
const GROUND := 66 # ground storey floor row (feet y = 1056)
const MIDDLE := 44 # middle storey floor row (feet y = 704)

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_crawler_stats()
	await test_patrol_turns_at_a_ledge()
	await test_patrol_fits_through_a_one_tile_gap()
	await test_notices_after_a_0_2_s_reaction_and_screeches()
	await test_no_notice_through_a_wall()
	await test_lunge_deals_15_damage_once_per_lunge_with_a_0_8_s_cooldown()
	await test_rush_jumps_up_a_one_tile_step()
	await test_never_retreats()
	await test_skitters_while_moving_at_most_every_0_25_s()
	await test_death_drops_a_creature_body_with_no_gun()
	await test_main_spawns_3_crawlers_on_the_lower_storeys()
	print("crawler tests: %d checks, %d failed" % [_checks, _failures])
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


func feet_on(tile_x: int, floor_row: int) -> Vector2:
	return Vector2(tile_x * TILE + 8, floor_row * TILE)


## Real Level (+ a real Player when player_at is a Vector2) under a fresh root.
func make_world(player_at: Variant) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var player: Player = null
	if player_at is Vector2:
		player = PLAYER_SCENE.instantiate()
		player.name = "Player"
		player.level_path = NodePath("../Level")
		root_node.add_child(player)
	root.add_child(root_node)
	if player != null:
		player.global_position = player_at
	return {"root": root_node, "level": level, "player": player}


func spawn_crawler(w: Dictionary, feet: Vector2, target: Player) -> Crawler:
	var c: Crawler = CRAWLER_SCENE.instantiate()
	w.root.add_child(c)
	c.global_position = feet
	c.target = target
	return c


## A solid (world-layer) box, like a solid tile: blocks movement and sight.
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
	if r.get_parent() != null:
		r.get_parent().remove_child(r)
	r.free()
	Sfx.sink = null
	await frames(1)


func only(sink: Array, sound: StringName) -> Array:
	return sink.filter(func(e: Dictionary) -> bool: return e.name == sound)


# --- stats ----------------------------------------------------------------------

func test_crawler_stats() -> void:
	var w := make_world(null)
	var c := spawn_crawler(w, feet_on(20, GROUND), null)
	var gunner: Mob = preload("res://scenes/mob.tscn").instantiate()
	check(c is Mob, "a crawler is a Mob (it shares the gunner's state machine)")
	check(c.max_hp == 30.0 and c.hp == 30.0, "a crawler has 30 HP (got %.0f)" % c.hp)
	check(is_equal_approx(c.patrol_speed, gunner.patrol_speed * 1.6), "a crawler patrols at 1.6x the gunner's speed (%.1f vs %.1f)" % [c.patrol_speed, gunner.patrol_speed])
	check(is_equal_approx(c.reaction_time, 0.2), "a crawler reacts in 0.2 s")
	var shape := c.get_node("CollisionShape2D") as CollisionShape2D
	var size: Vector2 = (shape.shape as RectangleShape2D).size
	check(size.y <= 16.0, "a crawler's body is at most one tile (16 px) tall (got %.0f)" % size.y)
	gunner.free()
	await teardown(w)


# --- patrol ---------------------------------------------------------------------

## Top-storey platform (50, 19, 11): x 800..976, top y 304, open air below it.
func test_patrol_turns_at_a_ledge() -> void:
	var w := make_world(null)
	var c := spawn_crawler(w, Vector2(55 * TILE + 8, 19 * TILE), null)
	c.facing = 1.0
	var max_x := c.global_position.x
	var max_y := c.global_position.y
	for i in 240:
		await frames(1)
		max_x = maxf(max_x, c.global_position.x)
		max_y = maxf(max_y, c.global_position.y)
	check(max_x > 940.0, "patrolling crawler walks toward the platform's east edge (reached x %.0f)" % max_x)
	check(max_x + 8.0 <= 976.0, "patrolling crawler never steps past the ledge (max x %.0f)" % max_x)
	check(max_y <= 304.5, "patrolling crawler never drops off the platform (max feet y %.1f)" % max_y)
	check(c.facing < 0.0 and c.global_position.x < max_x - 20.0, "patrolling crawler turns at the ledge and walks back")
	check(c.state == Mob.State.PATROL, "crawler with no one to see keeps patrolling")
	await teardown(w)


## Middle storey crouch tunnel: solid x 104..110, rows 24-42; only row 43 (16 px) is open above the floor.
func test_patrol_fits_through_a_one_tile_gap() -> void:
	var w := make_world(null)
	var c := spawn_crawler(w, feet_on(101, MIDDLE), null)
	c.facing = 1.0
	await frames(240) # 4 s
	check(c.global_position.x > 111 * TILE, "patrolling crawler passes through the 1-tile crouch tunnel (x %.0f)" % c.global_position.x)
	await teardown(w)


# --- notice ---------------------------------------------------------------------

func test_notices_after_a_0_2_s_reaction_and_screeches() -> void:
	var w := make_world(feet_on(76, GROUND))
	var p: Player = w.player
	var sink: Array = []
	Sfx.sink = sink
	var c := spawn_crawler(w, feet_on(86, GROUND), p)
	c.patrol_speed = 0.0
	await frames(6) # 0.1 s: seen, inside the 0.2 s reaction delay
	check(c.state == Mob.State.ALERT, "crawler in the open is alerted but not yet fighting at 0.1 s (state %s)" % Mob.State.keys()[c.state])
	check(only(sink, &"crawler_screech").is_empty(), "no screech before it has noticed you")
	await frames(12) # 0.3 s
	check(c.state == Mob.State.FIGHT, "crawler fights once the 0.2 s reaction delay has passed (state %s)" % Mob.State.keys()[c.state])
	check(c.facing < 0.0, "fighting crawler faces the player")
	var screech := only(sink, &"crawler_screech")
	check(screech.size() == 1 and screech[0].positional, "crawler screeches once, as a world sound, when it notices you (got %d)" % screech.size())
	await teardown(w)


func test_no_notice_through_a_wall() -> void:
	var w := make_world(feet_on(76, GROUND))
	var p: Player = w.player
	add_solid(w, Rect2(81 * TILE, GROUND * TILE - 200, 8, 200))
	var c := spawn_crawler(w, feet_on(86, GROUND), p)
	c.patrol_speed = 0.0
	await frames(60)
	check(c.state == Mob.State.PATROL, "crawler does not notice the player through a wall (state %s)" % Mob.State.keys()[c.state])
	check(p.hp == p.max_hp, "unseen player is not attacked")
	await teardown(w)


# --- attack ---------------------------------------------------------------------

func test_lunge_deals_15_damage_once_per_lunge_with_a_0_8_s_cooldown() -> void:
	var w := make_world(feet_on(76, GROUND))
	var p: Player = w.player
	var c := spawn_crawler(w, feet_on(84, GROUND), p)
	c.patrol_speed = 0.0
	var hits: Array = [] # [frame, damage]
	var last := p.hp
	for i in 240: # 4 s
		await frames(1)
		if p.hp < last:
			hits.append([i, last - p.hp])
			last = p.hp
	check(hits.size() >= 2, "the crawler rushes the player and lunges more than once in 4 s (got %d hits)" % hits.size())
	var each_15 := hits.all(func(h: Array) -> bool: return is_equal_approx(h[1], 15.0))
	check(not hits.is_empty() and each_15, "each lunge deals exactly 15 damage, once (%s)" % [hits])
	var min_gap := 9999
	for k in range(1, hits.size()):
		min_gap = mini(min_gap, hits[k][0] - hits[k - 1][0])
	check(hits.size() < 2 or min_gap >= 47, "lunges are at least 0.8 s apart (closest %d frames)" % min_gap)
	check(c.state == Mob.State.FIGHT, "the crawler keeps fighting")
	await teardown(w)


## A 1-tile solid step on the ground between the crawler and the player: the rush hops onto it and over.
func test_rush_jumps_up_a_one_tile_step() -> void:
	var w := make_world(feet_on(74, GROUND))
	var p: Player = w.player
	add_solid(w, Rect2(80 * TILE, (GROUND - 1) * TILE, 2 * TILE, TILE))
	var c := spawn_crawler(w, feet_on(86, GROUND), p)
	c.patrol_speed = 0.0
	c.take_damage(1.0, Vector2.RIGHT) # shot from the west: fight at once
	var min_y := c.global_position.y
	for i in 120:
		await frames(1)
		min_y = minf(min_y, c.global_position.y)
	check(min_y <= (GROUND - 1) * TILE + 0.5, "the rushing crawler climbs a 1-tile step (min feet y %.0f)" % min_y)
	check(c.global_position.x < 80 * TILE, "the crawler gets over the step toward the player (x %.0f)" % c.global_position.x)
	await teardown(w)


func test_never_retreats() -> void:
	var w := make_world(feet_on(76, GROUND))
	var p: Player = w.player
	var c := spawn_crawler(w, feet_on(86, GROUND), p)
	c.patrol_speed = 0.0
	await frames(3)
	c.take_damage(28.0, Vector2.RIGHT) # 30 -> 2 HP
	check(c.state == Mob.State.FIGHT, "a crawler at 2/30 HP fights on (state %s)" % Mob.State.keys()[c.state])
	await frames(60)
	check(c.state == Mob.State.FIGHT, "it never retreats (state %s)" % Mob.State.keys()[c.state])
	await teardown(w)


# --- sound ----------------------------------------------------------------------

func test_skitters_while_moving_at_most_every_0_25_s() -> void:
	var w := make_world(null)
	var sink: Array = []
	Sfx.sink = sink
	var still := spawn_crawler(w, feet_on(20, GROUND), null)
	still.patrol_speed = 0.0
	await frames(60)
	check(only(sink, &"crawler_skitter").is_empty(), "a crawler standing still makes no skitter")
	still.free()
	var c := spawn_crawler(w, feet_on(30, GROUND), null)
	c.facing = 1.0
	await frames(60) # 1 s of patrol
	var sk := only(sink, &"crawler_skitter")
	check(sk.size() >= 2 and sk.size() <= 5, "a moving crawler skitters, at most once per 0.25 s (got %d in 1 s)" % sk.size())
	check(not sk.is_empty() and sk[0].positional, "the skitter is a positional world sound")
	await teardown(w)


# --- death ----------------------------------------------------------------------

func test_death_drops_a_creature_body_with_no_gun() -> void:
	var w := make_world(feet_on(20, GROUND))
	var c: Crawler = CRAWLER_SCENE.instantiate()
	c.loot_seed = LootTable.seed_for(7, 200)
	w.root.add_child(c)
	c.global_position = feet_on(86, GROUND)
	c.patrol_speed = 0.0
	await frames(3)
	var deaths: Array = []
	c.died.connect(func(at: Vector2) -> void: deaths.append(at))
	c.take_damage(30.0, Vector2.LEFT)
	check(c.state == Mob.State.DEAD and deaths.size() == 1, "a crawler at 0 HP dies once")
	var bodies := c.get_children().filter(func(n: Node) -> bool: return n is LootContainer)
	check(bodies.size() == 1, "its body becomes a loot container")
	if bodies.size() == 1:
		var body: LootContainer = bodies[0]
		var ids := body.inventory.items().map(func(s: ItemStack) -> StringName: return s.def.id)
		check(body.kind == LootContainer.Kind.CREATURE_BODY, "it is a creature body")
		check(not ids.is_empty() and ids.all(func(id: StringName) -> bool: return id in [&"scrap", &"alien_alloy"] or Blueprints.is_blueprint(id)), # a common blueprint may ride along (#378)
			"the body holds scrap or alien alloy and no gun (%s)" % [ids])
	if bodies.size() == 1:
		var again := LootContainer.crawler_body(LootTable.seed_for(7, 200))
		var names := func(lc: LootContainer) -> Array: return lc.inventory.items().map(func(s: ItemStack) -> String: return "%s x%d" % [s.def.id, s.count])
		check(names.call(again) == names.call(bodies[0]), "the same seed rolls the same crawler body")
		again.free()
	await teardown(w)


# --- level ----------------------------------------------------------------------

func test_main_spawns_3_crawlers_on_the_lower_storeys() -> void:
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await frames(30)
	var crawlers: Array[Crawler] = []
	for n in main.get_children():
		if n is Crawler and not n.is_swarm: # swarm members (#188) are Crawlers too and may sit on any floor
			crawlers.append(n)
	check(crawlers.size() == 3, "main spawns 3 crawlers (got %d)" % crawlers.size())
	for c in crawlers:
		check(c.is_on_floor() and c.state != Mob.State.DEAD, "crawler at %s stands on a walkable floor" % c.global_position)
		check(c.global_position.y > RoomChunk.H * TILE + 1, "crawler at %s is below the top floor" % c.global_position) # assembled map (#35)
		check(c.target == main.get_node("Player"), "spawned crawler hunts the player")
	main.queue_free()
	await frames(2)
