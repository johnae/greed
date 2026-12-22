-- Runs a ui block's script: Luau that returns the elements to show, run
-- again from the top for each drawing. It runs apart from Greed
-- (`greed.isolate`), so all it can reach is what's given to it here: the
-- elements, `state`, what its `Data` read and the actions compile.luau
-- lends it. It says what to run by name and never runs anything itself.

local greed = require("@greed")
local core = require("@core")

local M = {}

type DataTable = core.DataTable
type Row = { [string]: any }

--- An element a script made: its attributes by name, and its children in
--- order, elements or text. A child's `slot` is where it was written, the
--- same whether an `x and Text()` before it shows or not, so what's named
--- by it stays put. Read-only, as the script holds it too.
export type Element = {
	name: string,
	props: { [string]: any },
	children: { Element | string },
	slots: { string },
}

--- What a run gave: the elements to show, those said before the `return`
--- (`Key`, `Data`, `Run`...) first, and what went wrong.
export type Result = { nodes: { Element }, slots: { string }, errors: { string } }

--- What a run needs from the block: what its data read by id, whether it's
--- there yet, and the names it may use besides the elements.
export type Given = {
	elements: { string },
	names: { [string]: any },
	table_of: (id: string) -> DataTable?,
}

-- How long a script may work for one drawing, in ms.
local LIMIT = 100

-- Elements that work wherever they're called, returned or not.
local STANDING: { [string]: boolean } =
	{ Data = true, Run = true, Edit = true, Key = true, Page = true }

-- Mistakes models and people make over and over, which mean one thing.

-- Where the string, comment or character at `i` of `s` ends.
local function past(s: string, i: number): number
	local c = string.sub(s, i, i)
	local comment = string.sub(s, i, i + 1) == "--"
	local long = string.match(s, "^%[(=*)%[", if comment then i + 2 else i)
	if long and (comment or c == "[") then
		local _, stop = string.find(s, `]{long}]`, i, true)
		return (stop or #s) + 1
	elseif comment then
		return string.find(s, "\n", i, true) or #s + 1
	elseif c == '"' or c == "'" or c == "`" then
		local j = i + 1
		while j <= #s and string.sub(s, j, j) ~= c do
			j += if string.sub(s, j, j) == "\\" then 2 else 1
		end
		return j + 1
	end
	return i + 1
end

-- `Text("x", tone = "quiet")`, as other languages name arguments, as Luau
-- has it: `Text({"x", tone = "quiet"})`. A name before a `=` right inside
-- a call's parentheses is never Luau, so nothing else is touched.
local function named_arguments(s: string): string
	type Open = { at: number, call: boolean, named: boolean }
	local opens: { Open } = {}
	local wraps: { [number]: string } = {}
	local i = 1
	while i <= #s do
		local c = string.sub(s, i, i)
		if c == "(" or c == "{" or (c == "[" and not string.match(s, "^%[=*%[", i)) then
			local called = c == "("
				and string.match(string.sub(s, math.max(1, i - 40), i - 1), "%f[%w_]%u[%w_]*%s*$")
			table.insert(opens, { at = i, call = called and true or false, named = false })
			i += 1
		elseif c == ")" or c == "}" or c == "]" then
			local open = table.remove(opens)
			if open and open.named and c == ")" then
				wraps[open.at], wraps[i] = "({", "})"
			end
			i += 1
		elseif string.match(c, "[%a_]") then
			local word = string.match(s, "^[%w_]+", i) :: string
			local open = opens[#opens]
			if open and open.call and string.match(s, "^%s*=[^=]", i + #word) then
				open.named = open.named
					or string.match(string.sub(s, open.at, i - 1), "[,(]%s*$") ~= nil
			end
			i += #word
		else
			i = past(s, i)
		end
	end
	if next(wraps) == nil then
		return s
	end
	local out: { string } = {}
	for at = 1, #s do
		out[at] = wraps[at] or string.sub(s, at, at)
	end
	return table.concat(out)
end

-- Without the `end`s that close nothing, as in `if a then b else c end`
-- used as a value, if it reads as Luau then.
local function spare_ends(s: string): string
	local now = s
	for _ = 1, 8 do
		local run, why = greed.isolate(now)
		if run then
			return now
		end
		local line = tonumber(string.match(why or "", "^script:(%d+): Expected .- got 'end'"))
		local lines = string.split(now, "\n")
		local before, after = string.match(lines[line or 0] or "", "^(.*)%f[%w_]end%f[^%w_](.*)$")
		if line == nil or before == nil then
			break
		end
		lines[line] = `{before}{after}`
		now = table.concat(lines, "\n")
	end
	return s
end

type Compiled = {
	run: ((names: { [string]: any }, ms: number?) -> (boolean, ...any))?,
	source: string,
	why: string?,
}

-- The last scripts read, by their text: a block is read once and drawn
-- many times.
local compiled: { [string]: Compiled } = {}
local order: { string } = {}
local KEPT = 64

-- An error as the block's user reads it: `line 3: ...`.
local function plain(why: string): string
	return (string.gsub(why, "^script:(%d+):", "line %1:"))
end

M.plain = plain

local function read(source: string): Compiled
	local known = compiled[source]
	if known then
		return known
	end
	local run, why = greed.isolate(source)
	local made: Compiled = { run = run, source = source, why = why and plain(why) }
	if run == nil then
		local mended = spare_ends(named_arguments(source))
		local again = greed.isolate(mended)
		if again then
			made.run, made.source, made.why = again, mended, nil
		elseif string.find(why or "", "Expected 'then' when parsing if then else", 1, true) then
			made.why = `{made.why} (a value picked with if is \`if a then b else c\`)`
		end
	end
	compiled[source] = made
	table.insert(order, source)
	if #order > KEPT then
		compiled[table.remove(order, 1) :: string] = nil
	end
	return made
end

--- `source` as Luau reads it, with the mistakes `run` looks past mended.
function M.mended(source: string): string
	return read(source).source
end

-- Rows as scripts see them. Each run gets its own copies, so a script can
-- sort, change and add to them without touching what was read; what they
-- came from is kept here, for their columns and what things they are.

local came_from: { [Row]: { row: Row, of: DataTable } } = setmetatable({}, { __mode = "k" }) :: any
local tables: { [any]: DataTable } = setmetatable({}, { __mode = "k" }) :: any
local readers: { [any]: Element } = setmetatable({}, { __mode = "k" }) :: any

--- The table a list of rows was read as, and the row of it and table a
--- row was copied from, when they came from a `Data`.
function M.table_from(list: any): DataTable?
	return tables[list]
end

function M.row_from(row: any): (Row?, DataTable?)
	local from = came_from[row]
	if from then
		return from.row, from.of
	end
	return nil, nil
end

--- `rows` as a script sees them: a list, whose `NAME` is that column's
--- values as a list. `loading` says whether they're still being read, and
--- `id` names them in the mistake of asking for a column there isn't.
function M.list(
	rows: { Row },
	columns: { string },
	id: string?,
	loading: boolean?,
	more: boolean?
): any
	return setmetatable(rows :: any, {
		__index = function(list: any, key: any): any
			if type(key) ~= "string" then
				return nil
			elseif not table.find(columns, key) then
				if key == "loading" then
					return loading == true
				elseif key == "more" then
					return more == true
				elseif id and not loading then
					error(`{id} has no column {key}; it has {table.concat(columns, ", ")}`, 2)
				end
			end
			local values = {}
			for i, row in ipairs(list) do
				values[i] = row[key]
			end
			return values
		end,
		__metatable = "rows",
	})
end

-- What the `Data` called `id` read, for this run.
local function data(id: string, t: DataTable?, node: Element): any
	local rows: { Row } = {}
	local columns: { string } = {}
	if t then
		for i, row in t.rows do
			local copy = table.clone(row)
			rows[i] = copy
			came_from[copy] = { row = row, of = t }
		end
		for _, column in t.columns do
			table.insert(columns, column.name)
		end
	end
	local list = M.list(rows, columns, id, t == nil, t and t.more)
	if t then
		tables[list] = t
	end
	readers[list] = node
	return list
end

-- The run going on: what it made that stands by itself, and what of that
-- was put inside something. Scripts can't wait, so there's only one.
type Run = {
	standing: { Element },
	placed: { [Element]: boolean },
	loading: boolean,
	given: Given,
}
local running: Run? = nil

local elements: { [Element]: boolean } = setmetatable({}, { __mode = "k" }) :: any

local function is_element(v: any): boolean
	return elements[v] == true
end

-- Adds what `v`, written at `slot`, stands for to `out`: an element, text,
-- or a list of them. nil and booleans are left out, so `open and Text()`
-- shows only when it's open.
local function add(out: { Element | string }, slots: { string }, v: any, slot: string)
	if v == nil or type(v) == "boolean" then
		return
	elseif type(v) ~= "table" then
		table.insert(out, core.data.show(v))
		table.insert(slots, slot)
		return
	end
	local element: Element? = if is_element(v) then v else readers[v]
	if element then
		if running then
			running.placed[element] = true
		end
		table.insert(out, element)
		table.insert(slots, slot)
		return
	end
	for i = 1, table.maxn(v) do
		add(out, slots, v[i], if slot == "" then `{i}` else `{slot}.{i}`)
	end
end

-- The function a script calls as `Name(...)`: `Name({ attribute = value,
-- child, child })`, or `Name("text")`, `Name("text", { attribute = value })`.
local function maker(name: string): (...any) -> any
	return function(first: any, second: any): any
		local props: { [string]: any } = {}
		local children: { Element | string } = {}
		local slots: { string } = {}
		local function take(v: any, slot: string)
			if type(v) == "table" and not is_element(v) and readers[v] == nil then
				for key, value in v do
					if type(key) == "string" then
						props[key] = value
					end
				end
			end
			add(children, slots, v, slot)
		end
		take(first, "")
		take(second, "")
		if name == "Data" and props.source == nil then
			-- Said by what it reads: a database, a file, else a command.
			props.source = if props.db then "sqlite" elseif props.path then "csv" else "command"
		end
		local element: Element = table.freeze({
			name = name,
			props = table.freeze(props),
			children = table.freeze(children),
			slots = table.freeze(slots),
		}) :: any
		elements[element] = true
		local run = running
		if run and STANDING[name] then
			table.insert(run.standing, element)
		end
		if name == "Data" then
			if run == nil then
				error("Data goes in the script itself, not in an action", 2)
			elseif type(props.id) ~= "string" then
				error('Data needs id = "name"', 2)
			end
			local t = run.given.table_of(props.id)
			run.loading = run.loading or t == nil
			return data(props.id, t, element)
		end
		return element
	end
end

local makers: { [string]: (...any) -> any } = {}

local function numbers(list: any): { number }
	local out: { number } = {}
	for _, v in list do
		local n = tonumber(v)
		if n then
			table.insert(out, n)
		end
	end
	return out
end

local function sum(list: any): number
	local total = 0
	for _, n in numbers(list) do
		total += n
	end
	return total
end

-- What scripts reach for besides Luau's own.
local HELPERS: { [string]: any } = {
	sum = sum,
	avg = function(list: any): number
		local all = numbers(list)
		return if #all == 0 then 0 else sum(all) / #all
	end,
	round = function(n: number, places: number?): number
		local by = 10 ^ (places or 0)
		return math.floor(n * by + 0.5) / by
	end,
}

-- What a mistake calling something that isn't there was about, by the
-- line it's on.
local function explained(why: string, source: string, names: { [string]: any }): string
	local text = plain(why)
	local at = tonumber(string.match(text, "^line (%d+): attempt to call a nil value"))
	if at then
		local line = string.split(source, "\n")[at] or ""
		for name in string.gmatch(line, "%f[%w_.:]([%a_][%w_]*)%s*[%({]") do
			if string.match(name, "^%u") and names[name] == nil then
				local there: { string } = {}
				for known in names do
					if string.match(known, "^%u") then
						table.insert(there, known)
					end
				end
				table.sort(there)
				return `{text}: there's no element {name}; there's {table.concat(there, ", ")}`
			elseif name == "require" or name == "print" or name == "loadstring" then
				return `{text}: a ui block has no {name}`
			end
		end
	end
	return text
end

--- Runs `source` for a drawing, with what `given` lends it.
function M.run(source: string, given: Given): Result
	local script = read(source)
	local result: Result = { nodes = {}, slots = {}, errors = {} }
	if script.run == nil then
		table.insert(result.errors, script.why or "it isn't Luau")
		return result
	end
	local names = table.clone(HELPERS)
	for _, name in given.elements do
		makers[name] = makers[name] or maker(name)
		names[name] = makers[name]
	end
	for name, value in given.names do
		names[name] = value
	end
	local run: Run = { standing = {}, placed = {}, loading = false, given = given }
	running = run
	local ok, returned = script.run(names, LIMIT)
	local tree: { Element | string } = {}
	local slots: { string } = {}
	if ok then
		-- Going through what it returned can run its code (a metatable's).
		local added, why = greed.limited(LIMIT, add, tree, slots, returned, "")
		if not added then
			table.insert(result.errors, plain(why))
		elseif #tree == 0 and not run.loading then
			table.insert(result.errors, "it returned nothing to show: return its elements")
		end
	elseif not run.loading then
		-- With data still to come, a script may trip on there being none.
		table.insert(result.errors, explained(returned, script.source, names))
	end
	running = nil
	for i, element in run.standing do
		if not run.placed[element] then
			table.insert(result.nodes, element)
			table.insert(result.slots, `s{i}`)
		end
	end
	for i, child in tree do
		-- Text on its own is as good as a `Text`.
		local element = if type(child) == "string" then maker("Text")(child) else child
		table.insert(result.nodes, element)
		table.insert(result.slots, slots[i])
	end
	return result
end

return M
