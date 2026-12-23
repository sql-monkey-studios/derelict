class_name ShipInventory
extends StashScreen
## Inventory management in space (#777): the ship's hold where the stash screen has the stash, plus the loadout, the
## secure pouch, worn armor and the gun attachment boxes, with the same mouse and pad gestures (all of them StashScreen's).
## SpaceMap shows it as an opaque full-screen overlay and holds the ship still under it. The stash, the trader, the
## workbench, raids and the other station services are the hub's only. Tab / View, Esc / B and Close close it.

## The player closed it (the held stack is already back in a grid); the host frees it.
signal closed

const KBM_CLOSE_HELP := "Click: hold  Right-click: half  Shift: move  Ctrl: pouch  On gun: attach  {inventory} / {menu}: close"
const PAD_CLOSE_HELP := "{ui_accept}: move, wear, attach   {ui_select}: pouch   {dpad}: move   {inventory} / {ui_cancel}: close"

var _close_btn: Button


## The help line for one device.
static func close_help_text(pad: bool) -> String:
	return InputGlyphs.fill_for(PAD_CLOSE_HELP if pad else KBM_CLOSE_HELP, pad)


func home_grid() -> Inventory:
	return profile.hold


func home_name() -> String:
	return "hold"


func _ready() -> void:
	profile = Profile.get_current()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT) # made in code: the anchors alone would keep its 0x0 rect
	_add_background()
	var hold_grid := _add_grid("HOLD", profile.hold, Vector2(16, 40))
	var loadout_grid := _add_grid("LOADOUT", profile.loadout, Vector2(250, 40))
	var pouch_grid := _add_grid("POUCH (kept on death)", profile.pouch, Vector2(250, 190))
	_add_armor_slots(Vector2(16, 228))
	_add_attachment_boxes()
	_help = _label(close_help_text(InputDevice.is_pad()), Vector2(12, 8))
	_help.add_theme_color_override("font_color", Color(0.6, 0.65, 0.7))
	_notice = _label("", Vector2(250, 250))
	_notice.add_theme_color_override("font_color", Color(1.0, 0.8, 0.3))
	_close_btn = Button.new()
	_close_btn.text = "Close"
	_close_btn.add_theme_font_size_override("font_size", 8)
	_close_btn.position = Vector2(16, 320)
	_close_btn.pressed.connect(close)
	add_child(_close_btn)
	_close_btn.size = Vector2(100, 24) # after add_child: the 8 px font override sets the minimum size
	_pad_nav.append(_close_btn)
	_tip = ItemTooltip.attach(self)
	_link_gear_focus(hold_grid, hold_grid, loadout_grid, pouch_grid)
	_link_exit_focus(_close_btn)
	_add_held_view()
	InputDevice.hub.device_changed.connect(_apply_device)
	_apply_device(InputDevice.current, false)


func _apply_device(_device: int, release := true) -> void:
	var pad := InputDevice.is_pad()
	_help.text = close_help_text(pad)
	_set_pad_focus(pad)
	_follow_focus(pad, release)


## A refused wear says why: nothing else on screen changes.
func on_item_clicked(stack: ItemStack, shift: bool) -> void:
	var wearing := not shift and stack.owner_inventory != profile.pouch and ArmorSet.fits(stack)
	super(stack, shift)
	if wearing and not cursor.is_holding() and profile.armor.piece(stack.def.armor_slot) != stack:
		_toast("Can't wear it: %s full or pocket row in use" % home_name())


## Consumed here, before the GUI and the PauseMenu (as LootPanel does), so the Esc that closes this never opens the menu.
func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel") or event.is_action_pressed("inventory"):
		get_viewport().set_input_as_handled()
		close()


## No raid starts from space: Enter is only swallowed, so it reaches nothing under the overlay.
func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and (event.keycode == KEY_ENTER or event.keycode == KEY_KP_ENTER):
		get_viewport().set_input_as_handled()


## Puts a held stack back and asks the host to close; stays open (with a notice) when no grid has room for it.
func close() -> void:
	if not release_held():
		return
	hide_tip()
	closed.emit()
