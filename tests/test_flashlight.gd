extends SceneTree
## Headless Flashlight tests (#676). Run: godot --headless --path . -s tests/test_flashlight.gd
## The cone texture shape, the muzzle light after a shot, and the feet light offset (scripts/light/flashlight.gd).
## Real Player; the light is stepped with _sync(delta) so the timer checks do not depend on frame time.

const PLAYER_SCENE := preload("res://scenes/player.tscn")

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	root.get_node("/root/Debug").enabled = false
	test_cone_texture_size()
	test_cone_texture_shape()
	await test_muzzle_light()
	await test_feet_light_offset()
	root.get_node("/root/Debug").enabled = OS.is_debug_build()
	print("flashlight tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_world() -> Dictionary:
	var player: Player = PLAYER_SCENE.instantiate()
	root.add_child(player)
	player.global_position = Vector2(200, 300)
	var light := Flashlight.new()
	player.add_child(light)
	return {"player": player, "light": light}


func teardown(w: Dictionary) -> void:
	var p: Node = w.player
	p.get_parent().remove_child(p)
	p.free()
	await process_frame


## Alpha of the cone texture at an offset (px) from its centre.
func alpha_at(img: Image, offset: Vector2) -> float:
	var c := Vector2(Flashlight.CONE_PX, Flashlight.CONE_PX) / 2.0 + offset
	return img.get_pixel(int(c.x), int(c.y)).a


func test_cone_texture_size() -> void:
	var tex := Flashlight.cone_texture()
	check(tex.get_width() == Flashlight.CONE_PX and tex.get_height() == Flashlight.CONE_PX,
		"cone texture is CONE_PX square (%dx%d)" % [tex.get_width(), tex.get_height()])


func test_cone_texture_shape() -> void:
	var img := Flashlight.cone_texture().get_image()
	var r := Flashlight.CONE_PX / 2.0
	var half := Flashlight.HALF_ANGLE_DEG
	# Inside the cone: along +x and just inside the half-angle, at half range.
	check(alpha_at(img, Vector2(r * 0.5, 0)) > 0.4, "lit along the aim axis (%.2f)" % alpha_at(img, Vector2(r * 0.5, 0)))
	var inside := Vector2.from_angle(deg_to_rad(half * 0.5)) * r * 0.4
	check(alpha_at(img, inside) > 0.3, "lit inside the half-angle")
	check(alpha_at(img, inside * Vector2(1, -1)) > 0.3, "lit on the other side of the axis too")
	# Brighter near the origin than at the far end.
	check(alpha_at(img, Vector2(r * 0.2, 0)) > alpha_at(img, Vector2(r * 0.9, 0)), "fades with distance")
	# Outside the cone: behind, to the sides, and just past the soft edge.
	check(alpha_at(img, Vector2(-r * 0.5, 0)) == 0.0, "clear behind the light")
	check(alpha_at(img, Vector2(0, r * 0.5)) == 0.0 and alpha_at(img, Vector2(0, -r * 0.5)) == 0.0, "clear at 90 degrees")
	var outside := Vector2.from_angle(deg_to_rad(half + Flashlight.SOFT_DEG + 6.0)) * r * 0.5
	check(alpha_at(img, outside) == 0.0, "clear past the soft edge")
	check(alpha_at(img, outside * Vector2(1, -1)) == 0.0, "clear past the soft edge, other side")
	# The far end of the axis has faded out. (The corners lie outside the cone angle, so they say nothing about the radius cutoff.)
	check(img.get_pixel(Flashlight.CONE_PX - 1, Flashlight.CONE_PX / 2).a < 0.1, "nearly faded out at the far end of the axis")
	# Premultiplied-style greyscale: colour equals alpha.
	var px := img.get_pixel(int(r + r * 0.5), int(r))
	check(is_equal_approx(px.r, px.a) and is_equal_approx(px.g, px.a), "texture is greyscale with alpha equal to intensity")


func test_muzzle_light() -> void:
	var w := make_world()
	var p: Player = w.player
	var light: Flashlight = w.light
	await process_frame
	light._sync(0.0)
	check(not light._muzzle.enabled, "muzzle light is off before a shot")
	p.shot_fired.emit(Vector2.RIGHT)
	check(is_equal_approx(light._muzzle_left, Flashlight.MUZZLE_TIME), "a shot arms the muzzle timer for MUZZLE_TIME")
	light._sync(0.0)
	check(light._muzzle.enabled, "muzzle light is on after a shot")
	check(light._muzzle.global_position.is_equal_approx(p.muzzle_global()), "muzzle light sits at the muzzle")
	light._sync(Flashlight.MUZZLE_TIME * 0.5)
	check(light._muzzle.enabled, "muzzle light stays on while its timer runs")
	light._sync(Flashlight.MUZZLE_TIME)
	check(not light._muzzle.enabled, "muzzle light goes off when its timer runs out")
	check(light._muzzle_left == 0.0, "the timer clamps at zero")
	p.shot_fired.emit(Vector2.LEFT)
	light._sync(0.0)
	check(light._muzzle.enabled, "a second shot lights it again")
	await teardown(w)


func test_feet_light_offset() -> void:
	var w := make_world()
	var p: Player = w.player
	var light: Flashlight = w.light
	await process_frame
	light._sync(0.0)
	var want := p.global_position + Vector2(0, -8)
	check(light._feet.global_position.is_equal_approx(want), "feet light sits 8 px above the player's feet (%s)" % light._feet.global_position)
	check(light.position.is_equal_approx(p.shoulder_local()), "the flashlight node sits at the shoulder")
	p.crouching = true
	light._sync(0.0)
	check(light._feet.global_position.is_equal_approx(want), "the feet light offset holds while crouching")
	p.flashlight_on = false
	light._sync(0.0)
	check(not light._cone.enabled and light._feet.enabled, "the feet light stays on with the flashlight off")
	p.global_position = Vector2(50, 90)
	light._sync(0.0)
	check(light._feet.global_position.is_equal_approx(Vector2(50, 82)), "the feet light follows the player")
	await teardown(w)
