-- A stand-in trade list for the length of one wrapped vanilla do_custom.
-- fisherman.lua, child_jobs.lua and nitwit.lua show vanilla a traded-looking
-- `_trades` so its job search and demotion leave the villager alone (#75,
-- #110, #262). mcl_mobs runs the step in a pcall and only logs an error, so
-- the stand-in must never outlive the call: `run` puts back whatever
-- `_trades` held even when the call errors, and rethrows the error unchanged
-- so VoxeLibre still logs it (#352). `repair` drops a stand-in a save kept
-- from before that fix, so vanilla builds real trades on the next right-click.
local M = {}

-- A trade list with one traded entry, in the form core.deserialize reads.
-- Tier 0 so vanilla's unlock_trades passes over it.
M.TRADED = "return {{traded_once = true, tier = 0}}"
-- The form nitwit.lua wrote before the tier was added.
local OLD_TRADED = "return {{traded_once = true}}"

-- Calls fn(self, ...) with the stand-in in `_trades`.
function M.run(self, fn, ...)
	local trades = self._trades
	-- unlock_trades compares each trade's tier with _max_trade_tier, which
	-- stays nil until the first right-click. Vanilla's own default is 1.
	self._max_trade_tier = self._max_trade_tier or 1
	self._trades = M.TRADED
	local ok, result = pcall(fn, self, ...)
	self._trades = trades
	if not ok then error(result, 0) end
	return result
end

-- Clears a saved stand-in; any other trade list is left alone.
function M.repair(self)
	if self._trades == M.TRADED or self._trades == OLD_TRADED then
		self._trades = nil
	end
end

return M
