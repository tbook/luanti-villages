-- Shopping (#359): in the Work stage, jobless adults and nitwits visit villagers at
-- their workstations. Atmosphere only: nothing changes hands.
--
-- A shopper that has wandered for 30-90 s picks a loaded worker within SEARCH_RADIUS
-- of its bed (of itself with none), walks over with an ordinary planned trip (gopath,
-- like child_follow.lua) and stops within about 3 nodes, in sight. They then face each
-- other for 10-25 s. The shopper then walks to a spot out of doors near its bed (near
-- where its trip began with no bed), so shoppers do not pile up at the shop, and
-- wanders on from there.
--
-- The worker is never changed apart from its yaw: its `order`, `state` and trades are
-- left alone, because VoxeLibre's do_work restocks the trades each time the order
-- returns to "work" (so conversation.lua's hold is no model). One customer per
-- worker: a reservation field on the worker that lapses unless the shopper renews it,
-- so an unloaded or removed shopper cannot leave it held.
--
-- Job hunting always wins. A shopper whose job search is planning or walking, or that
-- has become a fisherman, keeper or anything else, ends the visit at once; so does a
-- worker that trades, leaves its workstation, dies or is unloaded, and the stage
-- ending. A failed or overlong walk backs off (a failed gopath starts the
-- pathfinding cooldown job searches share) and avoids that worker for a while.
--
-- Session only: nothing is saved.
local core = minetest
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end
local common = dofile(core.get_modpath("living_villages") .. "/common.lua")

-- Workers are looked for this far from the shopper's bed.
local SEARCH_RADIUS = 40
local MAX_DY = 6
-- Wandering between visits, in seconds, and how soon a shopper that found no worker
-- (or whose pathfinding was cooling down) looks again.
local WAIT_MIN, WAIT_MAX = 30, 90
local SEARCH_RETRY_MIN, SEARCH_RETRY_MAX = 10, 20
-- How long they face each other.
local BROWSE_MIN, BROWSE_MAX = 10, 25
-- The shopper stops this close to the worker, in sight.
local NEAR = 3
local EYE = 1
-- A shopper pushed this far from the worker while browsing gives up.
local STRAY = 6
-- A worker must stand this close to its workstation.
local JOBSITE_REACH = 2
-- Reached the end of a trip.
local GOAL_REACH = 2
local TRIP_BASE, TRIP_PER_NODE, TRIP_MAX = 20, 1.5, 90
local AVOID_SECONDS = 120
local BACKOFF_FACTOR_MAX = 4
local REFRESH = 0.5
local TURN_DELAY = 6
-- A reservation lapses after this unless renewed (well.lua's holds).
local HOLD_SECONDS = 10

-- Professions whose workers are not at a workstation in the way shopping means, and
-- the kinds of villager that shop.
local NOT_WORKERS = {fisherman = true, shepherd = true, nitwit = true, unemployed = true, [""] = true}
local SHOPPERS = {nitwit = true, unemployed = true, [""] = true}
-- Other modules' errands and holds, which a visit never takes over. (Not
-- _villages_follow: follower.lua sets it on every planned walk, this one's too.)
local BUSY = {
	"_villages_church", "_villages_seat", "_villages_seated_at", "_villages_meal",
	"_villages_fish_session", "_villages_fish_target", "_villages_farm_target", "_villages_keeper_target",
	"_villages_keeper", "_villages_sleeping", "_villages_market_session",
	"_villages_fisherman", "_villages_tavern_target", "_villages_well", "_villages_bell",
	"_villages_bell_hangout", "_villages_talk", "_villages_herding",
}
local OTHER_ROUTES = {
	"_villages_bed_route", "_villages_job_route", "_villages_farm_route", "_villages_fish_route",
	"_villages_job_search_route", "_villages_tavern_route",
}

-- Session-only fields: the shopper's visit and the worker's customer.
local FIELDS = {"_villages_shopping", "_villages_customer"}

local function enabled()
	return not core.settings or core.settings:get_bool("living_villages_shopping", true)
end

local function now()
	return core.get_gametime()
end

local function flat(a, b)
	return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2)
end

local function near(a, b, reach)
	return flat(a, b) <= reach and math.abs(a.y - b.y) <= MAX_DY
end

local function sees(a, b)
	if not core.line_of_sight then return true end
	return core.line_of_sight({x = a.x, y = a.y + EYE, z = a.z}, {x = b.x, y = b.y + EYE, z = b.z}) ~= false
end

local function same(a, b)
	return a and b and a.x == b.x and a.y == b.y and a.z == b.z
end

local function trading(self)
	return self._trading_players and next(self._trading_players) ~= nil
end

local function alive(self)
	return self.object and self.object:get_pos() and not (self.health and self.health <= 0)
end

local function random_between(low, high)
	return low + math.random() * (high - low)
end

-- The reservation on a worker, if it has not lapsed.
local function customer_of(worker)
	local reservation = worker._villages_customer
	if reservation and reservation.until_time >= now() then return reservation end
	return nil
end

-- Whether this is a worker a shopper may visit now. `id` is the shopper's, so that a
-- reservation it holds does not count against it.
local function qualifies(worker, id)
	if not alive(worker) or worker.child or not worker._id then return false end
	if worker._villages_keeper or worker._villages_sleeping or worker._villages_fisherman
		or worker._villages_fish_target or worker._villages_fish_session or worker._villages_farm_target
		or worker._villages_herding or worker.following then
		return false
	end
	if NOT_WORKERS[worker._profession or ""] then return false end
	if common.schedule_stage(nil, worker) ~= "work" or worker.order ~= "work" then return false end
	if worker.state == "gowp" or trading(worker) then return false end
	if not common.has_claimed_jobsite(worker) then return false end
	local pos, site = worker.object:get_pos(), worker._jobsite
	if flat(pos, site) > JOBSITE_REACH or math.abs(pos.y - site.y) > JOBSITE_REACH then return false end
	local reservation = customer_of(worker)
	return not reservation or reservation.id == id
end

-- An adult with no job, in the Work stage, that nothing else has.
local function free(self)
	if self.child or not self._id or self.following or self._villages_sleeping then return false end
	if not SHOPPERS[self._profession or ""] then return false end
	if common.schedule_stage(nil, self) ~= "work" then return false end
	for _, field in ipairs(BUSY) do
		if self[field] then return false end
	end
	for _, field in ipairs(OTHER_ROUTES) do
		local route = self[field]
		if route and (route.status == "planning" or route.status == "travelling") then return false end
	end
	return true
end

-- Whether the walk under way is the trip this module began.
local function owns(self, trip)
	local walk = self._villages_goto_route
	return walk ~= nil and same(walk.goal, trip.goal)
end

-- Stop the trip this module began, if any, and the route behind it (as in
-- child_follow.lua).
local function abandon(self, st)
	local trip = st.trip
	if not trip then return end
	st.trip = nil
	if owns(self, trip) then
		common.stop_walk(self)
		self._villages_goto_route = nil
	end
end

local function release(self, st)
	local worker = st.worker
	st.worker = nil
	local reservation = worker and worker._villages_customer
	if reservation and reservation.id == self._id then worker._villages_customer = nil end
end

-- The visit is over: let the worker go, stop walking, and wander until the next one.
-- A failed one backs off longer and avoids that worker for a while.
local function finish(self, st, why, failed)
	local worker = st.worker
	abandon(self, st)
	release(self, st)
	if failed then
		st.failures = st.failures + 1
		if worker and worker._id then st.avoid[worker._id] = st.t + AVOID_SECONDS end
	else
		st.failures = 0
	end
	st.phase, st.trip = nil, nil
	local factor = math.min(BACKOFF_FACTOR_MAX, 2 ^ st.failures)
	st.next_at = st.t + random_between(WAIT_MIN, WAIT_MAX) * factor
	core.log("action", string.format("[living_villages] villager %s ended a shop visit (%s)", tostring(self._id), why))
end

-- Drop everything, as when the villager is taken over or removed.
local function stop(self, why)
	local st = self._villages_shopping
	if not st then return end
	finish(self, st, why)
	self._villages_shopping = nil
end

local function start_trip(self, st, goal, kind, pos)
	-- VoxeLibre's gopath answers nothing while it waits out an earlier failure.
	if self.ready_to_path and not self:ready_to_path(true) then return nil end
	if not self:gopath(goal, function() end, true) then return false end
	st.trip = {goal = goal, kind = kind, started = st.t, gave_up = nil,
		limit = math.min(TRIP_MAX, TRIP_BASE + TRIP_PER_NODE * flat(pos, goal))}
	return true
end

local function reserve(worker, self, browsing)
	worker._villages_customer = {id = self._id, entity = self, until_time = now() + HOLD_SECONDS, browsing = browsing}
end

-- A loaded worker within reach, not the last one visited when there is another.
local function pick(self, st, pos)
	local origin = self._bed or pos
	local found, other = {}, false
	for _, object in ipairs(core.get_objects_inside_radius(origin, SEARCH_RADIUS)) do
		local worker = object:get_luaentity()
		if worker and worker ~= self and worker.name == self.name and qualifies(worker, self._id)
			and (st.avoid[worker._id] or 0) <= st.t and near(pos, object:get_pos(), 2 * SEARCH_RADIUS) then
			found[#found + 1] = worker
			if worker._id ~= st.last then other = true end
		end
	end
	if other then
		for i = #found, 1, -1 do
			if found[i]._id == st.last then table.remove(found, i) end
		end
	end
	return found[math.random(math.max(1, #found))]
end

local function begin_browse(self, st)
	abandon(self, st)
	st.phase = "browse"
	st.browse_until = st.t + random_between(BROWSE_MIN, BROWSE_MAX)
	self._villages_wander = nil
	self._villages_wander_anchor = nil
	reserve(st.worker, self, true)
end

-- After browsing the worker is free again and the shopper walks to a spot out of doors
-- near its bed (near where its trip began with no bed), so shoppers do not pile up at
-- the shop. One try: if the walk fails it carries on as usual and its next trip takes
-- it out.
local function begin_leave(self, st, pos)
	release(self, st)
	st.phase = "leave"
	local spot = common.outside_spot(self._bed or st.origin)
	if not spot then return finish(self, st, "no spot outdoors") end
	if not start_trip(self, st, spot, "home", pos) then finish(self, st, "no walk home") end
end

local function look_for_worker(self, st, pos)
	local worker = pick(self, st, pos)
	if not worker then
		st.next_at = st.t + random_between(SEARCH_RETRY_MIN, SEARCH_RETRY_MAX)
		return
	end
	local wpos = worker.object:get_pos()
	local goal = {x = math.floor(wpos.x + 0.5), y = common.feet_node(wpos), z = math.floor(wpos.z + 0.5)}
	local started = start_trip(self, st, goal, "worker", pos)
	if started == nil then
		-- Pathfinding is cooling down after someone's failure: not ours to break.
		st.next_at = st.t + random_between(SEARCH_RETRY_MIN, SEARCH_RETRY_MAX)
		return
	end
	st.worker, st.last, st.phase, st.started = worker, worker._id, "walk", st.t
	st.origin = {x = pos.x, y = pos.y, z = pos.z}
	st.shop = {x = wpos.x, y = wpos.y, z = wpos.z}
	reserve(worker, self, false)
	if not started then return finish(self, st, "no route", true) end
end

-- One refresh of a visit: the walk, the browsing, the walk out.
local function refresh(self, st, pos)
	local phase = st.phase
	if not phase then
		if st.t >= st.next_at then look_for_worker(self, st, pos) end
		return
	end
	if phase == "leave" then
		local trip = st.trip
		if not trip then return finish(self, st, "no walk home") end
		if self.state == "gowp" then
			if st.t - trip.started > trip.limit then finish(self, st, "walk home took too long") end
			return
		end
		st.trip = nil
		return finish(self, st, "went home")
	end
	local worker = st.worker
	if not worker or not qualifies(worker, self._id) then return finish(self, st, "worker unavailable") end
	local wpos = worker.object:get_pos()
	if phase == "browse" then
		if not near(pos, wpos, STRAY) then return finish(self, st, "pushed away") end
		reserve(worker, self, true)
		if st.t >= st.browse_until then begin_leave(self, st, pos) end
		return
	end
	-- Walking over.
	reserve(worker, self, false)
	local trip = st.trip
	if near(pos, wpos, NEAR) and sees(pos, wpos) then return begin_browse(self, st) end
	if not trip then return finish(self, st, "walk taken over", true) end
	if self.state ~= "gowp" then
		local arrived = not trip.gave_up and near(pos, trip.goal, GOAL_REACH)
		if arrived then return begin_browse(self, st) end
		return finish(self, st, trip.gave_up and "walk gave up" or "ended short", true)
	end
	if st.t - trip.started > trip.limit then return finish(self, st, "walk took too long", true) end
end

-- Turn toward a point, standing.
local function face(self, pos, target)
	local x, z = target.x - pos.x, target.z - pos.z
	if x ~= 0 or z ~= 0 then self:set_yaw(atan2(-x, z), TURN_DELAY) end
end

local function install(def)
	local original_activate = def.on_activate
	local original_custom = def.do_custom
	local original_staticdata = def.get_staticdata
	local original_die = def.on_die

	def.on_activate = function(self, staticdata, dtime)
		local result = original_activate(self, staticdata, dtime)
		for _, field in ipairs(FIELDS) do self[field] = nil end
		return result
	end

	def.get_staticdata = function(self)
		local kept = {}
		for _, field in ipairs(FIELDS) do kept[field], self[field] = self[field], nil end
		local saved = original_staticdata(self)
		for _, field in ipairs(FIELDS) do self[field] = kept[field] end
		return saved
	end

	def.on_die = function(self, pos, cmi_cause)
		stop(self, "died")
		return original_die(self, pos, cmi_cause)
	end

	def.do_custom = function(self, dtime)
		-- Before the other wrappers, so that a route they start is not mistaken for
		-- the visit's and stopped.
		local st = self._villages_shopping
		if st and (not enabled() or not free(self)) then
			stop(self, "taken over or stage over")
			st = nil
		end
		-- navigation.lua's wrapper, inside this one, consumes the follower's give-up
		-- flag (and replans), so note it first.
		if st and st.trip and self._villages_follow_failed then st.trip.gave_up = true end
		local result = original_custom(self, dtime)
		if result == false then return result end
		-- The worker's side: turn to face a browsing customer, and let vanilla's
		-- states alone (order, state and trades stay as they are).
		local reservation = customer_of(self)
		if reservation and reservation.browsing and not trading(self) and self.state == "stand"
			and reservation.entity and reservation.entity.object then
			local pos, cpos = self.object:get_pos(), reservation.entity.object:get_pos()
			if pos and cpos and near(pos, cpos, STRAY) then
				face(self, pos, cpos)
				return false
			end
		end
		if not enabled() or not free(self) or trading(self) then
			if st then stop(self, "taken over") end
			return result
		end
		st = self._villages_shopping
		if self.state ~= "stand" and self.state ~= "walk" and not (st and st.trip and self.state == "gowp") then
			if st then stop(self, "taken over") end
			return result
		end
		-- A walk that is not this module's trip (vanilla's) is left alone.
		if st and st.trip and self.state == "gowp" and not owns(self, st.trip) then st.trip = nil end
		local pos = self.object:get_pos()
		if not pos then return result end
		if not st then
			st = {t = 0, next = 0, next_at = random_between(WAIT_MIN, WAIT_MAX), failures = 0, avoid = {}}
			self._villages_shopping = st
		end
		st.t = st.t + dtime
		if st.t >= st.next then
			st.next = st.t + REFRESH
			refresh(self, st, pos)
			st = self._villages_shopping
		end
		-- Vanilla's player scan turns jumping off near a player (see bell.lua).
		if st.trip and self.state == "gowp" then self.jump = true end
		if st.phase == "browse" and st.worker and st.worker.object then
			local wpos = st.worker.object:get_pos()
			if wpos then
				self.state = "stand"
				self._villages_wander = nil
				self:set_velocity(0)
				face(self, pos, wpos)
				return false
			end
		end
		return result
	end
end

return {
	install = install,
	-- Exposed for tests.
	SEARCH_RADIUS = SEARCH_RADIUS, WAIT_MIN = WAIT_MIN, WAIT_MAX = WAIT_MAX,
	BROWSE_MIN = BROWSE_MIN, BROWSE_MAX = BROWSE_MAX, NEAR = NEAR, HOLD_SECONDS = HOLD_SECONDS,
	REFRESH = REFRESH,
}
