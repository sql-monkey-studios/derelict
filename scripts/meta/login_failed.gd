class_name LoginFailed
extends Control
## Shown when a networked client's login or session fails (#156): the title and reason (NetLaunch.login_title,
## login_error) and a button back to the title, which is Boot: NetLaunch.net_disabled makes it ignore the net flags, so it
## opens the title screen (#817). After a playtest join (NetLaunch.rejoin, #821) Join again comes first.

const BOOT_SCENE := "res://scenes/boot.tscn"

var _message: Label
var _button: Button
var _again: Button # Join again, only after a playtest join (null otherwise)
## Tests set this to spy on the scene changes; invalid = switch the real scene.
var scene_changer := Callable()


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
	title.text = NetLaunch.login_title if not NetLaunch.login_title.is_empty() else PlaytestJoin.TITLE_NO_JOIN
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)
	_message = Label.new()
	_message.text = NetLaunch.login_error if not NetLaunch.login_error.is_empty() else "The login did not work."
	_message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message.custom_minimum_size = Vector2(400, 0)
	box.add_child(_message)
	if NetLaunch.rejoin:
		_again = Button.new()
		_again.text = "Join again"
		_again.pressed.connect(join_again)
		box.add_child(_again)
	_button = Button.new()
	_button.text = "Back to title"
	_button.pressed.connect(back_to_title)
	box.add_child(_button)
	(_again if _again != null else _button).grab_focus()


func join_again() -> void:
	PlaytestJoin.rejoin = true
	_go(PlaytestJoin.SCENE)


func back_to_title() -> void:
	_go(BOOT_SCENE)


func _go(path: String) -> void:
	if scene_changer.is_valid():
		scene_changer.call(path)
	else:
		get_tree().change_scene_to_file(path)
