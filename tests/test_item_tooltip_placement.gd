extends SceneTree
## Headless ItemTooltip placement tests (#482). Run: godot --headless --path . -s tests/test_item_tooltip_placement.gd
## show_for / hide_tip / text on a real ItemTooltip; expected positions derive from its real size after show.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	var host := Control.new()
	root.add_child(host)
	var tip := ItemTooltip.attach(host)
	var stack := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	test_visibility_and_text(tip, stack)
	test_placement(tip, stack)
	test_hide(tip, stack)
	print("item tooltip placement tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_visibility_and_text(tip: ItemTooltip, stack: ItemStack) -> void:
	check(not tip.visible, "tooltip starts hidden")
	tip.show_for(stack, Vector2(20, 20), Vector2(640, 360))
	check(tip.visible, "show_for(stack) makes it visible")
	check(tip.text() == ItemTooltip.tooltip_for(stack), "text() equals tooltip_for(stack)")
	check(tip.text() != "", "text is non-empty")
	tip.show_for(null, Vector2(20, 20), Vector2(640, 360))
	check(not tip.visible, "show_for(null) hides the tip")


func test_placement(tip: ItemTooltip, stack: ItemStack) -> void:
	var big := Vector2(640, 360)
	var at := Vector2(30, 40)
	tip.show_for(stack, at, big)
	var sz := tip.size
	check(sz.x > 0.0 and sz.y > 0.0, "tooltip has a real size (%s)" % sz)
	check(tip.position == at + Vector2(10, 10), "top-left is at + (10, 10) when it fits")

	# Horizontal overflow: bounds just too narrow for the right-hand placement.
	var bounds := Vector2(at.x + 10 + sz.x - 1, 360)
	tip.show_for(stack, at, bounds)
	var expect_x := maxf(at.x - sz.x - 4, 0.0)
	check(tip.position.x == expect_x, "flips left of the cursor on x overflow (x=%s, want %s)" % [tip.position.x, expect_x])
	check(tip.position.y == at.y + 10, "x flip leaves y unchanged")

	# Exactly fitting does not flip.
	tip.show_for(stack, at, Vector2(at.x + 10 + sz.x, 360))
	check(tip.position.x == at.x + 10, "exact fit on x does not flip")

	# Vertical overflow: pulled up to bounds.y - size.y.
	var vb := Vector2(640, at.y + 10 + sz.y - 1)
	tip.show_for(stack, at, vb)
	check(tip.position.y == vb.y - sz.y, "pulled up to bounds.y - size.y on y overflow (y=%s)" % tip.position.y)
	check(tip.position.x == at.x + 10, "y pull leaves x unchanged")

	# Both overflow at a far corner.
	var at2 := Vector2(big.x - 2, big.y - 2)
	tip.show_for(stack, at2, big)
	check(tip.position.x == at2.x - sz.x - 4, "corner: flipped left")
	check(tip.position.y == big.y - sz.y, "corner: pulled up")

	# Never negative: cursor near the left edge with a narrow bounds forces a negative flip.
	tip.show_for(stack, Vector2(0, 0), Vector2(sz.x - 5, sz.y - 5))
	check(tip.position.x >= 0.0 and tip.position.y >= 0.0, "position is never negative (%s)" % tip.position)
	check(tip.position == Vector2.ZERO, "negative flip/pull clamps to zero")


func test_hide(tip: ItemTooltip, stack: ItemStack) -> void:
	tip.show_for(stack, Vector2(5, 5), Vector2(640, 360))
	check(tip.visible, "visible after show")
	tip.hide_tip()
	check(not tip.visible, "hide_tip() after a show makes it invisible")
	tip.hide_tip()
	check(not tip.visible, "hide_tip() on a hidden tip stays hidden")
