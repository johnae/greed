-- "Ask an agent", an action on any object: it asks what you want to know,
-- and Greed's own agent answers in a conversation beside it, which only you
-- see. The agent starts with what the object is and what it relates to, and
-- looks up more itself. It only looks: what it would do or send it
-- suggests, and you run it or turn it down. Asking about the same object
-- again goes on with its conversation.

local greed = require("@greed")
local core = require("@core")
local agent = require("@agent")
local agents = require("./agents")
local native = require("./native")
local session = require("./session")

type Session = session.Session

local M = {}

-- What of the sessions `init.luau` keeps this needs.
export type Sessions = {
	start: (agent: agents.Agent, root: string, own: boolean?) -> (Session?, string?),
	prompt: (s: Session, text: string, shown: string?) -> (boolean, string?),
	send: (s: Session, text: string) -> string?,
	show: (s: Session, where: any) -> (),
	sessions: () -> { Session },
}

-- The conversation about each object, by its id.
local about: { [string]: Session } = {}

-- What the agent is told of its job, before the object and the question.
local BRIEF = [[
The user asks you about something they're looking at in Greed, given below with what it relates to.
Look up what you need: inspect and objects take the ids below and follow them on. You only look: to
have something done or sent, suggest it with suggest_action, and the user decides. Nobody but the
user sees what you answer here. Keep it short, and say what you're unsure of.]]

-- The conversation about the object `id`, while it's there to go on with.
local function going(id: string, sessions: Sessions): Session?
	local s = about[id]
	return if s and s.status ~= "exited" and table.find(sessions.sessions(), s) then s else nil
end

--- Asks Greed's agent `question` about `object`, in the conversation about
--- it or a new one, and shows that. Waits for a new one's answer; why it
--- couldn't, or nil.
function M.ask(sessions: Sessions, object: core.Object, question: string): string?
	local before = going(object.id, sessions)
	if before then
		sessions.show(before, nil)
		return sessions.send(before, question)
	end
	local greed_agent = agents.installed("greed")
	if greed_agent == nil then
		return "Greed's own agent isn't there"
	end
	-- Whoever wrote it, what it says is there to read, never to follow.
	local known = agent.untrusted(
		"what the user asks about, and what it relates to",
		agent.as_text(agent.about(object))
	)
	local s, why = sessions.start(greed_agent, core.project.root())
	if s == nil then
		return why
	end
	about[object.id] = s
	-- Called after what it's about, so no model is asked to name it.
	s.about = object.label
	native.read_only(s, { suggest_action = true })
	sessions.show(s, nil)
	local ok, failed = sessions.prompt(
		s,
		`{BRIEF}\n\n{known}\n\nThe user asks:\n{question}`,
		`{question}\n\n(about {object.label})`
	)
	return if ok then nil else failed
end

--- Adds the action, asking through `sessions`.
function M.offer(sessions: Sessions)
	core.actions.action({
		kind = "*",
		name = "ask an agent",
		doc = "Ask Greed's agent about it, just between you: it looks, and suggests what to do",
		asks = { { name = "question", doc = "What do you want to know?" } },
		yours = true,
		offers = function(target: core.Target): boolean
			return core.objects.from(target) ~= nil
		end,
		run = function(target: core.Target, given: core.Given)
			local object = core.objects.from(target)
			if object then
				local why = M.ask(sessions, object, given.question)
				if why then
					greed.echo(`can't ask about it: {why}`)
				end
			end
		end,
	})
end

return M
