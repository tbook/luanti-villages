-- Run with: lua tests/child_follow.lua   (from the repository root)
-- Children follow an adult (#92): who is picked, range and bed limits, the trip and
-- then the anchor, the anchor moving, switching, bedtime, growing up, failure
-- back-off, nothing saved, run speed, and the no-adult fallback.
local PUTTER, HOME = 6000 / 24000, 18600 / 24000
local time = PUTTER
local nodes = {}
local weather = "clear"
local setting = true
local function key(pos) return pos.x .. "," .. pos.y .. "," .. pos.z end

vector = {
	distance = function(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end,
	round = function(a) return {x = math.floor(a.x + 0.5), y = math.floor(a.y + 0.5), z = math.floor(a.z + 0.5)} end,
	zero = function() return {x = 0, y = 0, z = 0} end,
}

local objects = {}
minetest = {
	get_modpath = function() return "." end,
	get_timeofday = function() return time end,
	get_gametime = function() return 1000 end,
	get_day_count = function() return 5 end,
	get_item_group = function() return 0 end,
	registered_nodes = {
		air = {walkable = false},
		["mcl_core:stone"] = {walkable = true},
	},
	settings = {get = function() return nil end, get_bool = function(_, name, default)
		assert(name == "living_villages_child_follow", "the setting is read by its name")
		return setting
	end},
	log = function() end,
	get_node_or_nil = function(pos) return {name = nodes[key(pos)] or "air"} end,
	get_objects_inside_radius = function(pos, radius)
		local found = {}
		for _, object in ipairs(objects) do
			local p = object:get_pos()
			if p and vector.distance(pos, p) <= radius then found[#found + 1] = object end
		end
		return found
	end,
}
mcl_weather = {get_weather = function() return weather end}

local function reset()
	nodes = {}
	objects = {}
	for x = -80, 80 do
		for z = -80, 80 do nodes[key({x = x, y = -1, z = z})] = "mcl_core:stone" end
	end
end

local follow = dofile("child_follow.lua")
local gopaths, answer, ready = {}, true, true
local def = {
	on_activate = function() end,
	do_custom = function() end,
	on_die = function() end,
	get_staticdata = function(self)
		local saved = {}
		for k, v in pairs(self) do if type(v) ~= "table" or k:match("^_villages") then saved[k] = v end end
		return saved
	end,
}
follow.install(def)

local ids = 0
local function villager(x, z, extra)
	ids = ids + 1
	local self = {name = "mobs_mc:villager", _id = "v" .. ids, state = "stand", pos = {x = x, y = -0.49, z = z}}
	self.object = {get_pos = function() return self.pos end, set_velocity = function() end}
	self.ready_to_path = function() return ready end
	self.gopath = function(s, target)
		table.insert(gopaths, {self = s, target = target})
		if answer then
			s.state = "gowp"
			s._villages_goto_route = {status = "travelling", goal = {x = math.floor(target.x + 0.5),
				y = math.floor(target.y + 0.5), z = math.floor(target.z + 0.5)}}
		end
		return answer
	end
	for k, v in pairs(extra or {}) do self[k] = v end
	objects[#objects + 1] = {get_pos = function() return self.pos end, get_luaentity = function() return self end}
	return self
end
local function child(x, z, extra)
	local self = villager(x, z, extra)
	self.child = true
	self._bed = self._bed or {x = x, y = 0, z = z}
	return self
end

local function tick(self, seconds)
	for _ = 1, math.floor((seconds or 0.1) / 0.1 + 0.5) do def.do_custom(self, 0.1) end
end

local function setup()
	reset()
	gopaths, answer, ready = {}, true, true
	time, weather, setting = PUTTER, "clear", true
end

-- Within 16 nodes an adult is picked; a child, a sleeper or one too far is not.
setup()
do
	local kid = child(0, 0)
	local sibling = child(3, 0)
	local sleeper = villager(4, 0, {_villages_sleeping = true})
	local far = villager(17, 0)
	local adult = villager(12, 0)
	tick(kid)
	assert(kid._villages_child_follow.adult == adult, "the one loaded adult within range is followed")
	assert(kid._villages_child_follow.adult ~= sibling and kid._villages_child_follow.adult ~= far)
	-- Trip: 12 nodes off, so a planned trip to the adult's cell, at run speed.
	assert(#gopaths == 1 and gopaths[1].target.x == 12 and gopaths[1].target.z == 0, "it walks over with a planned trip")
	assert(kid._villages_hurry == true and kid._villages_wander_anchor == nil, "the trip runs and has no anchor")
	-- Not near yet: the same trip, not another each tick.
	tick(kid, 3)
	assert(#gopaths == 1, "no new trip while one is under way")
	-- Close enough: the trip stops and the anchor is the adult's place.
	kid.pos = {x = 9, y = -0.49, z = 0}
	tick(kid, 1)
	assert(kid.state == "stand" and kid._villages_hurry == nil and kid._villages_child_follow.trip == nil,
		"the trip ends once near")
	tick(kid, 1)
	local anchor = kid._villages_wander_anchor
	assert(anchor and anchor.pos.x == 12 and anchor.radius == follow.ANCHOR_RADIUS
		and anchor.run_chance == follow.RUN_CHANCE, "near the adult it wanders about it, some legs running")
	-- The anchor moves with the adult.
	adult.pos = {x = 14, y = -0.49, z = 3}
	tick(kid, 1)
	assert(kid._villages_wander_anchor.pos.x == 14 and kid._villages_wander_anchor.pos.z == 3, "the anchor follows the adult")
	assert(#gopaths == 1, "no trip while within reach")
	-- Far again: a new trip after the adult has gone well off.
	adult.pos = {x = 14, y = -0.49, z = 15}
	tick(kid, 1)
	assert(#gopaths == 2 and gopaths[2].target.z >= 15 and kid._villages_wander_anchor == nil, "it walks over again")
end

-- Replanning only when the adult has moved materially, and throttled.
setup()
do
	local kid = child(0, 0)
	local adult = villager(12, 0)
	tick(kid)
	assert(#gopaths == 1)
	adult.pos = {x = 15, y = -0.49, z = 0}
	tick(kid, 6)
	assert(#gopaths == 1, "a small move of the adult does not replan")
	adult.pos = {x = 0, y = -0.49, z = 20}
	tick(kid, 1)
	assert(#gopaths == 2 and gopaths[2].target.z >= 20, "a large move plans the trip again")
	tick(kid, 1)
	adult.pos = {x = 14, y = -0.49, z = 8}
	tick(kid, 1)
	assert(#gopaths == 2, "replanning is throttled")
end

-- The bed limit: an adult over 35 nodes from the bed is not followed.
setup()
do
	local kid = child(0, 0, {_bed = {x = -30, y = 0, z = 0}})
	local adult = villager(12, 0)
	tick(kid, 1)
	assert(kid._villages_child_follow.adult == nil and #gopaths == 0, "an adult 42 from the bed is not followed (limit 35)")
	adult.pos = {x = 4, y = -0.49, z = 0}
	local st = kid._villages_child_follow
	st.pick_at = 0
	tick(kid, 1)
	assert(st.adult == adult, "one within 35 of the bed is")
	-- It walks away past the limit: dropped.
	adult.pos = {x = 7, y = -0.49, z = 0}
	tick(kid, 1)
	assert(st.adult == nil, "an adult that strays past the bed limit is dropped")
	-- No bed at all: no limit.
	local bedless = child(0, 0)
	bedless._bed = nil
	adult.pos = {x = 12, y = -0.49, z = 70}
	bedless.pos = {x = 0, y = -0.49, z = 60}
	tick(bedless, 1)
	assert(bedless._villages_child_follow.adult == adult, "a child with no bed follows too")
end

-- Switching: after a minute or two it prefers another adult; it keeps the one it has when alone.
setup()
do
	local kid = child(0, 0)
	local first, second = villager(5, 0), villager(-5, 0)
	tick(kid, 1)
	local chosen = kid._villages_child_follow.adult
	tick(kid, follow.SWITCH_MAX + 1)
	local other = kid._villages_child_follow.adult
	assert(other and other ~= chosen and (other == first or other == second), "it picks the other adult")
	second.pos = {x = 200, y = -0.49, z = 0}
	first.pos = {x = 5, y = -0.49, z = 0}
	tick(kid, follow.SWITCH_MAX + 1)
	assert(kid._villages_child_follow.adult == first, "with only one in range it stays with it")
	-- The adult lies down: picked again at once.
	local st = kid._villages_child_follow
	first._villages_sleeping = true
	tick(kid, 1)
	assert(st.adult == nil, "a sleeping adult is dropped")
	assert(st.trip == nil, "and the trip to it")
	first._villages_sleeping = nil
	first.object = {get_pos = function() return nil end}
	objects[1] = {get_pos = function() return nil end}
	tick(kid, 1)
	assert(st.adult == nil, "an unloaded or dead adult is dropped")
end

-- Bedtime stops it, mid-trip too, and leaves the walk to bed alone.
setup()
do
	local kid = child(0, 0)
	local adult = villager(12, 0)
	tick(kid, 1)
	assert(kid.state == "gowp" and kid._villages_hurry)
	kid._villages_goto_route = {status = "planning", goal = {x = 12, y = 0, z = 0}}
	time = HOME
	tick(kid, 1)
	assert(kid._villages_child_follow == nil and kid._villages_wander_anchor == nil and kid._villages_hurry == nil,
		"the Home stage ends following")
	assert(kid.state == "stand" and kid._villages_goto_route == nil, "and its trip, and the route still planning")
	local count = #gopaths
	tick(kid, 3)
	assert(kid._villages_child_follow == nil and #gopaths == count, "nothing starts at bedtime")
	-- A thunderstorm in the day is bedtime too.
	setup()
	local storm = child(0, 0)
	villager(5, 0)
	tick(storm, 1)
	assert(storm._villages_child_follow)
	weather = "thunder"
	tick(storm, 1)
	assert(storm._villages_child_follow == nil, "a thunderstorm sends it to bed")
end

-- Growing up ends it; a nitwit child follows; a child held by vanilla is left alone.
setup()
do
	local kid = child(0, 0)
	villager(12, 0)
	tick(kid, 1)
	kid.child = false
	tick(kid, 1)
	assert(kid._villages_child_follow == nil and kid._villages_wander_anchor == nil and kid._villages_hurry == nil
		and kid.state == "stand", "a child that grows up stops following")
	local nitwit = child(0, 0, {_profession = "nitwit"})
	tick(nitwit, 1)
	assert(nitwit._villages_child_follow and nitwit._villages_child_follow.adult, "a nitwit child follows too")
	local fed = child(0, 0, {following = {}})
	tick(fed, 1)
	assert(fed._villages_child_follow == nil and fed.state == "stand", "a child following a player is left alone")
	local fleeing = child(0, 0, {state = "runaway"})
	tick(fleeing, 1)
	assert(fleeing._villages_child_follow == nil, "a child in vanilla's flight is left alone")
	setting = false
	local before = #gopaths
	local off = child(0, 0)
	tick(off, 1)
	assert(off._villages_child_follow == nil and #gopaths == before, "the setting turns it off")
	setting = true
	local adult = villager(5, 0)
	tick(adult, 1)
	assert(adult._villages_child_follow == nil, "adults are not touched")
end

-- A failed trip backs off instead of retrying each tick, and the second one gives the adult up.
setup()
do
	answer = false
	local kid = child(0, 0)
	local adult = villager(12, 0)
	tick(kid, 1)
	assert(#gopaths == 1, "one try")
	tick(kid, 3)
	assert(#gopaths == 1, "no retry during the back-off")
	tick(kid, 3)
	assert(#gopaths == 2, "a retry after the back-off")
	assert(kid._villages_wander_anchor and kid._villages_wander_anchor.pos.x == 0, "about its bed meanwhile")
	local st = kid._villages_child_follow
	st.pick_at = 0
	tick(kid, 1)
	assert(#gopaths == 2, "two failures: the adult is given up and it does not try again")
	assert(st.adult == nil and st.avoid[adult._id], "the adult is avoided for a while")
	-- A route that ends short is a failure too, and a cooldown in gopath is not a try.
	setup()
	answer = true
	local late = child(0, 0)
	villager(12, 0)
	tick(late, 1)
	late.state = "stand"
	tick(late, 1)
	assert(late._villages_child_follow.failures == 1 and late._villages_hurry == nil, "a walk that ended far off is a failure")
	setup()
	ready = false
	local waiting = child(0, 0)
	villager(12, 0)
	tick(waiting, 3)
	assert(#gopaths == 0 and waiting._villages_child_follow.failures == 0, "gopath's cooldown is waited out")
	-- A trip that takes too long is dropped.
	setup()
	local slow = child(0, 0)
	villager(12, 0)
	tick(slow, 1)
	tick(slow, 40)
	assert(slow._villages_child_follow.failures == 1 and slow.state == "stand", "a trip that takes too long is stopped")
end

-- Nothing is saved, and a reloaded child starts fresh.
setup()
do
	local kid = child(0, 0)
	villager(12, 0)
	tick(kid, 1)
	local saved = def.get_staticdata(kid)
	assert(saved._villages_child_follow == nil and saved._villages_wander_anchor == nil and saved._villages_hurry == nil,
		"following is not saved")
	assert(kid._villages_child_follow and kid._villages_hurry, "and is kept in the session")
	def.on_activate(kid, "", 0)
	assert(kid._villages_child_follow == nil and kid._villages_hurry == nil, "a reloaded child starts over")
	-- Dying stops it.
	tick(kid, 1)
	def.on_die(kid, nil, nil)
	assert(kid._villages_child_follow == nil)
end

-- No adult: wander about the bed; indoors, out to a spot outside first.
setup()
do
	local kid = child(0, 0)
	tick(kid, 1)
	local anchor = kid._villages_wander_anchor
	assert(anchor and anchor.pos.x == 0 and anchor.radius == 10 and #gopaths == 0, "with no adult it wanders about its bed")
	-- Indoors: a roof over the whole room.
	setup()
	for x = -8, 8 do
		for z = -8, 8 do nodes[key({x = x, y = 3, z = z})] = "mcl_core:stone" end
	end
	local inside = child(0, 0)
	tick(inside, 1)
	assert(#gopaths == 1, "a child indoors walks out first")
	local spot = gopaths[1].target
	assert(nodes[key({x = spot.x, y = 3, z = spot.z})] == nil, "to somewhere with no roof")
	assert(inside._villages_hurry and inside._villages_wander_anchor == nil)
	-- Arrived outside: wanders about home.
	inside.pos = {x = spot.x, y = -0.49, z = spot.z}
	inside.state = "stand"
	tick(inside, 1)
	assert(inside._villages_wander_anchor and inside._villages_wander_anchor.radius == 10, "outside it wanders about home")
	-- An adult turning up ends the walk out.
	setup()
	for x = -8, 8 do
		for z = -8, 8 do nodes[key({x = x, y = 3, z = z})] = "mcl_core:stone" end
	end
	local indoors = child(0, 0)
	tick(indoors, 1)
	assert(indoors.state == "gowp")
	villager(10, 0)
	indoors._villages_child_follow.pick_at = 0
	tick(indoors, 1)
	assert(indoors._villages_child_follow.adult and indoors._villages_child_follow.trip.kind == "adult",
		"an adult found on the way out is followed")
end

-- A child never takes part in the adults' reservations: it sets none of their fields.
setup()
do
	local kid = child(0, 0)
	villager(12, 0)
	tick(kid, 5)
	for k in pairs(kid) do
		assert(not k:match("^_villages_") or k:match("^_villages_child_follow") or k == "_villages_hurry"
			or k == "_villages_wander_anchor" or k == "_villages_goto_route", "only its own fields are set: " .. k)
	end
end


-- An adult walking steadily away: trips that reach their goal are successes, not failures,
-- and the child is not sent to its bed or made to avoid the adult.
setup()
do
	local kid = child(0, 0, {_bed = {x = 20, y = 0, z = 0}})
	local adult = villager(14, 0)
	local walked, replans = 0, 0
	for _ = 1, 300 do
		-- The adult walks on at 1.2 nodes/s along +x; the child runs to the end of its trip.
		adult.pos = {x = adult.pos.x + 0.12, y = -0.49, z = 0}
		if kid.state == "gowp" then
			local goal = kid._villages_goto_route.goal
			local step = math.min(0.32, goal.x - kid.pos.x)
			if step <= 0.05 then kid.state = "stand" else kid.pos = {x = kid.pos.x + step, y = -0.49, z = 0} end
		end
		def.do_custom(kid, 0.1)
	end
	local st = kid._villages_child_follow
	assert(st.failures == 0 and next(st.avoid) == nil and st.adult == adult, "a chase that reaches its goals has no failure or avoid")
	assert(kid.pos.x > 25, "and the child keeps up")
	assert(#gopaths < 8, "with a few trips, not one every second: " .. #gopaths)
	assert(kid._villages_wander_anchor == nil or kid._villages_wander_anchor.pos.x > 20, "and is never anchored about its bed")
end

-- A trip that arrives where the adult was is a success even if the adult has gone on.
setup()
do
	local kid = child(0, 0)
	local adult = villager(12, 0)
	tick(kid, 1)
	adult.pos = {x = 20, y = -0.49, z = 0}
	kid.pos = {x = 11, y = -0.49, z = 0}
	kid.state = "stand"
	tick(kid, 1)
	local st = kid._villages_child_follow
	assert(st.failures == 0 and st.adult == adult and st.backoff_until == 0, "reaching the goal is no failure")
	tick(kid, 2)
	assert(#gopaths == 2 and gopaths[2].target.x >= 20, "the next trip starts without penalty")
end

-- A walk the follower gave up on is no success, however near its goal it stopped (an iron
-- door 2.5 nodes short): the child backs off instead of planning and stalling again.
setup()
do
	local kid = child(0, 0)
	local adult = villager(12, 0)
	tick(kid, 1)
	assert(kid.state == "gowp")
	kid.pos = {x = 9.5, y = -0.49, z = 0}
	kid.state = "stand"
	kid._villages_follow_failed = {reason = "stalled"}
	adult.pos = {x = 20, y = -0.49, z = 0}
	tick(kid, 1)
	local st = kid._villages_child_follow
	assert(st.failures == 1 and st.backoff_until > st.t, "a give-up near the goal backs off")
	assert(kid._villages_hurry == nil and st.trip == nil)
	local count = #gopaths
	tick(kid, 3)
	assert(#gopaths == count, "and does not plan again at once")
end

-- Near through a wall is not close: it walks round. In sight, or very close, it is.
setup()
do
	local blocked = true
	minetest.line_of_sight = function() return not blocked end
	local kid = child(0, 0)
	local adult = villager(5, 0)
	tick(kid, 1)
	assert(#gopaths == 1 and kid._villages_wander_anchor == nil, "an adult 5 away behind a wall is walked to")
	-- Arrived by the way round: close now.
	kid.pos = {x = 5, y = -0.49, z = 1}
	kid.state = "stand"
	blocked = false
	tick(kid, 1)
	assert(kid._villages_wander_anchor, "in sight it wanders about the adult")
	-- Behind a fence it cannot reach: no loop, the route fails and backs off.
	blocked = true
	setup()
	answer = false
	minetest.line_of_sight = function() return false end
	local fenced = child(0, 0, {_bed = {x = -20, y = 0, z = 0}})
	villager(5, 0)
	tick(fenced, 3)
	assert(#gopaths == 1, "no retry every refresh")
	assert(fenced._villages_wander_anchor and fenced._villages_wander_anchor.pos.x == 5,
		"backing off from a nearby adult it stays about it, not about its bed")
	-- Under 3 nodes away needs no sight line.
	setup()
	local snug = child(0, 0)
	villager(2.5, 0)
	tick(snug, 1)
	assert(snug._villages_wander_anchor and #gopaths == 0, "very close counts as close")
	minetest.line_of_sight = nil
end

-- Backing off, the outdoor spot is not searched for.
setup()
do
	for x = -8, 8 do
		for z = -8, 8 do nodes[key({x = x, y = 3, z = z})] = "mcl_core:stone" end
	end
	local reads = 0
	local original = minetest.get_node_or_nil
	local inside = child(0, 0)
	tick(inside, 1)
	assert(#gopaths == 1)
	inside.state = "stand"
	inside._villages_goto_route = nil
	tick(inside, 1)
	local st = inside._villages_child_follow
	assert(st.backoff_until > st.t, "the trip that ended short backed off")
	minetest.get_node_or_nil = function(pos) reads = reads + 1; return original(pos) end
	tick(inside, 2)
	minetest.get_node_or_nil = original
	assert(#gopaths == 1, "no new trip during the back-off")
	-- Only the indoors test (a column of nodes) runs per refresh, not the ring search (dozens of columns).
	assert(reads < 80, "no ring search while backing off: " .. reads)
end

-- Outside, the anchor stays on the outdoor spot instead of drifting back to an indoor bed.
setup()
do
	for x = -8, 8 do
		for z = -8, 8 do nodes[key({x = x, y = 3, z = z})] = "mcl_core:stone" end
	end
	local inside = child(0, 0, {_bed = {x = 0, y = 0, z = 0}})
	tick(inside, 1)
	local spot = gopaths[1].target
	inside.pos = {x = spot.x, y = -0.49, z = spot.z}
	inside.state = "stand"
	tick(inside, 1)
	local anchor = inside._villages_wander_anchor
	assert(anchor and anchor.pos.x == spot.x and anchor.pos.z == spot.z, "outdoors it anchors on the spot it is on")
	inside.pos = {x = spot.x * 1.2, y = -0.49, z = spot.z * 1.2}
	tick(inside, 3)
	assert(inside._villages_wander_anchor.pos.x == spot.x, "and the anchor stays put")
	assert(#gopaths == 1, "so it does not go back and forth")
end

-- A walk that is not the trip (vanilla's walk home) is neither hurried nor abandoned.
setup()
do
	local kid = child(0, 0)
	villager(12, 0)
	tick(kid, 1)
	assert(kid._villages_hurry and kid._villages_child_follow.trip)
	-- The trip ended and vanilla began its own walk before the next refresh.
	kid._villages_goto_route = nil
	kid.state = "gowp"
	tick(kid, 0.1)
	assert(kid._villages_hurry == nil and kid._villages_child_follow.trip == nil, "a foreign walk is not hurried")
	assert(kid.state == "gowp", "nor stopped")
	local count = #gopaths
	tick(kid, 3)
	assert(kid.state == "gowp" and #gopaths == count and kid._villages_hurry == nil, "and nothing else is begun over it")
end

-- A switch roll that finds no other adult tries again in about 10 s.
setup()
do
	local kid = child(0, 0)
	villager(4, 0)
	tick(kid, 1)
	local st = kid._villages_child_follow
	st.switch_at = st.t + 1
	tick(kid, 2)
	assert(st.switch_at - st.t <= 10 and st.switch_at - st.t > 5, "retry in about 10 s")
end

print("child_follow tests passed")
