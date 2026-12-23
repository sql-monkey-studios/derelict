extends SceneTree
## Direct headless tests for GameCamera (#481): lead(), apply_limits() and the add_shake cap.
## Run: godot --headless --path . -s tests/test_game_camera.gd. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_lead_plain()
	await test_lead_scoped()
	test_apply_limits()
	test_shake()
	print("game camera tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func near(a: float, b: float, eps := 0.001) -> bool:
	return absf(a - b) <= eps


func test_lead_plain() -> void:
	var cam := GameCamera.new() # no target: plain exports
	root.add_child(cam)
	check(near(cam.lead(Vector2(100, 0)).x, 100.0 * cam.look_ahead), "no target: lead scales the offset by look_ahead")
	check(near(cam.lead(Vector2(100, -50)).y, -50.0 * cam.look_ahead), "no target: the y component scales too")
	check(near(cam.lead(Vector2(5000, 0)).length(), cam.max_look_ahead), "no target: a far cursor is capped at max_look_ahead")
	check(near(cam.lead(Vector2(-5000, 0)).x, -cam.max_look_ahead), "no target: the cap holds on the negative side")
	check(cam.lead(Vector2.ZERO) == Vector2.ZERO, "no target: a centred cursor leads nowhere")
	cam.look_ahead = 0.5
	cam.max_look_ahead = 30.0
	check(near(cam.lead(Vector2(40, 0)).x, 20.0) and near(cam.lead(Vector2(400, 0)).x, 30.0),
			"the exports drive it: custom look_ahead and max_look_ahead are honoured")
	cam.free()


func test_lead_scoped() -> void:
	var holder := Node2D.new()
	root.add_child(holder)
	var p: Player = PLAYER_SCENE.instantiate()
	p.name = "Player"
	holder.add_child(p)
	p.set_physics_process(false)
	p.inventory = Inventory.new(10, 6)
	p.armor = ArmorSet.new()
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"), 1)
	p.inventory.auto_place(rifle)
	p.equip([GunRegistry.get_def(&"rifle")])
	var cam := GameCamera.new()
	cam.target_path = NodePath("../Player")
	holder.add_child(cam)
	await physics_frame
	var far := Vector2(5000, 0)
	var plain_cap := cam.max_look_ahead
	check(near(cam.lead(far).length(), plain_cap), "Player target, unscoped: capped at the plain max_look_ahead")
	check(near(cam.lead(Vector2(100, 0)).x, 100.0 * cam.look_ahead), "Player target, unscoped: plain look_ahead factor")
	rifle.attachments[Attachments.OPTIC] = ItemRegistry.get_def(&"scope")
	check(p.look_ahead_cap() > plain_cap and p.look_ahead_factor() > cam.look_ahead, "the scope raises the Player's factor and cap")
	var scoped_far := cam.lead(far).length()
	check(near(scoped_far, p.look_ahead_cap()), "scoped: lead is capped at look_ahead_cap() (%.0f)" % scoped_far)
	check(scoped_far > plain_cap, "scoped cap is strictly larger than the plain cap")
	var scoped_x := cam.lead(Vector2(100, 0)).x
	check(near(scoped_x, 100.0 * p.look_ahead_factor()), "scoped: lead uses look_ahead_factor()")
	check(scoped_x > 100.0 * cam.look_ahead, "scoped factor is strictly larger than the plain one")
	holder.get_parent().remove_child(holder)
	holder.free()


func test_apply_limits() -> void:
	var cam := GameCamera.new()
	root.add_child(cam)
	var r := Rect2(32, 48, 640, 400)
	cam.apply_limits(r)
	var pad := int(cam.get_viewport_rect().size.y / 2.0) + GameCamera.VERTICAL_LIMIT_MARGIN
	check(cam.limit_left == 32 and cam.limit_right == 672, "left/right equal the rect's x edges (%d, %d)" % [cam.limit_left, cam.limit_right])
	check(cam.limit_top == 48 - pad, "top is loosened by half the viewport height plus the margin (%d)" % cam.limit_top)
	check(cam.limit_bottom == 448 + pad, "bottom is loosened by the same pad (%d)" % cam.limit_bottom)
	check(pad > GameCamera.VERTICAL_LIMIT_MARGIN, "the pad includes a non-zero half-viewport (%d)" % pad)
	cam.free()


func test_shake() -> void:
	var cam := GameCamera.new()
	root.add_child(cam)
	check(cam.current_shake() == 0.0, "no shake at rest")
	cam.add_shake(1.5)
	check(near(cam.current_shake(), 1.5), "add_shake is reflected by current_shake()")
	cam.add_shake(1.0)
	check(near(cam.current_shake(), 2.5), "shakes accumulate")
	cam.add_shake(100.0)
	check(near(cam.current_shake(), cam.max_shake), "a big shake is capped at max_shake")
	cam.add_shake(1.0)
	check(near(cam.current_shake(), cam.max_shake), "more shake never exceeds max_shake")
	cam.free()
