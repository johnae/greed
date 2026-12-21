-- Languages, batteries included: which files are in which language, their
-- language servers and how they're commented and indented. The table is in
-- languages.luau. A server only starts if it's installed, so nothing needs
-- setting up; `:health` shows what's found and what's missing.
--
-- Change an entry from your config. Fields you give replace those fields:
--
--     local languages = require("@languages")
--     languages.set("python", { servers = { { "pylsp" } } })
--     languages.set("odin", { extensions = { "odin" }, servers = { { "ols" } } })

local greed = require("@greed")
local defaults = require("@self/languages")
local core = require("@core")
local comment, indent = core.comment, core.indent
local query_files = require("@self/query_files")
local grammars = require("@self/grammars")

export type Language = defaults.Language

local languages: { [string]: Language } = {}

-- Has `name` use the grammar `language` names, if that one's here.
local function share(name: string, language: Language)
	local other = language.grammar
	if other and other ~= name and table.find(greed.grammars(), other) then
		greed.syntax.share_grammar(name, other)
	end
end

-- Tells the editor about a language's files.
local function apply(name: string, language: Language)
	share(name, language)
	greed.filetype(name, { extensions = language.extensions, names = language.names })
	comment.set(name, language.comment)
	core.pairs.set(name, language.pairs)
	indent.set(name, {
		unit = if language.indent then string.rep(" ", language.indent) else "\t",
		openers = language.indent_after,
		closers = language.outdent_before,
		tab_width = language.tab_width,
	})
end

-- The servers each language had set beside its main one, by name, so those
-- left out when it's set again stop being set.
local beside_of: { [string]: { string } } = {}

-- A language's main server's commands, and the servers beside it.
local function split(language: Language): ({ { string } }, { defaults.Server })
	local commands: { { string } }, beside: { defaults.Server } = {}, {}
	local servers: { defaults.Server } = language.servers or {}
	for _, entry in servers do
		if entry.name then
			table.insert(beside, entry)
		else
			local command: { string } = {}
			for i = 1, #entry do
				table.insert(command, entry[i])
			end
			table.insert(commands, command)
		end
	end
	return commands, beside
end

-- Tells the editor about a language's servers.
local function apply_servers(name: string, language: Language)
	local commands, beside = split(language)
	if #commands > 0 then
		greed.lsp.server({
			language = name,
			commands = commands,
			root_markers = language.roots,
			reads_only = language.reads_only,
			settings = language.settings,
			init_options = language.init_options,
		})
	else
		greed.lsp.remove(name, "")
	end
	local named: { string } = {}
	for _, server in beside do
		local called = server.name :: string
		table.insert(named, called)
		greed.lsp.server({
			language = name,
			name = called,
			command = server.command,
			commands = server.commands,
			when = server.when,
			only = server.only,
			except = server.except,
			root_markers = language.roots,
			reads_only = server.reads_only,
			settings = server.settings,
			folder_setting = server.folder_setting,
			init_options = server.init_options,
		})
	end
	local before: { string } = beside_of[name] or {}
	for _, old in before do
		if not table.find(named, old) then
			greed.lsp.remove(name, old)
		end
	end
	beside_of[name] = named
end

-- Who set each language's fields, by language and field: the plugin, or
-- nil for this one and your config.
local set_by: { [string]: { [string]: string } } = {}

-- A copy of `value`, tables inside it too, and an array still one when
-- marked as one (`greed.json.array`).
local function copy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local out = {}
	for k, v in value do
		out[k] = copy(v)
	end
	return if greed.json.is_array(value) then greed.json.array(out) else out
end

local M = {}

--- Language `name`, or nil if Greed doesn't know it. A copy: change it with
--- `set`.
function M.get(name: string): Language?
	return copy(languages[name])
end

--- Changes language `name`, or adds it: each field given replaces that field.
--- What runs a program, its servers and formatter, runs within the limit of
--- the plugin that set it, so it can do no more than that plugin may.
function M.set(name: string, changes: Language)
	local by = greed.plugin.caller()
	local language: Language = table.clone(languages[name] or {} :: Language)
	for key, value in changes :: { [string]: any } do
		(language :: { [string]: any })[key] = copy(value)
	end
	-- Any of what its servers start with, so a config setting only their
	-- settings reaches them too.
	if
		changes.servers ~= nil
		or changes.roots ~= nil
		or changes.settings ~= nil
		or changes.init_options ~= nil
		or changes.reads_only ~= nil
	then
		greed.plugin.within(by, apply_servers, name, language)
	end
	languages[name] = language
	local fields = set_by[name] or {}
	set_by[name] = fields
	for key in changes :: { [string]: any } do
		fields[key] = by
	end
	apply(name, language)
end

--- The plugin that set `field` of language `name`, nil for Greed's own and
--- your config: what runs from it runs within that plugin's limit.
function M.set_by(name: string, field: string): string?
	local fields = set_by[name]
	return fields and fields[field]
end

--- Every language's name, sorted.
function M.list(): { string }
	local names = {}
	for name in languages do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

for name, language in defaults do
	M.set(name, language)
end

-- Queries from files in every plugin and the config folder, read again
-- when plugins come and go.
local own = greed.plugin.dirs().languages

--- Reads the query files again and sets the queries, showing and returning
--- any problems (a query its grammar can't compile), one line each.
function M.load_queries(): { string }
	local problems = query_files.load(own)
	for _, problem in problems do
		greed.echo(problem)
	end
	return problems
end

M.load_queries()
greed.on("plugin.loaded", function(event)
	if event.dir and event.name ~= "languages" and greed.fs.list(`{event.dir}/queries`) then
		M.load_queries()
	end
end)
greed.on("plugin.unloaded", function()
	M.load_queries()
end)

-- Grammars downloaded when a file in their language opens -------------------

M.grammars = grammars

-- The grammar `language` is highlighted with: its own, or the one it
-- names.
local function grammar_of(language: string): string
	local known = languages[language]
	return known and known.grammar or language
end

--- Sets up the grammar for `language` if Greed knows where to get one,
--- downloading it the first time, or the one it uses of another
--- language. Returns whether it has one now. Any plugin may ask for one
--- of the grammars Greed lists, downloaded from where it says and checked
--- against its sha256; others need the asking plugin's own capabilities.
function M.ensure_grammar(language: string): boolean
	local grammar = grammar_of(language)
	local function setup(): boolean
		if not grammars.ensure(grammar, query_files.provides) then
			return false
		end
		local known = languages[language]
		if known then
			share(language, known)
		end
		return true
	end
	if grammars.listed(grammar) then
		return greed.vouch(setup)
	end
	return setup()
end

greed.on("buffer.opened", function(event: greed.BufferChanged)
	local language = event.buffer:language()
	if language and grammars.sources[grammar_of(language)] then
		local ok, err = pcall(M.ensure_grammar, language)
		if not ok then
			greed.echo(tostring(err))
		end
	end
end)

greed.command({
	name = "language",
	doc = "Set this buffer's language, for its highlighting, indent and language server; "
		.. "with none, say which it has",
	args = { { name = "language", doc = "e.g. markdown", complete = "language" } },
	run = function(ctx)
		local name = ctx.args[1]
		if name == nil then
			greed.echo(`{ctx.buffer:title()} is {ctx.buffer:language() or "in no language"}`)
			return
		end
		if languages[name] == nil then
			error(`there's no language called {name}; tab after :language lists them`, 0)
		end
		ctx.buffer:set_language(name)
		indent.apply_tab_width(ctx.buffer)
		greed.echo(`{ctx.buffer:title()} is {name} now`)
	end,
})

require("@cmdline").completer("language", function()
	local items = {}
	for _, name in M.list() do
		table.insert(items, { text = name })
	end
	return items
end)

greed.command({
	name = "grammar-fetch",
	doc = "Download a grammar Greed knows where to get, ahead of opening a file in it",
	args = { { name = "language", doc = "e.g. ruby" } },
	run = function(ctx)
		local language = ctx.args[1] or ctx.buffer:language()
		if language == nil or grammars.sources[grammar_of(language)] == nil then
			error(`Greed doesn't know where to get a grammar for {language or "this buffer"}`, 0)
		end
		if M.ensure_grammar(language) then
			greed.echo(`the {language} grammar is ready`)
		end
	end,
})

-- `:health` --------------------------------------------------------------

-- How many lines of what a server printed `:health` shows.
local SAID = 3

-- Adds the last `SAID` of `said` to `lines`, set in under their server.
local function add_said(lines: { string }, said: { string })
	for i = math.max(1, #said - SAID + 1), #said do
		table.insert(lines, `              {said[i]}`)
	end
end

--- The lines `:health` ends with: each running server, its program (and
--- name, for one beside a language's main one) and the folder it runs in,
--- one per project, with what one still starting printed last; then the
--- `failed` servers given up on, with what they said.
function M.running_report(servers: { greed.LspServer }, failed: { greed.LspFailure }): { string }
	local lines = if #servers == 0
		then { "", "No language servers running" }
		else { "", "Running language servers:" }
	for _, server in servers do
		local program = server.command[1] or "?"
		if server.name ~= server.language then
			program = `{server.name}: {program}`
		end
		local state = if server.ready then "" else " (starting)"
		table.insert(
			lines,
			string.format("%-12s%s in %s%s", server.language, program, server.root, state)
		)
		if not server.ready then
			add_said(lines, server.stderr)
		end
	end
	if #failed > 0 then
		table.insert(lines, "")
		table.insert(lines, "Given up on, until :lsp-restart:")
	end
	for _, server in failed do
		local name = if server.name ~= server.language then `{server.name} ` else ""
		table.insert(lines, string.format("%-12s%sin %s", server.language, name, server.root))
		add_said(lines, server.said)
	end
	return lines
end

-- One line per language: its grammar, then each server, found or missing;
-- then the servers running.
local function health_report(): (string, { greed.Mark })
	local have = {}
	for _, name in greed.grammars() do
		have[name] = true
	end
	local lines: { string }, marks: { greed.Mark } = {}, {}
	local pos = 0
	local function add(text: string, style: string?)
		if style then
			table.insert(marks, { from = pos, to = pos + #text, style = style })
		end
		pos += #text
		return text
	end
	local names = M.list()
	local width = 0
	for _, name in names do
		width = math.max(width, #name)
	end
	for _, name in names do
		local language = languages[name]
		local line = add(name .. string.rep(" ", width + 2 - #name))
		if have[name] then
			line ..= add("highlighting  ")
		elseif grammars.sources[grammar_of(name)] then
			line ..= add("downloads     ")
		else
			line ..= add("no grammar    ", "ui.health.missing")
		end
		local commands, beside = split(language)
		if #commands == 0 and #beside == 0 then
			line ..= add("no server set", "ui.health.missing")
		end
		-- The main server's commands, then those beside it, by name.
		local shown = 0
		local function program(command: { string }, label: string?)
			if command[1] == nil then
				return
			end
			local found = greed.which(command[1]) ~= nil
			if shown > 0 then
				line ..= add(", ")
			end
			shown += 1
			line ..= add(
				label or command[1],
				if found then "ui.health.found" else "ui.health.missing"
			)
		end
		for _, command in commands do
			program(command)
		end
		for _, server in beside do
			local command: { string }? = server.command
			if command == nil and server.commands then
				command = server.commands[1]
			end
			if command then
				program(command, `{command[1]} ({server.name})`)
			end
		end
		table.insert(lines, line)
		pos += 1
	end
	for _, line in M.running_report(greed.lsp.running(), greed.lsp.failures()) do
		table.insert(lines, add(line))
		pos += 1
	end
	return table.concat(lines, "\n"), marks
end

greed.command({
	name = "health",
	doc = "Show each language's highlighting and servers, and which are installed",
	run = function()
		local text, marks = health_report()
		core.floats.show_text(
			"Health: found servers in green",
			text,
			{ kind = "health", marks = marks, height = "80%" }
		)
	end,
})

return M
