-- The assistant: Greed's own agent in a session of its own, for what
-- belongs to you rather than to a project, like your chat. "Ask an agent"
-- is on every object (`space .`): about a file or a pod the project's own
-- session answers, about a message the assistant does, wherever you ask
-- from, and its answer shows beside what you were doing (view.luau).
--
-- Its agents only look, here and in the other sessions on this machine
-- (reach.luau), and suggest what to do, which you say yes or no to.
-- `greed assistant` and `:assistant` go to its session, which starts when
-- it's first needed. One machine has one.

local greed = require("@greed")
local acp = require("@acp")
local agent = require("@agent")
local core = require("@core")
local hub = require("@hub")
local services = require("@service")
local ask = require("@self/ask")
local reach = require("@self/reach")
local view = require("@self/view")

local M = {}

M.reach = reach
M.view = view

--- The assistant's session, which `greed assistant` shows.
M.SESSION = services.session_of("assistant")

services.define({ name = "assistant" })

greed.option.define({
	name = "assistant-name",
	doc = 'What your assistant is called where it shows, like "Work"',
	default = "Assistant",
})

--- Whether this is the assistant's own session. Tests put theirs in its
--- place.
function M.here(): boolean
	return greed.session.current() == M.SESSION
end

--- What the assistant is called.
function M.name(): string
	local name = core.text.trim(tostring(greed.option.get("assistant-name") or ""))
	return if name == "" then "Assistant" else name
end

--- How often a session just started is asked again, and the wait between,
--- in milliseconds: it listens before its plugins are there.
M.TRIES = 40
M.RETRY = 250

--- Starts the assistant's session unless it runs. Tests put theirs in its
--- place.
M.start = services.start

local PLACE: hub.Place = { session = M.SESSION }

-- Starts the assistant's session if need be and waits until it answers:
-- why it doesn't, or nil.
local function ready(): string?
	local why: string? = nil
	for try = 1, M.TRIES do
		if try > 1 then
			greed.sleep(M.RETRY)
		end
		local started, failed = M.start(M.SESSION)
		if not started then
			return failed or "its session didn't start"
		else
			local there, unanswered = reach.call(PLACE, "assistant/ready", {})
			if there then
				return nil
			end
			why = unanswered
		end
	end
	return why or "its session doesn't answer"
end

--- Asks `question` about `object`, and shows the conversation: an agent of
--- this session, or the assistant when the object is yours rather than a
--- project's. Why it couldn't, or nil.
function M.ask(object: core.Object, question: string): string?
	local asked = ask.about(object)
	if M.here() or not core.objects.personal(object) then
		local s, why = ask.ask(asked, question)
		if s then
			acp.show(s)
		end
		return why
	end
	greed.echo(`asking {M.name()}…`)
	local why = ready()
	if why then
		return why
	end
	local answer, failed =
		reach.call(PLACE, "assistant/ask", { about = asked, question = question })
	if type(answer) ~= "table" then
		return failed or "it didn't answer"
	end
	greed.echo("")
	view.open(PLACE, tostring(answer.id), `{M.name()}: {object.label}`)
	return nil
end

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
			local why = M.ask(object, given.question)
			if why then
				greed.echo(`can't ask about it: {why}`)
			end
		end
	end,
})

-- Fails unless you ask, and ask the assistant's session.
local function asks_here(request: greed.ControlRequest)
	agent.conversations.yours(request)
	if not M.here() then
		error("this isn't the assistant's session", 0)
	end
end

-- `assistant/ready`: this session answers for the assistant now.
agent.method("assistant/ready", function(request: greed.ControlRequest): any
	asks_here(request)
	return true
end)

-- `assistant/ask {about, question}`: asks about something from another
-- session, answering with the conversation's id.
agent.method("assistant/ask", function(request: greed.ControlRequest): any
	asks_here(request)
	local params = request.params or {}
	local about = params.about
	if type(about) ~= "table" or type(params.question) ~= "string" then
		error("give what it's about and the question", 0)
	end
	local s, why = ask.ask({
		id = tostring(about.id),
		label = tostring(about.label),
		known = tostring(about.known),
	}, params.question)
	if s == nil then
		error(why or "it didn't start", 0)
	end
	return { id = acp.remote.id(s) }
end)

--- Shows the newest conversation with the assistant, or a new one: what you
--- come to in its session. Other agents you started there aren't it.
function M.home()
	local s: acp.Session? = nil
	for _, one in acp.sessions() do
		if acp.looks_only(one) then
			s = one
		end
	end
	if s == nil then
		local started, why = ask.start()
		if started == nil then
			greed.echo(`can't start {M.name()}: {why}`)
			return
		end
		s = started
	end
	local first = greed.tab.current()
	acp.show(s :: acp.Session, "tab")
	-- The empty file a session starts with isn't of use here.
	local buffer = first.active:buffer()
	if #first.panes == 1 and buffer:path() == nil and buffer:len() == 0 then
		greed.tab.close(first.id)
	end
end

--- Goes to the assistant's session, starting it if needed; there, shows
--- its conversation.
function M.go()
	if M.here() then
		M.home()
	else
		greed.session.switch({ name = M.SESSION })
	end
end

greed.command({
	name = "assistant",
	doc = "Go to your assistant, an agent for what belongs to no project, starting it if needed",
	run = M.go,
})

greed.keymap.bind({ layer = "leader" }, { ["i A"] = "assistant" })

-- What its agents are told they are.
local WHO = "You are the user's assistant in the Greed editor, in a session of your own that belongs "
	.. "to no project. You help with what's theirs across all of them: messages, mail, notes, and "
	.. "what goes on in their other sessions, which the sessions tool lists; about a project's code, "
	.. "ask_project has an agent there look. You only look, with "
	.. "objects, inspect and the tool groups you switch on: to have something done or sent, suggest "
	.. "it with suggest_action, and the user decides."

--- Makes this the assistant's session: its agents know who they are and
--- reach the other sessions.
function M.serve()
	acp.introduce(WHO)
	reach.offer()
end

if M.here() then
	M.serve()
	greed.on("client.attached", function()
		-- Whoever comes for one conversation gets that (hub/arrive).
		if #greed.tab.list() == 1 and acp.of(greed.view():buffer()) == nil then
			M.home()
		end
	end)
end

return M
