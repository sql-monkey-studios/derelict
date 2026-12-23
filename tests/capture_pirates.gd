extends SceneTree
## Windowed capture of overworld slice 3 (#161). Needs a display: godot --path . -s tests/capture_pirates.gd
## Saves test-results/pirates-space/screenshot.png (pirates, their shots, the shield/hull bars, ENGINES STALLED) and
## test-results/pirates-boarding/screenshot.png (the shuttle interior with the boarders).

const SPACE := preload("res://scenes/space_map.tscn")
const MAIN := preload("res://scenes/main.tscn")


func _initialize() -> void:
	await process_frame
	Profile.save_path = "user://capture_pirates_tmp.json"
	Profile.current = Profile.new()
	Profile.current.tutorial_done = true
	Profile.current.undock_hint_seen = true
	ShipState.snapshot = {}
	var m: SpaceMap = SPACE.instantiate()
	root.add_child(m)
	await process_frame
	m.set_physics_process(false) # frames only draw: the scene is posed by hand below
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(700, -300), 0.0)
	m.combat.pirates.clear()
	m.combat.pirates.append(PirateShip.new(m.ship.position + Vector2(-110, -40), m.ship.position))
	m.combat.pirates.append(PirateShip.new(m.ship.position + Vector2(130, 60), m.ship.position))
	m.combat.pirates[1].hull_state.take_hit(30.0) # shield gone on one
	m.combat.shots.append({"pos": m.ship.position + Vector2(-60, -20), "vel": Vector2.ZERO, "damage": 8.0, "life": 1.0})
	m.combat.shots.append({"pos": m.ship.position + Vector2(70, 30), "vel": Vector2.ZERO, "damage": 8.0, "life": 1.0})
	m.ship.hull_state.take_hit(75.0) # shield 0, hull 85: stalled
	Profile.current.hold.auto_place(ItemStack.new(ItemRegistry.get_def(&"scrap"), 1))
	m.camera.position = m.ship.position
	m._refresh_hud()
	m.queue_redraw()
	for i in 3:
		await process_frame
	_save("pirates-space")
	m.queue_free()
	await process_frame
	Boarding.begin(3, 7)
	ShipState.raid_from_space = true
	var main: Node = MAIN.instantiate()
	root.add_child(main)
	for i in 30:
		await process_frame
	_save("pirates-boarding")
	Boarding.finish()
	ShipState.raid_from_space = false
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://capture_pirates_tmp.json"))
	quit()


func _save(name: String) -> void:
	var dir := ProjectSettings.globalize_path("res://test-results/" + name)
	DirAccess.make_dir_recursive_absolute(dir)
	var img := root.get_texture().get_image()
	print("saved ", name, ": ", img.save_png(dir + "/screenshot.png") == OK)
