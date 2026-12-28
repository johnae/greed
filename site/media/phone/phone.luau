-- For the phone's recording: serves the page, and shows machines with
-- made-up names, whatever machine records it. build-box is only told of
-- here; the agent on laptop is real, its model scripted.
local greed = require("@greed")
local hub = require("@hub")
local web = require("@web")

greed.option.set("web-serve", true)
greed.option.set("web-port", 17676)

-- This machine goes by another name on the page.
local snapshot = web.snapshot
web.snapshot = function()
	local status = snapshot()
	for _, machine in status.machines do
		if machine.here then
			machine.name = "laptop"
		end
	end
	return status
end

local started = os.time()
hub.machines = function(): { [string]: hub.Machine }
	local now = os.time()
	return {
		b01d = {
			host = { id = "b01d", name = "build-box" },
			at = now,
			via = "build-box",
			sessions = {
				infra = {
					root = "/home/sam/infra",
					agents = greed.json.array({
						{
							id = "agent-session:1",
							label = "Upgrade the ingress chart",
							agent = "Greed",
							status = "working",
							doing = "helm diff",
							since = started - 340,
						},
						{
							id = "agent-session:2",
							label = "Why are builds slow on Mondays?",
							agent = "Greed",
							status = "done",
							said = "The cache is emptied every Sunday night, so Monday's builds start cold.",
							since = started - 1500,
						},
					}),
				},
			},
		},
	}
end

-- The recording's phone pairs with this code.
web.devices.expect(greed.hash.sha256("demo"))

return {}
