class_name ItemRegistry
extends RefCounted
## Sample item definitions for the prototype. Look up by id: ItemRegistry.get_def(&"rifle").

static var _defs: Dictionary = {}

## Per-item short label and tooltip description (#115): id -> [short, description].
const META := {
	&"ammo": ["AMO", "5.56 rounds. Every gun uses them; reloading eats the stack."],
	&"bandage": ["BND", "Quick field dressing. Slow to move while applying."],
	&"medkit": ["MED", "Full trauma kit. Restores a lot of health, takes a while."],
	&"frag": ["FRG", "Fragmentation grenade. Throw it around a corner."],
	&"pistol": ["PST", "Reliable sidearm. Light and accurate."],
	&"smg": ["SMG", "Fast-firing submachine gun. Burns ammo quickly."],
	&"rifle": ["RFL", "Long-barrelled rifle. Heavy, hits hard at range."],
	&"alien_alloy": ["ALY", "Strange glowing metal. Heavy, and worth a fortune."],
	&"scrap": ["SCR", "Twisted machine parts. Sells for a little."],
	&"battery": ["BAT", "Flashlight battery. About 4 minutes of beam; B swaps it in when the light runs low."],
	&"captain_id": ["CID", "The captain's ID card. Opens the vault door."],
	&"fuel_cells": ["FUL", "Fuel cells. Trade goods for the ship hold; the hub makes them, so they sell best elsewhere."],
	&"ore": ["ORE", "Raw ore. Trade goods for the ship hold; cheapest in the lawless town."],
	&"medical_supplies": ["MSP", "Medical supplies. Trade goods for the ship hold; cheapest in the friendly town."],
	&"alien_artifacts": ["ART", "Alien artifact. Bulky, valuable trade goods for the ship hold."],
	&"cap": ["CAP", "Padded cap. Light head protection."],
	&"helmet": ["HLM", "Riot helmet. Heavy head protection."],
	&"vest": ["VST", "Kevlar vest. Light chest protection."],
	&"plate": ["PLT", "Plate carrier. The best chest protection, and heavy."],
	&"pants": ["PNT", "Cargo pants. Light leg protection."],
	&"greaves": ["GRV", "Leg greaves. Heavy leg protection."],
	&"runners": ["RUN", "Running shoes. Light and quiet."],
	&"combat_boots": ["BOT", "Combat boots. Sturdy foot protection."],
}


static func get_def(id: StringName) -> ItemDef:
	_ensure()
	return _defs.get(id)


static func all() -> Array:
	_ensure()
	return _defs.values()


static func _ensure() -> void:
	if not _defs.is_empty():
		return
	for d in [
		ItemDef.make(&"ammo", "5.56 Ammo", Vector2i(1, 1), 0.3, 60, 1),
		ItemDef.make_med(&"bandage", "Bandage", Vector2i(1, 1), 0.1, 20.0, 2.0, 40),
		ItemDef.make_med(&"medkit", "Medkit", Vector2i(1, 2), 0.5, 60.0, 5.0, 150),
		ItemDef.make(&"frag", "Frag Grenade", Vector2i(1, 1), 0.4, 3, 80),
		ItemDef.make_gun(&"pistol", "Pistol", Vector2i(1, 2), 1.0, 200, 600.0),
		ItemDef.make_gun(&"smg", "SMG", Vector2i(1, 2), 2.0, 450, 800.0),
		ItemDef.make_gun(&"rifle", "Rifle", Vector2i(1, 4), 3.5, 700, 800.0),
		ItemDef.make(&"alien_alloy", "Alien Alloy", Vector2i(2, 2), 8.0, 1, 600),
		ItemDef.make(&"scrap", "Scrap", Vector2i(1, 2), 1.5, 1, 30),
		ItemDef.make(&"battery", "Battery", Vector2i(1, 1), 0.2, 4, 50), # flashlight battery (#143)
		# The infested captain's ID card (#34): a light, rare valuable only the captain drops. A future vault key.
		ItemDef.make(&"captain_id", "Captain's ID Card", Vector2i(1, 1), 0.05, 1, 400),
		# Regional goods (#721, #74): ship-hold trade goods. Priced by RegionalGoods, so value = base price; never in a
		# loot table, never salvaged, never sold at the 40% trader.
		ItemDef.make(&"fuel_cells", "Fuel Cells", Vector2i(1, 1), 0.5, 20, RegionalGoods.GOODS[&"fuel_cells"]["base"]),
		ItemDef.make(&"ore", "Ore", Vector2i(1, 1), 1.0, 20, RegionalGoods.GOODS[&"ore"]["base"]),
		ItemDef.make(&"medical_supplies", "Medical Supplies", Vector2i(1, 1), 0.3, 20, RegionalGoods.GOODS[&"medical_supplies"]["base"]),
		ItemDef.make(&"alien_artifacts", "Alien Artifact", Vector2i(2, 2), 2.0, 4, RegionalGoods.GOODS[&"alien_artifacts"]["base"]),
	]:
		_defs[d.id] = d
	_defs[&"frag"].quick_category = ItemDef.QUICK_THROW # throwables list on the Throw wheel (#182)
	# Armor (#14), two starter pieces per slot, light and heavy (docs/design.md, Armor).
	for d in [
		ItemDef.make_armor(&"cap", "Padded Cap", Vector2i(2, 2), 0.6, &"head", 4.0, 30.0, 120),
		ItemDef.make_armor(&"helmet", "Riot Helmet", Vector2i(2, 2), 2.0, &"head", 12.0, 60.0, 400),
		ItemDef.make_armor(&"vest", "Kevlar Vest", Vector2i(2, 2), 3.0, &"chest", 15.0, 60.0, 450),
		ItemDef.make_armor(&"plate", "Plate Carrier", Vector2i(2, 3), 8.0, &"chest", 35.0, 120.0, 1200),
		ItemDef.make_armor(&"pants", "Cargo Pants", Vector2i(2, 2), 0.8, &"legs", 4.0, 30.0, 100),
		ItemDef.make_armor(&"greaves", "Greaves", Vector2i(2, 2), 3.0, &"legs", 12.0, 60.0, 380),
		ItemDef.make_armor(&"runners", "Runners", Vector2i(2, 1), 0.5, &"boots", 2.0, 20.0, 60),
		ItemDef.make_armor(&"combat_boots", "Combat Boots", Vector2i(2, 1), 1.5, &"boots", 6.0, 40.0, 220),
	]:
		_defs[d.id] = d
	for id: StringName in META:
		var d: ItemDef = _defs[id]
		d.short = META[id][0]
		d.description = META[id][1]
	# Weapon attachments (#380): the gun slots (Attachments.GUN_SLOTS), then one item per Attachments.DEFS entry (its
	# short label and description live there too). Registered before the blueprint loop, so attachment blueprints can
	# name their output.
	for id: StringName in Attachments.GUN_SLOTS:
		var slots: Array[StringName] = []
		slots.assign(Attachments.GUN_SLOTS[id]) # a fresh typed copy per gun
		_defs[id].attach_slots = slots
	for a in Attachments.DEFS:
		var d := ItemDef.make_attachment(a.id, a.name, a.weight, a.value, a.slot)
		d.short = a.short
		d.description = a.description
		_defs[d.id] = d
	var names := {}
	for id: StringName in _defs:
		names[id] = _defs[id].name
	for b in Blueprints.DEFS: # blueprints (#378): one 1x1 item per learnable recipe
		var d := ItemDef.make(b.id, b.name, Vector2i(1, 1), 0.05, 1, b.value)
		d.short = b.short
		d.description = Blueprints.description(b.id, names)
		_defs[d.id] = d
