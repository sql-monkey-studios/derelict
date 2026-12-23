extends SceneTree
## Windowed capture of the ship inventory and the escape menu in space (#777). Needs a display:
## godot --path . -s tests/capture_space_inventory.gd
## Saves test-results/space-inventory/inventory.png and escape_menu.png. Uses a throwaway profile file.

const SPACE := preload("res://scenes/space_map.tscn")
const TMP := "user://capture_space_inventory_tmp.json"


func _initialize() -> void:
	await process_frame
	SpaceCombat.test_spawn_count = 0
	Profile.save_path = TMP
	Profile.current = Profile.new()
	var p := Profile.current
	for row in [[p.hold, &"scrap", 1], [p.hold, &"alien_alloy", 1], [p.hold, &"battery", 3], [p.hold, &"helmet", 1],
			[p.hold, &"suppressor", 1], [p.loadout, &"rifle", 1], [p.loadout, &"ammo", 60], [p.loadout, &"medkit", 1],
			[p.loadout, &"bandage", 2], [p.pouch, &"ammo", 30]]:
		row[0].auto_place(ItemStack.new(ItemRegistry.get_def(row[1]), row[2]))
	for id in [&"cap", &"vest", &"runners"]:
		p.armor.wear(ItemStack.new(ItemRegistry.get_def(id), 1))
	ShipState.snapshot = {}
	var m: SpaceMap = SPACE.instantiate()
	root.add_child(m)
	await process_frame
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(30, 40), 0.0)
	m.ship.fuel = 62.0
	for i in 5:
		await process_frame
	m.open_inventory()
	for i in 10:
		await process_frame
	var dir := ProjectSettings.globalize_path("res://test-results/space-inventory")
	DirAccess.make_dir_recursive_absolute(dir)
	print("saved inventory: ", root.get_texture().get_image().save_png(dir + "/inventory.png") == OK)
	m.inventory.close()
	m.pause_menu.open()
	for i in 10:
		await process_frame
	print("saved escape menu: ", root.get_texture().get_image().save_png(dir + "/escape_menu.png") == OK)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	quit()
