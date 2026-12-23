extends SceneTree
## Windowed capture of the weapon attachment boxes (#380): the raid bag and the stash screen, a rifle carrying a scope and
## an extended mag, then the pistol with its OPT box crossed out. Needs a display:
##   godot --path . -s tests/capture_attachments.gd
## Saves PNGs under user://capture_attachments/, or the `-- --out=<dir>` directory (printed with their absolute paths);
## the profile file is a temp one.

const MAIN_SCENE := preload("res://scenes/main.tscn")
const STASH_SCENE := preload("res://scenes/stash_screen.tscn")
const TMP_PROFILE := "user://capture_attachments_profile.json"
const OUT := "user://capture_attachments"

var _failed := false


func _initialize() -> void:
	await process_frame
	var old_path := Profile.save_path
	Profile.save_path = TMP_PROFILE
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_out_dir()))
	await capture_bag()
	await capture_stash()
	Profile.current = null
	Profile.save_path = old_path
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_PROFILE))
	quit(1 if _failed else 0)


func fitted_rifle() -> ItemStack:
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	rifle.attachments[Attachments.OPTIC] = ItemRegistry.get_def(&"scope")
	rifle.attachments[Attachments.MAG] = ItemRegistry.get_def(&"ext_mag")
	return rifle


func capture_bag() -> void:
	Profile.current = Profile.new()
	var main: Node = MAIN_SCENE.instantiate()
	root.add_child(main)
	for i in 20:
		await process_frame
	var looting: Looting = main.get_node("Looting")
	var player: Player = main.get_node("Player")
	var panel: LootPanel = main.find_children("*", "LootPanel", true, false)[0]
	for s in player.inventory.items():
		player.inventory.remove(s)
	var rifle := fitted_rifle()
	var pistol := ItemStack.new(ItemRegistry.get_def(&"pistol"))
	player.inventory.auto_place(rifle)
	player.inventory.auto_place(pistol)
	player.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"suppressor")))
	looting.open_bag()
	for i in 5:
		await process_frame
	panel._note_focus(rifle)
	for i in 5:
		await process_frame
	shot("bag-rifle")
	panel._note_focus(pistol)
	for i in 5:
		await process_frame
	shot("bag-pistol-opt-crossed-out")
	looting.close_bag()
	main.queue_free()
	for i in 3:
		await process_frame


func capture_stash() -> void:
	Profile.current = Profile.new()
	var p := Profile.current
	var s: StashScreen = STASH_SCENE.instantiate()
	root.add_child(s)
	for i in 5:
		await process_frame
	for inv: Inventory in [p.stash, p.loadout]:
		for it in inv.items():
			inv.remove(it)
	var rifle := fitted_rifle()
	var pistol := ItemStack.new(ItemRegistry.get_def(&"pistol"))
	p.stash.auto_place(rifle)
	p.stash.auto_place(pistol)
	p.stash.auto_place(ItemStack.new(ItemRegistry.get_def(&"suppressor")))
	s.note_focus(rifle)
	for i in 5:
		await process_frame
	shot("stash-rifle")
	s.note_focus(pistol)
	for i in 5:
		await process_frame
	shot("stash-pistol-opt-crossed-out")
	s.queue_free()
	for i in 3:
		await process_frame


## OUT, or the directory given as `-- --out=<dir>` (e.g. res://test-results/attachments-ui for committed evidence).
func _out_dir() -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			return a.trim_prefix("--out=")
	return OUT


func shot(name: String) -> void:
	var path := ProjectSettings.globalize_path(_out_dir() + "/" + name + ".png")
	var img := root.get_texture().get_image()
	if img.save_png(path) != OK:
		_failed = true
	print("saved %s (%dx%d)" % [path, img.get_width(), img.get_height()])
