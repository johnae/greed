-- An agent session over the Agent Client Protocol: the agent program, its
-- ACP session, what it has said and done (the entries a transcript shows),
-- and the client side of the protocol: reading and writing files, running
-- programs and asking you for permission.
local greed = require("@greed")
local core = require("@core")
local image_files = require("@image")
local agent = require("@agent")

local M = {}

export type Status = "starting" | "idle" | "working" | "waiting" | "exited"

--- A tool call, as the agent reports it.
export type Tool = {
	id: string,
	title: string,
	--- The title as the agent sent it, which names an MCP tool in full.
	named: string?,
	kind: string?,
	--- The command line it runs, for one that runs a command.
	command: string?,
	--- What the agent says the command is for, in a few words.
	description: string?,
	status: string?,
	--- The files it says it touches.
	locations: { string }?,
	--- The images its output has.
	pictures: { Picture }?,
	--- What one of the tools Greed serves it was given (`Session.shows`).
	input: { [string]: any }?,
	--- A line or two about what it did: a diff's size, a bit of output.
	detail: { string },
	--- All of its output, shown when it's unfolded.
	output: { string },
	open: boolean,
	--- The `session_id` of the helper agent this call handed a task to
	--- (subagent.luau), whose transcript enter on its row shows.
	helper: string?,
	--- What it leaves for you to read once it's done, like a doc it wrote:
	--- its row is a card that opens it.
	opens: agent.Opens?,
	--- The row of a task running in the background (`Task`), which isn't
	--- a step of the turn: it neither keeps the agent working nor folds.
	background: boolean?,
	--- The row that says again, at the bottom, that a background task ended.
	ended_row: boolean?,
}

--- Work an agent left running in the background, as Claude's adapter
--- reports it (`async_task_*` updates): a command, a monitor, a helper,
--- or "turn", the agent working without a prompt, as when a command it
--- left running ended.
export type Task = {
	id: string,
	name: string,
	--- "task", "monitor", "workflow", "turn", or what the agent calls it.
	kind: string,
	description: string,
	--- "running", "paused", "completed", "failed" or "stopped".
	state: string,
	--- What it came to, when it says.
	summary: string?,
	--- The file its output goes to, when it says.
	output_file: string?,
	can_stop: boolean,
	--- When it started and ended, on `greed.now()`'s clock.
	started: number,
	ended: number?,
	--- Its row in the transcript, for those the agent shows there.
	row: Tool?,
	--- How to stop it, for work Greed runs itself; told what stopped it, as
	--- `cancel` is.
	stop: ((by: string?) -> ())?,
}

--- A question the agent waits on you for.
export type Permission = {
	--- What an answer from elsewhere names it by, so it can't land on
	--- another question.
	id: string,
	title: string,
	--- `title` is the question as it stands ("Remember for this project:
	--- ..."), rather than what to allow.
	whole: boolean?,
	--- The kind of tool call it's for: "edit", "execute", ...
	kind: string?,
	--- The files the call touches, as absolute paths, when it says.
	locations: { string }?,
	--- The command line it runs, for one that runs a command.
	command: string?,
	--- The address it fetches, for a fetch.
	url: string?,
	--- The whole of what the call will do, as Markdown, from the tool's
	--- `preview`: a message and where it goes, say.
	preview: string?,
	options: { { id: string, name: string, kind: string } },
	answer: greed.Signal,
	--- Only you answer it, never a policy: for writes that let a plugin do
	--- more.
	firm: boolean?,
	--- Why it needs no asking, unless a policy says otherwise: it "only
	--- looks", or "you allowed the ui block jj".
	fine: string?,
	--- What you wrote with a rejection: what to do instead.
	note: string?,
	--- Why a policy left it to you after all, like auto mode's decision
	--- model thinking it unsafe: shown with the question.
	flagged: string?,
}

--- A mode the agent works in, like "plan" or "accept edits".
export type Mode = { id: string, name: string, description: string? }

--- An image an agent sent, kept as a file of its own. It's `loading` until
--- it's there and its size is known, and `failed` when it couldn't be read.
export type Picture = {
	path: string,
	width: number,
	height: number,
	loading: boolean?,
	failed: boolean?,
}

--- What a transcript shows, in order. `kind` says which fields it has:
--- "user", "agent", "thought" and "note" have `text`, "tool" a `tool`,
--- "plan" its `items`, and "permission" a `permission` and, once
--- answered, what was `chosen`. A thought shows all of its text while
--- `open`, else only its first line. What was said started `since`, on
--- `greed.now()`'s clock.
export type Entry = {
	kind: string,
	text: string?,
	open: boolean?,
	since: number?,
	--- A turn's end ("turn"): how long it took, and the model that answered.
	took: number?,
	model: string?,
	tool: Tool?,
	items: { { text: string, status: string } }?,
	permission: Permission?,
	chosen: string?,
	--- Whether that let the call run.
	allowed: boolean?,
	--- Your message's images ("user").
	images: { Attachment }?,
	--- The images the agent's messages have, and yours in a conversation
	--- it says again.
	pictures: { Picture }?,
	--- A note saying what woke the agent from the background (`wake`), or
	--- what it told you to get your attention (`notify`).
	wake: boolean?,
	notify: boolean?,
}

--- Where an agent works when it has a workspace of its own.
export type Workspace = { kind: "jj" | "git", name: string, path: string, base: string? }

--- What a tool call waits on you for outside its agent's chat.
export type Waiting = { wait: agent.Wait, call: agent.Call }

export type Session = {
	id: number,
	name: string,
	--- What you named it (`/rename`), which its title is then.
	named: string?,
	--- The title a model wrote for it after a turn, which it has while
	--- you haven't named it.
	about: string?,
	--- The registered agent it runs.
	agent: string,
	--- The project it's for, and where it works: the project, or its
	--- workspace.
	root: string,
	cwd: string,
	workspace: Workspace?,
	status: Status,
	--- The tool call running now, if any.
	tool: string?,
	--- What it's doing while it works and no tool runs: waiting for its
	--- model ("waiting for mistral"), "thinking" or "writing".
	doing: string?,
	--- The file it works in now, and the line (from 1) when it says.
	where: { path: string, line: number? }?,
	entries: { Entry },
	tools: { [string]: Tool },
	conn: greed.RpcConnection?,
	session_id: string?,
	--- The modes the agent offers, and the one it's in.
	modes: { Mode },
	mode: string?,
	--- The mode it started in, which the box leaves out.
	first_mode: string?,
	--- The mode it was in when you switched its own auto mode on.
	mode_before: string?,
	--- Whether Greed answers its questions for you where it safely can
	--- (auto), or leaves them all to you; nil goes by `agent-auto`.
	--- `auto_blocks` counts the commands auto mode blocked in a row, until
	--- you answer a question, and `auto_blocked` all it blocked since it
	--- was switched on.
	auto: boolean?,
	--- It only looks, so auto mode judges its commands by that (auto.luau).
	looks: boolean?,
	--- And nobody is there to ask: it's told no instead.
	alone: boolean?,
	--- It runs with no tools of its own, only those Greed serves it, which
	--- ask you as they need: whatever else it asks for it's told no to.
	served: boolean?,
	--- How the row of a call of such a tool shows: title, kind and command.
	shows: ((name: string, input: { [string]: any }) -> (string, string, string?))?,
	--- The tools it has besides those that look, to have them again when it's
	--- taken up again.
	looks_with: { string }?,
	auto_blocks: number?,
	auto_blocked: number?,
	--- The models the agent offers, and the one it uses. `model_option` is
	--- the id of the config option that picks it, for agents that offer
	--- models that way rather than with `session/set_model`.
	models: { Mode },
	model: string?,
	model_option: string?,
	--- Answers a question without asking you, with an option's id and why,
	--- when it returns one.
	decide: ((permission: Permission) -> (string?, string?))?,
	--- While set, updates from the agent are left out.
	quiet: boolean?,
	--- Set until the agent has told all of an earlier session it takes up:
	--- the transcript shows the conversation once it's whole.
	loading: boolean?,
	--- Called whenever there's something new to show.
	changed: () -> (),
	--- What runs an agent that isn't a program speaking ACP, like Greed's
	--- own: prompts, stops and model changes go to it instead.
	driver: Driver?,
	--- The editor context the last prompt took, so the same isn't sent again.
	context_sent: string?,
	--- What the user has pinned (agent.context.pinned_text), set as a
	--- prompt is sent, and what the last prompt took: each part of the
	--- context goes only when it changed, so a pinned file doesn't go
	--- again with every move of the cursor.
	pinned: string?,
	pinned_sent: string?,
	--- What came of the commands you ran from its messages since the last
	--- prompt (agent.context.ran), to go with the next.
	ran: { string }?,
	--- When the turn going on now started, on `greed.now()`'s clock.
	since: number?,
	--- How many tokens of the model's context the conversation takes, and
	--- how many it has room for, when the agent says.
	tokens: number?,
	window: number?,
	--- The tokens Greed's own agent has read and written in this session,
	--- every request counted, for `agent-max-tokens`.
	spent: number?,
	--- What keeps it from working before it's asked anything, like its
	--- model's provider having no key: the transcript says it in place of
	--- "ready".
	problem: string?,
	--- Images and files for the next prompt, in order, and whether the agent
	--- takes images in a prompt, as it said when it started.
	attached: { Attachment }?,
	sees_images: boolean?,
	--- Why its last turn failed or it couldn't start, until a turn starts.
	failed: string?,
	--- Messages you sent while it worked, oldest first, waiting to go:
	--- Greed's own agent hears them at its next step, any agent as the
	--- next prompt once its turn ends. `queued_images` are the images you
	--- pasted for them, which go along.
	queued: { string }?,
	queued_images: { Attachment }?,
	--- Those of `queued` that are Greed's word to the agent, not yours.
	queued_by_greed: { [string]: boolean }?,
	--- Your messages in its turn not answered yet: more than one when an
	--- agent that takes them mid-turn got one while it worked.
	prompting: number?,
	--- The key the `greed mcp` the editor gave it says, so what its calls
	--- through it ask you is asked here.
	asks_key: string?,
	--- When the agent last sent something it sends only while working.
	heard: number?,
	--- What its tool calls wait on you for outside the chat, oldest first,
	--- and the status it goes back to once it waits for you no more.
	waits: { Waiting }?,
	resumes: Status?,
	--- Its turn was stopped, and by what ("by you"), until the next prompt;
	--- `unanswered` when it waited for you then.
	cancelled: string?,
	unanswered: boolean?,
	--- The helpers (subagent.luau) working on tasks it handed them now:
	--- its box counts them, and stopping its turn stops theirs.
	helpers: { Session }?,
	--- The slash commands the agent offers (ACP's
	--- `available_commands_update`), which the box completes.
	commands: { Command }?,
	--- How hard Greed's own agent's model thinks in this session, when
	--- not as its role says (`/effort`).
	effort: string?,
	--- What it left running in the background, oldest first, and the
	--- task of a turn it works on without a prompt now, if any.
	tasks: { Task }?,
	unprompted: Task?,
	--- What woke it from the background and it hasn't heard yet, oldest
	--- first: it hears them at its next step, or in a turn of their own.
	wakes: { Wake }?,
}

--- A slash command an agent offers: `/name`, what it does, and a hint for
--- what it takes, if anything.
export type Command = { name: string, description: string, hint: string? }

--- An image pasted for a prompt: where it's kept, its PNG bytes and its
--- size in pixels. Or, with `file`, a file of any other kind, which has no
--- pixels: what it's called, its size in bytes, and whether it's `yours`,
--- where you have it, rather than a copy Greed keeps.
export type Attachment = {
	path: string,
	png: string,
	width: number,
	height: number,
	file: { name: string, size: number, yours: boolean? }?,
}

--- An agent run in the editor rather than as an ACP program. `shown` is what
--- the transcript shows of a prompt, like its images' chips, when it isn't
--- what the agent is told. `images` are the prompt's, whether or not its
--- model sees them; its user entry keeps them, for others to show.
export type Driver = {
	prompt: (
		session: Session,
		text: string,
		context: string?,
		shown: string?,
		images: { Attachment }?
	) -> (boolean, string?),
	cancel: (session: Session) -> (),
	set_model: (session: Session, id: string) -> (boolean, string?),
	--- Whether its model sees images now, so a prompt's images go to it
	--- (`images`) rather than only their files' paths.
	sees_images: ((session: Session) -> boolean)?,
	--- What keeps it from working now, like a missing key, if anything.
	check: ((session: Session) -> string?)?,
	--- Its session is over: it's stopped or closed.
	stop: ((session: Session) -> ())?,
	--- Whether it keeps its sessions itself, as Greed's own agent does;
	--- otherwise they're kept with the ACP agents' (saved.luau).
	keeps: boolean?,
	--- Starts a turn for what woke it (`Session.wakes`), taking them all,
	--- and waits for the turn to end. Only Greed's own agent can be woken.
	wake: ((session: Session) -> (boolean, string?))?,
}

--- Something that woke an agent from the background (`wake`): what the
--- agent hears, and the note the transcript shows.
export type Wake = { word: string, note: string }

-- A terminal the agent asked for: a program and what it printed.
type Term = {
	child: greed.Child,
	output: string,
	limit: number?,
	truncated: boolean,
	code: number?,
	done: boolean,
	-- Whoever waits for it to finish.
	waiters: { greed.Signal },
}

--- Adds `text` to the last entry if it's of `kind` ("agent", "thought",
--- "user"), or to a new one.
function M.append(session: Session, kind: string, text: string)
	local entry = session.entries[#session.entries]
	if entry and entry.kind == kind then
		entry.text = (entry.text or "") .. text
	else
		table.insert(session.entries, { kind = kind, text = text, since = greed.now() })
	end
end

local function text_of(content: any): string
	if type(content) ~= "table" then
		return ""
	elseif content.type == "text" then
		return content.text or ""
	elseif content.type == "resource_link" then
		return content.uri or ""
	end
	return `[{content.type}]`
end

--- How long the images agents send are kept in the cache folder, in
--- seconds: a conversation taken up again brings its own along.
M.PICTURES_FOR = 30 * 24 * 60 * 60

local tidied = false

-- Removes the files in `folder` older than `M.PICTURES_FOR`, the first time
-- it's called.
local function tidy(folder: string)
	if tidied then
		return
	end
	tidied = true
	local files: { greed.DirEntry } = greed.fs.list(folder) or {}
	for _, file in files do
		local path = `{folder}/{file.name}`
		local info = greed.fs.stat(path)
		if info and info.modified and os.time() - info.modified > M.PICTURES_FOR then
			greed.fs.remove(path)
		end
	end
end

-- The image in `content` as a picture, read in the background, or nil when
-- it holds none. The same image has the same file each time it's sent.
local function picture_of(session: Session, content: any): Picture?
	if
		type(content) ~= "table"
		or content.type ~= "image"
		or type(content.data) ~= "string"
		or content.data == ""
	then
		return nil
	end
	local dirs = greed.fs.dirs()
	local folder = `{dirs.cache or dirs.data or "."}/agent-pictures`
	tidy(folder)
	local picture: Picture = {
		path = `{folder}/{greed.hash.sha256(content.data)}.png`,
		width = 0,
		height = 0,
		loading = true,
	}
	greed.spawn(function()
		local bytes = greed.base64.decode(content.data)
		local image = if bytes then greed.image.fit(bytes, M.IMAGE_SIDE) else nil
		if image and greed.fs.write(picture.path, image.png) then
			picture.width, picture.height = image.width, image.height
		else
			picture.failed = true
		end
		picture.loading = nil
		session.changed()
	end)
	return picture
end

-- The images in a tool call's `content`; nil when it has none.
local function pictures_in(session: Session, content: any): { Picture }?
	local pictures: { Picture } = {}
	for _, item in (if type(content) == "table" then content else {}) :: { any } do
		local picture = if type(item) == "table" and item.type == "content"
			then picture_of(session, item.content)
			else nil
		if picture then
			table.insert(pictures, picture)
		end
	end
	return if #pictures > 0 then pictures else nil
end

--- Adds a closed row to `session` saying its conversation was compacted,
--- with the summary that took its place as the row's output.
function M.compacted(session: Session, title: string, summary: string)
	local tool: Tool = {
		id = `compact-{greed.now()}-{#session.entries}`,
		title = title,
		kind = "other",
		status = "completed",
		detail = {},
		output = string.split(summary, "\n"),
		open = false,
	}
	session.tools[tool.id] = tool
	table.insert(session.entries, { kind = "tool", tool = tool })
end

-- How Claude Code starts the summary it carries on from after compacting a
-- conversation, which it sends as a message of yours.
local CONTINUED = "This session is being continued from a previous conversation"

-- Adds a piece of a message to the transcript, as `M.append` does, with the
-- image in `content` if it's one.
local function append_content(session: Session, kind: string, text: string, content: any)
	M.append(session, kind, text)
	local picture = picture_of(session, content)
	if picture then
		local entry = session.entries[#session.entries]
		local pictures: { Picture } = entry.pictures or {}
		table.insert(pictures, picture)
		entry.pictures = pictures
	end
end

-- The most of a tool's output kept to show when it's unfolded.
local OUTPUT_KEPT = 200

-- `path` from `cwd` when it's a full path inside it; anything else (a
-- name, a URI) as it is.
local function relative(path: string, cwd: string): string
	return if string.sub(path, 1, 1) == "/" then core.project.relative(path, cwd) else path
end

-- How many lines a diff from `old` to `new` adds and removes.
local function diff_size(old: string, new: string): (number, number)
	local added, removed = 0, 0
	for _, hunk in greed.diff(old, new) do
		local _, gone = string.gsub(string.sub(old, hunk.from + 1, hunk.to), "\n", "")
		local _, came = string.gsub(hunk.text, "\n", "")
		added += came
		removed += gone
	end
	return added, removed
end

-- The most of a line a tool's summary shows, in characters.
local SUMMARY_WIDTH = 60

local clip = core.text.clip

--- A tool call's title as an agent sends it, readable: an MCP tool's
--- `mcp__server__tool` is Greed's own `tool`, or `server: tool`.
function M.tool_title(title: string?): string?
	if title == nil then
		return nil
	end
	local server, rest = string.match(title, "^mcp__([^_]+)__(.+)$")
	if server == nil or rest == nil then
		return title
	end
	return if server == "greed" then rest else `{server}: {rest}`
end

-- What the agent calls the tool of the call in `u`, an update: Claude's
-- adapter says it beside a title that may be worded otherwise.
local function named_in(u: any): string?
	local meta = type(u._meta) == "table" and u._meta.claudeCode
	local name = type(meta) == "table" and meta.toolName
	return if type(name) == "string" then name else u.title
end

-- The tool of Greed's the MCP tool `title` is, if it's one.
local function greeds(title: string?): string?
	return if title then string.match(title, "^mcp__greed__(.+)$") else nil
end

-- The title of the call in `u`, if it says: a tool of Greed's by its name.
local function tool_called(u: any): string?
	return if u.title then greeds(named_in(u)) or M.tool_title(u.title) else nil
end

-- What the call of the MCP tool `title` names, with `input`, leaves for you
-- to read, if it's one of Greed's that does.
local function opens_of(title: string?, input: any): agent.Opens?
	local name = greeds(title)
	return if name then agent.opens(name, input) else nil
end

-- Shows `tool`, a call of `session`'s with `input` if it came now, as Greed's
-- own agent's calls are, when it's of a tool Greed serves it.
local function show_call(session: Session, tool: Tool, input: any)
	local name = greeds(tool.named)
	if session.shows == nil or name == nil then
		return
	elseif type(input) == "table" and next(input) ~= nil then
		tool.input = input
	end
	if tool.input then
		tool.title, tool.kind, tool.command = session.shows(name, tool.input)
	end
end

--- What `tool` left for you to read, now that it's there.
function M.left(tool: Tool): agent.Opens?
	return if tool.status == "completed" then tool.opens else nil
end

--- The first line of `text`, like a command a tool runs, with "…" when
--- there's more, for places with room for one line.
function M.first_line(text: string): string
	local first = string.match(text, "^([^\n]*)\n")
	return if first then first .. " …" else text
end

--- A tool's output (`lines`, without trailing empty ones) in a few words
--- for its row in the transcript: a short line as it is, JSON as what it
--- holds, and anything longer as how many lines it has. Paths are shown
--- from `cwd`. Nil for no output.
function M.summary(lines: { string }, cwd: string?): string?
	if #lines == 0 then
		return nil
	end
	local text = table.concat(lines, "\n")
	local opening = string.match(text, "^%s*([%[{])")
	if opening then
		local ok, value = pcall(greed.json.decode, text)
		if ok and type(value) == "table" then
			if opening == "[" then
				local count = #value
				return if count == 0
					then "nothing"
					else `{count} {if count == 1 then "item" else "items"}`
			end
			local parts = {}
			local place = value.path or value.file or value.uri or value.name or value.title
			if type(place) == "string" then
				table.insert(parts, if cwd then relative(place, cwd) else place)
			end
			if type(value.text) == "string" then
				local _, breaks = string.gsub(value.text, "\n", "")
				table.insert(parts, `{breaks + 1} lines`)
			end
			if #parts == 0 then
				local count = 0
				for _ in value do
					count += 1
				end
				table.insert(parts, `{count} fields`)
			end
			return clip(table.concat(parts, ", "), SUMMARY_WIDTH)
		end
	end
	if #lines == 1 then
		return clip(lines[1], SUMMARY_WIDTH)
	end
	return `{#lines} lines`
end

-- A tool call's content as a short summary, and as all its lines to show
-- when it's unfolded. Code fences around output are left out.
local function detail_of(content: any, cwd: string): ({ string }, { string })
	local summary, output = {}, {}
	local items = if type(content) == "table" then content else {}
	for _, item in items do
		if item.type == "diff" then
			local added, removed = diff_size(item.oldText or "", item.newText or "")
			-- The tool's title names the file when it changes only one.
			local size = `+{added} -{removed}`
			table.insert(
				summary,
				if #items == 1 then size else `{relative(item.path or "", cwd)} {size}`
			)
		elseif item.type == "content" then
			local lines = {}
			for _, line in string.split(text_of(item.content), "\n") do
				if not string.match(line, "^```") then
					table.insert(lines, line)
				end
			end
			while lines[#lines] == "" do
				table.remove(lines)
			end
			local said = M.summary(lines, cwd)
			if said then
				table.insert(summary, said)
			end
			for i = 1, math.min(#lines, OUTPUT_KEPT) do
				table.insert(output, lines[i])
			end
		elseif item.type == "terminal" then
			table.insert(summary, "(in a terminal)")
		end
	end
	return summary, output
end

-- Takes in the models `from` offers: a session's start or an update. Agents
-- say them as `models` (with `session/set_model` to pick one), or as a
-- config option in the "model" category (`session/set_config_option`).
local function take_models(session: Session, from: any)
	local models = type(from.models) == "table" and from.models
	if models then
		session.models = {}
		for _, model in models.availableModels or {} do
			table.insert(session.models, {
				id = model.modelId,
				name = model.name or model.modelId,
				description = model.description,
			})
		end
		session.model = models.currentModelId
		session.model_option = nil
	end
	for _, option in (type(from.configOptions) == "table" and from.configOptions) or {} do
		if option.category == "model" and type(option.options) == "table" then
			session.models = {}
			for _, choice in option.options do
				table.insert(session.models, {
					id = choice.value,
					name = choice.name or choice.value,
					description = choice.description,
				})
			end
			session.model = option.currentValue
			session.model_option = option.id
		end
	end
end

-- The command line a tool call runs, from its input: `command` as a line,
-- or as words (`["bash", "-lc", "line"]` giving the line), when it says.
local function command_of(input: any): string?
	local command = if type(input) == "table" then input.command or input.cmd else nil
	if type(command) == "string" then
		return command
	elseif type(command) ~= "table" or #command == 0 then
		return nil
	end
	local shell = string.match(tostring(command[1]), "([^/]+)$")
	local flag = tostring(command[2] or "")
	if
		(shell == "bash" or shell == "sh" or shell == "zsh")
		and string.match(flag, "^%-%a*c$")
		and #command == 3
	then
		return tostring(command[3])
	end
	local words: { string } = {}
	for _, word in command do
		table.insert(words, tostring(word))
	end
	return table.concat(words, " ")
end

-- The files a tool call (or an update of one) says it touches: its
-- locations and the files its diffs change, made absolute from `cwd`. Nil
-- when it names none.
local function paths_of(call: any, cwd: string): { string }?
	local found: { string } = {}
	local function add(path: any)
		if type(path) == "string" and path ~= "" then
			table.insert(found, core.project.resolve(path, cwd))
		end
	end
	for _, place in (if type(call.locations) == "table" then call.locations else {}) :: { any } do
		add(type(place) == "table" and place.path)
	end
	for _, item in (if type(call.content) == "table" then call.content else {}) :: { any } do
		if type(item) == "table" and item.type == "diff" then
			add(item.path)
		end
	end
	return if #found > 0 then found else nil
end

-- Whether `path` is one of a repository's own files in `folder`, both clean.
-- Its config names programs git and jj run.
local function in_repository(path: string, folder: string): boolean
	if not core.project.inside(path, folder) then
		return false
	end
	for part in string.gmatch(string.lower(string.sub(path, #folder + 1)), "[^/]+") do
		if part == ".git" or part == ".jj" then
			return true
		end
	end
	return false
end

-- The folders you added to the project that `session` works in too: none for
-- one in a workspace of its own, which changes only that.
local function added_folders(session: Session): { string }
	return if session.workspace then {} else core.project.folders(session.root)
end

-- The folder `session` works in that `path` is in, links followed: its own
-- or an added one, if any.
local function folder_holding(session: Session, path: string): string?
	if core.project.really_inside(path, session.cwd) then
		return core.project.clean(session.cwd)
	end
	for _, added in added_folders(session) do
		if core.project.really_inside(path, added) then
			return added
		end
	end
	return nil
end

--- Whether `path` is in a folder `session` works in, links followed, and
--- not one of a repository's own files (`.git`, `.jj`), which aren't the
--- agent's to use.
function M.within(session: Session, path: string): boolean
	local full = core.project.resolve(path, session.cwd)
	local folder = folder_holding(session, full)
	-- By its name too: `.git` can be a link itself.
	return folder ~= nil
		and not in_repository(full, folder)
		and not in_repository(greed.fs.real(full), greed.fs.real(folder))
end

--- The first of `paths` outside the folders `session` works in, if any.
function M.outside(session: Session, paths: { string }): string?
	for _, path in paths do
		if not M.within(session, path) then
			return path
		end
	end
	return nil
end

local ENDED = { completed = true, failed = true, stopped = true }

--- The tasks `session` left running in the background now, oldest
--- first; a turn without a prompt isn't one, it's the agent working.
function M.running_tasks(session: Session): { Task }
	local out = {}
	local tasks: { Task } = session.tasks or {}
	for _, task in tasks do
		if task.ended == nil and task.kind ~= "turn" then
			table.insert(out, task)
		end
	end
	return out
end

-- The text of `value` when it's some, else nil.
local function some(value: any): string?
	return if type(value) == "string" and value ~= "" then value else nil
end

-- What the agent says a tool call is for, from its input, when it does.
local function description_of(input: any): string?
	return if type(input) == "table" then some(input.description) else nil
end

-- Takes in a tool call's `content`: its summary and its lines. Claude's
-- adapter says a command's description as its output until there's some,
-- which isn't output.
local function take_content(session: Session, tool: Tool, content: any)
	tool.detail, tool.output = detail_of(content, session.cwd)
	if tool.description and table.concat(tool.output, "\n") == tool.description then
		tool.detail, tool.output = {}, {}
	end
end

-- A row for `task` in the transcript, or the one it has brought up to date.
local function task_row(task: Task, row: Tool?): Tool
	local tool: Tool = row
		or { id = `task:{task.id}`, title = "", detail = {}, output = {}, open = false }
	tool.background = true
	tool.title = task.description
	tool.status = if task.ended == nil
		then "in_progress"
		elseif task.state == "completed" then "completed"
		else "failed"
	local detail = { if task.ended then task.state else "in background" }
	if task.ended then
		table.insert(detail, `after {core.time.duration(task.ended - task.started, true)}`)
	end
	if task.summary then
		table.insert(detail, task.summary)
	end
	tool.detail = detail
	return tool
end

-- Whether `session` is in a turn, waiting for you in it or not.
local function busy(session: Session): boolean
	return session.status == "working" or session.status == "waiting"
end

-- A turn the agent started on its own ended: it's ready again, unless a
-- prompt of yours keeps it going.
local function unprompted_ended(session: Session)
	session.unprompted = nil
	if busy(session) and (session.prompting or 0) == 0 then
		session.status = "idle"
		session.tool = nil
		M.end_turn(session)
		M.send_queued(session)
	end
end

--- What starting a task in the background takes (`start_task`): all but
--- `description` optional.
export type NewTask = {
	id: string?,
	name: string?,
	kind: string?,
	description: string,
	output_file: string?,
	--- Whether its row shows in the transcript; true unless false.
	shown: boolean?,
	--- How to stop it, for work Greed runs itself; without it, stopping
	--- asks the agent.
	stop: ((by: string?) -> ())?,
	can_stop: boolean?,
}

local next_task = 0

-- Ends a turn the agent started on its own if it falls quiet without
-- saying it ended (below).
local watch_turn: (session: Session, task: Task) -> ()

--- Starts a task `session` keeps running in the background, as its agent
--- says: a row in the transcript where it starts (unless `shown` is false)
--- and the box counting it until it ends (`end_task`). A "turn" task is
--- the agent working without a prompt.
function M.start_task(session: Session, new: NewTask): Task
	local tasks: { Task } = session.tasks or {}
	session.tasks = tasks
	-- Not one a session taken up again already has.
	local function fresh(): string
		local id
		repeat
			next_task += 1
			id = `greed-{next_task}`
		until session.tools[`task:{id}`] == nil
		return id
	end
	local task: Task = {
		id = new.id or fresh(),
		name = new.name or new.description,
		kind = new.kind or "task",
		description = new.description,
		state = "running",
		output_file = new.output_file,
		can_stop = new.can_stop ~= false,
		started = greed.now(),
		stop = new.stop,
	}
	table.insert(tasks, task)
	if task.kind == "turn" then
		-- The agent works without a prompt: a command it left running
		-- ended, or a wakeup it set fired.
		session.unprompted = task
		if session.status == "idle" then
			session.status = "working"
			session.since = task.started
		elseif session.status == "waiting" then
			session.resumes = "working"
		end
		session.doing = task.description
		watch_turn(session, task)
	elseif new.shown ~= false then
		local row = task_row(task)
		task.row = row
		session.tools[row.id] = row
		table.insert(session.entries, { kind = "tool", tool = row })
	end
	session.changed()
	return task
end

--- Ends `task` of `session` in `state` ("completed", "failed" or
--- "stopped"), with what it came to when there's a `summary`: its row
--- shows how it went and another says so at the bottom.
function M.end_task(session: Session, task: Task, state: string, summary: string?)
	if task.ended then
		return
	end
	task.state = state
	task.summary = summary or task.summary
	task.ended = greed.now()
	local row = task.row
	if row then
		task_row(task, row)
		-- Said again at the bottom, where you're looking.
		local again = task_row(task)
		again.id ..= ":ended"
		again.ended_row = true
		session.tools[again.id] = again
		table.insert(session.entries, { kind = "tool", tool = again })
	end
	if task.kind == "turn" then
		unprompted_ended(session)
	end
	session.changed()
end

-- Applies an `async_task_*` update: what the agent left running in the
-- background started, moved on or ended.
local function task_update(session: Session, kind: string, u: any)
	local id = some(u.asyncTaskId)
	if id == nil then
		return
	end
	local task: Task? = nil
	local tasks: { Task } = session.tasks or {}
	for _, one in tasks do
		if one.id == id then
			task = one
			break
		end
	end
	if kind == "async_task_spawned" then
		if task == nil then
			M.start_task(session, {
				id = id,
				name = some(u.name),
				kind = some(u.taskType),
				description = some(u.description) or some(u.name) or "background task",
				output_file = some(u.outputFilePath),
				shown = u.showInTranscript ~= false,
				can_stop = u.canStop ~= false,
			})
		end
		return
	end
	if task == nil then
		return
	end
	task.description = some(u.description) or task.description
	task.summary = some(u.summary) or task.summary
	task.output_file = some(u.outputFilePath) or task.output_file
	local state = if kind == "async_task_state_update" then some(u.state) else nil
	if state and ENDED[state] then
		M.end_task(session, task, state)
		return
	elseif state then
		task.state = state
	end
	if task.row then
		task_row(task, task.row)
	end
	if task.kind == "turn" and session.unprompted == task then
		session.doing = task.description
	end
end

--- Stops `task`, which `session` left running in the background. False
--- and why when it can't be. It may wait for the agent. `by` says what
--- stopped it, as in `cancel`.
function M.stop_task(session: Session, task: Task, by: string?): (boolean, string?)
	if not task.can_stop or task.ended then
		return false, "it can't be stopped"
	end
	local stop = task.stop
	if stop then
		stop(by)
		M.end_task(session, task, "stopped")
		return true, nil
	end
	local conn = session.conn
	if conn == nil or session.session_id == nil then
		return false, "the agent isn't running"
	end
	local _, err = conn:request(
		"_session/async_task/stop",
		{ sessionId = session.session_id, asyncTaskId = task.id }
	)
	return err == nil, err
end

-- Applies one session/update notification.
local function update(session: Session, u: any)
	local kind = u.sessionUpdate
	-- Tool calls say which files they touch.
	local place = type(u.locations) == "table" and u.locations[1]
	if place and type(place.path) == "string" then
		session.where = { path = place.path, line = place.line }
	end
	if kind == "agent_message_chunk" then
		append_content(session, "agent", text_of(u.content), u.content)
		session.doing = "writing"
	elseif kind == "agent_thought_chunk" then
		M.append(session, "thought", text_of(u.content))
		session.doing = "thinking"
	elseif kind == "user_message_chunk" then
		-- A message of yours it replays comes with the blocks Greed sent too.
		-- Claude Code keeps where you stopped it as a message of yours.
		local said: string = agent.context.without_blocks(M.without_notes(text_of(u.content)))
		local stopped, rest = string.match(said, "^(%[Request interrupted by user[^%]]*%])%s*(.*)$")
		if stopped then
			table.insert(session.entries, { kind = "note", text = "stopped" })
			said = rest or ""
		end
		if string.sub(said, 1, #CONTINUED) == CONTINUED then
			M.compacted(session, "conversation compacted", said)
		elseif said ~= "" then
			append_content(session, "user", said, u.content)
		end
	elseif kind == "available_commands_update" then
		local commands: { Command } = {}
		for _, c in
			(if type(u.availableCommands) == "table" then u.availableCommands else {}) :: { any }
		do
			if type(c) == "table" and type(c.name) == "string" then
				local input = type(c.input) == "table" and c.input
				table.insert(commands, {
					name = (string.gsub(c.name, "^/", "")),
					description = if type(c.description) == "string" then c.description else "",
					hint = if input and type(input.hint) == "string" then input.hint else nil,
				})
			end
		end
		session.commands = commands
	elseif kind == "tool_call" then
		local tool: Tool = {
			id = u.toolCallId,
			title = tool_called(u) or "a tool",
			kind = u.kind,
			command = if u.kind == "execute" then command_of(u.rawInput) else nil,
			description = if u.kind == "execute" then description_of(u.rawInput) else nil,
			status = u.status or "pending",
			locations = paths_of(u, session.cwd),
			detail = {},
			output = {},
			pictures = pictures_in(session, u.content),
			opens = opens_of(named_in(u), u.rawInput),
			named = named_in(u),
			open = false,
		}
		show_call(session, tool, u.rawInput)
		take_content(session, tool, u.content)
		session.tools[tool.id] = tool
		table.insert(session.entries, { kind = "tool", tool = tool })
		session.tool = tool.title
	elseif kind == "tool_call_update" then
		local tool = session.tools[u.toolCallId]
		if tool == nil then
			return
		end
		tool.title = tool_called(u) or tool.title
		tool.named = named_in(u) or tool.named
		tool.opens = opens_of(tool.named, u.rawInput) or tool.opens
		tool.kind = u.kind or tool.kind
		if tool.kind == "execute" then
			tool.command = command_of(u.rawInput) or tool.command
			tool.description = description_of(u.rawInput) or tool.description
		end
		show_call(session, tool, u.rawInput)
		tool.status = u.status or tool.status
		tool.locations = paths_of(u, session.cwd) or tool.locations
		if u.content then
			take_content(session, tool, u.content)
			tool.pictures = pictures_in(session, u.content)
		end
		if tool.status == "completed" or tool.status == "failed" then
			if session.tool == tool.title then
				session.tool = nil
			end
			session.doing = "thinking"
		else
			session.tool = tool.title
		end
	elseif kind == "usage_update" then
		session.tokens = tonumber(u.used) or session.tokens
		session.window = tonumber(u.size) or session.window
	elseif kind == "config_option_update" or kind == "config_options_update" then
		take_models(session, u)
	elseif kind == "current_mode_update" and not session.served then
		session.mode = u.currentModeId
	elseif string.sub(kind or "", 1, 11) == "async_task_" then
		task_update(session, kind, u)
	elseif kind == "plan" then
		local items = {}
		for _, entry in u.entries or {} do
			table.insert(items, { text = entry.content or "", status = entry.status or "pending" })
		end
		-- One plan a turn, updated in place.
		for i = #session.entries, 1, -1 do
			local entry = session.entries[i] :: any
			if entry.kind == "user" then
				break
			elseif entry.kind == "plan" then
				entry.items = items
				return
			end
		end
		table.insert(session.entries, { kind = "plan", items = items })
	end
end

-- What an agent sends only while it works.
local WORKING_UPDATES = {
	agent_message_chunk = true,
	agent_thought_chunk = true,
	tool_call = true,
}

--- How long an agent that went on working after its prompt was answered
--- may be quiet, no tool call open, before it counts as done.
M.QUIET_DONE = 5000

-- Whether a tool call since the last turn ended hasn't finished.
local function tool_open(session: Session): boolean
	for i = #session.entries, 1, -1 do
		local entry = session.entries[i]
		if entry.kind == "turn" then
			return false
		end
		local tool = entry.tool
		if
			tool
			and not tool.background
			and tool.status ~= "completed"
			and tool.status ~= "failed"
		then
			return true
		end
	end
	return false
end

--- How long a turn the agent started on its own may be quiet, no tool
--- call open, before it counts as ended though the agent never said so.
M.QUIET_TURN = 120000

watch_turn = function(session: Session, task: Task)
	greed.spawn(function()
		while task.ended == nil and session.status ~= "exited" do
			greed.sleep(math.min(1000, M.QUIET_TURN))
			local since = math.max(session.heard or 0, task.started)
			if
				task.ended == nil
				and greed.now() - since >= M.QUIET_TURN
				and not tool_open(session)
			then
				M.end_task(session, task, "completed", "fell quiet")
			end
		end
	end)
end

-- Output from an agent no prompt waits on, as when a message joined its
-- turn and the turn's answer came before its work was done: it's working
-- until it falls quiet with no tool call open.
local function went_on(session: Session, u: any)
	if not WORKING_UPDATES[u.sessionUpdate] then
		return
	end
	session.heard = greed.now()
	-- A turn the agent says it started on its own ends when it says.
	if
		session.status ~= "idle"
		or (session.prompting or 0) > 0
		or session.cancelled ~= nil
		or session.unprompted
	then
		return
	end
	session.status = "working"
	session.since = session.heard
	session.doing = session.doing or "working"
	greed.spawn(function()
		while busy(session) and (session.prompting or 0) == 0 do
			greed.sleep(math.min(1000, M.QUIET_DONE))
			local quiet = greed.now() - (session.heard or 0) >= M.QUIET_DONE
			-- One waiting for you goes on once you've answered.
			if
				quiet
				and (session.status :: Status) == "working"
				and not tool_open(session)
				and (session.prompting or 0) == 0
				and not session.unprompted
			then
				session.status = "idle"
				session.tool = nil
				M.end_turn(session)
				session.changed()
				M.send_queued(session)
				return
			end
		end
	end)
end

-- What answers the agent's requests and notifications, by method. A
-- request's handler returns the result, or nil and an error message.
type Handlers = { [string]: (params: any) -> (any, string?) }

-- What the agent asks of the editor, by method.
local function handlers(session: Session): Handlers
	local terms: { [string]: Term } = {}
	local next_term = 0
	local h: Handlers = {}

	h["session/update"] = function(params: any): (any, string?)
		if session.quiet then
			return nil
		end
		update(session, params.update)
		went_on(session, params.update)
		if not session.loading then
			session.changed()
		end
		return nil
	end

	h["session/request_permission"] = function(params: any): (any, string?)
		local options = {}
		for _, option in params.options or {} do
			table.insert(options, { id = option.optionId, name = option.name, kind = option.kind })
		end
		if session.served then
			for _, option in options do
				if option.kind == "reject_once" then
					return { outcome = { outcome = "selected", optionId = option.id } }
				end
			end
			return { outcome = { outcome = "cancelled" } }
		end
		local call: any = params.toolCall or {}
		local tool = session.tools[call.toolCallId or ""]
		local kind = call.kind or (tool and tool.kind)
		local input: any = if type(call.rawInput) == "table" then call.rawInput else {}
		local command = command_of(input)
		local url = if type(input.url) == "string" then input.url else nil
		-- What it's given, but for those whose row shows it: an edit's diff,
		-- the file it reads, a plan.
		local preview = if kind == nil
				or kind == "other"
				or kind == "execute"
				or kind == "fetch"
			then agent.rest(input, kind, command ~= nil)
			else nil
		local chosen = M.ask(
			session,
			M.tool_title(call.title) or (tool and tool.title) or "a tool call",
			kind,
			options,
			paths_of(call, session.cwd) or (tool and tool.locations),
			nil,
			command,
			url,
			preview
		)
		if chosen == nil then
			return { outcome = { outcome = "cancelled" } }
		end
		return { outcome = { outcome = "selected", optionId = chosen } }
	end

	h["fs/read_text_file"] = function(params: any): (any, string?)
		if agent.is_private(core.project.resolve(params.path, session.cwd)) then
			return nil, `{params.path} holds keys of Greed's own: agents don't read it`
		end
		session.where = { path = params.path, line = params.line }
		local text = core.file.text(params.path, session.cwd)
		if text == nil then
			return nil, `can't read {params.path}`
		end
		if params.line or params.limit then
			local lines = string.split(text, "\n")
			local first = params.line or 1
			local last = if params.limit then first + params.limit - 1 else #lines
			text = table.concat(lines, "\n", first, math.min(last, #lines))
		end
		return { content = text }
	end

	h["fs/write_text_file"] = function(params: any): (any, string?)
		if type(params.path) ~= "string" or string.sub(params.path, 1, 1) ~= "/" then
			return nil, "the path must be absolute"
		end
		local refused = M.may_write(session, `Write {params.path}`, "edit", { params.path })
		if refused then
			return nil, refused
		end
		-- Whatever the agent was allowed before, a write letting a plugin do
		-- more asks you, and only you.
		local widens = agent.widens(params.path, core.file.text(params.path), params.content)
		if widens then
			local chosen = M.ask(
				session,
				`Write {params.path}, which {widens}`,
				"edit",
				M.ONCE,
				{ params.path },
				true
			)
			if chosen ~= "once" then
				return nil, M.refused(M.NOT_WIDENED)
			end
		end
		local guarded: boolean, why: unknown = pcall(agent.memory.guard, params.path, session.root)
		if not guarded then
			return nil, tostring(why)
		end
		session.where = { path = params.path }
		-- An open file is edited as you would, so undo takes it back.
		local ok, err = pcall(core.file.write, params.path, params.content)
		if not ok then
			return nil, tostring(err)
		end
		return nil
	end

	h["terminal/create"] = function(params: any): (any, string?)
		local command: { string } = { params.command }
		for _, arg in params.args or {} do
			table.insert(command, tostring(arg))
		end
		local env: { [string]: string | false } = { GREED_AGENT = "1" }
		for _, var in params.env or {} do
			env[tostring(var.name)] = tostring(var.value)
		end
		local child, err =
			greed.process.spawn(command, { cwd = params.cwd or session.cwd, env = env })
		if child == nil then
			return nil, err
		end
		next_term += 1
		local id = `term-{next_term}`
		local term: Term = {
			child = child,
			output = "",
			limit = params.outputByteLimit,
			truncated = false,
			done = false,
			waiters = {},
		}
		terms[id] = term
		greed.spawn(function()
			while true do
				local piece = child:read()
				if piece == nil then
					break
				end
				term.output ..= piece
				local limit = term.limit
				if limit and #term.output > limit then
					term.output = string.sub(term.output, -limit)
					term.truncated = true
				end
			end
			term.code = child:wait()
			term.done = true
			for _, waiter in term.waiters do
				waiter:send(true)
			end
		end)
		return { terminalId = id }
	end

	local function term_of(params: any): Term
		local term = terms[params.terminalId]
		if term == nil then
			error(`no terminal {params.terminalId}`, 0)
		end
		return term
	end

	local function exit_status(term: Term): any
		return { exitCode = term.code, signal = if term.code == nil then "killed" else nil }
	end

	h["terminal/output"] = function(params: any): (any, string?)
		local term = term_of(params)
		local result: any = { output = term.output, truncated = term.truncated }
		if term.done then
			result.exitStatus = exit_status(term)
		end
		return result
	end

	h["terminal/wait_for_exit"] = function(params: any): (any, string?)
		local term = term_of(params)
		-- Done once everything it printed is in, which comes after its exit.
		if not term.done then
			local finished = greed.signal()
			table.insert(term.waiters, finished)
			finished:wait()
		end
		return exit_status(term)
	end

	h["terminal/kill"] = function(params: any): (any, string?)
		term_of(params).child:kill()
		return nil
	end

	h["terminal/release"] = function(params: any): (any, string?)
		local term = term_of(params)
		term.child:kill()
		terms[params.terminalId] = nil
		return nil
	end

	return h
end

--- Answers for a question that can't be allowed for good.
M.ONCE = {
	{ id = "once", name = "Allow once", kind = "allow_once" },
	{ id = "no", name = "Reject", kind = "reject_once" },
}

--- The choice that lets what an agent's tool asks about for the rest of
--- the agent's session.
M.FOR_THE_SESSION = { id = "always", name = "Allow for this session", kind = "allow_always" }

--- What an agent hears when you don't let it widen what a plugin may do.
M.NOT_WIDENED = "the user didn't allow letting a plugin do more; tell them what you needed it for"

--- The question `permission` asks, on one line, at most `cells` wide when
--- given.
function M.wording(permission: Permission, cells: number?): string
	local title = M.first_line(permission.title)
	local before, after = "Allow ", "?"
	if permission.whole then
		before, after = "", ""
	end
	if cells then
		title = core.text.clip(title, cells - #before - #after)
	end
	return before .. title .. after
end

-- Shows `session` as waiting for you.
local function waits_for_you(session: Session)
	if session.status ~= "waiting" then
		session.resumes = session.status
		session.status = "waiting"
	end
end

-- Shows `session` as it was before it waited for you, unless it still waits
-- on something else, or its turn ended meanwhile.
local function answered(session: Session)
	local waits: { Waiting } = session.waits or {}
	if session.status == "waiting" and #waits == 0 and #M.pending(session) == 0 then
		session.status = session.resumes or "working"
		M.send_queued(session)
	end
end

--- Has `session` wait on you for `wait`, which its tool call `call` put
--- outside the chat, until `waited`. A call of a turn you stopped is taken
--- back instead: an agent may ask after that.
function M.wait(session: Session, wait: agent.Wait, call: agent.Call)
	if session.cancelled and session.unprompted == nil then
		agent.cancel_call(call)
		return
	end
	local waits = session.waits or {}
	session.waits = waits
	table.insert(waits, { wait = wait, call = call })
	waits_for_you(session)
	session.changed()
end

--- What `session` waits on you for outside the chat; nil when it asks in
--- the chat, or nothing.
function M.waits_on(session: Session): agent.Wait?
	local first = session.waits and session.waits[1]
	return if first and #M.pending(session) == 0 then first.wait else nil
end

--- Says `session` waits on you for `wait` no more.
function M.waited(session: Session, wait: agent.Wait)
	local waits: { Waiting } = session.waits or {}
	for i, one in waits do
		if one.wait == wait then
			table.remove(waits, i)
			answered(session)
			session.changed()
			return
		end
	end
end

-- Takes back the tool calls that wait on you outside the chat, which closes
-- what they put there. An agent may not say it gave up on them, and a yes to
-- one would run it.
local function take_back(session: Session)
	local waits: { Waiting } = session.waits or {}
	for _, one in table.clone(waits) do
		agent.cancel_call(one.call)
	end
end

--- Asks you whether the agent may do `title` (a tool call of `kind`,
--- touching the files at `locations` when it says, running `command` for
--- one that runs a command, fetching `url` for a fetch, doing what
--- `preview` shows in full), with `options` to answer by, unless a policy
--- answers first; a `firm` question only you answer, and for a `whole` one
--- `title` is the question itself. With `fine`, why it needs no asking,
--- it's allowed when no policy says otherwise. Returns the option chosen,
--- or nil if the question was cancelled, and what you wrote with a
--- rejection. That shows as your message: an agent in the editor tells its
--- model with the rejection, and an ACP agent gets it as the next prompt.
--- When a policy answered, the third value says why.
function M.ask(
	session: Session,
	title: string,
	kind: string?,
	options: { { id: string, name: string, kind: string } },
	locations: { string }?,
	firm: boolean?,
	command: string?,
	url: string?,
	preview: string?,
	whole: boolean?,
	fine: string?
): (string?, string?, string?)
	local permission: Permission = {
		id = greed.hash.random(8),
		title = title,
		whole = whole,
		kind = kind,
		locations = locations,
		command = command,
		url = url,
		preview = preview,
		options = options,
		answer = greed.signal(),
		firm = firm,
		fine = fine,
	}
	local entry: Entry = { kind = "permission", permission = permission }
	table.insert(session.entries, entry)
	local function chose(id: string, how: string)
		for _, option in options do
			if option.id == id then
				entry.chosen = option.name .. how
				entry.allowed = string.sub(option.kind, 1, 5) == "allow"
			end
		end
	end
	local decided, why = nil, nil
	if not firm and session.decide then
		decided, why = session.decide(permission)
	end
	if decided then
		chose(decided, ` ({why or "by policy"})`)
		session.changed()
		return decided, nil, why or "by policy"
	end
	permission.flagged = why
	waits_for_you(session)
	session.changed()
	-- An answer that isn't one of the options, like "always" where only
	-- "once" is offered, is no answer: it still waits for one.
	local function offered(id: string?): boolean
		for _, option in options do
			if option.id == id then
				return true
			end
		end
		return id == nil
	end
	local chosen = permission.answer:wait()
	while not offered(chosen) do
		-- A signal takes one value: the next answer goes to a new one.
		permission.answer = greed.signal()
		chosen = permission.answer:wait()
	end
	if chosen == nil then
		entry.chosen = "cancelled"
	else
		chose(chosen, "")
		-- You've had your say: auto mode may block again before asking.
		session.auto_blocks = 0
	end
	local note = permission.note
	if note and (session.driver or session.served) then
		table.insert(session.entries, { kind = "user", text = note })
	elseif note then
		M.queue(session, note)
	end
	answered(session)
	session.changed()
	return chosen, note, nil
end

--- Why the agent may not do something, `why`, with what you wrote with
--- the rejection (`note`), for an agent's tool result. It says not to get
--- there another way: models told only "not allowed" go round it.
function M.refused(why: string, note: string?): string
	if note then
		return `{why}; the user rejected it and says: {note}\n\nDo what they say. Don't do what `
			.. "they rejected another way (another tool, a command or eval); if it's unclear "
			.. "what they want, ask them."
	end
	return `{why}. Don't try to do it another way (another tool, a command or eval): stop and `
		.. "ask the user what they want."
end

--- Whether the agent of `session` may change the files at `paths` (full
--- paths), doing `title` (a call of `kind`). Inside where it works it may.
--- An agent in a workspace of its own changes nothing outside it; one in
--- the project asks first, Allow once or Reject, whatever you allowed it
--- before, unless it's `fine` (`M.ask`). Nil when it may, else why not, and
--- why a policy said no when one answered for you.
function M.may_write(
	session: Session,
	title: string,
	kind: string,
	paths: { string },
	fine: string?
): (string?, string?)
	local outside = M.outside(session, paths)
	if outside == nil then
		return nil, nil
	elseif session.workspace then
		return `{outside} is outside the workspace ({session.cwd})`, nil
	end
	local where = if folder_holding(session, outside)
		then "in the repository's own files"
		else "outside the project"
	local chosen, note, by =
		M.ask(session, `{title}, {where}`, kind, M.ONCE, paths, nil, nil, nil, nil, nil, fine)
	if chosen == "once" then
		return nil, nil
	end
	-- An ACP agent gets your note as the next prompt instead.
	return M.refused(`the user didn't allow writing {where}`, if session.driver then note else nil),
		by
end

local next_id = 0

-- Who waits for each session that's starting, by session id, until it's
-- ready or can't start.
local starting: { [number]: { greed.Signal } } = {}

-- Wakes whoever waits for `session` to start.
local function settle(session: Session)
	local waiters = starting[session.id]
	starting[session.id] = nil
	if waiters then
		for _, waiter in waiters do
			waiter:send(nil)
		end
	end
end

--- Waits until `session` is ready for prompts or can't start, and returns
--- whether it's running.
function M.ready(session: Session): boolean
	local waiters = starting[session.id]
	if waiters then
		local signal = greed.signal()
		table.insert(waiters, signal)
		signal:wait()
	end
	return session.status ~= "starting" and session.status ~= "exited"
end

-- Knows the tool calls `session`'s transcript starts with.
local function index_tools(session: Session)
	for _, entry in session.entries do
		if entry.tool then
			session.tools[entry.tool.id] = entry.tool
		end
	end
end

--- A session of the agent `command` (registered as `agent`) working in
--- `cwd` for the project at `root`, starting now. `changed` is called
--- whenever there's something new to show.
function M.start(
	opts: {
		name: string,
		agent: string,
		command: { string },
		root: string,
		cwd: string,
		workspace: Workspace?,
		--- MCP servers the agent should use, as ACP describes them.
		servers: { any }?,
		decide: ((permission: Permission) -> (string?, string?))?,
		--- An earlier ACP session to take up instead of starting one, or
		--- one to fork.
		load: string?,
		fork: string?,
		--- What the transcript starts with, for a fork.
		entries: { Entry }?,
		--- Has it run with only the tools Greed serves it: how it's started
		--- for that, asked as its session starts, and the model it uses.
		serve: ((session: Session) -> { meta: any, mode: string })?,
		model: string?,
		changed: () -> (),
	}
): Session
	next_id += 1
	local session: Session = {
		id = next_id,
		name = opts.name,
		agent = opts.agent,
		root = opts.root,
		cwd = opts.cwd,
		workspace = opts.workspace,
		status = "starting",
		loading = opts.load ~= nil,
		entries = opts.entries or {},
		tools = {},
		modes = {},
		models = {},
		decide = opts.decide,
		served = opts.serve ~= nil,
		changed = opts.changed,
	}
	starting[session.id] = {}
	index_tools(session)
	local function note(text: string)
		table.insert(session.entries, { kind = "note", text = text })
		session.changed()
	end
	-- Says why it can't start, to the transcript and whoever waits for it.
	local function failed(text: string)
		session.loading = false
		-- Its exit said why already; the requests it left unanswered fail too.
		if session.status == "exited" and session.failed then
			return
		end
		session.failed = text
		note(text)
		settle(session)
	end
	local answers = handlers(session)
	local conn, err = greed.rpc.start(opts.command, {
		cwd = opts.cwd,
		-- Says to `greed ctl` run by the agent that its calls are the agent's.
		env = { GREED_AGENT = "1" } :: { [string]: string | false },
		framing = "lines",
		on_request = function(method: string, params: any): (any, string?)
			local handler = answers[method]
			if handler == nil then
				return nil, `{method} isn't supported`
			elseif session.served and method ~= "session/request_permission" then
				return nil, `{method} isn't allowed: this session has only Greed's tools`
			end
			local result, problem = handler(params)
			if problem then
				return nil, problem
			end
			-- `null` can't be a Luau value, so no result answers with an
			-- empty object.
			return if result == nil then {} else result, nil
		end,
		on_notify = function(method: string, params: any)
			local handler = answers[method]
			if handler then
				handler(params)
			end
		end,
		on_exit = function(stderr: string)
			local what = if session.status == "starting"
				then "the agent didn't start"
				else "the agent exited"
			session.status = "exited"
			session.tool = nil
			take_back(session)
			local said = string.match(stderr, "([^\n]+)\n?$")
			failed(if said then `{what}: {said}` else what)
		end,
	})
	if conn == nil then
		session.status = "exited"
		failed(`couldn't start {table.concat(opts.command, " ")}: {err}`)
		return session
	end
	session.conn = conn
	greed.spawn(function()
		local init, problem = conn:request("initialize", {
			protocolVersion = 1,
			clientCapabilities = {
				fs = { readTextFile = true, writeTextFile = true },
				terminal = true,
				-- Claude's adapter then says what it left running in the
				-- background, and when it works without a prompt (an
				-- extension of JetBrains', "AIR").
				_meta = { jetbrains = { air = { version = 1, capabilities = { "asyncTasks" } } } },
			},
			clientInfo = { name = "greed", title = "Greed", version = "0" },
		})
		if init == nil then
			failed(`the agent didn't start: {problem}`)
			return
		end
		local can = init.agentCapabilities or {}
		session.sees_images = can.promptCapabilities ~= nil and can.promptCapabilities.image == true
		local params: any = { cwd = opts.cwd, mcpServers = greed.json.array(opts.servers) }
		if can.sessionCapabilities and can.sessionCapabilities.additionalDirectories then
			local added = added_folders(session)
			if #added > 0 then
				params.additionalDirectories = added
			end
		end
		local method = "session/new"
		if opts.load then
			if not can.loadSession then
				failed("the agent can't take up an earlier session")
				return
			end
			-- The agent tells the conversation so far again, as updates.
			method, params.sessionId = "session/load", opts.load
		elseif opts.fork then
			if not (can.sessionCapabilities and can.sessionCapabilities.fork) then
				failed("the agent can't fork a session")
				return
			end
			method, params.sessionId = "session/fork", opts.fork
		end
		local serve = if opts.serve then opts.serve(session) else nil
		if serve then
			params._meta = serve.meta
		end
		local new, refused = conn:request(method, params)
		if new == nil then
			failed(`the agent couldn't start a session: {refused}`)
			return
		end
		session.loading = false
		session.session_id = new.sessionId or opts.load
		-- A fork is a new session the agent hasn't opened yet: it's taken up,
		-- without telling the conversation again where the agent can.
		if opts.fork and new.sessionId then
			local open: any = table.clone(params)
			open.sessionId = new.sessionId
			if can.sessionCapabilities and can.sessionCapabilities.resume then
				conn:request("session/resume", open)
			elseif can.loadSession then
				session.quiet = true
				conn:request("session/load", open)
				session.quiet = false
			end
		end
		if type(new.modes) == "table" then
			for _, mode in new.modes.availableModes or {} do
				table.insert(
					session.modes,
					{ id = mode.id, name = mode.name or mode.id, description = mode.description }
				)
			end
			session.mode = new.modes.currentModeId
			session.first_mode = session.mode
		end
		take_models(session, new)
		if serve then
			-- Before its first prompt: the mode you have it start in may be one
			-- that lets it do anything, and there are no others to pick here.
			local ok, why = M.set_mode(session, serve.mode)
			if ok and opts.model and session.model ~= opts.model then
				ok, why = M.set_model(session, opts.model)
				why = if ok then nil else `it can't use the model {opts.model}: {why}`
			end
			session.modes, session.mode, session.first_mode = {}, nil, nil
			if not ok then
				session.status = "exited"
				failed(`the agent can't be started to only look: {why}`)
				conn:close()
				return
			end
		end
		if session.status == "starting" then
			session.status = "idle"
		end
		session.changed()
		settle(session)
	end)
	return session
end

--- A session of an agent `driver` runs in the editor, ready at once, its
--- transcript starting with `entries` when it's taken up or forked.
function M.start_driven(opts: {
	name: string,
	agent: string,
	root: string,
	cwd: string,
	workspace: Workspace?,
	entries: { Entry }?,
	decide: ((permission: Permission) -> (string?, string?))?,
	changed: () -> (),
	driver: Driver,
}): Session
	next_id += 1
	local session: Session = {
		id = next_id,
		name = opts.name,
		agent = opts.agent,
		root = opts.root,
		cwd = opts.cwd,
		workspace = opts.workspace,
		status = "idle",
		entries = opts.entries or {},
		tools = {},
		modes = {},
		models = {},
		decide = opts.decide,
		changed = opts.changed,
		driver = opts.driver,
	}
	index_tools(session)
	return session
end

--- What to send with a prompt now: what came of the commands you ran
--- (`session.ran`), `context` (what you have on screen) and what's pinned
--- (`session.pinned`), the last two only when they aren't what the last
--- prompt took; nil for none. Call it once the prompt is going.
function M.fresh_context(session: Session, context: string?): string?
	local parts: { string } = session.ran or {}
	session.ran = nil
	if context and context ~= session.context_sent then
		session.context_sent = context
		table.insert(parts, context)
	end
	if session.pinned ~= session.pinned_sent then
		session.pinned_sent = session.pinned
		table.insert(parts, agent.context.pinned_block(session.pinned))
	end
	return if #parts > 0 then table.concat(parts, "\n\n") else nil
end

--- Works out again what keeps `session` from working now, like its model
--- having no key, and keeps it as its `problem`. It can wait.
function M.check(session: Session): string?
	local driver = session.driver
	session.problem = if driver and driver.check then driver.check(session) else nil
	return session.problem
end

--- The most pixels along either side of an image sent to an agent: models
--- scale bigger ones down anyway, and a phone's photo as a PNG is huge.
M.IMAGE_SIDE = 1568

-- The images kept so far, so each has a file of its own.
local kept = 0

--- The images `list` (PNG, JPEG or GIF bytes), ready to go with a prompt of
--- `session`: PNGs no bigger than `IMAGE_SIDE`, kept in the cache folder
--- too, so an agent that can't see images can still use the files. Nil and
--- why when one isn't an image. It waits like greed.sleep.
function M.read_images(session: Session, list: { string }): ({ Attachment }?, string?)
	local dirs = greed.fs.dirs()
	local folder = `{dirs.cache or dirs.data or "."}/agent-images`
	local images: { Attachment } = {}
	for _, bytes in list do
		local image, why = greed.image.fit(bytes, M.IMAGE_SIDE)
		if image == nil then
			M.remove_files(images)
			return nil, why or "that isn't an image"
		end
		kept += 1
		local path =
			`{folder}/{session.id}-{os.time()}-{math.floor(greed.now() % 1000000)}-{kept}.png`
		local ok, err = greed.fs.write(path, image.png)
		if not ok then
			M.remove_files(images)
			return nil, `couldn't keep the image: {err}`
		end
		table.insert(
			images,
			{ path = path, png = image.png, width = image.width, height = image.height }
		)
	end
	return images, nil
end

--- The file at `path`, called `name`, to go with a prompt: the agent is told
--- where it is and works with it as it can. `yours` as in `Attachment`.
function M.file(path: string, name: string, size: number, yours: boolean?): Attachment
	local file = { name = name, size = size, yours = yours }
	return { path = path, png = "", width = 0, height = 0, file = file }
end

--- Removes the files of `images`, which no agent has been told of.
function M.remove_files(images: { Attachment })
	for _, image in images do
		if image.file == nil or not image.file.yours then
			greed.fs.remove(image.path)
		end
	end
end

--- Attaches your file at `path` to `session`'s next prompt: as an image
--- when it's one, or else where it is. False and why when it can't.
function M.attach_file(session: Session, path: string): (boolean, string?)
	local info, why = greed.fs.stat(path)
	if info == nil or info.kind ~= "file" then
		return false, why or `there's no file {path}`
	end
	local bytes = if image_files.is_image(path) then greed.fs.read_bytes(path) else nil
	if bytes and M.attach(session, bytes) then
		return true, nil
	end
	local attached = session.attached or {}
	table.insert(attached, M.file(path, core.project.basename(path) or path, info.size, true))
	session.attached = attached
	session.changed()
	return true, nil
end

--- Attaches the image `bytes` to `session`'s next prompt (`read_images`).
--- False and why when it isn't an image. It waits like greed.sleep.
function M.attach(session: Session, bytes: string): (boolean, string?)
	local images, why = M.read_images(session, { bytes })
	if images == nil then
		return false, why
	end
	local attached = session.attached or {}
	table.move(images, 1, #images, #attached + 1, attached)
	session.attached = attached
	session.changed()
	return true, nil
end

--- Drops the images attached to `session`'s next prompt, and their files.
function M.drop_images(session: Session)
	local attached = session.attached
	if attached == nil then
		return
	end
	M.remove_files(attached)
	session.attached = nil
	session.changed()
end

--- What the chips for what's `attached` say in your message, the files'
--- on a line before the images': "🖼 image 1 · 1280×720".
function M.chips(attached: { Attachment }): string
	local files: { string }, images: { string } = {}, {}
	for i, chip in M.chip_list(attached) do
		table.insert(if attached[i].file then files else images, chip)
	end
	local lines: { string } = {}
	for _, chips in { files, images } do
		if #chips > 0 then
			table.insert(lines, table.concat(chips, "  "))
		end
	end
	return table.concat(lines, "\n")
end

--- The chip of each image and file in `attached`, as the box shows them.
function M.chip_list(attached: { Attachment }): { string }
	local chips: { string } = {}
	local images = 0
	for _, image in attached do
		local file = image.file
		if file then
			table.insert(chips, `📎 {file.name} · {core.text.bytes(file.size)}`)
		else
			images += 1
			table.insert(chips, `🖼 image {images} · {image.width}×{image.height}`)
		end
	end
	return chips
end

--- `text`, a message as the transcript shows it, without the lines of
--- chips its images and files add (`chips`): what you wrote.
function M.without_chips(text: string): string
	text = string.gsub(text, "\n?🖼 image [^\n]*$", "")
	return (string.gsub(text, "\n?📎 [^\n]* · [^\n]*$", ""))
end

--- What a prompt with `attached` images and files says of them to the
--- agent: where each is kept, and for an agent that can't see images
--- (`seen` false), that it can't and what it can do instead.
function M.about_images(attached: { Attachment }, seen: boolean): string
	local lines: { string } = {}
	local images = 0
	for _, image in attached do
		local file = image.file
		if file then
			table.insert(
				lines,
				`[The user attached the file {file.name}, {core.text.bytes(file.size)}, saved at {image.path}]`
			)
		else
			images += 1
			table.insert(
				lines,
				if seen
					then `[Image {images}, {image.width}×{image.height} pixels, is also saved at {image.path}]`
					else `[The user pasted image {images}, {image.width}×{image.height} pixels, saved at {image.path}. You can't see images: work with the file as you can, and ask the user what it shows if you need to know.]`
			)
		end
	end
	return table.concat(lines, "\n")
end

--- `text`, a prompt an agent says again, without what `about_images` added
--- for images it saw, which it says again too.
function M.without_notes(text: string): string
	return (string.gsub(text, "%s*%[Image %d+, %d+×%d+ pixels, is also saved at [^\n]*%]", ""))
end

--- How far the plan of `session`'s turn has come, as "3/5", or nil when
--- the turn has none.
function M.progress(session: Session): string?
	for i = #session.entries, 1, -1 do
		local entry = session.entries[i] :: any
		if entry.kind == "user" then
			return nil
		elseif entry.kind == "plan" and #entry.items > 0 then
			local done = 0
			for _, item in entry.items do
				if item.status == "completed" then
					done += 1
				end
			end
			return `{done}/{#entry.items}`
		end
	end
	return nil
end

--- Whether `session`'s agent takes a message sent while it works into
--- that turn (`Agent.mid_turn`), so it needn't wait.
function M.mid_turn(session: Session): boolean
	local known = require("./agents").named(session.agent)
	return known ~= nil and known.mid_turn == true
end

--- Whether a message for `session` goes into the turn it works on now. Not
--- while it asks in the chat, where a message answers.
function M.joins(session: Session): boolean
	return busy(session) and #M.pending(session) == 0 and M.mid_turn(session)
end

-- What stopped a helper whose agent stopped.
local WITH_HELPED = "with the agent it was helping"

-- What an agent's reason for ending its turn early means, in your words.
local STOPPED: { [string]: string } = {
	cancelled = "the agent ended its turn early",
	max_tokens = "the answer ran out of room",
	max_turn_requests = "it took too many turns without finishing; say go on to let it carry on",
	refusal = "the model refused to go on",
}

--- What the transcript says when `session`'s turn ended early: what
--- stopped it, or the agent's own `reason`.
function M.stopped(session: Session, reason: string): string
	if reason == "cancelled" and session.cancelled then
		return `stopped {session.cancelled}`
	end
	return `stopped: {STOPPED[reason] or string.gsub(reason, "_", " ")}`
end

-- One prompt, as M.prompt sends it.
local function prompt_once(
	session: Session,
	text: string,
	context: string?,
	shown_as: string?
): (boolean, string?)
	session.cancelled = nil
	session.unanswered = nil
	local attached = session.attached
	local driver = session.driver
	local seen = if driver
		then driver.sees_images ~= nil and driver.sees_images(session)
		else session.sees_images == true
	local said, shown = text, shown_as or text
	if attached then
		said = `{text}\n\n{M.about_images(attached, seen)}`
		shown = `{shown}\n{M.chips(attached)}`
	end
	if driver then
		session.attached = nil
		local ran, ok, err = pcall(driver.prompt, session, said, context, shown, attached)
		if not ran then
			-- A mistake on Greed's side ends the turn, saying so, rather than
			-- leaving the agent working on nothing.
			err = `the turn stopped on an error in Greed: {ok}`
			table.insert(session.entries, { kind = "note", text = err })
			session.status = "idle"
			session.tool = nil
			session.changed()
			ok = false
		end
		if not ok then
			session.attached = attached
		end
		return ok, err
	end
	local conn = session.conn
	if conn == nil or session.session_id == nil then
		return false,
			if session.status == "starting"
				then "the agent is still starting"
				else "the agent isn't running"
	end
	-- A message for an agent that takes it into the turn it's working on.
	local joining = M.joins(session)
	if busy(session) and not joining then
		return false, "the agent is still working; stop it first"
	end
	session.attached = nil
	session.failed = nil
	table.insert(session.entries, { kind = "user", text = shown, images = attached })
	if not joining then
		session.status = "working"
		session.since = greed.now()
		session.doing = "thinking"
	elseif session.status == "waiting" then
		session.resumes = "working"
	end
	session.prompting = (session.prompting or 0) + 1
	session.changed()
	local blocks: { any } = { { type = "text", text = said } }
	if attached and seen then
		for _, image in attached do
			if image.file == nil then
				table.insert(blocks, {
					type = "image",
					mimeType = "image/png",
					data = greed.base64.encode(image.png),
				})
			end
		end
	end
	local fresh = M.fresh_context(session, context)
	if fresh then
		table.insert(blocks, 1, { type = "text", text = fresh })
	end
	local result, err = conn:request("session/prompt", {
		sessionId = session.session_id,
		prompt = blocks,
	})
	local left = math.max((session.prompting or 1) - 1, 0)
	session.prompting = left
	if left > 0 then
		-- A message you sent into this turn is still being answered: the
		-- turn ends with it.
		if result == nil then
			table.insert(session.entries, { kind = "note", text = `the turn failed: {err}` })
		end
		session.changed()
		return true, nil
	end
	if session.status ~= "exited" then
		session.status = "idle"
	end
	session.tool = nil
	if result == nil then
		session.failed =
			`the turn failed: {require("./agents").why_failed(session.agent, err or "")}`
		table.insert(session.entries, { kind = "note", text = session.failed })
	elseif result.stopReason and result.stopReason ~= "end_turn" then
		table.insert(
			session.entries,
			{ kind = "note", text = M.stopped(session, result.stopReason) }
		)
	end
	if result then
		M.end_turn(session)
	end
	session.changed()
	return true, nil
end

--- Ends the turn that started at `session.since` with an entry saying how
--- long it took and the model that answered, for the transcript's footer.
function M.end_turn(session: Session)
	local model: string? = nil
	for _, item in session.models do
		if item.id == session.model then
			model = item.name
		end
	end
	local took = if session.since then greed.now() - session.since else nil
	table.insert(session.entries, { kind = "turn", took = took, model = model })
end

--- Keeps `text`, a message you sent while the agent works, and the images
--- attached for it, to send once it can take them (see `Session.queued`).
--- `alone` leaves the images attached for what you write next, for a
--- message Greed sends for you.
function M.queue(session: Session, text: string, alone: boolean?)
	local queued = session.queued or {}
	if text ~= "" then
		table.insert(queued, text)
	end
	session.queued = queued
	if alone then
		local own = session.queued_by_greed or {}
		session.queued_by_greed = own
		own[text] = true
	end
	local attached = session.attached
	if attached and not alone then
		local images = session.queued_images or {}
		table.move(attached, 1, #attached, #images + 1, images)
		session.queued_images = images
		session.attached = nil
	end
	session.changed()
end

--- The messages queued for the agent, as one, and the images that go with
--- them, taken out of the queue; nil when there are none.
function M.take_queued(session: Session): (string?, { Attachment }?)
	local queued, images = session.queued, session.queued_images
	session.queued, session.queued_images, session.queued_by_greed = nil, nil, nil
	if (queued == nil or #queued == 0) and images == nil then
		return nil, nil
	end
	return table.concat(queued or {}, "\n\n"), images
end

-- Puts `images` (queued with messages) before those attached now, to go
-- with the next prompt.
local function attach_first(session: Session, images: { Attachment }?)
	if images then
		local now = session.attached or {}
		table.move(now, 1, #now, #images + 1, images)
		session.attached = images
	end
end

--- Whether `unqueue` has something to take back: a message of yours, or
--- images queued with one.
function M.queued_by_you(session: Session): boolean
	if session.queued_images then
		return true
	end
	local own: { [string]: boolean } = session.queued_by_greed or {}
	local queued: { string } = session.queued or {}
	for _, text in queued do
		if not own[text] then
			return true
		end
	end
	return false
end

--- Takes your messages back out of the queue, as one, to put in the box
--- again; their images are attached for the next message. What Greed queued
--- for the agent stays. Nil when none of the messages are yours.
function M.unqueue(session: Session): string?
	local own: { [string]: boolean } = session.queued_by_greed or {}
	local queued: { string } = session.queued or {}
	local yours: { string }, rest: { string } = {}, {}
	for _, text in queued do
		table.insert(if own[text] then rest else yours, text)
	end
	session.queued = if #rest > 0 then rest else nil
	session.queued_by_greed = if #rest > 0 then own else nil
	attach_first(session, session.queued_images)
	session.queued_images = nil
	return if #yours > 0 then table.concat(yours, "\n\n") else nil
end

--- Sends `text` to the agent and waits for its turn to end; what it says
--- and does meanwhile arrives as entries. `context` goes along before it,
--- unless the last prompt took the same, and the images attached to the
--- session go with it: as images to an agent that sees them, and as their
--- files' paths to one that doesn't. Messages queued meanwhile go next,
--- together, unless you stopped the turn. The transcript shows `shown` in
--- place of `text` when given: a short line for long instructions a plugin
--- sends. False and why when it can't.
function M.prompt(
	session: Session,
	text: string,
	context: string?,
	shown: string?
): (boolean, string?)
	-- Those still queued when you stopped the last turn go first.
	if session.status == "idle" then
		local left, images = M.take_queued(session)
		if left then
			text = if text == "" then left elseif left == "" then text else `{left}\n\n{text}`
			-- What you queued shows as you wrote it.
			shown = nil
			attach_first(session, images)
		end
	end
	local ok, err = prompt_once(session, text, context, shown)
	while ok and not session.cancelled and session.status == "idle" do
		local queued, images = M.take_queued(session)
		if queued == nil then
			break
		end
		attach_first(session, images)
		ok, err = prompt_once(session, queued, nil)
	end
	-- What woke it while it worked and it didn't hear yet.
	M.drain_wakes(session)
	return ok, err
end

--- Wakes `session` from the background: its agent hears `word` at its
--- next step while it works, else in a turn of its own, started now; the
--- transcript shows `note` where it heard it. Only Greed's own agent can
--- be woken: check `wakes` first, as other agents never hear it.
function M.wake(session: Session, word: string, note: string)
	local wakes = session.wakes or {}
	session.wakes = wakes
	table.insert(wakes, { word = word, note = note })
	session.changed()
	M.drain_wakes(session)
end

--- Runs `work` in the background for `session`, as a task: when it ends,
--- the agent is woken with what it says (unless you stopped it).
function M.later(session: Session, work: agent.Later): Task
	local task = M.start_task(session, {
		description = work.description,
		kind = work.kind,
		stop = work.stop,
		can_stop = work.stop ~= nil,
	})
	greed.spawn(function()
		local ok, word, fine, how = pcall(work.wait)
		if task.ended then
			return
		end
		if not ok then
			word, fine, how = `{task.description} failed: {word}`, false, tostring(word)
		end
		M.end_task(session, task, if fine then "completed" else "failed", how)
		if session.status ~= "exited" then
			local said = if how then `{task.description}: {how}` else task.description
			M.wake(session, word, `⏰ {said}`)
		end
	end)
	return task
end

--- Whether `session` can be woken from the background.
function M.wakes(session: Session): boolean
	local driver = session.driver
	return driver ~= nil and driver.wake ~= nil
end

local function has_wakes(session: Session): boolean
	return session.wakes ~= nil and #session.wakes > 0
end

--- What woke `session` that it hasn't heard yet, taken, oldest first.
function M.take_wakes(session: Session): { Wake }?
	local wakes = if has_wakes(session) then session.wakes else nil
	session.wakes = nil
	return wakes
end

-- The sessions starting turns for what woke them now, by id.
local draining: { [number]: boolean } = {}

--- Starts a turn for what woke `session`, if anything did and it rests;
--- while it works, it hears them at its next step instead.
function M.drain_wakes(session: Session)
	local driver = session.driver
	local wake = if driver then driver.wake else nil
	if
		wake == nil
		or draining[session.id]
		or session.status ~= "idle"
		or not has_wakes(session)
	then
		return
	end
	draining[session.id] = true
	greed.spawn(function()
		while session.status == "idle" and has_wakes(session) do
			-- A turn of its own, which you may stop like any other.
			session.cancelled = nil
			local woke = false
			local ran, err = pcall(function()
				woke = wake(session)
			end)
			if not ran then
				greed.echo(`the agent couldn't be woken: {err}`)
			end
			if not woke or session.cancelled then
				break
			end
		end
		draining[session.id] = nil
		M.send_queued(session)
	end)
end

--- Sends what you queued while `session` worked on a turn no prompt of
--- yours waits on (it woke, or went on by itself), once it rests. Stopping
--- the turn keeps them queued, for your next message.
function M.send_queued(session: Session)
	local function ready(): boolean
		return session.status == "idle"
			and not session.cancelled
			and (session.prompting or 0) == 0
			and not draining[session.id]
			and (session.queued ~= nil or session.queued_images ~= nil)
	end
	if not ready() then
		return
	end
	greed.spawn(function()
		if ready() then
			local ok, err = M.prompt(session, "")
			if not ok and err then
				greed.echo(err)
			end
		end
	end)
end

--- Puts the agent in the mode `id`. False and why when it won't.
function M.set_mode(session: Session, id: string): (boolean, string?)
	local conn = session.conn
	if conn == nil or session.session_id == nil then
		return false, "the agent isn't running"
	end
	local _, err = conn:request("session/set_mode", { sessionId = session.session_id, modeId = id })
	if err then
		return false, err
	end
	session.mode = id
	session.changed()
	return true, nil
end

--- Has the agent use the model `id`. False and why when it won't.
function M.set_model(session: Session, id: string): (boolean, string?)
	if session.driver then
		return session.driver.set_model(session, id)
	end
	local conn = session.conn
	if conn == nil or session.session_id == nil then
		return false, "the agent isn't running"
	end
	local result, err
	if session.model_option then
		result, err = conn:request("session/set_config_option", {
			sessionId = session.session_id,
			configId = session.model_option,
			value = id,
		})
		if result then
			take_models(session, result)
		end
	else
		result, err =
			conn:request("session/set_model", { sessionId = session.session_id, modelId = id })
	end
	if err then
		return false, err
	end
	session.model = id
	session.changed()
	return true, nil
end

--- Asks the agent to stop its turn, answering any question it waits on.
--- Messages queued for it stay queued, for your next one (`unqueue` takes
--- them back first). What its tool calls put in front of you closes, and
--- its helpers stop too. `by` ends the transcript's "stopped …": by you,
--- unless it says otherwise.
function M.cancel(session: Session, by: string?)
	-- What stopped it first is why it stopped.
	session.cancelled = session.cancelled or by or "by you"
	-- Stopping it again doesn't undo that it waited.
	session.unanswered = session.unanswered or session.status == "waiting"
	-- Greed's own agent stops first, so a call its question was for counts
	-- as stopped, not as refused.
	if session.driver then
		session.driver.cancel(session)
	end
	for _, permission in M.pending(session) do
		permission.answer:send(nil)
	end
	take_back(session)
	local conn = session.conn
	if conn and session.session_id then
		conn:notify("session/cancel", { sessionId = session.session_id })
	end
	-- After its own turn stopped, so what they report is left out.
	local helpers: { Session } = session.helpers or {}
	for _, helper in table.clone(helpers) do
		M.cancel(helper, WITH_HELPED)
	end
end

--- The questions the agent waits on you for, oldest first.
function M.pending(session: Session): { Permission }
	local out = {}
	for _, entry in session.entries do
		if entry.kind == "permission" and entry.chosen == nil and entry.permission then
			table.insert(out, entry.permission)
		end
	end
	return out
end

--- Stops the agent program.
function M.stop(session: Session)
	M.cancel(session, "with its session")
	-- What it left running stops with it: Greed's own work here, the
	-- agent's own with its program.
	for _, task in M.running_tasks(session) do
		if task.stop then
			pcall(task.stop, WITH_HELPED)
		end
		M.end_task(session, task, "stopped")
	end
	local driver = session.driver
	if driver and driver.stop then
		driver.stop(session)
	end
	if session.conn then
		session.conn:close()
	end
	session.status = "exited"
	settle(session)
end

return M
