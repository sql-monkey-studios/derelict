class_name ContractRewards
extends RefCounted
## Pure contract rewards: the first-pass table (#732) and the party split (#540), docs/design.md "Contracts", grill Q78.
## No state, no networking. Server code only; a client must never apply the result.

const FETCH_CREDITS := 150
const FETCH_STANDING := 40
const KILL_NPC_PIRATE_CREDITS := 250
const KILL_NPC_PIRATE_STANDING := 50
const KILL_BOSS_CREDITS := 600
const KILL_BOSS_STANDING := 100
const TIMED_DELIVERY_CREDITS := 300
const TIMED_DELIVERY_STANDING := 60
const BOUNTY_STANDING := 40


## First-pass reward for one contract (design.md "Rewards, first pass"). Returns {ok, credits, standing}.
## `target` picks the KILL tier (ContractKinds.kill_targets(): &"npc_pirate" or &"boss"); ignored for other kinds.
## `bounty_amount` is the BOUNTY credits (design: "the bounty amount"); negative clamps to 0; ignored for other kinds.
## An unknown kind, a post-EA kind (SMUGGLING, PASSENGER: no decided numbers) or a KILL with an unknown target
## returns {ok: false, credits: 0, standing: 0}.
static func base_reward(kind: int, target: StringName = &"", bounty_amount: int = 0) -> Dictionary:
	match kind:
		ContractKinds.Kind.FETCH:
			return _ok(FETCH_CREDITS, FETCH_STANDING)
		ContractKinds.Kind.KILL:
			if target == &"npc_pirate":
				return _ok(KILL_NPC_PIRATE_CREDITS, KILL_NPC_PIRATE_STANDING)
			if target == &"boss":
				return _ok(KILL_BOSS_CREDITS, KILL_BOSS_STANDING)
			return _none()
		ContractKinds.Kind.TIMED_DELIVERY:
			return _ok(TIMED_DELIVERY_CREDITS, TIMED_DELIVERY_STANDING)
		ContractKinds.Kind.BOUNTY:
			return _ok(maxi(bounty_amount, 0), BOUNTY_STANDING)
	return _none()


static func _ok(credits: int, standing: int) -> Dictionary:
	return {"ok": true, "credits": credits, "standing": standing}


static func _none() -> Dictionary:
	return {"ok": false, "credits": 0, "standing": 0}


## Returns member id -> {credits, xp, standing}. Every member gets the full xp and standing. Credits split evenly in
## whole credits; the remainder (credits % n) goes one each to the first members in the given order, so shares sum to
## exactly `credits`. Empty members returns {}; negative inputs clamp to 0; duplicate ids count once.
static func split(credits: int, xp: int, standing: int, members: Array) -> Dictionary:
	var unique: Array = []
	for m in members:
		if not unique.has(m):
			unique.append(m)
	var result := {}
	if unique.is_empty():
		return result
	var total := maxi(credits, 0)
	var n := unique.size()
	var base := total / n
	var remainder := total % n
	for i in n:
		result[unique[i]] = {
			"credits": base + (1 if i < remainder else 0),
			"xp": maxi(xp, 0),
			"standing": maxi(standing, 0),
		}
	return result
