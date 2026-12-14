-- Run with lua5.1 tests/village_records.lua
local function copy(value)
	if type(value) ~= "table" then return value end
	local result = {}
	for k, v in pairs(value) do result[k] = copy(v) end
	return result
end
local data = {}
local storage = {
	get_string = function(_, key) return data[key] or "" end,
	set_string = function(_, key, value) data[key] = copy(value) end,
}
local nodes = {}
local function at(p) return p.x .. "," .. p.y .. "," .. p.z end
fixtures = {
	tower = {size = {x = 3, y = 2, z = 2}, data = {}},
	house = {size = {x = 2, y = 3, z = 4}, data = {}},
}
for i = 1, 12 do fixtures.tower.data[i] = {name = "air"} end
fixtures.tower.data[2] = {name = "mcl_bells:bell"} -- (1,0,0), off-center
minetest = {
	serialize = copy, deserialize = copy,
	serialize_schematic = function(name) return "local schematic = fixtures." .. name end,
	get_node_or_nil = function(p) return nodes[at(p)] end,
}
local pending, original_callbacks = {}, 0
local structures = {place_schematic = function(pos, schem, rotation, replacements, force, flags, callback)
	pending[#pending + 1] = {pos = copy(pos), callback = callback}
	return true
end}
local settlement = {schematic_table = {
	{name = "belltower", mts = "tower", hheight = 4},
	{name = "house", mts = "house", hheight = 3},
}}
settlement.place_schematics = function(plan)
	for _, b in ipairs(plan) do
		structures.place_schematic(b.pos, b.name, b.rotat, nil, true, nil, function() original_callbacks = original_callbacks + 1 end)
	end
end
local mod = dofile("village_records.lua")
local api = mod.install(settlement, structures, storage)
local raw_place = structures.place_schematic
local broken = {schematic_table = settlement.schematic_table, place_schematics = function() error("placement failed") end}
mod.install(broken, structures, storage)
local ok = pcall(broken.place_schematics, {
	{name = "belltower", pos = {x = 0, y = 0, z = 0}, rotat = "0"},
})
assert(not ok and structures.place_schematic == raw_place, "placement errors restore the original structure function")
local function plan(x, rotation)
	return {
		{name = "belltower", pos = {x = x, y = 10, z = 0}, rotat = rotation or "90"},
		{name = "house", pos = {x = x + 10, y = 12, z = 5}, rotat = "90"},
	}
end
local function finish_tower(index, bell)
	nodes[at(bell)] = {name = "mcl_bells:bell"}
	pending[index].callback()
end
settlement.place_schematics(plan(255))
assert(#pending == 2 and api.get("v1:255,10,0") == nil, "placement request is not publication")
local none = api.nearby({x = 255, y = 10, z = 0}, 20, 10)
assert(#none.records == 0 and not none.truncated)
pending[1].callback()
assert(not api.get("v1:255,10,0"), "missing bell does not publish")
finish_tower(1, {x = 255, y = 10, z = 1})
local record = assert(api.get("v1:255,10,0"))
assert(record.revision == 1 and record.bell.x == 255 and record.bell.z == 1)
assert(record.buildings[2].bounds.minp.y == -8 and record.buildings[2].bounds.maxp.x == 268
	and record.buildings[2].bounds.maxp.z == 6 and record.buildings[2].bounds.maxp.y == 21, "rotated bounds and clearance")
assert(record.extent.minp.x < record.buildings[1].bounds.minp.x, "extent differs from exclusions")
assert(original_callbacks == 2 and #pending == 2, "original callbacks run; house remains pending")
record.bell.x = -100
assert(api.get("v1:255,10,0").bell.x == 255, "callers cannot mutate stored records")
local near = api.nearby({x = 256, y = 0, z = 1}, 1, 1)
assert(#near.records == 1 and not near.truncated, "query crosses a bucket boundary")
assert(api.nearby({x = math.huge, y = 0, z = 0}, 1, 1) == nil)
assert(api.nearby({x = 0, y = 0, z = 0}, 513, 1) == nil)
settlement.place_schematics(plan(255))
finish_tower(3, {x = 255, y = 10, z = 1})
assert(api.get("v1:255,10,0").revision == 1, "repeat registration preserves revision")
local changed = plan(255)
changed[2].pos.x = changed[2].pos.x + 1
settlement.place_schematics(changed)
finish_tower(5, {x = 255, y = 10, z = 1})
assert(api.get("v1:255,10,0").revision == 2, "changed record advances revision")
local restart = mod.install(nil, nil, storage)
assert(restart.get("v1:255,10,0").revision == 2, "storage survives reinstallation")
settlement.place_schematics(plan(257))
finish_tower(7, {x = 257, y = 10, z = 1})
near = restart.nearby({x = 256, y = 0, z = 1}, 10, 1)
assert(#near.records == 1 and near.truncated, "result limit reports truncation")
local crossing = plan(255, "0")
crossing[1].pos.y = 11
settlement.place_schematics(crossing)
finish_tower(#pending - 1, {x = 256, y = 11, z = 0})
near = api.nearby({x = 256, y = 0, z = 0}, 0, 5)
assert(#near.records == 1 and near.records[1].id == "v1:255,11,0", "index uses bell across bucket boundary")
for i, rotation in ipairs({"0", "90", "180", "270"}) do
	local x = 1000 + i * 20
	settlement.place_schematics(plan(x, rotation))
	local offset = {{1, 0}, {0, 1}, {1, 1}, {1, 1}}
	-- For a 3x2 schematic, rotating (1,0) gives these four cells.
	local index = #pending - 1
	finish_tower(index, {x = x + offset[i][1], y = 10, z = offset[i][2]})
	assert(api.get(("v1:%d,10,0"):format(x)), "tower rotation " .. rotation)
end
for i = 1, 129 do
	local p = plan(2100, "0")
	p[1].pos.y = 10 + i
	settlement.place_schematics(p)
	finish_tower(#pending - 1, {x = 2101, y = 10 + i, z = 0})
end
local overflow = api.nearby({x = 2101, y = 10, z = 0}, 0, 1)
assert(overflow.truncated, "full spatial bucket reports incomplete results")
assert(api.get("v1:2100,139,0"), "lookup retains records outside the bucket cap")
print("village_records: ok")
