local test = require("@greed/test")
local greed = require("@greed")
local agent = require("@agent")

-- Runs `f` with slow methods waiting `ms` at a time.
local function waiting(ms: number, f: () -> ())
	local slow: any = agent.slow
	local before = slow.timing.wait
	slow.timing.wait = ms
	local ok, err: any = pcall(f :: any)
	slow.timing.wait = before
	if not ok then
		error(err, 0)
	end
end

test("a method that takes longer than a call may is asked again until it's done", function(t)
	waiting(5, function()
		local calls: { string } = {}
		local handlers: { [string]: (params: any) -> any } = {
			["test/long"] = function()
				return agent.slow.run(function(): any
					greed.sleep(40)
					return "made"
				end)
			end,
			["test/fails"] = function()
				return agent.slow.run(function(): any
					greed.sleep(10)
					error("no disk", 0)
				end)
			end,
			["slow/wait"] = agent.slow.wait,
		}
		local function call(method: string, params: any): any
			table.insert(calls, method)
			return handlers[method](params)
		end
		local got: any, why: any = nil, nil
		greed.spawn(function()
			got = agent.slow.call(call, "test/long", {})
			local _, failed = pcall(agent.slow.call, call, "test/fails", {})
			why = failed
		end)
		t:wait_for(function(): boolean
			return why ~= nil
		end)
		assert(got == "made", tostring(got))
		assert(calls[1] == "test/long" and calls[2] == "slow/wait", table.concat(calls, " "))
		assert(why == "no disk", tostring(why))
		local ok, gone = pcall(agent.slow.wait, { id = "1" })
		assert(not ok and string.find(tostring(gone), "isn't running here", 1, true), "forgotten")
	end)
end)
