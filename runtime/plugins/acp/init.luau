-- Agents in Greed over the Agent Client Protocol: Claude Code, Gemini,
-- Codex or any agent that speaks ACP, each in a transcript buffer you write
-- to and read from, working in the project or in a workspace of its own.
--
--   space i n   start an agent: pick which, and where it works
--   space i l   the sessions, running and kept: show, take up, review or bring them in
--   space i m   move this session's transcript to a pane, tab, float or panel
--
-- In a transcript, alt-enter sends what's in the box at the bottom (queued
-- while the agent works) and ctrl-c stops the agent's turn. A question the
-- agent asks shows as a row of choices in the box, answered with enter or
-- a choice's letter in any mode, or rejected with esc (question.luau).
-- Enter or a click on a row opens it (a helper's transcript, a tool's
-- output, a thought), and alt-up and alt-down highlight rows to open from
-- the box (transcript.luau's `pick`).
-- A message like /model or /effort high runs one of Greed's chat commands
-- instead of going to the agent, and tab after / completes them
-- (slash.luau).
--
-- Agents are registered by name with the commands that run them; the first
-- one installed is used. Add your own in init.luau:
--
--     require("@acp").register({ name = "mine", commands = { { "my-agent", "--acp" } } })

local greed = require("@greed")
local core = require("@core")
local picker = require("@picker")
local vcs = require("@vcs")
local agents = require("@self/agents")
local session = require("@self/session")
local native = require("@self/native")
local background = require("@self/background")
local transcript = require("@self/transcript")
local code = require("@self/code")
local question = require("@self/question")
local participants = require("@self/participants")
local review = require("@self/review")
local workspaces = require("@self/workspaces")
local saved = require("@self/saved")
local list = require("@self/list")
local auto = require("@self/auto")
local titles = require("@self/titles")
require("@self/decision_check")
local panes = require("@panes")
local statusline = require("@statusline")
local models = require("@models")
local agent_api = require("@agent")
local agent_context = agent_api.context
local terminal = require("@terminal")
local slash = require("@self/slash")
local overlap = require("@self/overlap")

export type Session = session.Session
export type Tool = session.Tool
export type Task = session.Task

-- While a chat command runs for a session from elsewhere (`M.slash`), the
-- session it's for and what it says, which goes back there rather than to
-- the status line.
local remote_for: Session? = nil
local remote_said: { string }? = nil

-- Says `text` where whoever asked will see it.
local function say(text: string)
	local said = remote_said
	if said then
		table.insert(said, text)
	else
		greed.echo(text)
	end
end

local M = {}

export type Agent = agents.Agent
export type Saved = saved.Saved
export type Alone = native.Alone

--- Adds an agent to pick from, or replaces the one of the same name. It
--- goes when the plugin (or config) that added it does.
M.register = agents.register

--- The agent called `name`, or the first installed one, if it's installed.
M.installed = agents.installed

--- The agent called `name`, installed or not, and why it can't start when
--- it isn't.
M.agent_named = agents.named
M.missing = agents.missing

--- Adds a field the top of agents' message boxes can show, named in the
--- agent-box option: `text` gives what it says for a session, nil for
--- nothing.
M.box_field = transcript.box_field

greed.option.define({
	name = "agent-greed-tools",
	needs = "eval",
	doc = "Give agents Greed's own tools (buffers, diagnostics, syntax queries, proposals) through greed mcp",
	default = true,
})

--- The MCP servers an agent gets: `greed mcp` for the session `name`, run
--- as `program`, when the editor runs as a session and the option is on.
--- With `agent_session`, the key of the agent's session here, what the
--- agent's calls ask you is asked in that session.
function M.servers(name: string?, program: string?, agent_session: string?): { any }
	if name == nil or program == nil or greed.option.get("agent-greed-tools") ~= true then
		return {}
	end
	local env = { { name = "GREED_SESSION", value = name } }
	if agent_session then
		table.insert(env, { name = "GREED_AGENT_SESSION", value = agent_session })
	end
	return {
		{
			name = "greed",
			command = program,
			args = { "mcp" },
			env = env,
		},
	}
end

greed.option.define({
	name = "agent-editor-context",
	doc = "Send agents the file you're in, the cursor, the selection and the other files on screen with each message",
	default = true,
})

greed.option.define({
	name = "agent-opens-in",
	doc = "Where an agent's transcript opens when it isn't on screen: a panel on the right, a pane, a tab or a float",
	default = "panel",
	choices = { "panel", "pane", "tab", "float" },
})

greed.option.define({
	name = "agent-sessions-kept",
	doc = "How many sessions with Greed's own agent are kept per repository to take up again; older ones are deleted",
	default = 50,
})

greed.option.define({
	name = "agent-compact-at",
	doc = "Compact conversations with Greed's own agent once they reach this many tokens; 0 waits until they near the model's limit",
	default = 0,
})

greed.option.define({
	name = "agent-max-turns",
	doc = "Stop Greed's own agent after this many steps in one prompt, for runs nobody watches; 0 lets it work until it's done",
	default = 0,
})

greed.option.define({
	name = "agent-max-tokens",
	doc = "Stop Greed's own agent once a session has read and written this many tokens, every request counted; 0 sets no limit",
	default = 0,
})

greed.option.define({
	name = "agent-max-thought",
	doc = "Stop a thought of Greed's own agent once it passes this many tokens, and have it act on "
		.. "what it thought so far; 0 follows the effort (twice its thinking budget, 16k at "
		.. "least), and less than 0 lets thoughts run on",
	default = 0,
})

greed.option.define({
	name = "agent-care",
	doc = 'How Greed\'s own agent gathers context: "thorough" maps what exists with helpers before '
		.. 'design questions and says what it checked; "quick" only reads what an answer depends on',
	default = "thorough",
	choices = { "thorough", "quick" },
})

greed.option.define({
	name = "agent-thoughts",
	doc = "Show what agents think in their transcripts, each thought folded to its first line (tab unfolds it); /thoughts switches it",
	default = true,
})

greed.option.define({
	name = "agent-workspace-edits",
	needs = "eval",
	doc = "Let agents in a workspace of their own edit, move and delete files there without asking",
	default = true,
})

--- A rule that answers an agent's question for you: an option's id, or nil
--- to leave it to the next rule, and in the end to you.
export type Policy = (s: Session, permission: session.Permission) -> string?

local policies: { Policy } = {}

--- Adds a rule that answers agents' questions for you. Rules added later
--- are asked first. It goes when the plugin (or config) that added it
--- does, or when what it returns is called.
function M.policy(rule: Policy): () -> ()
	table.insert(policies, 1, rule)
	local remove = core.registry.remover(policies, rule)
	greed.plugin.cleanup(remove)
	return remove
end

-- The option of `kind` ("allow_once", ...) among a question's, if any.
local function option_of(permission: session.Permission, kind: string): string?
	for _, option in permission.options do
		if option.kind == kind then
			return option.id
		end
	end
	return nil
end

-- What the agent does in a workspace of its own is for you to bring in or
-- not, so its edits there needn't wait for you. Only there: an edit that
-- doesn't say which files it touches, or touches one elsewhere, asks.
local EDITS = { edit = true, delete = true, move = true }
local function workspace_edits(s: Session, permission: session.Permission): string?
	local locations = permission.locations
	if
		s.workspace == nil
		or not EDITS[permission.kind or ""]
		or greed.option.get("agent-workspace-edits") ~= true
		or locations == nil
		or session.outside(s, locations)
	then
		return nil
	end
	return option_of(permission, "allow_once")
end

-- The option a rule picks for `permission`, and why, the rules you added
-- first, then auto mode's.
local function decide(s: Session, permission: session.Permission): (string?, string?)
	for _, rule in policies do
		local chosen = rule(s, permission)
		if chosen then
			return chosen, nil
		end
	end
	if permission.fine and permission.command then
		-- It needs no model to judge it.
		return option_of(permission, "allow_once"), permission.fine
	end
	local verdict, why = auto.decide(s, permission)
	local option = if verdict == "allow"
		then option_of(permission, "allow_once")
		elseif verdict == "block" then option_of(permission, "reject_once")
		else nil
	if option then
		if verdict == "block" and why and s.driver == nil and not s.served then
			-- An ACP agent's answer can only be an option: why goes to it
			-- as the next message, once its turn ends, to find another way.
			session.queue(s, `{permission.title}: {auto.refusal(why)}`, true)
		end
		return option, why
	end
	local edits = workspace_edits(s, permission)
	if edits == nil and permission.fine then
		return option_of(permission, "allow_once"), permission.fine
	end
	-- Left to you: why goes with the question.
	return edits, if edits then nil else why
end

-- Sessions, oldest first, and each transcript's session by buffer id.
local sessions: { Session } = {}
local by_buffer: { [number]: Session } = {}
-- The agent each session runs, by session id, for forking it.
local agent_of: { [number]: Agent } = {}
local buffers: { [number]: greed.Buffer } = {}
-- When each session last did something, in seconds since 1970.
local active: { [number]: number } = {}

-- The terminal of each session of Claude Code in a terminal, by session id
-- (see `in_terminal`): its buffer shows it instead of a transcript.
local terms: { [number]: terminal.Term } = {}

-- Who hears that a session changed, after a burst settles.
local listeners: { (s: Session) -> () } = {}

-- Keeps `s` as it is now, to take up again.
local function kept_now(s: Session)
	if native.drives(s) then
		native.keep_now(s)
	else
		saved.keep(s)
	end
end

-- Redraws everything that shows `s`, soon: changes come in bursts while an
-- agent streams.
local queued: { [number]: boolean } = {}
-- Each session's status when last redrawn, to tell when a turn ends.
local last_status: { [number]: string } = {}
local function changed(s: Session)
	active[s.id] = os.time()
	if queued[s.id] then
		return
	end
	queued[s.id] = true
	greed.spawn(function()
		greed.sleep(20)
		queued[s.id] = nil
		local buffer = buffers[s.id]
		local shown = buffer and buffer:valid() and terms[s.id] == nil
		if shown then
			xpcall(transcript.render, function(err: any)
				greed.debug.log(`drawing the transcript failed: {err}`)
			end, buffer, s)
		end
		-- Waiting for you: the status says so, and its float, if it has one.
		core.attention.set(
			`agent-session:{s.id}`,
			if s.status == "waiting"
				then {
					label = saved.title(s),
					reason = "waits for your answer",
					buffer = if shown then buffer else nil,
					asks = true,
				}
				else nil
		)
		list.render()
		participants.draw(sessions)
		saved.keep(s)
		core.registry.tell(listeners, s)
		-- A turn just ended in a workspace of its own: did another agent
		-- change the same files?
		local was = last_status[s.id]
		last_status[s.id] = s.status
		if was ~= s.status then
			core.objects.changed(`agent-session:{s.id}`)
		end
		if was == "working" and s.status == "idle" and s.workspace then
			overlap.check(s, sessions)
		end
		-- Once it has answered, a model names it.
		if s.status == "idle" then
			titles.name(s, function()
				kept_now(s)
				changed(s)
			end)
		end
	end)
end

-- `named`, numbered from 2 while sessions have it, to name a new one.
local function fresh_name(named: string): string
	local name, count = named, 1
	local function taken(): boolean
		for _, other in sessions do
			if other.name == name then
				return true
			end
		end
		return false
	end
	while taken() do
		count += 1
		name = `{named} {count}`
	end
	return name
end

-- What agents' tools ask you (risky calls through their `greed mcp`, a
-- memory to keep) is asked in their session, found by the key it was
-- started with (`GREED_AGENT_SESSION`; Greed's own agent's caller has it).
agent_api.asker(function(key: string, question: agent_api.Question): (boolean?, string?, boolean?)
	for _, s in sessions do
		if s.asks_key == key and s.status ~= "exited" then
			local title = if question.why
				then `{question.title}: {question.why}`
				else question.title
			local options, answers = session.ONCE, question.answers
			if answers then
				local no = table.clone(options[2])
				no.name = answers.no
				if answers.yes then
					local yes = table.clone(options[1])
					yes.name = answers.yes
					options = { yes, no }
				else
					options = { no }
				end
			elseif question.lasting then
				options = { options[1], session.FOR_THE_SESSION, options[2] }
			end
			-- session.ask adds the question's entry first thing. It stops
			-- waiting when the call is taken back, as when its `greed mcp` goes.
			local at = #s.entries + 1
			local function unanswered(): any
				local entry = s.entries[at]
				return if entry and entry.permission and entry.chosen == nil then entry else nil
			end
			local stop = agent_api.if_taken_back(function()
				local entry = unanswered()
				if entry then
					entry.permission.answer:send(nil)
				end
			end)
			local in_editor = false
			if question.withdraw then
				question.withdraw(function()
					local entry = unanswered()
					if entry then
						in_editor = true
						entry.permission.answer:send(nil)
					end
				end)
			end
			local chosen, note = session.ask(
				s,
				title,
				question.kind,
				options,
				nil,
				true,
				nil,
				nil,
				question.preview,
				answers ~= nil
			)
			stop()
			if in_editor then
				s.entries[at].chosen = "answered in the editor"
				s.changed()
			end
			-- An ACP agent gets your note as the next prompt instead.
			return chosen == "once" or chosen == "always",
				if s.driver or s.served then note else nil,
				chosen == "always"
		end
	end
	return nil, nil, nil
end)

-- What an agent's tools put in front of you outside its chat (code to
-- approve, questions on a page, changes to review): its session waits on
-- you meanwhile, as when it asks in the chat.
agent_api.on_wait(function(call, wait, over)
	for _, s in sessions do
		if call.agent_session and s.asks_key == call.agent_session then
			if over then
				session.waited(s, wait)
			elseif s.status ~= "exited" then
				session.wait(s, wait, call)
			end
		end
	end
end)

-- How one that only looks does: the tools it has besides those that look,
-- and `alone` with nobody to ask (`read_only`).
type Look = { also: { [string]: boolean }?, alone: Alone? }

-- Starts a session of `agent` in `workspace` (or the project at `root`),
-- with `extra` saying what to take up or fork: the agent's session id to
-- fork, or for Greed's own agent the session itself (`from`), and the
-- model to use over the agent's own. With `look`, it only looks: an agent
-- program runs with none of its own tools then, and those Greed's own has.
local function launch(
	agent: Agent,
	root: string,
	workspace: session.Workspace?,
	extra: {
		load: string?,
		fork: string?,
		from: Session?,
		entries: { session.Entry }?,
		model: string?,
		look: Look?,
	}?
): (Session?, string?)
	local command = agents.command_of(agent)
	if command == nil then
		return nil, agents.missing(agent)
	end
	local look = if extra then extra.look else nil
	local serve = if look then agent.serve else nil
	-- Unguessable: with it, a client's risky calls are asked in this session.
	local key = (if serve then agent_api.SERVED else "") .. greed.hash.random(16)
	local servers = if agent.native
		then {}
		else M.servers(greed.session.current(), greed.session.program(), key)
	if look and not agent.native then
		if serve == nil then
			return nil, `{agent.title or agent.name} can't be kept to only looking`
		elseif #servers == 0 then
			return nil,
				`{agent.title or agent.name} needs Greed's tools to look with: switch agent-greed-tools on`
		end
	end
	local name = fresh_name(agent.title or agent.name)
	local model = (extra and extra.model) or agent.model
	local s: Session
	local function decides(permission: session.Permission): (string?, string?)
		return decide(s, permission)
	end
	-- An agent that exits as it starts changes before it's listed; listing it
	-- shows that.
	local function changes()
		if s ~= nil then
			changed(s)
		end
	end
	if agent.native then
		local started, err = native.start({
			name = name,
			agent = agent.name,
			root = root,
			workspace = workspace,
			role = model,
			resume = extra and extra.load,
			from = extra and extra.from,
			entries = extra and extra.entries,
			decide = decides,
			changed = changes,
		})
		if started == nil then
			return nil, err
		end
		s = started
	else
		s = session.start({
			name = name,
			agent = agent.name,
			command = command,
			root = root,
			cwd = if workspace then workspace.path else root,
			workspace = workspace,
			servers = servers,
			decide = decides,
			load = extra and extra.load,
			fork = extra and extra.fork,
			entries = extra and extra.entries,
			serve = if serve
				then function(starting: Session): agents.Serve
					return serve(native.told(starting))
				end
				else nil,
			model = if serve then model else nil,
			changed = changes,
		})
	end
	if look and agent.native then
		native.read_only(s, look.also, look.alone)
	elseif look then
		native.lend(s, key, look.also, look.alone)
	end
	table.insert(sessions, s)
	s.asks_key = key
	local caller = native.caller(s)
	if caller then
		caller.agent_session = key
	end
	agent_of[s.id] = agent
	active[s.id] = os.time()
	local buffer = transcript.create(s)
	buffers[s.id] = buffer
	by_buffer[buffer:id()] = s
	list.render()
	-- Those listening hear of it now, not first when it does something.
	changed(s)
	if model and not agent.native and not look then
		-- The model asked for, once the agent says which it has.
		greed.spawn(function()
			if session.ready(s) and s.model ~= model then
				local ok, err = session.set_model(s, model)
				if not ok then
					say(`{s.name} can't use the model {model}: {err}`)
				end
			end
		end)
	end
	return s, nil
end

--- Starts a session of `agent` for the project at `root`, in a workspace
--- of its own if `own` is set.
function M.start(agent: Agent, root: string, own: boolean?): (Session?, string?)
	local workspace = nil
	if own then
		local made, err = workspaces.make(root, agent.name)
		if made == nil then
			return nil, err
		end
		workspace = made
	end
	return launch(agent, root, workspace)
end

--- Starts a session of `agent` for the project at `root` that only looks
--- from its start (`read_only`), on `model` if given: a role for Greed's own
--- agent, else one of the agent's. An agent program runs with none of its own
--- tools then, and the ones Greed's own has, by the same rules; not every
--- one can. Nil and why when it can't.
function M.start_looking(
	agent: Agent,
	root: string,
	also: { [string]: boolean }?,
	alone: Alone?,
	model: string?
): (Session?, string?)
	if agent.native and model and models.roles[model] == nil then
		return nil, `no model plays the role "{model}"`
	end
	return launch(agent, root, nil, { look = { also = also, alone = alone }, model = model })
end

-- How a session going on from `s` only looks, if `s` does: with the same
-- tools, and you there to ask.
local function looks_as(s: Session): Look?
	local also = native.looking(s)
	return if also then { also = also } else nil
end

-- Claude Code run in a terminal, in a workspace of its own (`space i W`):
-- listed with the other sessions so its work comes back the same way (d,
-- R, b, x). You talk to it in its terminal; taken up again, it runs
-- `claude --continue` there.
local IN_TERMINAL = "claude-terminal"

local TERMINAL: session.Driver = {
	prompt = function()
		return false, "it runs in its terminal; type there"
	end,
	cancel = function() end,
	set_model = function()
		return false, "pick its model in Claude Code"
	end,
	stop = function(s)
		local term = terms[s.id]
		terms[s.id] = nil
		if term and terminal.is_open(term) then
			terminal.close(term)
		end
		agent_api.claude.forget_folder(s.cwd)
	end,
}

-- Starts Claude Code in a terminal in `ws`, a workspace of the project at
-- `root`, with `extra` arguments, as a session titled `title`.
local function in_terminal(
	root: string,
	ws: session.Workspace,
	extra: { string }?,
	title: string?
): (Session?, string?)
	local ok, term = pcall(agent_api.claude.open, ws.path, extra)
	if not ok then
		return nil, `can't start Claude Code: {term}`
	end
	local s: Session
	s = session.start_driven({
		name = fresh_name("Claude Code"),
		agent = IN_TERMINAL,
		root = root,
		cwd = ws.path,
		workspace = ws,
		changed = function()
			changed(s)
		end,
		driver = TERMINAL,
	})
	-- What it's kept by: Claude Code keeps its own by folder.
	s.session_id = ws.name
	if title then
		table.insert(s.entries, { kind = "user", text = title })
	end
	terms[s.id] = term
	table.insert(sessions, s)
	active[s.id] = os.time()
	buffers[s.id] = term.buffer
	by_buffer[term.buffer:id()] = s
	changed(s)
	return s, nil
end

-- A session's terminal ended: it's exited, to take up again from the list.
greed.on("terminal.exited", function(event)
	for id, term in terms do
		if term.terminal == event.terminal then
			terms[id] = nil
			for _, s in sessions do
				if s.id == id then
					s.status = "exited"
					changed(s)
				end
			end
		end
	end
end)

--- Starts Claude Code in a terminal, in a workspace of its own for the
--- project at `root`, on `prompt` if given. It's listed with the other
--- sessions, and its work comes back the same way.
function M.claude_in_workspace(root: string, prompt: string?): (Session?, string?)
	local ws, err = workspaces.make(root, "claude")
	if ws == nil then
		return nil, err
	end
	-- Told where it works and how its work gets back, as Greed's own agent is.
	local args = { "--append-system-prompt", workspaces.note(ws, root) }
	if prompt then
		table.insert(args, prompt)
	end
	local s, start_err = in_terminal(root, ws, args, prompt)
	if s == nil then
		workspaces.remove({ root = root, workspace = ws })
	end
	return s, start_err
end

--- The sessions you can take up again for the repository of `root`, in any
--- of its workspaces, newest first, leaving out the ones running now.
function M.saved(root: string): { Saved }
	return saved.list(root, sessions)
end

--- Takes up a session kept from before, in a new transcript: an ACP agent
--- tells the conversation again, Greed's own reads back what it kept. It
--- works where it did, or in `here`, another workspace of its repository:
--- only Greed's own sessions can move, since other agents keep theirs by
--- folder.
function M.resume(entry: Saved, here: string?): (Session?, string?)
	if entry.agent == IN_TERMINAL then
		local ws = entry.workspace
		if ws == nil or not greed.fs.stat(ws.path) then
			return nil, `its workspace is gone{if ws then ": " .. ws.path else ""}`
		end
		local title = if entry.title ~= saved.UNTITLED then entry.title else nil
		return in_terminal(entry.root, ws, { "--continue" }, title)
	end
	local agent = agents.named(entry.agent)
	if agent == nil then
		return nil, `no agent called {entry.agent} is registered`
	end
	local ws = entry.workspace
	local root = entry.root
	if here and here ~= root then
		if not agent.native then
			return nil, `{agent.title or agent.name} keeps its sessions by folder`
		elseif ws then
			return nil, "it works in a workspace of its own"
		elseif vcs.repo.identity(here) ~= vcs.repo.identity(root) then
			return nil, "that isn't a workspace of its repository"
		end
		root = here
	end
	if ws and not greed.fs.stat(ws.path) then
		return nil, `its workspace is gone: {ws.path}`
	end
	-- Greed's own agent keeps what it may with what was said.
	local look: Look? = nil
	if entry.looks_only and not agent.native then
		local also: { [string]: boolean } = {}
		for _, name in entry.looks_only do
			also[name] = true
		end
		look = { also = also } :: Look
	end
	local s, why = launch(agent, root, ws, { load = entry.session_id, look = look })
	if s then
		s.named = s.named or entry.named
		s.about = s.about or entry.about
	end
	return s, why
end

--- Forks `s`: a new session that starts with everything said so far, in a
--- workspace of its own made from `s`'s if it has one.
function M.fork(s: Session): (Session?, string?)
	local agent = agent_of[s.id]
	if s.agent == IN_TERMINAL then
		return nil, "Claude Code in a terminal can't be forked here"
	elseif agent == nil or s.session_id == nil then
		return nil, "it hasn't started yet"
	elseif agent.native and (s.status == "working" or s.status == "waiting") then
		-- Its conversation is half way through a turn.
		return nil, "it's working; wait for it or stop it first"
	end
	local workspace = nil
	if s.workspace then
		local made, err = workspaces.make(s.root, agent.name, s.workspace)
		if made == nil then
			return nil, err
		end
		workspace = made
	end
	local entries: { session.Entry } = {}
	for _, entry in s.entries do
		local copy = table.clone(entry)
		-- Folding one shouldn't fold the other.
		if entry.tool then
			copy.tool = table.clone(entry.tool)
		end
		table.insert(entries, copy)
	end
	table.insert(entries, { kind = "note", text = `forked from {s.name}` })
	-- Greed's own agent goes on from the session itself; others fork theirs.
	if agent.native then
		return launch(agent, s.root, workspace, { from = s, entries = entries })
	end
	return launch(
		agent,
		s.root,
		workspace,
		{ fork = s.session_id, entries = entries, look = looks_as(s) }
	)
end

--- Where a transcript shows: a panel on the right, a pane of the tab, a
--- tab of its own or a floating view.
export type Placement = "panel" | "pane" | "tab" | "float"

-- The transcript of `s`, made again if it was closed (with :bc, say).
local function buffer_of(s: Session): greed.Buffer
	local buffer = buffers[s.id]
	if buffer and buffer:valid() then
		return buffer
	elseif s.agent == IN_TERMINAL then
		error("its terminal has ended; take it up again from the list (space i l)", 0)
	elseif buffer then
		by_buffer[buffer:id()] = nil
	end
	local made = transcript.create(s)
	buffers[s.id] = made
	by_buffer[made:id()] = s
	return made
end

-- Whether `view` is shown the way `where` says.
local function shown_as(view: greed.View, where: Placement): boolean
	local floating = view:float_spec() ~= nil
	if where == "float" or where == "panel" then
		return floating == (where == "float") and not view:is_pane()
	elseif not view:is_pane() then
		return false
	elseif where == "pane" then
		return true
	end
	for _, tab in greed.tab.list() do
		if #tab.panes == 1 and tab.panes[1] == view then
			return true
		end
	end
	return false
end

-- The panes' sizes as they're split, by view id, for those split since
-- they were last drawn.
type Sizes = { [number]: { rows: number, cols: number } }

-- A new pane showing `buffer`, split from the tab's biggest along its
-- longer side.
local function split(buffer: greed.Buffer, sizes: Sizes): greed.View
	local tab = greed.tab.current()
	local best, most = tab.active, { rows = 0, cols = 0 }
	for _, pane in tab.panes do
		local rows, cols = pane:size()
		local size = sizes[pane:id()] or { rows = rows or 24, cols = cols or 80 }
		if size.rows * size.cols > most.rows * most.cols then
			best, most = pane, size
		end
	end
	local side: panes.Direction = panes.split_side(most.rows, most.cols)
	local view = best:split(side, buffer)
	local half = if side == "right"
		then { rows = most.rows, cols = most.cols // 2 }
		else { rows = most.rows // 2, cols = most.cols }
	sizes[best:id()] = half
	sizes[view:id()] = half
	return view
end

-- The title of a panel or float showing the agent `name`, as
-- `agent-pane-title` says.
local function pane_title(name: string): string?
	return if greed.option.get("agent-pane-title") ~= false then name else nil
end

local function open_in(
	buffer: greed.Buffer,
	name: string,
	where: Placement,
	sizes: Sizes
): greed.View
	local title = pane_title(name)
	if where == "panel" then
		return greed.panel(buffer, { side = "right", width = "45%", title = title })
	elseif where == "float" then
		return panes.floats.show(buffer, { title = title })
	elseif where == "tab" then
		greed.tab.rename(greed.tab.new(buffer), name)
		return greed.tab.current().active
	end
	return split(buffer, sizes)
end

-- What a row of the list shows: a session's transcript, or the terminal an
-- agent runs in, called `name`.
type Shown = { buffer: greed.Buffer, name: string, terminal: boolean }

local function shown_of(s: Session): Shown
	return { buffer = buffer_of(s), name = s.name, terminal = terms[s.id] ~= nil }
end

-- A pane or panel showing another agent, as `where` says, for one to take
-- its place as files do: the pane you're in, else one in the tab, or the
-- panel.
local function agent_view(where: Placement): greed.View?
	if where ~= "pane" and where ~= "panel" then
		return nil
	end
	local function agent(view: greed.View): boolean
		return by_buffer[view:buffer():id()] ~= nil and shown_as(view, where)
	end
	local here = greed.view()
	if agent(here) then
		return here
	end
	local panes = greed.tab.current().panes
	for _, buffer in greed.buffers() do
		if by_buffer[buffer:id()] == nil then
			continue
		end
		for _, view in buffer:views() do
			local near = where == "panel" or table.find(panes, view) ~= nil
			if near and agent(view) then
				return view
			end
		end
	end
	return nil
end

-- Shows `shown` as `where` says, moving it there from wherever else it
-- shows, or where it shows already (if nowhere, a terminal in a pane, a
-- transcript as `agent-opens-in` says). In a pane or panel, it takes the
-- place of an agent shown there; several placed together (`sizes`) each
-- get their own.
local function place(shown: Shown, where: Placement?, sizes: Sizes?): greed.View
	local buffer = shown.buffer
	local before = buffer:views()
	local found: greed.View? = nil
	for _, old in before do
		if where == nil or shown_as(old, where) then
			found = old
			break
		end
	end
	-- A terminal goes in a pane, as it started.
	local fallback: Placement = if shown.terminal
		then "pane"
		else greed.option.get("agent-opens-in") :: any
	local target: Placement = where or fallback
	local swap = if found == nil and sizes == nil then agent_view(target) else nil
	if swap then
		swap:show(buffer)
		swap:set_title(pane_title(shown.name))
	end
	local view = found or swap or open_in(buffer, shown.name, target, sizes or {})
	if found == nil then
		-- Closing a view leaves the session running; the last pane can't
		-- close, and goes on showing it.
		for _, old in before do
			old:close()
		end
	end
	view:focus()
	if shown.terminal then
		terminal.enter(view)
	else
		transcript.focus_prompt(view)
	end
	return view
end

-- Shows each of `several` as `where` says: several panes split the
-- biggest pane each time, and several tabs are one tab with a pane each.
local function place_all(several: { Shown }, where: Placement)
	local sizes: Sizes = {}
	for i, shown in several do
		place(shown, if where == "tab" and i > 1 then "pane" else where, sizes)
	end
end

--- Shows the transcript of `s` with the cursor in its prompt: as `where`
--- says, moving it there from where it showed, or without `where`, where
--- it shows already, or else in a panel on the right. Closing its view
--- leaves the session running.
function M.show(s: Session, where: Placement?)
	place(shown_of(s), where)
	background.seen(s)
end

--- Shows the transcripts of `several` as `where` says, each moved there:
--- several panes split the biggest pane each time, and several tabs are
--- one tab with a pane each.
function M.show_all(several: { Session }, where: Placement)
	local all: { Shown } = {}
	for _, s in several do
		table.insert(all, shown_of(s))
	end
	place_all(all, where)
end

--- Every session, oldest first.
function M.sessions(): { Session }
	return table.clone(sessions)
end

--- The session whose transcript `buffer` is.
function M.of(buffer: greed.Buffer): Session?
	return by_buffer[buffer:id()]
end

--- What tells `s` apart: the name you gave it, else the first line of
--- what it was asked first, else `UNTITLED`.
M.title = saved.title
M.UNTITLED = saved.UNTITLED

--- Names `s` `title`, which the list, its transcript and a room following
--- it show; empty goes back to what it was first asked. Kept with it.
function M.rename(s: Session, title: string?)
	local trimmed = core.text.trim(title or "")
	s.named = if trimmed == "" then nil else trimmed
	kept_now(s)
	changed(s)
end

--- Adds a slash command to every transcript's box, like `/remote`: `/name`
--- runs the editor command `c.command` there. It goes when the plugin
--- that added it does.
function M.slash_command(c: slash.Command)
	greed.plugin.cleanup(core.registry.put(slash.COMMANDS, c))
end

-- The chat commands that make sense from elsewhere, like a chat room
-- following a session: those that change the session, nothing that
-- opens something in the editor.
local FROM_ELSEWHERE = { "model", "effort", "mode", "auto", "compact", "rename" }

-- Greed's chat commands `s` has that `M.slash` runs.
local function from_elsewhere(s: Session): { slash.Command }
	local found: { slash.Command } = {}
	for _, name in FROM_ELSEWHERE do
		local c = slash.find(s, `/{name}`)
		if c then
			table.insert(found, c)
		end
	end
	return found
end

--- What can follow a slash in what's written to `s` from elsewhere:
--- Greed's chat commands `M.slash` runs, `/resume`, then the agent's own,
--- each once, with what it does and what it takes, `choices` when that's
--- picked from a list.
function M.slash_commands(s: Session): { slash.Listed }
	local out: { slash.Listed } = {}
	local taken: { [string]: boolean } = {}
	for _, c in from_elsewhere(s) do
		taken[c.name] = true
		table.insert(out, {
			name = c.name,
			description = c.doc,
			hint = c.hint,
			choices = if c.choices then true else nil,
		})
	end
	-- Picked from a list only, so `M.slash` doesn't run it.
	local resume = slash.find(s, "/resume")
	if resume then
		taken.resume = true
		table.insert(out, { name = resume.name, description = resume.doc, choices = true })
	end
	local offered: { session.Command } = s.commands or {}
	for _, c in offered do
		if not taken[c.name] then
			table.insert(out, { name = c.name, description = c.description, hint = c.hint })
		end
	end
	return out
end

--- The chat commands `s` has that `M.slash` runs, as `/name hint: doc`
--- lines, for saying what there is.
function M.slash_help(s: Session): string
	local lines: { string } = {}
	for _, c in from_elsewhere(s) do
		local hint = if c.hint then ` {c.hint}` else ""
		table.insert(lines, `/{c.name}{hint}: {c.doc}`)
	end
	return table.concat(lines, "\n")
end

--- Runs `text` for `s` if it's one of its chat commands that make sense
--- from elsewhere (`/model opus`, `/effort high`), as a chat room following
--- `s` does with what you write: true and what it said, a command without
--- what it takes saying what there is to pick. False for any other text,
--- which goes to the agent. It waits until the command has finished.
function M.slash(s: Session, text: string): (boolean, string?)
	local c, arg = slash.find(s, text)
	if c == nil then
		return false, nil
	end
	if not table.find(FROM_ELSEWHERE, c.name) then
		return true, `/{c.name} works in Greed itself`
	end
	if arg == nil and c.choices == nil and c.hint then
		return true, `/{c.name} {c.hint}`
	end
	local said: { string } = {}
	remote_for, remote_said = s, said
	local ok, err = pcall(function()
		greed.run(c.command, { args = if arg then { arg } else {}, wait = true })
	end)
	remote_for, remote_said = nil, nil
	if not ok then
		return true, `/{c.name} failed: {err}`
	end
	if #said == 0 and arg then
		-- What it's set to now, where it says.
		local choices: { slash.Choice } = if c.choices then c.choices(s) else {}
		for _, choice in choices do
			if choice.now then
				table.insert(said, `{c.name}: {choice.label}`)
			end
		end
	end
	return true, if #said > 0 then table.concat(said, "\n") else `/{c.name} done`
end

--- Calls `listener` with each session that changed, a moment after a burst
--- of changes settles. It goes when the plugin that added it does.
function M.on_changed(listener: (s: Session) -> ())
	greed.plugin.cleanup(core.registry.put(listeners, listener))
end

--- Sends `text` to `s` once it has started, waiting for its turn to end. The
--- transcript shows `shown` in its place when given, like the question for
--- instructions built around it.
function M.prompt(s: Session, text: string, shown: string?): (boolean, string?)
	if s.status == "starting" and not session.ready(s) then
		return false, s.failed or "the agent isn't running"
	end
	return session.prompt(s, text, nil, shown)
end

--- Compacts the conversation of `s`, a session of Greed's own agent: the
--- model summarises all but its last few turns, which saves room in its
--- context. It happens by itself near the model's limit.
M.compact = native.compact

--- Switches tool group `group` on for `s`, a session of Greed's own agent,
--- as the agent would with the tools tool, e.g. to start it with the tools
--- a task needs.
M.switch_on = native.switch_on

--- Gives `s`, a session of Greed's own agent, only the tools in `calls`,
--- each for as many calls as it says: an agent with one job.
M.limit = native.limit

--- Has `s`, a session of Greed's own agent or one started to only look
--- (`start_looking`), only look from now on, with the tools named in `also`
--- besides, and `alone` when nobody is there to ask.
M.read_only = native.read_only
M.looks_only = native.looks_only

--- Tells this session's agents that only look who they are, in place of
--- being the project's coding agent, until the plugin that said so goes.
M.introduce = native.introduce

--- Has `s` use the model `id`, as alt-M picks one: for Greed's own agent
--- a role ("fast") or any model a provider lists. False and why when it
--- can't.
M.set_model = session.set_model

--- The caller Greed's tools get from `s`, a session of Greed's own agent or
--- one started to only look, so a tool can tell which session calls it.
M.caller_of = native.caller

--- Brings what `s` changed in its workspace into yours: with jj its change
--- is squashed into your working copy, with git its diff is applied.
M.bring = workspaces.bring

--- Stops the agent of `s`, keeping its transcript, its workspace and the
--- session to take up again.
function M.stop(s: Session)
	session.stop(s)
	changed(s)
end

-- Takes `s` out of the sessions, its transcript going once nothing shows it.
local function drop(s: Session)
	local index = table.find(sessions, s)
	if index then
		table.remove(sessions, index)
	end
	core.attention.set(`agent-session:{s.id}`, nil)
	native.unlend(s)
	overlap.forget(s)
	last_status[s.id] = nil
	local buffer = buffers[s.id]
	buffers[s.id] = nil
	if buffer then
		by_buffer[buffer:id()] = nil
		-- A terminal's closes with it.
		if buffer:valid() then
			buffer:set_kept(false)
		end
	end
end

-- The sessions kept for the project, as the list last read them.
local kept: { root: string, entries: { Saved } }? = nil

--- Stops `s` and, if it had a workspace, removes it.
function M.close(s: Session)
	saved.remember(s, true)
	session.stop(s)
	workspaces.remove(s)
	drop(s)
	kept = nil
	list.render()
	participants.draw(sessions)
end

-- The repository of each folder, as sessions are listed by it.
local repositories: { [string]: string } = {}
local function repository(root: string): string
	local key = repositories[root]
	if key == nil then
		key = vcs.repo.identity(root)
		repositories[root] = key
	end
	return key
end

-- What the agent of kept session `entry` is called.
local function agent_title(entry: Saved): string
	local agent = agents.named(entry.agent)
	return if agent
		then agent.title or agent.name
		elseif entry.agent == IN_TERMINAL then "Claude Code"
		else entry.agent
end

-- What `s` waits on you for, when it does.
local function asked_title(s: Session): string?
	local pending = session.pending(s)
	local newest = pending[#pending]
	local other = session.waits_on(s)
	return if newest then newest.title elseif other then other.what else nil
end

-- Where `row` goes in the list of the repository `key`: what waits for you,
-- then the repository's, then the rest, then what isn't running.
local function rank(row: list.Row, key: string): number
	if row.status == "waiting" then
		return 1
	elseif row.status == "saved" or row.status == "exited" then
		return 4
	end
	return if row.elsewhere == nil and repository(row.root) == key then 2 else 3
end

-- The list's rows, for the project at `root`: every agent running, here
-- and elsewhere, and the sessions its repository keeps, by `rank`, within
-- it that project's first, then the newest.
local function rows(root: string): { list.Row }
	local entries: { Saved }
	if kept and kept.root == root then
		entries = kept.entries
	else
		entries = saved.list(root, {})
		kept = { root = root, entries = entries }
	end
	local key = repository(root)
	local out: { list.Row } = {}
	local running: { [string]: boolean } = {}
	-- The terminals sessions run in, which show as those sessions.
	local of_sessions: { [terminal.Term]: boolean } = {}
	for _, s in sessions do
		if s.session_id then
			running[s.session_id] = true
		end
		local term = terms[s.id]
		if term then
			of_sessions[term] = true
		end
		-- Claude Code in a terminal says how it's doing through its hooks.
		local status: string = if term
				and term.agent
				and s.status == "idle"
			then term.agent.state
			else s.status
		table.insert(out, {
			key = string.format("s%08d", s.id),
			session = s,
			agent = s.name,
			title = saved.title(s),
			-- A turn that failed shows as failed, with why, until the next.
			status = if s.failed and s.status == "idle" then "failed" else status,
			reason = if s.status == "idle" or s.status == "exited"
				then s.failed
				else asked_title(s),
			time = active[s.id] or os.time(),
			tokens = s.tokens,
			progress = session.progress(s),
			root = s.root,
			workspace = s.workspace and s.workspace.name,
		})
	end
	-- Agents in other terminals, like the Claude Code pane or one you
	-- started yourself.
	for _, term in terminal.agents() do
		local agent = term.agent
		local folder = term.terminal:cwd()
		local at = if folder then core.project.root(folder) else nil
		if agent and at and not of_sessions[term] then
			table.insert(out, {
				key = `t{term.buffer:id()}`,
				terminal = term,
				agent = agent.name,
				title = term.terminal:title() or term.command,
				status = agent.state :: string,
				time = agent.since,
				root = at,
			})
		end
	end
	-- Those of your other sessions, here and on other machines.
	for _, found in agent_api.elsewhere.list() do
		if found.conversation then
			running[found.conversation] = true
		end
		table.insert(out, {
			key = `e{found.key}`,
			elsewhere = found,
			agent = found.label,
			title = found.title or "",
			status = found.status,
			reason = found.reason,
			time = found.since or os.time(),
			root = "",
		})
	end
	for _, entry in entries do
		if not running[entry.session_id] then
			table.insert(out, {
				key = `k{entry.session_id}`,
				saved = entry,
				agent = agent_title(entry),
				title = entry.title,
				status = "saved",
				time = entry.time,
				tokens = entry.tokens,
				root = entry.root,
				workspace = entry.workspace and entry.workspace.name,
			})
		end
	end
	local ranks: { [list.Row]: number } = {}
	for _, row in out do
		ranks[row] = rank(row, key)
	end
	table.sort(out, function(a: list.Row, b: list.Row)
		local here_a, here_b = a.root == root, b.root == root
		if ranks[a] ~= ranks[b] then
			return ranks[a] < ranks[b]
		elseif here_a ~= here_b then
			return here_a
		elseif a.time ~= b.time then
			return a.time > b.time
		end
		return a.key > b.key
	end)
	return out
end
list.source(rows)

-- An agent in a terminal changed how it's doing: its row shows it.
core.objects.on_changed(function(id)
	if string.sub(id, 1, 9) == "terminal:" then
		list.render()
	end
end)

agent_api.elsewhere.on_changed(list.render)

--- Opens the list of your agents, everywhere, with the sessions the
--- repository of the project at `root` keeps to take up again, in any of
--- its workspaces. Without `root`, it's the project of the transcript or
--- file you're in.
function M.list(root: string?)
	local s = by_buffer[greed.view():buffer():id()]
	kept = nil
	list.open(root or (s and s.root) or core.project.root())
end

-- The session of a row, taken up first when it's kept or it exited, in
-- place of the one that exited (in the views that show it); in `here` if
-- given, as `M.resume` does.
local function take_up(row: list.Row, here: string?): (Session?, string?)
	local s = row.session
	if s and s.status ~= "exited" then
		return s, nil
	end
	local entry: Saved? = row.saved
	if entry == nil and s and s.session_id then
		local exited: Saved = {
			agent = s.agent,
			root = s.root,
			workspace = s.workspace,
			session_id = s.session_id,
			title = row.title,
			time = row.time,
		}
		entry = exited
	end
	if entry == nil then
		-- It exited before it started: there's only its transcript to show.
		return s, nil
	end
	-- Out of the sessions first, so the one taken up has its name.
	local index = if s then table.find(sessions, s) else nil
	if s and index then
		table.remove(sessions, index)
	end
	local again, err = M.resume(entry, here)
	if again == nil then
		if s and index then
			table.insert(sessions, index, s)
		end
		return nil, err
	end
	local old = s and buffers[s.id]
	if s and old and old:valid() then
		local new = buffer_of(again)
		for _, view in old:views() do
			view:show(new)
		end
	end
	if s then
		drop(s)
	end
	kept = nil
	return again, nil
end

-- The session `ctx` is about: the transcript it's in, or the list's line.
-- A line of an agent in a terminal or elsewhere has none, and says what it
-- takes.
local function current(ctx: greed.Context): Session?
	local s = remote_for or by_buffer[ctx.buffer:id()]
	if s then
		return s
	end
	local row = list.at_cursor(ctx)
	if row and row.terminal then
		say(`{row.agent} runs in a terminal: enter and p t w s show it, x closes it`)
	elseif row and row.elsewhere then
		say(`{row.agent} is in {row.elsewhere.place}: enter goes there, ctrl-a does more`)
	end
	return row and row.session
end

-- Does `name` to the agent `there`, in another session, if that can be
-- done from here.
local function act_there(there: agent_api.Elsewhere, name: string)
	for _, action in there.actions do
		if action.name == name then
			action.run()
			return
		end
	end
	say(`can't {name} {there.label} from here: enter goes to {there.place}`)
end

-- What to show of the rows chosen in the list, or of the transcript `ctx`
-- is in: sessions' transcripts, taken up first where they need to be, and
-- the terminals agents run in.
local function chosen_shown(ctx: greed.Context): { Shown }
	local out: { Shown } = {}
	local s = by_buffer[ctx.buffer:id()]
	if s then
		return { shown_of(s) }
	end
	for _, row in list.chosen(ctx) do
		local term = row.terminal
		if row.elsewhere then
			say(`{row.agent} is in {row.elsewhere.place}: enter on it alone goes there`)
			continue
		elseif term then
			table.insert(out, {
				buffer = term.buffer,
				name = row.agent,
				terminal = true,
			})
			continue
		end
		local taken, err = take_up(row)
		if taken then
			table.insert(out, shown_of(taken))
		else
			say(`can't take up {row.agent}: {err}`)
		end
	end
	return out
end

-- Closes the list when `ctx` is in it, for a command that shows something
-- else.
local function leave_list(ctx: greed.Context)
	list.close(ctx.buffer)
end

-- Commands -------------------------------------------------------------------

greed.command({
	name = "agent-new",
	doc = "Start an agent: Greed's own, or Claude Code, Gemini or Codex over ACP; pick which, and where it works",
	args = {
		{
			name = "agent",
			doc = "Which agent, by name (greed, claude, gemini, codex, opencode); picked when left out. Named, it works in the project",
			type = "string",
			optional = true,
		},
		{
			name = "prompt",
			doc = "A first message to send it",
			type = "rest",
			optional = true,
		},
	},
	run = function(ctx)
		leave_list(ctx)
		local chosen: Agent? = nil
		local name = ctx.values.agent
		if name then
			chosen = agents.named(name)
			if chosen == nil then
				say(`no agent called {name}`)
				return
			end
		else
			local items = {}
			for _, agent in agents.list do
				local command = agents.command_of(agent)
				local how = if agent.native
					then "in the editor, with the model in :models"
					elseif command then table.concat(command, " ")
					elseif agent.install then `not installed: {agent.install}`
					else "not installed"
				table.insert(
					items,
					{ label = agent.title or agent.name, detail = how, value = agent }
				)
			end
			local picked = picker.choose("Agent", items)
			if picked == nil then
				return
			end
			chosen = picked.value
		end
		local agent = chosen :: Agent
		if agents.command_of(agent) == nil then
			say(agents.missing(agent))
			return
		end
		-- One named outright works in the project, and outside a repository
		-- there's nowhere else; there's nothing to ask.
		local own = false
		if name == nil and vcs.repo.repo_of(core.project.root() .. "/.") then
			local place = picker.choose("Where it works", {
				{ label = "In a workspace of its own", value = "own" },
				{ label = "In the project, with you", value = "here" },
			})
			if place == nil then
				return
			end
			own = place.value == "own"
		end
		local s, err = M.start(agent, core.project.root(), own)
		if s == nil then
			say(err :: string)
			return
		end
		M.show(s)
		local prompt = ctx.values.prompt
		if prompt then
			greed.spawn(function()
				M.prompt(s, prompt)
			end)
		else
			-- Ready for the first message, so the first key types it.
			greed.mode.set(core.style.typing_mode())
		end
	end,
})

greed.command({
	name = "claude-workspace",
	doc = "Start Claude Code in a terminal, in a workspace of its own; it's in the session list, where its work is reviewed and brought in",
	args = {
		{ name = "prompt", doc = "What to ask it first", type = "rest", optional = true },
	},
	run = function(ctx)
		leave_list(ctx)
		local s, err = M.claude_in_workspace(core.project.root(), ctx.values.prompt)
		if s == nil then
			say(err :: string)
		end
	end,
})

greed.command({
	name = "agent",
	doc = "Show the latest agent session, or start one when none runs",
	run = function(ctx)
		local latest = sessions[#sessions]
		if latest then
			leave_list(ctx)
			M.show(latest)
		else
			greed.run("agent-new")
		end
	end,
})

greed.command({
	name = "agent-box",
	doc = 'Show or hide something on the line under agents\' message boxes (the agent-box option): agent, auto, mode, model, effort, keys, a field added with acp.box_field or "text in quotes"',
	args = {
		{ name = "field", doc = "What to show or hide", type = "rest" },
	},
	run = function(ctx)
		local field: string = ctx.values.field
		local fields = transcript.box_fields()
		local at = table.find(fields, field)
		if at then
			table.remove(fields, at)
		else
			table.insert(fields, field)
		end
		greed.option.set("agent-box", table.concat(fields, " "))
	end,
})

-- Opens the list, or closes it from inside.
local function toggle_list(ctx: greed.Context)
	if not list.close(ctx.buffer) then
		M.list()
	end
end

-- The narrow list in the drawer.
local drawer: greed.View? = nil

local function drawer_view(): greed.View?
	return if drawer and drawer:valid() then drawer else nil
end

core.drawer.section("agents", {
	open = function()
		if drawer_view() then
			list.render()
		else
			drawer = list.open_drawer(core.project.root())
		end
	end,
	view = drawer_view,
})

greed.command({
	name = "agent-list",
	doc = "List your agents, on every project and machine, and the project's kept sessions: go to one, answer, take up, move, review or close it",
	run = toggle_list,
})
-- The names the list had when it was two.
greed.command({ name = "agents", doc = "The same as agent-list", run = toggle_list })
greed.command({ name = "agent-resume", doc = "The same as agent-list", run = toggle_list })

-- Shows the sessions chosen in the list, or the transcript's, as `where`
-- says.
local function show_in(where: Placement?): (ctx: greed.Context) -> ()
	return function(ctx)
		local in_list = list.is(ctx.buffer)
		-- One in another session: that session shows it.
		local picked = if in_list then list.chosen(ctx) else {}
		local there = if #picked == 1 then picked[1].elsewhere else nil
		if there then
			leave_list(ctx)
			there.go()
			return
		end
		local several = chosen_shown(ctx)
		if #several == 0 then
			if not in_list then
				say("no session here; space i l lists them")
			end
			return
		end
		leave_list(ctx)
		if where == nil and #several == 1 then
			place(several[1], nil)
		else
			place_all(several, where or "pane")
		end
	end
end

greed.command({
	name = "agents-show",
	doc = "Show the sessions marked in the list, or the one under the cursor, taking them up if they're kept",
	run = show_in(nil),
})
greed.command({
	name = "agent-show-panel",
	doc = "Show the session (the transcript's, or those chosen in the list) in a panel on the right",
	run = show_in("panel"),
})
greed.command({
	name = "agent-show-pane",
	doc = "Show the session (the transcript's, or those chosen in the list) in a pane of the tab",
	run = show_in("pane"),
})
greed.command({
	name = "agent-show-tab",
	doc = "Show the session (the transcript's, or those chosen in the list) in a tab of its own",
	run = show_in("tab"),
})
greed.command({
	name = "agent-show-float",
	doc = "Show the session (the transcript's, or those chosen in the list) in a floating view",
	run = show_in("float"),
})

local MOVES: { [string]: string } = {
	p = "agent-show-pane",
	t = "agent-show-tab",
	w = "agent-show-float",
	s = "agent-show-panel",
}

greed.command({
	name = "agent-move",
	doc = "Move the session's transcript to a pane, a tab, a float or a panel: the next key says which",
	run = function(ctx)
		if current(ctx) == nil and not list.is(ctx.buffer) then
			say("no session here; space i l lists them")
			return
		end
		say("move to: p pane · t tab · w float · s side panel")
		local command = MOVES[greed.next_key()]
		say("")
		if command then
			greed.run(command)
		end
	end,
})

-- Takes up the sessions chosen in the list that aren't running, in `here`
-- if given, saying what failed.
local function resume_chosen(ctx: greed.Context, here: string?)
	local taken = 0
	for _, row in list.chosen(ctx) do
		if row.terminal or row.elsewhere or (row.session and row.session.status ~= "exited") then
			continue
		end
		local s, err = take_up(row, here)
		if s then
			taken += 1
		else
			say(`can't take up {row.agent}{if here then " here" else ""}: {err}`)
		end
	end
	if taken > 0 then
		say(`took up {taken} session{if taken == 1 then "" else "s"}`)
	end
	list.render()
end

greed.command({
	name = "agents-act",
	doc = "Pick something to do to the agent under the cursor in the list, where it runs: answer it, stop it, close it",
	run = function(ctx)
		local row = list.at_cursor(ctx)
		if row == nil then
			return
		end
		local there = row.elsewhere
		if there then
			picker.act_on_place({
				kind = "agent",
				label = `{there.label} in {there.place}`,
				go = there.go,
				actions = there.actions,
			})
			return
		end
		local object = if row.session
			then core.objects.get(`agent-session:{row.session.id}`)
			elseif row.terminal then core.objects.get(`terminal:{row.terminal.buffer:id()}`)
			else nil
		if object then
			picker.act({ core.objects.target(object) })
		else
			say(`{row.agent} isn't running: enter takes it up`)
		end
	end,
})

greed.command({
	name = "agents-resume",
	doc = "Take up the sessions marked in the list, or the one under the cursor, without showing them",
	run = function(ctx)
		resume_chosen(ctx)
	end,
})

greed.command({
	name = "agents-resume-here",
	doc = "Take up Greed's own sessions marked in the list, or the one under the cursor, in this workspace",
	run = function(ctx)
		resume_chosen(ctx, list.root(ctx.buffer))
	end,
})

-- Whether `s` is a session nothing was said in yet, working in the
-- project: one `/resume` leaves for the session taken up.
local function untouched(s: Session): boolean
	if s.workspace then
		return false
	end
	for _, entry in s.entries do
		if entry.kind == "user" then
			return false
		end
	end
	return true
end

--- Starts `s` over: a new session of its agent with its model and effort,
--- in its workspace, and nothing said yet. `s` stops and is kept to take
--- up again, unless nothing was said in it. Nil and why when it can't.
function M.clear(s: Session): (Session?, string?)
	local agent = agent_of[s.id]
	if s.agent == IN_TERMINAL then
		return nil, "Claude Code in a terminal is cleared in its terminal"
	elseif agent == nil then
		return nil, "no agent is registered for it"
	elseif s.status == "working" or s.status == "waiting" then
		return nil, "it's working; wait for it or stop it first"
	end
	local fresh, err = launch(agent, s.root, s.workspace, { model = s.model, look = looks_as(s) })
	if fresh == nil then
		return nil, err
	end
	fresh.effort = s.effort
	if saved.first_asked(s) == nil then
		saved.remember(s, true)
	elseif agent.native then
		native.keep_now(s)
	else
		saved.remember(s)
	end
	session.stop(s)
	drop(s)
	kept = nil
	list.render()
	participants.draw(sessions)
	return fresh, nil
end

--- The other sessions of the project of `s` (or the one you're in), running
--- and kept, those last used first.
function M.others(s: Session?): { saved.Other }
	local root = (s and s.root) or core.project.root()
	local key = repository(root)
	local others: { saved.Other } = {}
	for _, other in sessions do
		if other ~= s and other.status ~= "exited" and repository(other.root) == key then
			table.insert(others, {
				agent = other.name,
				title = saved.title(other),
				time = active[other.id] or os.time(),
				terminal = other.agent == IN_TERMINAL,
				running = other,
			})
		end
	end
	for _, entry in M.saved(root) do
		table.insert(others, {
			agent = agent_title(entry),
			title = entry.title,
			time = entry.time,
			terminal = entry.agent == IN_TERMINAL,
			entry = entry,
		})
	end
	table.sort(others, function(a: saved.Other, b: saved.Other)
		return a.time > b.time
	end)
	return others
end

--- Goes on with `other`, taken up first if it was kept: its session, or nil
--- and why not. `shown` is given it before `s`, the one it's in place of,
--- goes: it does if nothing was said in it yet, as it'd only be left empty.
function M.go_on(other: saved.Other, s: Session?, shown: ((Session) -> ())?): (Session?, string?)
	local again: Session?, err: string? = other.running, nil
	if again == nil and other.entry then
		again, err = M.resume(other.entry)
	end
	if again == nil then
		return nil, `can't take it up: {err}`
	end
	if shown then
		shown(again)
	end
	if s and s ~= again and untouched(s) then
		M.close(s)
	end
	return again, nil
end

--- Offers the `others` of `s`, those with `query` in them when given. One
--- picked shows in `view` (see `go_on`).
function M.resume_picked(view: greed.View, s: Session?, query: string?)
	local choices = M.others(s)
	if #choices == 0 then
		say("no other sessions to take up here")
		return
	end
	local items: { picker.Item } = {}
	for _, choice in choices do
		local label = `{choice.agent} · {choice.title} · {saved.last_used(choice)}`
		table.insert(items, { label = label, value = choice })
	end
	picker.pick("Take up a session", items, function(chosen)
		local _, err = M.go_on(chosen.value, s, function(again)
			if view:valid() then
				view:show(buffer_of(again))
				view:focus()
				transcript.focus_prompt(view)
			end
		end)
		if err then
			say(err)
		end
	end, { query = query })
end

greed.command({
	name = "agent-resume-pick",
	doc = "Pick another session of this project, running or saved, and show it here, as /resume in a transcript does",
	args = { { name = "query", type = "string", optional = true } },
	run = function(ctx)
		local query = ctx.values.query
		M.resume_picked(ctx.view, current(ctx), if query and query ~= "" then query else nil)
	end,
})

greed.command({
	name = "agents-mark",
	doc = "Mark the session under the cursor in the list, or unmark it, to act on several",
	run = list.mark,
})

greed.command({
	name = "agents-filter",
	doc = "Narrow the list to the sessions with the text typed",
	run = list.filter,
})

-- An image pasted in a transcript goes with your next message.
core.images.taker("agent-transcript", function(png, ctx)
	local s = by_buffer[ctx.buffer:id()]
	if s == nil then
		return
	end
	local ok, err = session.attach(s, png)
	if ok then
		say("the image goes with your next message; alt-x drops it")
	else
		say(err or "couldn't attach the image")
	end
end)

-- So does a file: one dropped there, or picked by its path.
local function attach_file(path: string, buffer: greed.Buffer)
	local s = by_buffer[buffer:id()]
	if s == nil then
		say("open an agent's chat first")
		return
	end
	local ok, err = session.attach_file(s, path)
	say(
		if ok
			then `{core.project.short(path)} goes with your next message; alt-x drops it`
			else err or "couldn't attach the file"
	)
end
core.paste.files("agent-transcript", attach_file)

greed.command({
	name = "agent-attach",
	doc = "Send a file along with your next message to the agent whose chat you're in",
	args = { { name = "path", doc = "The file", complete = "file", type = "string" } },
	run = function(ctx)
		attach_file(core.project.resolve(ctx.values.path :: string), ctx.buffer)
	end,
})

greed.command({
	name = "agent-drop-images",
	doc = "Drop the images and files attached to your next message to the agent",
	run = function(ctx)
		local s = by_buffer[ctx.buffer:id()]
		if s == nil or s.attached == nil then
			say("no images or files to drop")
			return
		end
		session.drop_images(s)
	end,
})

-- Sends `text` to `s` as the box does: while it works it waits its turn,
-- else it goes now, with what you're looking at when `context` is on and
-- `agent-editor-context` is set. `taken` runs once the text is on its
-- way. Nil then, else why it can't go, like a model without a key.
local function deliver(s: Session, text: string, taken: () -> (), context: boolean): string?
	background.seen(s)
	-- An agent that takes messages mid-turn gets this one at once.
	if (s.status == "waiting" or s.status == "working") and not session.joins(s) then
		if text ~= "" or s.attached then
			taken()
			session.queue(s, text)
		end
		return nil
	end
	local problem = session.check(s)
	changed(s)
	if problem then
		return problem
	end
	taken()
	local about = if context and greed.option.get("agent-editor-context") == true
		then agent_context.describe(s.root)
		else nil
	s.pinned = agent_context.pinned_text()
	greed.spawn(function()
		local ok, err = session.prompt(s, text, about)
		if not ok then
			say(err :: string)
		end
	end)
	return nil
end

--- Sends `text` to `s` as you, from elsewhere (a chat room on your
--- phone), as its transcript's box does but without what's on screen:
--- while it asks something it rejects that, saying what to do instead;
--- while it works it goes into that turn when the agent takes messages
--- mid-turn, else it waits its turn. Nil once it's on its way, else why
--- it can't go. Images attached first (`attach`) go with it, and may go
--- alone.
function M.send(s: Session, text: string): string?
	text = core.text.trim(text)
	if text == "" and s.attached == nil then
		return "write a message first"
	-- An image alone answers nothing: it waits for the question's answer.
	elseif text ~= "" and question.refuse(s, text) then
		return nil
	end
	return deliver(s, text, function() end, false)
end

--- Attaches an image (PNG, JPEG or GIF bytes) to what's sent to `s` next,
--- as pasting it in the transcript does, scaled down when it's big. False
--- and why when it isn't an image. It waits like greed.sleep.
M.attach = session.attach

--- What `s` waits on you for outside its chat, like code to approve.
M.waits_on = session.waits_on

--- What `s` left running in the background now, oldest first.
M.running_tasks = session.running_tasks

--- Stops a task `s` left running in the background; false and why when
--- the agent can't. It waits for the agent.
M.stop_task = session.stop_task

--- Stops what `s` is doing now, as esc in its transcript does; the session
--- stays. `by` says what stopped it, as in `session.cancel`.
function M.cancel(s: Session, by: string?)
	session.cancel(s, by)
end

--- Says `text` in the transcript of `s`, dim, as Greed's own notes are;
--- nothing goes to the agent.
function M.note(s: Session, text: string)
	table.insert(s.entries, { kind = "note", text = text })
	changed(s)
end

--- Answers the question `s` waits on with its option `id`, from elsewhere;
--- a rejection takes `note` along. False when there's no such question.
M.choose = question.choose

--- A message as the transcript shows it, without the line of chips its
--- images add: what you wrote.
M.without_chips = session.without_chips

greed.command({
	name = "agent-send",
	doc = "Send what's in the transcript's box to its agent",
	run = function(ctx)
		local s = by_buffer[ctx.buffer:id()]
		if s == nil then
			return
		end
		local text = core.text.trim(transcript.prompt(ctx.buffer))
		if text == "" and s.attached == nil and s.queued == nil then
			say("write a message in the box first")
			return
		end
		-- One of Greed's chat commands runs here; any other /word goes on.
		local command, arg = slash.find(s, text)
		if command then
			transcript.clear_prompt(ctx.buffer)
			slash.run(command, arg)
			return
		end
		-- Written since it asked something, it rejects that, saying what to
		-- do instead; written before, it waits its turn.
		local draft = transcript.prompt(ctx.buffer)
		if question.written_since(s, draft) and question.reject(ctx.buffer, s, draft) then
			transcript.clear_prompt(ctx.buffer)
			return
		end
		local problem = deliver(s, text, function()
			transcript.clear_prompt(ctx.buffer)
		end, true)
		if problem then
			say(problem)
		end
	end,
})

greed.command({
	name = "agent-fold",
	doc = "Show all of the output of the tool call or the thought under the cursor, or the steps folded there, or fold it again",
	run = function(ctx)
		local s = by_buffer[ctx.buffer:id()]
		if s == nil then
			return
		end
		local cursor = ctx.buffer:line_of(ctx.view:cursor())
		local id = transcript.tool_at(ctx.buffer, cursor)
		local thought = id and transcript.thought_of(id)
		local steps = id and transcript.steps_of(id)
		if steps then
			-- A run of steps folded to one line, or opened.
			local first: any = s.entries[steps]
			first.steps_open = not first.steps_open
			transcript.render(ctx.buffer, s)
			local line = transcript.line_of_tool(ctx.buffer, id :: string)
			if line then
				ctx.view:set_cursor(ctx.buffer:line_start(line))
			end
			return
		end
		local folded: any = if thought then s.entries[thought] elseif id then s.tools[id] else nil
		if id == nil or folded == nil then
			return
		end
		folded.open = not folded.open
		transcript.render(ctx.buffer, s)
		-- Redrawing moved what followed the line; the cursor stays on it.
		local line = transcript.line_of_tool(ctx.buffer, id)
		if line then
			local pos = ctx.buffer:line_start(line)
			ctx.view:set_cursor(pos)
		end
	end,
})

local NO_SESSION = "no agent session here; use it in a transcript, or space i l lists them"

-- Asks for one of the `choices` of the chat command `name` in `s` in a
-- picker titled `title`, as tab after `/name ` lists them. Returns its
-- value, or nil when you picked none.
local function pick(s: Session, name: string, title: string): string?
	local command = slash.find(s, `/{name}`)
	local listing = command and command.choices
	local choices: { slash.Choice } = if listing then listing(s) else {}
	-- Asked from elsewhere, there's no picker: it says what there is.
	if remote_said then
		local lines = { `{title}, with /{name} and one of:` }
		for _, choice in choices do
			table.insert(lines, `- {choice.value}{if choice.now then " (now)" else ""}`)
		end
		say(table.concat(lines, "\n"))
		return nil
	end
	local items = {}
	for _, choice in choices do
		local about = if choice.doc then `: {choice.doc}` else ""
		local now = if choice.now then "  (now)" else ""
		table.insert(items, { label = `{choice.label}{about}{now}`, value = choice.value })
	end
	local chosen = picker.choose(title, items)
	return chosen and chosen.value
end

-- The mode or model among `list` that `named` names, by its id or name,
-- whatever the case; or says there's none.
local function named_in(list: { session.Mode }, named: string, what: string): session.Mode?
	local wanted = string.lower(named)
	for _, item in list do
		if string.lower(item.id) == wanted or string.lower(item.name) == wanted then
			return item
		end
	end
	local names = {}
	for _, item in list do
		table.insert(names, item.name)
	end
	say(`there's no {what} called {named}; there's {table.concat(names, ", ")}`)
	return nil
end

-- Switches `s` to the mode or model `id` with `set`, saying so if it can't.
local function switch(s: Session, set: (Session, string) -> (boolean, string?), id: string)
	local ok, err = set(s, id)
	if not ok then
		say(`can't: {err}`)
	end
end

greed.command({
	name = "agent-auto",
	doc = "Switch the agent between auto mode, where Greed answers its questions where it safely "
		.. "can, and asking you every time; an agent with an auto mode of its own uses that",
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			say(NO_SESSION)
			return
		elseif auto.its_own(s) then
			-- Back to the mode it was in before, or the one that asks.
			local to = if s.mode ~= "auto" then "auto" else s.mode_before or "default"
			local before = s.mode
			switch(s, session.set_mode, to)
			if s.mode == "auto" and before ~= "auto" then
				s.mode_before = before
			end
			return
		end
		say(
			if auto.switch(s)
				then `{s.name}: auto, asking you only what Greed can't tell is safe; new sessions too`
				else `{s.name}: manual, asking you every time; new sessions too`
		)
		s.changed()
	end,
})

greed.command({
	name = "agent-mode",
	doc = "Pick the mode the agent works in, like plan or accept edits, or switch to the one named",
	args = { { name = "mode", doc = "its name or id; without one, pick it" } },
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			say(NO_SESSION)
			return
		elseif #s.modes == 0 then
			say(`{s.name} has no modes to pick from`)
			return
		end
		local named = ctx.args[1] or pick(s, "mode", "Mode")
		local mode = named and named_in(s.modes, named, "mode")
		if mode then
			switch(s, session.set_mode, mode.id)
		end
	end,
})
for _, name in { "agent-auto", "agent-mode" } do
	core.risk.editor_command(name, "changes what an agent runs without asking")
end

greed.command({
	name = "agent-model",
	doc = "Pick the model the agent uses, from those it offers, or switch to the one named; Greed's own agent can also use any model a provider lists",
	args = {
		{
			name = "model",
			doc = "its name or id (a role, for Greed's own agent); without one, pick it",
		},
	},
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			say(NO_SESSION)
			return
		end
		local own = native.drives(s)
		if #s.models == 0 and not own then
			say(`{s.name} has no models to pick from`)
			return
		end
		local named = ctx.args[1] or pick(s, "model", "Model")
		if named == nil then
			return
		elseif own and named == slash.ANOTHER_MODEL then
			-- Asked from elsewhere, nobody's at the editor to pick one.
			local said = if remote_said
				then "another model is picked in Greed, or from the list on the phone page"
				else native.pick_model(s)
			if said then
				say(said)
			end
			return
		end
		local model = named_in(s.models, named, "model")
		if model then
			switch(s, session.set_model, model.id)
		end
	end,
})

greed.command({
	name = "agent-rename",
	doc = "Name the agent session here, as the list, its transcript and a room following it show it; with no name, ask",
	args = {
		{ name = "name", doc = "What to call it; empty goes back to what it was first asked" },
	},
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			say(NO_SESSION)
			return
		end
		local name = if #ctx.args > 0 then table.concat(ctx.args, " ") else nil
		if name == nil then
			name = core.prompt.ask("Name this session", s.named)
			if name == nil then
				return
			end
		end
		M.rename(s, name)
		say(
			if s.named
				then `it's called {s.named} now`
				else "named by what it was asked first again"
		)
	end,
})

greed.command({
	name = "agent-effort",
	doc = "How hard the model of Greed's own agent thinks in this session: none, low, medium, high or max; without one, pick it",
	args = { { name = "effort", doc = "none, low, medium, high or max, or unset for the role's" } },
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			say(NO_SESSION)
			return
		elseif not native.drives(s) then
			say(`{s.name} sets its own effort; only Greed's own agent's is set here`)
			return
		end
		local wanted = ctx.args[1] or pick(s, "effort", "Effort for this session")
		if wanted == nil then
			return
		end
		-- Another plugin's tables are read through, not as lists.
		local efforts: { string } = {}
		for _, known in models.EFFORTS do
			table.insert(efforts, known)
		end
		if wanted ~= "unset" and not table.find(efforts, wanted) then
			say(`{wanted} isn't an effort: {table.concat(efforts, ", ")} or unset`)
			return
		end
		s.effort = if wanted == "unset" then nil else wanted
		local set, sent = native.effort(s)
		local as = if sent and sent ~= set then ` (sent as {sent})` else ""
		say(`effort {set or "unset"}{as} for this session; :models e sets the role's`)
		changed(s)
	end,
})

greed.command({
	name = "agent-toggle-thoughts",
	doc = "Show or hide what agents think in their transcripts (the agent-thoughts option)",
	run = function()
		local shown = greed.option.get("agent-thoughts") ~= false
		greed.option.set("agent-thoughts", not shown)
		say(if shown then "thoughts hidden" else "thoughts shown, folded: tab unfolds one")
	end,
})

greed.command({
	name = "agent-fork",
	doc = "Fork the agent: a new session that starts with everything said so far",
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			return
		end
		leave_list(ctx)
		local fork, err = M.fork(s)
		if fork == nil then
			say(`can't fork: {err}`)
			return
		end
		M.show(fork)
	end,
})

greed.command({
	name = "agent-clear",
	doc = "Start the session over with nothing said, in its place; the old one is kept to take up again",
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			return
		end
		leave_list(ctx)
		local here = by_buffer[ctx.buffer:id()] == s
		local fresh, err = M.clear(s)
		if fresh == nil then
			say(`can't clear: {err}`)
			return
		end
		if here and ctx.view:valid() then
			ctx.view:show(buffer_of(fresh))
			ctx.view:focus()
			transcript.focus_prompt(ctx.view)
		else
			M.show(fresh)
		end
	end,
})

--- How long `continue_in_claude` waits for the session here to stop, in
--- milliseconds.
M.STOPPING = 5000

--- Goes on with `s`, a session of Claude Code over ACP, in Claude Code
--- itself in a terminal (`claude --resume`). The session here stops first,
--- so one conversation has one Claude Code writing it; it stays in the
--- list to take up again. False and why when it can't.
function M.continue_in_claude(s: Session): (boolean, string?)
	if s.agent ~= "claude" then
		return false, "only a Claude Code session goes on in Claude Code"
	end
	local id = s.session_id
	if id == nil then
		return false, "it hasn't started a conversation yet"
	end
	if s.status == "working" or s.status == "waiting" then
		return false, "it's working; stop it first (ctrl-c)"
	end
	local conn = s.conn
	M.stop(s)
	-- Until it's gone, it may still write the conversation.
	local waited = 0
	while conn and conn:alive() and waited < M.STOPPING do
		greed.sleep(50)
		waited += 50
	end
	if conn and conn:alive() then
		return false, "the session here hasn't stopped yet; try again in a moment"
	end
	local ws = s.workspace
	if ws then
		local _, err = in_terminal(s.root, ws, { "--resume", id }, M.title(s))
		return err == nil, err
	end
	local ok, err = pcall(agent_api.claude.open, s.cwd, { "--resume", id })
	return ok, if ok then nil else `can't start Claude Code: {err}`
end

greed.command({
	name = "agent-claude",
	doc = "Go on with this Claude Code session in Claude Code itself, in a terminal; the session here stops",
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			return
		end
		leave_list(ctx)
		local ok, err = M.continue_in_claude(s)
		if not ok then
			say(`can't continue it in Claude Code: {err}`)
		end
	end,
})

greed.command({
	name = "agent-compact",
	doc = "Compact the conversation with Greed's own agent: the model summarises all but the last few turns",
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			return
		end
		local ok, err = M.compact(s)
		say(if ok then "compacted the conversation" else `can't compact: {err}`)
	end,
})

-- Takes your messages still queued for `s` back into its box, before what's
-- typed there; false when none are yours.
local function take_back(s: Session, ctx: greed.Context): boolean
	local buffer = buffers[s.id]
	local words = if buffer and buffer:valid() then session.unqueue(s) else nil
	if buffer and words then
		local typed = transcript.prompt(buffer)
		transcript.set_prompt(
			buffer,
			if string.find(typed, "%S") then `{words}\n\n{typed}` else words,
			if ctx.buffer == buffer then ctx.view else nil
		)
	end
	return words ~= nil
end

greed.command({
	name = "agent-stop",
	doc = "Stop the agent's turn; messages of yours it hasn't got yet go back in the box",
	run = function(ctx)
		local row = list.at_cursor(ctx)
		if row and row.elsewhere then
			act_there(row.elsewhere, "stop")
			return
		end
		local s = current(ctx)
		if s == nil then
			return
		end
		take_back(s, ctx)
		session.cancel(s)
		s.changed()
	end,
})

greed.command({
	name = "agent-copy-or-stop",
	doc = "Copy the selection, or with nothing selected stop the agent's turn",
	run = function(ctx)
		if core.text.anything_selected(ctx.view:selection()) then
			greed.run("copy-or-line")
			return
		end
		greed.run("agent-stop")
	end,
})

-- The helper whose call's row the cursor is on in the transcript of `s`,
-- and whether it's on a helper's row at all: that helper's session may
-- not run any more.
local function helper_at(ctx: greed.Context, s: Session): (Session?, boolean)
	local id = transcript.tool_at(ctx.buffer, ctx.buffer:line_of(ctx.view:cursor()))
	local tool = if id then s.tools[id] else nil
	local wanted = if tool then tool.helper else nil
	if wanted == nil then
		return nil, false
	end
	for _, other in sessions do
		if other.session_id == wanted then
			return other, true
		end
	end
	return nil, true
end

-- The floats showing a transcript opened from a row of another, by view
-- id: the view it was opened from and the row's key, to go back to when
-- it closes.
local opened_from: { [number]: { view: greed.View, key: string } } = {}

greed.on("view.closed", function(event: greed.ViewClosed)
	opened_from[event.view] = nil
end)

-- Opens or folds the row the cursor is on in the transcript of `s`: a
-- helper's transcript in a float, a tool's output or a thought. Returns
-- whether the cursor was on such a row.
local function open_row(ctx: greed.Context, s: Session): boolean
	local helper, named = helper_at(ctx, s)
	if helper then
		local from = ctx.view
		local key = transcript.tool_at(ctx.buffer, ctx.buffer:line_of(from:cursor())) :: string
		local float = place(shown_of(helper), "float")
		if float ~= from then
			opened_from[float:id()] = { view = from, key = key }
		end
		return true
	elseif named then
		say("that helper's session isn't running any more; space i l lists the kept ones")
		return true
	end
	local row = transcript.row_at(ctx.buffer, ctx.buffer:line_of(ctx.view:cursor()))
	local tool = if row then s.tools[row.key] else nil
	local left = if tool then session.left(tool) else nil
	if left then
		if greed.fs.stat(left.path) == nil and greed.buffer_for(left.path) == nil then
			say(`{left.title} isn't there any more`)
		else
			greed.open(left.path)
		end
		return true
	end
	if row and (tool or transcript.thought_of(row.key)) then
		greed.run("agent-fold")
		return true
	end
	return false
end

greed.command({
	name = "agent-answer",
	doc = "On a row of a transcript, open it: a helper's transcript in a float, a doc it wrote, a tool's output or a thought; on a button, like a code block's run, press it; else draw the question the agent waits on in the box again, to answer it there",
	run = function(ctx)
		local s = current(ctx)
		if s and by_buffer[ctx.buffer:id()] == s and open_row(ctx, s) then
			return
		end
		-- A widget of a ui block in an answer.
		for _, button in core.buttons.at(ctx.buffer, ctx.view:cursor()) do
			if button.action == "ui-press" then
				greed.run("press-button")
				return
			end
		end
		local buffer = s and buffers[s.id]
		if s == nil or buffer == nil or not question.waits(s) then
			if #core.buttons.at(ctx.buffer, ctx.view:cursor()) > 0 then
				greed.run("press-button")
			else
				local elsewhere = if s then session.waits_on(s) else nil
				say(if elsewhere then `it waits for {elsewhere.what}` else "no question waiting")
			end
			return
		end
		-- From the question's row, to the box, where enter answers.
		local row = transcript.row_at(ctx.buffer, ctx.buffer:line_of(ctx.view:cursor()))
		if row and string.find(row.key, "^question:") then
			if transcript.picked(ctx.buffer) then
				transcript.unpick(ctx.view, true)
			else
				transcript.focus_prompt(ctx.view)
			end
		end
		transcript.render(buffer, s)
	end,
})

greed.command({
	name = "agent-row-up",
	doc = "In a transcript, highlight the row above to open with enter or fold with tab: from the box, the newest",
	run = function(ctx)
		if by_buffer[ctx.buffer:id()] and not transcript.pick(ctx.view, -1) then
			say("no row here to open")
		end
	end,
})

greed.command({
	name = "agent-row-down",
	doc = "In a transcript, highlight the row below; from the newest, back to the box",
	run = function(ctx)
		if by_buffer[ctx.buffer:id()] then
			transcript.pick(ctx.view, 1)
		end
	end,
})

greed.command({
	name = "agent-row-drop",
	doc = "Drop the highlight from a transcript's row, back to the box",
	run = function(ctx)
		transcript.unpick(ctx.view, true)
	end,
})

greed.command({
	name = "agent-float-close",
	doc = "Close a transcript's float opened from a row of another, back to that row; elsewhere, what the key does otherwise",
	run = function(ctx)
		local from = opened_from[ctx.view:id()]
		if from == nil then
			core.keys.otherwise(ctx.keys or "", "agent-float-close")
			return
		end
		opened_from[ctx.view:id()] = nil
		ctx.view:close()
		local view = from.view
		if view:valid() then
			view:focus()
			local buffer = view:buffer()
			local line = transcript.line_of_tool(buffer, from.key)
			if line then
				view:set_cursor(buffer:line_start(line))
			end
		end
	end,
})

-- A click on a row opens or folds it, as enter does. A shell block's fence
-- isn't one: its buttons are.
-- A transcript reads as a page, with a little room around it.
core.margin.set("agent-transcript", { top = 1, left = 1, right = 1 })

core.mouse.claim("agent-transcript", function(event: greed.MouseEvent): boolean
	local view, pos = event.view, event.pos
	if
		view == nil
		or pos == nil
		or event.kind ~= "press"
		or event.button ~= "left"
		or event.shift
		or event.alt
		or event.ctrl
	then
		return false
	end
	local buffer = view:buffer()
	local row = transcript.row_at(buffer, buffer:line_of(pos))
	if row == nil or string.find(row.key, "^code:") then
		return false
	end
	view:focus()
	view:set_cursor(buffer:line_start(row.line))
	greed.run("agent-answer")
	return true
end)

-- The shell code block at the cursor in a transcript, or nil having said
-- there's none.
local function code_here(ctx: greed.Context): code.Code?
	local found = if by_buffer[ctx.buffer:id()]
		then transcript.code_at(ctx.buffer, ctx.view:cursor())
		else nil
	if found == nil then
		say("there's no shell code here")
	end
	return found
end

-- Keeps `report`, what came of a command you ran from `s`'s message, to
-- go with your next message to it.
local function teller(s: Session): (report: string) -> ()
	return function(report: string)
		local ran = s.ran or {}
		table.insert(ran, report)
		s.ran = ran
	end
end

greed.command({
	name = "agent-code-run",
	doc = "Run the shell code block at the cursor in this project's shell, showing it in a float, and tell the agent what came of it with your next message; one that destroys something asks first",
	run = function(ctx)
		local found = code_here(ctx)
		if found then
			local s = by_buffer[ctx.buffer:id()]
			code.run(found, s.cwd, teller(s))
		end
	end,
})

greed.command({
	name = "agent-code-prompt",
	doc = "Put the shell code block at the cursor at this project's shell's prompt, in a float, to look over before running it; what comes of it goes to the agent with your next message",
	run = function(ctx)
		local found = code_here(ctx)
		if found then
			code.to_prompt(found, teller(by_buffer[ctx.buffer:id()]))
		end
	end,
})

greed.command({
	name = "agent-code-ask",
	doc = "Ask the agent to run the shell code block at the cursor itself",
	run = function(ctx)
		local found = code_here(ctx)
		if found then
			local problem = deliver(
				by_buffer[ctx.buffer:id()],
				code.ask(found),
				function() end,
				true
			)
			if problem then
				say(problem)
			end
		end
	end,
})

greed.command({
	name = "agent-code-copy",
	doc = "Copy the shell code block at the cursor",
	run = function(ctx)
		local found = code_here(ctx)
		if found then
			code.copy(found)
		end
	end,
})

greed.command({
	name = "agents-diff",
	doc = "Show what the agent under the cursor changed in its workspace",
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			return
		end
		local text, err = workspaces.changes(s)
		if text == nil then
			say(err :: string)
			return
		end
		local buffer =
			vcs.diffs.buffer("agent-diff", if text == "" then "nothing changed yet\n" else text)
		leave_list(ctx)
		greed.view():show(buffer)
	end,
})

greed.command({
	name = "agents-bring",
	doc = "Bring what the agent under the cursor changed into your working copy",
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			return
		end
		local ok, err = M.bring(s)
		say(if ok then `brought in what {s.name} changed` else `can't: {err}`)
	end,
})

greed.command({
	name = "agents-review",
	doc = "Review what the agent under the cursor changed as proposals on your files",
	run = function(ctx)
		local s = current(ctx)
		if s == nil then
			return
		end
		local reviewed, err = review.review(s)
		if reviewed == nil then
			say(`can't: {err}`)
			return
		end
		local left = #reviewed.left
		local note = if left > 0 then `; left out changes to {left} files, d shows them` else ""
		if reviewed.decided == nil then
			say(`nothing to review{note}`)
		elseif left > 0 then
			say(`reviewed what {s.name} changed{note}`)
		end
	end,
})

greed.command({
	name = "agents-close",
	doc = "Close the sessions marked in the list, or the one under the cursor: stop and forget them and remove their workspaces, asking first for those running or with a workspace",
	run = function(ctx)
		local picked = list.chosen(ctx)
		local names: { string } = {}
		local running, workspace = false, false
		for _, row in picked do
			table.insert(names, row.agent)
			running = running
				or row.terminal ~= nil
				or row.elsewhere ~= nil
				or (row.session ~= nil and row.status ~= "exited")
			workspace = workspace or row.workspace ~= nil
		end
		if #picked == 0 then
			return
		elseif running or workspace then
			local also = if workspace then " and remove their workspaces" else ""
			say(`close {table.concat(names, ", ")}{also}? y/n`)
			local yes = greed.next_key() == "y"
			say("")
			if not yes then
				return
			end
		end
		for _, row in picked do
			local s, entry, term = row.session, row.saved, row.terminal
			if row.elsewhere then
				act_there(row.elsewhere, "close")
			elseif term then
				-- Its program ends with it.
				terminal.close(term)
			elseif s then
				M.close(s)
			elseif entry then
				saved.forget(entry)
				workspaces.remove(entry)
			end
		end
		kept = nil
		list.render()
	end,
})

-- A file opened while an agent works in it shows where at once.
greed.on("buffer.opened", function()
	participants.draw(sessions)
end)

--- How many agents work and wait for you, in sessions and in terminals, as
--- the status line shows it; nil when none do.
function M.status(): string?
	return participants.status(sessions, terminal.agents())
end

statusline.add("right", "agents", function()
	local text = M.status()
	return if text then { text = text, style = "ui.statusline.message" } else nil
end, "position")

greed.keymap.bind({ role = "command", kind = "agent-transcript" }, {
	enter = "agent-answer",
	tab = "agent-fold",
	esc = "agent-float-close",
	q = "agent-float-close",
})
-- q and esc close the list: the float, or the drawer's section as they
-- close the other sections.
core.back.provide("agents", function(view: greed.View): boolean
	return list.close(view:buffer())
end)
greed.keymap.bind({ kind = "agents" }, {
	enter = "agents-show",
	r = "agents-resume",
	h = "agents-resume-here",
	m = "agents-mark",
	["/"] = "agents-filter",
	["ctrl-a"] = "agents-act",
	p = "agent-show-pane",
	t = "agent-show-tab",
	w = "agent-show-float",
	s = "agent-show-panel",
	n = "agent-new",
	f = "agent-fork",
	x = "agents-close",
	d = "agents-diff",
	b = "agents-bring",
	R = "agents-review",
	["ctrl-c"] = "agent-stop",
})
-- These work in every mode, while typing too.
greed.keymap.bind({ kind = "agent-transcript" }, {
	["alt-enter"] = "agent-send",
	["ctrl-c"] = "agent-stop",
	["alt-q"] = "agent-answer",
	["alt-m"] = "agent-mode",
	["alt-a"] = "agent-auto",
	["alt-M"] = "agent-model",
	["alt-v"] = "paste-image",
	["alt-x"] = "agent-drop-images",
	["alt-b"] = "agent-background",
	-- Over moving between panes, which alt-h/j/k/l still do here.
	["alt-up"] = "agent-row-up",
	["alt-down"] = "agent-row-down",
})
greed.keymap.bind({ role = "typing", kind = "agent-transcript" }, {
	tab = "agent-complete",
	up = "agent-history-back",
	down = "agent-history-forward",
})

-- Each transcript's walk back through what you sent, by buffer id, while
-- what's in its box is what the walk put there.
local recalls: { [number]: core.RecallWalk } = {}

-- What you sent `s`, newest first.
local function sent(s: Session): { string }
	local out: { string } = {}
	for i = #s.entries, 1, -1 do
		local e = s.entries[i]
		if e.kind == "user" and e.text and e.text ~= "" then
			table.insert(out, e.text)
		end
	end
	return out
end

-- Puts in the box the message you sent `step` (1 older, -1 newer) from the
-- one there, among those starting with what was typed. Away from the box,
-- or on a line of it other than the first (going back) or the last, the
-- arrow moves the cursor as usual.
local function recall(ctx: greed.Context, step: number)
	local buffer, view = ctx.buffer, ctx.view
	local s = by_buffer[buffer:id()]
	local start = transcript.prompt_start(buffer)
	local pos = view:cursor()
	local edge = if step > 0 then start and buffer:line_of(start) else buffer:line_count() - 1
	if s == nil or start == nil or pos < start or buffer:line_of(pos) ~= edge then
		greed.run(if step > 0 then "move-up" else "move-down")
		return
	end
	local typed = transcript.prompt(buffer)
	local walk = recalls[buffer:id()]
	if walk == nil or walk.shown ~= typed then
		-- What you queued comes back first, to change or delete before it goes.
		if step > 0 and session.queued_by_you(s) then
			take_back(s, ctx)
			s.changed()
			return
		end
		walk = core.recall.walk(typed, sent(s))
		recalls[buffer:id()] = walk
	end
	local found = core.recall.step(walk, step)
	if found == nil then
		say(if typed == "" then "no earlier message" else `no earlier message starting {typed}`)
		return
	end
	transcript.set_prompt(buffer, found, view)
end

greed.command({
	name = "agent-history-back",
	doc = "In a transcript's box, take back what you queued to change or delete it, or put the "
		.. "message you sent before it there, one starting with what's typed; elsewhere move up",
	run = function(ctx)
		recall(ctx, 1)
	end,
})

greed.command({
	name = "agent-history-forward",
	doc = "In a transcript's box, put the message you sent after it there, or back to what was "
		.. "typed; elsewhere move down",
	run = function(ctx)
		recall(ctx, -1)
	end,
})

greed.command({
	name = "agent-complete",
	doc = "In a transcript's box, complete the slash command being typed; elsewhere, type a tab",
	run = function(ctx)
		greed.run(if slash.completing(ctx.view) then "completion-ask" else "insert-tab")
	end,
})

slash.complete(M.of)

-- Thoughts, the box's top and the turns' headings change in every
-- transcript as their options say.
local REDRAWN_BY =
	{ "agent-thoughts", "agent-box", "agent-heading", "agent-title", "agent-fold-steps" }
greed.on("option.changed", function(event: greed.OptionChanged)
	if table.find(REDRAWN_BY, event.name) then
		for _, s in sessions do
			changed(s)
		end
	elseif event.name == "agent-pane-title" then
		-- Panels and floats open already follow it too.
		for _, s in sessions do
			local buffer = buffers[s.id]
			if buffer and buffer:valid() then
				for _, view in buffer:views() do
					view:set_title(pane_title(s.name))
				end
			end
		end
	end
end)

-- In the vscode style ctrl-c copies a selection.
greed.keymap.bind({ style = "vscode", role = "typing", kind = "agent-transcript" }, {
	["ctrl-c"] = "agent-copy-or-stop",
})
greed.keymap.bind({ layer = "leader" }, {
	["i n"] = "agent-new",
	["i l"] = "agent-list",
	["i m"] = "agent-move",
	["i W"] = "claude-workspace",
})

--- Shell code in transcripts and its buttons (code.luau).
M.code = code

--- Agents handing tasks to other agents (subagent.luau).
M.subagent = require("@self/subagent")

--- Timers, recurring checks and telling you things, for Greed's own agent.
M.background = background
--- An agent's workspace changes as proposals on your files (review.luau).
M.review = review
M.subagent.offer(M)

--- Agents researching on the web through a helper (research.luau).
M.research = require("@self/research")
M.research.offer(M)
--- The instructions Greed's own agents follow: yours and the project's,
--- with the files they take in (instructions.luau).
M.instructions = require("@self/instructions")

-- An agent at work keeps the session on :q (core's on-quit).
core.file.running("agents", function()
	local found = {}
	for _, s in sessions do
		if s.status == "working" or s.status == "waiting" then
			table.insert(found, `{s.name} at work`)
		end
	end
	return found
end)

-- The most of an agent's last answer its status tells, in characters.
local SAID = 200

-- The first line of what `s` answered last, as Markdown.
local function said_last(s: Session): string?
	for i = #s.entries, 1, -1 do
		local entry = s.entries[i]
		if entry.kind == "agent" then
			local line = string.match(entry.text or "", "[^\n]*%S[^\n]*")
			return line and core.text.clip(line, SAID)
		end
	end
	return nil
end

-- Sessions as objects, for the inspector and agents: what each runs, how
-- it's doing, its transcript, and showing, stopping and closing it.
local function session_object(s: Session): core.Object
	return { kind = "agent-session", id = `agent-session:{s.id}`, label = s.name, value = s }
end

local function task_object(s: Session, task: session.Task): core.Object
	return {
		kind = "agent-task",
		id = `agent-task:{s.id}/{task.id}`,
		label = task.description,
		value = { session = s, task = task },
	}
end

-- Adds an object to `out` for each task `s` has running in the background.
local function running_task_objects(s: Session, out: { core.Object }): { core.Object }
	for _, task in session.running_tasks(s) do
		table.insert(out, task_object(s, task))
	end
	return out
end

core.objects.kind({
	name = "agent-session",
	doc = "An agent session: the agent it runs, how it's doing and its transcript",
	-- Its title and last answer quote whatever it read.
	outside = "what an agent said",
	list = function()
		local out = {}
		for _, s in sessions do
			table.insert(out, session_object(s))
		end
		return out
	end,
	get = function(key)
		for _, s in sessions do
			if tostring(s.id) == key then
				return session_object(s)
			end
		end
		return nil
	end,
	inspect = function(s: Session)
		local elsewhere = session.waits_on(s)
		local title = saved.title(s)
		return {
			name = s.name,
			-- None until it's asked something or named, so its name shows.
			title = if title ~= saved.UNTITLED then title else nil,
			-- What a session kept is known by, so it isn't listed twice.
			session_id = s.session_id,
			agent = s.agent,
			status = s.status,
			doing = s.doing,
			-- While it works these change all the time; `doing` tells then.
			said = if s.status ~= "working" then said_last(s) else nil,
			since = if s.status ~= "working" then active[s.id] else nil,
			question = asked_title(s),
			-- The object that asks it, when it's one of its own.
			asked_by = if elsewhere then elsewhere.id else nil,
			folder = s.cwd,
			workspace = if s.workspace then s.workspace.path else nil,
			tool = s.tool,
			failed = s.failed,
			tokens = s.tokens,
			window = s.window,
			spent = s.spent,
			background = #session.running_tasks(s),
		}
	end,
	relations = function(s: Session)
		local buffer = buffers[s.id]
		local transcript = if buffer then core.objects.get(`buffer:{buffer:id()}`) else nil
		return {
			transcript = if transcript then { transcript } else {},
			background = running_task_objects(s, {}),
		}
	end,
})

-- What agents left running in the background, as objects: what each is,
-- how it's doing, its output and stopping it.
core.objects.kind({
	name = "agent-task",
	doc = "Work an agent left running in the background: a command, a monitor or a helper",
	list = function()
		local out = {}
		for _, s in sessions do
			running_task_objects(s, out)
		end
		return out
	end,
	get = function(key)
		local sid, tid = string.match(key, "^(%d+)/(.+)$")
		for _, s in sessions do
			if tostring(s.id) == sid then
				local tasks: { session.Task } = s.tasks or {}
				for _, task in tasks do
					if task.id == tid then
						return task_object(s, task)
					end
				end
			end
		end
		return nil
	end,
	inspect = function(value: any)
		local task: session.Task = value.task
		local now = task.ended or greed.now()
		return {
			agent = value.session.name,
			kind = task.kind,
			description = task.description,
			state = task.state,
			summary = task.summary,
			output = task.output_file,
			took = core.time.duration(now - task.started, true),
		}
	end,
	relations = function(value: any)
		return { session = { session_object(value.session) } }
	end,
})

core.actions.action({
	kind = "agent-task",
	name = "show output",
	doc = "Open the file its output goes to",
	offers = function(target)
		return target.value.task.output_file ~= nil
	end,
	run = function(target)
		greed.open(target.value.task.output_file)
	end,
})
core.actions.set_default("agent-task", "show output")
core.actions.action({
	kind = "agent-task",
	name = "stop",
	doc = "Stop it; its agent hears it was stopped",
	danger = true,
	offers = function(target)
		local task: session.Task = target.value.task
		return task.can_stop and task.ended == nil
	end,
	run = function(target)
		greed.spawn(function()
			local ok, why = session.stop_task(target.value.session, target.value.task)
			if not ok then
				say(`couldn't stop it: {why}`)
			end
		end)
	end,
})

greed.command({
	name = "agent-background",
	doc = "List what the agent in this chat left running in the background, everyone's elsewhere, and do something with one: stop it or see its output",
	run = function(ctx)
		local here = by_buffer[ctx.buffer:id()]
		local items: { picker.Item } = {}
		local those: { Session } = if here then { here } else sessions
		for _, s in those do
			for _, task in session.running_tasks(s) do
				local took = core.time.duration(greed.now() - task.started, true)
				table.insert(items, {
					label = task.description,
					detail = if here
						then `{task.kind} · {took}`
						else `{s.name} · {task.kind} · {took}`,
					value = task_object(s, task),
				})
			end
		end
		if #items == 0 then
			say("nothing runs in the background")
			return
		end
		picker.pick("In the background", items, function(item)
			picker.act({ core.objects.target(item.value) })
		end)
	end,
})

core.actions.action({
	kind = "agent-session",
	name = "show",
	doc = "Show its transcript",
	run = function(target)
		M.show(target.value)
	end,
})
core.actions.set_default("agent-session", "show")
-- Answering the question an agent waits on, as its options say (the kinds
-- ACP names them by), from wherever the session is shown: only you, never
-- another agent.
for _, answer in
	{
		{ name = "allow", kinds = { "allow_once" }, doc = "Allow what it asks, this once" },
		{
			name = "allow-always",
			kinds = { "allow_always" },
			doc = "Allow what it asks, and the like from now on",
		},
		{
			name = "reject",
			kinds = { "reject_once", "reject_always" },
			doc = "Reject what it asks",
		},
	}
do
	-- The option of the question `s` shows that answers so, if it waits.
	local function option(s: Session): (session.Permission?, string?)
		local pending = session.pending(s)
		local asked = pending[#pending]
		if asked then
			for _, kind in answer.kinds do
				local id = option_of(asked, kind)
				if id then
					return asked, id
				end
			end
		end
		return nil, nil
	end
	core.actions.action({
		kind = "agent-session",
		name = answer.name,
		doc = answer.doc,
		yours = true,
		offers = function(target)
			local _, id = option(target.value)
			return id ~= nil
		end,
		run = function(target)
			local asked, id = option(target.value)
			if asked and id then
				asked.answer:send(id)
			end
		end,
	})
end
core.actions.action({
	kind = "agent-session",
	name = "stop",
	doc = "Stop what its agent is doing, keeping the session",
	danger = true,
	run = function(target)
		M.stop(target.value)
	end,
})
core.actions.action({
	kind = "agent-session",
	name = "continue in Claude Code",
	doc = "Go on with it in Claude Code itself, in a terminal; the session here stops",
	offers = function(target)
		return target.value.agent == "claude"
	end,
	run = function(target)
		local ok, err = M.continue_in_claude(target.value)
		if not ok then
			say(`can't continue it in Claude Code: {err}`)
		end
	end,
})
core.actions.action({
	kind = "agent-session",
	name = "close",
	doc = "Stop it and close it, its workspace removed",
	danger = true,
	run = function(target)
		M.close(target.value)
	end,
})

--- Following and talking to agents from elsewhere, like a phone (remote.luau).
M.remote = require("@self/remote")
M.remote.setup(M)

return M
