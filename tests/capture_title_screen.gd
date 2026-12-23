extends SceneTree
## Windowed capture of the title screen and its Settings page (#817). Needs a display:
##   godot --path . -s tests/capture_title_screen.gd
## Saves test-results/title-screen/{title,settings}.png.


func _initialize() -> void:
	await process_frame
	var screen: TitleScreen = load(Boot.TITLE_SCENE).instantiate()
	root.add_child(screen)
	var ok: bool = await _shot("title")
	screen.open_settings()
	ok = await _shot("settings") and ok
	quit(0 if ok else 1)


func _shot(file: String) -> bool:
	for i in 10:
		await process_frame
	var dir := ProjectSettings.globalize_path("res://test-results/title-screen")
	DirAccess.make_dir_recursive_absolute(dir)
	var ok := root.get_texture().get_image().save_png("%s/%s.png" % [dir, file]) == OK
	print("capture_title_screen: %s saved=%s size=%s" % [file, ok, root.get_texture().get_size()])
	return ok
