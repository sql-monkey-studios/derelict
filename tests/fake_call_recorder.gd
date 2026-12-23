extends Node
## Stands in for the call recorder addon (#790), which a clone does not have until tools/fetch_call_recorder.sh is run:
## the part of its interface the game uses, with every call from the game kept in `calls`. Not a test itself.

signal recording_changed()
signal status_changed(text: String)
signal _box_follows(on: bool)

const LABEL := "Also record the game screen (only the game, no sound)"

## "confirmed <code> <player>" and "ended", in order.
var calls: Array = []
var hold := false
var _consent := false


func make_consent_box() -> CheckBox:
	var box := CheckBox.new()
	box.text = LABEL
	box.set_pressed_no_signal(_consent)
	box.toggled.connect(set_consent)
	_box_follows.connect(box.set_pressed_no_signal) # a method of the box: freeing the box disconnects it
	return box


func set_consent(on: bool) -> bool:
	_consent = on
	_box_follows.emit(on)
	recording_changed.emit()
	return on


func consented() -> bool:
	return _consent


func call_confirmed(code: String, player: String) -> void:
	calls.append("confirmed %s %s" % [code, player])


func call_ended() -> void:
	calls.append("ended")
	set_consent(false)


func hold_uploads(on: bool) -> void:
	hold = on
