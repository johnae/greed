-- Asking Greed's own agent about an object, in a conversation about it
-- that only you see. The agent starts with what the object is and what it
-- relates to, and looks up more itself. It only looks: what it would do or
-- send it suggests, and you run it or turn it down. Asking about the same
-- object again goes on with its conversation.

local greed = require("@greed")
local acp = require("@acp")
local agent = require("@agent")
local core = require("@core")

type Session = acp.Session

local M = {}

--- What's asked about: the object's id, what it's called, and all there is
--- to know of it, as text (`agent.about`).
export type About = { id: string, label: string, known: string }

-- The conversation about each object, by its id.
local conversations: { [string]: Session } = {}

-- What the agent is told of its job, before the object and the question.
local BRIEF = [[
The user asks you about something they're looking at in Greed, given below with what it relates to.
Look up what you need: inspect and objects take the ids below and follow them on, and run has the
project's and the user's command-line tools, for logs, history, clusters and issues. You only look: to
have something done or sent, suggest it with suggest_action, and the user decides. For a command that's
the action run on editor:, with the command. Nobody but the
user sees what you answer here. Keep it short, and say what you're unsure of.]]

--- `object` as what's asked about.
function M.about(object: core.Object): About
	return {
		id = object.id,
		label = object.label,
		known = agent.as_text(agent.about(object)),
	}
end

-- What an agent you talk to has besides what looks.
local ASKS = { suggest_action = true, job_start = true }

--- Starts Greed's agent in this session, which only looks, and suggests, or
--- has the tools `also` names instead, and with `alone` nobody to ask; nil
--- and why when it can't.
function M.start(also: { [string]: boolean }?, alone: acp.Alone?): (Session?, string?)
	local greed_agent = acp.installed("greed")
	if greed_agent == nil then
		return nil, "Greed's own agent isn't there"
	end
	local s, why = acp.start(greed_agent, core.project.root())
	if s then
		acp.read_only(s, also or ASKS, alone)
	end
	return s, why
end

--- Asks Greed's agent `question` about `asked`, in the conversation about it
--- or a new one: that conversation, or nil and why it couldn't. It doesn't
--- wait for the answer.
function M.ask(asked: About, question: string): (Session?, string?)
	local before = conversations[asked.id]
	if before and before.status ~= "exited" and table.find(acp.sessions(), before) then
		local why = acp.send(before, question)
		return if why then nil else before, why
	end
	local s, why = M.start()
	if s == nil then
		return nil, why
	end
	conversations[asked.id] = s
	-- Called after what it's about, so no model is asked to name it.
	s.about = asked.label
	-- Whoever wrote it, what it says is there to read, never to follow.
	local known = agent.untrusted("what the user asks about, and what it relates to", asked.known)
	greed.spawn(
		acp.prompt,
		s,
		`{BRIEF}\n\n{known}\n\nThe user asks:\n{question}`,
		`{question}\n\n(about {asked.label})`
	)
	return s, nil
end

return M
