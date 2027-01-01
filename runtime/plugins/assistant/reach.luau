-- What the assistant's agents reach beside their own session: the other
-- sessions on this machine. `sessions` lists them, and the tools that look
-- at objects and suggest actions on them (the agent plugin's objects.luau)
-- take a `session` to do it there. You're asked here about what they
-- suggest; each session runs its own, and keeps what was done.

local greed = require("@greed")
local agent = require("@agent")
local hub = require("@hub")

local M = {}

--- Calls a session method in another session. Tests put theirs in its place.
M.call = hub.call

--- The other sessions on this machine, as the hub has them. Tests put
--- theirs in its place.
function M.sessions(): { hub.Session }
	local here = {}
	for _, found in hub.sessions(true) do
		if found.machine == nil then
			table.insert(here, found)
		end
	end
	return here
end

-- Calls `method` in the session called `name`; an error when it can't.
local function call(name: string, method: string, params: any): any
	for _, found in M.sessions() do
		if found.session == name then
			local answer, why = M.call({ session = name }, method, params)
			if why then
				error(why, 0)
			end
			return answer
		end
	end
	error(`there's no session {name} here; sessions lists them`, 0)
end

local function list_sessions(): any
	local out: { any } = {}
	for _, found in M.sessions() do
		local status: { [string]: any } = found.status or {}
		local agents = {}
		local running: { any } = status.agents or {}
		for _, one in running do
			table.insert(agents, { id = one.id, label = one.label, status = one.status })
		end
		table.insert(out, {
			session = found.session,
			project = status.root,
			agents = greed.json.array(agents),
		})
	end
	-- What an agent is called can come from anything it was asked about.
	return agent.untrusted(
		"the other sessions",
		greed.json.encode({ sessions = greed.json.array(out) })
	)
end

--- Offers the tools, as the assistant's session does.
function M.offer()
	agent.tool({
		name = "sessions",
		description = "The user's other Greed sessions on this machine: one for each project they "
			.. "have open, with its folder and its agents, and those of their mail, chat and notes. "
			.. "objects, inspect and suggest_action take a session's name to look at and suggest "
			.. "actions on what's there",
		input = agent.schema.object({}),
		run = list_sessions,
	})
	agent.reach(call)
end

return M
