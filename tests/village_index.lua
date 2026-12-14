-- Run with: lua tests/village_index.lua
local stored, logs = "", {}
local function vec(x, y, z) return {x = x, y = y, z = z} end
vector = {
	new = function(p) return vec(p.x, p.y, p.z) end,
	offset = function(p, x, y, z) return vec(p.x + x, p.y + y, p.z + z) end,
	distance = function(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end,
}
local command
local player_pos = vec(0, 0, 0)
local player = {get_pos = function() return player_pos end, set_pos = function(_, p) player_pos = p end}
minetest = {
	get_mod_storage = function()
		return {get_string = function() return stored end, set_string = function(_, _, v) stored = v end}
	end,
	serialize = function(v) return v end,
	deserialize = function(v) return v ~= "" and v or nil end,
	pos_to_string = function(p) return ("(%d,%d,%d)"):format(p.x, p.y, p.z) end,
	log = function(_, m) table.insert(logs, m) end,
	register_chatcommand = function(name, def) assert(name == "living_villages_goto"); command = def end,
	get_player_by_name = function() return player end,
	get_mapgen_setting = function(name)
		return ({seed = "1653956509573478210", chunksize = "5"})[name]
	end,
	get_spawn_level = function() return 10 end,
}
local placed = 0
settlements = {place_schematics = function() placed = placed + 1 end}
local index = dofile("village_index.lua")

-- Village chunks VoxeLibre actually tried in a real world ("World 4",
-- seed 1653956509573478210), read from the mcl_villages:structblock markers
-- it leaves at each tried chunk's minp.
local seed = index.low32("1653956509573478210")
assert(seed == 3004331842, "low 32 bits of the seed")
local tried = {
	{-1872, 48, 208}, {-992, 128, -272}, {-992, 208, 208}, {-672, 128, 208}, {-592, 48, 368},
	{-352, 208, -592}, {-352, 208, -272}, {-272, 128, -512}, {-272, 128, -352}, {-192, 128, 128},
	{-112, 208, -512}, {208, 48, -832},
}
for _, c in ipairs(tried) do
	local minp = vec(c[1], c[2], c[3])
	assert(index.blockseed(minp, seed) % 77 == 17, "predicts " .. minetest.pos_to_string(minp))
	assert(index.chunk_origin(c[1] + 40, 80) == c[1] and index.chunk_origin(c[3] + 79, 80) == c[3])
end
local misses = 0
for x = -5, 5 do
	if index.blockseed(vec(-32 + 80 * x, -32, -32), seed) % 77 ~= 17 then misses = misses + 1 end
end
assert(misses >= 9, "most chunks are not village sites")

-- With nothing recorded, the command goes to the nearest predicted site and
-- then moves on to the next one.
local ok, message = command.func("p", "")
assert(ok and message:find("predicted village site"), message)
local first = vec(player_pos.x, player_pos.y, player_pos.z)
assert(first.y == 50, "lands above the estimated ground")
player_pos = vec(0, 0, 0)
ok, message = command.func("p", "")
assert(ok and (player_pos.x ~= first.x or player_pos.z ~= first.z), "a visited site is not offered again")
local site = index.predicted_sites(vec(0, 0, 0), seed, {}, 1)[1]
assert(site and index.blockseed(site.minp, seed) % 77 == 17)
player_pos = vec(0, 0, 0)

settlements.place_schematics({{name = "belltower", pos = vec(100, 5, 0)}, {name = "small_house", pos = vec(110, 5, 0)}})
settlements.place_schematics({{name = "belltower", pos = vec(500, 7, 0)}, {name = "tavern", pos = vec(510, 7, 4)}})
assert(placed == 2, "the original placement still runs")
assert(logs[1]:find("no tavern") and logs[2]:find("tavern at %(510,7,4%)"))
settlements.place_schematics({{name = "belltower", pos = vec(100, 5, 0)}, {name = "tavern", pos = vec(110, 5, 0)}})
assert(#stored == 2 and stored[1].tavern.x == 110, "repeat placement updates the existing village")

ok, message = command.func("p", "")
assert(ok and player_pos.x == 116 and player_pos.y == 17 and player_pos.z == 5, message)
player_pos = vec(0, 0, 0)
ok = command.func("p", "any")
assert(ok and player_pos.x == 100 and player_pos.y == 17, "any picks the nearest village, tavern or not")
player_pos = vec(0, 0, 0)
ok, message = command.func("p", "new")
assert(ok and message:find("predicted"), "new skips known taverns")

print("village_index.lua: ok")
