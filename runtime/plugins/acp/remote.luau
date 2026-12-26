-- This plugin's sessions as conversations followed and talked to from
-- elsewhere, like a phone (the agent plugin's conversations.luau): each
-- session's entries in the form that goes there, its state, and sending
-- and answering as its transcript's box does, and starting a new one.

local greed = require("@greed")
local agent = require("@agent")
local core = require("@core")
local vcs = require("@vcs")
local agents = require("./agents")
local session = require("./session")
local question = require("./question")

type Session = session.Session
type Entry = session.Entry

local M = {}

--- `entry` as it goes elsewhere.
function M.entry(entry: Entry): { [string]: any }
	local out: { [string]: any } = { kind = entry.kind, text = entry.text, open = entry.open }
	local tool = entry.tool
	if tool then
		local output, cut = agent.conversations.output(table.concat(tool.output, "\n"))
		out.tool = {
			title = tool.title,
			kind = tool.kind,
			status = tool.status,
			detail = greed.json.array(tool.detail),
			output = output,
			cut = cut,
		}
	end
	if entry.items then
		out.items = greed.json.array(entry.items)
	end
	local permission = entry.permission
	if permission then
		local options = {}
		for _, option in permission.options do
			table.insert(options, { id = option.id, name = option.name, kind = option.kind })
		end
		out.permission = {
			title = permission.title,
			kind = permission.kind,
			command = permission.command,
			url = permission.url,
			preview = permission.preview,
			flagged = permission.flagged,
			firm = permission.firm,
			options = greed.json.array(options),
		}
		out.chosen = entry.chosen
	end
	return out
end

--- The id `s` goes by elsewhere.
function M.id(s: Session): string
	return `agent-session:{s.id}`
end

--- `s` as a conversation.
function M.conversation(s: Session, send: (s: Session, text: string) -> string?): agent.Conversation
	return {
		entries = function()
			local out = {}
			for _, entry in s.entries do
				table.insert(out, M.entry(entry))
			end
			return out
		end,
		about = function()
			return {
				id = M.id(s),
				name = s.name,
				agent = s.agent,
				status = s.status,
				stops = true,
				doing = s.doing,
				tool = s.tool,
				mode = s.mode,
				model = s.model,
				queued = if s.queued then greed.json.array(s.queued) else nil,
			}
		end,
		send = function(text: string)
			return send(s, text)
		end,
		answer = function(option: string, note: string?)
			return question.choose(s, option, note)
		end,
		stop = function()
			session.cancel(s)
		end,
	}
end

-- What this module uses of the plugin's own.
type Plugin = {
	sessions: () -> { Session },
	send: (s: Session, text: string) -> string?,
	on_changed: (listener: (s: Session) -> ()) -> (),
	note: (s: Session, text: string) -> (),
	start: (agent: agents.Agent, root: string, own: boolean?) -> (Session?, string?),
}

--- `agent/kinds`: what can be started, the agents installed, and whether one
--- can have a workspace of its own (`own`).
function M.kinds(request: greed.ControlRequest): { [string]: any }
	agent.conversations.yours(request)
	local kinds = {}
	for _, known in agents.list do
		if agents.command_of(known) then
			table.insert(kinds, { name = known.name, title = known.title or known.name })
		end
	end
	return {
		agents = greed.json.array(kinds),
		own = vcs.repo.repo_of(core.project.root() .. "/.") ~= nil,
	}
end

--- `agent/new`: starts `agent` in the project, in a workspace of its own
--- with `own`, with `text` as its first message; answers with its id.
function M.new(acp: Plugin, request: greed.ControlRequest): { [string]: any }
	agent.conversations.yours(request)
	local params = request.params or {}
	local known = agents.named(tostring(params.agent))
	if known == nil then
		error(`no agent called {params.agent}`, 0)
	end
	local s, why = acp.start(known, core.project.root(), params.own == true)
	if s == nil then
		error(why or "it didn't start", 0)
	end
	local text = params.text
	if type(text) == "string" and core.text.trim(text) ~= "" then
		-- It goes once the agent has started; why it can't shows there.
		greed.spawn(function()
			local problem = if session.ready(s) then acp.send(s, text) else nil
			if problem then
				acp.note(s, problem)
			end
		end)
	end
	return { id = M.id(s) }
end

--- Provides the sessions of `acp`, the plugin's own module, as
--- conversations, and starting more.
function M.setup(acp: Plugin)
	agent.method("agent/kinds", M.kinds)
	agent.method("agent/new", function(request)
		return M.new(acp, request)
	end)
	agent.conversations.provide("agent-session", function(id: string)
		for _, s in acp.sessions() do
			if M.id(s) == id then
				return M.conversation(s, acp.send)
			end
		end
		return nil
	end)
	acp.on_changed(function(s: Session)
		agent.conversations.changed(M.id(s))
	end)
end

return M
