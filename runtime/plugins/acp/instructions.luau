--!strict
-- Instructions for Greed's own agents (and the watchers and helpers it
-- starts): yours for every project, `AGENTS.md` in Greed's config folder,
-- then the project's, `AGENTS.md` (or `CLAUDE.md`) at its root. Either can
-- take in other files with `@path`, as Claude Code's CLAUDE.md does, the
-- project's only those in the project: a repository you cloned mustn't get
-- at your files by naming them.

local greed = require("@greed")
local core = require("@core")

local M = {}

--- The most of all the instructions an agent is given, in bytes.
M.MAX = 60000

--- How deep files may take in files that take in files.
M.DEPTH = 5

-- The files a project's instructions are in, the first one there counting.
local PROJECT = { "AGENTS.md", "CLAUDE.md", ".github/copilot-instructions.md" }

-- Whether `word`, what follows an `@`, names a file rather than, say, a
-- person: it's a path (with a slash, or `~`) or a file with an extension.
local function looks_like_path(word: string): boolean
	return string.find(word, "/", 1, true) ~= nil or string.match(word, "^[%w%-_]+%.%w+$") ~= nil
end

export type Read = {
	--- The text, its `@path`s replaced by what those files hold.
	text: string,
	--- Every file read, the first one first.
	files: { string },
}

-- Everything one reading shares: what it read, what's left of its size, and
-- the folder it stays in, if it does.
type Reading = {
	out: Read,
	seen: { [string]: boolean },
	budget: { left: number },
	within: string?,
}

local read: (path: string, depth: number, reading: Reading) -> string?

-- What `word`, the text after an `@` in a file in `dir`, becomes: the file
-- it names taken in, or nil for no change. A sentence's full stop or comma
-- after it isn't part of the path.
local function take_in(word: string, dir: string, depth: number, reading: Reading): string?
	local name, rest = string.match(word, "^(.-)([%.,;:!%?%)]*)$")
	if name == nil or rest == nil or not looks_like_path(name) then
		return nil
	end
	local found = read(core.project.resolve(name, dir), depth + 1, reading)
	return if found then found .. rest else nil
end

-- `piece`, text outside `code`, with its `@path`s taken in.
local function take_ins_in(piece: string, dir: string, depth: number, reading: Reading): string
	local out = {}
	local from = 1
	while true do
		local at, stop, word = string.find(piece, "@(%S+)", from)
		if at == nil or stop == nil or word == nil then
			break
		end
		-- Only at the start of a word, so mail addresses stay.
		local starts = at == 1 or string.match(string.sub(piece, at - 1, at - 1), "%s") ~= nil
		local found = if starts then take_in(word, dir, depth, reading) else nil
		table.insert(out, string.sub(piece, from, at - 1))
		table.insert(out, found or string.sub(piece, at, stop))
		from = stop + 1
	end
	table.insert(out, string.sub(piece, from))
	return table.concat(out)
end

-- `line` with its `@path`s taken in, outside `code` spans.
local function take_ins(line: string, dir: string, depth: number, reading: Reading): string
	local pieces = string.split(line, "`")
	for i = 1, #pieces, 2 do
		pieces[i] = take_ins_in(pieces[i], dir, depth, reading)
	end
	return table.concat(pieces, "`")
end

-- Reads `path`, its `@path`s taken in, as long as the reading's size
-- leaves room; a file already read, one too deep, or one really outside the
-- folder the reading stays in, is left as its `@path`.
function read(path: string, depth: number, reading: Reading): string?
	if reading.seen[path] or depth > M.DEPTH or reading.budget.left <= 0 then
		return nil
	end
	if reading.within and not core.project.really_inside(path, reading.within) then
		return nil
	end
	local text = greed.fs.read(path)
	if text == nil then
		return nil
	end
	reading.seen[path] = true
	table.insert(reading.out.files, path)
	text = string.sub(text, 1, reading.budget.left)
	reading.budget.left -= #text
	local dir = string.match(path, "^(.*)/[^/]*$") or "/"
	local lines = string.split(text, "\n")
	local fenced = false
	for i, line in lines do
		if string.match(line, "^%s*```") or string.match(line, "^%s*~~~") then
			fenced = not fenced
		elseif not fenced then
			lines[i] = take_ins(line, dir, depth, reading)
		end
	end
	return table.concat(lines, "\n")
end

--- The file at `path` with what its `@path`s name taken in, and the files
--- read; nil if there's no such file. `budget` is shared between calls, so
--- all the files together stay within `M.MAX`. With `within`, only files
--- really in that folder are read, links followed.
function M.read(path: string, budget: { left: number }?, within: string?): Read?
	local out: Read = { text = "", files = {} }
	local text = read(
		path,
		1,
		{ out = out, seen = {}, budget = budget or { left = M.MAX }, within = within }
	)
	if text == nil then
		return nil
	end
	out.text = text
	return out
end

--- Your instructions for agents, in Greed's config folder.
function M.yours(): string?
	local config = greed.fs.dirs().config
	return if config then `{config}/AGENTS.md` else nil
end

--- What an agent working in the project at `root` is told to follow, yours
--- first and the project's after, which win where the two disagree, and
--- the files read; nil when there's none.
function M.of(root: string): Read?
	local budget = { left = M.MAX }
	local parts, files = {}, {}
	local function add(heading: string, found: Read?)
		if found then
			table.insert(parts, `{heading}\n\n{found.text}`)
			table.move(found.files, 1, #found.files, #files + 1, files)
		end
	end
	local own = M.yours()
	add("The user's own instructions for agents follow.", if own then M.read(own, budget) else nil)
	for _, name in PROJECT do
		local found = M.read(`{root}/{name}`, budget, root)
		if found then
			add(
				`The project's instructions for agents ({name}) follow; they win where the user's own disagree.`,
				found
			)
			break
		end
	end
	if #parts == 0 then
		return nil
	end
	return { text = table.concat(parts, "\n\n"), files = files }
end

return M
