class_name LoginFailed
extends Control
## Shown when a networked client's login fails (#156): the reason (NetLaunch.login_error) and a button back to the title,
## which is Boot: NetLaunch.net_disabled makes it ignore the net flags, so it opens the title screen (#817).

const BOOT_SCENE := "res://scenes/boot.tscn"

var _message: Label
var _button: Button


func _ready() -> void:
	MouseCapture.release()
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_CENTER)
	box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	box.grow_vertical = Control.GROW_DIRECTION_BOTH
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	add_child(box)
	var title := Label.new()
	title.text = "Login failed"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)
	_message = Label.new()
	_message.text = NetLaunch.login_error if not NetLaunch.login_error.is_empty() else "The login did not work."
	_message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message.custom_minimum_size = Vector2(400, 0)
	box.add_child(_message)
	_button = Button.new()
	_button.text = "Back to title"
	_button.pressed.connect(back_to_title)
	box.add_child(_button)
	_button.grab_focus()


func back_to_title() -> void:
	get_tree().change_scene_to_file(BOOT_SCENE)
