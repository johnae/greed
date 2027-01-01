-- What the assistant's agents reach beside their own session: the other
-- sessions on this machine. `sessions` lists them, and the tools that look
-- at objects and suggest actions on them (the agent plugin's objects.luau)
-- take a `session` to do it there. `ask_project` has an agent in a
-- project's session look into something and say what it found. You're asked
-- here about what they suggest; each session runs its own, and keeps what
-- was done.

local greed = require("@greed")
local acp = require("@acp")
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

--- What calls methods in the session called `name`, as the tools and a
--- report's plan do.
function M.in_session(name: string): (method: string, params: any) -> any
	return function(method: string, params: any): any
		return call(name, method, params)
	end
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

local function ask_project(args: { [string]: any }, caller: agent.Caller): any
	local name = args.session
	if type(name) ~= "string" or type(args.question) ~= "string" then
		error("give the session and the question", 0)
	end
	local look: { [string]: any } = { task = args.question }
	-- The same agent looks there as asks here.
	for _, s in acp.sessions() do
		if s.agent ~= "greed" and acp.caller_of(s) == caller then
			look.agent, look.model = s.agent, s.model
		end
	end
	local found = agent.slow.call(function(method, params)
		return call(name, method, params)
	end, "agent/look", look)
	-- It read whatever is in the project.
	return agent.untrusted(`what an agent found in {name}`, tostring(found.report))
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
	agent.tool({
		name = "ask_project",
		description = "Ask an agent in one of the user's project sessions (sessions lists them) "
			.. "to look into something there: its code, its history, how it works. It only looks, commands included, starts "
			.. "with nothing but your question, and answers with a report, which may take minutes. For "
			.. "what inspect and objects can't tell",
		input = agent.schema.object({
			session = { type = "string", description = "The session's name" },
			question = {
				type = "string",
				description = "What to find out, with everything it needs to know",
			},
		}, { "session", "question" }),
		parallel = true,
		run = ask_project,
	})
	agent.reach(call)
end

return M
