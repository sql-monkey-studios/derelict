class_name VaultDoor
extends Door
## The captain's vault door (#93): a Door that only opens for a player carrying the captain's ID card (`captain_id`) in
## the bag or the secure pouch. Simulation side: interact() decides, never a client. The card is only checked, never
## used up. Once open it stays open; toggle() does nothing, so mobs can't open it and nothing closes it. Without the
## card it shows LOCKED_TEXT as a floating outlined message above the door for MESSAGE_TIME (a WorldLabel, drawn above the
## dark raid tint so it stays readable, #181).

const KEY_ID := &"captain_id"
const LOCKED_TEXT := "LOCKED — captain's ID"
const MESSAGE_TIME := 1.5

var unlocked := false

var _label: WorldLabel
var _msg_left := 0.0


func _ready() -> void:
	_label = WorldLabel.attach(self, Vector2(0, -SIZE.y - 7), LOCKED_TEXT, Color(1, 0.4, 0.35))
	_label.fog_extra = PackedVector2Array([Vector2(0, -SIZE.y / 2.0), Vector2(-SIZE.x, -SIZE.y / 2.0), Vector2(SIZE.x, -SIZE.y / 2.0)]) # the door and the air beside it


## Places the vault door at level.vault_door_spawn (nothing on a map with no vault).
static func spawn(level: Level) -> VaultDoor:
	if not level.has_vault():
		return null
	var d := VaultDoor.new()
	level.add_child(d)
	d.global_position = level.vault_door_spawn
	return d


func is_locked() -> bool:
	return not unlocked


func message_text() -> String:
	return _label.text if is_instance_valid(_label) else LOCKED_TEXT


func message_visible() -> bool:
	return is_instance_valid(_label) and _label.shown


## True when any of `inventories` (the bag, the pouch; nulls skipped) holds the captain's ID card.
static func carries_key(inventories: Array) -> bool:
	for inv: Inventory in inventories:
		if inv != null and inv.items().any(func(s: ItemStack) -> bool: return s.def.id == KEY_ID):
			return true
	return false


## E from `by` (a Player) with its inventories: opens for the card, else shows the locked message.
func interact(by: Node, inventories: Array) -> void:
	if unlocked:
		return
	if carries_key(inventories):
		unlocked = true
		if is_instance_valid(_label):
			_label.shown = false
		_msg_left = 0.0
		super.toggle(by)
		queue_redraw()
		return
	show_locked()


## The locked message for MESSAGE_TIME. A networked client shows it when the server refused its actor's intent (#267 D3).
func show_locked() -> void:
	if not is_instance_valid(_label):
		_msg_left = MESSAGE_TIME
		return
	_label.lift_above_darkness() # above the dark raid tint, outlined (#181)
	_label.shown = true
	_msg_left = MESSAGE_TIME


## A player's door intent (#259) can only ask to open it, and only while it is locked: the card check itself stays in
## interact(), run by the simulation with the actor's own bag and pouch.
func accepts_intent(want_open: bool) -> bool:
	return want_open and not unlocked


## #267 D2: on a networked client the server's state says whether it is unlocked (opening or open).
func apply_net_state(open: bool, target: bool, _smashed: bool) -> void:
	if (open or target) and not unlocked:
		unlocked = true
		if is_instance_valid(_label):
			_label.shown = false
		_msg_left = 0.0
	super(open, target, false) # never broken, not even by a smashed flag (#189, #582)


## The vault door is never broken, not even by a brute (#189): only the captain's card opens it.
func break_open(_by: Node = null) -> bool:
	return false


## Doors toggled by anything else (mobs, a stray call) never move a vault door.
func toggle(_by: Node = null) -> void:
	pass


func _process(delta: float) -> void:
	if _msg_left > 0.0:
		_msg_left -= delta
		if _msg_left <= 0.0:
			if is_instance_valid(_label):
				_label.shown = false


func _draw() -> void:
	super()
	var lamp := Color(0.3, 0.85, 0.4) if unlocked else Color(0.9, 0.25, 0.2)
	draw_rect(Rect2(-SIZE.x / 2.0, -SIZE.y - 5, SIZE.x, 3), lamp) # card-reader strip on the lintel
