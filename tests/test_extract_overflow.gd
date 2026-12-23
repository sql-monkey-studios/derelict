extends SceneTree
## Extract into a full stash (#689): overflow detection, keep/discard/leave, the server's intents, the result screen's
## reconcile step (cannot leave while unresolved, fits 640x360, no overflow = unchanged).
## Run: godot --headless --path . -s tests/test_extract_overflow.gd

const TMP := "user://test_extract_overflow_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	test_detection_and_flag()
	test_no_overflow_is_unchanged()
	test_keep_discard_leave()
	test_keep_needs_room()
	test_persisted_flag_settles_on_next_load()
	test_intents()
	await test_summary_reconcile()
	await test_summary_no_overflow()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("extract overflow tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


func count_id(inv: Inventory, id: StringName) -> int:
	var n := 0
	for s in inv.items():
		if s.def.id == id:
			n += s.count
	return n


## A profile whose stash is full, extracting a rifle (loadout) and a medkit (pouch) that cannot fit.
func full_stash_profile() -> Profile:
	var p := Profile.new()
	for i in 40: # 20 fit; the stash is 10x8 cells
		p.stash.auto_place(stack(&"alien_alloy"))
	p.loadout.place(stack(&"rifle"), Vector2i(0, 0))
	p.pouch.place(stack(&"medkit"), Vector2i(0, 0))
	p.apply_extract()
	return p


func test_detection_and_flag() -> void:
	var p := full_stash_profile()
	check(p.overflow_pending, "an extract that does not fit sets overflow_pending")
	var ids := []
	for s in p.overflow_items():
		ids.append(s.def.id)
	check(ids.has(&"rifle") and ids.has(&"medkit") and ids.size() == 2, "overflow_items lists every item that did not fit")
	check(Profile.load_profile().overflow_pending, "the pending flag is saved")


func test_no_overflow_is_unchanged() -> void:
	var p := Profile.new()
	p.loadout.place(stack(&"rifle"), Vector2i(0, 0))
	p.apply_extract()
	check(not p.overflow_pending and p.overflow_items().is_empty() and count_id(p.stash, &"rifle") == 1,
		"an extract that fits has no overflow and banks as before")


func test_keep_discard_leave() -> void:
	var p := full_stash_profile()
	var rifle := p.loadout.items()[0]
	var medkit := p.pouch.items()[0]
	check(not p.keep_overflow(rifle), "keep fails while the stash is full")
	check(p.overflow_pending, "a failed keep leaves the overflow pending")
	var alloy := p.stash.item_at(Vector2i(0, 0))
	check(p.discard_item(alloy) and p.stash.items().size() == 19, "dropping a stash stack frees room")
	check(not p.keep_overflow(rifle), "one 2x2 hole is still too small for the 1x4 rifle")
	check(p.discard_item(p.stash.item_at(Vector2i(0, 2))), "dropping the stack under it makes a 2x4 hole")
	check(p.keep_overflow(rifle) and count_id(p.stash, &"rifle") == 1 and p.loadout.items().is_empty(),
		"keep moves the overflow stack into the stash")
	check(p.overflow_pending, "one overflow stack left: still pending")
	check(p.discard_item(medkit) and p.pouch.items().is_empty(), "discard drops an overflow stack for good")
	check(not p.overflow_pending, "the last overflow stack resolved clears the flag")
	var q := Profile.load_profile()
	check(not q.overflow_pending and count_id(q.stash, &"rifle") == 1 and count_id(q.stash, &"medkit") == 0,
		"the confirmed result is saved exactly")
	check(not p.keep_overflow(rifle) and not p.discard_item(alloy), "keep and discard do nothing with no overflow pending")
	# leave all
	var r := full_stash_profile()
	check(r.settle_overflow() == 2 and r.loadout.items().is_empty() and r.pouch.items().is_empty() and not r.overflow_pending,
		"leave all behind drops every remaining overflow stack")
	check(r.settle_overflow() == 0, "leaving with nothing pending drops nothing (the player's kit is safe)")


func test_keep_needs_room() -> void:
	var p := full_stash_profile()
	var count_before := p.stash.items().size()
	p.keep_overflow(p.loadout.items()[0])
	check(p.stash.items().size() == count_before and count_id(p.loadout, &"rifle") == 1, "a keep with no room changes nothing")


func test_persisted_flag_settles_on_next_load() -> void:
	full_stash_profile()
	var q := Profile.load_profile()
	check(q.overflow_pending and q.overflow_items().size() == 2, "a pending reconcile survives a reload")
	q.resolve_abandoned_raid() # boot offline, and the server on a join
	check(not q.overflow_pending and q.loadout.items().is_empty() and q.pouch.items().is_empty(),
		"quitting mid-reconcile leaves the rest behind: nothing rides into the next raid")


func test_intents() -> void:
	var p := full_stash_profile()
	var size := p.stash_size()
	var rifle := p.loadout.items()[0]
	var k := NetIntent.decode(NetIntent.keep("loadout", rifle.pos), size)
	check(k.get("t") == "keep", "keep decodes")
	check(not NetIntent.apply(p, k) and p.overflow_pending, "the server rejects a keep that does not fit")
	check(NetIntent.apply(p, NetIntent.decode(NetIntent.discard("stash", Vector2i(0, 0)), size)),
		"the server applies a stash discard while overflow is pending")
	check(NetIntent.apply(p, NetIntent.decode(NetIntent.discard("stash", Vector2i(0, 2)), size)), "and a second one")
	check(NetIntent.apply(p, NetIntent.decode(NetIntent.keep("loadout", rifle.pos), size)) and count_id(p.stash, &"rifle") == 1,
		"the server applies a keep that fits")
	check(NetIntent.decode(NetIntent.keep("stash", Vector2i(0, 0)), size).is_empty(), "keep names only the loadout or pouch")
	check(NetIntent.decode(NetIntent.discard("loadout", Vector2i(99, 0)), size).is_empty(), "a cell outside the grid is rejected")
	check(NetIntent.decode(NetIntent.raw({"t": "keep", "inv": "pouch", "x": 0, "y": 0, "extra": 1}), size).is_empty(),
		"a stray field rejects the whole intent")
	var sell := NetIntent.decode(NetIntent.sell("stash", Vector2i(0, 0)), size)
	var credits := p.credits
	check(not NetIntent.apply(p, sell) and p.credits == credits, "trading intents are refused while overflow is pending")
	check(NetIntent.apply(p, NetIntent.decode(NetIntent.leave_overflow(), size)) and not p.overflow_pending
			and p.pouch.items().is_empty(), "leave_overflow drops the rest and ends the reconcile")
	check(not NetIntent.apply(p, NetIntent.decode(NetIntent.leave_overflow(), size)),
		"reconcile intents apply only while overflow is pending")
	check(NetIntent.apply(p, NetIntent.decode(NetIntent.sell("stash", Vector2i(2, 0)), size)),
		"trading works again once the overflow is resolved")


func make_summary(stats: RaidStats) -> RaidSummary:
	var ui := RaidSummary.new()
	root.add_child(ui)
	ui.setup(stats)
	return ui


func extracted_stats() -> RaidStats:
	var stats := RaidStats.new()
	stats.outcome = Raid.Outcome.EXTRACTED
	return stats


func key(code: Key) -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = code
	e.pressed = true
	return e


func test_summary_reconcile() -> void:
	var p := full_stash_profile()
	var ui := make_summary(extracted_stats())
	var fired := [0]
	ui.continued.connect(func() -> void: fired[0] += 1)
	ui.reconcile_local(p)
	await process_frame
	check(ui.reconciling() and ui.reconcile != null and not ui.box.visible, "the reconcile step replaces the result text")
	check(ui.reconcile_head.text.contains("2 items"), "it names how many items did not fit (%s)" % ui.reconcile_head.text)
	check(ui.continue_button.disabled, "Continue is off while overflow is unresolved")
	ui.continue_now()
	ui._unhandled_input(key(KEY_ENTER))
	ui._unhandled_input(key(KEY_ESCAPE))
	check(fired[0] == 0 and ui.reconciling(), "no key or call leaves with unresolved overflow")
	# everything on screen is inside 640x360
	var bounds := Rect2(0, 0, 640, 360)
	for c: Control in [ui.reconcile, ui.reconcile_head, ui.leave_button, ui.continue_button, ui.hint]:
		var r := Rect2(c.global_position, c.size)
		if c == ui.hint:
			r.size.y = minf(r.size.y, 20.0) # two 8 px lines at most
		check(bounds.encloses(r), "%s is inside 640x360 (%s)" % [c.name if c.name != "" else c.get_class(), r])
	var view_bottom := ui.reconcile.position.y + ui.reconcile.size.y
	check(view_bottom <= ui.continue_button.position.y, "the reconcile view ends above Continue (%d)" % view_bottom)
	# keep with no room: a note, nothing changes
	ui.reconcile.pane_stash = false
	ui.reconcile.list_index = 0
	ui._unhandled_input(key(KEY_ENTER))
	check(ui.reconcile.note.begins_with("No room") and p.overflow_pending, "keep with a full stash says there is no room")
	# drop a stash stack with the keyboard, keep the rifle
	ui.reconcile.pane_stash = true
	ui.reconcile.stash_cursor = Vector2i(0, 0)
	ui._unhandled_input(key(KEY_X))
	ui.reconcile.stash_cursor = Vector2i(0, 2)
	ui._unhandled_input(key(KEY_X))
	check(p.stash.items().size() == 18, "X drops the stash stack under the cursor")
	ui.reconcile.pane_stash = false
	ui.reconcile.list_index = 0
	var first := p.overflow_items()[0]
	check(first.def.id == &"rifle", "fixture: the rifle is first in the list")
	ui._unhandled_input(key(KEY_ENTER))
	check(not p.overflow_items().has(first) and p.overflow_items().size() == 1, "Enter keeps the selected overflow stack")
	check(ui.reconciling(), "one stack left: still reconciling")
	var pad := InputEventJoypadButton.new() # pad: Y drops the selected overflow stack
	pad.button_index = JOY_BUTTON_Y
	pad.pressed = true
	ui.reconcile.pane_stash = false
	ui.reconcile.handle_event(pad)
	check(p.overflow_items().is_empty() and not p.overflow_pending, "pad Y drops the last overflow stack")
	check(not ui.reconciling() and ui.box.visible and not ui.continue_button.disabled, "resolved: the plain result is back and Continue is on")
	ui.continue_now()
	check(fired[0] == 1, "Continue leaves once everything is resolved")
	check(not Profile.load_profile().overflow_pending, "the confirmed state was saved")
	ui.free()


func test_summary_no_overflow() -> void:
	var p := Profile.new()
	p.loadout.place(stack(&"rifle"), Vector2i(0, 0))
	p.apply_extract()
	var ui := make_summary(extracted_stats())
	var fired := [0]
	ui.continued.connect(func() -> void: fired[0] += 1)
	ui.reconcile_local(p)
	check(not ui.reconciling() and ui.box.visible and not ui.continue_button.disabled and ui.hint.text == InputGlyphs.fill("{continue}"),
		"with no overflow the result screen is unchanged")
	ui.continue_now()
	check(fired[0] == 1, "Continue works as before")
	ui.free()
