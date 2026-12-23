extends SceneTree
## Headless Darkness tests (#678): radial_texture size and gradient, the DarkFxLayer tint group, and the
## "lights" meta on the tint. Run: godot --headless --path . -s tests/test_darkness.gd

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_radial_texture_size()
	test_radial_texture_gradient()
	await test_dark_fx_layer()
	await test_lights_meta_matches_placed_lights()
	await test_lit_level_adds_nothing()
	print("darkness tests: %d checks, %d failed" % [_checks, _failures])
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


func dark_host() -> Array:
	var host := Node2D.new()
	var level := Level.fixed()
	host.add_child(level)
	root.add_child(host)
	return [host, level]


func test_radial_texture_size() -> void:
	var t := Darkness.radial_texture(96)
	check(t.width == 96 and t.height == 96, "radial_texture(96) is 96x96 (%dx%d)" % [t.width, t.height])
	var small := Darkness.radial_texture(32)
	check(small.width == 32 and small.height == 32, "radial_texture(32) is 32x32")
	check(t.fill == GradientTexture2D.FILL_RADIAL, "radial_texture fills radially")
	check(t.fill_from == Vector2(0.5, 0.5) and t.fill_to == Vector2(1.0, 0.5),
		"radial_texture runs from the centre to the middle of the right edge")
	check(Darkness.radial_texture(48) != Darkness.radial_texture(48), "each call returns a fresh texture")


func test_radial_texture_gradient() -> void:
	var t := Darkness.radial_texture(64)
	var g := t.gradient
	check(g != null, "radial_texture has a gradient")
	check(g.get_color(0) == Color.WHITE, "gradient starts opaque white at the centre")
	check(g.get_color(1) == Color(0, 0, 0, 0), "gradient ends fully transparent at the edge")
	check(g.sample(0.0).a > g.sample(0.5).a and g.sample(0.5).a > g.sample(1.0).a,
		"gradient alpha fades monotonically from centre to edge")
	var img := t.get_image()
	if img == null:
		check(false, "radial_texture renders an image")
		return
	check(img.get_width() == 64 and img.get_height() == 64, "rendered image is 64x64")
	var centre := img.get_pixel(32, 32)
	var mid := img.get_pixel(48, 32)
	var edge := img.get_pixel(63, 32)
	var corner := img.get_pixel(0, 0)
	check(centre.a > 0.95 and centre.r > 0.95, "centre pixel is bright (%s)" % centre)
	check(edge.a < 0.1, "edge pixel is almost transparent (%s)" % edge)
	check(corner.a < 0.01, "corner pixel (beyond the radius) is transparent (%s)" % corner)
	check(centre.a > mid.a and mid.a > edge.a, "alpha falls off centre > midway > edge")


func test_dark_fx_layer() -> void:
	var pair := dark_host()
	var host: Node2D = pair[0]
	var level: Level = pair[1]
	var tint := Darkness.apply(host, level)
	check(tint != null, "a dark level returns a tint")
	var layers: Array[Node] = host.get_children().filter(func(n: Node) -> bool: return n is CanvasLayer)
	check(layers.size() == 1, "exactly one CanvasLayer is added to the parent (%d)" % layers.size())
	if layers.size() == 1:
		var top: CanvasLayer = layers[0]
		check(top.name == "DarkFxLayer", "the layer is named DarkFxLayer (%s)" % top.name)
		check(top.is_in_group(Darkness.TOP_GROUP), "the layer is in the dark_fx_layer group")
		check(top.layer == 0, "the layer sits at layer 0")
		check(top.follow_viewport_enabled, "the layer follows the viewport (camera)")
		check(get_nodes_in_group(Darkness.TOP_GROUP).has(top), "the group lookup finds the layer")
	check(Darkness.TOP_GROUP == &"dark_fx_layer", "TOP_GROUP is dark_fx_layer")
	host.free()
	await process_frame


func test_lights_meta_matches_placed_lights() -> void:
	var pair := dark_host()
	var host: Node2D = pair[0]
	var level: Level = pair[1]
	var tint := Darkness.apply(host, level)
	check(tint.has_meta("lights"), "the tint carries a lights meta")
	var meta: Array = tint.get_meta("lights")
	var placed: Array[Node] = host.get_children().filter(func(n: Node) -> bool: return n is PointLight2D)
	check(not placed.is_empty(), "the level places emergency lights (%d)" % placed.size())
	check(meta.size() == placed.size() and meta.size() == level.emergency_lights.size(),
		"meta count (%d) matches placed lights (%d) and level positions (%d)"
		% [meta.size(), placed.size(), level.emergency_lights.size()])
	var same := meta.size() == placed.size()
	var at_positions := meta.size() == level.emergency_lights.size()
	for i in meta.size():
		same = same and i < placed.size() and meta[i] == placed[i]
		at_positions = at_positions and i < level.emergency_lights.size() \
			and (meta[i] as PointLight2D).global_position == level.emergency_lights[i]
	check(same, "meta holds the very PointLight2D nodes that were added, in order")
	check(at_positions, "meta lights sit at the level's emergency light positions")
	var shared: Texture2D = (meta[0] as PointLight2D).texture if not meta.is_empty() else null
	var colour_ok := not meta.is_empty()
	var energy_ok := colour_ok
	var shadow_ok := colour_ok
	var tex_ok := colour_ok
	for l: PointLight2D in meta:
		colour_ok = colour_ok and l.color == Darkness.EMERGENCY_COLOR
		energy_ok = energy_ok and near(l.energy, Darkness.EMERGENCY_ENERGY)
		shadow_ok = shadow_ok and l.shadow_enabled
		tex_ok = tex_ok and l.texture == shared
	check(colour_ok, "every light has the emergency colour")
	check(energy_ok, "every light has the emergency energy")
	check(shadow_ok, "every light casts shadows")
	check(tex_ok, "every light shares one texture")
	check(shared != null and shared.get_width() == int(Darkness.EMERGENCY_RADIUS * 2),
		"the shared texture is EMERGENCY_RADIUS * 2 wide")
	host.free()
	await process_frame


func test_lit_level_adds_nothing() -> void:
	var pair := dark_host()
	var host: Node2D = pair[0]
	var level: Level = pair[1]
	level.dark = false
	var before := host.get_child_count()
	check(Darkness.apply(host, level) == null, "a lit level returns null")
	check(host.get_child_count() == before, "a lit level adds no children, so no tint layer either")
	host.free()
	await process_frame
