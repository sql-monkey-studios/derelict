extends SceneTree
## Headless Dummy tests (#613). Run: godot --headless --path . -s tests/test_dummy.gd
## Drives Dummy directly (no projectile, no Player): damage, knockback, death, the _dead guard,
## damage_center, fog sample points, group and collision layer. Sfx.sink keeps audio out of it.

const DUMMY_SCENE := preload("res://scenes/dummy.tscn")

var _failures := 0
var _checks := 0
var _deaths: Array = []


func _initialize() -> void:
	await process_frame
	test_ready_setup()
	test_non_lethal_hit()
	test_lethal_hit_and_guard()
	test_points()
	print("dummy tests: %d checks, %d failed" % [_checks, _failures])
	Sfx.sink = null
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_dummy() -> Dummy:
	Sfx.sink = []
	var d: Dummy = DUMMY_SCENE.instantiate()
	root.add_child(d)
	_deaths.clear()
	d.died.connect(func(who: Dummy) -> void: _deaths.append(who))
	return d


func test_ready_setup() -> void:
	var d := make_dummy()
	check(d.is_in_group(&"damageable"), "after _ready the dummy is in group damageable")
	check(d.collision_layer == Layers.ENEMY, "collision layer is Layers.ENEMY")
	check(is_equal_approx(d.hp, d.max_hp), "hp starts at max_hp")
	d.queue_free()


func test_non_lethal_hit() -> void:
	var d := make_dummy()
	d.velocity.x = 0.0
	d.take_damage(30.0, Vector2.RIGHT)
	check(is_equal_approx(d.hp, d.max_hp - 30.0), "take_damage reduces hp by the amount")
	check(is_equal_approx(d.velocity.x, d.knockback), "a hit from the right pushes velocity.x by +knockback")
	d.take_damage(10.0, Vector2.LEFT)
	check(is_equal_approx(d.velocity.x, 0.0), "a hit with dir.x < 0 pushes by -knockback")
	var before := d.velocity.x
	d.take_damage(5.0, Vector2.ZERO)
	check(is_equal_approx(d.velocity.x, before), "a zero-x dir adds no knockback")
	check(_deaths.is_empty() and not d.is_queued_for_deletion(), "non-lethal hits do not kill")
	d.queue_free()


func test_lethal_hit_and_guard() -> void:
	var d := make_dummy()
	d.take_damage(d.max_hp, Vector2.RIGHT)
	check(_deaths.size() == 1 and _deaths[0] == d, "a lethal hit emits died once with the dummy")
	check(d.is_queued_for_deletion(), "a lethal hit queues the dummy for deletion")
	var hp_after := d.hp
	d.take_damage(50.0, Vector2.RIGHT)
	check(is_equal_approx(d.hp, hp_after), "damage after death is ignored (hp unchanged)")
	check(_deaths.size() == 1, "died is not emitted again after death")


func test_points() -> void:
	var d := make_dummy()
	d.global_position = Vector2(100, 200)
	check(d.damage_center().is_equal_approx(Vector2(100, 185)), "damage_center is feet + (0, -15)")
	var pts := d.fog_sample_points()
	check(pts.size() == 5, "fog_sample_points returns 5 points")
	var box := Rect2(Vector2(94, 170), Vector2(12, 30))
	var inside := true
	for p in pts:
		if not box.has_point(p):
			inside = false
	check(inside, "all fog sample points are inside the 12x30 box")
	d.queue_free()
