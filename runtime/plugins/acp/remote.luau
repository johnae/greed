-- This plugin's sessions as conversations followed and talked to from
-- elsewhere, like a phone (the agent plugin's conversations.luau): each
-- session's entries in the form that goes there, its state, and sending
-- and answering as its transcript's box does.

local greed = require("@greed")
local agent = require("@agent")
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
	}
end

--- Provides the sessions of `acp`, the plugin's own module, as
--- conversations.
function M.setup(acp: {
	sessions: () -> { Session },
	send: (s: Session, text: string) -> string?,
	on_changed: (listener: (s: Session) -> ()) -> (),
})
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
