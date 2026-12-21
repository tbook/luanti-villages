-- fisherman.lua reads minetest, vector, and common.lua's workstation_profession
-- mapping, so this fakes a minimal claimable-node "world" alongside the
-- villager-field fakes tests/farmer.lua already uses.
local nodes, meta_store = {}, {}
-- Outside every is_work_time() window by default, so the shoreline-trip
-- trigger stays inert for the profession-guard tests above, which do not set
-- it themselves.
local timeofday = 0
local now = 0
local water_sites = {}
local water_scans = 0
local registered_entities = {}
local spawned_bobbers = {}
-- y levels that report walkable ground; -1 covers every y=0 water placement
-- in this file by default. The vertical-band tests add their own levels.
local ground_levels = {[-1] = true}

local function pos_key(pos) return pos.x .. ":" .. pos.y .. ":" .. pos.z end

local function place(pos, name, owner)
	nodes[pos_key(pos)] = name
	meta_store[pos_key(pos)] = owner or ""
end

-- A real enough round trip for the plain _trades tables the fishing cycle
-- unlocks: minetest.serialize/deserialize also work through Lua's own table
-- constructor syntax under the hood.
local function serialize(value)
	local t = type(value)
	if t == "table" then
		local parts = {}
		for k, v in pairs(value) do
			local key = type(k) == "number" and ("[" .. k .. "]") or ("[" .. string.format("%q", k) .. "]")
			table.insert(parts, key .. "=" .. serialize(v))
		end
		return "{" .. table.concat(parts, ",") .. "}"
	elseif t == "string" then
		return string.format("%q", value)
	end
	return tostring(value)
end

minetest = {
	get_modpath = function() return "." end,
	get_timeofday = function() return timeofday end,
	get_gametime = function() return now end,
	registered_nodes = {
		["mcl_core:water_source"] = {liquidtype = "source"},
		["mcl_flowers:waterlily"] = {walkable = true},
		["mcl_core:ice"] = {walkable = true},
		["air"] = {liquidtype = "none"},
		["mcl_core:stone"] = {walkable = true},
		["mcl_core:sand"] = {walkable = true},
	},
	-- Present by default so fishing-cycle tests exercise the rod's normal
	-- (mcl_fishing enabled) path; the dedicated rod test below clears it to
	-- cover the "optional dependency missing" skip instead.
	registered_items = {["mcl_fishing:fishing_rod"] = {}},
	-- Walkable ground below the y levels tests actually stand a candidate
	-- on, so has_open_approach()'s is_supported() check has something to
	-- find; everywhere else defaults to open air, matching how the fishing
	-- (rather than terrain/stair) tests in this file only care about a flat
	-- approachable shoreline.
	get_node_or_nil = function(pos)
		local name = nodes[pos_key(pos)]
		if name then return {name = name} end
		if ground_levels[pos.y] then return {name = "mcl_core:stone"} end
		return {name = "air"}
	end,
	find_nodes_in_area = function(minp, maxp)
		water_scans = water_scans + 1
		-- The real engine bounds the returned sites to minp/maxp; match that
		-- here so the vertical-band tests can rely on an out-of-range site
		-- genuinely never being offered.
		local bounded = {}
		for _, site in ipairs(water_sites) do
			if site.x >= minp.x and site.x <= maxp.x
				and site.y >= minp.y and site.y <= maxp.y
				and site.z >= minp.z and site.z <= maxp.z then
				table.insert(bounded, site)
			end
		end
		return bounded
	end,
	get_meta = function(pos)
		local k = pos_key(pos)
		return {
			get_string = function(_, field)
				return field == "villager" and (meta_store[k] or "") or ""
			end,
			set_string = function(_, field, value)
				if field == "villager" then meta_store[k] = value end
			end,
		}
	end,
	get_item_group = function() return 0 end,
	register_entity = function(name, def) registered_entities[name] = def end,
	add_entity = function(pos, name)
		local entity
		entity = {
			name = name, pos = {x = pos.x, y = pos.y, z = pos.z}, removed = false,
			get_pos = function(self) return (not self.removed) and self.pos or nil end,
			remove = function(self) self.removed = true end,
			set_attach = function(self, parent, bone, position, rotation)
				self.attach = {parent = parent, bone = bone, position = position, rotation = rotation}
			end,
		}
		table.insert(spawned_bobbers, entity)
		return entity
	end,
	serialize = serialize,
	deserialize = function(text)
		local chunk = (loadstring or load)(text:match("^return") and text or ("return " .. text))
		if not chunk then return nil end
		local ok, value = pcall(chunk)
		return ok and value or nil
	end,
}
vector = {
	new = function(x, y, z)
		if type(x) == "table" then return {x = x.x, y = x.y, z = x.z} end
		return {x = x, y = y, z = z}
	end,
	zero = function() return {x = 0, y = 0, z = 0} end,
	equals = function(a, b) return a and b and a.x == b.x and a.y == b.y and a.z == b.z end,
	distance = function(a, b)
		local x, y, z = a.x - b.x, a.y - b.y, a.z - b.z
		return math.sqrt(x * x + y * y + z * z)
	end,
}
mcl_mobs = {mob_class = {
	set_yaw = function(self, yaw) self._yaw = yaw end,
	-- Mirrors mcl_mobs/movement.lua's real turn_in_direction (self.rotate is
	-- unset for villagers, so it is 0 here too).
	turn_in_direction = function(self, dx, dz)
		local atan2 = math.atan2 or math.atan
		self._yaw = -atan2(dx, dz)
	end,
}}

local function new_def(custom, activate)
	return {
		do_custom = custom or function() end,
		on_activate = activate or function(self, staticdata, dtime) return "activated" end,
	}
end

-- 1b. (#110) Vanilla sees a traded-looking trade list for a jobless untraded
-- fisherman, so it is never demoted and get_a_job gets no chance to walk it
-- to an arbitrary workstation; the real trades come back afterwards. A real
-- traded list reaches vanilla untouched.
do
	local seen
	local def = new_def(function(self) seen = self._trades end)
	dofile("fisherman.lua")(def)
	local f = {_id = "s1", _villages_fisherman = true, _profession = "fisherman", _trades = "untraded", _jobsite = nil}
	def.do_custom(f, 0.1)
	assert(seen ~= "untraded" and minetest.deserialize(seen)[1].traded_once)
	assert(f._trades == "untraded")

	local none = {_id = "s2", _villages_fisherman = true, _profession = "fisherman", _jobsite = nil}
	def.do_custom(none, 0.1)
	assert(minetest.deserialize(seen)[1].traded_once)
	assert(none._trades == nil)

	local real = "return {{traded_once = true, tier = 2}}"
	local traded = {_id = "s3", _villages_fisherman = true, _profession = "fisherman", _trades = real, _jobsite = nil}
	def.do_custom(traded, 0.1)
	assert(seen == real and traded._trades == real)

	local barrel = {x = 5, y = 0, z = 5}
	local owned = {_id = "s4", _villages_fisherman = true, _profession = "fisherman", _trades = "untraded", _jobsite = barrel}
	def.do_custom(owned, 0.1)
	assert(minetest.deserialize(seen)[1].traded_once and owned._trades == "untraded")
end

-- 1c. (#110) A barrel fisherman whose jobsite vanilla drops mid-call (fishing
-- past RESETTLE_DISTANCE) is not demoted either, so get_a_job asks for no
-- path to a workstation.
do
	local searches = {}
	local function traded(self)
		local t = self._trades and minetest.deserialize(self._trades)
		for _, trade in pairs(type(t) == "table" and t or {}) do
			if trade.traded_once then return true end
		end
		return false
	end
	local def = new_def(function(self)
		self._jobsite = nil -- validate_jobsite -> remove_job
		if not traded(self) then
			self._profession = "unemployed"
			self._trades = nil
		end
		if self._profession == "unemployed" or traded(self) then
			-- get_a_job: a traded villager's search is its own jobsite type
			searches[#searches + 1] = traded(self) and "own" or "any"
		end
	end)
	dofile("fisherman.lua")(def)
	local barrel = {x = 5, y = 0, z = 5}
	local f = {_id = "s5", _villages_fisherman = true, _profession = "fisherman", _trades = "untraded", _jobsite = barrel}
	def.do_custom(f, 0.1)
	assert(f._profession == "fisherman" and f._trades == "untraded" and f._jobsite == nil)
	assert(#searches == 1 and searches[1] == "own")
end

-- 1d. (#352) An error in vanilla's call still takes the stand-in back, puts
-- the profession back, and reaches the caller unchanged (mcl_mobs logs it).
do
	local marker = {}
	local def = new_def(function(self)
		self._profession = "unemployed" -- remove_job, then the error
		error(marker, 0)
	end)
	dofile("fisherman.lua")(def)
	local f = {_id = "e1", _villages_fisherman = true, _profession = "fisherman", _trades = nil}
	local ok, err = pcall(def.do_custom, f, 0.1)
	assert(not ok and err == marker, "the error must propagate unchanged")
	assert(f._trades == nil and f._profession == "fisherman")
	local real = "return {{traded_once = true, tier = 2}}"
	local traded = {_id = "e2", _villages_fisherman = true, _profession = "fisherman", _trades = real}
	ok, err = pcall(def.do_custom, traded, 0.1)
	assert(not ok and err == marker and traded._trades == real)
end

-- 1e. (#352) Vanilla's unlock_trades compares each trade's tier with
-- _max_trade_tier, which an untraded fisherman lacks until its first
-- right-click. The wrapped call must not hit that comparison.
do
	local function unlock_trades(self)
		local trades = self._trades and minetest.deserialize(self._trades)
		for _, trade in pairs(type(trades) == "table" and trades or {}) do
			local _too_high = trade.tier > self._max_trade_tier
		end
	end
	local def = new_def(unlock_trades)
	dofile("fisherman.lua")(def)
	local f = {_id = "e3", _villages_fisherman = true, _profession = "fisherman", _jobsite = {x = 5, y = 0, z = 5}}
	def.do_custom(f, 0.1)
	assert(f._trades == nil and f._profession == "fisherman")
end

-- 1f. (#352) Vanilla gets exactly (self, dtime) and its return value comes
-- back, false included, with or without a stand-in.
do
	local got, ret
	local def = new_def(function(self, dtime)
		got = {self = self, dtime = dtime}
		return ret
	end)
	dofile("fisherman.lua")(def)
	local f = {_id = "g1", _villages_fisherman = true, _profession = "fisherman", _jobsite = {x = 5, y = 0, z = 5}}
	ret = false
	assert(def.do_custom(f, 0.25) == false)
	assert(got.self == f and got.dtime == 0.25)
	local real = "return {{traded_once = true, tier = 2}}"
	local traded = {_id = "g2", _villages_fisherman = true, _profession = "fisherman", _trades = real}
	ret = "done"
	assert(def.do_custom(traded, 0.5) == "done")
	assert(got.self == traded and got.dtime == 0.5)
end

-- 1. An untraded fallback fisherman with no nearby workstation is knocked to
-- "unemployed" by remove_job and never re-employed; profession and trades
-- are restored, and there is no stray jobsite to leak.
do
	local def = new_def(function(self)
		self._jobsite = nil
		self._profession = "unemployed"
		self._trades = nil
	end)
	dofile("fisherman.lua")(def)
	local fisherman = {_id = "f1", _villages_fisherman = true, _profession = "fisherman", _trades = "some-trades", _jobsite = nil}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._profession == "fisherman")
	assert(fisherman._trades == "some-trades")
	assert(fisherman._jobsite == nil)
end

-- 2. Regression: an untraded fallback fisherman standing beside an unrelated
-- workstation is employed straight into that profession by vanilla's
-- get_a_job, in the same call that first knocked it to "unemployed" (an
-- untraded villager's job search covers every profession's jobsite type,
-- not just its own). The profession must be restored, and the stray
-- claim -- which already wrote real node meta -- released rather than left
-- dangling on a fisherman who will never work it.
do
	local composter = {x = 5, y = 0, z = 5}
	place(composter, "mcl_composters:composter", "")
	local def = new_def(function(self)
		self._jobsite = nil
		self._profession = "unemployed"
		self._trades = nil
		-- vanilla's employ(): claims the node, then (untraded) sets profession.
		meta_store[pos_key(composter)] = self._id
		self._jobsite = composter
		self._profession = "farmer"
	end)
	dofile("fisherman.lua")(def)
	local fisherman = {_id = "f2", _villages_fisherman = true, _profession = "fisherman", _trades = nil, _jobsite = nil}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._profession == "fisherman")
	assert(fisherman._jobsite == nil)
	assert(meta_store[pos_key(composter)] == "", "the composter's claim must be released, not left owned by a fisherman")
end

-- 3. A fresh claim on a barrel -- a jobsite this profession would have
-- wanted anyway -- is left in place rather than released.
do
	local barrel = {x = 1, y = 0, z = 1}
	place(barrel, "mcl_barrels:barrel_closed", "")
	local def = new_def(function(self)
		meta_store[pos_key(barrel)] = self._id
		self._jobsite = barrel
	end)
	dofile("fisherman.lua")(def)
	local fisherman = {_id = "f3", _villages_fisherman = true, _profession = "fisherman", _trades = nil, _jobsite = nil}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._profession == "fisherman")
	assert(fisherman._jobsite and fisherman._jobsite.x == barrel.x)
	assert(meta_store[pos_key(barrel)] == "f3")
end

-- 4. Regression: a barrel fisherman that wanders past RESETTLE_DISTANCE has
-- its claim released by vanilla itself -- the node's own meta is cleared
-- before `_jobsite` is (mobs_mc/villager.lua:1268). The guard must not
-- resurrect a jobsite whose claim is already gone.
do
	local barrel = {x = 2, y = 0, z = 2}
	place(barrel, "mcl_barrels:barrel_closed", "f4")
	local def = new_def(function(self)
		meta_store[pos_key(barrel)] = ""
		self._jobsite = nil
	end)
	dofile("fisherman.lua")(def)
	local fisherman = {_id = "f4", _villages_fisherman = true, _profession = "fisherman", _trades = "some-trades", _jobsite = barrel}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._profession == "fisherman")
	assert(fisherman._trades == "some-trades")
	assert(fisherman._jobsite == nil, "a released claim must not be restored")
end

-- 5. Unflagged villagers are untouched: a plain villager torn down by the
-- wrapped call stays torn down.
do
	local def = new_def(function(self)
		self._profession = "unemployed"
		self._trades = nil
		self._jobsite = nil
	end)
	dofile("fisherman.lua")(def)
	local farmer = {_id = "plain-1", _profession = "farmer", _trades = "some-trades", _jobsite = {x = 0, y = 0, z = 0}}
	def.do_custom(farmer, 0.1)
	assert(farmer._profession == "unemployed")
	assert(farmer._trades == nil)
	assert(farmer._jobsite == nil)
end

-- 6. Adults employed as fishermen are flagged on activate; children are not,
-- even with the same profession.
do
	local def = new_def()
	dofile("fisherman.lua")(def)
	local adult = {_profession = "fisherman"}
	def.on_activate(adult, "", 0.1)
	assert(adult._villages_fisherman == true)

	local child = {_profession = "fisherman", child = true}
	def.on_activate(child, "", 0.1)
	assert(not child._villages_fisherman)
end

-- 7. A villager of any other profession is never flagged on activate.
do
	local def = new_def()
	dofile("fisherman.lua")(def)
	local farmer = {_profession = "farmer"}
	def.on_activate(farmer, "", 0.1)
	assert(not farmer._villages_fisherman)

	local nitwit = {_profession = "nitwit"}
	def.on_activate(nitwit, "", 0.1)
	assert(not nitwit._villages_fisherman)
end

-- 7a: Daily fishing pond requirements (#259). Ponds must be 2x3+ with >= 6
-- tiles, rejecting 2x2 wells, bent channels, and one-wide strips.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 100

	-- 2x2 well must be rejected
	do
		water_sites = {{x = 10, y = 0, z = 0}}
		for x = 10, 11 do
			for z = 0, 1 do
				place({x = x, y = 0, z = z}, "mcl_core:water_source")
			end
		end
		local fisherman = {
			_id = "f7a1", _villages_fisherman = true, _profession = "fisherman", state = "stand",
			object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
			gopath = function() error("must not travel: 2x2 well should be rejected") end,
		}
		def.do_custom(fisherman, 0.1)
		assert(not fisherman._villages_fish_target, "a 2x2 well must not qualify for daily fishing")
		water_sites = {}
	end

	-- One-wide bent channel (4 tiles in 2x3 box) must be rejected
	do
		water_sites = {{x = 15, y = 0, z = 0}}
		place({x = 15, y = 0, z = 0}, "mcl_core:water_source")
		place({x = 15, y = 0, z = 1}, "mcl_core:water_source")
		place({x = 15, y = 0, z = 2}, "mcl_core:water_source")
		place({x = 16, y = 0, z = 2}, "mcl_core:water_source")
		local fisherman = {
			_id = "f7a2", _villages_fisherman = true, _profession = "fisherman", state = "stand",
			object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
			gopath = function() error("must not travel: bent channel should be rejected") end,
		}
		def.do_custom(fisherman, 0.1)
		assert(not fisherman._villages_fish_target, "a one-wide bent channel must not qualify for daily fishing")
		water_sites = {}
	end

	-- 2x3 pond must be accepted
	do
		for x = 20, 21 do
			for z = 0, 2 do
				place({x = x, y = 0, z = z}, "mcl_core:water_source")
			end
		end
		water_sites = {{x = 20, y = 0, z = 0}}
		local gopath_called = false
		local fisherman = {
			_id = "f7a3", _villages_fisherman = true, _profession = "fisherman", state = "stand",
			object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
			gopath = function(self, target) gopath_called = true; self.state = "gowp"; return true end,
		}
		def.do_custom(fisherman, 0.1)
		assert(fisherman._villages_fish_target and gopath_called, "a 2x3 pond must qualify for daily fishing")
		water_sites = {}
	end

	-- 3x2 pond must be accepted (different orientation)
	do
		for x = 25, 27 do
			for z = 0, 1 do
				place({x = x, y = 0, z = z}, "mcl_core:water_source")
			end
		end
		water_sites = {{x = 25, y = 0, z = 0}}
		local gopath_called = false
		local fisherman = {
			_id = "f7a4", _villages_fisherman = true, _profession = "fisherman", state = "stand",
			object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
			gopath = function(self, target) gopath_called = true; self.state = "gowp"; return true end,
		}
		def.do_custom(fisherman, 0.1)
		assert(fisherman._villages_fish_target and gopath_called, "a 3x2 pond must qualify for daily fishing")
		water_sites = {}
	end

	-- A pond remains continuous beneath lily pads, ice, and an overhang.
	do
		for x = 10, 11 do
			for z = 0, 2 do
				place({x = x, y = 0, z = z + 20}, "mcl_core:water_source")
				if z == 0 then place({x = x, y = 1, z = z + 20}, "mcl_flowers:waterlily")
				elseif z == 1 then place({x = x, y = 1, z = z + 20}, "mcl_core:ice")
				elseif x == 10 then place({x = x, y = 1, z = z + 20}, "mcl_core:stone") end
			end
		end
		water_sites = {{x = 10, y = 0, z = 20}, {x = 11, y = 0, z = 22}}
		local goal
		local fisherman = {
			_id = "f7a5", _villages_fisherman = true, _profession = "fisherman", state = "stand",
			object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
			gopath = function(self, target) goal = target; self.state = "gowp"; return true end,
		}
		def.do_custom(fisherman, 0.1)
		assert(goal and goal.x == 11 and goal.z == 22,
			"covered tiles count toward the pond but the fisherman must choose its exposed anchor")
		water_sites = {}
		place({x = 20, y = 0, z = 20}, "mcl_core:water_source")
		place({x = 20, y = 1, z = 20}, "mcl_core:water_source")
		assert(not dofile("common.lua").is_pond_water({x = 20, y = 0, z = 20}),
			"a submerged source must not be counted as a surface pond tile")
	end

	-- A capped search from a long one-wide arm must not cache the unseen lake
	-- end as rejected before another seed can find its 2x3 block.
	do
		for x = -32, 0 do place({x = x, y = 0, z = 0}, "mcl_core:water_source") end
		for z = 0, 34 do place({x = 0, y = 0, z = z}, "mcl_core:water_source") end
		for x = 0, 1 do
			for z = 32, 34 do place({x = x, y = 0, z = z}, "mcl_core:water_source") end
		end
		water_sites = {{x = -32, y = 0, z = 0}, {x = 0, y = 0, z = 32}}
		local pond_common = dofile("common.lua")
		local minp, maxp = {x = -52, y = -6, z = -16}, {x = 12, y = 2, z = 48}
		local _, first_verdict, complete, state = pond_common.measure_fishing_pond(water_sites[1], minp, maxp)
		assert(not complete and first_verdict == nil, "the long arm must exhaust the first bounded batch")
		local _, later_verdict, later_complete = pond_common.measure_fishing_pond(water_sites[2], minp, maxp, state)
		assert(later_complete and later_verdict, "resuming from the later seed must prove the lake's 2x3 block")
		local fisherman = {
			_id = "f7a6", _villages_fisherman = true, _profession = "fisherman", state = "stand",
			object = {get_pos = function() return {x = -20, y = 0, z = 16} end, set_velocity = function() end},
			gopath = function(self) self.state = "gowp"; return true end,
		}
		def.do_custom(fisherman, 0.1)
		assert(fisherman._villages_fish_target and fisherman._villages_fish_target.x == -32,
			"a later seed that proves the pond must restore the nearest earlier anchor")
		water_sites = {}
	end

	timeofday = 0
end

-- 7b: #259 playtest. A real, irregular pond (about 10x5, ragged edges) is
-- fished, at its nearest approachable tile even when a farther tile of the
-- same pond is listed first; a long one-wide channel with a bend (count and
-- bounding box both large) is not.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 100
	local shape = {
		"..XXX.....",
		".XXXXXXX..",
		"XXXXXXXXXX",
		".XXXXXXXX.",
		"...XXXX...",
	}
	local sites = {{x = 29, y = 0, z = 12}}
	for r, row in ipairs(shape) do
		for c = 1, #row do
			if row:sub(c, c) == "X" then
				local tile = {x = 20 + c - 1, y = 0, z = 10 + r - 1}
				place(tile, "mcl_core:water_source")
				table.insert(sites, tile)
			end
		end
	end
	water_sites = sites
	local gopath_target
	local fisherman = {
		_id = "f7b1", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self, target) gopath_target = target; self.state = "gowp"; return true end,
	}
	def.do_custom(fisherman, 0.1)
	local target = fisherman._villages_fish_target
	assert(target and target.x == 20 and target.z == 12,
		"an irregular pond must be fished at its nearest tile")
	assert(gopath_target and gopath_target.x == 20 and gopath_target.z == 12)

	-- A one-wide channel with a right-angle bend: 9 tiles, 5x5 bounding box.
	local channel = {}
	for x = 20, 24 do table.insert(channel, {x = x, y = 0, z = 20}) end
	for z = 21, 24 do table.insert(channel, {x = 24, y = 0, z = z}) end
	for _, tile in ipairs(channel) do place(tile, "mcl_core:water_source") end
	water_sites = channel
	local bent = {
		_id = "f7b2", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function() error("must not travel: a bent one-wide channel is not a pond") end,
	}
	def.do_custom(bent, 0.1)
	assert(not bent._villages_fish_target, "a bent one-wide channel must not qualify")
	water_sites, timeofday = {}, 0
end

-- 7c: a villager a barrel employed after it loaded fishes without waiting for
-- its block to reload: the flag is set from the profession.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	local hired = {_id = "f7c", _profession = "fisherman", _jobsite = {x = 5, y = 0, z = 5}}
	def.do_custom(hired, 0.1)
	assert(hired._villages_fisherman, "a barrel-employed fisherman must be flagged without a reload")
	local child = {_id = "f7c2", _profession = "fisherman", child = true}
	def.do_custom(child, 0.1)
	assert(not child._villages_fisherman)
end

-- 8. #72: a working fisherman with no route in progress and qualifying water
-- nearby is sent toward the nearest surface-water tile; navigation.lua turns
-- that anchor into an actual shoreline stand. Both ponds must meet the 2x3
-- minimum size requirement for daily fishing (#259).
do
	local gopath_target
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 100
	-- Create two 2x3 ponds: one far away, one near
	water_sites = {{x = 12, y = 0, z = 0}, {x = 3, y = 0, z = 0}}
	for x = 11, 12 do
		for z = 0, 2 do
			place({x = x, y = 0, z = z}, "mcl_core:water_source")
		end
	end
	for x = 2, 3 do
		for z = 0, 2 do
			place({x = x, y = 0, z = z}, "mcl_core:water_source")
		end
	end
	local fisherman = {
		_id = "f8", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self, target)
			gopath_target = target
			self.state = "gowp"
			return true
		end,
	}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_target and fisherman._villages_fish_target.x == 3,
		"the nearest qualifying water tile must be chosen")
	assert(gopath_target and gopath_target.x == 3)
	timeofday, water_sites = 0, {}
end

-- 8a: review fix -- a water tile fully surrounded by more water (no possible
-- cardinal approach) is skipped in favor of a farther tile that actually has
-- a shore, instead of being picked by straight-line distance alone and then
-- retrying "no safe standing space" against the same doomed tile forever.
-- Both ponds must meet the 2x3 minimum size requirement (#259).
do
	local gopath_target
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 100
	-- Coordinates well outside every other test's placements in this file
	-- (place() writes into a shared, never-cleared node table), but still
	-- within FISH_SEARCH_RADIUS (32) of the villager's position below.
	-- Create a 3x3 mid_lake (fully surrounded with no dry approach)
	local mid_lake = {x = 25, y = 0, z = 0}
	place(mid_lake, "mcl_core:water_source")
	place({x = 26, y = 0, z = 0}, "mcl_core:water_source")
	place({x = 24, y = 0, z = 0}, "mcl_core:water_source")
	place({x = 25, y = 0, z = 1}, "mcl_core:water_source")
	place({x = 25, y = 0, z = -1}, "mcl_core:water_source")
	-- Create a 2x3 shore pond with a proper shore
	local shore = {x = 30, y = 0, z = 0}
	for x = 30, 31 do
		for z = 0, 2 do
			place({x = x, y = 0, z = z}, "mcl_core:water_source")
		end
	end
	water_sites = {mid_lake, shore}
	local fisherman = {
		_id = "f8a", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self, target)
			gopath_target = target
			self.state = "gowp"
			return true
		end,
	}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_target and fisherman._villages_fish_target.x == 30,
		"a tile with no dry cardinal neighbor must be skipped for one that has one")
	assert(gopath_target and gopath_target.x == 30)
	timeofday, water_sites = 0, {}
end

-- 8a2: review fix -- a merely non-liquid cardinal neighbor is not enough; a
-- solid wall right at the water's edge is dry but not open, so a water tile
-- boxed in by a two-high wall on all four sides (too tall to stand on top
-- of, unlike a single-block ledge -- see 8a3) must still be skipped for one
-- with an actual approachable (open and supported) neighbor. Both ponds must
-- meet the 2x3 minimum size requirement (#259).
do
	local gopath_target
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 100
	-- Within FISH_SEARCH_RADIUS (32) of the villager below, and outside
	-- every other test's placements in this file.
	-- Create a 2x3 walled lake and a 2x3 shore
	for x = 14, 15 do
		for z = 0, 2 do
			place({x = x, y = 0, z = z}, "mcl_core:water_source")
		end
	end
	-- Wall in the walled lake on all four cardinal sides
	for z = 0, 2 do
		place({x = 13, y = 0, z = z}, "mcl_core:stone")
		place({x = 13, y = 1, z = z}, "mcl_core:stone")
		place({x = 16, y = 0, z = z}, "mcl_core:stone")
		place({x = 16, y = 1, z = z}, "mcl_core:stone")
	end
	for x = 14, 15 do
		place({x = x, y = 0, z = 3}, "mcl_core:stone")
		place({x = x, y = 1, z = 3}, "mcl_core:stone")
		place({x = x, y = 0, z = -1}, "mcl_core:stone")
		place({x = x, y = 1, z = -1}, "mcl_core:stone")
	end
	-- Create a 2x3 shore pond
	for x = 19, 20 do
		for z = 0, 2 do
			place({x = x, y = 0, z = z}, "mcl_core:water_source")
		end
	end
	water_sites = {{x = 14, y = 0, z = 0}, {x = 19, y = 0, z = 0}}
	local fisherman = {
		_id = "f8a2", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self, target)
			gopath_target = target
			self.state = "gowp"
			return true
		end,
	}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_target and fisherman._villages_fish_target.x == 19,
		"a water tile walled in by solid (non-liquid but non-open) blocks must be skipped")
	assert(gopath_target and gopath_target.x == 19)
	timeofday, water_sites = 0, {}
end

-- 8a3: review fix -- a natural sandy shore commonly sits a block above the
-- water's own surface (the beach's walkable ground and the water meet at
-- the water's own y level, so the stand is on top of that ground, not
-- beside it): a water tile whose only dry neighbors are like this must
-- still be picked, not rejected for having nothing open at the water's own
-- height. Pond must meet the 2x3 minimum size requirement (#259).
do
	local gopath_target
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 100
	-- Within FISH_SEARCH_RADIUS (32) of the villager below, and outside
	-- every other test's placements in this file. Create a 2x3 beach pond.
	for x = 7, 8 do
		for z = 0, 2 do
			place({x = x, y = 0, z = z}, "mcl_core:water_source")
		end
	end
	water_sites = {{x = 7, y = 0, z = 0}}
	-- Sand right at the water's own height on cardinal neighbors of the left edge:
	-- not open (it is walkable ground, not air), so only standing on top of it --
	-- one block up -- is a valid approach.
	for _, sand in ipairs({{6, 0}, {6, 1}, {6, 2}}) do
		place({x = sand[1], y = 0, z = sand[2]}, "mcl_core:sand")
	end
	local fisherman = {
		_id = "f8a3", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self, target)
			gopath_target = target
			self.state = "gowp"
			return true
		end,
	}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_target and fisherman._villages_fish_target.x == 7,
		"a water tile with only a raised (sand-at-water-level) shore must still be picked")
	-- gopath is handed the water anchor itself here; navigation.lua's own
	-- approaches() (raised_ok, tested in tests/navigation.lua) is what turns
	-- it into the actual one-block-up stand.
	assert(gopath_target and gopath_target.x == 7)
	timeofday, water_sites = 0, {}
end

-- 8b: the vertical search is asymmetric, matching navigation.lua's
-- promotion search: a lake below the villager's own standing height is
-- common, water above is rare, so downward reach (6) is wider than upward
-- reach (2). Ponds must meet the 2x3 minimum size requirement (#259).
do
	local gopath_target
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 100
	-- Create 2x3 ponds at different heights
	local below = {x = 3, y = -6, z = 0}
	for x = 3, 4 do
		for z = 0, 2 do
			place({x = x, y = below.y, z = z}, "mcl_core:water_source")
		end
	end
	water_sites = {below}
	ground_levels[-7] = true
	local fisherman = {
		_id = "f8b", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self, target) gopath_target = target; self.state = "gowp"; return true end,
	}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_target and fisherman._villages_fish_target.y == -6,
		"a qualifying tile 6 below must be found")
	assert(gopath_target and gopath_target.y == -6)
	water_sites = {}

	local too_deep = {x = 3, y = -7, z = 0}
	for x = 3, 4 do
		for z = 0, 2 do
			place({x = x, y = too_deep.y, z = z}, "mcl_core:water_source")
		end
	end
	water_sites = {too_deep}
	local deep_fisherman = {
		_id = "f8c", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function() error("must not travel: no water within the downward reach") end,
	}
	def.do_custom(deep_fisherman, 0.1)
	assert(not deep_fisherman._villages_fish_target, "a tile 7 below must be outside the downward reach")
	water_sites = {}

	local above = {x = 3, y = 2, z = 0}
	for x = 3, 4 do
		for z = 0, 2 do
			place({x = x, y = above.y, z = z}, "mcl_core:water_source")
		end
	end
	water_sites = {above}
	ground_levels[1] = true
	local above_fisherman = {
		_id = "f8d", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self, target) gopath_target = target; self.state = "gowp"; return true end,
	}
	def.do_custom(above_fisherman, 0.1)
	assert(above_fisherman._villages_fish_target and above_fisherman._villages_fish_target.y == 2,
		"a qualifying tile 2 above must be found")
	water_sites = {}

	local too_high = {x = 3, y = 3, z = 0}
	for x = 3, 4 do
		for z = 0, 2 do
			place({x = x, y = too_high.y, z = z}, "mcl_core:water_source")
		end
	end
	water_sites = {too_high}
	local high_fisherman = {
		_id = "f8e", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function() error("must not travel: no water within the narrower upward reach") end,
	}
	def.do_custom(high_fisherman, 0.1)
	assert(not high_fisherman._villages_fish_target, "a tile 3 above must be outside the narrower upward reach")
	-- ground_levels is keyed only by y, applying to every (x, z) column, so
	-- these must not leak into later tests' own "is there air above this
	-- water" checks at y=1/-7 elsewhere.
	ground_levels[-7], ground_levels[1] = nil, nil
	timeofday, water_sites = 0, {}
end

-- 9. No qualifying water in range sets a retry cooldown instead of a target,
-- and the cooldown suppresses an immediate rescan.
do
	local gopath_called = false
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 200
	water_sites, water_scans = {}, 0
	local fisherman = {
		_id = "f9", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function() gopath_called = true; return true end,
	}
	def.do_custom(fisherman, 0.1)
	assert(not fisherman._villages_fish_target)
	assert(not gopath_called)
	assert(water_scans == 1)
	assert(fisherman._villages_fish_next and fisherman._villages_fish_next > now)
	def.do_custom(fisherman, 0.1)
	assert(water_scans == 1, "the retry cooldown must suppress an immediate rescan")
	timeofday = 0
end

-- 10. An already-selected fish target is left alone while its route is
-- still in progress.
do
	local gopath_called = false
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 300
	local fisherman = {
		_id = "f10", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		_villages_fish_target = {x = 9, y = 0, z = 0},
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function() gopath_called = true; return true end,
	}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_target.x == 9)
	assert(not gopath_called)
	timeofday = 0
end

-- 11. A fish route that failed and is past its retry time clears the stale
-- target so a fresh stand can be chosen on a later tick.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 400
	local fisherman = {
		_id = "f11", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		_villages_fish_target = {x = 9, y = 0, z = 0},
		_villages_fish_route = {status = "retry", retry_at = 300},
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self) self.state = "gowp"; return true end,
	}
	def.do_custom(fisherman, 0.1)
	assert(not fisherman._villages_fish_target)
	assert(not fisherman._villages_fish_route)
	timeofday = 0
end

-- 12. A villager already mid-route is not redirected to a fish target.
do
	local gopath_called = false
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 500
	water_sites = {{x = 3, y = 0, z = 0}}
	place({x = 3, y = 0, z = 0}, "mcl_core:water_source")
	local fisherman = {
		_id = "f12", _villages_fisherman = true, _profession = "fisherman", state = "gowp",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function() gopath_called = true; return true end,
	}
	def.do_custom(fisherman, 0.1)
	assert(not fisherman._villages_fish_target)
	assert(not gopath_called)
	timeofday, water_sites = 0, {}
end

-- 13. Review fix: a fish target must survive a failed gopath start so the
-- route's own retry backoff throttles re-attempts, instead of rescanning and
-- retrying every tick (a stand-occupied failure is common by design).
do
	local gopath_calls = 0
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 600
	water_sites = {{x = 3, y = 0, z = 0}}
	place({x = 3, y = 0, z = 0}, "mcl_core:water_source")
	local fisherman = {
		_id = "f13", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self)
			gopath_calls = gopath_calls + 1
			-- Mirrors navigation.lua's fail(): a rejected start always leaves a
			-- retry route with its own backoff.
			self._villages_fish_route = {status = "retry", retry_at = now + 30}
			return false
		end,
	}
	def.do_custom(fisherman, 0.1)
	assert(gopath_calls == 1)
	assert(fisherman._villages_fish_target and fisherman._villages_fish_target.x == 3,
		"a failed route must not drop its target immediately")

	def.do_custom(fisherman, 0.1)
	assert(gopath_calls == 1, "a pending retry must throttle re-attempts instead of firing every tick")

	now = now + 31
	def.do_custom(fisherman, 0.1)
	assert(not fisherman._villages_fish_target)
	assert(not fisherman._villages_fish_route)
	timeofday, water_sites = 0, {}
end

-- #73: arrival at the stand faces the water and starts a fishing session in
-- its "cast" phase. Pond must meet the 2x3 minimum size requirement (#259).
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 700
	local water = {x = 5, y = 0, z = 0}
	for x = 5, 6 do
		for z = 0, 2 do
			place({x = x, y = 0, z = z}, "mcl_core:water_source")
		end
	end
	place({x = 6, y = 1, z = 0}, "mcl_flowers:waterlily")
	local fisherman = {
		_id = "f14", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self, target, callback)
			-- Mirrors navigation.lua's arrival_callback: the route's target
			-- (the stand) is recorded before the callback runs.
			self._villages_fish_route = {status = "arrived", target = {x = 4, y = 0, z = 0}}
			return callback(self)
		end,
	}
	-- Go through the travel-trigger branch itself, so the target comes from
	-- nearest_water() just as it would on a real trip.
	water_sites = {water}
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_session and fisherman._villages_fish_session.phase == "cast")
	assert(fisherman._villages_fish_session.phase_ends_at == now + 2)
	assert(fisherman._yaw, "arrival must face the water via the mob's own set_yaw")
	assert(fisherman._villages_fish_rod, "arrival must attach a held fishing rod (#87)")
	assert(fisherman._villages_fish_rod.attach.parent == fisherman.object,
		"the rod must attach to the fisherman's own object")
	assert(fisherman._villages_fish_rod.attach.bone == "arm")
	timeofday, water_sites = 0, {}
end

-- #73: a completed cast/wait/reel cycle spawns and removes a bobber once,
-- and unlocks a locked trade at or below the current tier while leaving a
-- higher tier alone. Pond must meet the 2x3 minimum size requirement (#259).
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 800
	local water = {x = 5, y = 0, z = 0}
	for x = 5, 6 do
		for z = 0, 2 do
			place({x = x, y = 0, z = z}, "mcl_core:water_source")
		end
	end
	local trades = {
		affordable = {tier = 1, locked = true, trade_counter = 5},
		expensive = {tier = 2, locked = true, trade_counter = 1},
	}
	local fisherman = {
		_id = "f15", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		_villages_fish_target = water, _max_trade_tier = 1,
		_trades = minetest.serialize(trades),
		_villages_fish_session = {phase = "cast", phase_ends_at = now + 2},
		object = {get_pos = function() return {x = 4, y = 0, z = 0} end, set_velocity = function() end},
	}
	spawned_bobbers = {}

	now = now + 2
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_session.phase == "wait")
	assert(fisherman._villages_fish_bobber, "the cast/wait transition must spawn a bobber")
	assert(#spawned_bobbers == 1)
	assert(spawned_bobbers[1].pos.x == water.x and spawned_bobbers[1].pos.z == water.z,
		"the bobber must stay on its exposed anchor when the extra reach would land under a lily pad")
	-- #227: the sprite (16 px, centred, float rows 2-13 of the png) rests on
	-- the surface of the source at water.y (top at +0.5): centre above it, the
	-- stem's foot (6 px down) under it, the head clear of it by a little.
	local bobber_y = spawned_bobbers[1].pos.y
	local px = 0.3 / 16
	assert(bobber_y > water.y + 0.5 and bobber_y < water.y + 0.5 + 0.2,
		"the bobber must float slightly above the surface, got " .. bobber_y)
	assert(bobber_y - 6 * px < water.y + 0.5, "the stem must reach into the water")
	assert(bobber_y + 6 * px > water.y + 0.5 + 0.05, "the float must show above the water")

	now = fisherman._villages_fish_session.phase_ends_at
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_session.phase == "reel")
	assert(fisherman._villages_fish_bobber, "the bobber stays out through the reel phase")

	now = fisherman._villages_fish_session.phase_ends_at
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_session.phase == "cast", "a completed cycle returns to casting")
	assert(not fisherman._villages_fish_bobber, "the bobber is removed once the cycle completes")
	assert(spawned_bobbers[1].removed)

	local restocked = minetest.deserialize(fisherman._trades)
	assert(not restocked.affordable.locked, "a trade at or below the current tier must unlock")
	assert(restocked.affordable.trade_counter == 0)
	assert(restocked.expensive.locked, "a trade above the current tier must stay locked")
	timeofday = 0
end

-- #73 review: mcl_mobs/api.lua only calls do_states() -- whose
-- do_states_stand unconditionally turns a standing villager toward a nearby
-- player or a random direction, not gated by order the way its walk roll is
-- -- when do_custom does not return false (api.lua:403-404), the same way
-- the sleep pose already suppresses it. do_custom must return false while a
-- session continues, or hold_still's own facing/state pin is undone again
-- before the tick ever renders.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 900
	local water = {x = 5, y = 0, z = 0}
	place(water, "mcl_core:water_source")
	local fisherman = {
		_id = "f_suppress", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		_villages_fish_target = water,
		_villages_fish_route = {status = "arrived", target = {x = 4, y = 0, z = 0}},
		_villages_fish_session = {phase = "wait", phase_ends_at = now + 8},
		object = {get_pos = function() return {x = 4, y = 0, z = 0} end, set_velocity = function() end},
	}
	assert(def.do_custom(fisherman, 0.1) == false,
		"do_custom must return false while a session continues, to suppress do_states")
	timeofday = 0
end

-- #73 review: ending a session must not stomp a bed/follow action
-- navigation's own do_custom (already run this tick, above) just started
-- the moment the ending condition itself flipped -- e.g. work time ending
-- starts a bed trip in the very same tick the fishing session notices work
-- has ended.
do
	local def = new_def(function(self)
		-- Mirrors navigation.lua starting a bed trip the instant work ends:
		-- state/order change before this file's own code gets a say.
		self.state = "gowp"
		self.order = "sleep"
		self._villages_bed_route = {status = "travelling"}
	end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.9, 1000 -- outside every is_work_time() window
	local water = {x = 5, y = 0, z = 0}
	place(water, "mcl_core:water_source")
	local fisherman = {
		_id = "f_no_stomp", _villages_fisherman = true, _profession = "fisherman",
		state = "stand", order = "wander",
		_villages_fish_target = water,
		_villages_fish_route = {status = "arrived", target = {x = 4, y = 0, z = 0}},
		_villages_fish_session = {phase = "wait", phase_ends_at = now + 8, previous_order = "wander"},
		object = {get_pos = function() return {x = 4, y = 0, z = 0} end, set_velocity = function() end},
	}
	def.do_custom(fisherman, 0.1)
	assert(fisherman.state == "gowp",
		"ending a session must not reset a state navigation's own do_custom just set this tick")
	assert(fisherman.order == "sleep",
		"ending a session must not restore a stale prior order over one just set this tick")
	assert(fisherman._villages_bed_route.status == "travelling",
		"a bed route just started this tick must not be left orphaned")
	assert(not fisherman._villages_fish_session)
	timeofday = 0
end

-- #73 review: nothing but the session re-pinning state each tick stood
-- between a fisherman and vanilla's do_states_stand, which switches a
-- standing villager to "walk" once a second unless self.order is "stand",
-- "sleep", or "work" (movement.lua:685) -- so the villager could wander off
-- mid-session while the bobber stayed behind at the water.
do
	local def = new_def(function(self)
		-- Mirrors do_states_stand's own order check: only those three orders
		-- keep a standing villager from being sent walking. This runs before
		-- this file's own fishing code gets a say, exactly like vanilla's.
		if self.order ~= "stand" and self.order ~= "sleep" and self.order ~= "work" then
			self.state = "walk"
			self.object:set_velocity({x = 1, y = 0, z = 0})
		end
	end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 1200
	local water = {x = 5, y = 0, z = 0}
	place(water, "mcl_core:water_source")
	local velocity_calls = {}
	local fisherman = {
		_id = "f21", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		order = "wander", -- some pre-existing order, to also check it is restored on exit
		_villages_fish_target = water,
		_villages_fish_session = {phase = "wait", phase_ends_at = now + 8, previous_order = "wander"},
		object = {
			get_pos = function() return {x = 4, y = 0, z = 0} end,
			set_velocity = function(_, v) table.insert(velocity_calls, v) end,
		},
	}
	def.do_custom(fisherman, 0.1)
	assert(fisherman.state == "stand", "the session must undo vanilla's own walk switch every tick")
	assert(fisherman.order == "stand")
	assert(#velocity_calls >= 1 and velocity_calls[#velocity_calls].x == 0,
		"a walk started this same tick must be zeroed back out")

	-- Ending the session must restore whatever order the villager held
	-- before the session pinned it, not leave it stuck on "stand".
	fisherman.following = true
	def.do_custom(fisherman, 0.1)
	assert(not fisherman._villages_fish_session)
	assert(fisherman.order == "wander", "ending a session must restore the villager's prior order")
	timeofday = 0
end

-- Review fix: do_states_stand's "look at a nearby player, or turn randomly"
-- is not gated by order at all (only the walk roll is), so a fisherman
-- could be turned away from the water on any tick even with the walk fix
-- above in place. Facing must be re-derived from the route's own recorded
-- stand every tick, not just once on arrival.
do
	local def = new_def(function(self)
		-- Mirrors do_states_stand's unconditional turn: it runs regardless
		-- of self.order, unlike the walk roll.
		self._yaw = -1
	end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 1300
	local water = {x = 5, y = 0, z = 0}
	local stand = {x = 4, y = 0, z = 0}
	place(water, "mcl_core:water_source")
	local fisherman = {
		_id = "f22", _villages_fisherman = true, _profession = "fisherman", state = "stand", order = "stand",
		_villages_fish_target = water,
		_villages_fish_route = {status = "arrived", target = stand},
		_villages_fish_session = {phase = "wait", phase_ends_at = now + 8, previous_order = nil},
		object = {get_pos = function() return stand end, set_velocity = function() end},
	}
	def.do_custom(fisherman, 0.1)
	-- atan2(1, 0) is exactly pi/2; avoid math.atan(1, 0) here, since Lua 5.1
	-- silently ignores atan's second argument and would compute atan(1)
	-- (pi/4) instead, unlike the mock above which prefers math.atan2 when
	-- available, matching production's own compatibility fallback.
	local expected_yaw = -(math.pi / 2) -- water is due +x of the stand (dx = 1, dz = 0)
	assert(math.abs(fisherman._yaw - expected_yaw) < 1e-9,
		"a turn started this same tick must be corrected back to face the water")
	timeofday = 0
end

-- #73: following ends the session, removes the bobber, and drops the target
-- and route so a fresh spot is chosen once fishing resumes.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 900
	local water = {x = 5, y = 0, z = 0}
	place(water, "mcl_core:water_source")
	spawned_bobbers = {}
	local bobber = minetest.add_entity(water, "living_villages:bobber")
	local fisherman = {
		_id = "f16", _villages_fisherman = true, _profession = "fisherman", state = "stand", following = true,
		_villages_fish_target = water, _villages_fish_route = {status = "arrived"},
		_villages_fish_session = {phase = "wait", phase_ends_at = now + 8},
		_villages_fish_bobber = bobber,
		object = {get_pos = function() return {x = 4, y = 0, z = 0} end, set_velocity = function() end},
	}
	def.do_custom(fisherman, 0.1)
	assert(not fisherman._villages_fish_session)
	assert(not fisherman._villages_fish_target)
	assert(not fisherman._villages_fish_route)
	assert(bobber.removed)
	timeofday = 0
end

-- #73: the session ends when work time ends, which also covers nightfall
-- and thunder since neither is ever inside an is_work_time() window.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	local water = {x = 5, y = 0, z = 0}
	place(water, "mcl_core:water_source")
	spawned_bobbers = {}
	local bobber = minetest.add_entity(water, "living_villages:bobber")
	timeofday, now = 0.8, 1000
	local fisherman = {
		_id = "f17", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		_villages_fish_target = water,
		_villages_fish_session = {phase = "wait", phase_ends_at = now + 8},
		_villages_fish_bobber = bobber,
		object = {get_pos = function() return {x = 4, y = 0, z = 0} end, set_velocity = function() end},
	}
	def.do_custom(fisherman, 0.1)
	assert(not fisherman._villages_fish_session)
	assert(bobber.removed)
	timeofday = 0
end

-- #73: the session ends when the water it anchored on stops qualifying.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 1100
	local water = {x = 5, y = 0, z = 0}
	place(water, "mcl_core:stone")
	spawned_bobbers = {}
	local bobber = minetest.add_entity(water, "living_villages:bobber")
	local fisherman = {
		_id = "f18", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		_villages_fish_target = water,
		_villages_fish_session = {phase = "wait", phase_ends_at = now + 8},
		_villages_fish_bobber = bobber,
		object = {get_pos = function() return {x = 4, y = 0, z = 0} end, set_velocity = function() end},
	}
	def.do_custom(fisherman, 0.1)
	assert(not fisherman._villages_fish_session)
	assert(bobber.removed)
	timeofday = 0
end

-- #73: unloading mid-session removes the bobber even though do_custom never
-- runs again for this villager (it may sit in a different, still-loaded
-- mapblock a couple of nodes out over the water).
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	spawned_bobbers = {}
	local bobber = minetest.add_entity({x = 5, y = 0, z = 0}, "living_villages:bobber")
	local fisherman = {
		_id = "f19", _villages_fisherman = true,
		_villages_fish_session = {phase = "wait", phase_ends_at = 9999},
		_villages_fish_bobber = bobber,
	}
	def.on_deactivate(fisherman, false)
	assert(bobber.removed)

	-- No session in progress: deactivation must not touch an unrelated object.
	local other_bobber = minetest.add_entity({x = 6, y = 0, z = 0}, "living_villages:bobber")
	local idle_fisherman = {_id = "f19b", _villages_fisherman = true, _villages_fish_bobber = other_bobber}
	def.on_deactivate(idle_fisherman, false)
	assert(not other_bobber.removed)
end

-- #73: a reload drops a stale session and bobber reference rather than
-- resuming a cycle with no visible bobber (the bobber itself, an ObjectRef,
-- never survives get_staticdata's copy in the first place).
do
	local def = new_def()
	dofile("fisherman.lua")(def)
	local fisherman = {
		_profession = "fisherman",
		_villages_fish_session = {phase = "wait", phase_ends_at = 9999},
		_villages_fish_bobber = {stale = true},
	}
	def.on_activate(fisherman, "", 0.1)
	assert(not fisherman._villages_fish_session)
	assert(not fisherman._villages_fish_bobber)
end

-- #87: ending a session (here, via the water target no longer qualifying)
-- removes the attached rod along with the bobber.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 1400
	local water = {x = 5, y = 0, z = 0}
	place(water, "mcl_core:stone")
	local rod = minetest.add_entity({x = 4, y = 0, z = 0}, "living_villages:fishing_rod")
	local fisherman = {
		_id = "f23", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		_villages_fish_target = water,
		_villages_fish_session = {phase = "wait", phase_ends_at = now + 8},
		_villages_fish_rod = rod,
		object = {get_pos = function() return {x = 4, y = 0, z = 0} end, set_velocity = function() end},
	}
	def.do_custom(fisherman, 0.1)
	assert(not fisherman._villages_fish_session)
	assert(rod.removed, "ending a session must remove the attached rod")
	timeofday = 0
end

-- #87: unloading mid-session removes the rod too, mirroring the bobber's own
-- on_deactivate handling.
do
	local def = new_def()
	dofile("fisherman.lua")(def)
	local rod = minetest.add_entity({x = 5, y = 0, z = 0}, "living_villages:fishing_rod")
	local fisherman = {
		_id = "f24", _villages_fisherman = true,
		_villages_fish_session = {phase = "wait", phase_ends_at = 9999},
		_villages_fish_rod = rod,
	}
	def.on_deactivate(fisherman, false)
	assert(rod.removed)

	-- No session in progress: deactivation must not touch an unrelated object.
	local other_rod = minetest.add_entity({x = 6, y = 0, z = 0}, "living_villages:fishing_rod")
	local idle_fisherman = {_id = "f24b", _villages_fisherman = true, _villages_fish_rod = other_rod}
	def.on_deactivate(idle_fisherman, false)
	assert(not other_rod.removed)
end

-- #87: a reload drops a stale rod reference the same way it already drops a
-- stale bobber one -- the ObjectRef would not survive get_staticdata's copy.
do
	local def = new_def()
	dofile("fisherman.lua")(def)
	local fisherman = {
		_profession = "fisherman",
		_villages_fish_session = {phase = "wait", phase_ends_at = 9999},
		_villages_fish_rod = {stale = true},
	}
	def.on_activate(fisherman, "", 0.1)
	assert(not fisherman._villages_fish_rod)
end

-- #87: with mcl_fishing not enabled (its item never registered), arrival
-- still starts the session normally, just without a rod -- the optional
-- dependency degrading gracefully instead of attaching a wielditem entity
-- for an item that does not exist.
do
	local def = new_def(function() end)
	dofile("fisherman.lua")(def)
	timeofday, now = 0.4, 1500
	local water = {x = 5, y = 0, z = 0}
	minetest.registered_items["mcl_fishing:fishing_rod"] = nil
	local fisherman = {
		_id = "f25", _villages_fisherman = true, _profession = "fisherman", state = "stand",
		object = {get_pos = function() return {x = 0, y = 0, z = 0} end, set_velocity = function() end},
		gopath = function(self, target, callback)
			self._villages_fish_route = {status = "arrived", target = {x = 4, y = 0, z = 0}}
			return callback(self)
		end,
	}
	water_sites = {water}
	place(water, "mcl_core:water_source")
	def.do_custom(fisherman, 0.1)
	assert(fisherman._villages_fish_session and fisherman._villages_fish_session.phase == "cast",
		"a missing optional mcl_fishing dependency must not block the fishing session itself")
	assert(not fisherman._villages_fish_rod, "no rod entity must be spawned without mcl_fishing:fishing_rod")
	minetest.registered_items["mcl_fishing:fishing_rod"] = {}
	timeofday, water_sites = 0, {}
end

print("fisherman.lua: ok")
