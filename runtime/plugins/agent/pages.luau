-- Pages that ask you something for an agent, like a plugin's install
-- review or code it wants to run, show one at a time: an agent can ask for
-- two at once, and a page hidden behind another would wait, or time out,
-- unseen. The next shows when the one before is answered, and none while
-- you're typing.

local greed = require("@greed")
local core = require("@core")
local registry = require("./registry")

local M = {}

-- Whether a page is up, and who waits to show one, first first.
local showing = false
local waiting: { greed.Signal } = {}

local TAKEN_BACK = "the agent stopped before this was asked"

-- Runs `ask` once no other page is up, as M.one_at_a_time says.
local function in_turn<T>(ask: () -> T): T
	if showing then
		local turn = greed.signal()
		table.insert(waiting, turn)
		local stop = registry.if_taken_back(function()
			local at = table.find(waiting, turn)
			if at then
				table.remove(waiting, at)
				turn:send(false)
			end
		end)
		local came = turn:wait()
		stop()
		if not came then
			error(TAKEN_BACK, 0)
		end
	end
	showing = true
	local ok, result = pcall(function(): T
		core.keys.wait_while_typing()
		if registry.taken_back() then
			error(TAKEN_BACK, 0)
		end
		return ask()
	end)
	local next_one = table.remove(waiting, 1)
	if next_one then
		next_one:send(true)
	else
		showing = false
	end
	if not ok then
		error(result, 0)
	end
	return result
end

--- Runs `ask`, which shows a page and waits for your answer, once no other
--- page is up and you've stopped typing, and returns what it returns. An
--- error when the agent's call was taken back by then. Meanwhile the agent
--- shows as waiting for you, for `what`. Waits like greed.sleep.
function M.one_at_a_time<T>(what: string, ask: () -> T): T
	return registry.wait_for_user({ what = what }, function()
		return in_turn(ask)
	end)
end

return M
