-- Asking an agent about an object, in a conversation about it that only you
-- see: Greed's own, or the one the `assistant-agent` option names. The agent
-- starts with what the object is and what it relates to, and looks up more
-- itself. It only looks: what it would do or send it suggests, and you run it
-- or turn it down. Asking about the same object again goes on with its
-- conversation.

local greed = require("@greed")
local acp = require("@acp")
local agent = require("@agent")
local core = require("@core")

type Session = acp.Session

greed.option.define({
	name = "assistant-agent",
	doc = "The agent your assistant is, for what you ask it, its jobs, and ask an agent on any object: "
		.. "greed, Greed's own, or claude, Claude Code. Either only looks, with Greed's tools",
	default = "greed",
})

greed.option.define({
	name = "assistant-model",
	doc = "The model your assistant uses: with Greed's own agent the role of one, like reasoning, else one "
		.. "the agent offers, as /model lists them. Empty for the agent's usual one",
	default = "",
})

local M = {}

--- The agent to use and its model, where that isn't what the options say.
export type Which = { agent: string?, model: string? }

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
user sees what you answer here. Keep it short, and say what you're unsure of. Link to the messages, mail
and pages you mean, as [Anna's question](LINK): what searches find has a `link`.]]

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

local function said(option: string): string?
	local text = core.text.trim(tostring(greed.option.get(option) or ""))
	return if text ~= "" then text else nil
end

--- The agent `which` says, else the options, with its model; nil and why
--- when it can't be the assistant.
function M.agent(which: Which?): (acp.Agent?, string?, string?)
	local usual = said("assistant-agent") or "greed"
	local name = (which and which.agent) or usual
	local found = acp.agent_named(name)
	if found == nil then
		return nil, nil, `there's no agent called {name}`
	elseif acp.installed(name) == nil then
		return nil, nil, acp.missing(found)
	elseif not found.native and found.serve == nil then
		return nil,
			nil,
			`{found.title or name} can't be kept to only looking, so it can't be your assistant`
	end
	-- Another agent than usual doesn't know the usual one's model.
	local model = (which and which.model)
		or (if name == usual then said("assistant-model") else nil)
	return found, model, nil
end

--- Starts the assistant's agent in this session, or the one `which` says,
--- which only looks, and suggests, or has the tools `also` names instead,
--- and with `alone` nobody to ask; nil and why when it can't.
function M.start(
	also: { [string]: boolean }?,
	alone: acp.Alone?,
	which: Which?
): (Session?, string?)
	local chosen, model, why = M.agent(which)
	if chosen == nil then
		return nil, why
	end
	return acp.start_looking(chosen, core.project.root(), also or ASKS, alone, model)
end

--- Asks the agent `question` about `asked`, in the conversation about it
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
