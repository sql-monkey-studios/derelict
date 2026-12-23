extends SceneTree
## Direct checks for WorldLabel and Casing (#536). Run: godot --headless --path . -s tests/test_fx_nodes.gd
## Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_attach_defaults()
	test_setters_keep_values()
	test_fog_sample_points()
	test_lift_noop_not_in_tree()
	test_lift_noop_without_layer()
	test_lift_with_layer()
	test_casing_motion()
	test_casing_expires()
	await process_frame
	print("fx node tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_attach_defaults() -> void:
	var src := Node2D.new()
	var l := WorldLabel.attach(src, Vector2(3, -9), "LOCKED", Color.RED, 64.0)
	check(not l.shown, "attach creates a hidden label")
	check(l.get_parent() == src, "label is a child of the source")
	check(l.position == Vector2(3, -9), "label position == at")
	check(l.text == "LOCKED", "text kept")
	check(l.color == Color.RED, "colour kept")
	check(l.width == 64.0, "width kept")
	check(l.centered and l.outline, "centered and outline default true")
	src.free()


func test_setters_keep_values() -> void:
	var src := Node2D.new()
	var l := WorldLabel.attach(src, Vector2.ZERO, "A", Color.WHITE)
	l.set_shown(true)
	check(l.shown, "set_shown(true) keeps shown")
	l.set_shown(true)
	check(l.shown, "setting the same shown value is harmless")
	l.set_shown(false)
	check(not l.shown, "set_shown(false) keeps shown false")
	l.text = "B"
	l.text = "B"
	check(l.text == "B", "text change (and same value) keeps the value")
	l.color = Color.GREEN
	l.color = Color.GREEN
	check(l.color == Color.GREEN, "colour change (and same value) keeps the value")
	src.free()


func test_fog_sample_points() -> void:
	var src := Node2D.new()
	root.add_child(src)
	src.global_position = Vector2(100, 50)
	var l := WorldLabel.attach(src, Vector2(0, -10), "X", Color.WHITE)
	l.fog_extra = PackedVector2Array([Vector2(16, 0), Vector2(-16, 4)])
	var pts := l.fog_sample_points()
	check(pts.size() == 3, "one point plus one per fog_extra entry")
	check(pts[0] == Vector2(100, 40), "first point is source global_position + at")
	check(pts[1] == Vector2(116, 50), "second point offset from source by first extra")
	check(pts[2] == Vector2(84, 54), "third point offset from source by second extra")
	src.free()


func test_lift_noop_not_in_tree() -> void:
	var src := Node2D.new()
	var l := WorldLabel.attach(src, Vector2.ZERO, "X", Color.WHITE)
	l.lift_above_darkness()
	check(not l.is_raised() and l.get_parent() == src, "lift is a no-op when not in the tree")
	src.free()


func test_lift_noop_without_layer() -> void:
	var src := Node2D.new()
	root.add_child(src)
	var l := WorldLabel.attach(src, Vector2.ZERO, "X", Color.WHITE)
	l.lift_above_darkness()
	check(not l.is_raised() and l.get_parent() == src, "lift is a no-op with no Darkness.TOP_GROUP node")
	src.free()


func test_lift_with_layer() -> void:
	var layer := Node2D.new()
	layer.add_to_group(Darkness.TOP_GROUP)
	root.add_child(layer)
	var src := Node2D.new()
	root.add_child(src)
	src.global_position = Vector2(40, 20)
	var l := WorldLabel.attach(src, Vector2(2, -6), "X", Color.WHITE)
	l.lift_above_darkness()
	check(l.is_raised(), "is_raised after lift")
	check(l.get_parent() == layer, "label reparented to the top layer")
	check(l.global_position == Vector2(42, 14), "world position kept")
	l.lift_above_darkness()
	check(l.get_parent() == layer and l.is_raised(), "second lift does nothing")
	src.free()
	check(not is_instance_valid(l) or l.is_queued_for_deletion(), "freeing the source frees the label")
	layer.free()


func test_casing_motion() -> void:
	var c := Casing.new()
	c.velocity = Vector2(10, -20)
	c._process(0.1)
	check(is_equal_approx(c.velocity.y, -20.0 + Casing.GRAVITY * 0.1), "velocity.y grows by GRAVITY * delta")
	check(c.position != Vector2.ZERO, "position moves")
	check(is_equal_approx(c.position.x, 1.0), "position.x advanced by velocity.x * delta")
	check(not c.is_queued_for_deletion(), "casing alive before LIFE")
	c.free()


func test_casing_expires() -> void:
	var c := Casing.new()
	c._process(Casing.LIFE + 0.01)
	check(c.is_queued_for_deletion(), "casing past LIFE frees itself")
	c.free()
