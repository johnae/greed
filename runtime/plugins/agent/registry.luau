-- The tools offered to agents, and the MCP methods that list and run them.
--
-- Every tool an agent is offered costs tokens on each request, so tools
-- come in groups: those without one are always offered, and an agent
-- switches a group on with the `tools` tool when it needs it (or the
-- `agent-tool-groups` option gives it from the start). MCP clients hear
-- that their list changed and fetch it again.

local greed = require("@greed")
local core = require("@core")
local untrusted = require("./untrusted")
local registry = core.registry

--- Who's calling a tool. `kind` says how they reach Greed: "shell" for
--- `greed ctl`, "socket" for MCP clients like `greed mcp`, "ide" for
--- Claude Code's IDE connection and "agent" for an agent running in the
--- editor. `groups` are the tool groups they switched on, which the
--- `tools` tool adds to, and `connection` is an MCP client's connection,
--- to tell when their list changes. `kind` is for telling callers apart,
--- not for trust: `from_shell(caller)` says whether a call really came
--- from a shell.
--- A call of the agent's the user rejected: the tool, the call's title,
--- and what they wrote with the rejection.
export type Refusal = { tool: string, title: string, note: string? }

export type Caller = {
	kind: "shell" | "socket" | "ide" | "agent",
	groups: { [string]: boolean },
	connection: number?,
	--- The key of the agent's session in the editor, where its questions are
	--- asked: Greed's own agent's, or the one a `greed mcp` started for an
	--- agent of the editor's says its connection is for.
	agent_session: string?,
	--- Whether the MCP client can ask its user itself (elicitation), as it
	--- said when it connected, and its name (`clientInfo`). Whether it may
	--- (`asks_itself`) is up to you, once a connection (`agent-client-asks`).
	elicits: boolean?,
	client_name: string?,
	asks_itself: boolean?,
	--- What the user rejected of the agent's calls in its current prompt,
	--- for eval's reviewer; Greed's own agent keeps it.
	refused: { Refusal }?,
	--- Takes work a call leaves going on after it returns, like a command
	--- still running: it shows as running in the background and the agent
	--- is told when it ends. Only Greed's own agent has it.
	later: ((work: Later) -> ())?,
	--- The only tools it has over MCP, in place of those Greed offers every
	--- client (`adopt`).
	serves: Serves?,
}

--- What an agent with a caller of its own is served: the tools it has now,
--- and what a call of one gives back, with whether that's an error.
export type Serves = {
	offered: () -> { Served },
	call: (name: string, input: { [string]: any }) -> (string, boolean),
}

--- A tool as it's offered over MCP.
export type Served = { name: string, description: string, input: any, kind: string? }

--- Work a tool call leaves going on after it returns (`Caller.later`).
export type Later = {
	--- What it is, for the transcript: a command line, a task.
	description: string,
	--- "command", "helper", ...
	kind: string?,
	--- Waits for it to end. Gives what the agent is told then, whether it
	--- went well, and a few words on how it ended for the transcript.
	wait: () -> (string, boolean, string?),
	--- Stops it, when it can be. `by` says what does ("by you"), if known.
	stop: ((by: string?) -> ())?,
}

--- What a tool does beyond reading, named as ACP names tool kinds.
export type Kind = "read" | "edit" | "execute" | "fetch"

--- A file for you to read, and what it's called.
export type Opens = { path: string, title: string }

export type Tool = {
	--- Letters, digits, `_` and `-`, which every MCP client accepts.
	name: string,
	--- What it does, for the agent deciding whether to use it.
	description: string,
	--- A JSON Schema for the arguments, e.g. `schema.object({ path = ... }, { "path" })`.
	input: { [string]: any }?,
	--- Who sees it: "socket" (`greed ctl`, `greed mcp` and agents in the
	--- editor; the default) or "ide" (Claude Code's IDE connection, which
	--- expects its own set of tools).
	client: ("socket" | "ide")?,
	--- The group it's offered with (see `group`); without one it's always
	--- offered.
	group: string?,
	--- What it does beyond reading: "edit" changes files or notes,
	--- "execute" runs code or programs, "fetch" reaches the network. The
	--- default is "read". Agents in Greed ask you before a tool that does
	--- more than read runs.
	kind: Kind?,
	--- It puts what it does in front of the user itself (a proposal, a
	--- question, an approval page), so agents don't ask before it runs.
	reviews: boolean?,
	--- Why a call with `args` could destroy or change something that
	--- matters (`kubectl delete`), or nil. Such a call asks you every time,
	--- whatever you allowed, and only you can say yes.
	danger: ((args: { [string]: any }) -> string?)?,
	--- What a call with `args` will do, in full, as Markdown, for the
	--- question that asks you: a message and where it goes, say. Without
	--- it the question lists the arguments.
	preview: ((args: { [string]: any }) -> string?)?,
	--- Whether you said in advance that a call with `args` needs no asking,
	--- in a setting of yours (rooms agents may send to): such a call runs
	--- without your yes, risky or not.
	allowed: ((args: { [string]: any }) -> boolean)?,
	--- What a yes to a call with `args` covers for the rest of the agent's
	--- session, in words ("the ui block jj"): later calls covering the same
	--- don't ask, unless they're risky. Greed's own agent goes by it.
	covers: ((args: { [string]: any }) -> string?)?,
	--- It does more than read but nothing that needs your say, like
	--- checking a plugin in a sandbox, so agents don't ask before it runs.
	sandboxed: boolean?,
	--- Calls of it next to each other in one answer run at once, as helper
	--- agents each working on a task do. Greed's own agent runs the rest
	--- one after another.
	parallel: boolean?,
	--- Only for `greed ctl` and the programs Greed's shell runs, like
	--- `greed edit`: agents aren't offered it and can't call it.
	shell_only: boolean?,
	--- What a call with `args` leaves for you to read, a doc it writes, or
	--- nil: once it's done, the agent's chat shows it as a card that opens
	--- the file.
	opens: ((args: { [string]: any }) -> Opens?)?,
	--- Does the work for `caller`. It can wait, e.g. for the user. A string
	--- result goes to the agent as is, one made with `result` as that MCP
	--- result, anything else as JSON. Errors go back as errors.
	run: (args: { [string]: any }, caller: Caller) -> any,
}

--- A piece of an MCP tool result, like `{ type = "text", text = "..." }`.
export type Content = { [string]: any }

-- The tools offered, by client and name.
local tools: { [string]: { [string]: Tool } } = {}

-- What each group is for, by name.
local groups: { [string]: string } = {}

-- The groups each MCP connection switched on, by connection.
local switched: { [number]: Caller } = {}

-- Tells the MCP client on `connection` its tools changed, to ask for them
-- again. Plugins offering or calling tools set it off, so it's vouched for:
-- it only ever sends that notice.
local function tell_changed(connection: number)
	local method = "notifications/tools/list_changed"
	pcall(greed.vouch, greed.control.send, connection, method, nil)
end

-- Tells every connected one.
local function announce()
	for connection in switched do
		tell_changed(connection)
	end
end

greed.option.define({
	name = "agent-tool-groups",
	needs = "eval",
	doc = 'The tool groups agents get from the start, besides those they switch on: names with spaces between, or "all"',
	default = "plan",
})

local M = {}

--- Helpers for the JSON Schemas of tools' arguments.
M.schema = {
	--- An object with `properties`, of which those named in `required`
	--- must be given.
	object = function(properties: { [string]: any }, required: { string }?): { [string]: any }
		return { type = "object", properties = properties, required = required }
	end,
}

--- Offers `spec` to agents and `greed ctl`. A tool with the same name is
--- replaced. It goes when the plugin that offered it does.
function M.tool(spec: Tool)
	assert(string.match(spec.name, "^[%w_%-]+$"), "tool names are letters, digits, _ and -")
	-- An empty `required` would go out as `{}`, and clients like Claude
	-- Code then reject every tool in the list along with it.
	local input = spec.input
	if input and type(input.required) == "table" and next(input.required) == nil then
		input.required = nil
	end
	local client = spec.client or "socket"
	local named = tools[client] or {}
	tools[client] = named
	local remove = registry.set(named, spec.name, spec)
	-- Agents connected now hear of it, and of it going, so a plugin you
	-- just approved can be used at once.
	greed.vouch(announce)
	greed.plugin.cleanup(function()
		remove()
		greed.vouch(announce)
	end)
end

-- Whether you said in advance that `tool` may run with `args` (its
-- `allowed`); when that can't be told, you didn't.
local function allowed(tool: Tool, args: { [string]: any }): boolean
	if tool.allowed == nil then
		return false
	end
	local ok, yes = pcall(tool.allowed, args)
	return ok and yes == true
end

--- Whether an agent should ask you before `tool` runs: it does more than
--- read, and puts nothing in front of you itself. With the call's `args`,
--- not when you allowed that call in advance.
function M.asks(tool: Tool, args: { [string]: any }?): boolean
	local asks = (tool.kind or "read") ~= "read" and not tool.reviews and not tool.sandboxed
	return asks and not (args ~= nil and allowed(tool, args))
end

local covering: { (path: string) -> string? } = {}

--- Says what a yes to an agent changing a file covers for the rest of its
--- session, in the words a tool's `covers` uses, or nil for one that asks
--- each time. For files outside the project that a tool writes too, like a
--- saved ui block. It goes when the plugin that added it does.
function M.covers_file(rule: (path: string) -> string?)
	greed.plugin.cleanup(registry.put(covering, rule))
end

--- What a yes to changing the file at `path` covers (`covers_file`), if
--- it covers anything more than that change.
function M.covered_file(path: string): string?
	for _, rule in covering do
		local covers = rule(path)
		if covers then
			return covers
		end
	end
	return nil
end

--- Why a call of `tool` with `args` is risky (its `danger`), or nil, also
--- when you allowed it in advance. One that can't be checked is risky.
function M.danger(tool: Tool, args: { [string]: any }): string?
	local danger = tool.danger
	if danger == nil or allowed(tool, args) then
		return nil
	end
	local ok, why = pcall(danger, args)
	return if ok then why else `may be risky, checking it failed: {M.error_text(why)}`
end

--- What a question about another program's tool call, given `input`, says
--- beside the command, when it `runs` one (`command`, or else `cmd`), and
--- the address a `fetch` names, which show already: the rest of what it's
--- given, as Markdown, or nil for nothing more. What a command is for and
--- how long it may take, and what a page is read for, say nothing of what
--- it does.
function M.rest(input: { [string]: any }, kind: string?, runs: boolean): string?
	local left = table.clone(input)
	if runs then
		left[if left.command ~= nil then "command" else "cmd"] = nil
		left.description, left.timeout = nil, nil
	end
	if kind == "fetch" then
		left.url, left.prompt = nil, nil
	end
	return if next(left) ~= nil then M.arguments(left) else nil
end

--- The whole of what a call of `tool` with `args` will do, as Markdown,
--- for a question about it: the tool's `preview`, or else each argument
--- in full, one after another.
function M.preview(tool: Tool, args: { [string]: any }): string
	local preview = tool.preview
	if preview then
		local ok, shown = pcall(preview, args)
		if ok and type(shown) == "string" and shown ~= "" then
			return shown
		end
	end
	return M.arguments(args)
end

--- Each of `args` in full, one after another, as Markdown.
function M.arguments(args: { [string]: any }): string
	local names: { string } = {}
	for name in args do
		table.insert(names, tostring(name))
	end
	table.sort(names)
	local parts: { string } = {}
	for _, name in names do
		local value = args[name]
		local text = if type(value) == "string" then value else greed.json.encode(value)
		table.insert(parts, `{name}:\n{core.text.fenced(text)}`)
	end
	return table.concat(parts, "\n\n")
end

--- What a call of the tool `name` with `args` leaves for you to read (its
--- `opens`), if anything.
function M.opens(name: string, args: any): Opens?
	local tool = (tools.socket or {})[name]
	local opens = if tool then tool.opens else nil
	if opens == nil or type(args) ~= "table" then
		return nil
	end
	local ok, found = pcall(opens, args)
	return if ok then found else nil
end

-- The arguments that best say what a call is about, in the order they're
-- looked for.
local TELLING =
	{ "path", "file", "query", "pattern", "name", "symbol", "group", "url", "command", "task" }

--- A call of tool `name` with `args` as a line names it: the tool and what
--- it's about, like "read src/main.rs", paths from `root`.
function M.title(name: string, args: { [string]: any }, root: string): string
	for _, key in TELLING do
		local value = args[key]
		if type(value) == "string" and value ~= "" then
			if key == "path" or key == "file" then
				value = core.project.relative(value, root)
			end
			local line = string.match(value, "^[^\n]*") or value
			return `{name} {core.text.clip(line, 50)}`
		end
	end
	return name
end

-- The callers made for calls from a shell (`greed ctl`). Only the registry
-- makes them, so a plugin can't pass one off as its own.
local shells: { [Caller]: boolean } = setmetatable({}, { __mode = "k" }) :: any

--- Whether `caller` is a call from your own shell (`greed ctl` you run),
--- whose user can run anything already.
function M.from_shell(caller: Caller?): boolean
	return caller ~= nil and shells[caller] == true
end

-- The results made with `result`, so data a tool returns that happens to
-- have a `content` field still goes to the agent as data.
local results: { [any]: boolean } = setmetatable({}, { __mode = "k" }) :: any

--- An MCP tool result, for a tool to return as it is: `content` is text,
--- or pieces like `{ type = "text", text = "..." }`.
function M.result(content: string | { Content }, is_error: boolean?): { [string]: any }
	local pieces: { Content } = if type(content) == "string"
		then { { type = "text", text = content } }
		else content
	local made = { content = pieces, isError = is_error == true }
	results[made] = true
	return made
end

--- A tool's error as text for an agent to read. One from a capability
--- check says how a plugin author would fix it; an agent reads that as an
--- instruction to change Greed's plugins, so it's told to stop instead.
function M.error_text(err: any): string
	local text = tostring(err)
	if string.find(text, "to capabilities in", 1, true) then
		local note = "This is a limit on what Greed's plugins may do, not something to work "
			.. "around: don't change any plugin.toml's capabilities. Tell the user what failed."
		text ..= "\n\n" .. note
	end
	return text
end

--- What a tool returned, as text for an agent to read: a string as it is,
--- a `result`'s text pieces, anything else as JSON.
function M.as_text(value: any): string
	if type(value) == "string" then
		return value
	elseif results[value] then
		local parts = {}
		for _, piece in value.content do
			if type(piece.text) == "string" then
				table.insert(parts, piece.text)
			end
		end
		return table.concat(parts, "\n")
	end
	return greed.json.encode(value)
end

-- Says in the `tools` tool which groups there are; set once it's made.
local describe_groups = function() end

--- Names a group of tools and says what it's for, in a line the agent
--- reads when deciding whether to switch it on. It goes when the plugin
--- that named it does.
function M.group(name: string, description: string)
	local remove = registry.set(groups, name, description)
	describe_groups()
	greed.plugin.cleanup(function()
		remove()
		describe_groups()
	end)
end

--- The groups of tools, one a line ("notes: Your notes and their
--- todos..."), sorted by name, so an agent knows what switching one on
--- would give it before it asks.
function M.groups_text(): string
	local lines = {}
	for name, description in groups do
		table.insert(lines, `- {name}: {description}`)
	end
	table.sort(lines)
	return table.concat(lines, "\n")
end

local function sorted(list: { Tool }): { Tool }
	table.sort(list, function(a: Tool, b: Tool)
		return a.name < b.name
	end)
	return list
end

--- Every tool offered to `client` (default "socket"), in every group,
--- sorted by name.
function M.tools(client: ("socket" | "ide")?): { Tool }
	local list = {}
	local named: { [string]: Tool } = tools[client or "socket"] or {}
	for _, tool in named do
		table.insert(list, tool)
	end
	return sorted(list)
end

-- The set of tools `caller` gets: Claude Code's IDE connection its own,
-- everyone else the socket's.
local function client_of(caller: Caller): "socket" | "ide"
	return if caller.kind == "ide" then "ide" else "socket"
end

--- Whether `caller` gets the tools of `group`: it switched it on, or the
--- option gives it.
local function has(caller: Caller, group: string): boolean
	if caller.groups[group] then
		return true
	end
	local option = tostring(greed.option.get("agent-tool-groups") or "")
	for name in string.gmatch(option, "[%w_%-]+") do
		if name == group or name == "all" then
			return true
		end
	end
	return false
end

--- The tools `caller` is offered now: those in no group, and those in the
--- groups it has, sorted by name. A shell (`greed ctl`) gets every one.
function M.offered(caller: Caller): { Tool }
	local all = M.tools(client_of(caller))
	if caller.kind == "shell" then
		return all
	end
	local list = {}
	for _, tool in all do
		if not tool.shell_only and (tool.group == nil or has(caller, tool.group)) then
			table.insert(list, tool)
		end
	end
	return list
end

--- A caller for an agent running in the editor, with no groups switched
--- on yet.
function M.caller(): Caller
	return { kind = "agent", groups = {} }
end

-- The callers made ahead for agents the editor starts, by the keys of their
-- sessions (`adopt`).
local adopted: { [string]: Caller } = {}

--- What the keys of sessions with a caller of their own start with, so a
--- client that says one is never taken for any other agent, which would get
--- every tool: not once its session is over, nor after this plugin reloads.
M.SERVED = "served-"

-- What a client gets whose caller is gone.
local NONE: Serves = {
	offered = function()
		return {}
	end,
	call = function()
		return "its session is over", true
	end,
}

--- Has the MCP client that says it's for the agent session `key` call as
--- `caller`, with only the tools that `serves`. The key starts with `SERVED`.
--- Returns what ends that.
function M.adopt(key: string, caller: Caller): () -> ()
	assert(string.sub(key, 1, #M.SERVED) == M.SERVED, "the key must start with SERVED")
	local remove = registry.set(adopted, key, caller)
	greed.plugin.cleanup(remove)
	return remove
end

-- The caller for a request. An MCP client's is its connection's, kept
-- while the connection is open.
local function caller_of(request: greed.ControlRequest): Caller
	if request.client == "shell" or request.client == "agent_shell" then
		-- `greed ctl` an agent runs gets a shell's tools, but its calls are
		-- the agent's: only your own shell's are yours.
		local shell: Caller = { kind = "shell", groups = {} }
		if request.client == "shell" then
			shells[shell] = true
		end
		return shell
	end
	local connection = request.connection
	if connection == nil or request.client ~= "socket" then
		return { kind = "ide", groups = {} }
	end
	local known = switched[connection]
	if known == nil then
		local key = request.agent_session
		known = (if key then adopted[key] else nil)
			or {
				kind = "socket",
				groups = {},
				agent_session = key,
				serves = if key and string.sub(key, 1, #M.SERVED) == M.SERVED then NONE else nil,
			} :: Caller
		known.connection = connection
		switched[connection] = known
	end
	return known
end

--- One tool call of an agent's, which the agent can take back before it's
--- answered: an MCP client with `notifications/cancelled` or by closing its
--- connection, Greed's own agent when you stop its turn. What the call left
--- waiting, like a proposal, listens and goes.
export type Call = {
	cancelled: boolean,
	--- The MCP connection it came on, if it did.
	connection: number?,
	--- The key of the agent's session in the editor (`Caller`), if it has
	--- one.
	agent_session: string?,
	listeners: { () -> () },
}

--- A call for `connection`, or for an agent in the editor, whose session's
--- key is `agent_session`.
function M.new_call(connection: number?, agent_session: string?): Call
	return {
		cancelled = false,
		connection = connection,
		agent_session = agent_session,
		listeners = {},
	}
end

-- The call each tool runs for, by the thread it runs in.
local running: { [thread]: Call } = setmetatable({}, { __mode = "k" }) :: any

--- Runs `f` as part of `call`, in this thread.
function M.within_call<T>(call: Call, f: () -> T): T
	local thread = coroutine.running()
	local outer = running[thread]
	running[thread] = call
	local ok, result = pcall(f)
	running[thread] = outer
	if not ok then
		error(result, 0)
	end
	return result
end

--- The call this thread runs for, if any.
function M.current_call(): Call?
	return running[coroutine.running()]
end

--- Whether the call this thread runs for was taken back, so nothing should
--- be asked for it any more.
function M.taken_back(): boolean
	local call = M.current_call()
	return call ~= nil and call.cancelled
end

--- Calls `listener` once `call` is taken back. Returns what stops it.
function M.on_cancel(call: Call, listener: () -> ()): () -> ()
	return registry.put(call.listeners, listener)
end

--- Takes `call` back: what it left waiting hears so, once.
function M.cancel_call(call: Call)
	if call.cancelled then
		return
	end
	call.cancelled = true
	registry.tell(call.listeners)
end

--- Calls `gone` once the call this thread runs for is taken back, now if it
--- was already, to close what it put in front of you. Returns what stops it.
function M.if_taken_back(gone: () -> ()): () -> ()
	local call = M.current_call()
	if call == nil then
		return function() end
	elseif call.cancelled then
		gone()
		return function() end
	end
	return M.on_cancel(call, gone)
end

--- What a call waits on you for outside its agent's chat: in words, like
--- "code to approve", and the object it is, if it's one ("question:3f9a").
export type Wait = { what: string, id: string? }

local waits: { (call: Call, wait: Wait, over: boolean) -> () } = {}

--- Calls `listener` when a tool call starts waiting on you, and again with
--- `over` when it's done. It goes when the plugin that added it does.
function M.on_wait(listener: (call: Call, wait: Wait, over: boolean) -> ())
	greed.plugin.cleanup(registry.put(waits, listener))
end

--- Runs `ask`, which waits for the user, and returns what it returns. Its
--- agent's session says meanwhile that it waits on them for `wait`. `close`
--- closes what it put in front of them if the call is taken back.
function M.wait_for_user<T>(wait: Wait, ask: () -> T, close: (() -> ())?): T
	local call = M.current_call()
	if call == nil then
		return ask()
	end
	registry.tell(waits, call, wait, false)
	local stop = if close then M.if_taken_back(close) else nil
	local ok, result = pcall(ask)
	if stop then
		stop()
	end
	registry.tell(waits, call, wait, true)
	if not ok then
		error(result, 0)
	end
	return result
end

-- A question asked for an agent (core.questions) is such a wait too.
greed.plugin.cleanup(core.questions.around(function(asked, what)
	return M.wait_for_user({ what = what, id = asked.id }, asked.wait, asked.withdraw)
end))

-- MCP tool calls still running, each with its connection (or client) and
-- the id the client gave it, for `notifications/cancelled` to find, or
-- false when it gave none.
local open_calls: { [Call]: string | false } = {}

local function call_key(request: greed.ControlRequest, id: any): string
	return `{request.connection or request.client}:{id}`
end

--- Why `arguments` don't fit `tool`'s schema, naming what it takes: one it
--- doesn't know (unless its schema takes any), or a required one missing.
--- Nil when they fit.
function M.check(tool: Tool, arguments: any): string?
	local input = tool.input
	if input == nil or input.type ~= "object" then
		return nil
	end
	local properties: { [string]: any } = input.properties or {}
	local required: { string } = input.required or {}
	local function takes(): string
		local names: { string } = {}
		for name in properties do
			table.insert(names, if table.find(required, name) then `{name} (required)` else name)
		end
		table.sort(names)
		return if #names == 0 then "nothing" else table.concat(names, ", ")
	end
	if type(arguments) ~= "table" then
		return `{tool.name} takes an object of arguments: {takes()}`
	end
	if not input.additionalProperties then
		local unknown: { string } = {}
		for key in arguments do
			local name = tostring(key)
			if properties[name] == nil then
				table.insert(unknown, name)
			end
		end
		if #unknown > 0 then
			table.sort(unknown)
			return `{tool.name} has no argument {table.concat(unknown, ", ")}; it takes {takes()}`
		end
	end
	for _, name in required do
		if arguments[name] == nil then
			return `{tool.name} needs {name}; it takes {takes()}`
		end
	end
	return nil
end

--- What a tool asks the user about: a risky call an agent made through
--- MCP, or something of its own (`ask_in_session`).
export type Question = {
	--- What the call does, like "Send a chat message".
	title: string,
	--- Why it's asked: what makes it risky.
	why: string?,
	--- All of what it would do, to read before answering.
	preview: string,
	--- What to highlight `preview` as where it shows on its own.
	language: string?,
	kind: Kind?,
	--- What yes and no are called, for a `title` that is the whole question
	--- ("Remember for this project: ..."); without it the user is asked
	--- whether to allow `title`. Without `yes`, it can only be refused
	--- there, for something you say yes to in the editor.
	answers: { yes: string?, no: string }?,
	--- Whether a yes may hold for the rest of the agent's session too.
	lasting: boolean?,
	--- Called with what takes the question back unanswered, for something
	--- you may also answer in the editor, once you have.
	withdraw: ((take_back: () -> ()) -> ())?,
}

--- Asks the user about `question` in the agent session `agent_session` of
--- the editor: true or false for their answer, nil when it isn't one it
--- knows. What they wrote with a no comes second, unless the agent gets it
--- as their next message, and third whether their yes holds for the rest
--- of the agent's session (only when the question is `lasting`).
export type Asker = (agent_session: string, question: Question) -> (boolean?, string?, boolean?)

local askers: { Asker } = {}

--- Has `asker` ask the questions of the agents the editor runs in
--- their own sessions, where you see and answer the rest of what they ask
--- (Matrix included). It goes when the plugin that added it does.
function M.asker(asker: Asker)
	greed.plugin.cleanup(registry.put(askers, asker))
end

greed.option.define({
	name = "agent-client-asks",
	doc = 'Whether an MCP client that says it can ask you itself, like Claude Code in a terminal, asks you there about agents\' risky calls: "ask" (asks you in Greed first, once for each connection), "always" or "never" (always asked in Greed)',
	default = "ask",
	choices = { "ask", "always", "never" },
})
core.risk.option("agent-client-asks", "changes who may answer an agent's risky calls")

-- Asks you in Greed whether `caller`'s client may ask you itself from now
-- on, for as long as it's connected; whether you let it.
local function let_ask_itself(caller: Caller): boolean
	local name = caller.client_name or "An MCP client"
	return core.questions.allow({
		title = `{name} says it can ask you itself what its agent wants to do. Let it?`,
		why = "Allowed, it asks about risky calls in its own window for as long as it's connected; "
			.. "otherwise they're asked here. If you didn't just start it or use it, deny it: an "
			.. "agent that starts `greed mcp` itself could answer its own questions.",
	}, "whether it may ask you itself")
end

--- Asks the user `question` in the session of `caller`'s agent, when the
--- editor runs it: their answer, and what they wrote with a no, as an
--- `Asker` gives them; a yes to a call taken back meanwhile counts as a no.
--- Nil when it has no session here to ask in.
function M.ask_in_session(
	caller: { agent_session: string? },
	question: Question
): (boolean?, string?, boolean?)
	local agent_session = caller.agent_session
	if agent_session then
		if M.taken_back() then
			return false, nil, nil
		end
		for _, asker in askers do
			local answer, note, lasting = asker(agent_session, question)
			if answer ~= nil then
				local yes = answer and not M.taken_back()
				return yes, note, yes and lasting
			end
		end
	end
	return nil, nil, nil
end

-- Asks the user whether to allow `question` in a question of its own, which
-- they answer from anywhere. `what` says what the agent waits for. Whether
-- they do, and whether for the rest of its session.
local function ask_apart(question: Question, what: string): (boolean, boolean)
	local choices: { core.QuestionChoice } = {
		{ key = "y", name = "Allow" },
		{ key = "n", name = "Deny", refuses = true },
	}
	if question.lasting then
		table.insert(choices, 2, { key = "s", name = "Allow for this session" })
	end
	local picked = core.questions.ask({
		title = `An agent asks: allow {question.title}?`,
		why = question.why,
		shows = question.preview,
		language = question.language,
		choices = choices,
	}, what)
	local lasting = question.lasting == true and picked == 2
	return picked == 1 or lasting, lasting
end

--- Asks the user whether to allow `question`, in the session of `caller`'s
--- agent when the editor runs it, or else in a question of its own, which
--- they answer from anywhere. `what` says what the agent waits for then.
--- Whether they do, and whether for the rest of the agent's session.
function M.allows(caller: Caller, question: Question, what: string): (boolean, boolean)
	local yes, _, lasting = M.ask_in_session(caller, question)
	if yes == nil then
		return ask_apart(question, what)
	end
	return yes, lasting == true
end

-- Asks the user about `question` where `caller`'s agent works: in its
-- session in the editor, or in the MCP client itself when it can ask
-- (elicitation), like Claude Code in a terminal. True or false for the
-- answer, nil when there's no such place, or asking there failed.
local function asked_where_it_works(caller: Caller, question: Question): boolean?
	if caller.agent_session then
		-- The editor runs it: it asks you here, never through its own UI,
		-- which the editor may not show.
		return (M.ask_in_session(caller, question))
	end
	local connection = caller.connection
	if not caller.elicits or connection == nil then
		return nil
	end
	-- Any program on the socket can say it asks its user, an agent's own
	-- `greed mcp` too, and then answer itself: so only one you let.
	local mode = greed.option.get("agent-client-asks")
	if mode == "never" then
		return nil
	elseif caller.asks_itself == nil then
		caller.asks_itself = mode == "always" or let_ask_itself(caller)
	end
	if not caller.asks_itself then
		return nil
	end
	local answer = greed.control.request(connection, "elicitation/create", {
		message = `Greed: {question.title}, {question.why}. Allow it?\n\n{question.preview}`,
		requestedSchema = { type = "object", properties = {} },
	})
	if type(answer) ~= "table" or type(answer.action) ~= "string" then
		return nil
	end
	return answer.action == "accept"
end

--- Runs the tool `name` as `caller` would through MCP, and wraps what it
--- returns the way MCP wants. Tools `caller` isn't offered are there to
--- call too: an agent that remembers one needn't switch its group on
--- first. Arguments that don't fit its schema are an error, before it runs.
function M.call(name: string, arguments: { [string]: any }, caller: Caller)
	local tool = (tools[client_of(caller)] or {})[name]
	if tool == nil or (tool.shell_only and caller.kind ~= "shell") then
		return M.result(`there is no tool called {name}`, true)
	end
	local wrong = M.check(tool, arguments)
	if wrong then
		return M.result(wrong, true)
	end
	-- A risky call from anyone but you, in your own shell, waits for your
	-- yes. So does any change `greed ctl` makes for an agent: nothing
	-- else, like Claude Code's asking for an MCP tool, stands before it.
	local why: string? = nil
	if not M.from_shell(caller) then
		why = M.danger(tool, arguments)
		if why == nil and caller.kind == "shell" and M.asks(tool, arguments) then
			why = "an agent asked for it through greed ctl"
		end
	end
	if why then
		local label = M.title(tool.name, arguments, greed.project.current().root)
		local question: Question = {
			title = label,
			why = why,
			preview = M.preview(tool, arguments),
			kind = tool.kind,
		}
		local allowed = asked_where_it_works(caller, question)
		if allowed == nil then
			allowed = ask_apart(question, label)
		end
		if not allowed then
			return M.result(`the user didn't allow it: {label} {why}`, true)
		end
	end
	local call = M.current_call() or M.new_call(caller.connection, caller.agent_session)
	local ok, result = pcall(M.within_call, call, function()
		return tool.run(arguments, caller)
	end)
	if not ok then
		return M.result(M.error_text(result), true)
	elseif results[result] then
		return result
	end
	return M.result(M.as_text(result))
end

--- What an agent is told about building something new in Greed for the
--- user: a ui block for what they look at and act on, a plugin for how
--- the editor behaves, and how the two combine.
M.BUILDING = "When the user asks for something new in Greed: for something they look at and act "
	.. "on (a tool over a CLI, API or database like a terminal UI for kubectl or a GitHub client, "
	.. "a dashboard, a form), write a ui block: switch on the ui tool group and use ui_guide, "
	.. "ui_show to try it, and ui_save to make it a command and a key. To change how the editor "
	.. "itself behaves (editing commands, keys for what's there, hooks on events, language "
	.. "settings, a new data source), write a plugin: switch on the plugins tool group and use "
	.. "plugin_guide, then plugin_try until it passes, then plugin_install, which installs it in "
	.. "their own config after they review it. The two combine: a block runs a plugin's commands "
	.. "with command() and reads its data sources, so when a block can't do something, add that "
	.. "piece as a plugin and keep the interface a block. Don't write either into the project, "
	.. "even when the project is Greed's own code, unless they ask you to change the project."

--- What an MCP client is told about Greed as it connects: where the
--- user's config is, and how to add to Greed, for agents that come with
--- their own system prompt.
function M.instructions(): string
	local lines = {
		"Greed is the editor the user is working in; these tools see what they see, unsaved changes included.",
		M.BUILDING,
		untrusted.NOTE,
		"More tools come in groups, switched on with the tools tool. Look there first for what "
			.. "they cover, like the user's notes and todos, rather than searching the project:\n"
			.. M.groups_text(),
	}
	local config = greed.fs.dirs().config
	if config then
		table.insert(
			lines,
			`The user's Greed config is {config}/init.luau: settings like options, a language's indent `
				.. "or the theme go there, and it runs again when saved. describe gives an option's name and values."
		)
	end
	return table.concat(lines, "\n")
end

local methods: { [string]: (request: greed.ControlRequest) -> any } = {
	initialize = function(request)
		local params = request.params
		local capabilities = params and params.capabilities
		if type(capabilities) == "table" and capabilities.elicitation ~= nil then
			local client = caller_of(request)
			client.elicits = true
			local info = params.clientInfo
			if type(info) == "table" and type(info.name) == "string" then
				client.client_name = core.text.clip(info.name, 60)
			end
		end
		return {
			protocolVersion = params and params.protocolVersion or "2025-06-18",
			capabilities = { tools = { listChanged = true } },
			serverInfo = { name = "greed", version = "0.1" },
			instructions = M.instructions(),
		}
	end,
	ping = function()
		return {}
	end,
	["tools/list"] = function(request)
		local list = {}
		local caller = caller_of(request)
		local offered: { Served } = if caller.serves
			then caller.serves.offered()
			else M.offered(caller) :: { any }
		for _, tool in offered do
			table.insert(list, {
				name = tool.name,
				description = tool.description,
				inputSchema = tool.input or { type = "object", properties = {} },
				annotations = {
					readOnlyHint = (tool.kind or "read") == "read",
					openWorldHint = tool.kind == "fetch",
				},
			})
		end
		return { tools = greed.json.array(list) }
	end,
	["tools/call"] = function(request)
		local params = request.params
		local call = M.new_call(request.connection, request.agent_session)
		open_calls[call] = request.rpc_id ~= nil and call_key(request, request.rpc_id)
		local ok, result = pcall(M.within_call, call, function(): any
			local caller = caller_of(request)
			if caller.serves then
				return M.result(caller.serves.call(params.name, params.arguments or {}))
			end
			return M.call(params.name, params.arguments or {}, caller)
		end)
		open_calls[call] = nil
		if not ok then
			error(result, 0)
		end
		return result
	end,
	-- The client gave up on a call, as Claude Code does when you stop it.
	["notifications/cancelled"] = function(request)
		local id = request.params and request.params.requestId
		if id == nil then
			return nil
		end
		local key = call_key(request, id)
		for call, its_key in table.clone(open_calls) do
			if its_key == key then
				M.cancel_call(call)
			end
		end
		return nil
	end,
}

--- Answers the session method `name` (beside MCP's) with what `handler`
--- returns, like `status/watch`; an error it raises goes back as the
--- error. It goes when the plugin that added it does.
function M.method(name: string, handler: (request: greed.ControlRequest) -> any)
	greed.plugin.cleanup(registry.set(methods, name, handler))
end

greed.on("control.request", function(request: greed.ControlRequest)
	local method = methods[request.method]
	-- Notifications, like notifications/initialized, need no answer, but the
	-- socket waits for one.
	if method == nil and string.sub(request.method, 1, 14) == "notifications/" then
		greed.control.reply(request.id, nil)
	elseif method == nil then
		greed.control.reply(request.id, nil, `unknown method {request.method}`)
	else
		local ok, result = pcall(method, request)
		if ok then
			greed.control.reply(request.id, result)
		else
			greed.control.reply(request.id, nil, tostring(result))
		end
	end
end)

-- Who hears of callers that are done.
local ended: { (caller: Caller) -> () } = {}

--- Calls `listener` with each caller that's done: an MCP client whose
--- connection closed, or an agent in the editor whose session ended
--- (`done`), so what was kept for it, like an answer for the rest of its
--- session, goes. It goes when the plugin that added it does.
function M.on_done(listener: (caller: Caller) -> ())
	table.insert(ended, listener)
	greed.plugin.cleanup(registry.remover(ended, listener))
end

--- Says `caller`, an agent's in the editor, is done: its session ended.
function M.done(caller: Caller)
	registry.tell(ended, caller)
end

-- Nobody hears the answers of a client that went, so its calls are taken
-- back: a page one of them shows closes, and a yes can't run it any more.
greed.on("control.closed", function(event: greed.ControlClosed)
	for call in table.clone(open_calls) do
		if call.connection == event.connection then
			M.cancel_call(call)
		end
	end
	local caller = switched[event.connection]
	switched[event.connection] = nil
	if caller then
		M.done(caller)
	end
end)

-- The names of the tools in `group`, sorted, with commas between.
local function members(group: string): string
	local names = {}
	for _, tool in M.tools() do
		if tool.group == group then
			table.insert(names, tool.name)
		end
	end
	return table.concat(names, ", ")
end

-- The groups' names, sorted.
local function group_names(): { string }
	local names = {}
	for name in groups do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

-- The groups and what's in them, for the agent to pick from.
local function listing(caller: Caller): string
	local lines = {}
	for _, name in group_names() do
		local on = if has(caller, name) then " (on)" else ""
		table.insert(lines, `{name}{on}: {groups[name]}. Tools: {members(name)}`)
	end
	return table.concat(lines, "\n")
end

local TOOLS = "More of Greed's tools, in groups you switch on when you need them: without "
	.. "arguments, the groups and what's in each; with group, switches that group on so "
	.. "its tools are offered from now on."

local tools_tool: Tool = {
	name = "tools",
	description = TOOLS,
	input = M.schema.object({ group = { type = "string", description = "The group to switch on" } }),
	run = function(args, caller)
		local group = args.group
		if group == nil then
			return listing(caller)
		elseif groups[group] == nil then
			error(
				`there's no group called {group}; the groups are {table.concat(group_names(), ", ")}`,
				0
			)
		elseif caller.kind == "shell" then
			return "every tool is offered to you already"
		end
		caller.groups[group] = true
		if caller.connection then
			tell_changed(caller.connection)
		end
		return `switched on {group}: {members(group)}`
	end,
}
M.tool(tools_tool)

-- The groups are named in the tool's description and allowed as its
-- argument, so an agent needn't guess at them or list them first.
describe_groups = function()
	local names = group_names()
	local said = {}
	for _, known in names do
		table.insert(said, `{known} ({groups[known]})`)
	end
	tools_tool.description = `{TOOLS} The groups: {table.concat(said, "; ")}.`
	tools_tool.input = M.schema.object({
		group = { type = "string", description = "The group to switch on", enum = names },
	})
end

return M
