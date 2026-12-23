extends SceneTree
## CosmeticBullet direct coverage (#619): defaults, draw-only (non-physics) contract, and each _draw mode.
## Run: godot --headless --path . -s tests/test_cosmetic_bullet.gd

var _checks := 0
var _failures := 0


## Counts _draw calls so a "no error" check also proves the draw path actually ran.
class CountingBullet:
	extends CosmeticBullet
	var draws := 0

	func _draw() -> void:
		draws += 1
		super._draw()


func _initialize() -> void:
	test_defaults()
	test_not_physics()
	await test_draw_modes()
	await test_tracer_length()
	print("cosmetic bullet tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func test_defaults() -> void:
	var b := CosmeticBullet.new()
	check(b.velocity == Vector2.ZERO, "default velocity is zero")
	check(b.gravity == 0.0, "default gravity is 0")
	check(b.acid == false, "default acid is false")
	check(b.travelled == 0.0, "default travelled is 0")
	check(b.tracer_length == 22.0, "default tracer_length is 22")
	b.free()


func test_not_physics() -> void:
	var b := CosmeticBullet.new()
	var v: Variant = b
	check(v is Node2D, "CosmeticBullet is a Node2D")
	check(not (v is Projectile), "CosmeticBullet is not a Projectile")
	check(not (v is CollisionObject2D), "CosmeticBullet is not a CollisionObject2D")
	check(not (v is Area2D), "CosmeticBullet is not an Area2D")
	check(not ("damage" in b), "CosmeticBullet has no damage property")
	b.free()


func _spawn() -> CountingBullet:
	var b := CountingBullet.new()
	root.add_child(b)
	return b


func test_draw_modes() -> void:
	var plain := _spawn()
	plain.velocity = Vector2(300, -40)
	var zero := _spawn()
	var acid := _spawn()
	acid.acid = true
	acid.velocity = Vector2(120, 0)
	acid.gravity = 400.0
	await process_frame
	await process_frame
	for pair in [["plain bullet", plain], ["zero-velocity bullet", zero], ["acid glob", acid]]:
		var n: CountingBullet = pair[1]
		check(is_instance_valid(n) and n.is_inside_tree(), "%s survives a frame in the tree" % pair[0])
		check(n.draws >= 1, "%s _draw ran (%d draws)" % [pair[0], n.draws])
	check(plain.velocity == Vector2(300, -40) and plain.position == Vector2.ZERO,
		"drawing does not move the bullet or change velocity")
	plain.free()
	zero.free()
	acid.free()


func test_tracer_length() -> void:
	var b := _spawn()
	b.velocity = Vector2(200, 0)
	await process_frame
	var before := b.draws
	b.travelled = 5.0 # below tracer_length: tail = travelled + 4
	b.queue_redraw()
	await process_frame
	check(b.draws > before, "redraw with travelled below tracer_length runs _draw")
	before = b.draws
	b.travelled = 500.0 # above: tail clamps to tracer_length
	b.queue_redraw()
	await process_frame
	check(b.draws > before, "redraw with travelled above tracer_length runs _draw")
	check(is_instance_valid(b) and b.is_inside_tree(), "bullet still valid after tracer redraws")
	b.free()
