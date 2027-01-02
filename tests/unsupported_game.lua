-- Living Villages turns itself off on Mineclonia, before it touches anything (#357).
-- Run from the repository root: lua tests/unsupported_game.lua
local CONTINUED = "init.lua went on loading"

-- Loads init.lua with only the game check's own calls stubbed. Returns whether it
-- went past the check, and what it logged.
local function load_init(info)
	local logged = {}
	minetest = {
		get_game_info = info and function() return info end,
		log = function(level, message) logged[#logged + 1] = {level, message} end,
		get_modpath = function() error(CONTINUED, 0) end,
	}
	local ok, err = pcall(dofile, "init.lua")
	assert(ok or err == CONTINUED, err)
	return not ok, logged
end

for _, info in ipairs({
	{id = "mineclonia", title = "Mineclonia"},
	{id = "my_server_game", title = "Mineclonia"},
	{id = "mineclonia", title = "My Server"},
}) do
	local continued, logged = load_init(info)
	assert(not continued, "disabled on " .. info.id .. " / " .. info.title)
	assert(#logged == 1 and logged[1][1] == "error", "logs one error")
	assert(logged[1][2]:find("Mineclonia is not supported", 1, true), "says why")
end

for _, info in ipairs({{id = "mineclone2", title = "VoxeLibre"}, {id = "mineclone2"}, false}) do
	local continued, logged = load_init(info)
	assert(continued and #logged == 0, "loads normally elsewhere")
end

print("unsupported_game: ok")
