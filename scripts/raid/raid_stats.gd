class_name RaidStats
extends RefCounted
## What a raid was worth (#139): filled by one avatar's RaidRun from its signals and hooks, read by RaidSummary. Since
## #260 it is also that run's result value (outcome, exit, inventory, XP, kills, killer), which Main banks. All stat
## logic and the summary wording live here; the UI only displays. Simulation-side, so it can move to the server with Raid.

## Shown for a time or kill count nobody recorded (a raid quit mid-way).
const NOT_KNOWN := "unknown"
## The label of a killer or kill source that has none (the debug damage key, a missing node).
const UNKNOWN_SOURCE := "Unknown"
## The cause of a KIA with no killer: a disconnected avatar still standing when the clock ran out (#268, Q23).
const DISCONNECTED := "Disconnected"
## Item lines shown before the rest fold into "+N more (X cr)", so the text always fits the screen.
const MAX_ITEM_LINES := 8

var outcome: Raid.Outcome
## True for a raid quit mid-way (#40): resolved at the next launch, so time and kills are not known.
var abandoned := false
## True for a boarding (#161): the title and exit line are the boarding's own. Set by the run from its raid.
var boarding := false
## Seconds the run lasted (set when it ends): from the raid's start, or on a server from the player's join (#802).
var elapsed := 0.0
## Kills by mob label ("Gunner" -> 2).
var kills_by_type := {}
## Total damage the player took. Recorded for later use (balance, a future stats screen); the summary does not show it.
var damage_taken := 0.0
## Label of whatever dealt the killing blow ("" = not killed).
var killer := ""
## Items brought out (extract) or lost (death / MIA / quit): one line per item type, most valuable first.
var item_lines: Array[String] = []
var item_value := 0
var xp_gained := 0
var levels_gained := 0
var level_after := 1
## How the raid was left (extract only): the zone's name and kind, and the raid time still left.
var exit_name := ""
var exit_kind := ""
var exit_time_left := 0.0
## The raid event this raid rolled (#107), as RaidEvents.result_text() gives it ("Event: Blackout"); "" = none.
var event_line := ""
## The avatar's raid inventory when its run ended (#260): kept on an extract, lost on death or MIA. Null for a raid
## quit mid-way.
var inventory: Inventory

var _item_values: Array[int] = [] # value of each entry of item_lines


## Who or what a damage source / dead mob is called on the summary (its kill_label()).
static func mob_label(node: Node) -> String:
	if node != null and node.has_method("kill_label"):
		return node.call("kill_label")
	return UNKNOWN_SOURCE


## A raid quit mid-way: the lost loadout's value, read before the death wipes it.
static func for_abandoned(items: Array[ItemStack]) -> RaidStats:
	var s := RaidStats.new()
	s.abandoned = true
	s.outcome = Raid.Outcome.KIA
	s.record_items(items)
	return s


## mm:ss, rounding a partial second up (a countdown that shows 00:01 still has time).
static func format_time(seconds: float) -> String:
	var t := int(ceilf(seconds))
	return "%02d:%02d" % [t / 60, t % 60]


func record_kill(mob: Node) -> void:
	var label := mob_label(mob)
	kills_by_type[label] = int(kills_by_type.get(label, 0)) + 1


func record_damage(amount: float) -> void:
	damage_taken += amount


func record_death(source: Node) -> void:
	killer = mob_label(source)


## How an extract was left, with the raid time still on the clock.
func record_exit(zone_name: String, kind: String, time_left: float) -> void:
	exit_name = zone_name
	exit_kind = kind
	exit_time_left = time_left


## Replaces the item lines and total with these stacks (what you brought out, or what you lost). Stacks of one item
## type merge into one line with the summed count and value.
func record_items(stacks: Array[ItemStack]) -> void:
	item_lines.clear()
	_item_values.clear()
	item_value = 0
	var defs: Array[ItemDef] = []
	var counts := {}
	var values := {}
	for st in stacks:
		var v := Profile.sell_price(st)
		item_value += v
		if not counts.has(st.def):
			defs.append(st.def)
		counts[st.def] = int(counts.get(st.def, 0)) + st.count
		values[st.def] = int(values.get(st.def, 0)) + v
	defs.sort_custom(func(a: ItemDef, b: ItemDef) -> bool:
		return values[a] > values[b] or (values[a] == values[b] and a.name < b.name))
	for d in defs:
		var n: int = counts[d]
		item_lines.append("%s%s  %d cr" % [d.name, " x%d" % n if n > 1 else "", values[d]])
		_item_values.append(values[d])


## The value (cr) of each entry of item_lines, in order (#268: the server's result event carries them).
func item_values() -> Array[int]:
	return _item_values.duplicate()


## Replaces the item lines with `lines` and their values (#268: a networked client rebuilding the server's result).
func set_item_lines(lines: Array[String], values: Array[int]) -> void:
	item_lines = lines.duplicate()
	_item_values = values.duplicate()
	item_value = 0
	for v in values:
		item_value += v


func finish(o: Raid.Outcome, xp: int, levels: int, level: int) -> void:
	outcome = o
	xp_gained = xp
	levels_gained = levels
	level_after = level


func total_kills() -> int:
	var n := 0
	for k in kills_by_type:
		n += int(kills_by_type[k])
	return n


func is_extracted() -> bool:
	return outcome == Raid.Outcome.EXTRACTED


func title() -> String:
	if boarding:
		return "BOARDERS REPELLED" if is_extracted() else "BOARDED: PIRATES RAIDED YOUR HOLD"
	match outcome:
		Raid.Outcome.EXTRACTED:
			return "EXTRACTED"
		Raid.Outcome.MIA:
			return "MISSING IN ACTION"
	return "KILLED IN ACTION"


## Why the raid ended badly ("" for an extract).
func cause_line() -> String:
	if abandoned:
		return "You quit mid-raid (counts as death, #40)"
	match outcome:
		Raid.Outcome.MIA:
			return "Cause: the raid timer"
		Raid.Outcome.KIA:
			return "Killed by: %s" % killer
	return ""


func kills_text() -> String:
	if abandoned:
		return NOT_KNOWN
	if kills_by_type.is_empty():
		return "none"
	var parts: Array[String] = []
	var labels := kills_by_type.keys()
	labels.sort()
	for k in labels:
		parts.append("%s x%d" % [k, kills_by_type[k]])
	return "%d (%s)" % [total_kills(), ", ".join(parts)]


## Raid time as mm:ss; whole seconds only (a partial second has not been played yet).
func time_text() -> String:
	return NOT_KNOWN if abandoned else format_time(floorf(elapsed))


## "Exited via GROUND EAST, the smuggler (paid 250 cr), with 24:10 left." ("" when no exit was recorded.)
func exit_line() -> String:
	if boarding: # before the empty-exit_name return: a timeout win has no exit
		if not is_extracted():
			return ""
		return "Boarders repelled at the cockpit" if exit_name == Boarding.COCKPIT else "The boarders gave up"
	if exit_name == "":
		return ""
	var how: String = {"open": "an open exit", "conditional": "the powered exit",
		"smuggler": "the smuggler (paid %d cr)" % ExtractZone.SMUGGLER_FEE,
		"oneshot": "a one-shot exit (now sealed)"}.get(exit_kind, "an exit")
	return "Exited via %s, %s, with %s left. You keep everything." % [exit_name, how, format_time(exit_time_left)]


func xp_line() -> String:
	return "XP gained: +%d XP" % xp_gained


func level_up_line() -> String:
	return "Level up! Now Lvl %d" % level_after if levels_gained > 0 else ""


## The body of the summary, one entry per line (blank "" entries are gaps). Everything of fixed size comes first and the
## item list, the only part that grows, comes last and is capped, so nothing can be pushed off the screen.
func lines() -> Array[String]:
	var out: Array[String] = []
	var cause := cause_line()
	if cause != "":
		out.append(cause)
	out.append("Raid time: %s" % time_text())
	out.append("Kills: %s" % kills_text())
	var exit := exit_line()
	if exit != "":
		out.append(exit)
	if event_line != "":
		out.append(event_line)
	if not abandoned:
		out.append("")
		out.append(xp_line())
		var up := level_up_line()
		if up != "":
			out.append(up)
	out.append("")
	if is_extracted():
		out.append("Items brought out: %d cr" % item_value)
	else:
		out.append("Items lost: %d cr" % item_value)
	var shown := mini(item_lines.size(), MAX_ITEM_LINES)
	out.append_array(item_lines.slice(0, shown))
	if item_lines.size() > shown:
		var rest := 0
		for i in range(shown, item_lines.size()):
			rest += _item_values[i]
		out.append("+%d more (%d cr)" % [item_lines.size() - shown, rest])
	return out
