-- Destination records for other mods (#341). A bell placement publishes the
-- plan; other building placement callbacks may still be pending.
local core = minetest
local M = {}
local CELL, BUCKET_CAP, MAX_RADIUS, MAX_RESULTS, MAX_BUILDINGS = 256, 128, 512, 50, 64

local function finite(n)
	return type(n) == "number" and n == n and n > -math.huge and n < math.huge
end

local function point(p)
	return type(p) == "table" and finite(p.x) and finite(p.y) and finite(p.z)
		and math.abs(p.x) <= 31000 and math.abs(p.y) <= 31000 and math.abs(p.z) <= 31000
end

local function key(pos)
	return math.floor(pos.x / CELL) .. "," .. math.floor(pos.z / CELL)
end

local function read(storage, keyname)
	local value = storage:get_string(keyname)
	return value ~= "" and core.deserialize(value) or nil
end

local function write(storage, keyname, value)
	storage:set_string(keyname, core.serialize(value))
end

local function id_at(p)
	return ("v1:%d,%d,%d"):format(p.x, p.y, p.z)
end

local function schematic(mts)
	local ok, result = pcall(function()
		local text = core.serialize_schematic(mts, "lua", {lua_use_comments = false, lua_num_indent_spaces = 0})
		return loadstring(text .. " return schematic")()
	end)
	if ok and type(result) == "table" and type(result.size) == "table" then return result end
end

local function rotate(x, z, size, rotation)
	local w, d = size.x, size.z
	for _ = 1, rotation / 90 do x, z, w, d = z, w - 1 - x, d, w end
	return x, z, w, d
end

-- Capture dimensions before the per-building schematic variants are installed.
local function make_record(plan, definitions)
	if type(plan) ~= "table" or #plan == 0 or #plan > MAX_BUILDINGS then return nil end
	local by_name = {}
	for _, def in ipairs(definitions or {}) do by_name[def.name] = def end
	local record = {buildings = {}}
	local bell_count = 0
	for _, b in ipairs(plan) do
		local def = by_name[b.name]
		local s = def and schematic(def.mts)
		local rot = tonumber(b.rotat)
		if not point(b.pos) or b.pos.x % 1 ~= 0 or b.pos.y % 1 ~= 0 or b.pos.z % 1 ~= 0
				or not s or not s.data or not rot or (rot ~= 0 and rot ~= 90 and rot ~= 180 and rot ~= 270)
				or not point(s.size) or s.size.x < 1 or s.size.y < 1 or s.size.z < 1 then return nil end
		local _, _, width, depth = rotate(0, 0, s.size, rot)
		local bounds = {minp = {x = b.pos.x, y = b.pos.y - 20, z = b.pos.z},
			maxp = {x = b.pos.x + width - 1, y = b.pos.y + math.max(s.size.y - 1, (def.hheight or s.size.y) * 3), z = b.pos.z + depth - 1}}
		record.buildings[#record.buildings + 1] = {name = b.name, bounds = bounds}
		if not record.extent then
			record.extent = {minp = {x = bounds.minp.x, y = bounds.minp.y, z = bounds.minp.z},
				maxp = {x = bounds.maxp.x, y = bounds.maxp.y, z = bounds.maxp.z}}
		else
			for _, axis in ipairs({"x", "y", "z"}) do
				record.extent.minp[axis] = math.min(record.extent.minp[axis], bounds.minp[axis])
				record.extent.maxp[axis] = math.max(record.extent.maxp[axis], bounds.maxp[axis])
			end
		end
		if b.name == "belltower" then
			bell_count = bell_count + 1
			record.id = id_at(b.pos)
			record.tower_origin = {x = b.pos.x, y = b.pos.y, z = b.pos.z}
			for i, cell in ipairs(s.data) do
				if cell.name == "mcl_bells:bell" then
					if record.bell then return nil end
					local x = (i - 1) % s.size.x
					local y = math.floor((i - 1) / s.size.x) % s.size.y
					local z = math.floor((i - 1) / (s.size.x * s.size.y))
					x, z = rotate(x, z, s.size, rot)
					record.bell = {x = b.pos.x + x, y = b.pos.y + y, z = b.pos.z + z}
				end
			end
		end
	end
	if bell_count ~= 1 or not record.bell then return nil end
	-- Extent is a broad search area, not an exclusion zone.
	for _, axis in ipairs({"x", "z"}) do
		record.extent.minp[axis] = record.extent.minp[axis] - 10
		record.extent.maxp[axis] = record.extent.maxp[axis] + 10
	end
	return record
end

local function signature(r)
	local values = {r.id}
	local function add(p) values[#values + 1] = p.x .. "," .. p.y .. "," .. p.z end
	add(r.bell)
	add(r.tower_origin)
	add(r.extent.minp)
	add(r.extent.maxp)
	for _, b in ipairs(r.buildings) do values[#values + 1] = b.name; add(b.bounds.minp); add(b.bounds.maxp) end
	return table.concat(values, "|")
end

local function pack(...)
	return {n = select("#", ...), ...}
end

function M.install(settlement, structures, storage)
	local api = {version = 1, max_radius = MAX_RADIUS, max_results = MAX_RESULTS}
	function api.get(id)
		if type(id) ~= "string" or #id > 80 then return nil end
		return read(storage, "record:" .. id)
	end
	local function publish(record)
		local old = api.get(record.id)
		record.revision = old and old.revision or 0
		if not old or signature(old) ~= signature(record) then record.revision = record.revision + 1 end
		if old and key(old.bell) ~= key(record.bell) then
			local old_key = "bucket:" .. key(old.bell)
			local bucket = read(storage, old_key)
			if bucket then
				for i = #bucket.ids, 1, -1 do if bucket.ids[i] == record.id then table.remove(bucket.ids, i) end end
				write(storage, old_key, bucket)
			end
		end
		write(storage, "record:" .. record.id, record)
		local bucket_key = "bucket:" .. key(record.bell)
		local bucket = read(storage, bucket_key) or {ids = {}}
		for _, id in ipairs(bucket.ids) do if id == record.id then return end end
		if #bucket.ids < BUCKET_CAP then bucket.ids[#bucket.ids + 1] = record.id else bucket.overflow = true end
		write(storage, bucket_key, bucket)
	end
	function api.nearby(pos, radius, limit)
		if not point(pos) or not finite(radius) or radius < 0 or radius > MAX_RADIUS
				or not finite(limit) or limit < 1 or limit > MAX_RESULTS or limit ~= math.floor(limit) then
			return nil, "invalid query"
		end
		local found, truncated = {}, false
		-- Buckets are keyed by the actual bell, not the schematic origin.
		local minx, maxx = math.floor((pos.x - radius) / CELL), math.floor((pos.x + radius) / CELL)
		local minz, maxz = math.floor((pos.z - radius) / CELL), math.floor((pos.z + radius) / CELL)
		for x = minx, maxx do for z = minz, maxz do
			local bucket = read(storage, "bucket:" .. x .. "," .. z)
			if bucket then
				if bucket.overflow then truncated = true end
				for _, id in ipairs(bucket.ids) do
					local r = api.get(id)
					if r then
						local dx, dz = r.bell.x - pos.x, r.bell.z - pos.z
						local distance = dx * dx + dz * dz
						if distance <= radius * radius then found[#found + 1] = {record = r, distance = distance} end
					end
				end
			end
		end end
		table.sort(found, function(a, b) return a.distance == b.distance and a.record.id < b.record.id or a.distance < b.distance end)
		local result = {}
		for i = 1, math.min(limit, #found) do result[i] = found[i].record end
		return {records = result, truncated = truncated or #found > limit}
	end
	if type(settlement) ~= "table" or type(settlement.place_schematics) ~= "function"
			or type(structures) ~= "table" or type(structures.place_schematic) ~= "function" then return api end
	local original = settlement.place_schematics
	settlement.place_schematics = function(plan, ...)
		local record = make_record(plan, settlement.schematic_table)
		if not record then return original(plan, ...) end
		local place = structures.place_schematic
		structures.place_schematic = function(pos, schem, rotation, replacements, force, flags, callback, pr, param)
			if point(pos) and pos.x == record.tower_origin.x and pos.y == record.tower_origin.y and pos.z == record.tower_origin.z then
				local function after(...)
					if callback then callback(...) end
					local node = core.get_node_or_nil(record.bell)
					if node and node.name == "mcl_bells:bell" then publish(record) end
				end
				return place(pos, schem, rotation, replacements, force, flags, after, pr, param)
			end
			return place(pos, schem, rotation, replacements, force, flags, callback, pr, param)
		end
		local result = pack(pcall(original, plan, ...))
		structures.place_schematic = place
		if not result[1] then error(result[2]) end
		return unpack(result, 2, result.n)
	end
	return api
end

return M
