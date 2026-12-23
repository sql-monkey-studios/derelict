class_name Inventory
extends RefCounted
## Light-Tetris grid inventory (docs/design.md). Pure data, no UI.
## Each cell holds the ItemStack covering it, or null. Positions are top-left cells.
## A secure pouch is just a small Inventory with `secure = true` (kept on death).

## Emitted after any successful place, remove or stack merge.
signal changed
## Emitted after a stack is placed (or moved) in this grid.
signal placed(stack: ItemStack)
## Emitted after a stack is taken out of this grid.
signal removed(stack: ItemStack)

var width: int
var height: int
var secure := false

var _cells: Array[ItemStack] = []
var _items: Array[ItemStack] = []


func _init(p_width := 10, p_height := 6, p_secure := false) -> void:
	width = p_width
	height = p_height
	secure = p_secure
	_cells.resize(width * height)


static func secure_pouch(p_width := 2, p_height := 2) -> Inventory:
	return Inventory.new(p_width, p_height, true)


func items() -> Array[ItemStack]:
	return _items.duplicate()


func item_at(cell: Vector2i) -> ItemStack:
	if not _in_bounds(cell):
		return null
	return _cells[cell.y * width + cell.x]


func total_weight() -> float:
	var w := 0.0
	for s in _items:
		w += s.total_weight()
	return w


## True if `stack` fits with its top-left at `pos`. Cells the stack itself already covers count as free,
## so this also answers "can I move/rotate it there".
func can_place(stack: ItemStack, pos: Vector2i, rotated := false) -> bool:
	if stack == null or not stack.is_valid():
		return false
	var fp := stack.footprint(rotated)
	if pos.x < 0 or pos.y < 0 or pos.x + fp.x > width or pos.y + fp.y > height:
		return false
	for y in range(pos.y, pos.y + fp.y):
		for x in range(pos.x, pos.x + fp.x):
			var occ := _cells[y * width + x]
			if occ != null and occ != stack:
				return false
	return true


## Places (or moves) `stack` at `pos`. Returns false and changes nothing if it does not fit.
func place(stack: ItemStack, pos: Vector2i, rotated := false) -> bool:
	if not can_place(stack, pos, rotated):
		return false
	var prev: Inventory = null
	if _items.has(stack):
		_fill(stack, null)
	else:
		prev = stack.owner_inventory
		if prev != null:
			prev._detach(stack)
		_items.append(stack)
		stack.owner_inventory = self
	stack.pos = pos
	stack.rotated = rotated
	_fill(stack, stack)
	if prev != null: # after the move completed
		prev.changed.emit()
		prev.removed.emit(stack)
	changed.emit()
	placed.emit(stack)
	return true


## Removes `stack` from the grid. Returns false if it was not in this inventory.
func remove(stack: ItemStack) -> bool:
	if stack == null or not _items.has(stack):
		return false
	_detach(stack)
	changed.emit()
	removed.emit(stack)
	return true


## Silent removal: clears cells, drops the stack and resets its placement. Does not need `def`.
func _detach(stack: ItemStack) -> void:
	for i in _cells.size():
		if _cells[i] == stack:
			_cells[i] = null
	_items.erase(stack)
	stack.owner_inventory = null
	stack.pos = Vector2i(-1, -1)
	stack.rotated = false


## First free spot scanning rows top-to-bottom, left-to-right, unrotated first and then rotated.
## Returns {pos, rotated} or an empty Dictionary when there is no room.
func find_fit(stack: ItemStack) -> Dictionary:
	if stack == null or not stack.is_valid():
		return {}
	for rot in [false, true]:
		if rot and stack.def.size.x == stack.def.size.y:
			break # square: rotation changes nothing
		for y in height:
			for x in width:
				if can_place(stack, Vector2i(x, y), rot):
					return {"pos": Vector2i(x, y), "rotated": rot}
	return {}


## Quick-move: tops up existing stacks of the same item first, then places the remainder in the first fit.
## Returns true when all of `stack` ended up in this inventory. On false, `stack.count` is what is left over
## (some units may have been merged).
func auto_place(stack: ItemStack) -> bool:
	if stack == null or not stack.is_valid():
		return false
	var source := stack.owner_inventory
	if stack.def.stackable:
		var merged := false
		for s in _items:
			if s == stack or s.def != stack.def or s.scav != stack.scav or s.space_left() <= 0:
				continue
			var n := mini(s.space_left(), stack.count)
			s.count += n
			stack.count -= n
			merged = true
			if stack.count == 0:
				break
		var emptied := stack.count == 0 and source != null
		if emptied:
			source._detach(stack) # fully merged away: no ghost entry
		if merged:
			if source != null and source != self:
				source.changed.emit() # merge changed the source's weight
			changed.emit()
		if emptied:
			source.removed.emit(stack)
		if stack.count == 0:
			placed.emit(stack) # merged away entirely: still a placement
			return true
	var fit := find_fit(stack)
	if fit.is_empty():
		return false
	return place(stack, fit.pos, fit.rotated)


## Every stack in this grid with instance id `uid` (#259): one normally, none when it is elsewhere; more than one
## only if something duplicated a stack, which RaidIntents refuses to touch.
func with_uid(uid: int) -> Array[ItemStack]:
	var out: Array[ItemStack] = []
	for s in _items:
		if s.uid == uid:
			out.append(s)
	return out


## Total units of item `id` in this grid.
func count_of(id: StringName) -> int:
	var n := 0
	for s in _items:
		if s.def != null and s.def.id == id:
			n += s.count
	return n


## True if `stack`'s footprint with its top-left at `pos` lies inside the grid (occupancy not considered).
func footprint_in_bounds(stack: ItemStack, pos: Vector2i, rotated := false) -> bool:
	var fp := stack.footprint(rotated)
	return pos.x >= 0 and pos.y >= 0 and pos.x + fp.x <= width and pos.y + fp.y <= height


## The distinct other stacks `stack`'s footprint would cover at `pos` (the stack itself is ignored).
func overlapping(stack: ItemStack, pos: Vector2i, rotated := false) -> Array[ItemStack]:
	var out: Array[ItemStack] = []
	if not footprint_in_bounds(stack, pos, rotated):
		return out
	var fp := stack.footprint(rotated)
	for y in range(pos.y, pos.y + fp.y):
		for x in range(pos.x, pos.x + fp.x):
			var occ := _cells[y * width + x]
			if occ != null and occ != stack and not out.has(occ):
				out.append(occ)
	return out


## Splits `n` units off a stack in this grid into a new loose stack (#179, stack splitting). The placed stack keeps
## the rest. Returns null, changing nothing, unless the stack is here, stackable and 1 <= n < its count.
func split_stack(stack: ItemStack, n: int) -> ItemStack:
	if stack == null or not _items.has(stack) or not stack.def.stackable or n < 1 or n >= stack.count:
		return null
	var out := stack.split(n)
	changed.emit() # the weight changed
	return out


## Merges up to `limit` units (all when < 0) of `source` into `target`, a stack in this grid. Returns the units moved.
func merge_stacks(target: ItemStack, source: ItemStack, limit := -1) -> int:
	if target == null or not _items.has(target):
		return 0
	var n := target.merge_from(source, limit)
	if n > 0:
		changed.emit()
	return n


func _fill(stack: ItemStack, value: ItemStack) -> void:
	var fp := stack.footprint()
	for y in range(stack.pos.y, stack.pos.y + fp.y):
		for x in range(stack.pos.x, stack.pos.x + fp.x):
			_cells[y * width + x] = value


func _in_bounds(cell: Vector2i) -> bool:
	return cell.x >= 0 and cell.y >= 0 and cell.x < width and cell.y < height


## Changes the grid size (#14: a pockets chest adds a raid bag row). Stacks that no longer fit are taken out and
## returned; the rest keep their places.
func resize(p_width: int, p_height: int) -> Array[ItemStack]:
	var evicted: Array[ItemStack] = []
	for s: ItemStack in _items.duplicate():
		var fp := s.footprint()
		if s.pos.x + fp.x > p_width or s.pos.y + fp.y > p_height:
			_detach(s)
			evicted.append(s)
	width = p_width
	height = p_height
	_cells.clear()
	_cells.resize(width * height)
	for s in _items:
		_fill(s, s)
	changed.emit()
	for s in evicted:
		removed.emit(s)
	return evicted
