-- From a table and what `chart` was given to a chart: which columns are
-- numbers, what they're over or by, and which kind of chart suits them,
-- unless it's said. In a watch, each run adds a point to every series, so
-- the chart is of how they went.

local core = require("@core")
local shell = require("@shell")
local draw = require("./draw")
local scale = require("./scale")

local tables = shell.tables

type Table = shell.Table

local M = {}

--- What `chart` was asked for.
export type Ask = {
	kind: string?,
	columns: { string },
	by: string?,
	over: string?,
	stacked: boolean,
	log: boolean,
	--- Say what was read and why, rather than draw it.
	why: boolean,
	--- How many points of each series a watch keeps.
	last: number,
	width: number?,
	height: number?,
}

--- The points a watch's chart has had, by series, the order they came,
--- and what the chart was asked for, to start again when that changes.
export type History = { key: string, series: { [string]: { { number } } }, order: { string } }

local KINDS: { [string]: string } = {
	line = "line",
	lines = "line",
	area = "area",
	bar = "bar",
	bars = "bar",
	scatter = "scatter",
	dots = "scatter",
}

local LAST = 120

--- The usage, for `help` and errors.
M.USAGE =
	"chart [line|area|bar|scatter] [COLUMN...] [by COLUMN] [over COLUMN] [--stacked] [--log] [--last N] [--width N] [--height N] [--why]"

--- What `chart` read and why it drew what it did, for `--why`: a line a
--- column, then the chart.
function M.why(chart: draw.Chart): string
	local lines: { string } = {}
	local columns: { draw.Seen } = chart.seen or {}
	local widths: { number } = {}
	local widest = 0
	for i, seen in columns do
		widths[i] = core.text.width(seen.column)
		widest = math.max(widest, widths[i])
	end
	for i, seen in columns do
		local pad = string.rep(" ", widest - widths[i])
		table.insert(lines, `{seen.column}{pad}  {seen.read}`)
	end
	table.insert(lines, "")
	table.insert(lines, `{chart.kind}: {chart.about}`)
	if chart.reason then
		table.insert(lines, `because {chart.reason}`)
	end
	return table.concat(lines, "\n")
end

--- Reads what follows `chart`: nil and why when it can't.
function M.ask(text: string): (Ask?, string?)
	local ask: Ask = { columns = {}, stacked = false, log = false, why = false, last = LAST }
	local words: { string } = {}
	for word in string.gmatch(text, "%S+") do
		table.insert(words, word)
	end
	local i = 1
	while i <= #words do
		local word = words[i]
		local function value(): number?
			i += 1
			return tonumber(words[i])
		end
		if word == "--stacked" then
			ask.stacked = true
		elseif word == "--log" then
			ask.log = true
		elseif word == "--why" then
			ask.why = true
		elseif word == "--last" or word == "--width" or word == "--height" then
			local n = value()
			if n == nil or n < 1 then
				return nil, `{word} takes a number: {M.USAGE}`
			end
			if word == "--last" then
				ask.last = math.floor(n)
			elseif word == "--width" then
				ask.width = math.floor(n)
			else
				ask.height = math.floor(n)
			end
		elseif string.sub(word, 1, 2) == "--" then
			return nil, `there's no {word}: {M.USAGE}`
		elseif (word == "by" or word == "over") and words[i + 1] then
			i += 1
			if word == "by" then
				ask.by = words[i]
			else
				ask.over = words[i]
			end
		elseif i == 1 and KINDS[word] then
			ask.kind = KINDS[word]
		else
			table.insert(ask.columns, word)
		end
		i += 1
	end
	return ask, nil
end

--- A watch's history for a chart asked for as `key`, empty.
function M.history(key: string): History
	return { key = key, series = {}, order = {} }
end

-- Whether `column`'s cells are mostly numbers, leaving out durations like
-- AGE, which go up by themselves.
local function numeric(tbl: Table, column: string): boolean
	if tables.durations(tbl, column) then
		return false
	end
	local numbers, filled = 0, 0
	for _, row in tbl.rows do
		local cell = row[column] or ""
		if string.match(cell, "%S") then
			filled += 1
			if tables.number(cell) then
				numbers += 1
			end
		end
	end
	return filled > 0 and numbers * 2 > filled
end

-- Whether `column` holds times: every cell is a date and time, or it's
-- called so and every cell is a number, as seconds are. `ps`'s TIME,
-- hours of CPU like `00:01:02`, isn't.
local function times(tbl: Table, column: string): boolean
	local name = string.lower(column)
	local named = name == "time" or name == "date" or name == "timestamp" or name == "ts"
	for _, row in tbl.rows do
		local cell = row[column] or ""
		if core.time.iso(cell) == nil and not (named and tonumber(cell)) then
			return false
		end
	end
	return #tbl.rows > 0
end

-- Columns of ids and counters people don't chart, like `ps`'s PID: left
-- out of what's guessed, but charted when asked for.
local IDS: { [string]: boolean } =
	{ id = true, pid = true, ppid = true, uid = true, gid = true, ["#"] = true, index = true }

-- Whether `column` is one of those, by its name: `PID`, `user_id`.
local function id_like(column: string): boolean
	local name = string.lower(column)
	return IDS[name] == true or string.match(name, "[_ ]id$") ~= nil
end

-- `cell` as an x value: a date and time in seconds, or a number.
local function x_of(cell: string): (number?, boolean)
	local seconds = core.time.iso(cell)
	if seconds then
		return seconds, true
	end
	return tables.number(cell), false
end

-- Whether `tbl` is text read as words, its columns 1, 2 and so on.
local function from_words(tbl: Table): boolean
	return #tbl.columns > 0 and tbl.columns[1] == "1"
end

-- A few of `values` with their names, for what the chart says it shows.
local function some(names: { string }, values: { number }, unit: string?): string
	local parts: { string } = {}
	for i = 1, math.min(#names, 3) do
		table.insert(parts, `{names[i]} {scale.format(values[i], nil, unit)}`)
	end
	if #names > 3 then
		table.insert(parts, `+{#names - 3} more`)
	end
	return table.concat(parts, ", ")
end

-- Whether some names in `column` come in more than one row, as a host's
-- do in a table of samples.
local function repeats(tbl: Table, column: string): boolean
	local seen: { [string]: boolean } = {}
	for _, row in tbl.rows do
		local name = row[column] or ""
		if seen[name] then
			return true
		end
		seen[name] = true
	end
	return false
end

-- How many series a chart draws at most.
local MOST = 8

-- The names in `order` of the series greatest now (by their last point),
-- as `top` would show them, at most `MOST`, in the order they first came
-- so each keeps its colour while it stays.
local function greatest(order: { string }, series: { [string]: { { number } } }): { string }
	local function latest(name: string): number
		local points = series[name]
		local last = points[#points]
		return if last then last[2] :: number else -math.huge
	end
	local ranked = table.clone(order)
	table.sort(ranked, function(a: string, b: string): boolean
		return latest(a) > latest(b)
	end)
	local chosen: { [string]: boolean } = {}
	for n = 1, math.min(MOST, #ranked) do
		chosen[ranked[n]] = true
	end
	local out: { string } = {}
	for _, name in order do
		if chosen[name] then
			table.insert(out, name)
		end
	end
	return out
end

--- The chart `ask` makes of `tbl`: in a watch, with its `history` (which
--- it adds to, at `now`, in seconds since 1970), of how the numbers went.
--- Nil and why when there's nothing to chart.
function M.chart(tbl: Table, ask: Ask, history: History?, now: number): (draw.Chart?, string?)
	local function column(name: string): (string?, string?)
		local found = tables.column(tbl, name)
		if found == nil then
			return nil, `there's no column {name}; there are {table.concat(tbl.columns, ", ")}`
		end
		return found, nil
	end
	local by, over
	if ask.by then
		local why
		by, why = column(ask.by)
		if by == nil then
			return nil, why
		end
	end
	if ask.over then
		local why
		over, why = column(ask.over)
		if over == nil then
			return nil, why
		end
	end
	local ys: { string } = {}
	for _, name in ask.columns do
		local found, why = column(name)
		if found == nil then
			return nil, why
		end
		-- A column without numbers said with the numbers, as `chart bar
		-- NAME VALUE` reads: it's what the rows are over or named by.
		local named = not numeric(tbl, found)
		if named and over == nil and times(tbl, found) then
			over = found
		elseif named and by == nil then
			by = found
		else
			table.insert(ys, found)
		end
	end
	-- The time column, a name column, and the numbers, unless they're said.
	local time = over
	if time == nil then
		for _, c in tbl.columns do
			if not numeric(tbl, c) and times(tbl, c) then
				time = c
				break
			end
		end
	end
	-- Text read as words has no column of names: a row is named by its
	-- words that aren't numbers, as `git shortlog -sn`'s authors are.
	local worded = from_words(tbl)
	local names = by
	if names == nil and not worded then
		for _, c in tbl.columns do
			if c ~= time and not numeric(tbl, c) then
				names = c
				break
			end
		end
	end
	if #ys == 0 then
		for _, c in tbl.columns do
			if c ~= time and c ~= names and c ~= over and not id_like(c) and numeric(tbl, c) then
				table.insert(ys, c)
				-- Rows with names, or words from text: their first number,
				-- as other numbers are often of another kind (CPU, then
				-- bytes) and one would hide the other.
				if worded or (names and time == nil) then
					break
				end
			end
		end
	end
	if #ys == 0 then
		return nil, `there are no numbers to chart in {table.concat(tbl.columns, ", ")}`
	end
	while #ys > MOST do
		table.remove(ys)
	end
	-- What the numbers are, by how a column writes them: bytes, CPU, percents.
	local function unit_of(c: string): string?
		local cells: { string } = {}
		for _, row in tbl.rows do
			table.insert(cells, row[c] or "")
		end
		return scale.unit(cells)
	end
	local unit = unit_of(ys[1])
	-- What's asked for, or "" to guess.
	local kind: string = ask.kind or ""
	local function label(i: number): string
		local row = tbl.rows[i]
		if names and row[names] ~= "" then
			return row[names]
		end
		local words: { string } = {}
		if worded then
			for _, c in tbl.columns do
				local cell = row[c]
				if cell and tables.number(cell) == nil then
					table.insert(words, cell)
				end
			end
		end
		return if #words > 0 then table.concat(words, " ") else tostring(i)
	end
	-- Whether rows have names to tell them apart by: a column of them, or
	-- words in each of several rows of text.
	local named = names ~= nil
	if worded and #tbl.rows > 1 then
		named = true
		for i in tbl.rows do
			named = named and label(i) ~= tostring(i)
		end
	end
	-- How each column was read, for `--why`.
	local seen: { draw.Seen } = {}
	for _, c in tbl.columns do
		local u = unit_of(c)
		local numbers = if u then `numbers, in {u}` else "numbers"
		local read: string
		if c == time then
			read = "times, along the bottom"
		elseif table.find(ys, c) then
			read = `{numbers}, charted`
		elseif c == names then
			read = "names, for the rows"
		elseif tables.durations(tbl, c) then
			read = "durations, left out: they go up by themselves"
		elseif numeric(tbl, c) then
			read = `{numbers}, left out`
		else
			read = "text, left out"
		end
		table.insert(seen, { column = c, read = read })
	end
	-- Said after why a chart was picked, when it was asked for.
	local asked = if ask.kind then " (as asked)" else ""

	-- In a watch, how each number went from run to run.
	local over_runs = history ~= nil and kind ~= "bar" and kind ~= "scatter" and time == nil
	if history and over_runs then
		-- This run's number for each series. Rows of the same name add up, as
		-- the processes of one program do in `ps`.
		local latest: { string } = {}
		local values: { number } = {}
		local index: { [string]: number } = {}
		for i, row in tbl.rows do
			for _, c in ys do
				local v = tables.number(row[c] or "")
				if v then
					local name = if #tbl.rows == 1
						then c
						elseif #ys == 1 then label(i)
						else `{label(i)} {c}`
					local at = index[name]
					if at then
						values[at] += v
					else
						table.insert(latest, name)
						table.insert(values, v)
						index[name] = #values
					end
				end
			end
		end
		for n, name in latest do
			local points = history.series[name]
			if points == nil then
				points = {}
				history.series[name] = points
				table.insert(history.order, name)
			end
			table.insert(points, { now, values[n] })
			while #points > ask.last do
				table.remove(points, 1)
			end
		end
		local series: { draw.Series } = {}
		for _, name in greatest(history.order, history.series) do
			table.insert(series, { name = name, points = history.series[name] })
		end
		return {
			kind = if kind == "" then "line" else kind,
			series = series,
			x = "time",
			log = ask.log,
			unit = unit,
			about = `{table.concat(ys, ", ")} over time: {some(latest, values, unit)}`,
			seen = seen,
			reason = `in a watch, each run adds a point: a line a {if #tbl.rows > 1
				then "row"
				else "number"}, over time{asked}`,
		},
			nil
	end

	-- Over a time or another column: a line a number, or with rows named
	-- by a column whose names come again (a host a row, at each time), a
	-- line a name.
	local over_column = time ~= nil or (over ~= nil and kind ~= "bar")
	if over_column then
		local x = (time or over) :: string
		local split: string? = if names and (by ~= nil or repeats(tbl, names)) then names else nil
		local found: { [string]: { { number } } } = {}
		local order: { string } = {}
		local dated = false
		for _, row in tbl.rows do
			local at, is_time = x_of(row[x] or "")
			for _, c in ys do
				local v = tables.number(row[c] or "")
				if at and v then
					local name = if not split
						then c
						elseif #ys == 1 then row[split] or ""
						else `{row[split] or ""} {c}`
					if found[name] == nil then
						found[name] = {}
						table.insert(order, name)
					end
					table.insert(found[name], { at, v })
					dated = dated or is_time
				end
			end
		end
		for _, points in found do
			table.sort(points, function(a: { number }, b: { number }): boolean
				return (a[1] :: number) < (b[1] :: number)
			end)
		end
		local series: { draw.Series } = {}
		for _, name in greatest(order, found) do
			table.insert(series, { name = name, points = found[name] })
		end
		local lines = if split then `a line for each {split}` else "a line a number column"
		return {
			kind = if kind == "" then "line" else kind,
			series = series,
			x = if dated then "time" else "number",
			log = ask.log,
			unit = unit,
			about = `{table.concat(ys, ", ")} over {x}{if split then " by " .. split else ""}`,
			seen = seen,
			reason = `{if time then x .. " holds times" else "over " .. x}: {lines} along it{asked}`,
		},
			nil
	end

	-- Two numbers and nothing to name them by: one against the other.
	if kind == "scatter" or (kind == "" and not named and #ys == 2) then
		if #ys < 2 then
			return nil, "scatter needs two number columns, x then y"
		end
		local points: { { number } } = {}
		for _, row in tbl.rows do
			local x, y = tables.number(row[ys[1]] or ""), tables.number(row[ys[2]] or "")
			if x and y then
				table.insert(points, { x, y })
			end
		end
		return {
			kind = "scatter",
			series = { { name = `{ys[2]} by {ys[1]}`, points = points } },
			x = "number",
			log = ask.log,
			unit = if #ys > 1 then unit_of(ys[2]) else unit,
			about = `{ys[2]} against {ys[1]}, {#points} points`,
			seen = seen,
			reason = `two number columns and nothing to name the rows by: one against the other{asked}`,
		},
			nil
	end

	-- Something to name the rows by: a bar each.
	if kind == "bar" or (kind == "" and named) then
		local labels: { string } = {}
		for i in tbl.rows do
			table.insert(labels, label(i))
		end
		local series: { draw.Series } = {}
		for _, c in ys do
			local points: { { number } } = {}
			for i, row in tbl.rows do
				points[i] = { i, tables.number(row[c] or "") or 0 }
			end
			table.insert(series, { name = c, points = points, unit = unit_of(c) })
		end
		local first: { number } = {}
		for i in tbl.rows do
			first[i] = series[1].points[i][2]
		end
		return {
			kind = "bar",
			series = series,
			labels = labels,
			x = "index",
			stacked = ask.stacked,
			unit = unit,
			about = `{table.concat(ys, ", ")}{if names then " by " .. names else ""}: {some(
				labels,
				first,
				unit
			)}`,
			seen = seen,
			reason = `the rows have names ({names or "their words"}): a bar each, of {table.concat(
				ys,
				" and "
			)}{asked}`,
		},
			nil
	end

	-- Numbers alone: a line each, row by row.
	local series: { draw.Series } = {}
	for _, c in ys do
		local points: { { number } } = {}
		for i, row in tbl.rows do
			local v = tables.number(row[c] or "")
			if v then
				table.insert(points, { i, v })
			end
		end
		table.insert(series, { name = c, points = points })
	end
	return {
		kind = if kind == "" then "line" else kind,
		series = series,
		x = "index",
		log = ask.log,
		unit = unit,
		about = `{table.concat(ys, ", ")}, {#tbl.rows} rows`,
		seen = seen,
		reason = `numbers and nothing to name the rows by: a line a column, row by row{asked}`,
	},
		nil
end

return M
