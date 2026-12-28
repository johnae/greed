-- Docs agents write for you to read, like a comparison or a write-up: Markdown
-- notes in the project's notes folder (`project:docs/*`). A call that
-- writes one shows as a card in the agent's chat, which opens it, in the
-- editor and on the web page (`doc/list` and `doc/read` are for that).

local greed = require("@greed")
local core = require("@core")
local notes = require("@notes")
local agent = require("@agent")
local picker = require("@picker")

local M = {}

--- The most of a doc that goes to the web page, in bytes.
M.MOST = 400000

--- Where docs are.
function M.dir(): string
	return `{notes.project_folder()}/docs`
end

--- `title` as a file name without its ending: lowercase words joined by
--- dashes, or `otherwise` when it has none.
function M.slug(title: string, otherwise: string): string
	local words = string.gsub(string.lower(title), "[^%w]+", "-")
	words = string.gsub(words, "^%-+", "")
	words = string.gsub(string.sub(words, 1, 60), "%-+$", "")
	return if words == "" then otherwise else words
end

-- The name of the doc `given` means: a name `doc_write` gave, or a title.
local function named(given: any): string
	return M.slug((string.gsub(tostring(given), "%.md$", "")), "doc")
end

--- Where the doc `name` is.
function M.path(name: string): string
	return `{M.dir()}/{named(name)}.md`
end

-- The text of the doc `name`, nil when there's none, and writing it; both
-- fail when it's a link to elsewhere.
local function text_of(name: string): string?
	local path = M.path(name)
	notes.guard_project(path)
	return (core.file.text(path))
end

local function write(name: string, text: string)
	local path = M.path(name)
	notes.guard_project(path)
	core.file.write(path, text)
end

local function title_of(text: string, name: string): string
	return string.match(text, "^#%s+([^\n]+)") or string.match(text, "\n#%s+([^\n]+)") or name
end

export type Doc = { name: string, title: string, modified: number }

--- Every doc, the one changed last first.
function M.list(): { Doc }
	local list: { Doc } = {}
	local entries: { greed.DirEntry } = greed.fs.list(M.dir(), { hidden = true, ignored = true })
		or {}
	for _, entry in entries do
		local name = string.match(entry.name, "^(.+)%.md$")
		-- Only those the tools can name.
		if entry.dir or name == nil or named(name) ~= name then
			continue
		end
		-- One that leads elsewhere isn't a doc.
		local fine, text = pcall(text_of, name)
		local stat = greed.fs.stat(M.path(name))
		if fine and text then
			table.insert(list, {
				name = name,
				title = title_of(text, name),
				modified = if stat then stat.modified or 0 else 0,
			})
		end
	end
	table.sort(list, function(a: Doc, b: Doc)
		if a.modified ~= b.modified then
			return a.modified > b.modified
		end
		return a.name < b.name
	end)
	return list
end

--- A short fingerprint of `text`, for telling whether it changed.
function M.version(text: string): string
	return string.sub(greed.hash.sha256(text), 1, 16)
end

local function read(name: string): string
	local text = text_of(name)
	if text == nil then
		error(`no doc called {name}`, 0)
	end
	return text
end

local object = agent.schema.object

-- What a call of doc_write names its doc; some models send an empty name
-- for none.
local function wanted(args: { [string]: any }): any
	return if args.name == nil or args.name == "" then args.title else args.name
end

-- Docs are the agent's to write, in notes you see and can change.
local function always(): boolean
	return true
end

agent.tool({
	name = "doc_write",
	kind = "edit",
	allowed = always,
	group = "plan",
	description = "Write a doc for the user to read: a comparison, a write-up, a report, anything "
		.. "longer than an answer should be, or that they asked for as a doc. It's Markdown in the "
		.. "project's notes (project:docs/NAME), shown as a card in your chat that opens it, in the "
		.. "editor and on their phone, so don't repeat it in your answer. Headings, lists, tables, "
		.. "quotes and code show well; no HTML. To replace one, give the name and version you got; "
		.. "if the user changed it since, it fails and nothing is written. For small changes use "
		.. "doc_edit",
	input = object({
		title = { type = "string", description = "Its title, shown on the card" },
		text = { type = "string", description = "The whole doc, without its title" },
		name = {
			type = "string",
			description = "The doc to replace; a new one is named by its title",
		},
		version = { type = "string", description = "The version you read, to replace one" },
	}, { "title", "text" }),
	opens = function(args)
		if type(args.title) ~= "string" then
			return nil
		end
		return { path = M.path(wanted(args)), title = args.title }
	end,
	run = function(args)
		local name = named(wanted(args))
		local current = text_of(name)
		if current and M.version(current) ~= args.version then
			error(
				if args.version
					then `the user changed {name} since you read it: read it again with doc_read, keep their changes`
					else `there's a doc called {name} already: give the version doc_read gives to replace it, or another name`,
				0
			)
		end
		local body = core.text.trim(args.text)
		-- One that has its title already keeps it once.
		if string.match(body, "^#%s+([^\n]+)") ~= args.title then
			body = `# {args.title}\n\n{body}`
		end
		write(name, body .. "\n")
		return { name = name, version = M.version(read(name)) }
	end,
})

agent.tool({
	name = "doc_edit",
	kind = "edit",
	allowed = always,
	group = "plan",
	description = "Change parts of a doc you or another agent wrote with doc_write: each old_text, "
		.. "found exactly once, becomes new_text. Returns its new version",
	input = object({
		name = { type = "string" },
		edits = {
			type = "array",
			items = object(
				{ old_text = { type = "string" }, new_text = { type = "string" } },
				{ "old_text", "new_text" }
			),
		},
	}, { "name", "edits" }),
	opens = function(args)
		if type(args.name) ~= "string" then
			return nil
		end
		local fine, text = pcall(text_of, args.name)
		return if fine and text
			then { path = M.path(args.name), title = title_of(text, args.name) }
			else nil
	end,
	run = function(args)
		local text = agent.apply_edits(read(args.name), args.edits, "the doc")
		write(args.name, text)
		return { name = named(args.name), version = M.version(read(args.name)) }
	end,
})

agent.tool({
	name = "doc_read",
	group = "plan",
	description = "A doc in the project's notes (project:docs/...) as the user has it, with the "
		.. "version to give doc_write; without a name, the docs there are, newest first",
	input = object({ name = { type = "string" } }),
	run = function(args)
		if args.name == nil then
			return greed.json.array(M.list())
		end
		local text = read(args.name)
		return { name = named(args.name), text = text, version = M.version(text) }
	end,
})

-- For the web page, through the hub.

agent.method("doc/list", function(request): { [string]: any }
	agent.conversations.yours(request)
	return { docs = greed.json.array(M.list()) }
end)

agent.method("doc/read", function(request): { [string]: any }
	agent.conversations.yours(request)
	local name = named((request.params or {}).name)
	local text = read(name)
	local cut = #text > M.MOST
	if cut then
		-- Whole lines.
		text = string.match(string.sub(text, 1, M.MOST), "^(.*)\n") or ""
	end
	return {
		name = name,
		title = title_of(text, name),
		text = text,
		cut = cut,
	}
end)

greed.command({
	name = "agent-docs",
	doc = "Pick a doc an agent wrote for you in this project to open it",
	run = function()
		local items = {}
		for _, doc in M.list() do
			table.insert(items, { label = doc.title, value = M.path(doc.name) })
		end
		if #items == 0 then
			greed.echo("no docs yet: ask an agent to write one")
			return
		end
		picker.pick("Docs from agents", items, function(item)
			greed.open(item.value)
		end)
	end,
})

return M
