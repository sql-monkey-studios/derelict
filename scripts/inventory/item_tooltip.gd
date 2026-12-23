class_name ItemTooltip
extends PanelContainer
## Hover tooltip for an item cell (#115): full name, description, value and, for gear, durability.
## tooltip_for(stack) builds the text (the hook a pad cursor calls too); show_for / hide_tip place the panel.

var _label: Label


## The tooltip text for a stack: "Name xN", the description, heal / armor facts, the value and durability.
static func tooltip_for(stack: ItemStack) -> String:
	if stack == null or stack.def == null:
		return ""
	var d := stack.def
	var lines: Array[String] = [d.name + ("" if stack.count <= 1 else " " + ItemIcons.count_text(stack.count))]
	if stack.scav:
		lines.append("Scav issue: sells for 0, can't be salvaged")
	if d.description != "":
		lines.append(d.description)
	if d.heal > 0.0:
		lines.append("Heals %d HP over %s s" % [roundi(d.heal), String.num(d.use_time, 1)])
	if d.is_armor():
		lines.append("Armor %d (%s)" % [roundi(d.armor), d.armor_slot])
	if d.is_attachment(): # #380: which slot it fits and what it does
		lines.append("%s: %s" % [Attachments.SLOT_NAMES[d.attach_slot], Attachments.entry(d.id).get("effect", "")])
	for slot in Attachments.SLOTS: # #380: what is mounted on a gun
		var m := Attachments.mounted(stack, slot)
		if m != null:
			lines.append("%s: %s" % [Attachments.SLOT_NAMES[slot], m.name])
	if stack.scav:
		lines.append("Value: 0 cr")
	elif stack.count > 1:
		lines.append("Value: %d cr each (%d total)" % [d.value, d.value * stack.count])
	else:
		lines.append("Value: %d cr" % d.value)
	if stack.max_durability > 0.0:
		lines.append("Durability: %d/%d" % [roundi(stack.durability), roundi(stack.max_durability)])
	return "\n".join(lines)


## A hidden tooltip added as the last child of `parent`.
static func attach(parent: Control) -> ItemTooltip:
	var t := ItemTooltip.new()
	parent.add_child(t)
	return t


func _init() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	z_index = 100
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.04, 0.05, 0.07, 0.96)
	sb.border_color = Color(0.55, 0.75, 0.9)
	sb.set_border_width_all(1)
	sb.set_content_margin_all(3)
	add_theme_stylebox_override("panel", sb)
	_label = Label.new()
	_label.add_theme_font_size_override("font_size", 8)
	_label.add_theme_color_override("font_color", Color(0.9, 0.95, 1))
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_label)


## Shows the tooltip for `stack` with its top-left near `at`, kept inside `bounds` (the parent's size).
func show_for(stack: ItemStack, at: Vector2, bounds: Vector2) -> void:
	if stack == null:
		hide_tip()
		return
	_label.text = tooltip_for(stack)
	reset_size()
	var p := at + Vector2(10, 10)
	if p.x + size.x > bounds.x:
		p.x = at.x - size.x - 4
	if p.y + size.y > bounds.y:
		p.y = bounds.y - size.y
	position = p.max(Vector2.ZERO)
	visible = true


func hide_tip() -> void:
	visible = false


func text() -> String:
	return _label.text
