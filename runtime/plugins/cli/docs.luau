-- Reference pages as Markdown, from the editor as it runs: every loaded
-- plugin with its commands, keys and options, every option, and the Luau
-- API and its events from the type definitions. `greed reference DIR`
-- writes them; the website builds its reference from them, and with your
-- own config loaded they describe your setup too.

local effects = require("@core").effects
local greed = require("@greed")
local theme = require("@theme")

local M = {}

-- `text` fit for a Markdown table cell.
local function cell(text: string): string
	return (string.gsub(string.gsub(text, "\n", " "), "|", "\\|"))
end

-- An option's value as you'd write it in Luau.
local function literal(value: greed.OptionValue): string
	return if type(value) == "string" then string.format("%q", value) else tostring(value)
end

-- A keymap layer's mode part in words: a mode ("vim"), a role in every
-- style ("role:command"), one style's role ("vim:command") or the leader.
-- nil for a buffer kind alone.
local function mode_words(name: string): string?
	local before, after = string.match(name, "^([^:]+):(.+)$")
	if name == "leader" then
		return "after the leader"
	elseif before == "role" then
		return `every style's {after} mode`
	elseif before == "kind" then
		return nil
	elseif before then
		return `{before}'s {after} mode`
	end
	return name
end

-- Where a key is bound, from the keymap layers it's in: each a mode, a
-- buffer kind ("kind:tree"), both, or "global". E.g. "helix, vim; in tree
-- buffers".
local function where(layers: { string }): string
	local modes: { string } = {}
	local kinds: { string } = {}
	for _, layer in layers do
		local first = string.match(layer, "^(%S+)")
		local mode = if first then mode_words(first) else nil
		local kind = string.match(layer, "kind:(%S+)")
		if mode and not table.find(modes, mode) then
			table.insert(modes, mode)
		end
		if kind and not table.find(kinds, kind) then
			table.insert(kinds, kind)
		end
	end
	local text = table.concat(modes, ", ")
	if #kinds > 0 then
		text ..= `{if text == "" then "" else "; "}in {table.concat(kinds, ", ")} buffers`
	end
	return text
end

-- The keys that run `command` and where, keys bound in the same places
-- together, e.g. "`ctrl-n`, `down` (insert, vim-insert)".
local function keys_for(command: string): string
	local order: { string } = {}
	local layers: { [string]: { string } } = {}
	for _, binding in greed.keymap.find(command) do
		if layers[binding.keys] == nil then
			layers[binding.keys] = {}
			table.insert(order, binding.keys)
		end
		table.insert(layers[binding.keys], binding.layer)
	end
	local places: { string } = {}
	local keys_in: { [string]: { string } } = {}
	for _, keys in order do
		local place = where(layers[keys])
		if keys_in[place] == nil then
			keys_in[place] = {}
			table.insert(places, place)
		end
		table.insert(keys_in[place], `\`{keys}\``)
	end
	local parts = {}
	for _, place in places do
		table.insert(parts, `{table.concat(keys_in[place], ", ")} ({place})`)
	end
	return table.concat(parts, ", ")
end

-- Lines as Markdown: runs of indented lines (key lists, code) become code
-- blocks, Luau when they look like it.
local function prose(lines: { string }): string
	local out = {}
	local i = 1
	while i <= #lines do
		if string.match(lines[i], "^  ") then
			local run = {}
			while
				i <= #lines
				and (
					string.match(lines[i], "^  ")
					or lines[i] == "" and string.match(lines[i + 1] or "", "^  ")
				)
			do
				table.insert(run, lines[i])
				i += 1
			end
			local code = table.concat(run, "\n")
			local luau = string.find(code, "require(", 1, true)
				or string.find(code, "greed.", 1, true)
			table.insert(out, `\`\`\`{if luau then "luau" else "text"}\n{code}\n\`\`\``)
		else
			table.insert(out, lines[i])
			i += 1
		end
	end
	return table.concat(out, "\n")
end

-- The comment at the top of a plugin's entry file, as Markdown.
local function header(dir: string): string?
	local source = greed.fs.read(`{dir}/init.luau`)
	if source == nil then
		return nil
	end
	local lines = {}
	for line in string.gmatch(source .. "\n", "(.-)\n") do
		local text = string.match(line, "^%-%- ?(.*)$")
		if text == nil then
			break
		end
		table.insert(lines, text)
	end
	return if #lines > 0 then prose(lines) else nil
end

-- The `requires` list in a plugin's plugin.toml.
local function requires(dir: string): { string }
	local manifest = greed.fs.read(`{dir}/plugin.toml`) or ""
	local list = string.match(manifest, "requires%s*=%s*(%b[])")
	local names = {}
	for name in string.gmatch(list or "", '"([^"]+)"') do
		table.insert(names, name)
	end
	return names
end

--- The page of loaded plugins: what each does, its commands and keys, and
--- its options.
function M.plugins(): string
	local commands: { [string]: { greed.CommandInfo } } = {}
	for _, command in greed.commands() do
		commands[command.owner] = commands[command.owner] or {}
		table.insert(commands[command.owner], command)
	end
	local options: { [string]: { greed.OptionInfo } } = {}
	for _, option in greed.option.list() do
		options[option.owner] = options[option.owner] or {}
		table.insert(options[option.owner], option)
	end
	local dirs = greed.plugin.dirs()
	local out = {
		"# Plugins",
		"",
		"Everything you see in Greed comes from these plugins, each a folder of Luau you can read, change or replace. Unload one with `greed.plugin.unload(name)` in your config.",
	}
	for _, name in greed.plugin.list() do
		local dir = dirs[name]
		if dir == nil then
			continue
		end
		table.insert(out, `\n## {name}\n`)
		local about = header(dir)
		if about then
			table.insert(out, about .. "\n")
		end
		local needs = requires(dir)
		if #needs > 0 then
			table.insert(out, `Uses: {table.concat(needs, ", ")}.\n`)
		end
		local mine: { greed.CommandInfo } = commands[name] or {}
		table.sort(mine, function(a: greed.CommandInfo, b: greed.CommandInfo)
			return a.name < b.name
		end)
		if #mine > 0 then
			table.insert(out, "| Command | Keys | What it does |\n|---|---|---|")
			for _, command in mine do
				table.insert(
					out,
					`| \`{command.name}\` | {cell(keys_for(command.name))} | {cell(command.doc)} |`
				)
			end
			table.insert(out, "")
		end
		if options[name] then
			table.insert(out, "| Option | Default | What it does |\n|---|---|---|")
			for _, option in options[name] do
				table.insert(
					out,
					`| \`{option.name}\` | \`{cell(literal(option.default))}\` | {cell(option.doc)} |`
				)
			end
			table.insert(out, "")
		end
	end
	return table.concat(out, "\n") .. "\n"
end

-- A set of names, for the areas below.
local function set(names: { string }): { [string]: boolean }
	local out = {}
	for _, name in names do
		out[name] = true
	end
	return out
end

type Area = {
	title: string,
	about: string,
	names: { [string]: boolean }?,
	owners: { [string]: boolean }?,
}

-- The options page's sections, in order: an option goes in the first that
-- names it or its plugin, and those of no area under "Other plugins".
local AREAS: { Area } = {
	{
		title = "How it looks",
		about = "What you see: lines and frames, the status and tab lines, effects, and the window's fonts.",
		names = set({
			"bufferline",
			"color-swatches",
			"diagnostic-messages",
			"effects",
			"effects-changes",
			"effects-dim",
			"effects-focus",
			"effects-jumps",
			"gui-font",
			"gui-font-prose",
			"gui-font-size",
			"gui-smooth-scroll",
			"indent-guides",
			"line-numbers",
			"markdown-look",
			"markup-reveal",
			"pane-focus",
			"pane-header",
			"rulers",
			"scene-drawing",
			"statusline-caps",
			"statusline-mode",
			"statusline-pills",
			"tree-icons",
			"vcs-signs",
		}),
	},
	{
		title = "Files, projects and sessions",
		about = "Saving and reloading, trusting a project, and what happens to a session when you quit.",
		names = set({
			"auto-reload",
			"auto-save",
			"auto-save-delay",
			"link-opener",
			"on-quit",
			"on-quit-remote",
			"project-trust",
			"session-idle-hours",
			"ssh-agent-confirm",
			"ssh-agent-confirm-hosts",
			"trash",
			"undo-files",
			"watch-interval",
		}),
		owners = set({
			"folders",
			"git-plugins",
			"hub",
			"languages",
			"restore",
			"service",
			"setup",
		}),
	},
	{
		title = "Panes and layout",
		about = "The drawer, panes and floats.",
		names = set({ "drawer" }),
		owners = set({ "panes" }),
	},
	{
		title = "Editing",
		about = "Keys, searching, indenting, completion and formatting.",
		owners = set({
			"core",
			"lsp",
			"format",
			"snippets",
			"cmdline",
			"flash",
			"todo-comments",
			"guides",
		}),
	},
	{
		title = "Agents",
		about = "Agents in Greed and over MCP, the models they use, and web research.",
		owners = set({ "acp", "agent", "models", "assist", "pipe" }),
	},
	{
		title = "The shell and terminals",
		about = "The Greed shell, terminals, and what shows in their blocks.",
		owners = set({
			"shell",
			"terminal",
			"blocks",
			"chart",
			"board",
			"data",
			"prometheus",
			"scene",
			"slides",
		}),
	},
	{
		title = "Chat, mail and notes",
		about = "Chat, mail, Hoard's notes and todos, and agents in Matrix rooms.",
		owners = set({ "chat", "mail", "notes", "hoard", "remote" }),
	},
}

-- The area `option` goes in, if any.
local function area_of(option: greed.OptionInfo): Area?
	for _, area in AREAS do
		local names, owners = area.names, area.owners
		if (names and names[option.name]) or (owners and owners[option.owner]) then
			return area
		end
	end
	return nil
end

--- The page of every option, with its default and the plugin it's from,
--- by area.
function M.options(): string
	local out = {
		"# Options",
		"",
		'Set any of these in your `init.luau`, e.g. `require("@greed").option.set("motion-hints", true)`, or while the editor runs with `:set motion-hints true`. `space h o` describes one: its value, default and what set it.',
	}
	local by_area: { [Area]: { greed.OptionInfo } } = {}
	local others: { greed.OptionInfo } = {}
	for _, option in greed.option.list() do
		local area = area_of(option)
		if area then
			by_area[area] = by_area[area] or {}
			table.insert(by_area[area], option)
		else
			table.insert(others, option)
		end
	end
	local function section(title: string, about: string, options: { greed.OptionInfo }?)
		if options == nil or #options == 0 then
			return
		end
		table.insert(out, "")
		table.insert(out, `## {title}`)
		table.insert(out, "")
		table.insert(out, about)
		table.insert(out, "")
		table.insert(out, "| Option | Default | Plugin | What it does |")
		table.insert(out, "|---|---|---|---|")
		for _, option in options do
			table.insert(
				out,
				`| \`{option.name}\` | \`{cell(literal(option.default))}\` | {option.owner} | {cell(
					option.doc
				)} |`
			)
		end
	end
	for _, area in AREAS do
		section(area.title, area.about, by_area[area])
	end
	section("Other plugins", "Options of the other plugins loaded, yours included.", others)
	return table.concat(out, "\n") .. "\n"
end

type Field = { text: string, doc: { string } }
type Type = { name: string, doc: { string }, fields: { Field }, text: string? }

-- The types in a Luau type definition file, in order, each with its doc
-- comment and its fields'.
local function parse_types(source: string): { Type }
	local types: { Type } = {}
	local doc: { string } = {}
	local current: Type? = nil
	local field: Field? = nil
	for line in string.gmatch(source .. "\n", "(.-)\n") do
		local block = current
		if block then
			if line == "}" then
				current, field = nil, nil
			elseif string.match(line, "^\t%-%-%-") then
				table.insert(doc, string.match(line, "^\t%-%-%- ?(.*)$") :: string)
			elseif string.match(line, "^\t[%w_%[]") then
				field = { text = string.sub(line, 2), doc = doc }
				table.insert(block.fields, field :: Field)
				doc = {}
			elseif field and string.match(line, "^\t[\t%)]") then
				field.text ..= "\n" .. string.sub(line, 2)
			end
			continue
		end
		local name = string.match(line, "^export type ([%w_]+)")
		if name then
			local new: Type = { name = name, doc = doc, fields = {} }
			if not string.match(line, "{$") then
				new.text = string.match(line, "^export type (.*)$")
			end
			table.insert(types, new)
			current, doc = if new.text then nil else new, {}
		elseif string.match(line, "^%-%-%-") then
			table.insert(doc, string.match(line, "^%-%-%- ?(.*)$") :: string)
		elseif line == "" then
			doc = {}
		end
	end
	return types
end

--- The page of the Luau API, `require("@greed")`, from its type
--- definitions in `source`: the module first, then every type it uses.
function M.api(source: string): string
	local types = parse_types(source)
	local known: { [string]: boolean } = {}
	for _, t in types do
		known[t.name] = true
	end
	for i, t in types do
		if t.name == "Greed" then
			table.insert(types, 1, table.remove(types, i) :: Type)
			break
		end
	end
	local out = {
		"# Luau API",
		"",
		'What plugins and your config get from `require("@greed")`: the module first, then the types it hands out. Positions are 0-based byte offsets and lines are 0-based, as language servers count them.',
	}
	for _, t in types do
		table.insert(out, `\n## \`{t.name}\`\n`)
		if #t.doc > 0 then
			table.insert(out, table.concat(t.doc, "\n") .. "\n")
		end
		if t.text then
			table.insert(out, `\`\`\`luau\n{t.text}\n\`\`\``)
		end
		for _, f in t.fields do
			local text = string.gsub(f.text, ",$", "")
			local name = string.match(text, "^([%w_]+)")
			table.insert(out, `\n### \`{name or text}\`\n\n\`\`\`luau\n{text}\n\`\`\``)
			if #f.doc > 0 then
				table.insert(out, "\n" .. table.concat(f.doc, "\n"))
			end
			local refers = string.match(text, ": (%u[%w_]*)%??$")
			if refers and known[refers] then
				table.insert(out, `\nSee [\`{refers}\`](#{string.lower(refers)}).`)
			end
		end
	end
	return table.concat(out, "\n") .. "\n"
end

--- The page of events, from the type definitions in `source`: each event
--- `greed.on` takes, with the type its handler gets and that type's fields.
function M.events(source: string): string
	local by_name: { [string]: Type } = {}
	for _, t in parse_types(source) do
		by_name[t.name] = t
	end
	local out = {
		"# Events",
		"",
		"What `greed.on(event, handler)` hands each handler. Give the handler's parameter the type named here, as in `function(event: greed.BufferChanged)`, and the type checker catches a misspelled field. When each event happens is in [Writing plugins](../plugins.md#events); `space h e` (`:describe-event`) shows the same in the editor.",
	}
	for line in string.gmatch(source, "[^\n]+") do
		local event, kind =
			string.match(line, '%(event: "([%w%._]+)", handler: %(event: ([%w_{}]+)%)')
		if event == nil or kind == nil then
			continue
		end
		local t = by_name[kind]
		if t == nil then
			table.insert(out, `\n## \`{event}\`\n\nIts handler gets nothing.`)
			continue
		end
		local about = if #t.doc > 0 then " " .. table.concat(t.doc, " ") else ""
		table.insert(out, `\n## \`{event}\`\n\nIts handler gets a \`greed.{kind}\`.{about}`)
		local fields = {}
		for _, f in t.fields do
			for _, doc in f.doc do
				table.insert(fields, `\t--- {doc}`)
			end
			table.insert(fields, "\t" .. (string.gsub(f.text, "\n", "\n\t")))
		end
		table.insert(out, `\n\`\`\`luau\n\{\n{table.concat(fields, "\n")}\n}\n\`\`\``)
	end
	return table.concat(out, "\n") .. "\n"
end

-- The colours a website in Greed's look needs, by the name each gets in the
-- CSS and the style it's from.
local COLORS: { { name: string, style: string, field: "fg" | "bg" } } = {
	{ name = "bg", style = "ui.text", field = "bg" },
	{ name = "text", style = "ui.text", field = "fg" },
	{ name = "raised", style = "ui.float", field = "bg" },
	{ name = "high", style = "ui.button", field = "bg" },
	{ name = "rule", style = "ui.rule", field = "fg" },
	{ name = "accent", style = "ui.statusline.tab", field = "bg" },
	{ name = "mode", style = "ui.statusline.mode", field = "bg" },
	{ name = "session", style = "ui.statusline.session", field = "bg" },
	{ name = "info", style = "diagnostic.message.info", field = "fg" },
	{ name = "warning", style = "diagnostic.message.warning", field = "fg" },
	{ name = "error", style = "diagnostic.message.error", field = "fg" },
	{ name = "comment", style = "comment", field = "fg" },
	{ name = "keyword", style = "keyword", field = "fg" },
	{ name = "string", style = "string", field = "fg" },
	{ name = "function", style = "function", field = "fg" },
	{ name = "type", style = "type", field = "fg" },
	{ name = "constant", style = "constant", field = "fg" },
}

-- Theme `name` as CSS variables, `--g-bg` and so on, for `selector`.
local function theme_css(name: string, selector: string): string
	local styles = theme.styles(name)
	local background: any = styles["ui.text"]
	local bg = effects.rgb(background.bg)
	local scheme = if bg and effects.lightness(bg) < 0.5 then "dark" else "light"
	local lines = { `{selector} \{`, `  color-scheme: {scheme};` }
	for _, color in COLORS do
		local style: any = styles[color.style]
		table.insert(lines, `  --g-{color.name}: {style[color.field]};`)
	end
	table.insert(lines, "}")
	return table.concat(lines, "\n")
end

--- The themes as CSS variables: Greed's own light one, its dark one for those
--- whose system is dark, then each of them for what has its name in
--- `data-theme`. `--g-themes` has the names. The `default` theme is left out:
--- its colours are the terminal's.
function M.css(): string
	local names = { "greed-light", "greed" }
	for _, name in theme.list() do
		if name ~= "default" and not table.find(names, name) then
			table.insert(names, name)
		end
	end
	local out = {
		"/* Written by `greed reference` from the editor's themes. */",
		`:root \{ --g-themes: "{table.concat(names, " ")}"; }`,
		theme_css("greed-light", ":root"),
		`@media (prefers-color-scheme: dark) \{\n{theme_css("greed", ":root")}\n}`,
	}
	for _, name in names do
		table.insert(out, theme_css(name, `[data-theme="{name}"]`))
	end
	return table.concat(out, "\n\n") .. "\n"
end

--- Writes the reference pages into `dir`, and the colours for a site that
--- shows them (`themes.css`), returning what it wrote.
function M.write(dir: string): { string }
	local core = greed.plugin.dirs().core
	local types = core
		and greed.fs.read((string.gsub(core, "plugins/core$", "types/greed/init.luau")))
	local pages: { [string]: string } =
		{ ["plugins.md"] = M.plugins(), ["options.md"] = M.options(), ["themes.css"] = M.css() }
	if types then
		pages["api.md"] = M.api(types)
		pages["events.md"] = M.events(types)
	end
	local written = {}
	for file, text in pages do
		local ok, err = greed.fs.write(`{dir}/{file}`, text)
		if not ok then
			error(`can't write {dir}/{file}: {err}`, 0)
		end
		table.insert(written, file)
	end
	table.sort(written)
	return written
end

return M
