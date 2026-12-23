extends SceneTree
## Headless tests for the HUD declutter (#119): HP bar fill, damage flash / heal tick, fading hints, weight and debug text.
## Run: godot --headless --path . -s tests/test_hud.gd

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_hp_bar_fill()
	await test_hp_bar_animation()
	test_hint_fades_and_reappears()
	test_hint_clear_reshow_and_tick_edges()
	await test_hud_text_trim()
	await test_no_debug_text_when_off()
	await test_extract_bar_smuggler()
	print("hud tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func load_main() -> Node:
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await frames(5)
	return main


func test_hp_bar_fill() -> void:
	var main := await load_main()
	var p: Player = main.get_node("Player")
	var hud: Node = main.get_node("HUD")
	var bar: HealthBar = hud.get_children().filter(func(n: Node) -> bool: return n is HealthBar)[0]
	check(is_equal_approx(bar.fill_ratio(), 1.0), "full HP fills the bar")
	p.take_damage(30.0)
	bar.step(0.0)
	check(is_equal_approx(bar.fill_ratio(), p.hp / p.max_hp), "fill matches hp/max_hp after damage (%.2f)" % bar.fill_ratio())
	check(is_equal_approx(bar.fill_ratio(), 0.7), "70 of 100 HP is 0.7")
	p.hp = minf(p.hp + 20.0, p.max_hp)
	bar.step(0.0)
	check(is_equal_approx(bar.fill_ratio(), p.hp / p.max_hp) and is_equal_approx(bar.fill_ratio(), 0.9), "fill matches hp/max_hp after a heal (%.2f)" % bar.fill_ratio())
	check(is_equal_approx(HealthBar.segment_fill(8, 0.9), 1.0) and is_equal_approx(HealthBar.segment_fill(8, 0.85), 0.5) and HealthBar.segment_fill(9, 0.9) == 0.0, "segments fill whole, partly, then empty")
	main.queue_free()
	await frames(1)


func test_hp_bar_animation() -> void:
	var main := await load_main()
	var p: Player = main.get_node("Player")
	var bar: HealthBar = main.get_node("HUD").get_children().filter(func(n: Node) -> bool: return n is HealthBar)[0]
	bar.step(0.0)
	check(bar.flash_left == 0.0 and bar.tick_left == 0.0, "no animation at rest")
	p.take_damage(40.0)
	bar.step(0.0)
	check(bar.flash_left > 0.0 and bar.ghost_hp > p.hp, "damage starts the flash and leaves a ghost over the lost HP")
	bar.step(2.0)
	check(bar.flash_left == 0.0 and is_equal_approx(bar.ghost_hp, p.hp), "the flash ends and the ghost drains to the HP")
	p.hp += 25.0
	bar.step(0.0)
	check(bar.tick_left > 0.0 and bar.tick_from < p.hp, "a heal starts the heal tick")
	bar.step(1.0)
	check(bar.tick_left == 0.0, "the heal tick ends")
	main.queue_free()
	await frames(1)


func test_hint_fades_and_reappears() -> void:
	var h := HintFeed.new()
	check(h.alpha() == 0.0, "an empty hint is invisible")
	h.set_text("EXTRACT: A")
	check(h.alpha() == 1.0, "a new hint shows fully")
	h.tick(HintFeed.SHOW_TIME - 0.1)
	check(h.alpha() == 1.0, "it stays until its timeout")
	h.tick(HintFeed.FADE_TIME / 2.0)
	check(h.alpha() > 0.0 and h.alpha() < 1.0, "it fades after the timeout (%.2f)" % h.alpha())
	h.tick(HintFeed.FADE_TIME)
	check(h.alpha() == 0.0, "it is gone after the fade")
	h.set_text("EXTRACT: A")
	check(h.alpha() == 0.0, "the same hint does not reappear")
	h.set_text("EXTRACT: A, B")
	check(h.alpha() == 1.0, "a changed hint reappears")


func test_hint_clear_reshow_and_tick_edges() -> void:
	var h := HintFeed.new()
	h.set_text("EXTRACT: A")
	h.set_text("")
	check(h.alpha() == 0.0, "clearing a showing hint drops alpha to 0 at once")
	h.tick(1.0)
	h.tick(HintFeed.SHOW_TIME)
	check(h.alpha() == 0.0, "a cleared hint stays at alpha 0 after further ticks")
	h.set_text("EXTRACT: A")
	check(h.alpha() == 1.0, "setting the previous text after a clear shows it fully")

	var m := HintFeed.new()
	m.set_text("A")
	m.tick(HintFeed.SHOW_TIME + HintFeed.FADE_TIME / 2.0)
	check(m.alpha() > 0.0 and m.alpha() < 1.0, "mid-fade the hint is partly visible (%.2f)" % m.alpha())
	m.set_text("B")
	check(m.alpha() == 1.0, "changing the text mid-fade restores full alpha")
	m.tick(HintFeed.SHOW_TIME - 0.1)
	check(m.alpha() == 1.0, "the restarted hint is still full just before SHOW_TIME")
	m.tick(0.2 + HintFeed.FADE_TIME) # overshoot by 0.1 s so the check does not hinge on float rounding at exactly 0
	check(m.alpha() == 0.0, "the restarted hint is gone after SHOW_TIME + FADE_TIME")

	var e := HintFeed.new()
	e.set_text("A")
	e.tick(HintFeed.SHOW_TIME + HintFeed.FADE_TIME / 2.0)
	var before := e.alpha()
	e.tick(0.0)
	check(e.alpha() == before, "tick(0) changes nothing")
	e.tick(100.0)
	check(e.alpha() == 0.0, "a delta larger than the whole timer gives alpha 0, not negative")
	e.tick(1.0e12)
	check(e.alpha() == 0.0, "a huge delta still gives alpha 0")
	check(e.text == "A", "a fully faded hint keeps its text")
	e.tick(5.0)
	check(e.alpha() == 0.0, "a faded hint stays at alpha 0 across further ticks")
	e.set_text("A")
	check(e.alpha() == 0.0, "the same text does not re-show a faded hint")
	var f := HintFeed.new()
	f.set_text("A")
	f.tick(1.0e12)
	check(f.alpha() >= 0.0 and f.alpha() <= 1.0, "alpha stays within 0..1 after a huge tick")


func test_hud_text_trim() -> void:
	var main := await load_main()
	var p: Player = main.get_node("Player")
	var hud: Node = main.get_node("HUD")
	var label: Label = main.get_node("HUD/Label")
	hud._process(0.0)
	check(label.visible and label.text != "", "the objective hint shows at raid start (%s)" % label.text)
	check(not label.text.contains("HP") and not label.text.contains("WEIGHT"), "the top-left text holds no HP or weight readout")
	hud._process(HintFeed.SHOW_TIME + HintFeed.FADE_TIME + 1.0)
	check(not label.visible, "the hint fades out after its timeout")
	check(not hud._weight_label.visible, "weight is hidden under the limit")
	p.weight = 1.0
	hud._process(0.0)
	check(hud._weight_label.visible and hud._weight_label.text.begins_with("OVERLOADED"), "weight shows once over the limit")
	var over: String = hud._weight_label.text
	check(over.contains("jump -51%") and over.contains("climb -55%") and over.contains("run -15%"), "OVERLOADED spells out the penalty (%s)" % over)
	p.weight = 0.45
	hud._process(0.0)
	check(not hud._weight_label.visible, "no penalty line under half load")
	p.weight = 0.5
	hud._process(0.0)
	var heavy: String = hud._weight_label.text
	check(hud._weight_label.visible and heavy.begins_with("HEAVY") and heavy.contains("jump -") and heavy.contains("climb -"), "the penalty shows as the bag fills (%s)" % heavy)
	check(not heavy.begins_with("OVERLOADED"), "half load is HEAVY, not OVERLOADED")
	p.weight = 1.0
	hud._process(0.0)
	check(WeaponBar.ammo_text(p).begins_with("AMMO"), "ammo reads on the weapon bar (%s)" % WeaponBar.ammo_text(p))
	var vp := Vector2(640, 360)
	var cells := WeaponBar.cell_rect(0, vp)
	for i in range(1, Player.MAX_SLOTS):
		cells = cells.merge(WeaponBar.cell_rect(i, vp))
	var ap := WeaponBar.ammo_pos(vp, 60.0)
	var ammo_rect := Rect2(ap + Vector2(0, -8), Vector2(60, 8))
	check(not ammo_rect.intersects(cells), "the ammo line clears the weapon bar cells")
	main.queue_free()
	await frames(1)


func test_no_debug_text_when_off() -> void:
	var main := await load_main()
	var hud: Node = main.get_node("HUD")
	var dbg := root.get_node("/root/Debug")
	var old: bool = dbg.enabled
	dbg.enabled = false
	hud._process(0.0)
	check(not hud._debug_label.visible and hud._debug_label.text == "", "no debug text with the gate off")
	var texts := ""
	for n in hud.get_children():
		if n is Label and n.visible:
			texts += n.text + "\n"
	check(not texts.contains("A/D run") and not texts.contains("jump x") and not texts.contains("debug:"), "no visible HUD label carries dev text with the gate off")
	dbg.enabled = old
	main.queue_free()
	await frames(1)


## #324: the offline HUD draws no extract bar or countdown for the instant smuggler; a regular zone counts down from 8 s.
func test_extract_bar_smuggler() -> void:
	var main := await load_main()
	var hud: Node = main.get_node("HUD")
	var raid: Raid = hud._raid
	var saved_zone := raid.current_zone
	var zone := ExtractZone.new()
	zone.kind = "smuggler"
	raid.current_zone = zone
	raid.extract_progress = 0.0
	check(hud.extract_seconds() == 0.0 and not hud.extract_shown(), "a smuggler zone: no timed stay, no bar or countdown (%.1f s)" % hud.extract_seconds())
	zone.kind = "open"
	check(is_equal_approx(hud.extract_seconds(), raid.extract_time) and hud.extract_shown(), "a regular zone still shows the bar")
	check(is_equal_approx(hud.extract_remaining(), 8.0), "a regular zone counts down from 8 s (%.1f)" % hud.extract_remaining())
	raid.extract_progress = 2.0
	check(is_equal_approx(hud.extract_remaining(), 6.0), "and 2 s in it reads 6 s (%.1f)" % hud.extract_remaining())
	raid.extract_progress = 0.0
	raid.current_zone = saved_zone
	zone.free()
	main.queue_free()
	await frames(1)
