class_name Widget
extends Node

enum Outcome { NONE, EXTRACTED }
enum Kind {
	SMALL, # a comment
	BIG,
}

signal popped
const LIMIT := 3
@onready var child: Node = $Child
@export_range(0, 10) var power := 1
static func make() -> Widget:
	return null
func ping() -> void:
	pass
