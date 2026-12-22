-- Turns what a ui block's script returns (script.luau) into core.ui's
-- nodes, for the block's state. The script only says what there is: the
-- commands it names run here, once you've let them, and what it does when
-- something's pressed is a function of its own that can set `state` and
-- call the few actions it's lent (`run`, `ask`, `push`...).
--
-- State is the block's own, by name, never in the text it's drawn from:
-- the text being edited keeps what was picked. Widgets are named by their
-- `id`, else by where they are in the tree, and the name is their line's
-- value, so a cursor on one stays on it as lines come and go above.

local greed = require("@greed")
local core = require("@core")
local blocks = require("@blocks")
local data = require("@data")
local chart = require("@chart")
local terminal = require("@terminal")
local picker = require("@picker")
local languages = require("@languages")
local script = require("./script")

local ui = core.ui
local show = core.data.show

local M = {}

type Element = script.Element
type UiNode = core.UiNode
type DataTable = core.DataTable

--- A table a `Data` element read, or how reading it goes.
export type Reading = {
	key: string,
	status: "reading" | "read" | "failed" | "waiting",
	table: DataTable?,
	why: string?,
	-- Counts reads, so a timer set for an older one stops.
	round: number,
	-- The drawing that last showed it, to stop reading it again once hidden.
	drawn: number?,
}

--- A block being shown: its text, state and tables, who lent it what,
--- where its permissions are kept (`origin`, like "agent" or
--- "saved:orders"), and how to draw it again.
export type Instance = {
	id: string,
	source: string,
	state: { [string]: any },
	-- What kind each value of `state` started as: it stays that.
	kinds: { [string]: string },
	-- What its script may call and set, made once.
	names: { [string]: any },
	origin: string,
	readings: { [string]: Reading },
	redraw: () -> (),
	close: (() -> ())?,
	gone: boolean?,
	-- Drawn only to check it: nothing is read.
	dry: boolean?,
	-- What went wrong in the last drawing, for an agent to fix, and in the
	-- last action.
	problems: { string },
	failed: string?,
	-- Whether its script runs for a drawing now, when it can only say what
	-- to show.
	drawing: boolean,
	-- What its script last gave without mistakes, shown while its text is
	-- being changed.
	last: script.Result?,
	-- Counts its changes, for a view keeping parts it drew (`core.ui.keyed`).
	rev: number,
	-- Counts its drawings.
	draws: number,
	-- The keys its `Key` elements bind, as last drawn.
	keys: { BlockKey },
	-- The rows a `Table plain` drew, each named for the cursor to stay on.
	rows: { [any]: string },
	-- The rows drawn this time, by name and in order, for `rows`.
	named: { [string]: any },
	-- What rows are, when their source knows (a pod, a commit), by name.
	things: { [string]: core.DataThing },
	order: { string },
	-- The rows `mark()` marked, by name.
	marks: { [string]: boolean },
	-- What its `Run` elements run, by id, as last drawn.
	runs: { [string]: Element },
	-- The `Page`s pushed over it, the one shown last.
	stack: { { id: string, row: string? } },
	-- Where its cursors go at the next drawing: "top", or a row by name.
	place: string?,
	-- The row a key was last pressed on, by name, for `back()` to return to.
	pressed: string?,
	-- What its `Output` elements' commands printed, by id.
	streams: { [string]: Stream },
	-- Whether an `Output` it shows follows its end.
	follow: boolean,
	-- What it would run, as `blocks.approve` keeps it, as last drawn.
	wants: { string },
	-- Of those, what has to be let run first, and how it's shown.
	asks: { { text: string, shown: string } },
}

--- A command's output streaming into an `Output` element: its lines (the
--- last `limit`), and how it's going.
export type Stream = {
	key: string,
	status: "waiting" | "running" | "done",
	lines: { { text: string, err: boolean } },
	-- What came after the last line break of each output, not a line yet.
	rest: string,
	rest_err: string,
	child: greed.Child?,
	round: number,
	drawn: number?,
	ended: string?,
}

--- A key a block binds while it has focus: what it runs (`on`), whether
--- that takes the row the cursor's on, and its hint.
export type BlockKey = {
	key: string,
	label: string,
	hidden: boolean,
	on: any,
	on_row: boolean,
	-- The `Page` it's on; a key outside every page works on them too.
	page: string?,
}

type Ctx = {
	inst: Instance,
	-- The `Page` being drawn, if any.
	page: string?,
}

--- A component: an element, and the key naming it, as core.ui's nodes.
export type Component = (el: Element, ctx: Ctx, key: string) -> UiNode

local components: { [string]: Component } = {}

local next_id = 0

local names_for: (inst: Instance) -> { [string]: any }

--- A block to show: `source`, its permissions kept under `origin`, drawn
--- again by `redraw` when its state changes.
function M.instance(source: string, origin: string, redraw: () -> ()): Instance
	next_id += 1
	local inst: Instance = {
		id = `b{next_id}`,
		source = source,
		state = {},
		kinds = {},
		names = {},
		drawing = false,
		origin = origin,
		readings = {},
		redraw = redraw,
		problems = {},
		rev = 0,
		draws = 0,
		keys = {},
		rows = setmetatable({}, { __mode = "k" }) :: any,
		named = {},
		things = {},
		order = {},
		marks = {},
		runs = {},
		stack = {},
		streams = {},
		follow = false,
		wants = {},
		asks = {},
	}
	inst.names = names_for(inst)
	return inst
end

--- The name `value`, a line's value in a block, goes by for the cursor to
--- stay on it: a plain table's row by its `key=` columns.
function M.name_of(inst: Instance, value: any): string?
	return if type(value) == "table" then inst.rows[value] else nil
end

--- Goes back from the page shown to what was under it, the cursor on the
--- row it was pushed from.
function M.back(inst: Instance)
	local top = table.remove(inst.stack)
	if top then
		inst.place = top.row or "top"
		inst.redraw()
	end
end

local function problem(ctx: Ctx, text: string): UiNode
	table.insert(ctx.inst.problems, text)
	return ui.line({ ui.span(`⚠ {text}`, "error") })
end

-- An attribute's value as given, or `default`.
local function prop(el: Element, name: string, default: any?): any
	local v = el.props[name]
	return if v == nil then default else v
end

local function number_prop(el: Element, name: string, default: number?): number?
	return tonumber(el.props[name]) or default
end

local function text_prop(el: Element, name: string, default: string?): string?
	local v = el.props[name]
	return if v == nil then default else show(v)
end

-- `text`, words people read in `el`, with a word to an agent that wrote
-- `"{level}"`: only backticks put a value in.
local function words(el: Element, ctx: Ctx, text: string): string
	for word in string.gmatch(text, "{([%a_][%w_%.]*)}") do
		local bare = string.gsub(word, "^state%.", "")
		if ctx.inst.state[bare] ~= nil then
			table.insert(
				ctx.inst.problems,
				`{el.name}: "\{{word}\}" in quotes shows the braces; write \`...\{state.{bare}\}...\``
			)
		end
	end
	return text
end

local function words_prop(el: Element, name: string, ctx: Ctx, default: string?): string?
	local text = text_prop(el, name, default)
	return if text then words(el, ctx, text) else nil
end

-- `state.NAME = value`, `value` kept the kind it started as: what's typed
-- in a field is text, but a limit that began as 300 stays a number. Says
-- whether it could.
local function assign(inst: Instance, name: string, value: any): boolean
	local kind = inst.kinds[name]
	if kind == "number" and type(value) == "string" then
		local n = tonumber(value)
		if n == nil then
			return false
		end
		inst.state[name] = n
	elseif kind == "string" and type(value) == "number" then
		inst.state[name] = tostring(value)
	else
		inst.state[name] = value
	end
	return true
end

local function refresh_reading(inst: Instance, id: string?)
	for name, reading in inst.readings do
		if id == nil or id == name then
			-- A new key reads it again at the next drawing.
			reading.key = ""
		end
	end
end

local start_run: (inst: Instance, id: string) -> boolean

-- Asks for `name`'s value at the bottom of the screen, setting it as it's
-- typed so a filter narrows while you type; esc puts back what it was.
-- Waits for the answer, and says whether there was one.
local function ask_for(inst: Instance, name: string, label: string): boolean
	local before = inst.state[name]
	local done = greed.signal()
	core.prompt.open({
		title = label,
		text = if before == nil then "" else show(before),
		selected = true,
		on_change = function(text)
			assign(inst, name, text)
			inst.redraw()
		end,
		on_submit = function(text)
			local fits = assign(inst, name, text)
			if not fits then
				greed.echo(`{label}: {text} isn't a number`)
				inst.state[name] = before
			end
			done:send(fits)
		end,
		on_cancel = function()
			inst.state[name] = before
			done:send(false)
		end,
	})
	return done:wait() == true
end

local choose_for: (inst: Instance, name: string, label: string, choices: any) -> boolean
local start_edit: (inst: Instance, id: string) -> ()
local run_command: (inst: Instance, name: string, args: { string }) -> ()

-- What an action raises to end there without a mistake, as after esc.
local STOP = table.freeze({})

-- What a block's actions may call. Each fails while the script runs for a
-- drawing: only something you press does anything.
local function actions_of(inst: Instance): { [string]: (...any) -> ...any }
	return {
		push = function(id: any)
			table.insert(inst.stack, { id = show(id), row = inst.pressed })
			inst.place = "top"
		end,
		back = function()
			M.back(inst)
		end,
		ask = function(name: any, label: any, choices: any): boolean
			local n = show(name)
			local l = if label == nil then n else show(label)
			local answered = if choices == nil
				then ask_for(inst, n, l)
				else choose_for(inst, n, l, choices)
			if not answered then
				-- What comes after was for an answer.
				error(STOP)
			end
			return true
		end,
		run = function(id: any): boolean
			local ran = start_run(inst, show(id))
			if ran then
				-- What it ran on is done with.
				table.clear(inst.marks)
			end
			return ran
		end,
		edit = function(id: any)
			start_edit(inst, show(id))
		end,
		command = function(name: any, ...: any)
			local args: { string } = {}
			for _, arg in { ... } do
				table.insert(args, show(arg))
			end
			run_command(inst, show(name), args)
		end,
		sort = function(name: any, column: any)
			local n, c = show(name), show(column)
			inst.state[n] = if inst.state[n] == c then `-{c}` else c
		end,
		mark = function()
			local name = inst.pressed
			if name == nil then
				greed.echo("mark works on a row: put the cursor on one first")
				error(STOP)
			end
			inst.marks[name] = (if inst.marks[name] then nil else true) :: any
		end,
		unmark = function()
			table.clear(inst.marks)
		end,
		refresh = function(id: any)
			refresh_reading(inst, if id == nil then nil else show(id))
		end,
		close = function()
			if inst.close then
				inst.close()
			end
		end,
	}
end

-- What `inst`'s script finds by name besides the elements: `state` and
-- the actions.
names_for = function(inst: Instance): { [string]: any }
	local names: { [string]: any } = {}
	for name, act in actions_of(inst) do
		names[name] = function(...: any): ...any
			if inst.drawing then
				error(`{name}() goes in a function, like on = function() {name}(...) end`, 2)
			end
			return act(...)
		end
	end
	names.state = setmetatable({}, {
		__index = function(_, name: any): any
			return inst.state[name]
		end,
		__newindex = function(_, name: any, value: any)
			if type(name) ~= "string" then
				error("state's values have names", 2)
			end
			assign(inst, name, value)
		end,
		-- `state({ name = value })`: first values, for what has none yet, or
		-- one of another kind from before the text changed.
		__call = function(_, first: any)
			if type(first) ~= "table" then
				error("state takes first values: state({ name = value })", 2)
			end
			for name, value in first do
				local kind = type(value)
				if inst.state[name] == nil or inst.kinds[name] ~= kind then
					inst.kinds[name] = kind
					inst.state[name] = value
				end
			end
		end,
		__metatable = "state",
	})
	return names
end

-- Runs `on`, a function of the block's script, with `...`, and draws the
-- block again after. It runs as any command: it can wait, and gives way to
-- the editor when it works long.
local function act(inst: Instance, on: any, ...: any)
	if type(on) ~= "function" then
		return
	end
	inst.failed = nil
	local ok, why = pcall(on, ...)
	if not ok and why ~= STOP then
		local text = if type(why) == "string" then script.plain(why) else "it failed"
		inst.failed = text
		greed.echo(`ui: {text}`)
	end
	inst.redraw()
end

-- Sets `value` (the widget's key) on the widget spans of `node` that
-- have none, so the cursor stays on that widget as lines move.
local function named(node: UiNode, key: string): UiNode
	local lay = node.lay
	return {
		lay = function(cells: number): { core.UiLine }
			local lines = lay(cells)
			for _, line in lines do
				for _, span in line do
					if span.press and span.value == nil then
						span.value = key
					end
				end
			end
			return lines
		end,
	}
end

-- The text children of `el`, joined.
local function inner_text(el: Element): string
	local out: { string } = {}
	for _, child in el.children do
		if type(child) == "string" then
			table.insert(out, child)
		end
	end
	return table.concat(out)
end

-- `text` without the indent its lines share, nor blank lines around it, as
-- a script indents a `[[ ]]` text.
local function dedent(text: string): string
	local lines = string.split(text, "\n")
	local least: number? = nil
	for _, line in lines do
		if string.match(line, "%S") then
			local indent = #(string.match(line, "^[ \t]*") :: string)
			least = math.min(least or indent, indent)
		end
	end
	local out: { string } = {}
	for _, line in lines do
		table.insert(out, string.sub(line, (least or 0) + 1))
	end
	local joined = table.concat(out, "\n")
	return string.match(joined, "^%s*\n?(.-)%s*$") or joined
end

-- The command or query of `el`, exactly as written, or nil if it has none:
-- its `command=` or `query=`, else its text. Only text counts, so what you
-- let run is what runs.
local function body_of(el: Element): string?
	local given = el.props.command
	if given == nil then
		given = el.props.query
	end
	if given == nil then
		given = inner_text(el)
	end
	if type(given) ~= "string" then
		return nil
	end
	local body = dedent(given)
	return if body == "" then nil else body
end

local compile_children: (els: { Element | string }, slots: { string }, ctx: Ctx, path: string) -> { UiNode }

local function children(el: Element, ctx: Ctx, key: string): { UiNode }
	return compile_children(el.children, el.slots, ctx, key)
end

--- A component a plugin adds: a function of the element's attributes and
--- its children, drawn.
export type Definition = (props: { [string]: any }, children: { UiNode }) -> UiNode

--- Adds `name` as a component blocks can use, like `Pods` from the
--- kubernetes plugin. It goes when the plugin that added it does.
function M.define(name: string, def: Definition)
	local c: Component = function(el, ctx, key)
		return named(def(table.clone(el.props), children(el, ctx, key)), key)
	end
	components[name] = c
	greed.plugin.cleanup(function()
		if components[name] == c then
			components[name] = nil
		end
	end)
end

--- The components there are, by name.
function M.names(): { string }
	local out: { string } = {}
	for name in components do
		table.insert(out, name)
	end
	table.sort(out)
	return out
end

-- Options as `{ value, label, doc }`: from a list of such records, of
-- texts ("value: what it is"), or text with commas between.
local function options_of(v: any): { { value: any, label: string, doc: string? } }
	local list: any = if type(v) == "string" then string.split(v, ",") else v
	local out = {}
	if type(list) ~= "table" then
		return out
	end
	for _, o in list :: { any } do
		if type(o) == "table" then
			local value = if o.value ~= nil then o.value else o.label
			table.insert(out, { value = value, label = show(o.label or value), doc = o.doc })
		else
			local text = core.text.trim(tostring(o))
			local value, doc = string.match(text, "^([^:]+):%s*(.*)$")
			table.insert(out, { value = value or text, label = value or text, doc = doc })
		end
	end
	return out
end

-- Asks for `name`'s value from `choices` in a picker, as `Choice` takes
-- them, or what's typed when it matches none. Waits for the answer.
choose_for = function(inst: Instance, name: string, label: string, choices: any)
	local items: { picker.Item } = {}
	for _, o in options_of(choices) do
		table.insert(items, { label = o.label, detail = o.doc, value = o.value })
	end
	local typed = false
	local item = picker.choose(label, items, {
		fallback = function(text: string)
			typed = assign(inst, name, text)
		end,
	})
	if item then
		assign(inst, name, item.value)
	end
	return item ~= nil or typed
end

-- The columns of `rows`, records a script made or rows it took from a
-- `Data`: those of the table they came from, in its order, then the ones
-- the script added.
local function columns_of(rows: { any }): { core.DataColumn }
	local columns: { core.DataColumn } = {}
	local seen: { [string]: boolean } = {}
	local _, source = script.row_from(rows[1])
	if source then
		for _, column in source.columns do
			table.insert(columns, column)
			seen[column.name] = true
		end
	end
	local added: { string } = {}
	local numbers: { [string]: boolean } = {}
	for _, row in rows do
		for name, value in row do
			if type(name) == "string" and not seen[name] then
				if numbers[name] == nil then
					table.insert(added, name)
					numbers[name] = true
				end
				numbers[name] = numbers[name] and type(value) == "number"
			end
		end
	end
	table.sort(added)
	for _, name in added do
		local column: core.DataColumn = { name = name }
		if numbers[name] then
			column.kind = "number"
		end
		table.insert(columns, column)
	end
	return columns
end

-- The names in `text`, "A, B".
local function names_in(text: string?): { string }
	local out: { string } = {}
	for _, name in string.split(text or "", ",") do
		local trimmed = core.text.trim(name)
		if trimmed ~= "" then
			table.insert(out, trimmed)
		end
	end
	return out
end

-- What `v` is as a table: what a `Data` read, as the script left it, or a
-- list of records it made. `wanted` names its columns, in order.
local function table_of(v: any, wanted: string?): DataTable?
	if type(v) ~= "table" then
		return nil
	end
	local rows: { { [string]: any } } = {}
	local things: { [any]: core.DataThing } = {}
	for i = 1, table.maxn(v) do
		local row = v[i]
		if type(row) == "table" then
			table.insert(rows, row)
			local from, source = script.row_from(row)
			local thing = if from and source and source.things then source.things[from] else nil
			if thing then
				things[row] = thing
			end
		end
	end
	local read = script.table_from(v)
	local columns: { core.DataColumn } = if #rows == 0 and read
		then read.columns
		else columns_of(rows)
	if wanted then
		local known: { [string]: core.DataColumn } = {}
		for _, column in columns do
			known[column.name] = column
		end
		columns = {}
		for _, name in names_in(wanted) do
			table.insert(columns, known[name] or { name = name })
		end
	end
	return { columns = columns, rows = rows, more = read and read.more, things = things }
end

-- The columns among `names` that no row of `v` has, and what it does have,
-- said as a mistake; nil when they're all there.
local function missing(el: Element, v: any, names: { string }): string?
	local all = table_of(v, nil)
	if all == nil or #all.rows == 0 then
		return nil
	end
	local there: { string } = {}
	for _, column in all.columns do
		table.insert(there, column.name)
	end
	local gone: { string } = {}
	for _, name in names do
		if not table.find(there, name) then
			table.insert(gone, name)
		end
	end
	if #gone == 0 then
		return nil
	end
	return `{el.name}: there's no column {table.concat(gone, ", ")}; there's {table.concat(
		there,
		", "
	)}`
end

-- `every=`'s duration ("10s", "2m", a bare number of seconds), in ms.
local function every_ms(text: string?): number?
	local seconds = if text then core.time.seconds(text, 1) else nil
	return if seconds then seconds * 1000 else nil
end

-- The values `body`'s `@name`s ask for, and each as `name=value`, in
-- order, to tell when they change.
local function params_of(body: string, inst: Instance): ({ [string]: any }, { string })
	local values: { [string]: any } = {}
	local keyed: { string } = {}
	for _, name in data.sources.params(body) do
		values[name] = inst.state[name]
		table.insert(keyed, `{name}={show(values[name])}`)
	end
	return values, keyed
end

-- The attributes of a `Data` that aren't settings of its source.
local OWN = { id = true, source = true, query = true, command = true, every = true }

-- What a `Data` element asks its source: its settings, its query and the
-- values the query names (`@name`), from `state`. Then the source and its
-- settings as text, and those values as `params_of` says them.
local function ask_of(
	el: Element,
	source: string,
	inst: Instance
): (core.DataAsk, string, { string })
	local args: { [string]: string } = {}
	local names: { string } = {}
	for name, v in el.props do
		if not OWN[name] then
			args[name] = show(v)
			table.insert(names, name)
		end
	end
	table.sort(names)
	local body = body_of(el) or ""
	local values, keyed = params_of(body, inst)
	local settings: { string } = {}
	for _, name in names do
		table.insert(settings, `{name}={args[name]}`)
	end
	return {
		args = args,
		body = body,
		values = values,
		dir = greed.fs.cwd(),
		limit = tonumber(args.rows),
	},
		`{source} {table.concat(settings, " ")}`,
		keyed
end

-- Reads what `el` asks into `reading`, then again `every` ms while the
-- block shows and asks the same.
local function read_into(
	inst: Instance,
	source: string,
	ask: core.DataAsk,
	reading: Reading,
	every: number?
)
	reading.round += 1
	local round = reading.round
	greed.spawn(function()
		while true do
			-- The block's own: you let it read, whatever drew it (an agent's
			-- answer streaming in from the models plugin, say).
			local t, why = greed.vouch(core.data.read, source, ask)
			if inst.gone or reading.round ~= round then
				return
			end
			reading.status = if t then "read" else "failed"
			reading.table = t or reading.table
			reading.why = why
			inst.redraw()
			if every == nil then
				return
			end
			greed.sleep(math.max(every :: number, 250))
			if inst.gone or reading.round ~= round then
				return
			end
			-- Left out by the script now: read again when it shows.
			if reading.drawn ~= inst.draws then
				reading.key = ""
				return
			end
		end
	end)
end

-- The `▶ Allow` button over what a program would run (`body`): pressing it
-- lets `approval` run from where the block came from, then `again` says to
-- run it at the next drawing.
local function allow_button(
	inst: Instance,
	label: string,
	body: string,
	approval: string,
	key: string,
	again: () -> ()
): UiNode
	return named(
		ui.column({
			ui.button(`▶ Allow {label}`, function()
				blocks.approve(inst.origin, { approval })
				again()
				inst.redraw()
			end),
			ui.whole(body, "comment"),
		}),
		key
	)
end

-- Whether the block may run `text` (as `blocks.approve` keeps it) without
-- asking: it was let run from where the block came from, or it only
-- `looks`. What has to ask is kept, `shown` so, for the block's Allow all.
local function may_run(inst: Instance, text: string, shown: string, looks: boolean): boolean
	table.insert(inst.wants, text)
	if looks or blocks.approved(inst.origin, text) then
		return true
	end
	for _, asked in inst.asks do
		if asked.text == text then
			return false
		end
	end
	table.insert(inst.asks, { text = text, shown = shown })
	return false
end

-- One button letting all that the block asks for run, listed under it.
local function allow_all(inst: Instance): UiNode
	local texts: { string } = {}
	for _, asked in inst.asks do
		table.insert(texts, asked.text)
	end
	local rows: { UiNode } = {
		ui.button(`▶ Allow all {#texts} commands`, function()
			blocks.approve(inst.origin, texts)
			for _, reading in inst.readings do
				if reading.status == "waiting" then
					reading.key = ""
				end
			end
			for _, stream in inst.streams do
				if stream.status == "waiting" then
					stream.key = ""
				end
			end
			inst.redraw()
		end),
	}
	for _, asked in inst.asks do
		table.insert(rows, ui.whole(asked.shown, "comment"))
	end
	return named(ui.column(rows), `{inst.id}/allow-all`)
end

components.Data = function(el: Element, ctx: Ctx, key: string): UiNode
	local inst = ctx.inst
	local id = text_prop(el, "id", "") :: string
	local name = text_prop(el, "source", "") :: string
	local source = core.data.get(name)
	if source == nil then
		local there: { string } = {}
		for _, s in core.data.sources() do
			table.insert(there, s.name)
		end
		return problem(ctx, `no data source called {name}; there's {table.concat(there, ", ")}`)
	end
	if name == "command" and body_of(el) == nil then
		return problem(ctx, `{id}: Data needs command = "...", the command to read`)
	end
	local ask, label, keyed = ask_of(el, name, inst)
	-- `$name` for a value of the block reads as empty: only `@name` puts it
	-- in the command's environment. And `@name` becomes `"$name"`, which
	-- single quotes keep from the shell.
	if name == "command" then
		for word in string.gmatch(ask.body, "%$[{]?([%a_][%w_]*)") do
			if inst.state[word] ~= nil then
				return problem(
					ctx,
					`write @{word} for the block's value, not ${word}; @{word} reaches the command as "${word}"`
				)
			end
		end
		for quoted in string.gmatch(ask.body, "'([^']*)'") do
			for word in string.gmatch(quoted, "@([%a_][%w_]*)") do
				if inst.state[word] ~= nil then
					return problem(
						ctx,
						`@{word} inside single quotes stays as it is; put it outside them (awk -v {word}=@{word} '... {word} ...')`
					)
				end
			end
		end
	end
	local reading = inst.readings[id]
	if reading == nil then
		local fresh: Reading = { key = "", status = "reading", round = 0 }
		reading = fresh
		inst.readings[id] = reading
	end
	reading.drawn = inst.draws
	-- What it runs, as you let it: the source, its settings and its query.
	local approval = `{label}\n{ask.body}`
	table.insert(keyed, 1, approval)
	local what = table.concat(keyed, "\0")
	-- A shell command core.risk says only looks, like `jj log`, or a query
	-- its source says does.
	local looks = if name == "command"
		then core.risk.safe(ask.body)
		else source.looks ~= nil and source.looks(ask)
	local may = not source.runs or may_run(inst, approval, ask.body, looks)
	if reading.key ~= what and not inst.dry then
		reading.key = what
		if not may then
			reading.status = "waiting"
			reading.round += 1
		else
			reading.status = "reading"
			read_into(inst, name, ask, reading, every_ms(text_prop(el, "every")))
		end
	end
	if reading.status == "waiting" then
		return allow_button(inst, label, ask.body, approval, key, function()
			reading.key = ""
		end)
	elseif reading.status == "failed" then
		return problem(ctx, `{id}: {reading.why or "it failed"}`)
	elseif reading.status == "reading" and reading.table == nil then
		return ui.line({ ui.span(`… reading {id}`, "comment") })
	end
	return ui.column({})
end

components.Column = function(el, ctx, key)
	local gap = number_prop(el, "gap", 0) or 0
	local out: { UiNode } = {}
	for i, kid in children(el, ctx, key) do
		if i > 1 then
			for _ = 1, gap do
				table.insert(out, ui.gap())
			end
		end
		table.insert(out, kid)
	end
	return ui.column(out)
end

components.Row = function(el, ctx, key)
	local gap = number_prop(el, "gap", 2) or 2
	local fit = prop(el, "fit", false) == true
	return ui.row(children(el, ctx, key), { gap = gap, fit = fit })
end

components.Box = function(el, ctx, key)
	return ui.box(words_prop(el, "title", ctx, "") or "", ui.column(children(el, ctx, key)))
end

components.Gap = function()
	return ui.gap()
end

components.Rule = function(el, ctx)
	return ui.rule(words_prop(el, "label", ctx))
end

-- Languages whose grammar a block asked for, so it's fetched once: true
-- while it's set up or once it is, or why there's none.
local grammar_for: { [string]: true | string } = {}

-- Sets up `language`'s grammar off the draw, downloading it the first time
-- if Greed knows where to get it, then draws `inst` again. Returns why
-- there's no grammar, once that's known.
local function fetch_grammar(language: string, inst: Instance): string?
	local known = grammar_for[language]
	if typeof(known) == "string" then
		return known
	elseif known or table.find(greed.grammars(), language) then
		return nil
	end
	grammar_for[language] = true
	greed.spawn(function()
		local ok, got = pcall(languages.ensure_grammar, language)
		if not ok then
			grammar_for[language] = `its grammar didn't set up: {got}`
		elseif not got then
			grammar_for[language] = "Greed has no grammar for it, so it shows uncoloured"
		end
		inst.redraw()
	end)
	return nil
end

-- Highlights `lines` as `language` ("diff", "yaml", "rs"), all of them
-- together as one text (`core.Span.language`).
local function highlight(lines: { core.UiLine }, language: string?, ctx: Ctx)
	if language == nil or language == "" or #lines == 0 then
		return
	end
	local missing = fetch_grammar(language, ctx.inst)
	if missing then
		table.insert(ctx.inst.problems, `language="{language}": {missing}`)
	end
	for _, line in lines do
		if #line == 0 then
			table.insert(line, { text = "" })
		end
		for _, span in line do
			span.language = language
		end
	end
end

-- Styles by what they're for, as `tone=` names them.
local TONES: { [string]: string } = {
	quiet = "comment",
	dim = "shell.table.dim",
	good = "shell.table.good",
	bad = "shell.table.bad",
	warn = "shell.table.warn",
	accent = "function",
	key = "keyword",
	strong = "markup.bold",
	header = "shell.table.header",
}

-- The style `el` asks for: `style=`, a theme's name for one, else `tone=`.
-- Each can be a function of the `row` it's for.
local function style_of(el: Element, row: any?): string?
	local function given(name: string): string?
		local v = el.props[name]
		if type(v) == "function" then
			v = if row then (v :: any)(row) else nil
		end
		return if v == nil or v == "" or type(v) == "boolean" then nil else show(v)
	end
	local style = given("style")
	if style then
		return style
	end
	local tone = given("tone")
	return if tone then TONES[tone] or tone else nil
end

components.Text = function(el: Element, ctx: Ctx, _key: string): UiNode
	local text = words(el, ctx, dedent(inner_text(el)))
	local language = text_prop(el, "language")
	if language and language ~= "" then
		local lines: { core.UiLine } = {}
		for _, line in core.text.split_lines(text) do
			table.insert(lines, { ui.span(line) })
		end
		highlight(lines, language, ctx)
		return {
			lay = function(_cells: number): { core.UiLine }
				return lines
			end,
		}
	end
	local style = style_of(el)
	return if style then ui.text(text, style) else ui.markdown(text)
end

components.Heading = function(el, ctx)
	local level = math.clamp(number_prop(el, "level", 1) or 1, 1, 6)
	return ui.line({ ui.span(words(el, ctx, dedent(inner_text(el))), `markdown.heading.{level}`) })
end

components.Value = function(el, ctx)
	local v = el.props.of
	local label = words_prop(el, "label", ctx)
	local spans: { core.UiSpan } = {}
	if label then
		table.insert(spans, ui.span(`{label}: `, "comment"))
	end
	local shown = if v == nil then "…" else show(v)
	table.insert(spans, ui.span(shown, "markdown.value"))
	return ui.line(spans)
end

components.Progress = function(el, ctx)
	return ui.progress(
		words_prop(el, "label", ctx, "") or "",
		number_prop(el, "done", 0) or 0,
		number_prop(el, "of")
	)
end

components.Button = function(el, ctx, key)
	local on = el.props.on
	local press = function()
		act(ctx.inst, on)
	end
	local label = core.text.trim((string.gsub(inner_text(el), "%s+", " ")))
	return named(
		ui.button(if label == "" then words_prop(el, "label", ctx, "?") or "?" else label, press),
		key
	)
end

-- Sets `bind` to `value`, then runs the element's `on=` with it if it has
-- one, else draws the block again.
local function change(el: Element, ctx: Ctx, bind: string, value: any)
	if not assign(ctx.inst, bind, value) then
		greed.echo(`{bind}: {show(value)} isn't a number`)
	elseif el.props.on ~= nil then
		act(ctx.inst, el.props.on, value)
	else
		ctx.inst.redraw()
	end
end

components.Toggle = function(el, ctx, key)
	local bind = text_prop(el, "bind", "") or ""
	return named(
		ui.toggle(
			words_prop(el, "label", ctx, bind) or bind,
			ctx.inst.state[bind] == true,
			function(on)
				change(el, ctx, bind, on)
			end
		),
		key
	)
end

components.Field = function(el, ctx, key)
	local bind = text_prop(el, "bind", "") or ""
	local now = ctx.inst.state[bind]
	return named(
		ui.field(
			words_prop(el, "label", ctx, bind) or bind,
			if now == nil then "" else show(now),
			function(text)
				change(el, ctx, bind, text)
			end
		),
		key
	)
end

-- An option a line, ◉ for the one picked; with `columns`, down that many
-- columns side by side.
components.Choice = function(el, ctx, key)
	local bind = text_prop(el, "bind", "") or ""
	local options = options_of(prop(el, "options", {}))
	local widest = 0
	for _, o in options do
		widest = math.max(widest, core.text.width(o.label))
	end
	local lines: { UiNode } = {}
	for i, o in options do
		local picked = ctx.inst.state[bind] == o.value
		local pick = function()
			change(el, ctx, bind, o.value)
		end
		local value = `{key}/{i}`
		local spans: { core.UiSpan } = {
			{
				text = `{if picked then "◉" else "◯"} `,
				style = if picked then "markdown.chosen" else "markdown.choice",
				press = pick,
				value = value,
			},
			{
				text = o.label .. string.rep(" ", widest - core.text.width(o.label)),
				style = if picked then "markup.bold" else nil,
				press = pick,
				value = value,
			},
		}
		if o.doc and o.doc ~= "" then
			table.insert(
				spans,
				{ text = `  {o.doc}`, style = "comment", press = pick, value = value }
			)
		end
		table.insert(lines, ui.line(spans))
	end
	local columns = math.floor(number_prop(el, "columns", 1) or 1)
	if columns <= 1 then
		return ui.column(lines)
	end
	local per = math.ceil(#lines / columns)
	local cols: { UiNode } = {}
	for c = 1, columns do
		table.insert(
			cols,
			ui.column(table.move(lines, (c - 1) * per + 1, math.min(c * per, #lines), 1, {}))
		)
	end
	return ui.row(cols, { fit = true, gap = 3 })
end

-- The `Tab`s or `Step`s of `el`, and which one `bind` shows (from 1).
local function pages(el: Element, ctx: Ctx, kind: string): ({ Element }, number, string)
	local bind = text_prop(el, "bind", "") or ""
	local list: { Element } = {}
	for _, child in el.children do
		if type(child) ~= "string" and child.name == kind then
			table.insert(list, child)
		end
	end
	local current = math.clamp(tonumber(ctx.inst.state[bind]) or 1, 1, math.max(#list, 1))
	return list, current, bind
end

components.Tabs = function(el, ctx, key)
	local list, current, bind = pages(el, ctx, "Tab")
	local tabs: { core.UiTab } = {}
	for i, page in list do
		table.insert(tabs, {
			label = words_prop(page, "label", ctx, `{i}`) or `{i}`,
			current = i == current,
			press = function()
				ctx.inst.state[bind] = i
				ctx.inst.redraw()
			end,
		})
	end
	local page = list[current]
	return ui.column({
		named(ui.tabs(tabs), `{key}/tabs`),
		ui.gap(),
		ui.column(if page then children(page, ctx, `{key}/{current}`) else {}),
	})
end

components.Tab = function(_, ctx)
	return problem(ctx, "Tab goes in a Tabs")
end

components.Step = function(_, ctx)
	return problem(ctx, "Step goes in a Steps")
end

-- Steps done can be gone back to; the ones after wait for the step's own
-- button, so tab goes from a strip straight to what the step asks.
components.Steps = function(el, ctx, key)
	local list, current, bind = pages(el, ctx, "Step")
	local strip: { core.UiSpan } = {}
	for i, page in list do
		if i > 1 then
			table.insert(strip, ui.span(" ─ ", "comment"))
		end
		local label = words_prop(page, "label", ctx, `{i}`) or `{i}`
		table.insert(strip, {
			text = `{if i < current then "✓" elseif i == current then "●" else "○"} {label}`,
			style = if i == current then "markup.bold" elseif i < current then nil else "comment",
			press = if i < current
				then function()
					ctx.inst.state[bind] = i
					ctx.inst.redraw()
				end
				else nil,
			value = `{key}/step/{i}`,
		})
	end
	local page = list[current]
	return ui.column({
		ui.line(strip),
		ui.gap(),
		ui.column(if page then children(page, ctx, `{key}/{current}`) else {}),
	})
end

-- What an action pressed on `row` (if on one) works on: the marked rows in
-- the order shown, or else just `row`. It's remembered as pressed on, for
-- `mark()`, and for `back()` to return to. They're a list as a `Data`'s
-- rows are, so `rows.NAME` lists their names.
local function pressed_on(inst: Instance, row: any?): any
	local rows: { { [string]: any } } = {}
	for _, name in inst.order do
		if inst.marks[name] then
			table.insert(rows, inst.named[name])
		end
	end
	if #rows == 0 and type(row) == "table" then
		table.insert(rows, row)
	end
	local columns: { string } = {}
	for _, column in columns_of(rows) do
		table.insert(columns, column.name)
	end
	inst.pressed = M.name_of(inst, row)
	return script.list(rows, columns)
end

-- Each row of `t` named by its `key=` columns (else its place), so the
-- cursor stays on it as the table's read again and marks stay on it, in
-- the order shown, for `rows`.
local function name_rows(t: DataTable, el: Element, ctx: Ctx)
	local inst = ctx.inst
	local key_columns = names_in(text_prop(el, "key"))
	for r, row in t.rows do
		local named_by: { string } = {}
		for _, name in key_columns do
			table.insert(named_by, show(row[name]))
		end
		if #named_by == 0 then
			table.insert(named_by, tostring(r))
		end
		local name = `{inst.id}:row:{table.concat(named_by, "/")}`
		inst.rows[row] = name
		inst.named[name] = row
		local thing = if t.things then t.things[row] else nil
		if thing then
			inst.things[name] = thing
		end
		table.insert(inst.order, name)
	end
end

components.Table = function(el: Element, ctx: Ctx, key: string): UiNode
	local v = el.props.of
	local wanted = text_prop(el, "columns")
	local t: DataTable? = table_of(v, wanted)
	if t == nil then
		if v ~= nil then
			return problem(ctx, "Table: of isn't a table: give a Data or a list of records")
		end
		return ui.line({ ui.span("no rows yet", "comment") })
	end
	local why = missing(el, v, names_in(`{wanted or ""},{text_prop(el, "key", "")}`))
	if why then
		return problem(ctx, why)
	end
	local filter = text_prop(el, "filter")
	if filter and filter ~= "" then
		t = core.data.filter(t, filter)
	end
	local sort = text_prop(el, "sort")
	t = core.data.sort(t, sort)
	local limit = number_prop(el, "rows")
	if limit and #t.rows > limit then
		local cut: DataTable = {
			columns = t.columns,
			rows = table.move(t.rows, 1, limit, 1, {}),
			more = true,
			things = t.things,
		}
		t = cut
	end
	local on = el.props.open
	local open = if on ~= nil
		then function(row: { [string]: any })
			act(ctx.inst, on, row, pressed_on(ctx.inst, row))
		end
		else nil
	local inst = ctx.inst
	local plain = prop(el, "plain", false) == true
	if plain then
		name_rows(t, el, ctx)
	end
	local columns: { any } = {}
	for _, column in t.columns do
		table.insert(columns, { name = column.name, right = column.kind == "number" })
	end
	return named(
		ui.table({
			columns = columns,
			rows = t.rows,
			on_open = open,
			plain = plain,
			sort = sort,
			more = t.more,
			style = if plain
				then function(row: { [string]: any }): string?
					return style_of(el, row)
				end
				else nil,
			marked = if plain
				then function(row: { [string]: any }): boolean
					local name = inst.rows[row]
					return name ~= nil and inst.marks[name] == true
				end
				else nil,
		}),
		key
	)
end

components.Chart = function(el, ctx)
	local v = el.props.of
	local t = table_of(v)
	if t == nil or #t.rows == 0 then
		return ui.line({ ui.span("no data to chart yet", "comment") })
	end
	local words = {
		text_prop(el, "kind", "") or "",
		(string.gsub(text_prop(el, "columns", "") or "", ",", " ")),
	}
	for _, name in { "by", "over" } do
		local column = text_prop(el, name)
		if column then
			table.insert(words, `{name} {column}`)
		end
	end
	local rest = table.concat(words, " ")
	local height = number_prop(el, "height", 10) or 10
	local shown = core.data.text(t :: DataTable)
	-- Said now, for an agent to hear, rather than once it's laid out.
	local fine, wrong = chart.lines(shown :: any, rest, 80, height)
	if fine == nil then
		return problem(ctx, `Chart: {wrong or "nothing to chart"}`)
	end
	return {
		lay = function(cells: number): { core.UiLine }
			local lines, why = chart.lines(shown :: any, rest, cells, height)
			if lines == nil then
				return { { ui.span(`⚠ chart: {why or "nothing to chart"}`, "error") } }
			end
			local out: { core.UiLine } = {}
			for _, line in lines do
				table.insert(out, { { text = line.text, marks = line.marks } })
			end
			return out
		end,
	}
end

-- Text inside a line: a line break goes, with the spaces around it.
local function in_line(text: string): string
	return (string.gsub(text, "%s*\n%s*", ""))
end

components.Line = function(el, ctx)
	local base = style_of(el)
	local spans: { core.UiSpan } = {}
	for _, child in el.children do
		if type(child) == "string" then
			local text = in_line(child)
			if text ~= "" then
				table.insert(spans, ui.span(text, base))
			end
		elseif child.name == "Span" then
			table.insert(spans, ui.span(in_line(inner_text(child)), style_of(child) or base))
		else
			table.insert(ctx.inst.problems, `a Line holds text and Spans, not {child.name}`)
			table.insert(spans, ui.span(`⚠ {child.name}`, "error"))
		end
	end
	return ui.line(spans)
end

components.Span = function(el, ctx)
	return ui.line({ ui.span(in_line(inner_text(el)), style_of(el)) })
end

-- Why a block can't take `key`, if it can't: q always leads out of it,
-- and every style's leader stays open.
local function reserved(key: string): string?
	if key == "q" then
		return "q always closes the block, or goes back from a page"
	end
	for _, style in core.style.list() do
		if style.leader == key then
			return `{key} opens the leader in {style.name}`
		end
	end
	return nil
end

-- Whether a key's function takes the row it's pressed on.
local function takes_row(on: any): boolean
	local parameters = debug.info(on :: (...any) -> ...any, "a") :: any
	return parameters > 0
end

components.Key = function(el, ctx)
	local bind = text_prop(el, "bind", "") :: string
	if bind == "" then
		return problem(ctx, 'Key needs bind = "d": one key, like "d", "ctrl-d" or "/"')
	end
	local why = reserved(bind)
	if why then
		return problem(ctx, `Key can't bind {bind}: {why}`)
	end
	local on = el.props.on
	if on ~= nil and type(on) ~= "function" then
		return problem(ctx, `Key {bind}: on is a function: on = function(row) ... end`)
	end
	table.insert(ctx.inst.keys, {
		key = bind,
		label = words_prop(el, "label", ctx, "") or "",
		hidden = prop(el, "hidden") == true,
		on = on,
		on_row = on ~= nil and takes_row(on),
		page = ctx.page,
	})
	return ui.column({})
end

-- The block's keys and what they do, `<d> Describe`, down `columns`
-- columns. Laid out after the whole block is, so it sees every `Key`.
components.Keys = function(el: Element, ctx: Ctx, _key: string): UiNode
	local inst = ctx.inst
	local columns = math.max(1, math.floor(number_prop(el, "columns", 1) or 1))
	local key_style = style_of(el) or "keyword"
	return {
		lay = function(cells: number): { core.UiLine }
			local shown: { { key: string, label: string } } = {}
			for _, k in inst.keys do
				if not k.hidden and k.label ~= "" then
					table.insert(shown, { key = k.key, label = k.label })
				end
			end
			table.insert(shown, { key = "q", label = if #inst.stack > 0 then "back" else "close" })
			local per = math.ceil(#shown / columns)
			local widest: { number } = {}
			for i, k in shown do
				local c = (i - 1) // per + 1
				widest[c] = math.max(widest[c] or 0, core.text.width(k.key) + 2)
			end
			local rows: { core.UiGridRow } = {}
			for r = 1, per do
				local row: { { core.UiSpan } } = {}
				for c = 1, columns do
					local k = shown[(c - 1) * per + r]
					if k then
						local pad = widest[c] - core.text.width(k.key) - 2
						row[c] = {
							ui.span(`<{k.key}>`, key_style),
							ui.span(string.rep(" ", pad + 1) .. k.label, "comment"),
						}
					else
						row[c] = {}
					end
				end
				table.insert(rows, { cells = row })
			end
			return ui.grid(rows, { gap = 3 }).lay(cells)
		end,
	}
end

-- A `Run` or an `Edit`, kept for its action to find by id.
local function runnable(el: Element, ctx: Ctx, _key: string): UiNode
	local name = el.name
	local id = text_prop(el, "id")
	local body = body_of(el)
	if id == nil then
		local call = `{string.lower(name)}("name")`
		return problem(ctx, `{name} needs id = "name", for {call} in an action`)
	elseif body == nil then
		return problem(ctx, `{name} "{id}" needs command = "...", as text`)
	end
	ctx.inst.runs[id] = el
	-- What asks each time (`confirm=`) isn't for Allow all.
	if el.props.confirm == nil then
		if name == "Edit" then
			local text = `edit what {text_prop(el, "of", "")} prints, then {body}`
			may_run(ctx.inst, text, text, false)
		else
			may_run(ctx.inst, `run {body}`, body, core.risk.safe(body))
		end
	end
	return ui.column({})
end

components.Run = runnable
-- Like a `Run`, `edit("id")` runs it: its `of=` command prints what to
-- edit, and its `command=` is what `:w` gives the edited text to.
components.Edit = runnable

-- What a page draws is in `M.node`; where it's written, nothing.
components.Page = function()
	return ui.column({})
end

-- How many lines an `Output` keeps, unless it says `lines=`.
local OUTPUT_LINES = 5000

-- A line a program printed, as it's drawn: without colour codes or
-- carriage returns, tabs as spaces.
local function clean(text: string): string
	local plain = string.gsub(text, "\27%[[%d;?]*%a", "")
	plain = string.gsub(plain, "\r", "")
	return (string.gsub(plain, "\t", "    "))
end

-- Adds what a program printed (`err` for its errors) to `s` a line at a
-- time, keeping the last `limit` lines.
local function take(s: Stream, text: string, err: boolean, limit: number)
	local all = (if err then s.rest_err else s.rest) .. text
	local from = 1
	while true do
		local at = string.find(all, "\n", from, true)
		if at == nil then
			break
		end
		table.insert(s.lines, { text = clean(string.sub(all, from, at - 1)), err = err })
		from = at + 1
	end
	if err then
		s.rest_err = string.sub(all, from)
	else
		s.rest = string.sub(all, from)
	end
	local over = #s.lines - limit
	if over > 0 then
		s.lines = table.move(s.lines, over + 1, #s.lines, 1, {})
	end
end

local function stop_stream(s: Stream)
	s.round += 1
	local child = s.child
	if child then
		s.child = nil
		child:kill()
	end
end

-- Runs `command` into `s` from its start, drawing `inst` again as lines
-- come, until it ends or `s` is stopped.
local function stream_into(
	inst: Instance,
	s: Stream,
	command: { string },
	env: { [string]: string | false },
	limit: number
)
	stop_stream(s)
	local round = s.round
	s.lines, s.rest, s.rest_err, s.ended = {}, "", "", nil
	s.status = "running"
	greed.spawn(function()
		-- Its own once you've let it run, as a Data's read.
		local child, err = greed.vouch(function()
			return greed.process.spawn(
				command,
				{ env = env, cwd = greed.fs.cwd(), stderr = "stream", group = true }
			)
		end)
		if child == nil then
			s.status = "done"
			s.ended = `didn't start: {err}`
			inst.redraw()
			return
		elseif s.round ~= round or inst.gone then
			child:kill()
			return
		end
		s.child = child
		while true do
			local text, from = child:read()
			if text == nil or s.round ~= round then
				break
			end
			take(s, text, from == "stderr", limit)
			inst.redraw()
		end
		if s.round ~= round then
			return
		end
		local code, signal = child:wait()
		s.child = nil
		s.status = "done"
		s.ended = if code == 0
			then "ended"
			elseif code then `ended with {code}`
			else `ended by {signal}`
		inst.redraw()
	end)
end

components.Output = function(el, ctx, key)
	local inst = ctx.inst
	local id = text_prop(el, "id")
	local body = body_of(el)
	if id == nil or body == nil then
		return problem(ctx, 'Output needs id = "name" and command = "...", as text')
	end
	local approval = `output {body}`
	local values, keyed = params_of(body, inst)
	table.insert(keyed, 1, approval)
	local command, env, why = data.sources.shell(body, values)
	if command == nil then
		return problem(ctx, `{id}: {why}`)
	end
	local s = inst.streams[id]
	if s == nil then
		local fresh: Stream =
			{ key = "", status = "waiting", lines = {}, rest = "", rest_err = "", round = 0 }
		s = fresh
		inst.streams[id] = fresh
	end
	local stream: Stream = s
	stream.drawn = inst.draws
	local now = table.concat(keyed, "\0")
	local may = may_run(inst, approval, body, core.risk.safe(body))
	if stream.key ~= now and not inst.dry then
		stream.key = now
		if may then
			stream_into(
				inst,
				stream,
				command,
				env,
				number_prop(el, "lines", OUTPUT_LINES) or OUTPUT_LINES
			)
		else
			stop_stream(stream)
			stream.status = "waiting"
			stream.lines = {}
		end
	end
	if stream.status == "waiting" then
		return allow_button(inst, "command", body, approval, key, function()
			stream.key = ""
		end)
	end
	local filter = text_prop(el, "filter")
	local wanted = if filter and filter ~= "" then string.lower(filter) else nil
	local wrap = prop(el, "wrap", false) == true
	if prop(el, "follow", false) == true then
		inst.follow = true
	end
	local shown: { { text: string, err: boolean } } = {}
	for _, line in stream.lines do
		if wanted == nil or string.find(string.lower(line.text), wanted, 1, true) then
			table.insert(shown, line)
		end
	end
	local ended = stream.ended
	local running = stream.status == "running"
	local language = text_prop(el, "language")
	return {
		lay = function(cells: number): { core.UiLine }
			local out: { core.UiLine } = {}
			for i, line in shown do
				out[i] = {
					{
						text = if wrap then line.text else core.text.clip(line.text, cells),
						style = if line.err then "shell.stderr" else nil,
					},
				}
			end
			highlight(out, language, ctx)
			if ended then
				table.insert(out, { ui.span(`— {ended}`, "comment") })
			elseif #out == 0 then
				local waiting = if running then "… waiting for output" else "no output"
				table.insert(out, { ui.span(waiting, "comment") })
			end
			-- Where following it puts the cursor.
			out[#out][1].tag = "ui-block.output-end"
			return out
		end,
	}
end

-- How long a quiet `Run` may take, in ms.
local QUIET_LIMIT = 60000

-- The `Run` or `Edit` called `id`, its command and what it gets, said
-- when it can't be.
local function command_of(
	inst: Instance,
	id: string,
	kind: string
): (Element?, string, { string }?, { [string]: string | false })
	local el = inst.runs[id]
	local body = el and body_of(el)
	if el == nil or body == nil or el.name ~= kind then
		greed.echo(`ui: there's no {kind} with id = "{id}"`)
		return nil, "", nil, {}
	end
	local command, env, why = data.sources.shell(body, (params_of(body, inst)))
	if command == nil then
		greed.echo(`ui: {why}`)
	end
	return el, body, command, env
end

-- The first line `ran` printed, or how it ended.
local function said_by(ran: greed.Ran?, err: string?, fine: string): (string, boolean)
	if ran == nil then
		return `didn't start: {err}`, false
	elseif ran.code ~= 0 then
		return string.match(ran.stderr or "", "^%s*([^\n]+)") or `ended with {ran.code}`, false
	end
	return string.match(ran.stdout or "", "^%s*([^\n]+)") or fine, true
end

-- Runs the block's `Run` called `id`: asks first unless you let it run that
-- command from where the block came from before (a changed `@value`
-- doesn't ask again), and every time when it says `confirm=`. Its output
-- shows in a terminal (a float, else `where="pane"`), which closes when it
-- ends well unless it says `keep`; a `quiet` one runs out of sight, says
-- how it went and reads the block's data again. Says whether it ran.
start_run = function(inst: Instance, id: string): boolean
	local el, body, command, env = command_of(inst, id, "Run")
	if el == nil or command == nil then
		return false
	end
	local confirm = text_prop(el, "confirm")
	local looks = confirm == nil and core.risk.safe(body)
	if not looks and not blocks.ask(inst.origin, `run {body}`, body, confirm) then
		return false
	end
	local where = text_prop(el, "where", "float")
	local title = text_prop(el, "title") or body
	if where == "quiet" then
		greed.spawn(function()
			local ran, err = greed.process.run(
				command,
				{ env = env, cwd = greed.fs.cwd(), timeout = QUIET_LIMIT }
			)
			greed.echo((said_by(ran, err, "done")))
			refresh_reading(inst, nil)
			inst.redraw()
		end)
		return true
	end
	terminal.open(command, {
		float = if where == "pane" then nil else { title = title },
		split = if where == "pane" then "right" else nil,
		env = env,
		title = title,
		keep = prop(el, "keep", false) == true,
	})
	return true
end

-- Runs the Greed command `name`, as a plugin may add for the block to use,
-- once the user lets the block run it from where it came from.
run_command = function(inst: Instance, name: string, args: { string })
	local shown = table.concat({ name, table.unpack(args) }, " ")
	if blocks.ask(inst.origin, `run :{shown}`, `:{shown}`) then
		greed.run(name, { args = args })
	end
end

-- Opens what the `of=` command of the block's `Edit` called `id` prints in a
-- float to edit (`core.file.edit_text`): applying gives the text to the
-- `Edit`'s own command and, when that goes well, reads the block's data
-- again. Asks first, as a `Run` does, for the two together.
start_edit = function(inst: Instance, id: string)
	local el, body, command, env = command_of(inst, id, "Edit")
	if el == nil or command == nil then
		return
	end
	local of = text_prop(el, "of")
	if of == nil or of == "" then
		greed.echo(`ui: Edit "{id}" needs of = "the command printing what to edit"`)
		return
	end
	local fetch, fetch_env, why = data.sources.shell(of, (params_of(of, inst)))
	if fetch == nil then
		greed.echo(`ui: {why}`)
		return
	end
	if
		not blocks.ask(
			inst.origin,
			`edit what {of} prints, then {body}`,
			`{of}\`, then \`{body}`,
			text_prop(el, "confirm")
		)
	then
		return
	end
	local ran, err =
		greed.process.run(fetch, { env = fetch_env, cwd = greed.fs.cwd(), timeout = QUIET_LIMIT })
	local said, ok = said_by(ran, err, "")
	if ran == nil or not ok then
		greed.echo(said)
		return
	end
	core.file.edit_text(ran.stdout, {
		title = text_prop(el, "title") or of,
		language = text_prop(el, "language"),
		apply = function(text: string): string?
			local applied, failed = greed.process.run(
				command,
				{ stdin = text, env = env, cwd = greed.fs.cwd(), timeout = QUIET_LIMIT }
			)
			local result, fine = said_by(applied, failed, "applied")
			if not fine then
				return result
			end
			greed.echo(result)
			refresh_reading(inst, nil)
			inst.redraw()
			return nil
		end,
	})
end

--- Runs what `inst`'s key `key` does, `row` named as the table row the
--- cursor is on. Says whether the block binds that key.
function M.press_key(inst: Instance, key: string, row: any?): boolean
	local found: BlockKey? = nil
	for _, k in inst.keys do
		if k.key == key then
			found = k
		end
	end
	if found == nil then
		return false
	end
	-- On a page, esc goes back, unless the page itself binds it.
	if key == "esc" and found.page == nil and #inst.stack > 0 then
		M.back(inst)
		return true
	end
	if row == nil and found.on_row then
		greed.echo(`{key} works on a row: put the cursor on one first`)
		return true
	end
	act(inst, found.on, row, pressed_on(inst, row))
	return true
end

--- What's wrong with `inst` as it runs, for an agent to fix: its mistakes
--- from the last drawing, `Data` that failed to read and why, what waits
--- for the user's Allow, and `Output` whose command failed, with the last
--- of what it printed as errors.
function M.troubles(inst: Instance): { string }
	local out = table.clone(inst.problems)
	if inst.failed then
		table.insert(out, `the last action failed: {inst.failed}`)
	end
	local ids: { string } = {}
	for id in inst.readings do
		table.insert(ids, id)
	end
	table.sort(ids)
	for _, id in ids do
		local r = inst.readings[id]
		if r.status == "failed" then
			table.insert(out, `Data "{id}" failed to read: {r.why or "no reason given"}`)
		elseif r.status == "waiting" then
			table.insert(out, `Data "{id}" waits for the user to press Allow`)
		end
	end
	for id, s in inst.streams do
		if s.status == "waiting" then
			table.insert(out, `Output "{id}" waits for the user to press Allow`)
		elseif s.ended and s.ended ~= "ended" then
			local errs: { string } = {}
			for i = #s.lines, 1, -1 do
				if s.lines[i].err then
					table.insert(errs, 1, s.lines[i].text)
					if #errs == 3 then
						break
					end
				end
			end
			local said = if #errs > 0 then `: {table.concat(errs, " / ")}` else ""
			table.insert(out, `Output "{id}" {s.ended}{said}`)
		end
	end
	return out
end

-- How many rows `reads` shows of each table, and how wide a value.
local READ_ROWS = 2
local READ_WIDTH = 40

--- What each `Data` of `inst` read, for an agent to see the columns came
--- out as it meant: their names, how many rows, and the first rows' values.
function M.reads(inst: Instance): { string }
	local ids: { string } = {}
	for id, r in inst.readings do
		if r.status == "read" and r.table then
			table.insert(ids, id)
		end
	end
	table.sort(ids)
	local out: { string } = {}
	for _, id in ids do
		local t = inst.readings[id].table :: DataTable
		local names: { string } = {}
		for _, column in t.columns do
			table.insert(names, column.name)
		end
		local more = if t.more then "+" else ""
		local rows = if #t.rows == 1 and not t.more then "row" else "rows"
		local text = `Data "{id}" read {#t.rows}{more} {rows} as {table.concat(names, ", ")}`
		for i = 1, math.min(READ_ROWS, #t.rows) do
			local cells: { string } = {}
			for _, name in names do
				local value = show(t.rows[i][name])
				table.insert(cells, `{name}={core.text.clip(value, READ_WIDTH)}`)
			end
			text ..= `\n  {table.concat(cells, "  ")}`
		end
		-- One column whose lines look like fields (a tab, or a run of spaces
		-- lining them up) was probably meant as several.
		local fields = false
		if #names == 1 then
			for i = 1, math.min(READ_ROWS, #t.rows) do
				local value = t.rows[i][names[1]]
				if
					type(value) == "string"
					and (string.find(value, "\t") or string.find(value, "  "))
				then
					fields = true
					break
				end
			end
		end
		if fields then
			text ..= "\n  One column: if its lines have fields, split them with columns= and sep="
		end
		table.insert(out, text)
	end
	return out
end

--- Stops what `inst`'s `Output`s run, as it goes.
function M.stop(inst: Instance)
	for _, s in inst.streams do
		stop_stream(s)
	end
end

function compile_children(
	els: { Element | string },
	slots: { string },
	ctx: Ctx,
	path: string
): { UiNode }
	local out: { UiNode } = {}
	for i, el in els do
		if type(el) == "string" then
			local text = dedent(el)
			if text ~= "" then
				table.insert(out, ui.markdown(text))
			end
			continue
		end
		local id = el.props.id
		local key = if type(id) == "string"
			then `{ctx.inst.id}:{id}`
			else `{path}/{el.name}{slots[i]}`
		local c = components[el.name]
		local ok, node = pcall(c, el, ctx, key)
		table.insert(
			out,
			if ok
				then node
				else problem(
					ctx,
					`{el.name}: {script.plain(if type(node) == "string" then node else "it failed")}`
				)
		)
	end
	return out
end

-- Notes each `id=` given to more than one element. Pages have ids of their
-- own, so a `Page` "logs" holding an `Output` "logs" is fine.
local function ids_twice(els: { Element }, ctx: Ctx)
	local seen: { [string]: { string } } = {}
	local order: { string } = {}
	local function walk(nodes: { Element | string })
		for _, el in nodes do
			if type(el) == "string" then
				continue
			end
			local id = el.props.id
			if type(id) == "string" and el.name ~= "Page" then
				local names = seen[id]
				if names == nil then
					names = {}
					seen[id] = names
					table.insert(order, id)
				end
				table.insert(names, el.name)
			end
			walk(el.children)
		end
	end
	walk(els :: any)
	for _, id in order do
		local names = seen[id]
		if #names > 1 then
			table.insert(
				ctx.inst.problems,
				`id "{id}" is on {table.concat(names, " and ")}; give each its own`
			)
		end
	end
end

-- Stays over a page: the block's own keys, commands and data.
local KEPT: { [string]: boolean } = { Key = true, Run = true, Edit = true, Data = true }

-- What `result` shows for `inst`'s state now: the block, or the page
-- pushed over it.
local function draw(inst: Instance, result: script.Result): { UiNode }
	local ctx: Ctx = { inst = inst }
	ids_twice(result.nodes, ctx)
	local top = inst.stack[#inst.stack]
	local page: Element? = nil
	if top then
		for _, el in result.nodes do
			if el.name == "Page" and el.props.id == top.id then
				page = el
			end
		end
		if page == nil then
			-- Its page went from the script: back to the block.
			table.clear(inst.stack)
			table.insert(inst.problems, `there's no Page with id = "{top.id}"`)
		end
	end
	if page == nil then
		return compile_children(result.nodes :: any, result.slots, ctx, inst.id)
	end
	-- Over a page, what says `always`, like a header, is drawn above it.
	local kept: { Element } = {}
	local slots: { string } = {}
	for i, el in result.nodes do
		if KEPT[el.name] or el.props.always then
			table.insert(kept, el)
			table.insert(slots, result.slots[i])
		end
	end
	local nodes = compile_children(kept :: any, slots, ctx, inst.id)
	ctx.page = page.props.id
	for _, node in compile_children(page.children, page.slots, ctx, `{inst.id}/page`) do
		table.insert(nodes, node)
	end
	return nodes
end

-- How long going through what a script returned, or laying it out, may
-- take, in ms: both can call its functions, like a table's `tone=`.
local LIMIT = 500

-- Runs `f` for a drawing of `inst`: its script's actions fail meanwhile,
-- and it's stopped if it works too long.
local function drawing<R, A...>(inst: Instance, f: (A...) -> R, ...: A...): (R?, string?)
	local before = inst.drawing
	inst.drawing = true
	local ok, result = greed.limited(LIMIT, f, ...)
	inst.drawing = before
	if ok then
		return result, nil
	end
	return nil, script.plain(tostring(result))
end

--- The block as core.ui's nodes, for its state now.
function M.node(inst: Instance): UiNode
	inst.problems = {}
	inst.keys = {}
	inst.runs = {}
	inst.named = {}
	inst.things = {}
	inst.order = {}
	inst.wants = {}
	inst.asks = {}
	inst.draws += 1
	inst.follow = false
	inst.drawing = true
	local result = script.run(inst.source, {
		elements = M.names(),
		names = inst.names,
		table_of = function(id: string): DataTable?
			local reading = inst.readings[id]
			return reading and reading.table
		end,
	})
	inst.drawing = false
	if #result.errors == 0 then
		inst.last = result
	end
	-- While the text is wrong, as when it's being changed, what it showed
	-- last stays under what's wrong.
	local shown = if #result.errors > 0 and inst.last then inst.last else result
	local drawn, why = drawing(inst, draw, inst, shown)
	local nodes: { UiNode } = drawn or {}
	if why then
		table.insert(result.errors, why)
	end
	-- An `Output` no longer shown stops, and starts again when it shows.
	for _, s in inst.streams do
		if s.drawn ~= inst.draws then
			stop_stream(s)
			s.key = ""
		end
	end
	for i, text in result.errors do
		table.insert(nodes, i, problem({ inst = inst }, text))
	end
	if #inst.asks > 1 and not inst.dry then
		table.insert(nodes, 1, allow_all(inst))
	end
	local whole = ui.column(nodes)
	return {
		lay = function(cells: number): { core.UiLine }
			local lines, wrong = drawing(inst, whole.lay, cells)
			if lines then
				return lines
			end
			return problem({ inst = inst }, wrong or "it can't be drawn").lay(cells)
		end,
	}
end

-- What a saved block's first line starts with, its settings after.
local HEADER = "-- ui block:"

--- The settings of a saved block, from its first line:
--- `-- ui block: title="Pods" key="k" where="float"`.
function M.settings(source: string): { [string]: string }
	local out: { [string]: string } = {}
	local line = string.match(source, "^[^\n]*") :: string
	if string.sub(line, 1, #HEADER) == HEADER then
		for name, value in string.gmatch(line, '(%w+)="([^"]*)"') do
			out[name :: string] = value :: string
		end
	end
	return out
end

--- `source` with its first line saying `settings`.
function M.with_settings(source: string, settings: { [string]: string }): string
	local rest = source
	if string.sub(source, 1, #HEADER) == HEADER then
		rest = string.gsub(source, "^[^\n]*\n?", "", 1)
	end
	local names: { string } = {}
	for name in settings do
		table.insert(names, name)
	end
	table.sort(names)
	local said: { string } = {}
	for _, name in names do
		local value = string.gsub(string.gsub(settings[name], '"', "'"), "%s+", " ")
		table.insert(said, `{name}="{value}"`)
	end
	return `{HEADER} {table.concat(said, " ")}\n{rest}`
end

return M
