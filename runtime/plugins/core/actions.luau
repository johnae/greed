-- Actions on things, like Emacs's Embark: finders say what's at the cursor
-- (a file path, a link, a symbol, a problem, a change, the selected text)
-- and every kind of thing has actions. The picker plugin's `act` (`space .`,
-- `alt-.` in the vscode style) lists the actions for what's under the cursor, and
-- `alt-.` in a picker for the current item, so the same verbs work wherever
-- a thing shows up.
--
-- Plugins add both:
--
--     local actions = require("@core").actions
--     actions.finder({ name = "ticket", find = function(view, range)
--         ... return { { kind = "ticket", label = "ABC-12", value = "ABC-12" } }
--     end })
--     actions.action({ kind = "ticket", name = "open", run = function(target)
--         ... end })
--
-- A plugin's finders and actions go when it does.

local greed = require("@greed")
local registry = require("./registry")
local span = require("./text").span

local M = {}

--- A thing to act on: what kind it is ("file", "link", "symbol", ...), how
--- to show it, and the value actions get. `from` and `to` are where it is
--- in the buffer, for things found there; one that names itself as an
--- object (objects.luau) gives its `id`, and the `buffer` it's in.
--- Things of a kind with the same `group` were found together, like the
--- rows a selection covers, and are acted on together.
export type Target = {
	kind: string,
	label: string,
	value: any,
	id: string?,
	buffer: greed.Buffer?,
	from: number?,
	to: number?,
	group: string?,
}

--- Says what's at `range` (the primary selection) in `view`; nil or {}
--- for nothing. `plugin`, once the plugin it came from, is ignored.
export type Finder = {
	name: string,
	plugin: string?,
	find: (view: greed.View, range: greed.Range) -> { Target }?,
}

--- Something an action asks for before it runs, like a reply's text. One
--- that's `optional` is never asked of you: the action does without it.
--- The prompt starts with what `start` gives for the target, like the name a
--- file has now.
export type Field = {
	name: string,
	doc: string,
	optional: boolean?,
	start: ((target: Target) -> string?)?,
}

--- What an action was given for its `asks`, by name.
export type Given = { [string]: string }

--- `plugin`, once the plugin it came from, is ignored. `run` may give back
--- what it made to look at, as an object id: a shell action its block.
--- One that only looks (`history` itself) is `quiet`: it isn't kept.
--- One that destroys or stops something (`delete`, `kill`) is `danger`:
--- it asks first, saying what it will do (`says`, the command it runs) and
--- warning where one is due (`warns`, "in PRODUCTION (prod-eu)").
--- One that decides for you (answering an agent's question) is `yours`:
--- an agent can't run it. One that needs to know something `asks` for it:
--- you're asked in a prompt, an agent gives it with the call. One that,
--- given that, says or does something as you (`sends`) asks you first when
--- an agent runs it. One that takes anything, like a command, says what it
--- `does` with that in place of its name and the target's, and why it's
--- `risky`, which makes that one `danger`.
export type Action = {
	kind: string,
	name: string,
	doc: string?,
	plugin: string?,
	quiet: boolean?,
	danger: boolean?,
	yours: boolean?,
	asks: { Field }?,
	sends: ((target: Target, given: Given) -> boolean)?,
	does: ((target: Target, given: Given) -> string?)?,
	risky: ((target: Target, given: Given) -> string?)?,
	says: ((target: Target) -> string?)?,
	warns: ((target: Target) -> string?)?,
	--- The whole of what it will do to `target`, over several lines if
	--- need be, for asking first: a message it sends, say.
	shows: ((target: Target) -> string?)?,
	--- Whether it's offered for `target`, for an action that suits only
	--- some things of its kind: every one of them without.
	offers: ((target: Target) -> boolean)?,
	--- `given` is a `Given`, `any` so what has no `asks` can be run without.
	run: (target: Target, given: any) -> ...any,
}

--- An action done: on what (its id when it has one, its kind and label),
--- which action, by whom ("you", "agent"), when (milliseconds since 1970)
--- and what it made, as an object id.
export type Done = {
	id: string?,
	kind: string,
	label: string,
	action: string,
	by: string,
	at: number,
	made: string?,
}

local finders: { Finder } = {}
local actions: { Action } = {}
-- What was done, oldest first; only so many are kept.
local done: { Done } = {}
local KEEP = 500

--- Adds a finder, replacing one by the same name.
function M.finder(finder: Finder)
	greed.plugin.cleanup(registry.put(finders, finder, function(other: Finder)
		return other.name == finder.name
	end))
end

--- Adds an action for things of `kind`, replacing one by the same name.
function M.action(action: Action)
	greed.plugin.cleanup(registry.put(actions, action, function(other: Action)
		return other.kind == action.kind and other.name == action.name
	end))
end

--- Adds an action for things of `kind` that runs `command`, for the many
--- actions that are a command acting on what's under the cursor. A fifth
--- argument, once the plugin's name, is ignored.
function M.command(kind: string, name: string, command: string, doc: string, _plugin: string?)
	M.action({
		kind = kind,
		name = name,
		doc = doc,
		run = function()
			greed.run(command)
		end,
	})
end

-- The name of what enter does to things of each kind.
local defaults: { [string]: string } = {}

--- Makes action `name` what enter does to things of `kind`, wherever they
--- show (a shell block, the inspector), until the plugin that said so goes.
function M.set_default(kind: string, name: string)
	greed.plugin.cleanup(registry.set(defaults, kind, name))
end

--- What enter does to `target`: its kind's default action, when it has
--- one that suits it.
function M.default_for(target: Target): Action?
	local first = M.for_kind(target.kind, target)[1]
	return if first
			and first.kind == target.kind
			and first.name == defaults[target.kind]
		then first
		else nil
end

--- The actions for things of `kind`: its default first (`set_default`),
--- then the rest in the order they were added, then those for every kind
--- (an action of kind "*"). Given `target`, only those its `offers` says
--- suit it.
function M.for_kind(kind: string, target: Target?): { Action }
	local out = {}
	for _, wanted in { kind, "*" } do
		for _, action in actions do
			local offers = action.offers
			if action.kind == wanted and (target == nil or offers == nil or offers(target)) then
				local first = action.kind == kind and action.name == defaults[kind]
				table.insert(out, if first then 1 else #out + 1, action)
			end
		end
	end
	-- Commands that act on one thing of this kind are its actions too.
	for _, command in greed.commands() do
		local takes = false
		local others_optional = true
		for _, arg in command.args do
			if arg.type == "object" and arg.kind == kind and not takes then
				takes = true
			elseif not arg.optional then
				others_optional = false
			end
		end
		local named = false
		for _, action in out do
			named = named or action.name == command.name
		end
		if takes and others_optional and not named then
			table.insert(out, {
				kind = kind,
				name = command.name,
				doc = command.doc,
				run = function(target: Target, _given: Given)
					local key = if target.id
						then string.sub(target.id, #kind + 2)
						else tostring(target.value)
					greed.run(command.name, { args = { key } })
				end,
			})
		end
	end
	return out
end

-- Runs `action` on `target` for `by`, keeping it in the history.
local function run_one(action: Action, target: Target, by: string?, given: Given)
	if action.quiet then
		action.run(target, given)
		return
	end
	local id = target.id
	if id == nil and (type(target.value) == "string" or type(target.value) == "number") then
		id = `{target.kind}:{target.value}`
	end
	local entry: Done = {
		id = id,
		kind = target.kind,
		label = target.label,
		action = action.name,
		by = by or "you",
		at = greed.now(),
	}
	table.insert(done, entry)
	if #done > KEEP then
		table.remove(done, 1)
	end
	local made = action.run(target, given)
	if type(made) == "string" then
		entry.made = made
	end
end

-- What `f`, one of an action's fields that says something, says about `target`
-- and what it was `given`, or nil when it says nothing or fails.
local function asked(f: any, target: Target, given: Given?): string?
	if f == nil then
		return nil
	end
	local ok, said = pcall(f, target, given or {})
	return if ok then said else nil
end

-- As questions.luau has it.
export type Question = {
	title: string,
	why: string?,
	warning: string?,
	shows: string?,
	language: string?,
	notice: string?,
	only_here: boolean?,
	choices: { { name: string, key: string, refuses: boolean? } },
}
type Ask = (question: Question, what: string) -> number?

-- What asks you about an agent's actions; without it they're refused.
local ask: Ask? = nil

--- Has `asks` ask you whether an agent may run an action that destroys or
--- stops something: questions.luau, which needs this module itself.
function M.asks_with(asks: Ask)
	ask = asks
end

local function add(list: { string }, said: string?)
	if said then
		table.insert(list, said)
	end
end

-- What `action` does to `target` with what it's `given`, in a few words.
local function does(action: Action, target: Target, given: Given): string
	return asked(action.does, target, given) or `{action.name} {target.label}`
end

-- What asks you whether an agent may run `action` on the one of `targets`
-- at `i`, each with what comes after it, so you can allow or refuse the
-- rest at once. What it's `given` shows too, and `why`, the agent's reason.
local function question(
	action: Action,
	targets: { Target },
	i: number,
	given: Given,
	why: string?
): Question
	local target = targets[i]
	local rest = #targets - i
	local parts: { string } = {}
	add(parts, asked(action.shows, target))
	local fields: { Field } = action.asks or {}
	for _, field in fields do
		if given[field.name] then
			table.insert(parts, `{field.name}:\n{given[field.name]}`)
		end
	end
	if why then
		table.insert(parts, `Why: {why}`)
	end
	local warnings: { string } = {}
	add(warnings, asked(action.warns, target))
	add(warnings, asked(action.risky, target, given))
	if rest > 0 then
		local after: { string } = { "After this:" }
		for n = i + 1, #targets do
			local other = targets[n]
			local says, warning = asked(action.says, other), asked(action.warns, other)
			table.insert(after, `{action.name} {other.label}{if says then `   {says}` else ""}`)
			add(after, asked(action.shows, other))
			if warning then
				table.insert(warnings, `{other.label}: {warning}`)
			end
		end
		table.insert(parts, table.concat(after, "\n"))
	end
	return {
		title = `An agent asks to {does(action, target, given)}{if #targets > 1
			then ` ({i} of {#targets})`
			else ""}`,
		why = asked(action.says, target) or (if why then action.doc else nil),
		warning = if #warnings > 0 then table.concat(warnings, "; ") else nil,
		shows = if #parts > 0 then table.concat(parts, "\n\n") else nil,
		choices = if rest == 0
			then {
				{ key = "y", name = "Allow" },
				{ key = "n", name = "Deny", refuses = true },
			}
			else {
				{ key = "y", name = "Allow" },
				{ key = "n", name = "Not this one" },
				{ key = "a", name = `Allow it and the {rest} after` },
				{
					key = "d",
					name = if i == 1 then "Deny them all" else "Deny the rest",
					refuses = true,
				},
			},
	}
end

-- Asks you whether an agent may run `action` on `targets`, one after
-- another (`question`). Gives back those you allowed.
local function allowed(action: Action, targets: { Target }, given: Given): { Target }
	local out: { Target } = {}
	if ask == nil then
		return out
	end
	for i, target in targets do
		local picked = ask(question(action, targets, i, given), `{action.name} {target.label}`)
		if picked == nil then
			-- Taken back: its agent stopped, so not even those allowed run.
			return {}
		elseif picked == 1 then
			table.insert(out, target)
		elseif picked == 3 then
			return table.move(targets, i, #targets, #out + 1, out)
		elseif picked ~= 2 then
			return out
		end
	end
	return out
end

--- Asks before `action`, one that destroys or stops something, runs on
--- `targets` for `by`: one of yours with a y/n, several, or one that
--- `shows` more than a line holds, in a review listing what each will do.
--- An agent's, also one that `sends`, are questions you can answer from
--- anywhere (questions.luau), showing what it was `given`. Gives back
--- those it may run on.
function M.confirm(action: Action, targets: { Target }, by: string?, given: Given?): { Target }
	if by == "agent" then
		return allowed(action, targets, given or {})
	elseif #targets == 1 and action.shows == nil then
		local target = targets[1]
		local warning = asked(action.warns, target)
		greed.echo(`{action.name} {target.label}{if warning then " - " .. warning else ""}? y/n`)
		local yes = greed.next_key() == "y"
		greed.echo("")
		return if yes then targets else {}
	end
	local items = {}
	for _, target in targets do
		table.insert(items, {
			label = `{action.name}  {target.label}`,
			says = asked(action.says, target),
			warning = asked(action.warns, target),
			shows = asked(action.shows, target),
		})
	end
	local ticked = require("./review").ask(`{action.name} {#targets}`, items) or {}
	local out = {}
	for i, target in targets do
		if ticked[i] then
			table.insert(out, target)
		end
	end
	return out
end

-- What `action` needs to run on `target`, from what `given` has: you're
-- asked for the rest, unless it's optional, and nil says you gave up; an
-- agent that left something out, or gave what it doesn't ask for, gets an
-- error.
local function filled(action: Action, target: Target?, by: string?, given: Given?): Given?
	local out: Given = {}
	local fields: { Field } = action.asks or {}
	local left: { [string]: string? } = if given then table.clone(given) :: any else {}
	for _, field in fields do
		local value: string? = left[field.name]
		left[field.name] = nil
		if value == nil and not field.optional then
			if by == "agent" then
				error(`{action.name} needs {field.name}: {field.doc}`, 0)
			end
			local start = if target then asked(field.start, target) else nil
			value = require("./prompt").ask(field.doc, start)
			if value == nil or value == "" then
				return nil
			end
		end
		if value == "" then
			error(`{action.name}'s {field.name} is empty`, 0)
		elseif value then
			out[field.name] = value
		end
	end
	local extra = next(left)
	if extra ~= nil then
		error(`{action.name} takes no {extra}`, 0)
	end
	return out
end

-- Whether you're asked for something that starts from the target, like a
-- new name, which is then each target's own.
local function asks_each(action: Action, given: Given?): boolean
	local fields: { Field } = action.asks or {}
	for _, field in fields do
		if field.start and not field.optional and (given == nil or given[field.name] == nil) then
			return true
		end
	end
	return false
end

-- An error when `action` is only yours to run.
local function not_an_agents(action: Action)
	if action.yours then
		error(`only the user can {action.name}: an agent can't decide that for them`, 0)
	end
end

--- What asks you about an agent's suggestion, and for showing it among
--- others: what it `does` in a few words, what it says it will do (`says`, the
--- command it runs), all it would do (`detail`), the part of that which isn't
--- what it's given (`about`: who a mail goes to), and whether it destroys
--- or stops something (`danger`).
export type Suggestion = Question & {
	does: string,
	says: string?,
	detail: string?,
	about: string?,
	danger: boolean?,
}

--- What asks you whether an agent may run `action` on `target` with
--- `given`, as it suggests for the reason `why`. An error when the action is
--- only yours, or `given` isn't what it asks for.
function M.suggestion(action: Action, target: Target, given: Given?, why: string?): Suggestion
	not_an_agents(action)
	local with = filled(action, target, "agent", given) :: Given
	local asks: any = question(action, { target }, 1, with, why)
	asks.does = (string.gsub(does(action, target, with), "%s+", " "))
	asks.says = asked(action.says, target)
	local all = question(action, { target }, 1, with).shows
	-- A text or a command by itself needs no "text:" over it.
	local only = next(with)
	local plain = (only == "text" or only == "command") and next(with, only) == nil
	asks.detail = if all and plain then (string.gsub(all, "^%l+:\n", "")) else all
	asks.about = asked(action.shows, target)
	asks.danger = action.danger or asked(action.risky, target, with) ~= nil
	return asks
end

--- Asks you `suggested` (from `suggestion`, here or in another session);
--- whether you said yes.
function M.agreed(suggested: Question): boolean
	return ask ~= nil and ask(suggested, suggested.title) == 1
end

--- Runs `action` on `target` with `given` for an agent, without asking: you
--- said yes to its `suggestion`.
function M.run_agreed(action: Action, target: Target, given: Given?)
	not_an_agents(action)
	run_one(action, target, "agent", filled(action, target, "agent", given) :: Given)
end

--- Runs `action` on each of `targets` for `by` ("you" by default, "agent"
--- for an agent's), keeping each in the history of what was done. One
--- that destroys or stops something asks first (`confirm`), unless you
--- chose it already where it was shown (`confirmed`, as from another
--- machine); so does one an agent runs that `sends`. `before`, if given,
--- runs before each, as to put the cursor on it. `given` is what the
--- action asks for; you're asked for what's missing, for each target when
--- it starts from what the target has. Gives back those it ran on.
function M.run_all(
	action: Action,
	targets: { Target },
	by: string?,
	before: ((target: Target) -> ())?,
	confirmed: boolean?,
	given: Given?
): { Target }
	local agents = by == "agent"
	if agents then
		not_an_agents(action)
	end
	if not agents and #targets > 1 and asks_each(action, given) then
		local ran: { Target } = {}
		for _, target in targets do
			local one = M.run_all(action, { target }, by, before, confirmed, given)
			table.move(one, 1, #one, #ran + 1, ran)
		end
		return ran
	end
	local with = filled(action, targets[1], by, given)
	if with == nil then
		return {}
	end
	local asks = action.danger and not (confirmed and not agents)
	if agents and action.sends then
		for _, target in targets do
			asks = asks or action.sends(target, with)
		end
	end
	local chosen: { Target } = if asks then M.confirm(action, targets, by, with) else targets
	for _, target in chosen do
		if before then
			before(target)
		end
		run_one(action, target, by, with)
	end
	return chosen
end

--- Runs `action` on `target` for `by`, as `run_all` does on one; whether
--- it ran.
function M.run(action: Action, target: Target, by: string?, given: Given?): boolean
	return #M.run_all(action, { target }, by, nil, nil, given) > 0
end

--- Runs `target`'s default action (`default_for`) for `by`; whether it had
--- one.
function M.run_default(target: Target, by: string?): boolean
	local action = M.default_for(target)
	if action == nil then
		return false
	end
	M.run(action, target, by)
	return true
end

--- What was done to the thing with `id`, newest first; with no `id`,
--- everything done.
function M.history(id: string?): { Done }
	local out: { Done } = {}
	for i = #done, 1, -1 do
		if id == nil or done[i].id == id then
			table.insert(out, table.clone(done[i]))
		end
	end
	return out
end

--- What's at the primary selection in `view`, by every finder, each thing
--- once.
function M.at(view: greed.View): { Target }
	local selection = view:selection()
	local range = selection.ranges[selection.primary]
	local out: { Target } = {}
	local seen: { [string]: boolean } = {}
	for _, finder in finders do
		local ok, found = pcall(finder.find, view, range)
		if ok and found then
			for _, target in found do
				local key = target.id or `{target.kind}\0{target.label}`
				if not seen[key] then
					seen[key] = true
					table.insert(out, target)
				end
			end
		end
	end
	return out
end

-- The finders and actions core knows about: files named in the text,
-- buttons, and the selected text.

-- The path-like word around `pos`: letters, digits and . _ - / ~.
local function path_at(buffer: greed.Buffer, pos: number): (number?, number?)
	local line = buffer:line_of(pos)
	local start, stop = buffer:line_start(line), buffer:line_end(line)
	local text = buffer:slice(start, stop)
	local at = pos - start + 1
	local init = 1
	while true do
		local from, to = string.find(text, "[%w%._%-/~]+", init)
		if from == nil or to == nil then
			return nil, nil
		end
		if from <= at and at <= to + 1 then
			return start + from - 1, start + to
		end
		init = to + 1
	end
end

M.finder({
	name = "file",
	find = function(view, range)
		local buffer = view:buffer()
		local from, to = path_at(buffer, range.head)
		if from == nil or to == nil then
			return nil
		end
		local path = buffer:slice(from, to)
		-- Relative to the file's folder, then to the folder the editor started in.
		local own = buffer:path()
		local candidates = { require("./project").expand(path) }
		if own and string.sub(path, 1, 1) ~= "/" then
			table.insert(candidates, 1, (string.match(own, "^(.*)/") or ".") .. "/" .. path)
		end
		for _, candidate in candidates do
			local stat = greed.fs.stat(candidate)
			if stat then
				return {
					{
						kind = if stat.kind == "dir" then "folder" else "file",
						label = path,
						value = candidate,
						from = from,
						to = to,
					},
				}
			end
		end
		return nil
	end,
})

M.action({
	kind = "file",
	name = "open",
	doc = "Open it here",
	run = function(target)
		require("./file").open(target.value)
	end,
})

M.action({
	kind = "file",
	name = "open-outside",
	doc = "Open it with the program your system opens it with (never a program itself)",
	run = function(target)
		require("./file").open_outside(target.value)
	end,
})

for _, kind in { "file", "folder" } do
	M.action({
		kind = kind,
		name = "copy-path",
		doc = "Copy its full path",
		run = function(target)
			greed.clipboard.set(target.value)
			greed.echo(`copied {target.value}`)
		end,
	})
	M.action({
		kind = kind,
		name = "rename",
		doc = "Rename or move it: a name alone keeps it in its folder; open files go along",
		asks = {
			{
				name = "name",
				doc = "rename to",
				start = function(target: Target): string?
					return string.match(target.value, "[^/]*$")
				end,
			},
		},
		says = function(target)
			return `rename {target.value}`
		end,
		-- It can move anything anywhere: an agent's asks you every time.
		sends = function()
			return true
		end,
		run = function(target, given)
			local path: string = target.value
			local folder = string.match(path, "^(.*)/[^/]*$") or "."
			local name: string = given.name
			if `{folder}/{name}` == path then
				return
			end
			local project = require("./project")
			local to = if string.find(name, "/", 1, true)
				then project.resolve(name)
				else `{folder}/{name}`
			require("./file").rename(path, to)
			greed.echo(`renamed to {project.short(to)}`)
		end,
	})
	M.action({
		kind = kind,
		name = "delete",
		doc = "Delete it, after you say yes",
		danger = true,
		says = function(target)
			return `delete {target.value}{if kind == "folder" then " and what's in it" else ""}`
		end,
		run = function(target)
			require("./file").remove(target.value)
			greed.echo(`deleted {require("./project").short(target.value)}`)
		end,
	})
end

M.finder({
	name = "button",
	find = function(view, range)
		local found = {}
		for _, button in require("./buttons").at(view:buffer(), range.head) do
			table.insert(found, { kind = "button", label = button.text, value = button.action })
		end
		return found
	end,
})

M.action({
	kind = "button",
	name = "press",
	doc = "Press it, as enter or a click does",
	run = function(target)
		greed.run(target.value)
	end,
})

M.finder({
	name = "selection",
	find = function(view, range)
		local from, to = span(range)
		-- A selection of one character is a cursor in the Helix style.
		local buffer = view:buffer()
		if to <= buffer:next_char(from) then
			return nil
		end
		local text = buffer:slice(from, to)
		local label = string.gsub(string.sub(text, 1, 40), "\n", " ")
		return { { kind = "text", label = label, value = text, from = from, to = to } }
	end,
})

M.command("text", "search", "search-selection", "Search for it")
M.command("text", "copy", "copy", "Copy it")
M.command("text", "comment", "toggle-comment", "Comment or uncomment its lines")
M.command("text", "pipe", "pipe", "Pipe it through a command")

return M
