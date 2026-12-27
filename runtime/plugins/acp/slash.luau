-- Slash commands in a transcript's box, as Claude Code has them: a
-- message whose first word is one of Greed's chat commands, like /model or
-- /effort high, runs that command instead of going to the agent. Any other
-- /word goes to the agent as typed, for agents with commands of their own
-- (ACP's `available_commands_update`). tab after / completes from both,
-- and tab after `/effort `, `/model ` or `/mode ` completes what each
-- takes, listed as its picker lists it.
--
-- Each command runs an editor command (agent-model, agent-effort, ...),
-- so the box, the keys and the command line do the same.

local greed = require("@greed")
local core = require("@core")
local models = require("@models")
local session = require("./session")
local native = require("./native")
local transcript = require("./transcript")

type Session = session.Session
type Item = core.CompletionItem

local M = {}

--- What a command takes, as its picker and tab after it list it: `value`
--- is what's given to the command, `label` what's shown, `doc` what it is,
--- `now` whether it's the one the session has, and `more` whether it leads
--- to more to pick from. `when` is when it was last used, where that matters.
export type Choice = {
	value: string,
	label: string,
	doc: string?,
	now: boolean,
	more: boolean?,
	when: string?,
}

--- A slash command as it's listed elsewhere, Greed's or the agent's:
--- `choices` when what it takes is picked from a list.
export type Listed = { name: string, description: string, hint: string?, choices: boolean? }

--- One of Greed's chat commands: `/name`, what it does, a hint for what
--- it takes, the editor command it runs (given what follows as its
--- argument), `when` a session has it, if not always: for one that
--- hasn't, the word goes to its agent, and the `choices` it takes in a
--- session, when it's one of those.
export type Command = {
	name: string,
	doc: string,
	hint: string?,
	command: string,
	when: ((s: Session) -> boolean)?,
	choices: ((s: Session) -> { Choice })?,
}

--- The item in Greed's own agent's model list that picks any model a
--- provider lists, after the roles.
M.ANOTHER_MODEL = "Another model…"

-- The modes or models in `list`, `now` marked.
local function listed(list: { session.Mode }, now: string?): { Choice }
	local choices: { Choice } = {}
	for _, item in list do
		table.insert(
			choices,
			{ value = item.id, label = item.name, doc = item.description, now = item.id == now }
		)
	end
	return choices
end

M.COMMANDS = {
	{
		name = "effort",
		doc = "How hard the model thinks, for this session",
		hint = "none|low|medium|high|max",
		command = "agent-effort",
		when = native.drives,
		choices = function(s: Session): { Choice }
			local choices: { Choice } = {}
			for _, c in native.efforts(s) do
				table.insert(
					choices,
					{ value = c.value, label = c.label, doc = c.doc, now = c.now }
				)
			end
			return choices
		end,
	},
	{
		name = "model",
		doc = "Pick the model, or switch to the one named",
		hint = "name",
		command = "agent-model",
		when = function(s: Session): boolean
			return #s.models > 0 or native.drives(s)
		end,
		choices = function(s: Session): { Choice }
			local choices = listed(s.models, s.model)
			if native.drives(s) then
				table.insert(
					choices,
					{ value = M.ANOTHER_MODEL, label = M.ANOTHER_MODEL, now = false, more = true }
				)
			end
			return choices
		end,
	},
	{
		name = "mode",
		doc = "Pick the agent's mode, or switch to the one named",
		hint = "name",
		command = "agent-mode",
		when = function(s: Session): boolean
			return #s.modes > 0
		end,
		choices = function(s: Session): { Choice }
			return listed(s.modes, s.mode)
		end,
	},
	{
		name = "auto",
		doc = "Switch auto mode: Greed answers the agent's questions where it safely can",
		command = "agent-auto",
	},
	{
		name = "thoughts",
		doc = "Show or hide what the agent thinks",
		command = "agent-toggle-thoughts",
	},
	{
		name = "compact",
		doc = "Summarise all but the last few turns, to save room",
		command = "agent-compact",
		when = native.drives,
	},
	{
		name = "clear",
		doc = "Start over with nothing said; this session is kept for /resume",
		command = "agent-clear",
	},
	{
		name = "resume",
		doc = "Pick another session of this project, running or saved, to show here",
		hint = "words in it",
		command = "agent-resume-pick",
	},
	{
		name = "fork",
		doc = "A new session that starts with everything said so far",
		command = "agent-fork",
	},
	{
		name = "claude",
		doc = "Go on with this Claude Code session in Claude Code itself, in a terminal",
		command = "agent-claude",
	},
	{
		name = "rename",
		doc = "Name this session, as the list and a room following it show it; without a name, ask",
		hint = "name",
		command = "agent-rename",
	},
} :: { Command }

-- Whether `s` has the command `c`.
local function has(s: Session, c: Command): boolean
	return c.when == nil or c.when(s)
end

--- The chat command of Greed's that `text`, written in the box of `s`,
--- runs, and what it's given; nil when it's for the agent.
function M.find(s: Session, text: string): (Command?, string?)
	local name, rest = string.match(text, "^/(%S+)%s*(.-)%s*$")
	for _, c in M.COMMANDS do
		if c.name == name and has(s, c) then
			return c, if rest ~= "" then rest else nil
		end
	end
	return nil, nil
end

--- What there is to pick at one step: the choices, `about` what picking one
--- does when that needs saying, `typed` whether something not listed may be
--- named, and `why` there's nothing.
export type Step = { choices: { Choice }, about: string?, typed: boolean?, why: string? }

--- What the chat command `name` takes in `s`, for picking it away from the
--- editor, `path` being the choices picked so far, each with `more`. Only
--- `ANOTHER_MODEL` has more: the providers, then the models of one. Nil when
--- there's no such step.
function M.step(s: Session, name: string, path: { string }): Step?
	local c = M.find(s, `/{name}`)
	if c == nil or c.choices == nil then
		return nil
	elseif #path == 0 then
		return { choices = c.choices(s) }
	elseif name ~= "model" or path[1] ~= M.ANOTHER_MODEL or #path > 2 or not native.drives(s) then
		return nil
	end
	local choices: { Choice } = {}
	local provider = path[2]
	if provider == nil then
		for _, p in models.provider_choices() do
			table.insert(
				choices,
				{ value = p.name, label = p.name, doc = p.about, now = false, more = true }
			)
		end
		return { choices = choices }
	end
	local offered, why = models.offered(native.ROLE, provider)
	for _, model in offered do
		local now = model.about == "now"
		table.insert(choices, {
			value = model.id,
			label = model.id,
			doc = if now then nil else model.about,
			now = now,
		})
	end
	return {
		choices = choices,
		about = `This becomes the {native.ROLE} role's model, so new sessions use it too.`,
		typed = true,
		why = why,
	}
end

--- Runs the chat command `c` with `arg`, as `find` found them.
function M.run(c: Command, arg: string?)
	greed.run(c.command, { args = if arg then { arg } else {} })
end

--- What completes `typed`, a slash and the start of a command's name:
--- Greed's chat commands `s` has, then those its agent offers that aren't
--- one of them, each with what it does.
function M.items(s: Session, typed: string, from: number): { Item }
	local items: { Item } = {}
	local taken: { [string]: boolean } = {}
	local function add(name: string, doc: string, hint: string?, badge: string)
		if taken[name] or string.sub(`/{name}`, 1, #typed) ~= typed then
			return
		end
		taken[name] = true
		local about = if hint then `{doc} ({hint})` else doc
		table.insert(
			items,
			{ label = `/{name}`, detail = about, badge = badge, text = `/{name} `, from = from }
		)
	end
	for _, c in M.COMMANDS do
		if has(s, c) then
			add(c.name, c.doc, c.hint, "greed")
		end
	end
	local offered: { session.Command } = s.commands or {}
	for _, c in offered do
		add(c.name, c.description, c.hint, s.name)
	end
	return items
end

--- What completes the argument in `typed`, a chat command of Greed's
--- that takes one of its `choices`, a space and what's typed of it
--- (`typed` starting at `from`): each choice, as its picker lists it.
--- Nil when it's no such command.
function M.arguments(s: Session, typed: string, from: number): { Item }?
	local before = string.match(typed, "^/%S+%s+")
	local c = if before then M.find(s, before) else nil
	if before == nil or c == nil or c.choices == nil then
		return nil
	end
	local items: { Item } = {}
	for _, choice in c.choices(s) do
		local now = if choice.now then " (now)" else ""
		table.insert(items, {
			label = `{choice.label}{now}`,
			detail = choice.doc,
			text = choice.value,
			from = from + #before,
		})
	end
	return items
end

-- What's typed in the box of the transcript `view` shows before its
-- cursor, when it's a slash and a word, perhaps with an argument after
-- it, and where it starts.
local function slash_at(view: greed.View): (string?, number)
	local buffer = view:buffer()
	local start = transcript.prompt_start(buffer)
	local cursor = view:cursor()
	if start == nil or cursor < start then
		return nil, 0
	end
	local typed = buffer:slice(start, cursor)
	return if string.sub(typed, 1, 1) == "/" then typed else nil, start
end

-- Whether `typed` is a command's name being typed, rather than its argument.
local function naming(typed: string): boolean
	return string.match(typed, "^/%S*$") ~= nil
end

-- Whether `typed` is the argument of one of Greed's chat commands that
-- takes choices, whichever session it's in.
local function choosing(typed: string): boolean
	local name = string.match(typed, "^/(%S+)%s")
	for _, c in M.COMMANDS do
		if c.name == name and c.choices then
			return true
		end
	end
	return false
end

-- Whether the lsp plugin, whose menu completes, is loaded.
local function menu_loaded(): boolean
	return table.find(greed.plugin.list(), "lsp") ~= nil
end

--- Whether the cursor of `view` is in a slash command's name in the box,
--- or the argument of one that takes choices, where tab completes it
--- (with the lsp plugin's menu, when it's loaded).
function M.completing(view: greed.View): boolean
	local typed = slash_at(view)
	return typed ~= nil and (naming(typed) or choosing(typed)) and menu_loaded()
end

--- Has the box of each transcript complete slash commands and their
--- arguments, finding the session of a transcript buffer with `of`. The
--- completion menu is the lsp plugin's, which can be unloaded: it's used
--- whenever it's loaded.
function M.complete(of: (buffer: greed.Buffer) -> Session?)
	local function attach()
		local lsp = require("@lsp")
		lsp.completion.source(function(view: greed.View): { Item }?
			local s = of(view:buffer())
			local typed, from = slash_at(view)
			if s == nil or typed == nil then
				return nil
			elseif naming(typed) then
				return M.items(s, typed, from)
			end
			return M.arguments(s, typed, from)
		end, { enter = "first" })
		lsp.completion.keys_over("agent-transcript")
	end
	if menu_loaded() then
		attach()
	end
	greed.on("plugin.loaded", function(event: greed.PluginLoaded)
		if event.name == "lsp" then
			attach()
		end
	end)
end

return M
