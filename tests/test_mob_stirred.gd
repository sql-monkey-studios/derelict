extends SceneTree
## The stay-on-edge rule (#802, plan 81 C4.4, decision L13), offline: real mobs and a real Player on a bare floor.
## Run: godot --headless --path . -s tests/test_mob_stirred.gd
## The rule is off unless Mob.stir_enabled is set (NetRaid does, for server mobs). The expected speeds and ranges are
## literals from the design (design.md "AI mobs") and L13's numbers: 1.5x patrol for the gunner and the crawler, 1.25x
## notice range. The player's own processing is off, so its flashlight and aim hold where a case sets them.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const MOB_SCENE := preload("res://scenes/mob.tscn")
const CRAWLER_SCENE := preload("res://scenes/crawler.tscn")
const BRUTE_SCENE := preload("res://scenes/brute.tscn")
const CAPTAIN_SCENE := preload("res://scenes/captain.tscn")
const SCAVENGER_SCENE := preload("res://scenes/scavenger.tscn")
const SPITTER_SCENE := preload("res://scenes/spitter.tscn")
## The bare floor's top, right of the fixed level.
const FLOOR_Y := 400.0
const PLAYER_X := 3100.0
const HEARD_FRAMES := 270 # HEARD_TIME (4 s) and half a second over

var _failures := 0
var _checks := 0


func _initialize() -> void:
	create_timer(120.0, true, false, true).timeout.connect(func() -> void:
		print("FAIL: watchdog (120 s)")
		quit(1))
	await process_frame
	await test_offline_a_heard_shot_calms_down_and_marks_nothing()
	await test_the_mark_holds_after_the_mob_calms()
	await test_patrol_speed_once_on_edge()
	await test_notice_bonus_multiplies_with_the_flashlight_rule()
	print("mob stirred tests: %d checks, %d failed" % [_checks, _failures])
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


func make_world() -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player"
	player.level_path = NodePath("../Level")
	root_node.add_child(player)
	root.add_child(root_node)
	player.global_position = Vector2(PLAYER_X, FLOOR_Y)
	var w := {"root": root_node, "level": level, "player": player}
	add_solid(w, Rect2(2800, FLOOR_Y, 1800, 16))
	return w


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


func spawn(w: Dictionary, scene: PackedScene, x: float) -> Mob:
	var m: Mob = scene.instantiate()
	w.root.add_child(m)
	m.global_position = Vector2(x, FLOOR_Y)
	return m


func teardown(w: Dictionary) -> void:
	var r: Node = w.root
	r.get_parent().remove_child(r)
	r.free()
	Sfx.sink = null
	await frames(1)


## A scavenger 300 px from the player with a wall between them: it can hear the player's shot and cannot see the player.
func deaf_and_blind_fixture(rule_on: bool) -> Dictionary:
	var w := make_world()
	var p: Player = w.player
	add_solid(w, Rect2(PLAYER_X + 150.0, FLOOR_Y - 160.0, 16, 160))
	var m := spawn(w, SCAVENGER_SCENE, PLAYER_X + 300.0)
	m.patrol_speed = 0.0
	m.stir_enabled = rule_on
	m.add_target(p)
	await frames(10) # it lands and connects to the player's shot_fired
	w["mob"] = m
	return w


func test_offline_a_heard_shot_calms_down_and_marks_nothing() -> void:
	var w := await deaf_and_blind_fixture(false)
	var m: Mob = w.mob
	var p: Player = w.player
	var fresh := Mob.new()
	check(not fresh.stir_enabled, "offline: the rule is off unless something turns it on")
	fresh.free()
	p.shot_fired.emit(Vector2.RIGHT)
	check(m.state == Mob.State.ALERT, "offline: the heard shot alerts the mob (%s)" % Mob.State.keys()[m.state])
	await frames(210) # 3.5 s
	check(m.state == Mob.State.ALERT, "offline: still alert just short of HEARD_TIME")
	await frames(60)
	check(m.state == Mob.State.PATROL, "offline: calm again after HEARD_TIME (%s)" % Mob.State.keys()[m.state])
	check(not m.stirred, "offline: a heard shot never marks it")
	m.stir()
	m.take_damage(1.0, Vector2.RIGHT, m.damage_center())
	check(m.state == Mob.State.FIGHT and not m.stirred, "offline: neither stir(), a hit nor a fight marks it")
	await teardown(w)


func test_the_mark_holds_after_the_mob_calms() -> void:
	var w := await deaf_and_blind_fixture(true)
	var m: Mob = w.mob
	var p: Player = w.player
	check(not m.stirred, "rule on: a mob that heard nothing is not on edge")
	p.shot_fired.emit(Vector2.RIGHT)
	check(m.stirred and m.state == Mob.State.ALERT, "rule on: the heard shot puts it on edge")
	await frames(HEARD_FRAMES)
	check(m.state == Mob.State.PATROL, "rule on: it still calms from ALERT after HEARD_TIME (%s)" % Mob.State.keys()[m.state])
	check(m.stirred, "rule on: it is still on edge once calm")
	await frames(360)
	check(m.stirred and m.state == Mob.State.PATROL, "rule on: and stays on edge (6 s later)")
	await teardown(w)


func test_patrol_speed_once_on_edge() -> void:
	# [name, scene, swarm member, calm px/s, on-edge px/s]
	var kinds := [
		["gunner", MOB_SCENE, false, 35.0, 52.5],
		["crawler", CRAWLER_SCENE, false, 56.0, 84.0],
		["swarm crawler", CRAWLER_SCENE, true, 84.0, 126.0],
		["brute", BRUTE_SCENE, false, 21.0, 21.0],
		["captain", CAPTAIN_SCENE, false, 28.0, 28.0],
		["scavenger", SCAVENGER_SCENE, false, 35.0, 35.0],
		["spitter", SPITTER_SCENE, false, 28.0, 28.0],
	]
	for k: Array in kinds:
		var w := make_world()
		var m: Mob = (k[1] as PackedScene).instantiate()
		if bool(k[2]):
			(m as Crawler).make_swarm_member([m])
		m.stir_enabled = true
		w.root.add_child(m)
		m.global_position = Vector2(PLAYER_X + 600.0, FLOOR_Y)
		await frames(10)
		check(is_equal_approx(absf(m.velocity.x), float(k[3])),
			"calm %s patrols at %.1f px/s (got %.1f)" % [k[0], k[3], absf(m.velocity.x)])
		m.stir()
		await frames(2)
		check(m.stirred and m.state == Mob.State.PATROL and is_equal_approx(absf(m.velocity.x), float(k[4])),
			"on-edge %s patrols at %.1f px/s (got %.1f)" % [k[0], k[4], absf(m.velocity.x)])
		await teardown(w)


## A gunner `dx` px to the right of the player, its flashlight on or off and aimed `aim`: does it notice the player?
func notices(dx: float, light_on: bool, aim: float, on_edge: bool) -> bool:
	var w := make_world()
	var p: Player = w.player
	await frames(5)
	p.set_physics_process(false) # the aim and the light stay as set
	p.set_process(false)
	p.flashlight_on = light_on
	p.aim_angle = aim
	var m := spawn(w, MOB_SCENE, PLAYER_X + dx)
	m.patrol_speed = 0.0
	m.stir_enabled = true
	if on_edge:
		m.stir()
	m.add_target(p)
	await frames(4)
	var out := m.state == Mob.State.ALERT
	await frames(30) # past the reaction delay: the same range carries it into the fight
	if out:
		check(m.state == Mob.State.FIGHT, "and fights the player it noticed at %.0f px (%s)" % [dx, Mob.State.keys()[m.state]])
	check(m.notice_range == 220.0, "the exported notice_range is never edited")
	await teardown(w)
	return out


func test_notice_bonus_multiplies_with_the_flashlight_rule() -> void:
	# [case, light on, aim, noticed calm and on edge at, only on edge at, never at]. Calm ranges are 132 (dark), 440 (lit
	# at the mob) and 220 (lit, pointing away); on edge 165, 550 and 275.
	var cases := [
		["flashlight off", false, 0.0, 122.0, 155.0, 175.0],
		["flashlight on the mob", true, 0.0, 430.0, 530.0, 565.0],
		["flashlight pointing away", true, PI, 210.0, 260.0, 285.0],
	]
	for c: Array in cases:
		var near: bool = await notices(c[3], c[1], c[2], false)
		var mid_calm: bool = await notices(c[4], c[1], c[2], false)
		var mid_edge: bool = await notices(c[4], c[1], c[2], true)
		var far: bool = await notices(c[5], c[1], c[2], true)
		check(near, "%s: a calm gunner notices at %.0f px" % [c[0], c[3]])
		check(not mid_calm, "%s: a calm gunner does not notice at %.0f px" % [c[0], c[4]])
		check(mid_edge, "%s: an on-edge gunner notices at %.0f px (1.25x)" % [c[0], c[4]])
		check(not far, "%s: and not at %.0f px" % [c[0], c[5]])
