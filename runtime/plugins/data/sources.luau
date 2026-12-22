-- The data sources this plugin gives (see `core.data`): `csv`, a CSV file
-- or the block's own lines; `sqlite`, a query over a SQLite database by
-- the sqlite3 program; `psql`, a query over PostgreSQL by psql; `command`, what
-- a shell command prints, read as JSON, CSV or columns. A query's `@name`s
-- are the document's values, bound as parameters by the program (for `command`,
-- environment variables), never pasted into the query. The databases open
-- read-only unless the block says `write=true`.

local greed = require("@greed")
local core = require("@core")
local shell = require("@shell")

type Table = core.DataTable
type Ask = core.DataAsk

local M = {}

-- How long a query may take before it's stopped, in milliseconds.
local TIMEOUT = 10000

greed.option.define({
	name = "data-sqlite3",
	needs = "proc",
	default = "sqlite3",
	doc = "The sqlite3 program the sqlite data source runs",
})

greed.option.define({
	name = "data-psql",
	needs = "proc",
	default = "psql",
	doc = "The psql program the psql data source runs",
})

-- `name` (a block's `path=` or `db=`) as a path: from the document's
-- folder unless it's absolute or from your home.
local function path_of(ask: Ask, name: string): string
	if string.sub(name, 1, 1) == "/" then
		return name
	end
	local home = greed.fs.dirs().home
	if home and string.sub(name, 1, 2) == "~/" then
		return home .. string.sub(name, 2)
	end
	return if ask.dir then `{ask.dir}/{name}` else name
end

-- What listens for each watched file to change.
local listening: { [string]: { () -> () } } = {}

greed.on("file.changed", function(event: greed.FileChanged)
	core.registry.tell(listening[event.path] or {})
end)

-- Calls `changed` when the file at `path` changes; gives what stops it.
local function on_change(path: string, changed: () -> ()): () -> ()
	greed.fs.watch(path)
	local list = listening[path] or {}
	listening[path] = list
	return core.registry.put(list, changed)
end

-- `t`'s rows from `ask.offset`, at most `ask.limit`, and whether there
-- are more; all of them without a limit.
local function page(t: Table, ask: Ask): Table
	local limit = ask.limit
	if limit == nil then
		return t
	end
	local from = (ask.offset or 0) + 1
	local rows = table.move(t.rows, from, math.min(from + limit - 1, #t.rows), 1, {})
	return { columns = t.columns, rows = rows, more = #t.rows >= from + limit, things = t.things }
end

-- `text` (CSV with a header) as a table, or why not.
local function from_csv(text: string): (Table?, string?)
	if string.match(text, "^%s*$") then
		return { columns = {}, rows = {} }, nil
	end
	local read = shell.tables.csv(text)
	if read == nil then
		return nil, "that isn't CSV"
	end
	return core.data.from_text(read), nil
end

-- `query` with each `@name` in it given to `each`, which says what goes
-- in its place. One right after another `@` is an operator (Postgres's
-- `@@`), not a value.
local function each_param(query: string, each: (name: string) -> string): string
	local out: { string } = {}
	local at = 1
	while true do
		local from, to, name = string.find(query, "@([%a_][%w_]*)", at)
		if from == nil or to == nil then
			break
		end
		table.insert(out, string.sub(query, at, from - 1))
		local operator = from > 1 and string.sub(query, from - 1, from - 1) == "@"
		table.insert(out, if operator then string.sub(query, from, to) else each(name :: string))
		at = to + 1
	end
	table.insert(out, string.sub(query, at))
	return table.concat(out)
end

--- The `@name`s in `query`, each once, in order: the values it binds.
function M.params(query: string): { string }
	local seen: { [string]: boolean } = {}
	local out: { string } = {}
	each_param(query, function(name: string): string
		if not seen[name] then
			seen[name] = true
			table.insert(out, name)
		end
		return ""
	end)
	return out
end

-- `query` read `limit` rows (and one more, to tell there are more) from
-- `offset`, when it's a SELECT and the ask has a limit; else as it is.
local function paged(query: string, ask: Ask): string
	local q = string.gsub(query, "[%s;]+$", "")
	local lower = string.lower(q)
	local limit = ask.limit
	if
		limit == nil
		or not (string.match(lower, "^%s*select%f[%W]") or string.match(lower, "^%s*with%f[%W]"))
	then
		return q .. ";"
	end
	return `SELECT * FROM (\n{q}\n) LIMIT {limit + 1} OFFSET {ask.offset or 0};`
end

-- What a program printed as CSV, cut to the ask's page.
local function read_csv_output(text: string, ask: Ask): (Table?, string?)
	local t, why = from_csv(text)
	if t == nil then
		return nil, why
	end
	-- The query read one row past the page, so it's known there are more.
	local limit = ask.limit
	if limit and #t.rows > limit then
		t.rows = table.move(t.rows, 1, limit, 1, {})
		t.more = true
	end
	return t, nil
end

-- What went wrong running a program: its first line of errors, else how
-- it ended.
local function failed(name: string, ran: any): string
	local first = string.match(ran.stderr or "", "^%s*([^\n]+)")
	return first or `{name} ended with {ran.code}`
end

-- `value` as a SQL literal, for sqlite3's `.parameter set`.
local function sql_literal(value: any): (string?, string?)
	if value == nil then
		return "NULL", nil
	elseif type(value) == "number" then
		return core.data.show(value), nil
	elseif type(value) == "boolean" then
		return if value then "1" else "0", nil
	elseif type(value) == "string" then
		return "'" .. string.gsub(value, "'", "''") .. "'", nil
	end
	return nil, `a {type(value)} can't be a query's value`
end

--- `query` and its values as sqlite3 reads them on its input: each value
--- set as a parameter, then the query. A value is a SQL literal inside a
--- quoted argument, so nothing in it reads as SQL.
function M.sqlite_input(query: string, values: { [string]: any }): (string?, string?)
	local lines = { ".parameter init" }
	for _, name in M.params(query) do
		local literal, why = sql_literal(values[name])
		if literal == nil then
			return nil, `@{name}: {why}`
		end
		local quoted = string.gsub(literal, '[\\"]', "\\%0")
		quoted = string.gsub(quoted, "\n", "\\n")
		table.insert(lines, `.parameter set @{name} "{quoted}"`)
	end
	table.insert(lines, query)
	return table.concat(lines, "\n") .. "\n", nil
end

--- `query` for psql: each `@name` as psql's quoted variable `:'name'`,
--- and the `-v name=value` arguments setting them.
function M.psql_args(query: string, values: { [string]: any }): (string, { string }?, string?)
	local args: { string } = {}
	for _, name in M.params(query) do
		local value = values[name]
		if type(value) == "table" or type(value) == "function" then
			return query, nil, `@{name}: a {type(value)} can't be a query's value`
		end
		table.insert(args, "-v")
		table.insert(args, `{name}={if value == nil then "" else core.data.show(value)}`)
	end
	local rewritten = each_param(query, function(name: string): string
		return `:'{name}'`
	end)
	return rewritten, args, nil
end

core.data.source({
	name = "csv",
	doc = "A CSV file with a header, path=FILE beside the document, or the block's own lines",
	read = function(ask: Ask): (Table?, string?)
		local name = ask.args.path
		local text = ask.body
		if name then
			local read = greed.fs.read(path_of(ask, name))
			if read == nil then
				return nil, `can't read {name}`
			end
			text = read
		end
		local t, why = from_csv(text)
		return if t then page(t, ask) else nil, why
	end,
	watch = function(ask: Ask, changed: () -> ()): () -> ()
		local name = ask.args.path
		return if name then on_change(path_of(ask, name), changed) else function() end
	end,
})

core.data.source({
	name = "sqlite",
	doc = "A query over the SQLite database db=FILE, by sqlite3; @name is the document's value",
	runs = true,
	-- sqlite3 opens it read-only and safe, which leaves its own commands
	-- (`.output`, `.shell`) the only way to do more.
	looks = function(ask: Ask): boolean
		return ask.args.write ~= "true" and not string.find("\n" .. ask.body, "[\r\n]%s*%.")
	end,
	read = function(ask: Ask): (Table?, string?)
		local db = ask.args.db
		if db == nil then
			return nil, "sqlite needs db=FILE"
		end
		local input, why = M.sqlite_input(paged(ask.body, ask), ask.values)
		if input == nil then
			return nil, why
		end
		local command = { greed.option.get("data-sqlite3") :: string, "-safe", "-csv", "-header" }
		if ask.args.write ~= "true" then
			table.insert(command, "-readonly")
		end
		table.insert(command, path_of(ask, db))
		local ran, err =
			greed.process.run(command, { stdin = input, timeout = TIMEOUT, cwd = ask.dir })
		if ran == nil then
			return nil, `sqlite3 didn't start: {err}`
		elseif ran.timed_out then
			return nil, "the query took longer than 10 seconds"
		elseif ran.code ~= 0 or ran.stderr ~= "" then
			return nil, failed("sqlite3", ran)
		end
		return read_csv_output(ran.stdout, ask)
	end,
	watch = function(ask: Ask, changed: () -> ()): () -> ()
		local db = ask.args.db
		return if db then on_change(path_of(ask, db), changed) else function() end
	end,
})

core.data.source({
	name = "psql",
	doc = "A query over PostgreSQL by psql, db=CONNECTION (else psql's own settings); @name is the document's value",
	runs = true,
	read = function(ask: Ask): (Table?, string?)
		local query, args, why = M.psql_args(paged(ask.body, ask), ask.values)
		if args == nil then
			return nil, why
		end
		local command = {
			greed.option.get("data-psql") :: string,
			"-X",
			"-q",
			"--csv",
			"-v",
			"ON_ERROR_STOP=1",
		}
		if ask.args.db then
			table.insert(command, "-d")
			table.insert(command, ask.args.db)
		end
		table.move(args, 1, #args, #command + 1, command)
		table.insert(command, "-f")
		table.insert(command, "-")
		local env: { [string]: string | false } = {}
		if ask.args.write ~= "true" then
			env.PGOPTIONS = "-c default_transaction_read_only=on"
		end
		local ran, err = greed.process.run(
			command,
			{ stdin = query, env = env, timeout = TIMEOUT, cwd = ask.dir }
		)
		if ran == nil then
			return nil, `psql didn't start: {err}`
		elseif ran.timed_out then
			return nil, "the query took longer than 10 seconds"
		elseif ran.code ~= 0 then
			return nil, failed("psql", ran)
		end
		return read_csv_output(ran.stdout, ask)
	end,
})

--- `body` as sh runs it, each `@name` in it `"$name"` with its value from
--- `values` in the environment, so nothing in a value runs. A list is one
--- word an item, `"$name_1" "$name_2"`. Gives the command and the
--- environment, or nil and why not.
function M.shell(
	body: string,
	values: { [string]: any }
): ({ string }?, { [string]: string | false }, string?)
	local env: { [string]: string | false } = {}
	local words: { [string]: string } = {}
	for _, name in M.params(body) do
		local value = values[name]
		if type(value) == "table" and #value == 0 and next(value) ~= nil then
			return nil, env, `@{name}: a record can't be a command's value, only a list or a value`
		elseif type(value) == "table" then
			local each: { string } = {}
			for i, item in ipairs(value :: { any }) do
				if type(item) == "table" or type(item) == "function" then
					return nil, env, `@{name}: a list of {type(item)}s can't be a command's value`
				end
				env[`{name}_{i}`] = core.data.show(item)
				table.insert(each, `"${name}_{i}"`)
			end
			words[name] = table.concat(each, " ")
		elseif type(value) == "function" then
			return nil, env, `@{name}: a function can't be a command's value`
		else
			env[name] = if value == nil then "" else core.data.show(value)
		end
	end
	local command = each_param(body, function(name: string): string
		return words[name] or '"$' .. name .. '"'
	end)
	return { "sh", "-c", command }, env, nil
end

-- What `line` printed as a table of text cells: JSON (an array of
-- objects, or an object a line), what a plugin's parser for the command
-- or the shell's look for columns finds (`shell.tables.parse`, so plain
-- `jj log` is its changes), or CSV with a header. Nothing, or an empty
-- JSON array, is a table without rows.
local function from_output(text: string, line: string): (shell.Table?, string?)
	if string.match(text, "^%s*$") or string.match(text, "^%s*%[%s*%]%s*$") then
		return { columns = {}, rows = {} }, nil
	end
	local read = if string.match(text, "^%s*[%[{]") then shell.tables.from_json(text) else nil
	read = read or shell.tables.parse(text, line)
	if read == nil and string.find(text, ",", 1, true) then
		read = shell.tables.csv(text)
	end
	if read == nil then
		return nil, "its output isn't a table (JSON, CSV or columns)"
	end
	return read, nil
end

local SEPARATORS: { [string]: string } = { tab = "\t", ["\\t"] = "\t" }

-- `text`, a line a row, under the columns `names` gives ("ID, AUTHOR,
-- DESC"), its fields split at `sep` ("tab", "|", ...) or else at runs of
-- spaces. The last column takes the rest of the line, separators and all.
local function named_columns(text: string, names: string, sep: string?): shell.Table
	local columns: { string } = {}
	for _, name in string.split(names, ",") do
		local trimmed = core.text.trim(name)
		if trimmed ~= "" then
			table.insert(columns, trimmed)
		end
	end
	local split = if sep and sep ~= "" then SEPARATORS[sep] or sep else nil
	local rows: { { [string]: string } } = {}
	for _, line in core.text.split_lines(text) do
		if not string.match(line, "%S") then
			continue
		end
		local row: { [string]: string } = {}
		local rest = if split then line else core.text.trim(line)
		for i, name in columns do
			local cell = rest
			if i < #columns then
				local at, after
				if split then
					at, after = string.find(rest, split, 1, true)
				else
					at, after = string.find(rest, "%s+")
				end
				if at == nil or after == nil then
					rest = ""
				else
					cell = string.sub(rest, 1, at - 1)
					rest = string.sub(rest, after + 1)
				end
			end
			-- An empty field is an empty cell.
			if cell ~= "" then
				row[name] = cell
			end
		end
		table.insert(rows, row)
	end
	return { columns = columns, rows = rows }
end

-- `body` as it ran, each `@name` its value quoted for sh, for reading
-- what the command is about (the shell's kinds read a pod's namespace
-- from `-n`).
local function filled(body: string, values: { [string]: any }): string
	return each_param(body, function(name: string): string
		local value = values[name]
		if type(value) == "table" then
			local words: { string } = {}
			for _, item in ipairs(value :: { any }) do
				table.insert(words, shell.quote(core.data.show(item)))
			end
			return table.concat(words, " ")
		end
		return shell.quote(if value == nil then "" else core.data.show(value))
	end)
end

-- `read`, what `line` printed, as values, each row the thing the shell's
-- kinds say it is when one reads them (`shell.things`): `kubectl get
-- pods` rows are pods, with the pods' actions.
local function with_things(read: shell.Table, line: string, ask: Ask): Table
	local t = core.data.from_text(read)
	local things = shell.things({
		command = line,
		cwd = ask.dir or greed.fs.cwd(),
		env = {},
		table = read,
	})
	if next(things) then
		local by_row: { [{ [string]: any }]: core.DataThing } = {}
		for index, thing in things do
			by_row[t.rows[index]] = thing
		end
		t.things = by_row
	end
	return t
end

core.data.source({
	name = "command",
	doc = 'What the block\'s command prints, by sh, read as the shell reads output: JSON, CSV, columns or what a plugin knows it prints, its rows the things Greed knows (or, with columns="A,B" and sep="tab", a line a row under those columns); @name is the document\'s value, as $name',
	runs = true,
	read = function(ask: Ask): (Table?, string?)
		local command, env, why = M.shell(ask.body, ask.values)
		if command == nil then
			return nil, why
		end
		local ran, err = greed.process.run(command, { env = env, timeout = TIMEOUT, cwd = ask.dir })
		if ran == nil then
			return nil, `sh didn't start: {err}`
		elseif ran.timed_out then
			return nil, "the command took longer than 10 seconds"
		elseif ran.code ~= 0 then
			return nil, failed("sh", ran)
		end
		local line = filled(ask.body, ask.values)
		local read: shell.Table?, unread: string? = nil, nil
		if ask.args.columns then
			read = named_columns(ran.stdout, ask.args.columns, ask.args.sep)
		else
			read, unread = from_output(ran.stdout, line)
			-- Plain lines, like what `hostname` prints, are a column of their
			-- own; JSON that doesn't read stays a mistake to see.
			if read == nil and not string.match(ran.stdout, "^%s*[%[{]") then
				read, unread = named_columns(ran.stdout, "LINE"), nil
			end
		end
		return if read then page(with_things(read, line, ask), ask) else nil, unread
	end,
})

return M
