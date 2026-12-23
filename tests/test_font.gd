extends SceneTree
## Headless pixel-font tests (#56): the bundled Silkscreen font is the project's default theme font, it is rasterized
## with antialiasing, hinting and subpixel positioning off (every glyph pixel fully on or off at the UI sizes), every
## UI text path (Labels, Buttons, draw_string through ThemeDB.fallback_font) resolves to it, and the window keeps the
## 640x360 viewport stretch with integer scaling (the default 1280x720 window is an exact 2x). Run:
## godot --headless --path . -s tests/test_font.gd. Exits 1 on any failed check.

const FONT_PATH := "res://assets/fonts/silkscreen.res"
const SIZES := [8, 16] # every font size the UI uses: 8 (labels, toasts, HUD) and 16 (raid timer, raid result)

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_the_project_default_theme_font_is_the_bundled_pixel_font()
	test_the_font_is_imported_with_antialiasing_hinting_and_subpixel_off()
	test_glyphs_rasterize_with_no_partial_pixels()
	await test_labels_buttons_and_draw_string_use_the_pixel_font()
	test_only_whole_pixel_font_sizes_are_used_in_ui_code()
	test_the_window_keeps_integer_viewport_scaling_at_2x()
	await test_text_does_not_run_into_the_minimap_timer_or_credits()
	test_the_license_is_bundled_next_to_the_font()
	test_the_font_needs_no_import_step()
	test_stack_counts_fit_inside_the_item_rect()
	await test_trader_tab_text_fits_the_viewport()
	await test_stash_screen_buttons_do_not_overlap()
	await test_pause_menu_pages_fit_the_viewport()
	test_tutorial_prompts_fit_the_viewport()
	await test_esc_menu_hint_string_fits_the_viewport()
	test_map_location_names_fit_the_viewport_and_panels()
	print("font tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		print("FAIL: " + msg)


func test_the_project_default_theme_font_is_the_bundled_pixel_font() -> void:
	check(ProjectSettings.get_setting("gui/theme/custom_font", "") == FONT_PATH,
			"project setting gui/theme/custom_font is %s" % FONT_PATH)
	var f := ThemeDB.fallback_font
	check(f != null and f.resource_path == FONT_PATH, "ThemeDB.fallback_font is the bundled pixel font (got %s)" % (f.resource_path if f else "null"))


func test_the_font_is_imported_with_antialiasing_hinting_and_subpixel_off() -> void:
	var f := load(FONT_PATH) as FontFile
	check(f != null, "the font loads as a FontFile")
	if f == null:
		return
	check(f.antialiasing == TextServer.FONT_ANTIALIASING_NONE, "antialiasing is off")
	check(f.hinting == TextServer.HINTING_NONE, "hinting is off")
	check(f.subpixel_positioning == TextServer.SUBPIXEL_POSITIONING_DISABLED, "subpixel positioning is off")
	check(not f.multichannel_signed_distance_field, "no MSDF (it would smooth glyph edges)")
	check(not f.generate_mipmaps, "no mipmaps")
	check(not f.allow_system_fallback, "no system font fallback (a fallback glyph would come from a smooth system font)")
	var missing := ""
	for c in range(32, 127):
		if not f.has_char(c):
			missing += char(c)
	check(missing == "", "every printable ASCII glyph is in the font (missing: '%s')" % missing)
	check(f.has_char(0x2014), "the em dash used by the vault door label is in the font")
	# Every character in a string literal in the game scripts (comments skipped) has a glyph.
	var lit_re := RegEx.create_from_string("\"((?:[^\"\\\\]|\\\\.)*)\"")
	var absent := {}
	for path in _gd_files("res://scripts"):
		for line in FileAccess.get_file_as_string(path).split("\n"):
			var code := line.split("#")[0] if not line.contains("\"") else line
			if code.strip_edges().begins_with("#"):
				continue
			for m in lit_re.search_all(code):
				var lit := m.get_string(1)
				for i in lit.length():
					var c := lit.unicode_at(i)
					if c >= 32 and not f.has_char(c):
						absent[char(c)] = path
	check(absent.is_empty(), "every character in the scripts' string literals has a glyph (missing: %s)" % [absent])


## Rasterizes the printable ASCII range at each UI size and counts glyph-atlas pixels whose alpha is neither 0 nor 1.
## An antialiased font leaves grey edge pixels that blur when upscaled; a crisp pixel font leaves none.
func test_glyphs_rasterize_with_no_partial_pixels() -> void:
	var f := load(FONT_PATH) as FontFile
	if f == null:
		check(false, "the font loads for rasterizing")
		return
	for size: int in SIZES:
		var key := Vector2i(size, 0)
		f.render_range(0, key, 32, 126)
		var lit := 0
		var partial := 0
		for t in f.get_texture_count(0, key):
			var im: Image = f.get_texture_image(0, key, t)
			if im == null:
				continue
			for y in im.get_height():
				for x in im.get_width():
					var a := im.get_pixel(x, y).a
					if a > 0.0:
						lit += 1
						if a < 1.0:
							partial += 1
		check(lit > 0, "size %d: glyphs rasterize (%d lit pixels)" % [size, lit])
		check(partial == 0, "size %d: no partial (antialiased) glyph pixels (got %d)" % [size, partial])
	# The fallback default font would fail the same check: proves the check can fail.
	var smooth := f.duplicate() as FontFile
	smooth.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	smooth.render_range(0, Vector2i(8, 0), 32, 126)
	var grey := 0
	for t in smooth.get_texture_count(0, Vector2i(8, 0)):
		var im: Image = smooth.get_texture_image(0, Vector2i(8, 0), t)
		for y in im.get_height():
			for x in im.get_width():
				var a := im.get_pixel(x, y).a
				if a > 0.0 and a < 1.0:
					grey += 1
	check(grey > 0, "control: the same font with antialiasing on does leave partial pixels (%d)" % grey)


func test_labels_buttons_and_draw_string_use_the_pixel_font() -> void:
	var host := Control.new()
	root.add_child(host)
	var label := Label.new()
	label.text = "HP 100/100"
	label.add_theme_font_size_override("font_size", 8)
	host.add_child(label)
	var button := Button.new()
	button.text = "Start Raid"
	host.add_child(button)
	await process_frame
	check(label.get_theme_font("font").resource_path == FONT_PATH, "a Label uses the pixel font")
	check(button.get_theme_font("font").resource_path == FONT_PATH, "a Button uses the pixel font")
	check(host.get_theme_default_font().resource_path == FONT_PATH, "the theme default font is the pixel font")
	host.free()
	# The stash screen, loot panel, HUD raid panel, damage numbers, extract zones and the power switch draw text with
	# ThemeDB.fallback_font; the custom_font setting replaces exactly that font.
	# Every draw_string / draw_string_outline / get_string_size call passes a font named `font` (assigned from
	# ThemeDB.fallback_font) or ThemeDB.fallback_font itself, and nothing loads or overrides another font.
	var call_re := RegEx.create_from_string("draw_string(?:_outline)?\\(\\s*([^,)]*)")
	var assign_re := RegEx.create_from_string("var font\\b[^=]*:?=\\s*(.+)$")
	var calls := 0
	var stray: Array[String] = []
	var files := _gd_files("res://scripts")
	files.append_array(["res://scenes/main.tscn", "res://scenes/stash_screen.tscn", "res://scenes/boot.tscn"])
	for path in files:
		var text := FileAccess.get_file_as_string(path)
		for m in call_re.search_all(text):
			calls += 1
			var arg := m.get_string(1).strip_edges()
			if not arg.ends_with("font") and arg != "ThemeDB.fallback_font" and not arg.begins_with("\""):
				stray.append("%s: %s" % [path.get_file(), arg])
		for line in text.split("\n"):
			var a := assign_re.search(line.strip_edges())
			if a != null and a.get_string(1).strip_edges() != "ThemeDB.fallback_font":
				stray.append("%s: var font = %s" % [path.get_file(), a.get_string(1)])
		for banned in ["FontFile", "SystemFont", "FontVariation", "add_theme_font_override", "theme_override_fonts/", ".ttf\"", ".fnt\""]:
			if text.contains(banned):
				stray.append("%s: %s" % [path.get_file(), banned])
	check(calls > 10, "text draw calls found (%d)" % calls)
	check(stray.is_empty(), "every text draw uses ThemeDB.fallback_font (the pixel font) and no other font is loaded or set %s" % [stray])


## Silkscreen is drawn on an 8 px em: only multiples of 8 land every glyph pixel on a screen pixel.
func test_only_whole_pixel_font_sizes_are_used_in_ui_code() -> void:
	var bad: Array[String] = []
	var size_re := RegEx.create_from_string("font_size\"?, (\\d+)\\)|font_size = (\\d+)")
	# draw_string(font, pos, text, alignment, width, font_size, ...): the size follows the alignment and the width.
	var draw_re := RegEx.create_from_string("HORIZONTAL_ALIGNMENT_\\w+, [^,]+, (\\d+)")
	var stack_re := RegEx.create_from_string("draw_stack\\([^)]*, (\\d+)\\)|font_size := (\\d+)")
	var files := _gd_files("res://scripts")
	files.append("res://scenes/main.tscn")
	for path in files:
		var lines := FileAccess.get_file_as_string(path).split("\n")
		for i in lines.size():
			for m in size_re.search_all(lines[i]):
				var v := int(m.get_string(1) if m.get_string(1) != "" else m.get_string(2))
				if v % 8 != 0:
					bad.append("%s:%d size %d" % [path, i + 1, v])
			for m in draw_re.search_all(lines[i]):
				var v := int(m.get_string(1))
				if v % 8 != 0:
					bad.append("%s:%d draw size %d" % [path, i + 1, v])
	check(bad.is_empty(), "every UI font size is a multiple of 8 %s" % [bad])


func test_the_window_keeps_integer_viewport_scaling_at_2x() -> void:
	var vw: int = ProjectSettings.get_setting("display/window/size/viewport_width")
	var vh: int = ProjectSettings.get_setting("display/window/size/viewport_height")
	var ww: int = ProjectSettings.get_setting("display/window/size/window_width_override")
	var wh: int = ProjectSettings.get_setting("display/window/size/window_height_override")
	check(vw == 640 and vh == 360, "viewport is 640x360")
	check(ProjectSettings.get_setting("display/window/stretch/mode") == "viewport", "stretch mode is viewport (text is drawn at 640x360, then upscaled)")
	check(ProjectSettings.get_setting("display/window/stretch/scale_mode") == "integer", "stretch scale mode is integer (no fractional scale in fullscreen)")
	check(ww == vw * 2 and wh == vh * 2, "the default window is an exact 2x (%dx%d)" % [ww, wh])
	check(ProjectSettings.get_setting("rendering/textures/canvas_textures/default_texture_filter") == 0, "default canvas texture filter is nearest")
	check(root.content_scale_mode == Window.CONTENT_SCALE_MODE_VIEWPORT, "the root window renders through a 640x360 viewport")
	check(root.content_scale_stretch == Window.CONTENT_SCALE_STRETCH_INTEGER, "the root window stretches by whole factors")
	check(root.content_scale_size == Vector2i(640, 360), "the root content size is 640x360")


## The pixel font is wider than the old built-in font: the HUD readout wraps left of the minimap and the raid
## timer, and the stash help line ends before the credits readout.
func test_text_does_not_run_into_the_minimap_timer_or_credits() -> void:
	var font := ThemeDB.fallback_font
	var main: Node = load("res://scenes/main.tscn").instantiate()
	var hud_label := main.get_node("HUD/Label") as Label
	var minimap_left := 640.0 - Minimap.MARGIN - Minimap.VIEW.x
	var timer_left := 640.0 - 8.0 - font.get_string_size("88:88", HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
	check(hud_label.autowrap_mode != TextServer.AUTOWRAP_OFF, "the HUD readout wraps")
	check(hud_label.offset_right <= minimap_left and hud_label.offset_right <= timer_left,
			"the HUD readout ends at x %d, left of the minimap (%d) and the raid timer (%d)" % [hud_label.offset_right, minimap_left, timer_left])
	main.free()
	Profile.save_path = "user://test_font_tmp.json"
	Profile.current = Profile.new()
	var screen: Control = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	await process_frame
	var help: Label = null
	var credits: Label = null
	for c in screen.get_children():
		if c is Label and c.text.begins_with("Click:"):
			help = c
		elif c is Label and c.text.to_lower().contains("credits"):
			credits = c
	check(help != null and credits != null, "the stash help and credits labels exist")
	if help != null and credits != null:
		var help_end := help.position.x + font.get_string_size(help.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
		check(help_end < credits.position.x, "the stash help line ends at x %d, before the credits at x %d" % [help_end, credits.position.x])
	screen.free()
	Profile.current = null
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_font_tmp.json"))


## Widest line of `text` at `size`, in px.
func _text_width(text: String, size: int) -> float:
	var w := 0.0
	for line in text.split("\n"): # an escape, not a raw line break: a Windows checkout turns that into \r\n
		w = maxf(w, ThemeDB.fallback_font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x)
	return w


## Every visible Label/Button/CheckBox under `node`: the text (and its box) must stay inside the 640x360 viewport.
func _check_text_inside_viewport(tag: String, node: Node) -> void:
	var stack: Array[Node] = [node]
	var seen := 0
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		stack.append_array(n.get_children())
		if not (n is Control and n.is_visible_in_tree()) or not (n is Label or n is Button):
			continue
		seen += 1
		var r: Rect2 = n.get_global_rect()
		var fs: int = n.get_theme_font_size("font_size")
		var text_end := r.position.x + _text_width(n.text, fs)
		check(text_end <= 640.0 and r.end.x <= 640.0 and r.end.y <= 360.0,
				"%s '%s' ends at x %d (box x %d, bottom %d), inside 640x360" % [tag, n.text.replace("\n", " / "), text_end, r.end.x, r.end.y])
	check(seen > 0, tag + " has visible text to check")


## The trader tab (#56 review finding): the hint at x=470 once ran past the viewport edge in the pixel font, and a
## stock button once grew wider than its 150 px row because its minimum size was computed at the 16 px default.
func test_trader_tab_text_fits_the_viewport() -> void:
	Profile.save_path = "user://test_font_tmp.json"
	Profile.current = Profile.new()
	var screen: Control = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	await process_frame
	screen.set_trader_open(true)
	await process_frame
	await process_frame
	_check_text_inside_viewport("trader tab", screen)
	screen.free()
	# Levels are uncapped (#158): the longest level label (level 9999) must still fit.
	Profile.current = Profile.new()
	Profile.current.xp = Profile.MAX_XP
	screen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	await process_frame
	_check_text_inside_viewport("stash level 9999", screen)
	screen.free()
	Profile.current = Profile.new()
	screen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	await process_frame
	screen.set_trader_open(true)
	await process_frame
	await process_frame
	var panel: Control = screen._trader_panel
	for c in panel.get_children():
		if c is Button:
			check(c.size.x <= 150.0 and c.size.y <= 20.0, "trader row '%s' keeps its 150x16 row (is %dx%d)" % [c.text, c.size.x, c.size.y])
			if c.get_child_count() > 0: # a stock row: text is left-aligned and must clear the icon at x=134
				var left: float = c.get_theme_stylebox("normal").get_margin(SIDE_LEFT)
				var end: float = left + _text_width(c.text, 8)
				check(end <= c.get_child(0).position.x, "trader row '%s' text ends at x %d, left of its icon at x %d" % [c.text, end, c.get_child(0).position.x])
	screen.free()
	Profile.current = null
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_font_tmp.json"))


## No two visible stash-screen buttons may intersect, with the trader tab closed and open (the Replay tutorial and
## Start Raid boxes once overlapped by 5 px because their size was set before the 8 px font override applied).
func test_stash_screen_buttons_do_not_overlap() -> void:
	Profile.save_path = "user://test_font_tmp.json"
	Profile.current = Profile.new()
	var screen: Control = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	await process_frame
	for trader_open in [false, true]:
		screen.set_trader_open(trader_open)
		await process_frame
		await process_frame
		var rects: Array = []
		var stack: Array[Node] = [screen]
		while not stack.is_empty():
			var n: Node = stack.pop_back()
			stack.append_array(n.get_children())
			if n is Button and n.is_visible_in_tree():
				rects.append([n.text, n.get_global_rect()])
		check(rects.size() >= 3, "trader %s: the stash screen has %d visible buttons" % [trader_open, rects.size()])
		for i in rects.size():
			for j in range(i + 1, rects.size()):
				check(not (rects[i][1] as Rect2).intersects(rects[j][1]),
						"trader %s: '%s' %s and '%s' %s do not intersect" % [trader_open, rects[i][0], rects[i][1], rects[j][0], rects[j][1]])
	screen.free()
	Profile.current = null
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_font_tmp.json"))


## The Esc menu (#108) pages are centred panels; none may run off the viewport in the wider font.
func test_pause_menu_pages_fit_the_viewport() -> void:
	var menu := PauseMenu.new()
	root.add_child(menu)
	await process_frame
	menu.open()
	for page in ["main", "settings", "controls"]:
		menu._show(page)
		await process_frame
		await process_frame
		var r: Rect2 = menu._panel.get_global_rect()
		check(r.position.x >= 0.0 and r.position.y >= 0.0 and r.end.x <= 640.0 and r.end.y <= 360.0,
				"the pause menu %s page panel %s is inside 640x360" % [page, r])
		_check_text_inside_viewport("pause menu " + page, menu)
	var prev_device := InputDevice.current
	InputDevice.current = InputDevice.PAD
	menu._show("controls")
	await process_frame
	await process_frame
	var pr: Rect2 = menu._panel.get_global_rect()
	check(pr.position.x >= 0.0 and pr.position.y >= 0.0 and pr.end.x <= 640.0 and pr.end.y <= 360.0,
			"the pause menu controls page (pad) panel %s is inside 640x360" % pr)
	_check_text_inside_viewport("pause menu controls (pad)", menu)
	InputDevice.current = prev_device
	menu.free()


## The guided-raid prompts (#103) are centred at the top; the widest, plus the debug skip line, must fit.
func test_tutorial_prompts_fit_the_viewport() -> void:
	for id in TutorialPrompts.PROMPTS:
		for pad in [false, true]:
			var text := TutorialPrompts.text_for(id, pad)
			var w := _text_width(text + "
debug: F8 skip tutorial", 8) + 6.0 # 3 px outline each side
			check(w <= 640.0, "tutorial prompt '%s' (pad %s) is %d px wide (with outline), inside 640" % [id, pad, w])


func test_the_license_is_bundled_next_to_the_font() -> void:
	var lic := FileAccess.get_file_as_string("res://assets/fonts/silkscreen-OFL.txt")
	check(lic.contains("SIL Open Font License, Version 1.1"), "the OFL 1.1 license text sits next to the font")


## A fresh clone reads gui/theme/custom_font before the importer runs: the font must be a saved resource, not an
## imported .ttf (which logged "Error loading custom project font" on a fresh clone's first --import).
func test_the_font_needs_no_import_step() -> void:
	check(FONT_PATH.ends_with(".res") and FileAccess.file_exists(FONT_PATH), "the font is a saved FontFile resource (%s)" % FONT_PATH)
	check(not FileAccess.file_exists(FONT_PATH + ".import"), "the font has no .import file (nothing to import first)")
	check(FileAccess.file_exists("res://assets/fonts/src/.gdignore"), "the TTF source folder is ignored by Godot (never imported)")
	var f := load(FONT_PATH) as FontFile
	check(f != null and f.data.size() > 1000, "the font resource embeds the TTF data")


## Stack counts print as digits in the bottom-right of the item rect (ItemIcons.draw_stack). Every count up to each
## item's max stack, plus a 1 px outline each side, fits the smallest item rect: 16 px in the loot panel.
func test_stack_counts_fit_inside_the_item_rect() -> void:
	var font := ThemeDB.fallback_font
	var rect_w := float(LootPanel.CELL - 2)
	var worst := ""
	var worst_w := 0.0
	for d: ItemDef in ItemRegistry.all():
		for n in range(2, d.max_stack + 1):
			var t := ItemIcons.cell_count_text(n)
			var w := font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
			if w > worst_w:
				worst_w = w
				worst = t
	check(worst != "", "some item stacks (the check is not empty)")
	check(worst_w + 1.0 <= rect_w, "the widest stack count '%s' (%d px + 1 px outline) fits the %d px item rect" % [worst, worst_w, rect_w])
	check(ItemIcons.count_text(60) == "x60", "the tooltip still prints x60")


func _gd_files(dir: String) -> Array[String]:
	var out: Array[String] = []
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".gd"):
			out.append(dir.path_join(f))
	for d in DirAccess.get_directories_at(dir):
		out.append_array(_gd_files(dir.path_join(d)))
	return out


## #186: the "Esc: menu" hint (stash screen and raid HUD) stays inside the 640x360 viewport.
func test_esc_menu_hint_string_fits_the_viewport() -> void:
	Profile.save_path = "user://test_font_tmp.json"
	Profile.current = Profile.new()
	var w := ThemeDB.fallback_font.get_string_size("Esc: menu", HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	var hud: Node = load("res://scenes/main.tscn").instantiate()
	var screen: Control = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(hud)
	root.add_child(screen)
	await process_frame
	await process_frame
	var hud_hint := _find_label_text(hud, "Esc: menu")
	var stash_hint := _find_label_text(screen, "Esc: menu")
	check(hud_hint != null and stash_hint != null, "both 'Esc: menu' hints exist")
	if hud_hint != null and stash_hint != null:
		check(stash_hint.position.x + w <= 640.0, "the stash 'Esc: menu' hint (%d px wide at x=%d) fits 640 wide" % [w, stash_hint.position.x])
		check(hud_hint.position.x + w <= 640.0, "the HUD 'Esc: menu' hint (x=%d) fits 640 wide" % hud_hint.position.x)
	hud.free()
	screen.free()
	Profile.current = null
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_font_tmp.json"))


## Location names on the maps are never cut off (#311): every dock name fits the sector map's panel (list rows left of
## the map, dot labels inside it), the flight view's world label (the waypoint form, the widest) fits the 640x360
## viewport wherever NavMarkers leaves a dock on screen, and the raid minimap draws no text at all.
func test_map_location_names_fit_the_viewport_and_panels() -> void:
	var view := Rect2(Vector2.ZERO, NavInfo.VIEW)
	var rows_ok := true
	var dots_ok := true
	var world_ok := true
	var any_world := false
	for d in Sector.docks():
		var row_w := NavInfo.text_width(d.title + "  [WP]")
		rows_ok = rows_ok and NavMap.LIST_X + row_w <= NavMap.MAP_RECT.position.x
		var lr := NavMap.label_rect(d.title, NavMap.map_point(d.position))
		dots_ok = dots_ok and NavMap.MAP_RECT.encloses(lr) and view.encloses(lr)
		# Sweep the ship around the dock: whenever no edge marker is made for it, its world label must be fully visible.
		for dx in range(-340, 341, 20):
			for dy in range(-200, 201, 10):
				var ship: Vector2 = d.position - Vector2(dx, dy)
				var shown := true
				for m in NavMarkers.layout(ship, 100.0):
					if m.id == d.id:
						shown = false
				if shown:
					any_world = true
					var wl := NavMap.world_label_rect(NavMap.world_label_text(d.title, true), NavInfo.VIEW * 0.5 + Vector2(dx, dy))
					world_ok = world_ok and view.encloses(wl)
	check(rows_ok, "every sector map list row (with its [WP] tag) stays left of the map panel")
	check(dots_ok, "every dock label on the sector map stays inside the map panel and the viewport")
	check(any_world and world_ok, "a dock's world label is fully inside 640x360 whenever it is drawn there")
	var src := FileAccess.get_file_as_string("res://scripts/hud/minimap.gd")
	check(not src.contains("draw_string"), "the raid minimap draws no text, so no location name can clip there")


func _find_label_text(n: Node, text: String) -> Label:
	if n is Label and n.text == text:
		return n
	for c in n.get_children():
		var l := _find_label_text(c, text)
		if l != null:
			return l
	return null
