-- Agents in terminals saying how they're doing, through their hooks:
-- `greed ctl agent_hook terminal=$GREED_TERMINAL_ID hook=@-` from a Claude
-- Code hook passes on what the hook was given (on stdin), and this works
-- out whether the agent is working, waiting for you or idle. Hooks are
-- told what happened rather than guessed from the screen, which any
-- program could print.

local greed = require("@greed")
local core = require("@core")
local registry = require("./registry")
local terminal = require("@terminal")
local ask = require("./ask")
local conversations = require("./conversations")

local M = {}

-- The hook events that say how the agent is doing, by what they say. A
-- permission request or a question (an elicitation) comes as the prompt
-- shows; its notification only some time after.
local STATES: { [string]: terminal.AgentState | "gone" } = {
	UserPromptSubmit = "working",
	PreToolUse = "working",
	PostToolUse = "working",
	PostToolUseFailure = "working",
	PermissionDenied = "working",
	PermissionRequest = "waiting",
	Elicitation = "waiting",
	Stop = "idle",
	SessionStart = "idle",
	SessionEnd = "gone",
}

--- The hook events that say something here, by name, for asking Claude
--- Code for those hooks (claude.luau).
M.EVENTS = {} :: { string }
for event in STATES do
	table.insert(M.EVENTS, event)
end
table.sort(M.EVENTS)

--- What a Claude Code hook's input says about the agent: its state, "gone"
--- when the session ended, or nil when it says nothing about that. Its
--- notifications say nothing here: one can come after you answered the
--- prompt it was about, and the events above already said it.
function M.state_of(hook: { [string]: any }): (terminal.AgentState | "gone")?
	-- Its multiple-choice questions come as a tool it uses: waiting for you.
	if hook.hook_event_name == "PreToolUse" and hook.tool_name == "AskUserQuestion" then
		return "waiting"
	end
	return STATES[tostring(hook.hook_event_name)]
end

local HOOK_INPUT = registry.schema.object({
	terminal = { type = "number", description = "The terminal, $GREED_TERMINAL_ID" },
	hook = { type = "object", description = "What the hook was given, as JSON" },
	agent = { type = "string", description = 'Which agent (default "claude")' },
}, { "terminal", "hook" })

-- The session file each terminal's Claude Code writes, as its hooks say, by
-- the terminal's buffer id.
local transcripts: { [number]: string } = {}

--- The session file Claude Code in the terminal shown in `buffer` writes
--- its conversation to, as its hooks named it.
function M.transcript(buffer: number): string?
	return transcripts[buffer]
end

--- Whether `hook` names Claude Code's session file the way Claude Code
--- does: `…/projects/FOLDER/SESSION.jsonl`, SESSION the hook's
--- `session_id`. Nothing else is read, so what a hook is told can't point
--- Greed at another file.
function M.session_file(hook: { [string]: any }): boolean
	local path, session = hook.transcript_path, hook.session_id
	if type(path) ~= "string" or type(session) ~= "string" then
		return false
	end
	if not string.match(session, "^[%x%-]+$") or string.find(path, "/..", 1, true) then
		return false
	end
	local name = string.gsub(session, "%-", "%%-")
	return string.match(path, `^/.*/projects/[^/]+/{name}%.jsonl$`) ~= nil
end

-- Tells the terminal `args.terminal` what its agent's hook said: its state,
-- or nil when the hook says nothing about that. Gives back the terminal and
-- the hook's input.
local function report(args: { [string]: any }): (terminal.Term, { [string]: any }, any)
	local found = core.objects.get(`terminal:{args.terminal}`)
	if found == nil then
		error(`there's no terminal {args.terminal}`, 0)
	end
	local hook: { [string]: any } = if type(args.hook) == "table" then args.hook :: any else {}
	local state = M.state_of(hook)
	local term: terminal.Term = found.value
	local id = term.buffer:id()
	if M.session_file(hook) and transcripts[id] ~= hook.transcript_path then
		transcripts[id] = hook.transcript_path
		greed.fs.watch(hook.transcript_path)
	end
	-- Whoever follows its conversation looks again.
	conversations.changed(`terminal:{id}`)
	if state then
		-- The agent's own hooks: only `greed ctl` reaches this tool, and
		-- nothing a program prints can stand in for them.
		terminal.agent_report(term.buffer, {
			source = "hook",
			trusted = true,
			name = tostring(args.agent or "claude"),
			state = if state == "gone" then nil else state :: terminal.AgentState,
		})
	end
	return term, hook, state
end

registry.tool({
	name = "agent_hook",
	shell_only = true,
	description = "For an agent's hooks in one of Greed's terminals: says what happened (the "
		.. "hook's input as JSON) so Greed knows whether the agent works, waits for you or "
		.. "is idle. Claude Code: `greed ctl agent_hook terminal=$GREED_TERMINAL_ID "
		.. "hook=@-` (the input on stdin)",
	input = HOOK_INPUT,
	run = function(args)
		local _, _, state = report(args)
		return state or "nothing to say"
	end,
})

-- Asking you from anywhere ----------------------------------------------------
--
-- Claude Code waits for its permission hook before it shows its own
-- question, so Greed can hold the question while you aren't looking at
-- that terminal: the agent offers allow, allow-always and reject as its
-- actions there, and you answer from another session, another machine or
-- later your phone. Looking at the terminal again lets it go, and Claude
-- Code asks in its own screen as it always does; so does a question held
-- for `M.HOLD`, and one that comes while you're looking at it.

--- How long a question is held for you before Claude Code asks it in its
--- own screen, in milliseconds.
M.HOLD = 30 * 60 * 1000

--- A question held for you: what it asks, where the answer goes, and the
--- rules Claude Code offers for not asking again.
--- `note` is what you wrote with a rejection: what to do instead. `id` is
--- what an answer from elsewhere names it by. `command` is the command it
--- runs, `preview` what else it's given, and `always` what allowing for good
--- allows.
export type Held = {
	id: string,
	tool: string,
	title: string,
	command: string?,
	preview: string?,
	always: string?,
	answer: greed.Signal,
	suggestions: any,
	note: string?,
}

-- The questions held, by the terminal's buffer id.
local held: { [number]: Held } = {}

-- The buffer each client has its focus in, by client id.
local focused: { [number]: number } = {}

greed.on("view.focused", function(event: greed.ViewFocused)
	focused[event.client] = event.view:buffer():id()
end)

greed.on("client.detached", function(event: greed.ClientDetached)
	focused[event.client] = nil
end)

-- Whether a client attached is looking at the terminal in `buffer`: the
-- one acting now, as its focus is, or another as it last moved its focus.
local function looked_at(buffer: number): boolean
	if greed.view():buffer():id() == buffer then
		return true
	end
	for _, client in greed.client.list() do
		if client.kind ~= "headless" and focused[client.id] == buffer then
			return true
		end
	end
	return false
end

--- The question held for the terminal in `buffer`, if one is.
function M.held(buffer: number): Held?
	return held[buffer]
end

-- Tells whoever follows the terminal in `buffer`, or its conversation, that
-- what it asks changed.
local function touch(buffer: number)
	core.objects.changed(`terminal:{buffer}`)
	conversations.changed(`terminal:{buffer}`)
end

--- Answers the question held for the terminal in `buffer` with "allow",
--- "allow-always" or "reject", a rejection with `note` as what to do
--- instead. False when none is held, or allowing for good isn't offered.
function M.answer(buffer: number, answer: string, note: string?): boolean
	local mine = held[buffer]
	local offered = answer == "allow"
		or answer == "reject"
		or (answer == "allow-always" and mine ~= nil and mine.suggestions ~= nil)
	if mine == nil or not offered then
		return false
	end
	if answer == "reject" and note and string.match(note, "%S") then
		mine.note = core.text.trim(note)
	end
	mine.answer:send(answer)
	return true
end

--- A call of Claude Code's tool `tool` with `input`, in a line: the tool
--- and what it's given that says the most (the command, the file).
function M.describe(tool: any, input: any): string
	local given: { [string]: any } = if type(input) == "table" then input else {}
	local what = given.command or given.file_path or given.path or given.url or given.pattern
	local name = tostring(tool or "a tool")
	return if what then `{name}: {what}` else name
end

-- What allowing for good allows, in words: the rules in `suggestions`, as
-- Claude Code writes them (`Bash(npm test:*)`), and anything else as it is.
local function covers(suggestions: any): string?
	if type(suggestions) ~= "table" then
		return nil
	end
	local said: { string } = {}
	for _, one in suggestions do
		local rules = if type(one) == "table" and one.type == "addRules" then one.rules else nil
		if type(rules) ~= "table" then
			table.insert(said, greed.json.encode(one))
			continue
		end
		for _, rule in rules do
			local of = if rule.ruleContent then `({rule.ruleContent})` else ""
			local where = if one.destination then ` in {one.destination}` else ""
			table.insert(said, `{one.behavior or "allow"} {rule.toolName}{of}{where}`)
		end
	end
	return if #said > 0 then table.concat(said, "\n") else nil
end

-- What Claude Code is told for an answer, as its permission hook prints it;
-- nothing leaves the question to its own screen.
local function decision(answer: string, mine: Held): string
	local said: { [string]: any }
	if answer == "allow" then
		said = { behavior = "allow" }
	elseif answer == "allow-always" then
		said = { behavior = "allow", updatedPermissions = mine.suggestions }
	elseif answer == "reject" then
		said = {
			behavior = "deny",
			message = if mine.note
				then `The user rejected this: {mine.note}`
				else "The user rejected this.",
		}
	else
		return ""
	end
	return greed.json.encode({
		hookSpecificOutput = { hookEventName = "PermissionRequest", decision = said },
	})
end

registry.tool({
	name = "agent_permission",
	shell_only = true,
	description = "For Claude Code's permission hook in one of Greed's terminals: holds the "
		.. "question for you while you aren't looking at that terminal, so you can answer it "
		.. "from anywhere, and prints the answer as the hook's decision; prints nothing for "
		.. "Claude Code to ask in its own screen. `greed ctl agent_permission "
		.. "terminal=$GREED_TERMINAL_ID hook=@-`",
	input = HOOK_INPUT,
	run = function(args)
		local term, hook = report(args)
		local id = term.buffer:id()
		if looked_at(id) or held[id] then
			return ""
		end
		local input: { [string]: any } = if type(hook.tool_input) == "table"
			then hook.tool_input :: any
			else {}
		local command = if type(input.command) == "string" then input.command else nil
		local mine: Held = {
			id = greed.hash.random(8),
			tool = tostring(hook.tool_name),
			title = M.describe(hook.tool_name, input),
			command = command,
			preview = registry.rest(input, nil, command ~= nil),
			always = covers(hook.permission_suggestions),
			answer = greed.signal(),
			suggestions = hook.permission_suggestions,
		}
		held[id] = mine
		touch(id)
		-- Let go once you look at it, or after a while, for it to ask there.
		local since = greed.now()
		greed.spawn(function()
			while held[id] == mine do
				if looked_at(id) or greed.now() - since > M.HOLD or not term.terminal:valid() then
					mine.answer:send("there")
				end
				greed.sleep(500)
			end
		end)
		local answer = mine.answer:wait()
		held[id] = nil
		touch(id)
		return decision(tostring(answer), mine)
	end,
})

-- Its multiple-choice questions (its AskUserQuestion tool) come before the
-- tool runs, so the same goes for them: while you aren't looking at its
-- terminal, Greed asks them as its own agent's questions are asked (a page,
-- answered from anywhere: ask.luau), and gives your answers back as the
-- tool's own, in its input.

--- What a terminal's agent asks on a page now, its first question, by the
--- terminal's buffer id.
local asking_in: { [number]: string } = {}

--- The first question the agent in the terminal in `buffer` asks on a page
--- now, if it does.
function M.asking(buffer: number): string?
	return asking_in[buffer]
end

registry.tool({
	name = "agent_ask",
	shell_only = true,
	description = "For Claude Code's PreToolUse hook on its AskUserQuestion tool, in one of "
		.. "Greed's terminals: asks its questions on a page while you aren't looking at that "
		.. "terminal, answered from anywhere, and prints them as the tool's answers; prints "
		.. "nothing for Claude Code to ask in its own screen. `greed ctl agent_ask "
		.. "terminal=$GREED_TERMINAL_ID hook=@-`",
	input = HOOK_INPUT,
	run = function(args)
		local term, hook = report(args)
		local id = term.buffer:id()
		local input: { [string]: any } = if type(hook.tool_input) == "table"
			then hook.tool_input :: any
			else {}
		local asked: { any } = if type(input.questions) == "table"
			then input.questions :: any
			else {}
		if #asked == 0 or looked_at(id) or asking_in[id] then
			return ""
		end
		-- Each question by its text, the key Claude Code answers it by.
		local questions: { ask.Question } = {}
		for _, q in asked do
			local choices: { string } = {}
			local options: { any } = if type(q.options) == "table" then q.options else {}
			for _, option in options do
				table.insert(choices, tostring(option.label))
			end
			local text = tostring(q.question)
			table.insert(questions, { id = text, question = text, choices = choices })
		end
		asking_in[id] = questions[1].question
		touch(id)
		local answers, cancelled = ask.ask(
			`{term.agent and term.agent.name or "claude"} asks`,
			questions,
			function()
				return looked_at(id) or not term.terminal:valid()
			end
		)
		asking_in[id] = nil
		touch(id)
		if cancelled then
			return ""
		end
		local given = table.clone(input)
		given.answers = answers
		return greed.json.encode({
			hookSpecificOutput = {
				hookEventName = "PreToolUse",
				permissionDecision = "allow",
				updatedInput = given,
			},
		})
	end,
})

-- The answers, as actions of the terminal while a question is held: the
-- same names Greed's own agent's have, and only you run them.
for _, name in { "allow", "allow-always", "reject" } do
	core.actions.action({
		kind = "terminal",
		name = name,
		doc = `{name} what the agent in it asks`,
		yours = true,
		offers = function(target)
			local term: terminal.Term = target.value
			local mine = held[term.buffer:id()]
			-- Allowing for good takes the rules Claude Code offered for it.
			return mine ~= nil and (name ~= "allow-always" or mine.suggestions ~= nil)
		end,
		run = function(target)
			local term: terminal.Term = target.value
			M.answer(term.buffer:id(), name)
		end,
	})
end

return M
