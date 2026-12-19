-- Children follow an adult (#92). From waking until bedtime a child picks a loaded
-- adult villager within FOLLOW_RANGE and tags along: when more than FAR away it walks
-- over with an ordinary planned trip (gopath, so it can use doors and stairs), at run
-- speed; once close it drifts about the adult in anchored wander.lua legs, some of
-- them run. The anchor moves with the adult. A child only tags along: it takes no
-- seat, meal, job, stall or place, and holds none of the reservations adults use, so
-- the bell, the church and the tavern need no special case.
--
-- Every minute or two it picks again, preferring another adult, and at once when
-- its adult is gone, asleep, bound for bed or out of range. With no adult it drifts
-- about its bed; one indoors first walks to a standing spot outside, so a closed
-- door does not shut it in. A failed trip backs off, and the second one in a row
-- gives that adult up. Bedtime (the Home and Sleep stages) ends it all and leaves
-- the child to navigation.lua's walk to bed.
--
-- Session only: nothing here is saved, and a child that grows up stops.
local core = minetest
local common = dofile(core.get_modpath("living_villages") .. "/common.lua")

-- Adults are looked for this far from the child, and kept this far (a little
-- more, so one near the edge does not flip back and forth).
local FOLLOW_RANGE = 16
local KEEP_RANGE = 22
-- Never follow an adult this far from the child's bed: vanilla sends a villager
-- home beyond 50 (far_trips.lua leaves children out of that); the margin takes in
-- the anchor radius and the child's lag behind the adult.
local BED_LIMIT = 35
-- Farther than this from its adult, a child walks over; a trip ends at STOP.
local FAR = 6
local STOP = 4.5
local ANCHOR_RADIUS = 5
-- Within this the adult counts as close with no check; between this and FAR it
-- must also be in sight, or a wall between them would leave the child wandering
-- on its own side of it.
local SIGHT_FREE = 3
local EYE = 1
local MAX_DY = 3
-- Share of wander legs about the adult that run.
local RUN_CHANCE = 0.5
-- The adult has gone this far from where the trip is bound: plan it again. Short of
-- that the trip runs to its end, since each plan stops the child while it searches.
local REPLAN_DISTANCE = 12
local REPLAN_SECONDS = 4
-- A trip to a moving adult is bound this many seconds ahead of it (at most LEAD_MAX
-- nodes), so that the child arrives where the adult will be.
local LEAD_SECONDS = 3
local LEAD_MAX = 6
local VELOCITY_WINDOW = 1
-- Reached the end of a trip (its goal may be the cell beside an unstandable one).
local GOAL_REACH = 3
-- Between one trip and the next.
local TRIP_GAP = 1
local REFRESH = 0.5
local SWITCH_MIN, SWITCH_MAX = 60, 120
-- How often a child with no adult looks for one.
local SCAN_SECONDS = 5
-- A switch roll that found no other adult tries again soon.
local SWITCH_RETRY = 10
local AVOID_SECONDS = 120
local BACKOFF_BASE, BACKOFF_MAX = 5, 60
local TRIP_BASE, TRIP_PER_NODE, TRIP_MAX = 20, 1.5, 90
-- With no adult: about the bed, and at most this far to a spot outside.
local HOME_RADIUS = 10
local OUTSIDE_RINGS = {4, 7, 10, 13}
local ROOF_HEIGHT = 8

-- Session-only fields (the wander anchor is this module's for a child).
local FIELDS = {"_villages_child_follow", "_villages_wander_anchor", "_villages_hurry"}

local function enabled()
	return not core.settings or core.settings:get_bool("living_villages_child_follow", true)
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

-- Near enough to wander about the adult: close by, or in sight.
local function close(pos, apos)
	if not near(pos, apos, FAR) then return false end
	return flat(pos, apos) <= SIGHT_FREE or sees(pos, apos)
end

local function bedtime(self)
	local stage = common.schedule_stage(nil, self)
	return stage == "home" or stage == "sleep"
end

-- Nothing solid or built over the villager's head: out of doors.
local function outdoors(pos)
	local feet = common.feet_node(pos)
	for dy = 2, ROOF_HEIGHT do
		local node = core.get_node_or_nil({x = math.floor(pos.x + 0.5), y = feet + dy, z = math.floor(pos.z + 0.5)})
		if node and node.name ~= "air" then return false end
	end
	return true
end

-- A spot outside, to walk to from a room: the first of a few rings round the child.
local function outside_spot(pos)
	local feet = common.feet_node(pos)
	local start = math.random() * 2 * math.pi
	for _, ring in ipairs(OUTSIDE_RINGS) do
		for i = 0, 7 do
			local angle = start + i * math.pi / 4
			local x = math.floor(pos.x + math.cos(angle) * ring + 0.5)
			local z = math.floor(pos.z + math.sin(angle) * ring + 0.5)
			for dy = 1, -3, -1 do
				local cell = {x = x, y = feet + dy, z = z}
				if common.is_standing_space(cell) then
					if outdoors(cell) then return cell end
					break
				end
			end
		end
	end
end

local function same(a, b)
	return a and b and a.x == b.x and a.y == b.y and a.z == b.z
end

-- Stop the trip this module began, if any, and the route behind it: one still being
-- planned would start a walk later (as in bell_hangout.lua).
local function abandon(self, st)
	local trip = st.trip
	if not trip then return end
	st.trip = nil
	self._villages_hurry = nil
	common.stop_walk(self)
	local walk = self._villages_goto_route
	if walk and same(walk.goal, trip.goal) then self._villages_goto_route = nil end
end

-- Whether the walk under way is the trip this module began (a goto route to its
-- goal), and not one something else started, vanilla's walk home say.
local function owns(self, trip)
	local walk = self._villages_goto_route
	return walk ~= nil and same(walk.goal, trip.goal)
end

local function stop(self, why)
	local st = self._villages_child_follow
	if not st then return end
	abandon(self, st)
	self._villages_child_follow = nil
	self._villages_hurry = nil
	self._villages_wander_anchor = nil
	core.log("action", string.format("[living_villages] child %s stopped following (%s)",
		tostring(self._id), why or "ended"))
end

-- Whether this is an adult villager the child could follow now.
local function followable(st, adult, child_pos, bed)
	local object = adult.object
	local pos = object and object:get_pos()
	if not pos or adult.child or not adult._id or adult._villages_sleeping then return nil end
	if adult.health and adult.health <= 0 then return nil end
	if (st.avoid[adult._id] or 0) > st.t then return nil end
	if bed and flat(pos, bed) > BED_LIMIT then return nil end
	local stage = common.schedule_stage(nil, adult)
	if stage == "home" or stage == "sleep" then return nil end
	return pos
end

-- A loaded adult villager within range, another than `current` when there is one.
local function pick(self, st, pos, current)
	local found, other = {}, nil
	for _, object in ipairs(core.get_objects_inside_radius(pos, FOLLOW_RANGE)) do
		local adult = object:get_luaentity()
		if adult and adult ~= self and adult.name == self.name and followable(st, adult, pos, self._bed) then
			local apos = object:get_pos()
			if near(pos, apos, FOLLOW_RANGE) then
				found[#found + 1] = adult
				if adult._id ~= current then other = true end
			end
		end
	end
	if #found == 0 then return nil end
	if other then
		for i = #found, 1, -1 do
			if found[i]._id == current then table.remove(found, i) end
		end
	end
	return found[math.random(#found)]
end

-- A failed trip: back off, and give the adult up the second time running.
local function backoff(st, kind)
	st.failures = st.failures + 1
	st.backoff_until = st.t + math.min(BACKOFF_MAX, BACKOFF_BASE * 2 ^ (st.failures - 1))
	if kind == "adult" and st.adult and st.failures >= 2 then
		st.avoid[st.adult._id] = st.t + AVOID_SECONDS
		st.adult, st.failures, st.backoff_until, st.pick_at = nil, 0, 0, 0
	end
end

local function fail(self, st, why)
	local kind = st.trip and st.trip.kind
	abandon(self, st)
	core.log("action", string.format("[living_villages] child %s trip failed (%s)", tostring(self._id), why))
	backoff(st, kind)
end

local function start_trip(self, st, goal, kind, pos)
	if st.t < st.backoff_until then return false end
	-- VoxeLibre's gopath answers nothing while it waits out an earlier failure.
	if self.ready_to_path and not self:ready_to_path(true) then return false end
	if not self:gopath(goal, function() end, true) then
		backoff(st, kind)
		return false
	end
	st.trip = {goal = goal, kind = kind, started = st.t, replan_at = st.t + REPLAN_SECONDS,
		limit = math.min(TRIP_MAX, TRIP_BASE + TRIP_PER_NODE * flat(pos, goal))}
	self._villages_hurry = true
	return true
end

local function anchor_about(self, center, radius, run)
	self._villages_wander_anchor = {
		pos = {x = center.x, y = center.y, z = center.z}, radius = radius, run_chance = run,
	}
end

-- No adult: indoors, out through the door first; outdoors, about the spot it
-- stands on (not a bed it left behind a door).
local function fallback(self, st, pos)
	if not outdoors(pos) then
		self._villages_wander_anchor = nil
		st.home = nil
		if not st.trip and st.t >= st.backoff_until then
			local spot = outside_spot(pos)
			start_trip(self, st, spot or vector.round(pos), "outside", pos)
		end
		return
	end
	if st.home and flat(pos, st.home) > 2 * HOME_RADIUS then st.home = nil end
	if not st.home then
		local bed = self._bed
		st.home = (bed and outdoors(bed) and flat(pos, bed) <= HOME_RADIUS) and bed or vector.round(pos)
	end
	anchor_about(self, st.home, HOME_RADIUS, RUN_CHANCE)
end

local function walking(st)
	local v = st.velocity
	return v ~= nil and v.x * v.x + v.z * v.z > 0.09
end

-- A trip under way: finished, timed out, no longer wanted or to be planned again.
-- Returns true while it holds the child.
local function upkeep(self, st, pos, apos)
	local trip = st.trip
	if self.state ~= "gowp" then
		-- Over. Reaching its goal, or being close to the adult now, is a success
		-- even if the adult has walked on; only a walk that gave up short fails.
		local arrived
		if trip.kind == "adult" then
			arrived = near(pos, trip.goal, GOAL_REACH) or (apos and close(pos, apos))
		else
			arrived = outdoors(pos)
		end
		if arrived then
			st.trip = nil
			self._villages_hurry = nil
			st.failures = 0
			st.next_trip_at = st.t + TRIP_GAP
		else
			fail(self, st, "ended short")
		end
		return false
	end
	-- Close to a standing adult: no need to go on. A walking one is bound ahead of,
	-- so the trip runs to its end rather than stopping the child again soon.
	if trip.kind == "adult" and apos and not walking(st) and near(pos, apos, STOP) and sees(pos, apos) then
		abandon(self, st)
		st.failures = 0
		return false
	end
	if st.t - trip.started > trip.limit then
		fail(self, st, "took too long")
		return false
	end
	if trip.kind == "adult" and apos and st.t >= trip.replan_at and flat(apos, trip.goal) > REPLAN_DISTANCE then
		abandon(self, st)
		return false
	end
	return true
end

-- Where the adult is heading: its cell, or a few seconds ahead along its recent
-- walk when that is somewhere a villager can stand.
local function goal_for(st, apos)
	local goal = {x = math.floor(apos.x + 0.5), y = common.feet_node(apos), z = math.floor(apos.z + 0.5)}
	local v = st.velocity
	if v then
		local lead = math.min(LEAD_MAX, LEAD_SECONDS * math.sqrt(v.x * v.x + v.z * v.z))
		local speed = math.sqrt(v.x * v.x + v.z * v.z)
		if speed > 0.3 then
			local ahead = {x = math.floor(apos.x + v.x / speed * lead + 0.5), y = goal.y,
				z = math.floor(apos.z + v.z / speed * lead + 0.5)}
			if common.is_standing_space(ahead) then return ahead end
		end
	end
	return goal
end

-- The adult's walk, from its position a second or so ago.
local function track(st, apos)
	local last = st.track
	if not last or st.adult_id ~= st.adult._id then
		st.track, st.velocity, st.adult_id = {pos = apos, t = st.t}, nil, st.adult._id
		return
	end
	local dt = st.t - last.t
	if dt >= VELOCITY_WINDOW then
		st.velocity = {x = (apos.x - last.pos.x) / dt, z = (apos.z - last.pos.z) / dt}
		st.track = {pos = apos, t = st.t}
	end
end

local function refresh(self, st, pos)
	local adult, apos = st.adult, nil
	if adult then
		apos = followable(st, adult, pos, self._bed)
		if not apos or flat(apos, pos) > KEEP_RANGE then adult, apos, st.adult = nil, nil, nil end
	end
	-- A trip to an adult that is gone has nowhere to go.
	if not adult and st.trip and st.trip.kind == "adult" then abandon(self, st) end
	if not adult and st.t >= st.pick_at then
		adult = pick(self, st, pos, nil)
		st.pick_at = st.t + SCAN_SECONDS
		if adult then
			abandon(self, st)
			st.adult, apos = adult, adult.object:get_pos()
			st.switch_at = st.t + SWITCH_MIN + math.random() * (SWITCH_MAX - SWITCH_MIN)
			st.failures, st.backoff_until = 0, 0
		end
	end
	if st.trip and upkeep(self, st, pos, apos) then return end
	-- A failed trip may have given the adult up.
	adult = st.adult
	if not adult then apos = nil end
	-- Pick again now and then, preferring another adult.
	if adult and st.t >= st.switch_at then
		local other = pick(self, st, pos, adult._id)
		if other and other ~= adult then
			abandon(self, st)
			adult = other
			st.adult = other
			apos = other.object:get_pos()
			st.switch_at = st.t + SWITCH_MIN + math.random() * (SWITCH_MAX - SWITCH_MIN)
		else
			st.switch_at = st.t + SWITCH_RETRY
		end
	end
	if not adult or not apos then
		return fallback(self, st, pos)
	end
	track(st, apos)
	if close(pos, apos) then
		anchor_about(self, apos, ANCHOR_RADIUS, RUN_CHANCE)
		return
	end
	-- Not close: a trip, unless backing off (or between two trips). Meanwhile it
	-- stays about a nearby adult, and only one far off sends it home.
	if st.t < st.backoff_until or st.t < (st.next_trip_at or 0) then
		if flat(pos, apos) <= 2 * FAR then anchor_about(self, apos, ANCHOR_RADIUS, RUN_CHANCE)
		else fallback(self, st, pos) end
		return
	end
	self._villages_wander_anchor = nil
	if not start_trip(self, st, goal_for(st, apos), "adult", pos) then
		if flat(pos, apos) <= 2 * FAR then anchor_about(self, apos, ANCHOR_RADIUS, RUN_CHANCE)
		else fallback(self, st, pos) end
	end
end

-- A child that is free to follow: nothing of vanilla's (a player holding food,
-- a flight) or of another module's has it.
local function free(self)
	return self.child and self._id and not self.following and not self._villages_sleeping
		and not bedtime(self)
end

local function trading(self)
	return self._trading_players and next(self._trading_players) ~= nil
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
		-- Before the other wrappers, so that a route they start (the bed's, at
		-- bedtime) is not mistaken for the trip's and stopped.
		if self._villages_child_follow and (not enabled() or not free(self)) then
			stop(self, not self.child and "grew up" or "bedtime or taken over")
		end
		local result = original_custom(self, dtime)
		if result == false then return result end
		if not enabled() or not free(self) or trading(self) then return result end
		local st = self._villages_child_follow
		-- A walk that is not this module's trip (vanilla's walk home, in the gap
		-- between two refreshes) is neither hurried nor abandoned.
		if st and self.state == "gowp" then
			if st.trip and not owns(self, st.trip) then
				st.trip = nil
				self._villages_hurry = nil
			elseif not st.trip then
				self._villages_hurry = nil
			end
		end
		-- Vanilla's own states for a free villager; any other (a flight, a
		-- fight) is not ours, and neither is a trip someone else began.
		if self.state ~= "stand" and self.state ~= "walk" and not (st and st.trip and self.state == "gowp") then
			return result
		end
		local pos = self.object:get_pos()
		if not pos then return result end
		if not st then
			st = {t = 0, next = 0, pick_at = 0, switch_at = 0, backoff_until = 0, failures = 0, avoid = {}}
			self._villages_child_follow = st
		end
		st.t = st.t + dtime
		if st.t >= st.next then
			st.next = st.t + REFRESH
			refresh(self, st, pos)
		end
		-- Vanilla's player scan turns jumping off near a player (see bell.lua).
		if st.trip and self.state == "gowp" then self.jump = true end
		return result
	end
end

return {
	install = install,
	-- Exposed for tests.
	FAR = FAR, STOP = STOP, FOLLOW_RANGE = FOLLOW_RANGE, BED_LIMIT = BED_LIMIT,
	ANCHOR_RADIUS = ANCHOR_RADIUS, RUN_CHANCE = RUN_CHANCE, REFRESH = REFRESH,
	SWITCH_MIN = SWITCH_MIN, SWITCH_MAX = SWITCH_MAX,
}
