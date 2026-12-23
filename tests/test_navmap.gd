extends SceneTree
## Headless overworld navigation tests (#203): edge markers to off-screen docks (direction and text), the sector map on
## M (every dock listed, M and Esc close it), the first-undock hint (once, saved), the sector_map binding, and that
## every new label fits 640x360 in the pixel font. Run: godot --headless --path . -s tests/test_navmap.gd

const SPACE := preload("res://scenes/space_map.tscn")
const TMP := "user://test_navmap_tmp.json"
const VIEW := Rect2(0, 0, 640, 360)

var _failures := 0
var _checks := 0
var _went := ""


func _initialize() -> void:
	await process_frame
	SpaceCombat.test_spawn_count = 0 # no pirates: the navigation tests stay deterministic (#161)
	Profile.save_path = TMP
	Profile.current = Profile.new()
	test_fuel_cost_and_entries()
	test_km_detail_and_dock_color()
	test_marker_points_at_an_off_screen_dock()
	test_docks_on_screen_get_no_marker()
	test_every_off_screen_dock_gets_a_marker()
	test_marker_unreachable_is_flagged()
	test_markers_and_labels_fit_everywhere()
	test_markers_do_not_overlap_each_other()
	test_sector_map_binding()
	await test_m_opens_and_closes_the_sector_map()
	await test_sector_map_lists_every_dock()
	await test_first_undock_hint_shows_once_and_is_saved()
	await test_undock_hint_rewords_on_device_change()
	await test_flight_prompts_sequence()
	await test_flight_prompts_once_saved_and_old_saves()
	await test_hint_survives_the_map_and_tow_screen()
	await test_pad_opens_and_closes_the_sector_map()
	test_old_save_without_the_flag_loads_unseen()
	await test_hud_wiring()
	await test_hint_and_map_labels_fit()
	await test_markers_never_cover_the_undock_hint()
	await test_nav_markers_refresh()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("navmap tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)



func test_undock_hint_rewords_on_device_change() -> void:
	InputDevice.current = InputDevice.KBM
	var m := make_space(true, false)
	await process_frame
	m._advance_flight_prompt() # past the thrust prompt, to the map one
	check(m._undock_hint.visible and m._undock_hint_text.text.contains("M: sector map"), "the undock hint names the map key on keyboard")
	var b := InputEventJoypadButton.new()
	b.button_index = JOY_BUTTON_A
	b.pressed = true
	InputDevice.note(b)
	check(m._undock_hint_text.text.contains("L3: sector map") and not m._undock_hint_text.text.contains("M: sector map"), "while shown, the hint re-words for the pad")
	var k := InputEventKey.new()
	k.keycode = KEY_E
	k.pressed = true
	InputDevice.note(k)
	check(m._undock_hint_text.text.contains("M: sector map"), "and back to the key")
	await finish(m)


func make_space(tutorial_done := true, seen := true) -> SpaceMap:
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	_went = ""
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP)) # nothing saved yet
	Profile.current = Profile.new()
	Profile.current.tutorial_done = tutorial_done
	Profile.current.undock_hint_seen = seen
	Profile.current.flight_prompts_pending = tutorial_done # what finish_tutorial(true) sets (#693)
	var m: SpaceMap = SPACE.instantiate()
	m.scene_changer = func(path: String) -> void: _went = path
	root.add_child(m)
	return m


func finish(m: SpaceMap) -> void:
	m.queue_free()
	ShipState.snapshot = {}
	await process_frame


func action_event(action: StringName) -> InputEventAction:
	var ev := InputEventAction.new()
	ev.action = action
	ev.pressed = true
	return ev


func marker_for(markers: Array[Dictionary], id: StringName) -> Dictionary:
	for m in markers:
		if m.id == id:
			return m
	return {}


func test_km_detail_and_dock_color() -> void:
	check(NavInfo.PX_PER_KM == 100.0, "fixture: 100 px per km (edge values below assume it)")
	var edges := {0.0: 0, 49.0: 0, 50.0: 1, 149.0: 1, 150.0: 2}
	for px: float in edges:
		check(NavInfo.km(px) == edges[px], "km(%d px) rounds to %d" % [px, edges[px]])
	check(NavInfo.detail({"km": 17, "fuel": 20}) == "17 km  fuel 20", "detail formats '17 km  fuel 20'")
	check(NavInfo.detail({"km": 0, "fuel": 0}) == "0 km  fuel 0", "detail of the hub-to-itself entry is '0 km  fuel 0'")
	var hub := NavInfo.dock_color(Sector.HUB)
	var derelict := NavInfo.dock_color(Sector.DERELICT)
	check(hub == Color(0.3, 0.8, 1.0), "the hub dock is the hub colour")
	check(derelict != hub and derelict == Color(0.9, 0.5, 0.3), "a derelict dock gets a different colour than the hub")


func test_fuel_cost_and_entries() -> void:
	check(NavInfo.fuel_cost(0.0) == 0 and NavInfo.fuel_cost(Sector.DOCK_RADIUS) == 0, "docking range costs no fuel")
	var d := 1000.0
	var expect := ceili((d - Sector.DOCK_RADIUS) * ShipState.FUEL_PER_SEC / ShipState.MAX_SPEED)
	check(NavInfo.fuel_cost(d) == expect and expect > 0, "1000 px costs %d fuel (a straight burn at top speed, rounded up)" % expect)
	var hub := Sector.dock_by_id(&"hub")
	var es := NavInfo.entries(hub.position)
	check(es.size() == Sector.docks().size(), "one entry per dock in Sector")
	check(es[0].id == &"hub" and es[0].fuel == 0 and es[0].km == 0, "the hub is 0 km and 0 fuel from itself")
	var a := Sector.dock_by_id(&"derelict_a")
	check(es[1].distance == hub.position.distance_to(a.position) and es[1].fuel == NavInfo.fuel_cost(es[1].distance), "a derelict's entry carries its distance and fuel")


func test_marker_points_at_an_off_screen_dock() -> void:
	var hub := Sector.dock_by_id(&"hub")
	var a := Sector.dock_by_id(&"derelict_a")
	var ship := hub.position + Sector.UNDOCK_OFFSET
	var ms := NavMarkers.layout(ship, ShipState.MAX_FUEL)
	var m := marker_for(ms, &"derelict_a")
	check(not m.is_empty(), "a derelict off screen gets an edge marker")
	var want := (a.position - ship).normalized()
	check(m.dir.is_equal_approx(want), "the marker direction is the bearing to the derelict (%s)" % [m.dir])
	check(m.dir.x > 0.0 and m.dir.y < 0.0, "the Freighter is up and to the right of the hub")
	var tip: Vector2 = m.tip
	var from_center: Vector2 = (tip - Vector2(320, 180)).normalized()
	check(from_center.is_equal_approx(want), "the arrow tip lies on the line from the ship to the dock")
	var on_edge := is_equal_approx(tip.x, NavMarkers.AREA.end.x) or is_equal_approx(tip.y, NavMarkers.AREA.position.y)
	check(on_edge and VIEW.has_point(tip), "the arrow sits on the screen edge (%s)" % [tip])
	var dist := ship.distance_to(a.position)
	check(m.lines[0] == "Derelict Freighter", "the marker names the dock")
	check(m.lines[1] == "%d km  fuel %d" % [roundi(dist / 100.0), NavInfo.fuel_cost(dist)], "the marker shows distance and fuel: '%s'" % m.lines[1])
	check(m.lines[1].contains(str(NavInfo.fuel_cost(dist))) and NavInfo.fuel_cost(dist) > 0, "the fuel cost is non-zero for a far dock")


func test_docks_on_screen_get_no_marker() -> void:
	var hub := Sector.dock_by_id(&"hub")
	var ms := NavMarkers.layout(hub.position + Vector2(40, 30), ShipState.MAX_FUEL)
	check(marker_for(ms, &"hub").is_empty(), "a dock on screen has no edge marker (its name is drawn in the world)")
	check(not marker_for(ms, &"derelict_b").is_empty(), "the others still do")
	# Just off the edge: the dock's world label would be cut off, so it is marked.
	var edge := NavMarkers.layout(hub.position + Vector2(320 + 10, 0), ShipState.MAX_FUEL)
	check(not marker_for(edge, &"hub").is_empty(), "a dock at the very edge of the screen is marked")


func test_every_off_screen_dock_gets_a_marker() -> void:
	var ms := NavMarkers.layout(Vector2(0, 3000), ShipState.MAX_FUEL)
	check(ms.size() == Sector.docks().size(), "in the far corner every dock has a marker (%d)" % ms.size())
	var seen := {}
	for m in ms:
		seen[m.id] = true
	var all := true
	for d in Sector.docks():
		all = all and seen.has(d.id)
	check(all, "the markers cover the hub and both derelicts")


func test_marker_unreachable_is_flagged() -> void:
	var ms := NavMarkers.layout(Vector2(0, 3000), 1.0)
	var m := marker_for(ms, &"derelict_b")
	check(not m.reachable and m.color == NavInfo.LOW_COLOR, "a dock beyond the tank is flagged red")
	ms = NavMarkers.layout(Vector2(0, 3000), ShipState.MAX_FUEL)
	check(marker_for(ms, &"hub").reachable, "a dock within the tank is not")


func test_markers_and_labels_fit_everywhere() -> void:
	# Sweep the whole sector: every marker's text rect sits inside the screen and the arrow area, never over the HUD rows.
	var worst := 0.0
	var bad := 0
	var n := 0
	for x in range(0, 4001, 200):
		for y in range(0, 3001, 200):
			for m in NavMarkers.layout(Vector2(x, y), 50.0):
				n += 1
				var r: Rect2 = m.text_rect
				worst = maxf(worst, r.size.x)
				if not (VIEW.encloses(r) and NavMarkers.TEXT_AREA.encloses(r)) or not NavMarkers.AREA.grow(0.01).has_point(m.tip):
					bad += 1
	check(n > 0 and bad == 0, "all %d markers across the sector sit inside 640x360 and clear of the HUD rows (%d bad)" % [n, bad])
	check(worst <= 140.0, "the widest marker text is %d px" % worst)
	for d in Sector.docks():
		check(NavInfo.text_width(d.title) + 8.0 <= 640.0, "'%s' fits (%d px)" % [d.title, NavInfo.text_width(d.title)])


func test_sector_map_binding() -> void:
	check(InputMap.has_action("sector_map"), "sector_map is a real input action")
	var keys := []
	var pad := []
	for e in InputMap.action_get_events(&"sector_map"):
		if e is InputEventKey:
			keys.append(e.physical_keycode)
		elif e is InputEventJoypadButton:
			pad.append(e.button_index)
	check(keys == [KEY_M] and pad.size() == 1, "sector_map is M and one pad button (got %s / %s)" % [keys, pad])
	var clash := []
	for a in InputMap.get_actions():
		if a == &"sector_map" or String(a).begins_with("ui_") or a == &"toggle_minimap": # M is the raid minimap; the map is space-only
			continue
		for e in InputMap.action_get_events(a):
			if e is InputEventJoypadButton and pad.has(e.button_index):
				clash.append(a)
			if e is InputEventKey and e.physical_keycode == KEY_M:
				clash.append(a)
	check(clash.is_empty(), "no other action shares sector_map's pad button or M (%s)" % [clash])


func test_m_opens_and_closes_the_sector_map() -> void:
	var m := make_space()
	await process_frame
	check(not m._nav_map.visible, "the sector map starts closed")
	m._unhandled_input(action_event(&"sector_map"))
	check(m._nav_map.visible, "M opens the sector map")
	var pos := m.ship.position
	m._unhandled_input(action_event(&"interact"))
	check(_went == "" and m._nav_map.visible, "E does nothing under the map (no docking)")
	m._unhandled_input(action_event(&"sector_map"))
	check(not m._nav_map.visible, "M closes it")
	m._unhandled_input(action_event(&"sector_map"))
	m._unhandled_input(action_event(&"ui_cancel"))
	check(not m._nav_map.visible, "Esc closes it")
	check(m.ship.position == pos, "opening and closing it does not move the ship")
	m.ship.fuel = 0.0
	m._unhandled_input(action_event(&"sector_map"))
	check(m._nav_map.visible, "the map opens when the tank is dry too")
	m._unhandled_input(action_event(&"ui_cancel"))
	m.beacon(1.0)
	m._unhandled_input(action_event(&"sector_map"))
	check(not m._nav_map.visible, "M does nothing while the tow screen is up")
	await finish(m)


func test_sector_map_lists_every_dock() -> void:
	var m := make_space()
	await process_frame
	m._unhandled_input(action_event(&"sector_map"))
	var ids := []
	for e in m._nav_map.entries:
		ids.append(e.id)
	var want := []
	for d in Sector.docks():
		want.append(d.id)
	check(ids == want and want.size() == 3, "the map lists every dock in Sector: %s" % [ids])
	var titles := []
	for e in m._nav_map.entries:
		titles.append(e.title)
	check(titles == ["Hub Station", "Derelict Freighter", "Derelict Cruiser"], "by name: %s" % [titles])
	var here: Vector2 = m.ship.position
	var a: Dictionary = m._nav_map.entries[1]
	check(a.fuel == NavInfo.fuel_cost(here.distance_to(Sector.dock_by_id(&"derelict_a").position)), "the fuel cost is from the ship's position")
	# Each dock has a dot inside the map rect.
	var inside := true
	for e in m._nav_map.entries:
		inside = inside and NavMap.MAP_RECT.has_point(NavMap.map_point(e.position))
	check(inside, "every dock is on the map")
	check(NavMap.MAP_RECT.has_point(NavMap.map_point(here)), "so is the ship")
	await finish(m)


func saved_seen() -> bool:
	return Profile.load_profile().undock_hint_seen


func test_first_undock_hint_shows_once_and_is_saved() -> void:
	var m := make_space(true, false)
	await process_frame
	check(m._undock_hint.visible, "the first time in space after the tutorial shows a prompt")
	m._advance_flight_prompt()
	for title in NavInfo.derelict_titles():
		check(m._undock_hint_text.text.contains(title), "the map prompt names '%s'" % title)
	check(not saved_seen(), "it is not saved as seen while the sequence is unfinished")
	m._physics_process(SpaceMap.UNDOCK_HINT_SECONDS - 1.0)
	check(m._undock_hint.visible and not saved_seen(), "still up, still unsaved, just before its time is out")
	m._physics_process(1.5) # map step done, dock step up
	m._physics_process(SpaceMap.UNDOCK_HINT_SECONDS + 0.5)
	check(not m._undock_hint.visible, "the sequence goes away after its time on screen")
	check(saved_seen(), "now it is saved in the profile as seen")
	await finish(m)
	var second := make_space(true, saved_seen())
	await process_frame
	check(not second._undock_hint.visible, "it never shows again once saved")
	await finish(second)
	var pending := make_space(false, false)
	await process_frame
	check(not pending._undock_hint.visible, "it waits for the tutorial to be done")
	await finish(pending)


func test_flight_prompts_sequence() -> void:
	var m := make_space(true, false)
	await process_frame
	check(m._undock_hint.visible and m._undock_hint_text.text.contains("thrust"), "1: thrust and steer first")
	m._physics_process(SpaceMap.UNDOCK_HINT_SECONDS + 0.1)
	check(m._undock_hint.visible and m._undock_hint_text.text.contains("sector map"), "2: then the map, one at a time")
	m._unhandled_input(action_event(&"sector_map")) # doing it ends it
	m._unhandled_input(action_event(&"sector_map"))
	m._physics_process(0.1)
	check(m._undock_hint.visible and m._undock_hint_text.text.contains("dock"), "3: then approaching and docking")
	check(not saved_seen(), "still unsaved before the last one")
	var d := Sector.dock_by_id(&"derelict_a")
	m.ship.place(d.position, 0.0)
	check(m.dock(), "docking works")
	check(not m._undock_hint.visible and saved_seen(), "docking ends the sequence and saves it")
	await finish(m)


func test_flight_prompts_once_saved_and_old_saves() -> void:
	var p := Profile.new()
	p.tutorial_done = false
	p.finish_tutorial(true) # the guided raid played out
	check(p.flight_prompts_pending, "the guided raid arms the flight prompts")
	var back := Profile.from_dict(p.to_dict())
	check(back.flight_prompts_pending, "armed survives save/load")
	back.mark_undock_hint_seen()
	check(not Profile.from_dict(back.to_dict()).flight_prompts_pending, "shown once: not armed after save/load")
	var skip := Profile.new()
	skip.tutorial_done = false
	skip.finish_tutorial()
	check(not skip.flight_prompts_pending, "a debug skip never arms it")
	var old := Profile.from_dict({"version": 1, "tutorial_done": true, "stash": [], "loadout": [], "pouch": []})
	check(old != null and not old.flight_prompts_pending, "an old save past the tutorial is not armed")
	var m := make_space(true, false)
	Profile.current.flight_prompts_pending = false
	m.queue_free()
	await process_frame
	var o: SpaceMap = SPACE.instantiate()
	root.add_child(o)
	await process_frame
	check(not o._undock_hint.visible, "an old save past the tutorial sees no flight prompts")
	await finish(o)


func test_hint_survives_the_map_and_tow_screen() -> void:
	var o := make_space(true, false)
	await process_frame
	o._physics_process(1.0)
	o._unhandled_input(action_event(&"sector_map"))
	check(not o._undock_hint.visible, "opening the map hides the hint")
	o._physics_process(SpaceMap.UNDOCK_HINT_SECONDS * 2.0) # a long look at the map: the hint's clock is stopped
	check(not saved_seen(), "time spent on the map does not use the hint up or save it as seen")
	o._unhandled_input(action_event(&"ui_cancel"))
	o._physics_process(0.1)
	check(o._undock_hint.visible, "closing the map brings the hint back")
	check(not saved_seen(), "and it is still not saved as seen")
	check(o._undock_hint_left > SpaceMap.UNDOCK_HINT_SECONDS - 1.2, "with its time left (%.1f s)" % o._undock_hint_left)
	o.ship.fuel = 0.0
	o.beacon(1.0)
	o._physics_process(SpaceMap.UNDOCK_HINT_SECONDS * 2.0)
	check(not o._undock_hint.visible and not saved_seen(), "the tow screen hides it without using it up either")
	o._close_tow_panel()
	for i in SpaceMap.FLIGHT_STEPS.size():
		o._physics_process(SpaceMap.UNDOCK_HINT_SECONDS + 1.0)
	check(not o._undock_hint.visible and saved_seen(), "once it has had its full time it goes and is saved")
	await finish(o)


func pad_event(button: JoyButton) -> InputEventJoypadButton:
	var ev := InputEventJoypadButton.new()
	ev.button_index = button
	ev.pressed = true
	return ev


func test_pad_opens_and_closes_the_sector_map() -> void:
	var m := make_space()
	await process_frame
	m._unhandled_input(pad_event(JOY_BUTTON_LEFT_STICK))
	check(m._nav_map.visible, "the left-stick click opens the sector map")
	m._unhandled_input(pad_event(JOY_BUTTON_LEFT_STICK))
	check(not m._nav_map.visible, "the left-stick click closes it")
	m._unhandled_input(pad_event(JOY_BUTTON_LEFT_STICK))
	m._unhandled_input(pad_event(JOY_BUTTON_START))
	check(not m._nav_map.visible, "Start closes it")
	m._unhandled_input(pad_event(JOY_BUTTON_LEFT_STICK))
	m._unhandled_input(pad_event(JOY_BUTTON_B))
	check(not m._nav_map.visible, "B closes it")
	await finish(m)


func test_old_save_without_the_flag_loads_unseen() -> void:
	var f := FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string('{"version":1,"stash":[],"loadout":[],"pouch":[]}')
	f.close()
	check(not Profile.load_profile().undock_hint_seen, "a save from before the hint loads as unseen")


func test_hud_wiring() -> void:
	var m := make_space()
	await process_frame
	m.ship.place(Sector.dock_by_id(&"hub").position + Sector.UNDOCK_OFFSET, 0.0)
	m._refresh_hud()
	var ids := []
	for k in m._nav_markers.markers:
		ids.append(k.id)
	check(ids == [&"derelict_a", &"derelict_b"], "the live HUD marks both derelicts from the hub: %s" % [ids])
	await finish(m)


func test_hint_and_map_labels_fit() -> void:
	var m := make_space(true, false)
	await process_frame
	var r := Rect2(m._undock_hint.position, m._undock_hint.get_combined_minimum_size())
	check(VIEW.encloses(r), "the undock hint panel (%s) sits inside the viewport" % [r])
	for step in SpaceMap.FLIGHT_STEPS:
		for scheme in [ShipData.SCHEME_FOUR_JET, ShipData.SCHEME_ROTATE_THRUST]:
			for pad in [false, true]:
				InputDevice.current = InputDevice.PAD if pad else InputDevice.KBM
				m._show_flight_step(SpaceMap.FLIGHT_STEPS.find(step))
				m._undock_hint_text.text = SpaceMap.flight_step_text(step, scheme)
				m._center_undock_hint()
				var pr := Rect2(m._undock_hint.position, m._undock_hint.get_combined_minimum_size())
				check(VIEW.encloses(pr) and pr.size.y >= 21.0, "prompt %s/%s/%s panel %s fits" % [step, scheme, pad, pr])
				check(not m._undock_hint_text.text.contains("?"), "prompt %s has every glyph: %s" % [step, m._undock_hint_text.text])
				for line in m._undock_hint_text.text.split("\n"):
					check(NavInfo.text_width(line) + 16.0 <= 640.0, "hint line '%s' is %d px" % [line, NavInfo.text_width(line)])
	InputDevice.current = InputDevice.KBM
	m._show_flight_step(0)
	m._unhandled_input(action_event(&"sector_map"))
	var map: NavMap = m._nav_map
	var ok := true
	for i in map.entries.size():
		var e: Dictionary = map.entries[i]
		var row_right := NavMap.LIST_X + maxf(NavInfo.text_width(e.title), NavInfo.text_width(NavInfo.detail(e)))
		ok = ok and row_right < NavMap.MAP_RECT.position.x
		var lr := NavMap.label_rect(e.title, NavMap.map_point(e.position))
		ok = ok and NavMap.MAP_RECT.encloses(lr)
		check(NavMap.LIST_Y + NavMap.ROW_H * i + 20.0 <= 340.0, "row %d is above the footer" % i)
	check(ok, "every map row stays left of the map and every dock label stays inside it")
	var worst := NavMap.header_text(ShipState.MAX_FUEL)
	check(NavMap.LIST_X + NavInfo.text_width(worst) <= 640.0, "the map header is %d px" % NavInfo.text_width(worst))
	for pad in [false, true]:
		check(NavMap.LIST_X + NavInfo.text_width(NavMap.footer_text(pad)) <= 640.0, "the %s map footer fits (%s)" % ["pad" if pad else "keyboard", NavMap.footer_text(pad)])
	check(NavMap.LIST_X + NavInfo.text_width("SECTOR MAP", 16) <= 640.0, "the 16 px title fits (%d px)" % NavInfo.text_width("SECTOR MAP", 16))
	check(NavMap.MAP_RECT.end.x <= 640.0 and NavMap.MAP_RECT.end.y <= 360.0, "the map rect is inside the viewport")
	var yr := NavMap.ship_label_rect(NavMap.map_point(Vector2(4000, 3000)))
	check(NavMap.MAP_RECT.encloses(yr), "the YOU tag stays inside the map even in the corner")
	await finish(m)


func test_markers_never_cover_the_undock_hint() -> void:
	var m := make_space(true, false)
	await process_frame
	var r := Rect2(m._undock_hint.position, m._undock_hint.get_combined_minimum_size()).grow(2.0)
	var edges := {"left": 0, "right": 0, "top": 0, "bottom": 0}
	var bad := 0
	var n := 0
	for x in range(0, 4001, 100):
		for y in range(0, 3001, 100):
			for k in NavMarkers.layout(Vector2(x, y), 50.0):
				n += 1
				var tip: Vector2 = k.tip
				if is_equal_approx(tip.x, NavMarkers.AREA.position.x):
					edges.left += 1
				if is_equal_approx(tip.x, NavMarkers.AREA.end.x):
					edges.right += 1
				if is_equal_approx(tip.y, NavMarkers.AREA.position.y):
					edges.top += 1
				if is_equal_approx(tip.y, NavMarkers.AREA.end.y):
					edges.bottom += 1
				if r.intersects(k.text_rect) or r.has_point(tip):
					bad += 1
	check(edges.left > 0 and edges.right > 0 and edges.top > 0 and edges.bottom > 0, "the sweep has markers on every screen edge %s" % [edges])
	check(n > 0 and bad == 0, "no marker or arrow touches the undock hint panel %s over %d markers (%d bad)" % [r, n, bad])
	await finish(m)


func test_markers_do_not_overlap_each_other() -> void:
	var pairs := 0
	var bad := []
	for x in range(0, 4001, 50):
		for y in range(0, 3001, 50):
			var ms := NavMarkers.layout(Vector2(x, y), 50.0)
			for i in ms.size():
				for j in range(i + 1, ms.size()):
					pairs += 1
					if ms[i].text_rect.intersects(ms[j].text_rect):
						bad.append(Vector2(x, y))
	check(pairs > 0 and bad.is_empty(), "no two marker texts overlap anywhere in the sector (%d pairs, %d overlapping, first at %s)" % [pairs, bad.size(), bad[0] if not bad.is_empty() else "-"])


func test_nav_markers_refresh() -> void:
	var ship := Vector2(0, 3000)
	var fuel := ShipState.MAX_FUEL
	var nm := NavMarkers.new()
	check(nm.size == Vector2.ZERO and nm.markers.is_empty(), "fixture: a fresh NavMarkers has zero size and no markers")
	nm.refresh(ship, fuel)
	var want := NavMarkers.layout(ship, fuel, NavInfo.VIEW, &"")
	check(not want.is_empty() and nm.markers == want, "refresh at zero size stores the NavInfo.VIEW layout (%d markers)" % nm.markers.size())
	# A non-default size drives the layout.
	var big := Vector2(960, 540)
	nm.set_anchors_preset(Control.PRESET_TOP_LEFT) # full-rect anchors would override a set size and warn
	nm.size = big
	nm.refresh(ship, fuel)
	check(nm.markers == NavMarkers.layout(ship, fuel, big, &""), "refresh uses the node's size when it is set")
	check(nm.markers != want, "the 960x540 layout differs from the VIEW-sized one")
	# The waypoint id is passed through: exactly that dock is marked.
	nm.refresh(ship, fuel, &"derelict_a")
	var wp_ids := []
	for k in nm.markers:
		if k.waypoint:
			wp_ids.append(k.id)
	check(wp_ids == [&"derelict_a"], "refresh with a waypoint marks exactly that dock (%s)" % [wp_ids])
	var wp := marker_for(nm.markers, &"derelict_a")
	check(wp.lines[0].begins_with("WP "), "the waypoint marker's name line starts with 'WP ' ('%s')" % wp.lines[0])
	var others_plain := true
	for k in nm.markers:
		if k.id != &"derelict_a":
			others_plain = others_plain and not k.waypoint and not k.lines[0].begins_with("WP ")
	check(others_plain, "no other marker carries the waypoint tag")
	# A second refresh replaces the markers.
	nm.refresh(ship, fuel)
	check(nm.markers.size() == want.size() and nm.markers == NavMarkers.layout(ship, fuel, big, &""), "a second refresh replaces the markers, no accumulation (%d)" % nm.markers.size())
	nm.free()
	# Drawing a non-empty list with an unreachable and a waypoint marker does not error.
	var drawn := NavMarkers.new()
	root.add_child(drawn)
	drawn.refresh(ship, 1.0, &"derelict_a")
	var has_low := false
	var has_wp := false
	for k in drawn.markers:
		has_low = has_low or not k.reachable
		has_wp = has_wp or k.waypoint
	check(has_low and has_wp, "fixture: the drawn markers include an unreachable and a waypoint one")
	drawn.queue_redraw()
	await process_frame
	await process_frame
	check(is_instance_valid(drawn) and drawn.is_inside_tree(), "a rendered frame with those markers does not error")
	drawn.queue_free()
	await process_frame
