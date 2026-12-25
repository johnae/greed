-- Tools for agents: the guide to ui blocks, showing one in a float or a
-- pane, checking one, and saving one as a command and a key (which asks).

local greed = require("@greed")
local agent = require("@agent")
local core = require("@core")

local object = agent.schema.object

--- What the tools need from the plugin.
export type Ui = {
	open: (source: string, opts: any) -> any,
	check: (source: string) -> { string },
	asks: (source: string, origin: string) -> { { text: string, shown: string } },
	save: (name: string, source: string, opts: any) -> (string?, string?),
	saved: () -> { string },
	saved_keys: (key: string) -> string,
	saved_dir: () -> string?,
	troubles: (shown: any) -> { string },
	reads: (shown: any) -> { string },
}

-- How long showing a block waits for its data to read, to say how it went.
local READ_WAIT = 3000

-- The block an agent showed last, for ui_problems, and its text, which
-- ui_show's edits change and ui_save saves when given none.
local last: any = nil
local last_source: string? = nil

-- The source a ui_show or ui_save means: `source` as given, or the one
-- shown last with `edits` made.
local function source_from(args: any): string
	local source = args.source or last_source
	if source == nil then
		error("no block shown yet: give its source", 0)
	end
	-- A fence around the whole block, as in an answer, isn't part of it.
	source = string.match(source, "^%s*```ui%s*\n(.-)\n?```%s*$") or source
	if args.edits then
		return agent.apply_edits(
			source,
			args.edits,
			if args.source then "the source" else "the block"
		)
	end
	return source
end

-- What a call of ui_save saves and what the block would still ask about,
-- by the call's arguments: what's saved and let run is what you were shown,
-- whatever is shown meanwhile. `told` once the question said so.
type Saving = { source: string, asks: { { text: string, shown: string } }, told: boolean }
local savings: { [any]: Saving } = setmetatable({}, { __mode = "k" }) :: any

local function saving(ui: Ui, args: any): Saving
	local known = savings[args]
	if known == nil then
		local source = source_from(args)
		local fresh: Saving = { source = source, asks = ui.asks(source, "agent"), told = false }
		savings[args], known = fresh, fresh
	end
	return known
end

-- What a yes to an agent saving the block `name` covers: changing it more in
-- that session, with ui_save or in its file. What it would run still asks,
-- when it's saved or when it's opened.
local function covered(name: string): string
	return `the ui block {name}`
end

-- The saved block whose file is at `path`, if one's is.
local function saved_at(ui: Ui, path: string): string?
	local dir = ui.saved_dir()
	if dir == nil then
		return nil
	end
	local start = core.project.clean(dir) .. "/"
	if string.sub(path, 1, #start) ~= start then
		return nil
	end
	return (string.match(string.sub(path, #start + 1), "^(%w[%w%-]*)%.ui%.luau$"))
end

-- `a` and then what of `b` isn't in it.
local function merged(a: { string }, b: { string }): { string }
	local out = table.clone(a)
	for _, p in b do
		if not table.find(out, p) then
			table.insert(out, p)
		end
	end
	return out
end

-- What's wrong as a list, and what to do about what waits for Allow.
local function listed(found: { string }): string
	local text = "- " .. table.concat(found, "\n- ")
	for _, p in found do
		if string.find(p, "waits for the user to press Allow", 1, true) then
			return text .. "\nOnce they've pressed it, ui_problems says whether it read."
		end
	end
	return text
end

-- `fine` or `but` and what's wrong with `shown`, then what its data read.
local function report(ui: Ui, shown: any, found: { string }, fine: string, but: string): string
	local text = if #found == 0 then fine else but .. listed(found)
	local reads = ui.reads(shown)
	if #reads > 0 then
		text ..= "\n\nWhat it read:\n" .. table.concat(reads, "\n")
	end
	return text
end

-- Where Greed's docs are, as installed with it.
local function docs(): string?
	local dir = greed.plugin.dirs().ui
	local runtime = dir and string.match(dir, "^(.*)/[^/]+/[^/]+$")
	return runtime and `{runtime}/docs`
end

-- For agents, before the guide: what makes a block come up fast without
-- the user answering questions on the way, and where a whole one is.
local function advice(folder: string): string
	return [[
The user waits while you work: show something soon and fix it from what
you hear, rather than checking every command first.

1. Start from the recipe below closest to what they asked for, or for a
   terminal-style tool from ]] .. folder .. [[/examples/kube.ui.luau (pages,
   sorting, marking, editing). Adapt it; don't start from nothing.
2. Read commands as they print. Plain `jj log` (its `AT` is "@" on the
   working copy), `jj bookmark list`, `git status`, `kubectl get pods`,
   `docker ps` and `ps` are tables as they are, their rows the changes,
   pods and processes Greed knows, with those things' actions:
   `Data({ id = "log", command = "jj log" })`. No templates,
   no jq. Don't learn a tool's format or template flags: run it plain, show
   the block, and see what ui_show says each Data read. Only when that's
   one column, name its fields with `columns = "A,B"` (`sep =` when they're
   split by something other than spaces).
3. Show what a command prints as it is with `Output`, and give it its
   language for colours: `Output({ id = "d", language = "diff", command =
   "jj diff --git -r @rev" })`. yaml, json and the rest work the same.
   To change text that's already there (a commit's description, a
   resource's yaml), use `Edit`: it opens with what's there, and
   leaving it as it was changes nothing. `ask()` is for short new values.
4. Write commands from what you know of the CLI. Look something up only
   when you don't know it, one plain command a call (`jj help -k
   templates`), without `&&`, `echo` or redirections, so auto mode sees it
   only looks. Never try out commands that change things; `confirm =` and
   Allow are for that.
5. Show it with ui_show, which says what's wrong (mistakes, and commands
   that failed and why) and what each Data read: its columns and first
   rows. A command that only looks runs at once; others ask the user
   once, with Allow (one Allow all for the block); after that ui_problems
   says the same. Fix it with ui_show's edits (only the lines that change,
   never the whole block again) until nothing's wrong and the columns are
   what you meant, then ui_save it, without its source, when they like it.
   When a tool's reading commands keep waiting for Allow, offer to add
   them to the user's config with `require("@core").risk.safe_when`
   (permissions.md shows how), so they run unasked from then on.

When a block can't do something they asked for, tell them what's missing
and do the rest. Don't change Greed or write a plugin for it unless they
ask. What this page says about how actions run and when values are read
is how it works; you don't need to read Greed's code to check it.

]]
end

return function(ui: Ui)
	agent.group(
		"ui",
		"Live interfaces (ui blocks) for what the user looks at and acts on: terminal-style tools over a CLI, API or database (tables you act on with keys, pages, streaming output, commands to run or edit), dashboards, forms and charts; in your answer, a float or a pane, saved as a command and a key. Quicker than a plugin for any of these"
	)

	agent.tool({
		name = "ui_guide",
		group = "ui",
		description = "How to write a ui block (a small Luau script): recipes to start from, a whole terminal-style tool "
			.. "to adapt, and its elements, actions and data sources. Read it before "
			.. "writing one; a ```ui fence in your answer then shows live",
		run = function()
			local folder = docs()
			local text = folder and greed.fs.read(`{folder}/ui-blocks.md`)
			if folder == nil or text == nil then
				return "the guide isn't installed with this Greed"
			end
			return advice(folder) .. text
		end,
	})

	agent.tool({
		name = "ui_show",
		group = "ui",
		description = "Show a ui block to the user in a float (or a pane beside theirs, where=pane). "
			.. "Waits a moment for its data to read, then gives what's wrong, if anything: "
			.. "mistakes, commands that failed and why, what waits for the user's Allow. "
			.. "To fix the block you showed, give only edits, not its whole source again",
		input = object({
			source = { type = "string", description = "The block's text, as in a ```ui fence" },
			edits = {
				type = "array",
				description = "Changes to the block shown last (or to source): each old_text, "
					.. "found exactly once, becomes new_text",
				items = object(
					{ old_text = { type = "string" }, new_text = { type = "string" } },
					{ "old_text", "new_text" }
				),
			},
			title = { type = "string" },
			where = { type = "string", enum = { "float", "pane" } },
		}),
		run = function(args)
			local source = source_from(args)
			local problems = ui.check(source)
			-- Fixed by edits alone, it shows as before.
			local before = if args.source == nil and last then last.opts else {}
			local opts = {
				title = args.title or before.title,
				where = args.where or before.where,
				origin = "agent",
			}
			local shown = ui.open(source, opts)
			shown.opts = opts
			last, last_source = shown, source
			-- Its data starts reading at the first drawing; wait for what's let run.
			local waited = 0
			repeat
				greed.sleep(100)
				waited += 100
				local busy = false
				for _, r in shown.inst.readings do
					if r.status == "reading" then
						busy = true
						break
					end
				end
			until not busy or waited >= READ_WAIT
			local found = merged(problems, ui.troubles(shown))
			return report(ui, shown, found, "shown", "shown, but:\n")
		end,
	})

	agent.tool({
		name = "ui_problems",
		group = "ui",
		description = "What's wrong with the ui block you showed last, as it runs now: mistakes, "
			.. "data whose command failed and why, output that failed, what still waits for the "
			.. "user's Allow. Use it once they've pressed Allow, or when they say it's broken",
		run = function()
			if last == nil or last.inst.gone then
				return "no block of yours is showing"
			end
			return report(ui, last, ui.troubles(last), "nothing wrong: every Data read", "")
		end,
	})

	agent.tool({
		name = "ui_check",
		group = "ui",
		description = "The mistakes in a ui block, without showing it: what can't be read, unknown elements and data sources, code that fails",
		input = object({ source = { type = "string" } }, { "source" }),
		run = function(args)
			local problems = ui.check(args.source)
			return if #problems == 0 then "no mistakes" else "- " .. table.concat(problems, "\n- ")
		end,
	})

	agent.covers_file(function(path): string?
		local name = saved_at(ui, path)
		return if name then covered(name) else nil
	end)

	agent.tool({
		name = "ui_save",
		group = "ui",
		kind = "edit",
		description = "Save a ui block so the user can open it again, in any session: as the command "
			.. ':ui-NAME, and on the key given under space U (key="o" is space U o)',
		input = object({
			name = { type = "string", description = "Letters, digits and dashes" },
			source = {
				type = "string",
				description = "The block's text; without it, the block you showed last",
			},
			title = { type = "string" },
			key = { type = "string", description = "A key after space U, like o" },
			where = { type = "string", enum = { "float", "pane" } },
		}, { "name" }),
		preview = function(args)
			local given: string? = args.key
			local key = if given then ` on space {ui.saved_keys(given)}` else ""
			local s = saving(ui, args)
			local runs = ""
			if #s.asks > 0 then
				local lines = {}
				for _, asked in s.asks do
					table.insert(lines, asked.shown)
				end
				runs = `It may run these from then on without asking:\n\n\`\`\`sh\n{table.concat(
					lines,
					"\n"
				)}\n\`\`\`\n\n`
			end
			return `Save a ui block as :ui-{args.name}{key}.\n\n{runs}\`\`\`ui\n{s.source}\n\`\`\``
		end,
		covers = function(args): string?
			return if type(args.name) == "string" then covered(args.name) else nil
		end,
		-- Letting it run something is yours to say, whatever you allowed
		-- agents or auto mode.
		danger = function(args): string?
			local s = saving(ui, args)
			if #s.asks == 0 then
				return nil
			end
			s.told = true
			return `lets it run {if #s.asks == 1 then "a command" else `{#s.asks} commands`} from then on`
		end,
		run = function(args)
			local s = saving(ui, args)
			local allow: { string } = {}
			if s.told then
				for _, asked in s.asks do
					table.insert(allow, asked.text)
				end
			end
			local path, why = ui.save(args.name, s.source, {
				allow = allow,
				title = args.title,
				key = args.key,
				where = args.where,
				from = "agent",
			})
			if path == nil then
				error(why, 0)
			end
			local key = if args.key then `, and space {ui.saved_keys(args.key)}` else ""
			return `saved as {path}: :ui-{args.name} opens it{key}`
		end,
	})
end
