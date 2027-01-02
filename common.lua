-- Shared, side-effect-free helpers used by villager behavior and diagnostics.
local core = minetest
local workstation_nodes = {
	["mcl_composters:composter"] = true,
	["mcl_barrels:barrel_closed"] = true,
	["mcl_fletching_table:fletching_table"] = true,
	["mcl_loom:loom"] = true,
	["mcl_lectern:lectern"] = true,
	["mcl_cartography_table:cartography_table"] = true,
	["mcl_blast_furnace:blast_furnace"] = true,
	["mcl_smoker:smoker"] = true,
	["mcl_grindstone:grindstone"] = true,
	["mcl_smithing_table:table"] = true,
	["mcl_brewing:stand_000"] = true,
	["mcl_stonecutter:stonecutter"] = true,
}
local farm_replant_nodes = {
	["mcl_farming:wheat"] = "mcl_farming:wheat_1",
	["mcl_farming:potato"] = "mcl_farming:potato_1",
	["mcl_farming:carrot"] = "mcl_farming:carrot_1",
	["mcl_farming:beetroot"] = "mcl_farming:beetroot_0",
}
local FISHING_POND_BATCH_CAP = 64
local FISHING_POND_TOTAL_CAP = 128
local FISHING_POND_SEARCH_CAP = 512

-- Used when a villager who has already traded loses a jobsite: it may seek
-- only a replacement for its existing profession.
local workstation_professions = {
	["mcl_composters:composter"] = "farmer",
	["mcl_barrels:barrel_closed"] = "fisherman",
	["mcl_fletching_table:fletching_table"] = "fletcher",
	["mcl_loom:loom"] = "shepherd",
	["mcl_lectern:lectern"] = "librarian",
	["mcl_cartography_table:cartography_table"] = "cartographer",
	["mcl_blast_furnace:blast_furnace"] = "armorer",
	["mcl_smoker:smoker"] = "butcher",
	["mcl_grindstone:grindstone"] = "weapon_smith",
	["mcl_smithing_table:table"] = "tool_smith",
	["mcl_brewing:stand_000"] = "cleric",
	["mcl_stonecutter:stonecutter"] = "mason",
}
local workstation_search_node_names = {"group:cauldron"}
for name in pairs(workstation_nodes) do table.insert(workstation_search_node_names, name) end

local cells = dofile(core.get_modpath("living_villages") .. "/cells.lua")
-- mcl_mobs/physics.lua: feet_pos = pos + (-collisionbox[2]) + 0.25.
local FEET_OFFSET = 0.01 + 0.25
local HEIGHT_NODES = cells.HEIGHT_NODES

local function round(value)
	return math.floor(value + 0.5)
end

-- The villager day (#22), in game ticks (1000 ticks = 1 game hour). Every
-- stage runs from its start until the next stage's start, wrapping at
-- midnight. These tables drive both this mod's own time checks and the
-- get_activity wrapper handed to VoxeLibre below. Tavern keepers (#15) open
-- before dinner and close up after the last guest, so they sleep last.
local SCHEDULE = {
	{start = 5500, stage = "putter"},
	{start = 7000, stage = "work"},
	{start = 15500, stage = "tavern"},
	{start = 17500, stage = "home"},
	{start = 18500, stage = "sleep"},
}
local KEEPER_SCHEDULE = {
	{start = 7000, stage = "putter"},
	{start = 8000, stage = "free"},
	{start = 14000, stage = "staff"},
	{start = 18500, stage = "home"},
	{start = 19000, stage = "sleep"},
}

-- Holidays (#124) fall on every full moon and new moon, every 4 days. The
-- holiday tables apply instead of the two above and share their wrap at
-- midnight. "church" is the villagers' service and "pulpit" and "service" the
-- cleric's; "social" (#327) is the quarter hour after the service, when they
-- stay about the church; "bell" runs from then until tavern time, for the
-- holiday gathering (and market days, #281).
local HOLIDAY_SCHEDULE = {
	{start = 5500, stage = "putter"},
	{start = 7000, stage = "church"},
	{start = 10250, stage = "social"},
	{start = 10500, stage = "bell"},
	{start = 15000, stage = "tavern"},
	{start = 17500, stage = "home"},
	{start = 18500, stage = "sleep"},
}
local HOLIDAY_CLERIC_SCHEDULE = {
	{start = 5500, stage = "pulpit"},
	{start = 7000, stage = "service"},
	{start = 10250, stage = "social"},
	{start = 10500, stage = "bell"},
	{start = 15000, stage = "tavern"},
	{start = 17500, stage = "home"},
	{start = 18500, stage = "sleep"},
}
local HOLIDAY_KEEPER_SCHEDULE = {
	{start = 7000, stage = "putter"},
	{start = 8000, stage = "free"},
	{start = 14500, stage = "staff"},
	{start = 18500, stage = "home"},
	{start = 19000, stage = "sleep"},
}

-- mcl_moon advances the phase at midday, so a day's morning reads one phase
-- behind its evening. The evening's phase stands for the whole day, which keeps
-- the church morning and the bell afternoon on the same holiday.
local function is_holiday(days_ahead)
	days_ahead = days_ahead or 0
	if mcl_moon and mcl_moon.get_moon_phase then
		local phase = mcl_moon.get_moon_phase()
		if core.get_timeofday() <= 0.5 then phase = phase + 1 end
		return (phase + days_ahead) % 4 == 0
	end
	return core.get_day_count and (core.get_day_count() + days_ahead) % 4 == 0 or false
end

local function is_thunder()
	return mcl_weather and mcl_weather.get_weather
		and mcl_weather.get_weather() == "thunder" or false
end

-- tod is core.get_timeofday()'s 0..1 fraction; omit it for the current time.
-- villager picks that villager's own timetable; omit it for the common one.
-- A thunderstorm sends everyone to bed at any hour.
local function stage_at(tod, villager)
	if is_thunder() then return "sleep" end
	local schedule = SCHEDULE
	if is_holiday() then
		schedule = HOLIDAY_SCHEDULE
		if villager and villager._villages_keeper then
			schedule = HOLIDAY_KEEPER_SCHEDULE
		elseif villager and villager._profession == "cleric" then
			schedule = HOLIDAY_CLERIC_SCHEDULE
		end
	elseif villager and villager._villages_keeper then
		schedule = KEEPER_SCHEDULE
	end
	local ticks = ((tod or core.get_timeofday()) * 24000) % 24000
	local stage = schedule[#schedule].stage
	for _, entry in ipairs(schedule) do
		if ticks < entry.start then break end
		stage = entry.stage
	end
	-- A villager with no tavern tonight, or too late to reach it, goes
	-- straight Home instead (#22); tavern.lua marks the day.
	if stage == "tavern" and villager and core.get_day_count
		and villager._villages_skip_tavern == core.get_day_count() then
		return "home"
	end
	return stage
end

-- What VoxeLibre's do_activity (mobs_mc/villager.lua) should do in each
-- stage. It understands only "work", "sleep" and "gathering"; anything else
-- makes it clear self.order and leave the villager to this mod. "sleep"
-- during Home walks the villager to its bed, where is_sleep_time keeps it
-- standing until the Sleep stage lets it lie down. A keeper's "free" hours
-- are vanilla's own aimless wander, and staffing is its work at the jukebox.
local vanilla_activity = {
	putter = "putter",
	work = "work",
	tavern = "tavern",
	home = "sleep",
	sleep = "sleep",
	free = "free",
	staff = "work",
	church = "church",
	pulpit = "pulpit",
	service = "service",
	-- Vanilla's own idle hours: no order, so it leaves the villager to aimless wander
	-- (wander.lua), kept about the church by church.lua. Not "gathering", which walks to the town bell.
	social = "chill",
	bell = "bell",
}

local PULPIT = "living_villages:pulpit"

local function is_workstation_node(name)
	return workstation_nodes[name] or core.get_item_group(name, "cauldron") > 0
end

-- Vanilla calls get_activity() with no villager at all, so init.lua names
-- the villager whose do_activity is running around that call.
local current_villager

-- Another mover is taking a villager off a walk the follower is driving (#230): stop it
-- the way navigation.lua cancels a trip, and drop the follower's flag too. The flag outlives
-- the state, so a walk ended without it reads as a lost one later.
local function stop_walk(self)
	if self.state ~= "gowp" then return false end
	self.state = "stand"
	self._target, self.current_target, self.waypoints, self.callback_arrived = nil, nil, nil, nil
	self._villages_follow, self._villages_follow_failed = nil, nil
	self.object:set_velocity(vector.zero())
	return true
end

-- A guest sits down within reach of its chair, which ends the walk to it (#230). Clears the
-- follower's flag and ends the routes that were bound for the seat: a tavern route, and the
-- goto route if it is to the seat's approach square (church pews walk on that one). A route
-- still being planned is dropped, so its late result cannot start a walk under a seated guest.
-- The bed, job and other routes are not the seat's and are left alone.
local function end_seat_walk(self, approach)
	self._villages_follow, self._villages_follow_failed = nil, nil
	local function bound(route)
		return route and approach and route.goal and route.goal.x == math.floor(approach.x + 0.5)
			and route.goal.y == math.floor(approach.y + 0.5) and route.goal.z == math.floor(approach.z + 0.5)
	end
	local tavern = self._villages_tavern_route
	if tavern and tavern.status == "travelling" then
		self._villages_tavern_route = {status = "arrived", id = tavern.id, target = tavern.target}
	elseif tavern and tavern.status == "planning" then
		self._villages_tavern_route = nil
	end
	local walk = self._villages_goto_route
	if bound(walk) then
		if walk.status == "travelling" then
			self._villages_goto_route = {status = "arrived", id = walk.id, target = walk.target or walk.goal}
		elseif walk.status == "planning" then
			self._villages_goto_route = nil
		end
	end
end

local M
M = {
	fishing_pond_search_cap = FISHING_POND_SEARCH_CAP,
	stop_walk = stop_walk,
	end_seat_walk = end_seat_walk,
	schedule_stage = stage_at,
	is_holiday = is_holiday,
	-- Replacement for VoxeLibre's get_activity(tod), which villager.lua
	-- declares without `local` and looks up as a global on every call.
	-- activity_override(villager, stage), when set, may answer instead (flock.lua keeps
	-- a shepherd out among its sheep from being sent to the loom, #215).
	get_activity = function(tod)
		local stage = stage_at(tod, current_villager)
		local override = M.activity_override
		return override and current_villager and override(current_villager, stage) or vanilla_activity[stage]
	end,
	-- Runs fn(...) with get_activity answering for villager.
	as_villager = function(villager, fn, ...)
		local previous = current_villager
		current_villager = villager
		local result = fn(...)
		current_villager = previous
		return result
	end,
	-- Lying down in bed.
	is_sleep_time = function(villager) return stage_at(nil, villager) == "sleep" end,
	-- Heading to, or staying at, the claimed bed.
	is_home_time = function(villager)
		local stage = stage_at(nil, villager)
		return stage == "home" or stage == "sleep"
	end,
	-- At the jobsite: ordinary work, or a keeper staffing the tavern.
	is_work_time = function(villager)
		local stage = stage_at(nil, villager)
		return stage == "work" or stage == "staff"
	end,
	is_workstation_node = is_workstation_node,
	-- Whether the villager's _jobsite is a workstation (or a pulpit, cleric.lua)
	-- that carries its id.
	has_claimed_jobsite = function(self)
		if not self._jobsite or not self._id then return false end
		local node = core.get_node_or_nil(self._jobsite)
		if not node or not (is_workstation_node(node.name) or node.name == PULPIT) then
			return false
		end
		return core.get_meta(self._jobsite):get_string("villager") == self._id
	end,
	farm_replant_node = function(name) return farm_replant_nodes[name] end,
	-- Whether a villager's full standing box fits at pos, clear of obstructions
	-- and hazards, over a solid floor. Checked before returning a villager to a
	-- position recorded earlier, since the world can change in between and a
	-- villager left inside an opaque node suffocates to death within seconds
	-- (mcl_mobs/physics.lua's do_env_damage).
	--
	-- Every node the box touches is tested, not just the column pos falls in.
	-- A recorded exit is a continuous position rather than a node center, and
	-- the box is 0.6 nodes across (mobs_mc/villager.lua's collisionbox), so a
	-- villager standing at x = 0.4 reaches to x = 0.7 -- into a wall whose node
	-- begins at x = 0.5, while the column at x = 0 still reads as open. The
	-- floor is only required under the center column, since standing with part
	-- of the box over an edge is ordinary.
	-- With thin_ok, carpet in the villager's own cell does not count against it.
	-- Only there: carpet at head height still blocks.
	is_standing_space = function(pos, thin_ok)
		return cells.has_standing_space(pos, thin_ok)
	end,
	-- The two halves of is_standing_space, for a villager partway over a step
	-- or a kerb: its box already reaches over the next floor while its center
	-- is still over the last one.
	is_body_clear = function(pos)
		local feet = round(pos.y)
		return cells.box_is_open(pos, feet, feet + HEIGHT_NODES - 1)
	end,
	has_floor = function(pos)
		return cells.has_floor({x = round(pos.x), y = round(pos.y), z = round(pos.z)})
	end,
	-- Whether the single node at pos is one a villager's body may pass through.
	is_clear_node = function(pos)
		return cells.is_open({x = round(pos.x), y = round(pos.y), z = round(pos.z)})
	end,
	-- Whether the node layer just above a villager standing at pos is clear
	-- across its whole box. A step up is a jump that lifts the head into that
	-- layer before the villager has moved over the higher floor (#56).
	has_headroom = function(pos)
		local above = round(pos.y) + HEIGHT_NODES
		return cells.box_is_open(pos, above, above)
	end,
	-- The node a villager's feet are in. The entity position sits a hair
	-- above the floor, and below a node boundary on a lowered floor such as
	-- a grass path, so sample where mcl_mobs/physics.lua samples the feet.
	feet_node = function(pos) return round(pos.y + FEET_OFFSET) end,
	-- Whether a villager standing here is being suffocated by the node its feet
	-- are in. Mirrors the condition in mcl_mobs/physics.lua's do_env_damage,
	-- which is what actually deals the damage, so that a report from here means
	-- the villager really is dying rather than merely standing somewhere odd:
	-- a bed, a carpet or tall grass all fail this, a wall does not.
	is_suffocating = function(pos)
		-- Sample the node mcl_mobs itself samples: physics.lua takes the feet at
		-- the collision box's own base plus a quarter node, not the entity
		-- position, so rounding pos directly disagrees with it over part of
		-- every node and would report the wrong node near a boundary.
		local node = core.get_node_or_nil({
			x = round(pos.x), y = round(pos.y + FEET_OFFSET), z = round(pos.z),
		})
		local def = node and core.registered_nodes[node.name]
		if not def then return false end
		if def.walkable == false then return false end
		if def.collision_box and def.collision_box.type ~= "regular" then return false end
		if def.node_box and def.node_box.type ~= "regular" then return false end
		if core.get_item_group(node.name, "disable_suffocation") == 1 then return false end
		return core.get_item_group(node.name, "opaque") == 1, node.name
	end,
	is_surface_water = function(pos)
		local node = core.get_node_or_nil(pos)
		local def = node and core.registered_nodes[node.name]
		if not def or def.liquidtype ~= "source" then return false end
		local above = core.get_node_or_nil({x = pos.x, y = pos.y + 1, z = pos.z})
		return above ~= nil and above.name == "air"
	end,
	-- Pond connectivity includes water beneath lily pads, ice, and overhangs;
	-- those tiles count toward the pond but are not valid places to cast.
	is_pond_water = function(pos)
		local node = core.get_node_or_nil(pos)
		local def = node and core.registered_nodes[node.name]
		if not def or def.liquidtype ~= "source" then return false end
		local above = core.get_node_or_nil({x = pos.x, y = pos.y + 1, z = pos.z})
		local above_def = above and core.registered_nodes[above.name]
		return above_def ~= nil and (not above_def.liquidtype or above_def.liquidtype == "none")
	end,
	-- Daily fishing needs one contiguous 2x3 (or 3x2) rectangle. Return the
	-- reached tiles as well as the verdict so the caller can cache a complete
	-- pond. A capped search without a rectangle is unknown, not a rejection:
	-- the rectangle may be just beyond the frontier.
	measure_fishing_pond = function(start, minp, maxp, state, budget)
		local function key(p) return p.x .. ":" .. p.y .. ":" .. p.z end
		local fresh = state == nil
		state = state or {
			tiles = {[key(start)] = start}, seen = {[key(start)] = true},
			queue = {start}, head = 1, count = 1,
		}
		local tiles, seen = state.tiles, state.seen
		state.added = fresh and {start} or {}
		if state.exhausted then return tiles, nil, false, state end
		local complete = true
		local function has_block_through(tile)
			local function rectangle(x, z, width, depth)
				for dx = 0, width - 1 do
					for dz = 0, depth - 1 do
						if not tiles[(x + dx) .. ":" .. tile.y .. ":" .. (z + dz)] then return false end
					end
				end
				return true
			end
			for dx = -1, 0 do
				for dz = -2, 0 do
					if rectangle(tile.x + dx, tile.z + dz, 2, 3) then return true end
				end
			end
			for dx = -2, 0 do
				for dz = -1, 0 do
					if rectangle(tile.x + dx, tile.z + dz, 3, 2) then return true end
				end
			end
			return false
		end
		local steps = 0
		while state.queue[state.head] do
			if steps >= FISHING_POND_BATCH_CAP or steps >= (budget or math.huge)
				or state.count >= FISHING_POND_TOTAL_CAP then
				complete = false
				if state.count >= FISHING_POND_TOTAL_CAP then state.exhausted = true end
				break
			end
			local pos = state.queue[state.head]
			state.head = state.head + 1
			steps = steps + 1
			for _, offset in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
				local neighbor = {x = pos.x + offset[1], y = pos.y, z = pos.z + offset[2]}
				local nkey = key(neighbor)
				if not seen[nkey] and neighbor.x >= minp.x and neighbor.x <= maxp.x
					and neighbor.z >= minp.z and neighbor.z <= maxp.z then
					seen[nkey] = true
					if M.is_pond_water(neighbor) then
						tiles[nkey] = neighbor
						state.count = state.count + 1
						state.queue[#state.queue + 1] = neighbor
						state.added[#state.added + 1] = neighbor
						if has_block_through(neighbor) then return tiles, true, true, state end
					end
				end
			end
		end
		if complete then return tiles, false, true, state end
		return tiles, nil, false, state
	end,
	workstation_profession = function(name)
		return workstation_professions[name]
			or (core.get_item_group(name, "cauldron") > 0 and "leatherworker")
	end,
	workstation_search_nodes = function() return workstation_search_node_names end,
	-- The morning visit to the well (well.lua) or the bell (bell_hangout.lua), #329:
	-- one of the two a day. The claim is saved with the villager, so a reload does
	-- not let it go to the other.
	morning_claimed_by_other = function(self, place)
		local claim = self._villages_morning
		local day = core.get_day_count and core.get_day_count() or 0
		return claim ~= nil and claim.day == day and claim.place ~= place
	end,
	claim_morning = function(self, place)
		self._villages_morning = {day = core.get_day_count and core.get_day_count() or 0, place = place}
	end,
}
-- Nothing solid or built over the villager's head: out of doors.
local ROOF_HEIGHT = 8
function M.outdoors(pos)
	local feet = M.feet_node(pos)
	for dy = 2, ROOF_HEIGHT do
		local node = core.get_node_or_nil({x = math.floor(pos.x + 0.5), y = feet + dy, z = math.floor(pos.z + 0.5)})
		if node and node.name ~= "air" then return false end
	end
	return true
end

-- A spot outside, to walk to from a room: the first of a few rings round `pos`.
local OUTSIDE_RINGS = {4, 7, 10, 13}
function M.outside_spot(pos)
	local feet = M.feet_node(pos)
	local start = math.random() * 2 * math.pi
	for _, ring in ipairs(OUTSIDE_RINGS) do
		for i = 0, 7 do
			local angle = start + i * math.pi / 4
			local x = math.floor(pos.x + math.cos(angle) * ring + 0.5)
			local z = math.floor(pos.z + math.sin(angle) * ring + 0.5)
			for dy = 1, -3, -1 do
				local cell = {x = x, y = feet + dy, z = z}
				if M.is_standing_space(cell) then
					if M.outdoors(cell) then return cell end
					break
				end
			end
		end
	end
end

return M
