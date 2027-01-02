-- Run with: lua tests/shopping.lua   (from the repository root)
-- Shopping (#359): who shops and who is visited, one customer per worker, the walk,
-- facing, job search and other interruptions, the worker's order, state and trades
-- left alone, leaving the building, back-off, and nothing saved.
local WORK, PUTTER = 9000 / 24000, 6000 / 24000
local time = WORK
local gametime = 1000
local nodes = {}
local setting = true
local function key(pos) return pos.x .. "," .. pos.y .. "," .. pos.z end

vector = {
	distance = function(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end,
	round = function(a) return {x = math.floor(a.x + 0.5), y = math.floor(a.y + 0.5), z = math.floor(a.z + 0.5)} end,
	zero = function() return {x = 0, y = 0, z = 0} end,
}

local objects, metas = {}, {}
minetest = {
	get_modpath = function() return "." end,
	get_timeofday = function() return time end,
	get_gametime = function() return gametime end,
	get_day_count = function() return 5 end,
	get_item_group = function() return 0 end,
	get_meta = function(pos)
		return {get_string = function(_, k) return metas[key(pos)] and metas[key(pos)][k] or "" end}
	end,
	registered_nodes = {air = {walkable = false}, ["mcl_core:stone"] = {walkable = true}},
	settings = {get = function() return nil end, get_bool = function(_, name, default)
		assert(name == "living_villages_shopping", "the setting is read by its name")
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
mcl_weather = {get_weather = function() return "clear" end}

local function reset()
	nodes, objects, metas = {}, {}, {}
	for x = -80, 80 do
		for z = -80, 80 do nodes[key({x = x, y = -1, z = z})] = "mcl_core:stone" end
	end
end

local shopping = dofile("shopping.lua")
local gopaths, answer, ready = {}, true, true
local customs = 0
local def = {
	on_activate = function() end,
	do_custom = function() customs = customs + 1 end,
	on_die = function() end,
	get_staticdata = function(self)
		local saved = {}
		for k, v in pairs(self) do if type(v) ~= "table" or k:match("^_villages") then saved[k] = v end end
		return saved
	end,
}
shopping.install(def)

local ids = 0
local function villager(x, z, extra)
	ids = ids + 1
	local self = {name = "mobs_mc:villager", _id = "v" .. ids, state = "stand", pos = {x = x, y = -0.49, z = z}}
	self.object = {get_pos = function() return self.pos end, set_velocity = function() end}
	self.ready_to_path = function() return ready end
	self.set_velocity = function() end
	self.yaws = {}
	self.set_yaw = function(s, yaw) table.insert(s.yaws, yaw) end
	self.gopath = function(s, target)
		table.insert(gopaths, {self = s, target = target})
		if answer then
			s.state = "gowp"
			s._villages_follow = {route_field = "_villages_goto_route"}
			s._villages_goto_route = {status = "travelling", goal = {x = math.floor(target.x + 0.5),
				y = math.floor(target.y + 0.5), z = math.floor(target.z + 0.5)}}
		end
		return answer
	end
	for k, v in pairs(extra or {}) do self[k] = v end
	objects[#objects + 1] = {get_pos = function() return self.pos end, get_luaentity = function() return self end}
	return self
end

-- A worker standing at a claimed workstation beside it.
local function worker(x, z, extra)
	local self = villager(x, z, {_profession = "butcher", order = "work", _jobsite = {x = x + 1, y = 0, z = z}})
	self._trades = {"original"}
	nodes[key(self._jobsite)] = "mcl_smoker:smoker"
	metas[key(self._jobsite)] = {villager = self._id}
	for k, v in pairs(extra or {}) do self[k] = v end
	return self
end

local function shopper(x, z, extra)
	return villager(x, z, {_profession = "unemployed", _bed = {x = x, y = 0, z = z}, order = "", _extra = extra})
end

local function tick(self, seconds)
	for _ = 1, math.floor((seconds or 0.1) / 0.1 + 0.5) do def.do_custom(self, 0.1) end
end

-- Run the shopper until its wait is over (it looks for a worker).
local function until_visit(self, limit)
	for _ = 1, (limit or 1200) do
		def.do_custom(self, 0.1)
		if self._villages_shopping and self._villages_shopping.phase then return true end
	end
	return false
end

local function setup()
	reset()
	gopaths, answer, ready = {}, true, true
	time, setting, gametime = WORK, true, 1000
end

local function no_random_wait(fn)
	local real = math.random
	math.random = function(m, n) if n then return real(m, n) elseif m then return 1 end return 0 end
	fn()
	math.random = real
end

local function arrive(s)
	local goal = gopaths[#gopaths].target
	s.pos = {x = goal.x, y = -0.49, z = goal.z}
	s.state, s._villages_goto_route, s._villages_follow = "stand", nil, nil
	tick(s, 1)
end

-- A shopper picks a worker at its workstation and walks over with a planned trip.
setup()
do
	local w = worker(10, 0)
	local s = shopper(0, 0)
	tick(s, 20)
	assert(#gopaths == 0, "no visit before the 30 s wait is over")
	assert(until_visit(s), "after the wait it sets off")
	assert(#gopaths == 1 and gopaths[1].target.x == 10 and gopaths[1].target.z == 0, "it walks to the worker")
	assert(s._villages_shopping.phase == "walk" and s._villages_shopping.worker == w)
	assert(w._villages_customer and w._villages_customer.id == s._id, "the worker has the customer reserved")
	-- Not in reach yet: the same trip, no new one.
	tick(s, 3)
	assert(#gopaths == 1, "no second trip while walking")
	assert(s.state == "gowp" and s._villages_goto_route and s._villages_follow, "the walk survives its own follow flag")
	-- Within 3 nodes and in sight: browsing, the trip stopped.
	s.pos = {x = 7.5, y = -0.49, z = 0}
	tick(s, 1)
	assert(s._villages_shopping.phase == "browse", "it stops and browses")
	assert(s.state == "stand" and w._villages_customer.browsing, "standing, worker told")
	-- Both face each other; the worker's order, state and trades are unchanged.
	local before = #w.yaws
	local result = def.do_custom(w, 0.1)
	assert(result == false and #w.yaws == before + 1, "the worker turns and its own states are skipped")
	assert(math.abs(w.yaws[#w.yaws] - math.pi / 2) < 1e-6, "the worker faces the shopper")
	assert(w.order == "work" and w.state == "stand" and w._trades[1] == "original" and #w._trades == 1,
		"order, state and trades are untouched")
	assert(#s.yaws > 0, "the shopper faces the worker")
	-- Browsing lasts 10-25 s, then the shopper is out of the visit (outdoors here).
	tick(s, 26)
	assert(s._villages_shopping.phase == "leave", "browsing over: the shopper goes home")
	s.pos = {x = 0, y = -0.49, z = 0}
	tick(s, 1)
	arrive(s)
	assert(s._villages_shopping.phase == nil and w._villages_customer == nil, "the visit ends and the worker is free")
	assert(w.order == "work" and #w._trades == 1)
end

-- Eligibility of shoppers: adults, unemployed or nitwit, nothing else occupying them.
setup()
do
	worker(10, 0)
	local cases = {
		child = shopper(0, 0, nil), employed = shopper(0, 1), busy = shopper(0, 2), searching = shopper(0, 3),
		sleeping = shopper(0, 4), keeper = shopper(0, 5), nitwit = shopper(0, 6),
	}
	cases.child.child = true
	cases.employed._profession = "farmer"
	cases.busy._villages_church = {}
	cases.searching._villages_job_search_route = {status = "planning"}
	cases.sleeping._villages_sleeping = true
	cases.keeper._villages_keeper = true
	cases.nitwit._profession = "nitwit"
	for name, s in pairs(cases) do
		for _ = 1, 1000 do def.do_custom(s, 0.1) end
		local visited = false
		for _, trip in ipairs(gopaths) do if trip.self == s then visited = true end end
		assert((name == "nitwit") == visited, name .. " visited: " .. tostring(visited))
	end
	-- Not in the work stage: none.
	time = PUTTER
	local s = shopper(0, 10)
	for _ = 1, 1200 do def.do_custom(s, 0.1) end
	assert(s._villages_shopping == nil, "no shopping outside the work stage")
end

-- Worker eligibility.
setup()
do
	local cases = {
		ok = worker(10, 0), child = worker(10, 2), keeper = worker(10, 4), fisher = worker(10, 6),
		shepherd = worker(10, 8), nitwit = worker(10, 10), unemployed = worker(10, 12), far = worker(10, 14),
		trading = worker(10, 16), walking = worker(10, 18), off = worker(10, 20), busy = worker(10, 22),
		farming = worker(10, 24), unclaimed = worker(10, 26), other_order = worker(10, 28), asleep = worker(10, 30),
	}
	cases.child.child = true
	cases.keeper._villages_keeper = true
	cases.fisher._profession = "fisherman"
	cases.shepherd._profession = "shepherd"
	cases.nitwit._profession = "nitwit"
	cases.unemployed._profession = "unemployed"
	cases.far.pos.x = 15
	cases.trading._trading_players = {p = true}
	cases.walking.state = "gowp"
	cases.off._jobsite = {x = 0, y = 0, z = 99}
	cases.busy._villages_customer = {id = "other", until_time = gametime + 5}
	cases.farming._villages_farm_target = {x = 1, y = 0, z = 1}
	metas[key(cases.unclaimed._jobsite)].villager = "someone else"
	cases.other_order.order = "stand"
	cases.asleep._villages_sleeping = true
	local s = shopper(0, 15)
	no_random_wait(function()
		assert(until_visit(s), "a visit starts")
	end)
	assert(s._villages_shopping.worker == cases.ok, "only the qualifying worker is picked")
end

-- One customer per worker.
setup()
do
	local w = worker(10, 0)
	local a, b = shopper(0, 0), shopper(0, 2)
	assert(until_visit(a))
	assert(w._villages_customer.id == a._id)
	for _ = 1, 1200 do def.do_custom(b, 0.1) end
	assert(#gopaths == 1, "a second shopper finds the worker taken")
	-- The reservation lapses unless renewed: the first shopper unloads.
	gametime = gametime + shopping.HOLD_SECONDS + 1
	a.object = {get_pos = function() return nil end}
	assert(until_visit(b))
	assert(b._villages_shopping.worker == w and w._villages_customer.id == b._id, "the lapsed hold is free again")
end

-- Picks a worker within 40 nodes of the bed; avoids the last one when there is another.
setup()
do
	worker(30, 0)
	local far = worker(60, 0)
	local s = shopper(0, 0)
	for _ = 1, 1200 do def.do_custom(s, 0.1) end
	assert(#gopaths > 0 and gopaths[1].target.x == 30, "only a worker within 40 nodes of the bed")
	assert(far._villages_customer == nil)
end
setup()
do
	local first, second = worker(10, 0), worker(10, 10)
	local s = shopper(0, 0)
	assert(until_visit(s))
	local one = s._villages_shopping.worker
	-- Done: it goes on to the other one.
	s.pos = {x = 8, y = -0.49, z = one.pos.z}
	tick(s, 40)
	assert(s._villages_shopping.phase == "leave")
	s.pos = {x = 0, y = -0.49, z = 0}
	tick(s, 1)
	arrive(s)
	assert(s._villages_shopping.phase == nil)
	assert(until_visit(s))
	assert(s._villages_shopping.worker ~= one, "it avoids the last worker when there is another")
	assert(first and second)
end

-- Ends at once: job search, stage end, worker trading, leaving, dying.
local function browsing()
	setup()
	local w = worker(10, 0)
	local s = shopper(0, 0)
	assert(until_visit(s))
	s.pos = {x = 8, y = -0.49, z = 0}
	tick(s, 1)
	assert(s._villages_shopping.phase == "browse")
	return w, s
end
do
	local w, s = browsing()
	s._villages_job_search_route = {status = "planning"}
	tick(s, 0.1)
	assert(s._villages_shopping == nil and w._villages_customer == nil, "a job search ends the visit")
	w, s = browsing()
	time = PUTTER
	tick(s, 0.1)
	assert(s._villages_shopping == nil and w._villages_customer == nil, "the stage ending ends the visit")
	w, s = browsing()
	w._trading_players = {p = true}
	tick(s, 1)
	assert(s._villages_shopping.phase == nil and w._villages_customer == nil, "a trade ends the visit")
	local before = #w.yaws
	def.do_custom(w, 0.1)
	assert(#w.yaws == before, "the worker does not turn while trading")
	w, s = browsing()
	w.pos = {x = 20, y = -0.49, z = 0}
	tick(s, 1)
	assert(s._villages_shopping.phase == nil, "the worker leaving ends the visit")
	w, s = browsing()
	w.health = 0
	tick(s, 1)
	assert(s._villages_shopping.phase == nil, "the worker dying ends the visit")
	w, s = browsing()
	s._profession = "fisherman"
	s._villages_fisherman = true
	tick(s, 0.1)
	assert(s._villages_shopping == nil, "becoming a fisherman ends the visit")
	w, s = browsing()
	setting = false
	tick(s, 0.1)
	assert(s._villages_shopping == nil and w._villages_customer == nil, "the setting off ends it")
	w, s = browsing()
	def.on_die(s)
	assert(s._villages_shopping == nil and w._villages_customer == nil, "dying releases the worker")
end

-- A job search still retrying does not stop a visit from starting.
setup()
do
	worker(10, 0)
	local s = shopper(0, 0, nil)
	s._villages_job_search_route = {status = "retry", retry_at = gametime + 30}
	assert(until_visit(s), "a retrying job search allows a visit")
end

-- Leaving the building: after browsing the worker is free and the shopper walks to a
-- spot outdoors near its bed; a failed walk is left to the normal cycle.
local function roofed_shop()
	for x = 5, 13 do for z = -3, 3 do nodes[key({x = x, y = 3, z = z})] = "mcl_core:stone" end end
end
local function browse(s)
	assert(until_visit(s))
	s.pos = {x = 7, y = -0.49, z = 0}
	tick(s, 1)
	assert(s._villages_shopping.phase == "browse")
	local trips = #gopaths
	tick(s, 26)
	return trips
end
setup()
do
	local w = worker(10, 0)
	roofed_shop()
	local s = shopper(-25, 0)
	local trips = browse(s)
	assert(s._villages_shopping.phase == "leave" and #gopaths == trips + 1, "it walks home after browsing")
	tick(s, 3)
	assert(s._villages_shopping.phase == "leave" and s.state == "gowp" and s._villages_goto_route,
		"the walk home survives several ticks")
	local goal = gopaths[#gopaths].target
	assert(math.abs(goal.x + 25) <= 14 and math.abs(goal.z) <= 14, "to a spot near its bed")
	assert(w._villages_customer == nil, "the worker is free as browsing ends")
	local before = #w.yaws
	def.do_custom(w, 0.1)
	assert(#w.yaws == before, "and no longer faces the shopper")
	arrive(s)
	assert(s._villages_shopping.phase == nil, "then the visit is over")
	-- Job search wins over the walk home, and so does the stage ending.
	w, s = browsing()
	tick(s, 26)
	assert(s._villages_shopping.phase == "leave")
	s._villages_job_search_route = {status = "planning"}
	tick(s, 0.1)
	assert(s._villages_shopping == nil, "a job search ends the walk home")
end
-- No bed: near where the trip began.
setup()
do
	worker(10, 0)
	local s = shopper(-5, 20)
	s._bed = nil
	browse(s)
	local goal = gopaths[#gopaths].target
	assert(s._villages_shopping.phase == "leave" and math.abs(goal.x + 5) <= 14 and math.abs(goal.z - 20) <= 14,
		"with no bed it goes back to where it began")
end
-- The walk home is refused: the visit ends, nothing is left reserved, and it carries on.
setup()
do
	local w = worker(10, 0)
	local s = shopper(-25, 0)
	assert(until_visit(s))
	s.pos = {x = 7, y = -0.49, z = 0}
	tick(s, 1)
	answer = false
	tick(s, 26)
	assert(s._villages_shopping.phase == nil and w._villages_customer == nil, "a refused walk home is let go")
end

-- A failed walk backs off and tries another worker next time.
setup()
do
	local a, b = worker(10, 0), worker(10, 10)
	local s = shopper(0, 0)
	answer = false
	assert(until_visit(s) == false, "a refused gopath ends the visit at once")
	local st = s._villages_shopping
	assert(st.phase == nil and st.failures == 1 and a._villages_customer == nil and b._villages_customer == nil,
		"no reservation is left")
	assert(st.next_at - st.t >= shopping.WAIT_MIN * 2, "the wait before trying again is longer")
	local failed = gopaths[1].target
	answer = true
	for _ = 1, 3000 do
		def.do_custom(s, 0.1)
		if s._villages_shopping.phase then break end
	end
	assert(#gopaths == 2 and (gopaths[2].target.z ~= failed.z), "another worker next time")
	-- A walk that runs too long is given up.
	tick(s, 100)
	assert(s._villages_shopping.phase == nil and s._villages_shopping.failures == 2, "an overlong walk is a failure")
	-- Pathfinding cooling down from someone's failure: wait, no gopath, no failure.
	ready = false
	local count = #gopaths
	for _ = 1, 3000 do def.do_custom(s, 0.1) end
	assert(#gopaths == count and s._villages_shopping.failures == 2, "it waits out the pathfinding cooldown")
end

-- The follower gave the walk up: a failure, and the walk is not browsing.
setup()
do
	local w = worker(10, 0)
	local s = shopper(0, 0)
	assert(until_visit(s))
	s.state, s._villages_follow_failed = "stand", true
	s._villages_goto_route = nil
	tick(s, 1)
	assert(s._villages_shopping.phase == nil and s._villages_shopping.failures == 1 and w._villages_customer == nil)
end

-- Nothing is saved, and activation starts clean.
setup()
do
	local w = worker(10, 0)
	local s = shopper(0, 0)
	assert(until_visit(s))
	local saved = def.get_staticdata(s)
	assert(saved._villages_shopping == nil, "the visit is not saved")
	assert(s._villages_shopping ~= nil, "and not lost from the live villager")
	local saved_worker = def.get_staticdata(w)
	assert(saved_worker._villages_customer == nil and w._villages_customer ~= nil)
	def.on_activate(s, "", 0)
	def.on_activate(w, "", 0)
	assert(s._villages_shopping == nil and w._villages_customer == nil, "a reloaded villager has no visit or customer")
end

-- The wait is random per shopper, so they do not move in step.
setup()
do
	worker(10, 0)
	local waits = {}
	for i = 1, 6 do
		local s = shopper(0, i * 2)
		tick(s, 0.1)
		local wait = s._villages_shopping.next_at
		assert(wait >= shopping.WAIT_MIN and wait <= shopping.WAIT_MAX)
		waits[wait] = true
	end
	local n = 0
	for _ in pairs(waits) do n = n + 1 end
	assert(n > 1, "waits differ")
end

print("shopping tests passed")
