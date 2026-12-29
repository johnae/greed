-- This plugin's sessions as conversations followed and talked to from
-- elsewhere, like a phone (the agent plugin's conversations.luau): each
-- session's entries in the form that goes there, its state, and sending
-- and answering as its transcript's box does, and starting a new one.

local greed = require("@greed")
local agent = require("@agent")
local core = require("@core")
local agents = require("./agents")
local native = require("./native")
local session = require("./session")
local saved = require("./saved")
local slash = require("./slash")
local question = require("./question")

type Session = session.Session
type Entry = session.Entry
type Other = saved.Other

local M = {}

-- An image as it goes elsewhere: named by its file.
type Image = { id: string, width: number, height: number, loading: boolean? }

-- The images `entry` has, the ones you sent and the ones the agent did, as
-- they go elsewhere, and the file of each by its id.
local function images_of(entry: Entry): ({ Image }, { [string]: string })
	local images: { Image } = {}
	local files: { [string]: string } = {}
	local function add(path: string, width: number, height: number, loading: boolean?)
		local id = string.match(path, "([^/]+)%.png$") or path
		table.insert(images, { id = id, width = width, height = height, loading = loading })
		files[id] = path
	end
	local yours: { session.Attachment } = entry.images or {}
	for _, image in yours do
		-- A file shows as its chip in the text.
		if image.file == nil then
			add(image.path, image.width, image.height)
		end
	end
	local tool = entry.tool
	local sent: { session.Picture } = entry.pictures or (if tool then tool.pictures else nil) or {}
	for _, picture in sent do
		if not picture.failed then
			add(picture.path, picture.width, picture.height, picture.loading)
		end
	end
	return images, files
end

--- `entry` as it goes elsewhere.
function M.entry(entry: Entry): { [string]: any }
	local out: { [string]: any } = { kind = entry.kind, text = entry.text, open = entry.open }
	local tool = entry.tool
	if tool then
		local output, cut = agent.conversations.output(table.concat(tool.output, "\n"))
		out.tool = {
			title = tool.title,
			kind = tool.kind,
			command = tool.command,
			description = tool.description,
			status = tool.status,
			detail = greed.json.array(tool.detail),
			output = output,
			cut = cut,
		}
		-- A doc it wrote, by the name `doc/read` takes.
		local left = session.left(tool)
		local doc = if left then string.match(left.path, "([^/]+)%.md$") else nil
		if left and doc then
			out.doc = { name = doc, title = left.title }
		end
	end
	local images = images_of(entry)
	if #images > 0 then
		out.images = greed.json.array(images)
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
			id = permission.id,
			title = permission.title,
			kind = permission.kind,
			command = permission.command,
			url = permission.url,
			preview = permission.preview,
			locations = if permission.locations
				then greed.json.array(permission.locations)
				else nil,
			flagged = permission.flagged,
			firm = permission.firm,
			options = greed.json.array(options),
		}
		out.chosen = entry.chosen
	end
	return out
end

-- What each session was last seen doing, and since when, on
-- `greed.now()`'s clock.
local steps: { [Session]: { what: string?, at: number } } = setmetatable({}, { __mode = "k" }) :: any

-- How long `s` has done what it does now, in seconds; nil while it doesn't
-- work.
local function step_seconds(s: Session): number?
	local what = if s.status == "working" then s.tool or s.doing or "working" else nil
	local step = steps[s]
	if step == nil or step.what ~= what then
		step = { what = what, at = greed.now() }
		steps[s] = step
	end
	return if what then (greed.now() - step.at) // 1000 else nil
end

--- The id `s` goes by elsewhere.
function M.id(s: Session): string
	return `agent-session:{s.id}`
end

-- The plugin's own module, once set up: its slash commands.
local plugin: Plugin? = nil

-- The chat command that goes on in another session, which from elsewhere is
-- picked from a list only.
local RESUME = "resume"

-- The sessions `/resume` offers in place of `s`, by the value each is picked
-- with. One in a terminal has no transcript to go on in from elsewhere.
local function resumable(acp: Plugin, s: Session): ({ slash.Choice }, { [string]: Other })
	local choices: { slash.Choice } = {}
	local by: { [string]: Other } = {}
	for _, other in acp.others(s) do
		if other.terminal then
			continue
		end
		local running, entry = other.running, other.entry
		local value = if running then M.id(running) else `saved:{entry and entry.session_id}`
		by[value] = other
		table.insert(choices, {
			value = value,
			label = other.title,
			doc = other.agent,
			now = false,
			when = saved.last_used(other),
		})
	end
	return choices, by
end

-- What there is to pick for the chat command `name` of `s`, after `path`.
local function offered(s: Session, name: string, path: { string }): slash.Step?
	if name == RESUME and plugin and #path == 0 then
		local choices = resumable(plugin, s)
		return {
			choices = choices,
			why = if #choices == 0 then "No other sessions in this project." else nil,
		}
	end
	return slash.step(s, name, path)
end

-- Has `s` use what was picked for the chat command `name`, `path` being each
-- choice on the way to it; a note says what it did. Returns why it can't, or
-- the id of the session to go on in, for `/resume`.
local function choose(s: Session, name: string, path: { string }): (string?, string?)
	local picked = path[#path]
	if name == RESUME and plugin and #path == 1 then
		local _, by = resumable(plugin, s)
		local other = by[picked]
		if other == nil then
			return "that session isn't there any more", nil
		end
		local again, why = plugin.go_on(other, s)
		return why, if again then M.id(again) else nil
	end
	local before = table.move(path, 1, #path - 1, 1, {})
	local step = if picked then slash.step(s, name, before) else nil
	if plugin == nil or step == nil or core.text.trim(picked) == "" then
		return `/{name} has no such choice`, nil
	end
	local found: slash.Choice? = nil
	for _, choice in step.choices do
		if choice.value == picked then
			found = choice
		end
	end
	if (found == nil and not step.typed) or (found and found.more) then
		return `/{name} has no choice called {picked}`, nil
	elseif #before > 0 then
		plugin.note(s, native.use_model(s, before[2], picked))
	else
		local _, said = plugin.slash(s, `/{name} {picked}`)
		plugin.note(s, said or picked)
	end
	return nil, nil
end

--- `s` as a conversation.
function M.conversation(s: Session, send: (s: Session, text: string) -> string?): agent.Conversation
	return {
		count = function()
			return #s.entries
		end,
		entries = function(from: number?, to: number?)
			local out = {}
			for i = from or 1, to or #s.entries do
				table.insert(out, M.entry(s.entries[i]))
			end
			return out
		end,
		about = function()
			local background = {}
			for _, task in session.running_tasks(s) do
				table.insert(background, {
					description = task.description,
					kind = task.kind,
					seconds = (greed.now() - task.started) // 1000,
				})
			end
			return {
				id = M.id(s),
				name = s.name,
				agent = s.agent,
				status = s.status,
				-- Why its last turn failed, until the next.
				failed = s.failed,
				stops = true,
				unqueues = true,
				images = true,
				files = true,
				-- How many finished tool calls in a row fold, as in the editor.
				fold_steps = tonumber(greed.option.get("agent-fold-steps")),
				doing = s.doing,
				tool = s.tool,
				seconds = step_seconds(s),
				-- What it left running, oldest first, which it may go on
				-- from by itself when it ends.
				background = greed.json.array(background),
				mode = s.mode,
				model = s.model,
				queued = if s.queued then greed.json.array(s.queued) else nil,
				commands = if plugin then greed.json.array(plugin.slash_commands(s)) else nil,
			}
		end,
		send = function(text: string, given: { string }?, files: { agent.File }?)
			local images, why = session.read_images(s, given or {})
			if images == nil then
				return why
			end
			local new = table.clone(images)
			local others: { agent.File } = files or {}
			for _, file in others do
				table.insert(new, session.file(file.path, file.name, file.size))
			end
			if #new == 0 then
				return send(s, text)
			end
			-- After those pasted in the editor for the next message, if any.
			-- Nothing waits from here on, so no other message takes them.
			local pasted = s.attached
			local attached: { session.Attachment } = if pasted then table.clone(pasted) else {}
			table.move(new, 1, #new, #attached + 1, attached)
			s.attached = attached
			local asked = question.waits(s)
			local problem = send(s, text)
			if problem then
				s.attached = pasted
				session.remove_files(images)
			elseif asked and s.attached then
				-- The text answered its question; the images follow it.
				session.queue(s, "")
			end
			return problem
		end,
		image = function(id: string)
			for _, entry in s.entries do
				local _, files = images_of(entry)
				if files[id] then
					return greed.fs.read_bytes(files[id])
				end
			end
			return nil, "that image isn't in the conversation any more"
		end,
		answer = function(given: agent.Answer)
			return question.answer_from(s, given)
		end,
		stop = function()
			session.cancel(s)
		end,
		unqueue = function()
			local words = session.unqueue(s)
			s.changed()
			return words
		end,
		choices = function(name: string, path: { string })
			return offered(s, name, path) :: any
		end,
		choose = function(name: string, path: { string }): (string?, string?)
			return choose(s, name, path)
		end,
	}
end

-- What this module uses of the plugin's own.
type Plugin = {
	sessions: () -> { Session },
	send: (s: Session, text: string) -> string?,
	slash: (s: Session, text: string) -> (boolean, string?),
	slash_commands: (s: Session) -> { slash.Listed },
	note: (s: Session, text: string) -> (),
	others: (s: Session?) -> { Other },
	go_on: (other: Other, s: Session?, shown: ((Session) -> ())?) -> (Session?, string?),
	on_changed: (listener: (s: Session) -> ()) -> (),
	start: (agent: agents.Agent, root: string, own: boolean?) -> (Session?, string?),
}

--- `agent/kinds`: what can be started, the agents installed.
function M.kinds(request: greed.ControlRequest): { [string]: any }
	agent.conversations.yours(request)
	local kinds = {}
	for _, known in agents.list do
		if agents.command_of(known) then
			table.insert(kinds, { name = known.name, title = known.title or known.name })
		end
	end
	return { agents = greed.json.array(kinds) }
end

--- `agent/new`: starts `agent` in the project, in a workspace of its own
--- with `own`; answers with its id.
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
	return { id = M.id(s) }
end

--- Provides the sessions of `acp`, the plugin's own module, as
--- conversations, and starting more.
function M.setup(acp: Plugin)
	plugin = acp
	-- One of Greed's chat commands runs here, as from a chat room, and what
	-- it said shows as a note; anything else goes to the agent.
	local function send(s: Session, text: string): string?
		local ran, said = acp.slash(s, text)
		if ran then
			acp.note(s, said or text)
			return nil
		end
		return acp.send(s, text)
	end
	agent.method("agent/kinds", M.kinds)
	agent.method("agent/new", function(request)
		return M.new(acp, request)
	end)
	agent.conversations.provide("agent-session", function(id: string)
		for _, s in acp.sessions() do
			if M.id(s) == id then
				return M.conversation(s, send)
			end
		end
		return nil
	end)
	acp.on_changed(function(s: Session)
		step_seconds(s)
		agent.conversations.changed(M.id(s))
	end)
end

return M
