-- Run with: lua tests/flock.lua
local time = 10000 / 24000
local now, day = 1000, 1
local nodes, metas = {}, {}
local settings = {}
local players = {{pos = {x = 0, y = 0, z = 0}}}
local objects = {}
local unloaded = {}
local function key(pos) return pos.x .. "," .. pos.y .. "," .. pos.z end
local function parse(k)
	local x, y, z = k:match("(-?%d+),(-?%d+),(-?%d+)")
	return {x = tonumber(x), y = tonumber(y), z = tonumber(z)}
end

vector = {
	distance = function(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end,
	round = function(a) return {x = math.floor(a.x + 0.5), y = math.floor(a.y + 0.5), z = math.floor(a.z + 0.5)} end,
	zero = function() return {x = 0, y = 0, z = 0} end,
	new = function(a, b, c)
		if type(a) == "table" then return {x = a.x, y = a.y, z = a.z} end
		return {x = a, y = b, z = c}
	end,
}

minetest = {
	get_modpath = function() return "." end,
	get_timeofday = function() return time end,
	get_gametime = function() return now end,
	get_day_count = function() return day end,
	get_item_group = function() return 0 end,
	settings = {get = function(_, name) return settings[name] end},
	registered_nodes = {
		air = {walkable = false},
		["mcl_core:stone"] = {walkable = true, groups = {material_stone = 1}},
		["mcl_core:dirt_with_grass"] = {walkable = true, groups = {building_block = 1}},
		["mcl_core:grass_path"] = {walkable = true, groups = {path = 1, building_block = 1}},
		["mcl_bells:bell"] = {walkable = false},
		["mcl_loom:loom"] = {walkable = true},
		["mcl_doors:door"] = {walkable = false, groups = {door = 1}},
	},
	log = function() end,
	pos_to_string = function(p) return "(" .. p.x .. "," .. p.y .. "," .. p.z .. ")" end,
	get_node_or_nil = function(pos)
		if unloaded[key(pos)] then return nil end
		return {name = nodes[key(pos)] or "air"}
	end,
	get_meta = function(pos)
		return {get_string = function(_, field) return (metas[key(pos)] or {})[field] or "" end}
	end,
	get_connected_players = function()
		local list = {}
		for _, p in ipairs(players) do
			table.insert(list, {get_pos = function() return p.pos end})
		end
		return list
	end,
	get_objects_inside_radius = function(pos, radius)
		local found = {}
		for _, obj in ipairs(objects) do
			local p = obj:get_pos()
			if p and vector.distance(p, pos) <= radius then table.insert(found, obj) end
		end
		return found
	end,
	find_nodes_in_area = function(minp, maxp, names)
		local found = {}
		for k, name in pairs(nodes) do
			local p = parse(k)
			local def = minetest.registered_nodes[name]
			local hit = false
			for _, want in ipairs(names) do
				local group = want:match("^group:(.*)")
				if want == name or (group and def and def.groups and def.groups[group]) then hit = true end
			end
			if hit and p.x >= minp.x and p.x <= maxp.x and p.y >= minp.y and p.y <= maxp.y
				and p.z >= minp.z and p.z <= maxp.z then
				table.insert(found, p)
			end
		end
		table.sort(found, function(a, b) return key(a) < key(b) end)
		return found
	end,
}

local flock = dofile("flock.lua")
local common = dofile("common.lua")
common.activity_override = flock.activity_override

local function reset()
	nodes, metas, objects, unloaded = {}, {}, {}, {}
	for k in pairs(flock.registry) do flock.registry[k] = nil end
	for x = -70, 70 do
		for z = -70, 70 do nodes[key({x = x, y = -1, z = z})] = "mcl_core:stone" end
	end
end

-- A sheep entity with the parts of mcl_mobs' mob class that flock.lua uses.
local function make_sheep(x, z)
	local pos = {x = x, y = -0.49, z = z}
	local ent = {name = "mobs_mc:sheep", state = "stand", walk_velocity = 1, run_velocity = 2,
		owner = "", nametag = "", persistent = false} -- mcl_mobs defaults
	local obj = {removed = false}
	obj.get_pos = function() if obj.removed then return nil end return pos end
	obj.set_pos = function(_, p) pos.x, pos.y, pos.z = p.x, p.y, p.z end
	obj.get_luaentity = function() return ent end
	obj.remove = function() obj.removed = true end
	ent.object = obj
	ent.pos = pos
	ent.velocity = 0
	ent.heading = {1, 0}
	ent.stand = function(s) s.velocity, s.state, s.animation = 0, "stand", "stand" end
	ent.set_velocity = function(s, v) s.velocity = v end
	ent.set_animation = function(s, a) s.animation = a end
	ent.turn_in_direction = function(s, dx, dz) s.heading = {dx, dz} end
	ent.is_at_cliff_or_danger = function() return false end
	table.insert(objects, obj)
	return ent, obj
end

local spawned = 0
mcl_mobs = {
	spawn = function(pos, name)
		assert(name == "mobs_mc:sheep", "only sheep are spawned")
		spawned = spawned + 1
		local _, obj = make_sheep(pos.x, pos.z)
		return obj
	end,
}

local villager_def = {do_custom = function() end, on_die = function() end}
local sheep_def = {}
sheep_def.do_custom = function() sheep_def.vanilla_ran = (sheep_def.vanilla_ran or 0) + 1 end
local bell = dofile("bell.lua")
local canceled_routes = {}
local navigation = {cancel_goto = function(entity, token)
	local route = entity._villages_goto_route
	if not route or route.market_token ~= token then return false end
	entity._villages_goto_route = nil
	if entity.state == "gowp" then entity.state = "stand" end
	canceled_routes[#canceled_routes + 1] = token
	return true
end}
flock.install(villager_def, sheep_def, bell, navigation)
-- The sections before 15 expect near stops; the field walk is off there.
flock.tune.field = false

local ids = 0
local gopaths = {}
local function shepherd(x, z, extra)
	ids = ids + 1
	local pos = {x = x, y = -0.49, z = z}
	local self = {_id = "s" .. ids, _profession = "shepherd", state = "stand",
		_bed = {x = x, y = 0, z = z}, _jobsite = {x = x + 2, y = 0, z = z}}
	nodes[key(self._jobsite)] = "mcl_loom:loom"
	metas[key(self._jobsite)] = {villager = self._id}
	self.object = {get_pos = function() return pos end, set_velocity = function() end}
	self.pos = pos
	self.player_in_active_range = function() return self.near ~= false end
	self.ready_to_path = function() return true end
	self.gopath = function(s, target, callback, priority, token)
		table.insert(gopaths, {self = s, target = target, token = token})
		if token then s._villages_goto_route = {status = "travelling", market_token = token} end
		s.state = "gowp"
		return true
	end
	for k, v in pairs(extra or {}) do self[k] = v end
	return self
end

local function tick(self, seconds)
	for _ = 1, seconds or 1 do villager_def.do_custom(self, 1) end
end

local function flock_of(self)
	local mine = {}
	for _, obj in ipairs(objects) do
		local ent = obj:get_luaentity()
		if ent._villages_shepherd == self._id and not obj.removed then table.insert(mine, ent) end
	end
	return mine
end

local function flat(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) end

-- Drive every sheep for tenths of a second, as the engine's on_step does through do_custom.
local function step_sheep(tenths)
	for _ = 1, tenths do
		for _, obj in ipairs(objects) do
			local ent = obj:get_luaentity()
			if sheep_def.do_custom(ent, 0.1) == false and ent.velocity > 0 then
				local dx, dz = ent.heading[1], ent.heading[2]
				local len = math.sqrt(dx * dx + dz * dz)
				ent.pos.x = ent.pos.x + dx / len * ent.velocity * 0.1
				ent.pos.z = ent.pos.z + dz / len * ent.velocity * 0.1
			end
		end
	end
end

local function activity_of(villager)
	local activity
	common.as_villager(villager, function() activity = common.get_activity() end)
	return activity
end

-- 1. A shepherd with a loom gets sheep one at a time, five at most, each marked with
-- its id; a day's spawns are capped.
-- (The putter stage: no grazing walks to get in the way of the spawning.)
time = 6000 / 24000
reset()
local a = shepherd(0, 0)
tick(a, 3)
assert(#flock_of(a) == 1, "the first sheep is spawned at once, one at a time")
tick(a, 60)
assert(#flock_of(a) == 5 and spawned == 5, "five sheep, no more")
for _, ent in ipairs(flock_of(a)) do
	assert(flat(ent.pos, a.pos) <= 7, "sheep are set down beside the shepherd")
end
-- Sheep that die are replaced, within a day's allowance.
for _, ent in ipairs(flock_of(a)) do
	sheep_def.on_die(ent, ent.pos, nil)
	ent.object.removed = true
end
tick(a, 60)
assert(#flock_of(a) == 0 and spawned == 5, "no more than five a day")
day = 2
tick(a, 60)
assert(#flock_of(a) == 5 and spawned == 10, "a new day allows new sheep")
assert(a._villages_flock_total == 5, "the record counts them")
-- Sheep that vanish without a death (unloaded, stranded) are not replaced at once, only
-- after five days without a sighting.
local lost_two = flock_of(a)
lost_two[1].object.removed, lost_two[2].object.removed = true, true
day = 3
tick(a, 60)
assert(#flock_of(a) == 3 and spawned == 10, "stranded sheep are not doubled")
day = 9
tick(a, 60)
assert(#flock_of(a) == 5 and spawned == 12, "forgotten after five days")

-- 2. Children, non-shepherds, shepherds with no loom and shepherds nobody is near keep none.
reset(); spawned = 0
for name, extra in pairs({child = {child = true}, farmer = {_profession = "farmer"}, away = {near = false}}) do
	local s = shepherd(0, 0, extra)
	tick(s, 30)
	assert(spawned == 0, "no flock for " .. name)
end
local loomless = shepherd(0, 0)
metas[key(loomless._jobsite)] = {villager = "someone else"}
tick(loomless, 30)
assert(spawned == 0, "no flock without a claimed loom")

-- 3. The setting: a smaller number caps the flock; 0 turns it off and lets it go.
reset(); spawned = 0
local b = shepherd(0, 0)
settings.living_villages_flock_size = "3"
tick(b, 60)
assert(#flock_of(b) == 3, "the setting sets the flock size")
settings.living_villages_flock_size = "0"
tick(b, 2)
assert(#flock_of(b) == 0, "size 0 lets the flock go")
local before = spawned
tick(b, 30)
assert(spawned == before, "size 0 spawns none")
settings.living_villages_flock_size = nil

-- 4. A village keeps 15 sheep over its shepherds.
reset(); spawned = 0; day = 3
local crowd = {}
for i = 1, 4 do crowd[i] = shepherd(i * 3, 0) end
for _ = 1, 80 do for i = 1, 4 do tick(crowd[i]) end end
assert(spawned == flock.VILLAGE_CAP, "the village cap holds: " .. spawned)
for i = 1, 4 do assert(#flock_of(crowd[i]) <= 5) end

time = 10000 / 24000
-- 5. Following: sheep beyond FAR are pulled in, those near are left alone.
reset(); spawned = 0; day = 5
local c = shepherd(0, 0)
local near_sheep = make_sheep(2, 0)
local far_sheep = make_sheep(9, 0)
local running_sheep = make_sheep(30, 0)
for _, ent in ipairs({near_sheep, far_sheep, running_sheep}) do ent._villages_shepherd = c._id end
settings.living_villages_flock_size = nil
-- Today's sheep have been made already, so no more are added.
c._villages_flock_day, c._villages_flock_made = day, 5
tick(c)
step_sheep(1)
assert(not (flock.states[near_sheep] and flock.states[near_sheep].pull), "a sheep close by is not pulled")
assert(flock.states[far_sheep].pull and not flock.states[far_sheep].pull.run, "a sheep 9 away walks")
assert(flock.states[running_sheep].pull.run, "a sheep 30 away comes running")
assert(far_sheep.state == "walk" and far_sheep.animation == "walk" and running_sheep.animation == "run")
assert(sheep_def.vanilla_ran, "vanilla's own do_custom still runs")
local start = flat(far_sheep.pos, c.pos)
step_sheep(10)
assert(flat(far_sheep.pos, c.pos) < start, "the pulled sheep gets closer")
for _ = 1, 8 do tick(c); step_sheep(10) end
assert(flat(far_sheep.pos, c.pos) <= flock.NEAR + 0.2, "and stops within NEAR")
assert(far_sheep.state == "stand" and far_sheep.velocity == 0, "it rests there")
-- Stages that take the shepherd to a building release the flock: a pull it does not
-- renew runs out, and the sheep stay where they are.
running_sheep.pos.x = 40
time = 16000 / 24000 -- tavern
tick(c, 3)
step_sheep(40)
assert(running_sheep.state == "stand" and not flock.states[running_sheep].pull, "an unrenewed pull ends")
local stay = running_sheep.pos.x
step_sheep(30)
assert(running_sheep.pos.x == stay, "released sheep stay where they are")
tick(c, 5)
assert(not flock.states[running_sheep].pull, "no pull at the tavern stage")
time = 6000 / 24000 -- putter
tick(c)
assert(flock.states[running_sheep].pull and flock.states[running_sheep].pull.run,
	"when the shepherd is free they come running")
-- Holidays: church and bell stages release them, and putter does not.
day = 8
time = 8000 / 24000
local st = flock.states[running_sheep]
st.pull = nil
tick(c, 3)
assert(not st.pull, "the church stage releases the flock")
time = 10800 / 24000
tick(c, 3)
assert(not st.pull, "so does the bell stage")
time = 6000 / 24000
tick(c)
assert(st.pull, "and the holiday putter stage does not")
day = 5

-- 6. Under a roof the flock is left alone; a tree canopy high above is no roof, and a
-- moment under one does not drop the flock.
st.pull = nil
tick(c, 2)
assert(st.pull, "followed in the open")
nodes[key({x = 0, y = 7, z = 0})] = "mcl_core:stone"
st.pull = nil
tick(c, 4)
assert(st.pull, "a canopy high above is not a roof")
nodes[key({x = 0, y = 7, z = 0})] = nil
nodes[key({x = 0, y = 4, z = 0})] = "mcl_core:stone"
tick(c, 1)
assert(st.pull, "one tick under a roof does not drop the flock")
tick(c, 4)
step_sheep(40)
assert(not st.pull, "a shepherd under a roof is not followed")
nodes[key({x = 0, y = 4, z = 0})] = nil
tick(c, 1)
assert(not st.pull, "and not at the first tick in the open")
tick(c, 4)
assert(st.pull, "but is again in the open")

-- 7. Stuck against a fence, the sheep rests and vanilla's wander takes over.
st.pull = nil
running_sheep.pos.x, running_sheep.pos.z = 20, 0
tick(c)
assert(st.pull)
for _ = 1, 100 do sheep_def.do_custom(running_sheep, 0.1) end
assert(not st.pull and st.rest_until > now, "a stuck sheep rests")
tick(c, 2)
assert(not st.pull, "and is not pulled again while it rests")
now = now + 10
tick(c)
assert(st.pull, "but is, after the rest")

-- 7b. Continuous danger checks: a sheep pulled over many steps toward a ledge or water
-- stops short of it instead of walking off, and a wall in the line holds it back.
local function pulled_toward(x_shepherd, setup)
	reset()
	local sh = shepherd(x_shepherd, 0)
	sh._villages_flock_day, sh._villages_flock_made = day, 5
	local sheep = make_sheep(0, 0)
	sheep._villages_shepherd = sh._id
	setup()
	for _ = 1, 25 do tick(sh); step_sheep(10) end
	return sh, sheep
end
local _, ledge_sheep = pulled_toward(-20, function()
	for x = -70, -5 do nodes[key({x = x, y = -1, z = 0})] = nil end
end)
assert(ledge_sheep.pos.x > -5.5, "a pulled sheep stops at a drop, at " .. ledge_sheep.pos.x)
assert(ledge_sheep.pos.x < -1, "but did walk toward the shepherd")
minetest.registered_nodes["default:water"] = {walkable = false, liquidtype = "source", groups = {water = 3}}
local _, wet_sheep = pulled_toward(-20, function()
	for x = -70, -5 do if x ~= -18 then nodes[key({x = x, y = 0, z = 0})] = "default:water" end end
end)
assert(wet_sheep.pos.x > -5.5 and wet_sheep.pos.x < -1, "a pulled sheep stops at water, at " .. wet_sheep.pos.x)
local _, walled = pulled_toward(-20, function() nodes[key({x = -3, y = 1, z = 0})] = "mcl_core:stone" end)
assert(walled.pos.x == 0, "a sheep is not pulled through a wall")
local _, stepped = pulled_toward(-20, function() nodes[key({x = -3, y = 0, z = 0})] = "mcl_core:stone" end)
assert(stepped.pos.x < -1, "a one-block step is no wall")

-- 8. A drop in the way stops the sheep.
reset(); spawned = 0; day = 5
c = shepherd(0, 0)
c._villages_flock_day, c._villages_flock_made = day, 5
far_sheep = make_sheep(9, 0)
running_sheep = make_sheep(30, 0)
for _, ent in ipairs({far_sheep, running_sheep}) do ent._villages_shepherd = c._id end
tick(c)
st = flock.states[running_sheep]
local edge = make_sheep(15, 0)
edge._villages_shepherd = c._id
edge.is_at_cliff_or_danger = function() return "free fall" end
tick(c, 11) -- it is found at the next scan
step_sheep(3)
assert(edge.state == "stand" and flock.states[edge].rest_until, "a sheep at a drop rests")

-- 8b. A flock sheep wandering on vanilla's rules does not walk off a ledge (#255).
local wander = make_sheep(0, 40)
wander._villages_shepherd = c._id
wander.object.get_velocity = function() return {x = 0, y = -0.9, z = 1} end -- walking +z
for z = 42, 50 do for y = -3, -1 do nodes[key({x = 0, y = y, z = z})] = nil end end
wander.state = "walk"
sheep_def.do_custom(wander, 0.1)
assert(wander.state == "walk", "a sheep with ground ahead keeps walking")
for y = -3, -1 do nodes[key({x = 0, y = y, z = 41})] = nil end
sheep_def.do_custom(wander, 0.1)
assert(wander.state == "stand", "a wandering sheep stops at a drop")

-- Cases where the ledge check must not stand the sheep.
local function wanderer(vx, vy, vz, tweak)
	local w = make_sheep(0, 40)
	w._villages_shepherd = c._id
	w.object.get_velocity = function() return {x = vx, y = vy, z = vz} end
	w.state = "walk"
	if tweak then tweak(w) end
	sheep_def.do_custom(w, 0.1)
	table.remove(objects) -- keep it out of later scans
	return w
end
-- (the drop is still at z 41; the cell is solid at z 40)
assert(wanderer(0, -0.9, 0, nil).state == "walk", "near-zero velocity does not stand")
assert(wanderer(0, -3, 1, nil).state == "walk", "a fast fall is not stood")
assert(wanderer(0, -0.9, 1, function(w) w.standing_in = "default:water" end).state == "walk",
	"a sheep in water keeps walking")
assert(wanderer(0, -0.9, 1, function(w) w.standing_on = "air" end).state == "walk",
	"a sheep off the ground keeps walking")
assert(wanderer(0, -0.9, 1, nil).state == "stand", "control: the drop stands it")
assert(wanderer(0, -0.9, 1, function(w) flock.states[w] = {blocked = 0, pull = {x = 0, y = 0, z = -100, left = 5, check_at = 5, last = {x = 0, z = 40}}} end).state == "walk",
	"a pulled sheep is the pull's, not the ledge check's (it walks away from the drop)")
nodes[key({x = 0, y = -2, z = 41})] = "mcl_core:stone" -- a one-block drop, not two
assert(wanderer(0, -0.9, 1, nil).state == "walk", "a 1-block drop keeps walking")
nodes[key({x = 0, y = -2, z = 41})] = nil

-- 9. Far behind: set down beside the shepherd if no one sees it, not if someone does.
local lost = make_sheep(60, 0)
lost._villages_shepherd = c._id
-- mcl_mobs takes fall damage from the drop between old_y (the last height it stood still
-- at) and where it stands (physics.lua check_falling): a sheep lifted from a hill must not
-- carry its old height down with it (#248).
lost.old_y = 17
players = {{pos = {x = 56, y = 0, z = 0}}, {pos = {x = 0, y = 0, z = 0}}}
tick(c, 11)
assert(lost.pos.x == 60, "a lost sheep in sight is not moved")
assert(lost.old_y == 17, "a sheep left where it stands keeps its record")
players = {{pos = {x = 0, y = 0, z = 0}}}
tick(c, 2)
assert(flat(lost.pos, c.pos) <= 7, "out of sight it is set down by the shepherd")
assert(lost.old_y == lost.pos.y, "a sheep set down is not taken to have fallen from where it was")
players = {{pos = {x = 0, y = 0, z = 0}}}

-- 10. The shepherd reloaded: a new entity with the same id finds the flock again.
reset(); spawned = 0; day = 9
settings.living_villages_flock_size = nil
local d = shepherd(0, 0)
tick(d, 60)
local kept = flock_of(d)
assert(#kept == 5)
local reloaded = shepherd(0, 0)
reloaded._id = d._id
reloaded._jobsite = d._jobsite
metas[key(d._jobsite)] = {villager = d._id}
reloaded._villages_flock_day, reloaded._villages_flock_made = d._villages_flock_day, d._villages_flock_made
local before_spawn = spawned
tick(reloaded, 20)
assert(spawned == before_spawn, "a reloaded shepherd does not spawn a second flock")
assert(#flock.sessions[reloaded].sheep == 5, "it found its sheep again")
-- Persistence: the sheep carry a plain string, and nothing session-only is on them.
for _, ent in ipairs(kept) do
	assert(type(ent._villages_shepherd) == "string")
	for k in pairs(ent) do assert(not tostring(k):find("pull"), "no pull state on the entity") end
end

-- 11. A lost claim lets them go, after the grace period; death at once.
metas[key(d._jobsite)] = {villager = "other"}
tick(d, flock.GRACE - 5)
assert(#flock_of(d) == 5, "a missing claim is waited out")
tick(d, 10)
assert(#flock_of(d) == 0, "a lost claim releases the flock")
local e = shepherd(0, 0)
tick(e, 20)
assert(#flock_of(e) >= 1)
villager_def.on_die(e, e.pos, nil)
assert(#flock_of(e) == 0, "a dead shepherd's sheep are released")

-- 12. Herding in the work stage: grazing stops about the bell, and no pull to the loom.
reset(); spawned = 0; day = 6; time = 10000 / 24000
gopaths = {}
nodes[key({x = 15, y = 5, z = 0})] = "mcl_bells:bell"
local center = bell.center_of({x = 15, y = 5, z = 0})
local f = shepherd(0, 0)
tick(f, 3)
assert(#gopaths >= 1, "the shepherd sets off for a grazing stop")
local stop = gopaths[1].target
assert(flat(stop, center) <= 21 and flat(stop, center) >= 4, "the stop is about the bell")
assert(activity_of(f) == "herd", "vanilla is told the shepherd is not at work")
assert(flock.status(f):find("grazing out"), "the inspector says so: " .. flock.status(f))
assert(flock.status(shepherd(40, 40, {_profession = "farmer"})) == "not a shepherd")
assert(activity_of(shepherd(40, 40, {_profession = "farmer"})) == "work", "others are unaffected")
-- It arrives and lingers with its wander about the stop.
f.pos.x, f.pos.z = stop.x, stop.z
f.state = "stand"
tick(f)
assert(f._villages_wander_anchor and f._villages_wander_anchor.radius == 3
	and flat(f._villages_wander_anchor.pos, stop) == 0, "it grazes about the stop")
local walks = #gopaths
tick(f, 10)
assert(#gopaths == walks, "it lingers before the next stop")
tick(f, 41)
assert(#gopaths == walks + 1 and f._villages_wander_anchor == nil, "then goes to another")
-- On an ordinary workday it does not return to the loom for a rest: it stays out grazing.
f.state = "stand"
tick(f, 400)
assert(flock.sessions[f].herd.phase == "out" and activity_of(f) == "herd", "no routine loom visits")
-- A loom rest after route failures that cannot arrive times out rather than holding the herd there.
local rest = flock.sessions[f].herd
rest.phase, rest.since = "loom", flock.sessions[f].clock
f.pos.x, f.pos.z = f._jobsite.x + 20, f._jobsite.z
tick(f, 100)
assert(rest.phase == "loom", "an unreachable loom is waited for a while")
tick(f, 100)
assert(rest.phase == "out", "an unreachable loom does not stall grazing")
-- The flock does not follow it there.
for _, ent in ipairs(flock_of(f)) do ent.pos.x = 30 end
tick(f, 3)
step_sheep(40)
for _, ent in ipairs(flock_of(f)) do
	assert(not (flock.states[ent] and flock.states[ent].pull), "no flock at the loom")
end
-- The tavern stage ends the herd and stops its walk.
f.state = "gowp"
f._villages_herd_probe = nil
time = 16000 / 24000
villager_def.do_custom(f, 1)
assert(f.state == "stand", "the herd walk ends with the stage")
assert(activity_of(f) ~= "herd")

-- The day before a holiday keeps the shepherd at its loom for the whole work stage.
reset(); spawned = 0; day = 3; time = 10000 / 24000; gopaths = {}
nodes[key({x = 15, y = 5, z = 0})] = "mcl_bells:bell"
local loom_day = shepherd(0, 0)
tick(loom_day, 300)
assert(#gopaths == 0 and flock.sessions[loom_day].herd == nil,
	"a preholiday workday does not start grazing")
assert(activity_of(loom_day) == "work", "vanilla keeps the shepherd working at its loom")

-- A calendar change to a preholiday day ends any active grazing walk or anchor.
reset(); spawned = 0; day = 6; time = 10000 / 24000; gopaths = {}
nodes[key({x = 15, y = 5, z = 0})] = "mcl_bells:bell"
local switching = shepherd(0, 0)
tick(switching, 3)
assert(switching.state == "gowp", "the ordinary day starts a grazing route")
day = 3
tick(switching)
assert(switching.state == "stand" and flock.sessions[switching].herd == nil,
	"the preholiday change stops the active route")
assert(activity_of(switching) == "work", "vanilla takes over loom work")

reset(); spawned = 0; day = 6; time = 10000 / 24000; gopaths = {}
nodes[key({x = 15, y = 5, z = 0})] = "mcl_bells:bell"
local anchored = shepherd(0, 0)
tick(anchored, 3)
local anchor_stop = gopaths[1].target
anchored.pos.x, anchored.pos.z, anchored.state = anchor_stop.x, anchor_stop.z, "stand"
tick(anchored)
assert(anchored._villages_wander_anchor, "arrival anchors the grazing pause")
day = 3
tick(anchored)
assert(not anchored._villages_wander_anchor and flock.sessions[anchored].herd == nil,
	"the preholiday change clears the grazing anchor")
assert(activity_of(anchored) == "work")

-- 12. A shepherd with no bed (vanilla gives one only at night) grazes about the bell all the
-- same, within 90 of its loom; and about the loom with no bell.
reset(); gopaths = {}; day = 6; time = 10000 / 24000
nodes[key({x = 15, y = 5, z = 0})] = "mcl_bells:bell"
local bedless = shepherd(0, 0)
bedless._bed = nil
tick(bedless, 3)
assert(#gopaths >= 1 and flat(gopaths[1].target, center) <= 21, "no bed: it still goes out about the bell")
assert(activity_of(bedless) == "herd")
assert(flock.status(bedless):find("grazing out"))
bedless.state = "stand"
reset(); gopaths = {}
local bedless_loom = shepherd(0, 0)
bedless_loom._bed = nil
tick(bedless_loom, 3)
assert(#gopaths == 1 and flat(gopaths[1].target, bedless_loom._jobsite) <= 13, "no bed, no bell: about the loom")
-- A bed that turns up later bounds the area again (a bed 60 away leaves no room).
bedless_loom._bed = {x = 60, y = 0, z = 0}
bedless_loom.state = "stand"
now = now + 700
tick(bedless_loom, 3)
assert(activity_of(bedless_loom) ~= "herd" or #gopaths >= 1)

-- 12a. A route still being planned (the villager stands, route status "planning") is a
-- stop under way, not a failed one; three of those used to send the shepherd back to the loom.
reset(); gopaths = {}; time = 10000 / 24000
nodes[key({x = 15, y = 5, z = 0})] = "mcl_bells:bell"
local slow = shepherd(0, 0)
slow.gopath = function(s, target)
	table.insert(gopaths, {self = s, target = target})
	s._villages_goto_route = {status = "planning"}
	return true
end
tick(slow, 12)
assert(#gopaths == 1, "it waits for the planner: one stop, not " .. #gopaths)
assert(activity_of(slow) == "herd", "and is still out grazing")
slow._villages_goto_route = nil
slow.state = "gowp"
slow.pos.x = gopaths[1].target.x
slow.pos.z = gopaths[1].target.z
tick(slow, 2)
slow.state = "stand"
tick(slow, 3)
assert(slow._villages_wander_anchor, "it grazes at the stop once the walk is done")

-- 12a1. A walk that arrives a few nodes from the stop (the route's last cell is beside it)
-- is a stop reached: used to be counted failed, and three in a row sent the shepherd back.
reset(); gopaths = {}; time = 10000 / 24000
nodes[key({x = 15, y = 5, z = 0})] = "mcl_bells:bell"
local near_miss = shepherd(0, 0)
tick(near_miss, 2)
local want = gopaths[1].target
near_miss.pos.x, near_miss.pos.z = want.x + 3, want.z
near_miss.state = "stand"
near_miss._villages_goto_route = {status = "arrived"}
tick(near_miss, 2)
assert(near_miss._villages_wander_anchor and near_miss._villages_wander_anchor.pos.x == want.x + 3,
	"it grazes where the walk ended")
assert(activity_of(near_miss) == "herd")

-- 12a2. A failed route makes navigation.lua refuse every goto for its retry time; the
-- refusals are waited out, not counted as failed stops (three of them used to end the
-- grazing for the minute at the loom, so a shepherd with one unreachable stop hardly left).
reset(); gopaths = {}; time = 10000 / 24000
nodes[key({x = 15, y = 5, z = 0})] = "mcl_bells:bell"
local refused = shepherd(0, 0)
local refusals = 0
refused.gopath = function(s, target)
	if s._villages_goto_route and s._villages_goto_route.status == "retry" and now < s._villages_goto_route.retry_at then
		refusals = refusals + 1
		return false
	end
	table.insert(gopaths, {self = s, target = target})
	if #gopaths == 1 then
		s._villages_goto_route = {status = "planning"}
	else
		s.state = "gowp"
	end
	return true
end
local start_now = now
tick(refused, 1)
assert(#gopaths == 1)
refused._villages_goto_route = {status = "retry", retry_at = now + 30}
for _ = 1, 12 do now = now + 1; tick(refused, 1) end
assert(refusals == 0, "it does not even ask while navigation refuses")
assert(activity_of(refused) == "herd", "and is still out grazing, not back at the loom")
now = now + 30
tick(refused, 2)
assert(#gopaths >= 2, "then it tries another stop")
now = start_now

-- 12b. A bell too far from the loom is not used: the stops would drop the job.
reset(); gopaths = {}; time = 10000 / 24000
nodes[key({x = -30, y = 5, z = 0})] = "mcl_bells:bell"
local remote = shepherd(0, 0)
nodes[key(remote._jobsite)] = nil
remote._jobsite = {x = 65, y = 0, z = 0}
nodes[key(remote._jobsite)] = "mcl_loom:loom"
metas[key(remote._jobsite)] = {villager = remote._id}
tick(remote, 5)
assert(#gopaths >= 1 and flat(gopaths[1].target, remote._jobsite) <= 13,
	"a bell where the loom would be dropped is passed over: it grazes about the loom")
remote._bed = nil

-- 13. No bell: it grazes about the loom. A bell 45 from the bed is used (the bed bounds nothing).
reset(); gopaths = {}; time = 10000 / 24000
local h = shepherd(0, 0)
tick(h, 3)
assert(#gopaths == 1 and flat(gopaths[1].target, h._jobsite) <= 13, "no bell: about the loom")
reset(); gopaths = {}
nodes[key({x = 45, y = 5, z = 0})] = "mcl_bells:bell"
local far_home = shepherd(0, 0)
tick(far_home, 3)
assert(#gopaths == 1 and flat(gopaths[1].target, {x = 45, z = 0}) <= 21, "a bell 45 from the bed is used")

-- 14. Trading holds the herd.
reset(); gopaths = {}
local t = shepherd(0, 0, {_trading_players = {x = true}})
tick(t, 5)
assert(#gopaths == 0, "no herding while someone is trading")

local center = {x = 15, y = 0, z = 0}
local function fresh(bed_x, door_x, loom_x)
	reset(); gopaths = {}; day = 6; time = 10000 / 24000; now = now + 700
	for x = -70, 70 do
		for z = -70, 70 do nodes[key({x = x, y = -1, z = z})] = "mcl_core:dirt_with_grass" end
	end
	nodes[key({x = 15, y = 5, z = 0})] = "mcl_bells:bell"
	nodes[key({x = 15 + (door_x or 10), y = 0, z = 0})] = "mcl_doors:door"
	local s = shepherd(loom_x or 0, 0)
	s._bed = {x = bed_x or 15, y = 0, z = 0}
	return s
end
local function next_stop(rover, offset)
	local n = #gopaths
	for _ = 1, 400 do
		now = now + 1
		tick(rover, 1)
		if #gopaths > n then break end
		local last = gopaths[#gopaths]
		if last then rover.pos.x, rover.pos.z, rover.state = last.target.x + (offset or 0), last.target.z + (offset or 0), "stand" end
	end
	assert(#gopaths > n, "it sets off for another stop")
	return gopaths[#gopaths].target
end

-- 15. Green pastures (#253): outward ring search picks the nearest open grass,
-- avoids paths and building materials nearby, and then drifts between pasture stops.
flock.tune.field = true
local rover = fresh()
local target = next_stop(rover)
assert(flat(target, center) >= 14 and flat(target, center) <= 17, "nearest pasture ring is 15 from the bell")
assert(flock.sessions[rover].herd.field_stop, "a green meadow is a field stop")
local next_target = next_stop(rover, 0.49)
local step = flat(target, next_target)
assert(step >= 7 and step <= 13, "fractional shepherd positions still get a pasture about 10 nodes on")

-- A moving shepherd restarts an in-flight drift scan around its new position.
rover = fresh()
tick(rover, 1)
local moving_herd = flock.sessions[rover].herd
moving_herd.pasture_started, moving_herd.stop, moving_herd.walking = true, nil, false
rover.pos.x, rover.pos.z, rover.state = 15, 15, "stand"
tick(rover, 1)
local scan = moving_herd.pasture_search
assert(scan and scan.drift, "drift pasture search starts around the shepherd")
rover.pos.x, moving_herd.stop, moving_herd.walking, rover.state = 22, nil, false, "stand"
tick(rover, 1)
scan = moving_herd.pasture_search
assert(scan and scan.center.x == rover.pos.x, "moving during a scan restarts its tile bounds")

-- A path beside the closest ring candidate sends the shepherd to another meadow in the same
-- outward ring. It does not need the village building scan to find it.
rover = fresh()
nodes[key({x = 30, y = -1, z = 0})] = "mcl_core:grass_path"
target = next_stop(rover)
assert(flat(target, center) <= 17, "a nearby clear pasture still wins")
assert(flat(target, {x = 30, z = 0}) > 5, "the shepherd avoids paths within five nodes")

-- A stone paved area also disqualifies its candidate. Open grass around the candidate is required.
rover = fresh()
for x = 27, 33 do
	for z = -3, 3 do nodes[key({x = x, y = -1, z = z})] = "mcl_core:stone" end
end
target = next_stop(rover)
assert(flat(target, {x = 30, z = 0}) > 5, "the shepherd avoids paving near a pasture")

-- The setting bounds outward search; zero retains the old village stops.
settings.living_villages_flock_range = "5"
rover = fresh()
target = next_stop(rover)
assert(flat(target, center) <= 22, "small search range stays inside its cap")
settings.living_villages_flock_range = "0"
rover = fresh()
for i = 1, 4 do assert(flat(next_stop(rover), center) <= 21, "range zero keeps stops near the bell") end
settings.living_villages_flock_range = nil

-- With no bell, search starts from the loom and remains inside its 90-node validation bound.
rover = fresh()
for k, v in pairs(nodes) do if v == "mcl_bells:bell" then nodes[k] = nil end end
target = next_stop(rover)
assert(flat(target, rover._jobsite) >= 13 and flat(target, rover._jobsite) <= 18, "no bell: nearest pasture is about the loom")
assert(flat(target, rover._jobsite) <= 90, "pasture stays within loom reach")

-- With no meadow within range it logs once and falls back to the usual stops.
rover = fresh()
for k in pairs(nodes) do
	local p = parse(k)
	if p.y == -1 and flat(p, center) >= 13 then nodes[k] = "mcl_core:stone" end
end
for i = 1, 3 do assert(flat(next_stop(rover), center) <= 21, "no pasture: usual stop fallback stays near") end

-- A failed pasture route is followed by an old village stop, never another field attempt.
rover = fresh()
local tries = {}
rover.gopath = function(s, goal)
	table.insert(tries, goal)
	if #tries == 1 then return false end
	s.state = "gowp"
	return true
end
for _ = 1, 20 do
	tick(rover, 1)
	if #tries >= 2 then break end
end
assert(#tries == 2 and not flock.sessions[rover].herd.field_stop, "after a refused pasture the accepted stop is near: " .. #tries .. ", " .. tostring(flock.sessions[rover].herd.field_stop))
-- Repeated failures still send it to the loom; successful arrival clears the count.
rover = fresh()
local script = {false, false, true, false, false}
local attempts = 0
rover.gopath = function(s, goal)
	attempts = attempts + 1
	local ok = table.remove(script, 1)
	if ok == nil then ok = true end
	if ok then s.state = "gowp"; table.insert(gopaths, {target = goal}) end
	return ok
end
tick(rover, 35)
assert(attempts == 3 and rover.state == "gowp", "two refusals, then a pasture")
rover.pos.x, rover.pos.z, rover.state = gopaths[1].target.x, gopaths[1].target.z, "stand"
tick(rover, 1)
tick(rover, 45)
tick(rover, 3)
assert(attempts >= 5 and flock.sessions[rover].herd.phase == "out" and activity_of(rover) == "herd",
	"scattered failures do not send it to the loom")
rover = fresh()
rover.gopath = function() attempts = attempts + 1; return false end
tick(rover, 35)
assert(flock.sessions[rover].herd.phase == "loom", "three in a row do")
-- The return margin: 10 game minutes before the work stage ends (15500 ticks) a shepherd out at a
-- field stop heads for the loom (vanilla's walk, so the herd answers no "herd" activity) and starts
-- no new stop; a herd is not started then either.
rover = fresh()
local field_at = next_stop(rover)
rover.pos.x, rover.pos.z, rover.state = field_at.x, field_at.z, "stand"
tick(rover, 2)
assert(flock.sessions[rover].herd.field_stop, "out at a field stop")
local walks = #gopaths
time = 15400 / 24000
tick(rover, 1)
assert(flock.sessions[rover].herd.phase == "loom" and not flock.sessions[rover].herd.field_stop,
	"ten minutes before the end it goes back to the loom")
assert(activity_of(rover) ~= "herd", "and vanilla sends it there")
now = now + 120
tick(rover, 120)
assert(#gopaths == walks and flock.sessions[rover].herd.phase == "loom", "no new stop, the loom phase does not end")
time = 15600 / 24000
tick(rover, 2)
assert(flock.sessions[rover].herd == nil, "nothing is left of the herd at the stage end")
rover = fresh()
time = 15400 / 24000
tick(rover, 12)
assert(#gopaths == 0 and flock.sessions[rover].herd == nil, "no herd is started in the last minutes")
time = 10000 / 24000
-- The margin is real seconds: 1.5 walks home at 1.2 nodes/s plus 20 s (60 s at least), turned into
-- ticks by time_speed (ticks per real second = time_speed / 3.6).
local function heads_home(distance, seconds_left, time_speed)
	settings.time_speed = tostring(time_speed)
	local r = fresh()
	next_stop(r)
	r.pos.x, r.pos.z, r.state = 2 + distance, 0, "stand"
	tick(r, 2)
	assert(flock.sessions[r].herd.phase == "out")
	time = (15500 - seconds_left * time_speed / 3.6) / 24000
	tick(r, 1)
	local home = flock.sessions[r].herd.phase == "loom"
	settings.time_speed = nil
	return home
end
for _, speed in ipairs({72, 144, 36}) do
	assert(heads_home(68, 100, speed), "70 out, 100 s left at time_speed " .. speed .. ": back to the loom")
	assert(not heads_home(68, 130, speed), "70 out, 130 s left at time_speed " .. speed .. ": still out")
	assert(not heads_home(5, 100, speed), "5 out, 100 s left at time_speed " .. speed .. ": still out")
	assert(heads_home(5, 50, speed), "5 out, 50 s left at time_speed " .. speed .. ": back to the loom")
end
-- A stage change while out in the field ends the herd.
rover = fresh()
next_stop(rover)
local herd_token = gopaths[#gopaths].token
assert(herd_token and rover._villages_goto_route.market_token == herd_token, "herd routes carry their ownership token")
time = 19000 / 24000
tick(rover, 2)
assert(flock.sessions[rover].herd == nil, "the herd ends with the work stage")
assert(rover._villages_goto_route == nil and canceled_routes[#canceled_routes] == herd_token,
	"a stage change cancels the herd-owned route")

-- A route that replaced the herd route belongs to another system and survives handoff.
rover = fresh()
next_stop(rover)
local other_token = {}
rover._villages_goto_route = {status = "travelling", market_token = other_token}
rover.state = "gowp"
time = 19000 / 24000
tick(rover, 2)
assert(flock.sessions[rover].herd == nil and rover._villages_goto_route.market_token == other_token
	and rover.state == "gowp", "ending a herd leaves an unrelated replacement route alone")

-- 17. A pasture beyond a town (#349): paved-about greens near the bell used to use up the
-- 256-candidate budget before the search reached open country.
settings.living_villages_flock_range = "60"
rover = fresh()
for x = -70, 70 do
	for z = -70, 70 do
		if flat({x = x, z = z}, center) <= 45 and x % 8 == 0 then nodes[key({x = x, y = -1, z = z})] = "mcl_core:grass_path" end
	end
end
target = next_stop(rover)
assert(flock.sessions[rover].herd.field_stop, "a pasture beyond the town is found")
assert(flat(target, center) > 45 and flat(target, center) <= 75, "past the paved greens: " .. flat(target, center))

-- From one pasture stop the short hop to the next is searched in full: the only clear ground
-- about it, a single cell's worth, is found.
settings.living_villages_flock_range = "60"
rover = fresh()
local first = next_stop(rover)
rover.pos.x, rover.pos.z, rover.state = first.x, first.z, "stand"
local out = flat(first, center)
local pocket = {x = math.floor(first.x + (first.x - center.x) / out * 10 + 0.5),
	z = math.floor(first.z + (first.z - center.z) / out * 10 + 0.5)}
for x = first.x - 20, first.x + 20 do
	for z = first.z - 20, first.z + 20 do
		-- Scattered paths spoil the grass all round; a paved ring leaves the pocket one good cell.
		local off = math.max(math.abs(x - pocket.x), math.abs(z - pocket.z))
		if off == 6 or off > 6 and x % 4 == 0 and z % 4 == 0 then
			nodes[key({x = x, y = -1, z = z})] = "mcl_core:grass_path"
		end
	end
end
now = now + 120 -- the pasture cache has expired
target = next_stop(rover)
assert(flock.sessions[rover].herd.field_stop and target.x == pocket.x and target.z == pocket.z,
	"the only pasture a short hop away is found")

-- A field stop may be higher than 2 above the bell, but not without limit.
local function hill(height)
	rover = fresh()
	local floor = {}
	for k in pairs(nodes) do
		local p = parse(k)
		if p.y == -1 and flat(p, center) >= 14 then floor[#floor + 1] = p end
	end
	for _, p in ipairs(floor) do
		do
			nodes[key(p)] = "mcl_core:stone"
			nodes[key({x = p.x, y = height - 1, z = p.z})] = "mcl_core:dirt_with_grass"
			for y = 0, height - 2 do nodes[key({x = p.x, y = y, z = p.z})] = "mcl_core:dirt" end
		end
	end
	return next_stop(rover)
end
target = hill(5)
assert(flock.sessions[rover].herd.field_stop and target.y == 5, "a pasture 5 above the bell is used")
target = hill(12)
assert(not flock.sessions[rover].herd.field_stop, "a pasture 12 above the bell is not")
settings.living_villages_flock_range = nil
flock.tune.field = false

-- 18. Sheep removed with their shepherd (#349).
local function far_players() players[1].pos = {x = 500, y = 0, z = 0} end
local function near_players() players[1].pos = {x = 0, y = 0, z = 0} end
local function marked(s, n)
	for i = 1, n or 3 do
		local ent = make_sheep(1 + i, 1)
		ent._villages_shepherd = s._id
	end
	s._villages_flock_total = n or 3
	s._villages_flock_day, s._villages_flock_made = day, 5
end
local function alive_count()
	local n = 0
	for _, obj in ipairs(objects) do if not obj.removed then n = n + 1 end end
	return n
end
time = 6000 / 24000; day = 5

-- A dead shepherd: sheep nobody sees go at once; seen ones are marked, left alone by the
-- flock, and go when the last player leaves, even from a fresh load.
reset(); near_players()
local mourner = shepherd(0, 0)
marked(mourner)
tick(mourner, 12)
villager_def.on_die(mourner, mourner.pos, nil)
assert(alive_count() == 3, "a seen sheep is not removed")
for _, obj in ipairs(objects) do
	local ent = obj:get_luaentity()
	assert(ent._villages_remove and ent._villages_shepherd == nil and not flock.states[ent], "marked, and no longer flock")
end
step_sheep(30)
assert(alive_count() == 3, "still seen, still there")
far_players()
step_sheep(5)
assert(alive_count() == 0, "removed once unseen")
reset(); far_players()
local ghost = make_sheep(3, 3)
ghost._villages_remove = true -- as loaded from staticdata
step_sheep(15)
assert(ghost.object.removed, "the mark survives a save and load")
-- The dead shepherd's loaded sheep go straight away when unseen.
reset(); far_players()
mourner = shepherd(0, 0)
marked(mourner)
tick(mourner, 12)
villager_def.on_die(mourner, mourner.pos, nil)
assert(alive_count() == 0, "unseen sheep go with the shepherd")
-- Unmarked sheep are never touched, nor claimed ones.
reset(); far_players()
local stray, named, owned = make_sheep(2, 2), make_sheep(3, 3), make_sheep(4, 4)
named._villages_shepherd, named.nametag = "x", "Dolly"
owned._villages_shepherd, owned.tamed = "x", true
local keeper = shepherd(0, 0, {_id = "x"})
keeper._villages_flock_total = 2
local bred, bought = make_sheep(5, 5), make_sheep(6, 6)
bred._villages_shepherd, bred.persistent = "x", true
bought._villages_shepherd, bought.owner = "x", "someone"
metas[key(keeper._jobsite)] = {villager = "other"}
tick(keeper, flock.GRACE + 5)
assert(not stray.object.removed and not stray._villages_remove, "a sheep with no mark is left")
assert(not named.object.removed and not owned.object.removed, "named and tamed sheep are only released")
assert(named._villages_shepherd == nil and owned._villages_shepherd == nil and not named._villages_remove)
assert(not bred.object.removed and not bought.object.removed and not bred._villages_remove
	and not bought._villages_remove, "bred and owned sheep are only released")
-- A sheep pending removal that a player claims meanwhile has its mark cleared and stays.
near_players()
local pending = make_sheep(3, 3)
pending._villages_remove = true
pending.nametag = "Wooly"
far_players()
step_sheep(15)
assert(not pending.object.removed and not pending._villages_remove, "a claimed pending sheep survives")
-- A lowered flock size drops the extras, and a lost loom the rest after the grace period.
reset(); far_players()
local sized = shepherd(0, 0)
marked(sized, 5)
settings.living_villages_flock_size = "3"
tick(sized, 12)
assert(alive_count() == 3 and sized._villages_flock_total == 3, "the extras are removed, and not recorded")
settings.living_villages_flock_size = nil
metas[key(sized._jobsite)] = {villager = "other"}
tick(sized, flock.GRACE - 5)
assert(alive_count() == 3, "a lost claim is waited out")
tick(sized, 10)
assert(alive_count() == 0 and sized._villages_flock_total == nil, "a lost loom removes the flock")
-- An unloaded loom is unknown, not lost: the flock stays, however long, and the grace clock
-- does not run; a loaded loom held by someone else still counts.
reset(); far_players()
local waiting = shepherd(0, 0)
marked(waiting)
tick(waiting, 2)
unloaded[key(waiting._jobsite)] = true
tick(waiting, flock.GRACE * 3)
assert(alive_count() == 3 and waiting._villages_flock_total == 3, "an unloaded loom keeps the flock")
unloaded[key(waiting._jobsite)] = nil
metas[key(waiting._jobsite)] = {villager = "other"}
tick(waiting, flock.GRACE - 5)
assert(alive_count() == 3, "the grace clock starts only when the loom is seen lost")
tick(waiting, 10)
assert(alive_count() == 0, "a loaded loom that is not its own releases the flock")
-- A villager that is no longer a shepherd when it loads still lets its flock go; others are unaffected.
reset(); far_players()
local retired = shepherd(0, 0, {_profession = "farmer"})
marked(retired)
tick(retired, flock.GRACE - 5)
assert(alive_count() == 3, "waits out the grace period")
tick(retired, 10)
assert(alive_count() == 0 and retired._villages_flock_total == nil, "a former shepherd releases its flock")
local bystander = make_sheep(5, 5)
bystander._villages_shepherd = "someone"
local farmer, kid = shepherd(0, 0, {_profession = "farmer"}), shepherd(0, 0, {child = true})
tick(farmer, 60); tick(kid, 60)
assert(flock.sessions[farmer] == nil and kid._villages_flock_total == nil and not bystander.object.removed,
	"a villager with no flock record is unaffected")
near_players()

-- 19. The only pasture in the farthest ring is reached within the time limit at the default range.
flock.tune.field = true
rover = fresh()
do
	local ground = {}
	for k in pairs(nodes) do
		local p = parse(k)
		if p.y == -1 then ground[#ground + 1] = p end
	end
	for _, p in ipairs(ground) do
		local grass = p.x >= 50 and p.x <= 64 and p.z >= -7 and p.z <= 7
		nodes[key(p)] = grass and "mcl_core:dirt_with_grass" or "mcl_core:dirt"
		-- Town greens out to 30 would use the old budget; give them standable grass with paths.
		if not grass and flat(p, center) < 36 and p.x % 8 ~= 0 then nodes[key(p)] = "mcl_core:dirt_with_grass" end
		if not grass and flat(p, center) < 36 and p.x % 8 == 0 then nodes[key(p)] = "mcl_core:grass_path" end
	end
end
local started = now
target = next_stop(rover)
assert(flock.sessions[rover].herd.field_stop and flat(target, center) >= 36, "the far meadow is found")
assert(now - started <= 30, "within the time limit: " .. (now - started))
flock.tune.field = false

print("flock: ok")
