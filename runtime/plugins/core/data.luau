-- Tables of data, one shape wherever they come from and go: a shell
-- block's output, a Markdown table with its formulas worked out, a query
-- over a database. Charts, formulas and documents read this shape.
--
-- A source says where tables come from: a plugin registers one with a
-- name, and `read` gives the table an `Ask` asks for. Reading may wait (a
-- program, a query), so it runs where code can wait, never in a draw. The
-- values an ask carries are bound as a query's parameters by the source,
-- never pasted into it.
--
--     core.data.source({
--         name = "csv",
--         doc = "A CSV file, path=FILE beside the document",
--         read = function(ask) ... return table end,
--     })

local greed = require("@greed")
local registry = require("./registry")
local formula = require("./formula")
local time = require("./time")

local M = {}

--- What a column holds, when its source says or it can be told: numbers,
--- text, a time (text a time reads from, as ISO 8601), or true and false.
export type Kind = "text" | "number" | "time" | "bool"

export type Column = { name: string, kind: Kind? }

--- What a row is, as core.actions has things to act on: its kind ("pod"),
--- how to show it, the value its actions get and its object id.
export type Thing = { kind: string, label: string, value: any, id: string? }

--- Rows under named columns: each row's values by column name, nil when
--- empty. `more` says there are rows past these, for paging. `things`
--- says what rows are, when their source knows: a pod, a commit, to act
--- on (core.actions), by the row.
export type Table = {
	columns: { Column },
	rows: { { [string]: any } },
	more: boolean?,
	things: { [{ [string]: any }]: Thing }?,
}

--- What a source is asked for: the settings it's given (a document's
--- block's `db=`, `path=`), its text (a query), the values the text names
--- (a document's fields and the like, to bind as parameters), the folder
--- paths are from, and which rows: from `offset` (0 first), at most `limit`.
export type Ask = {
	args: { [string]: string },
	body: string,
	values: { [string]: any },
	dir: string?,
	limit: number?,
	offset: number?,
}

--- Where tables come from. `read` may wait; it gives the table or why
--- there's none. `watch`, if given, calls `changed` when the table may be
--- different (its file changed) and gives back what stops watching.
--- `runs` says it runs programs or reaches a service, so what asks for it
--- in a file asks you first, as a code block does. `looks` says whether
--- one ask only reads, whatever its text says, so a ui block needn't ask
--- before it. `actions` are what can
--- be done with a row, offered under it when it's opened: each `run` gets
--- the row (with any values it carries besides its columns) and may say
--- what it did.
export type Source = {
	name: string,
	doc: string?,
	runs: boolean?,
	looks: ((ask: Ask) -> boolean)?,
	read: (ask: Ask) -> (Table?, string?),
	watch: ((ask: Ask, changed: () -> ()) -> () -> ())?,
	actions: { Action }?,
}

--- Something that can be done with a row of a source's table; with
--- `close`, the table showing it closes, as for going somewhere else.
export type Action = { name: string, run: (row: { [string]: any }) -> string?, close: boolean? }

local sources: { Source } = {}

--- Adds `source`, in place of one of the same name. It goes when the
--- plugin that added it does.
function M.source(source: Source)
	greed.plugin.cleanup(registry.put(sources, source, function(other: Source): boolean
		return other.name == source.name
	end))
end

--- The source named `name`, if there's one.
function M.get(name: string): Source?
	for _, source in sources do
		if source.name == name then
			return source
		end
	end
	return nil
end

--- Every source, by name.
function M.sources(): { Source }
	local out = table.clone(sources)
	table.sort(out, function(a: Source, b: Source): boolean
		return a.name < b.name
	end)
	return out
end

--- `text` as the value it reads as: a number when it's one, else the text,
--- nil when it's empty.
function M.value(text: string?): any
	if text == nil or text == "" then
		return nil
	end
	local n = tonumber(text)
	return if n then n else text
end

--- `value` as text, as a table shows it.
M.show = formula.show

--- A table of text cells, `{ columns, rows }` as the shell reads one, as
--- values: a column whose every cell reads as a number holds numbers.
function M.from_text(t: { columns: { string }, rows: { { [string]: string } } }): Table
	local columns: { Column } = {}
	for _, name in t.columns do
		local numbers, any = true, false
		for _, row in t.rows do
			local cell = row[name]
			if cell ~= nil and cell ~= "" then
				any = true
				numbers = numbers and tonumber(cell) ~= nil
			end
		end
		local kind: Kind = if any and numbers then "number" else "text"
		table.insert(columns, { name = name, kind = kind })
	end
	local rows: { { [string]: any } } = {}
	for _, row in t.rows do
		local out: { [string]: any } = {}
		for _, column in columns do
			local cell = row[column.name]
			out[column.name] = if column.kind == "number" then M.value(cell) else cell
		end
		table.insert(rows, out)
	end
	return { columns = columns, rows = rows }
end

--- `t` as text cells, each value as `show` shows it, "" when empty.
function M.text(t: Table): { columns: { string }, rows: { { [string]: string } } }
	local names = M.names(t)
	local rows: { { [string]: string } } = {}
	for _, row in t.rows do
		local out: { [string]: string } = {}
		for _, name in names do
			out[name] = M.show(row[name])
		end
		table.insert(rows, out)
	end
	return { columns = names, rows = rows }
end

--- The names of `t`'s columns, in order.
function M.names(t: Table): { string }
	local out: { string } = {}
	for _, column in t.columns do
		table.insert(out, column.name)
	end
	return out
end

--- `t`'s rows with `text` in one of their cells, whatever the case.
function M.filter(t: Table, text: string): Table
	local wanted = string.lower(text)
	local rows: { { [string]: any } } = {}
	for _, row in t.rows do
		for _, column in t.columns do
			local v = row[column.name]
			if v ~= nil and string.find(string.lower(M.show(v)), wanted, 1, true) then
				table.insert(rows, row)
				break
			end
		end
	end
	return { columns = t.columns, rows = rows, more = t.more, things = t.things }
end

-- How a cell sorts: numbers, percentages and ages ("3d4h") by size, ahead
-- of text by its letters, ahead of empty cells.
local function sort_key(v: any): (number, any)
	if type(v) == "number" then
		return 1, v
	elseif v == nil or v == "" then
		return 3, ""
	end
	local text = M.show(v)
	local n = tonumber(text) or tonumber(string.match(text, "^%s*(-?[%d.]+)%s*%%%s*$"))
	if n == nil and string.find(text, "%a") then
		n = time.seconds(text)
	end
	if n then
		return 1, n
	end
	return 2, string.lower(text)
end

--- The column `by` names in `t`, whatever the case ("AGE", or "-AGE" for
--- the largest first), and whether it goes the largest first; nil when
--- `t` has no such column.
function M.sort_column(t: Table, by: string?): (string?, boolean)
	if by == nil or by == "" then
		return nil, false
	end
	local desc = string.sub(by, 1, 1) == "-"
	local wanted = string.lower(if desc then string.sub(by, 2) else by)
	for _, column in t.columns do
		if string.lower(column.name) == wanted then
			return column.name, desc
		end
	end
	return nil, false
end

type Keyed = { row: { [string]: any }, rank: number, key: any, at: number }

--- `t`'s rows in the order `by` asks for (`sort_column`), equal ones as
--- they were: numbers, percentages and ages by size, then text, then
--- empty cells. `t` itself when `by` names no column.
function M.sort(t: Table, by: string?): Table
	local name, desc = M.sort_column(t, by)
	if name == nil then
		return t
	end
	local keyed: { Keyed } = {}
	for i, row in t.rows do
		local rank, key = sort_key(row[name])
		table.insert(keyed, { row = row, rank = rank, key = key, at = i })
	end
	table.sort(keyed, function(a: Keyed, b: Keyed): boolean
		local ak: any, bk: any = a.key, b.key
		if a.rank ~= b.rank then
			return a.rank < b.rank
		elseif ak ~= bk then
			return if desc then ak > bk else ak < bk
		end
		return a.at < b.at
	end)
	local rows: { { [string]: any } } = {}
	for i, k in keyed do
		rows[i] = k.row
	end
	return { columns = t.columns, rows = rows, more = t.more, things = t.things }
end

-- Whether `t` is a table as sources give them, and if not why.
local function check(t: any): string?
	if type(t) ~= "table" or type(t.columns) ~= "table" or type(t.rows) ~= "table" then
		return "a source gives { columns, rows }"
	end
	for i, column in t.columns do
		if type(column) ~= "table" or type(column.name) ~= "string" then
			return `column {i} has no name`
		end
	end
	return nil
end

--- What source `name` reads for `ask`: the table, or why there's none (no
--- such source, it failed or it gave something that isn't a table). Waits
--- as the source does, so only where code can wait.
function M.read(name: string, ask: Ask): (Table?, string?)
	local source = M.get(name)
	if source == nil then
		return nil, `there's no data source called {name}`
	end
	local ok, t, why = pcall(source.read, ask)
	if not ok then
		-- The reason, without where in Luau it was raised.
		local err = tostring(t)
		return nil, string.match(err, "^(.-)\nstack traceback:") or err
	elseif t == nil then
		return nil, why or `{name} gave nothing`
	end
	local wrong = check(t)
	if wrong then
		return nil, `{name}: {wrong}`
	end
	return t, nil
end

return M
