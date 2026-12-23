extends SceneTree
## Windowed captures of the HUD (#119). Needs a display:
##   godot --path . -s tests/capture_hud.gd
## Saves test-results/hud-full/, low-health/ (the low-health cue, #776), hud-damaged/ (mid damage flash), hud-heal/
## (heal tick), hud-overloaded/ (at the limit) and hud-overload-max/ (the worst load, Player.OVERLOAD_WEIGHT)
## screenshot.png.

const MAIN_SCENE := preload("res://scenes/main.tscn")

var _failures := 0


func _initialize() -> void:
	await process_frame
	await capture()
	print("capture_hud: %d failed" % _failures)
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func settle(n: int) -> void:
	for i in n:
		await process_frame


func save(dir_name: String) -> void:
	var dir := ProjectSettings.globalize_path("res://test-results/" + dir_name)
	DirAccess.make_dir_recursive_absolute(dir)
	var img := root.get_texture().get_image()
	check(img.save_png(dir + "/screenshot.png") == OK, "saved test-results/%s/screenshot.png (%dx%d)" % [dir_name, img.get_width(), img.get_height()])


func capture() -> void:
	var main: Node = MAIN_SCENE.instantiate()
	root.add_child(main)
	await settle(10)
	var p: Player = main.get_node("Player")
	await settle(20)
	save("hud-full")
	p.hp = p.max_hp * 0.2
	await settle(100) # past the health bar's flash and ghost
	save("low-health")
	p.hp = p.max_hp
	await settle(60)
	p.take_damage(35.0)
	await settle(3)
	save("hud-damaged")
	await settle(60)
	p.hp = minf(p.hp + 20.0, p.max_hp)
	await settle(3)
	save("hud-heal")
	p.weight = 1.0
	await settle(60)
	save("hud-overloaded")
	var alloy := ItemRegistry.get_def(&"alien_alloy") # a real haul, so the kg readout matches the penalty (#774)
	while p.weight < Player.OVERLOAD_WEIGHT and p.inventory.auto_place(ItemStack.new(alloy)):
		pass
	check(is_equal_approx(p.weight, Player.OVERLOAD_WEIGHT), "the bag is loaded to the worst weight (%.2f)" % p.weight)
	await settle(3)
	save("hud-overload-max")
	main.queue_free()
	await settle(2)
