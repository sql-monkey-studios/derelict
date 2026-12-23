class_name InstanceLauncher
extends RefCounted
## How the raid director starts and reaps raid instances (#799, plan 81 L1/L7). The director calls these only for
## children it launched itself, never for a process it read about in its registry.

var first_port := 24601
var last_port := 24640
var _next_port := 0


## A free port from the range, rotating so that a retried launch gets another one. -1 when all are taken.
func free_port(used: Array) -> int:
	var count := last_port - first_port + 1
	for i in count:
		var port := first_port + (_next_port + i) % count
		if not used.has(port):
			_next_port = port - first_port + 1
			return port
	return -1


## Start an instance for spec {id: int, port: int, pool: String}. Returns its pid, or -1 on failure.
func launch(_spec: Dictionary) -> int:
	return -1


func is_running(_pid: int) -> bool:
	return false


func exit_code(_pid: int) -> int:
	return -1


func kill(_pid: int) -> void:
	pass
