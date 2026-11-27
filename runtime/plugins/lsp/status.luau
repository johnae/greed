-- The language server in the status line: its name while it runs, what
-- it's working on as it reports progress (`rust-analyzer: indexing 40%`),
-- and whether it's starting, not answering, failed, stopped, waiting for
-- you to `:trust` the project or not installed; then the servers running
-- beside it, by name (`· eslint`). Each project has its own servers, so
-- each buffer shows its own.

local greed = require("@greed")
local core = require("@core")
local statusline = require("@statusline")

local M = {}

-- Work each server reports, by progress token, in the order it began; by
-- server, as `M.key` names them.
type Work = { token: string, title: string, message: string?, percentage: number? }
local working: { [string]: { Work } } = {}
-- The program each language's server runs, false when none is installed;
-- looked up once per language, as finding programs reads folders.
local programs: { [string]: string | false } = {}
-- Servers that have answered, so one not answering now means it stopped.
local seen: { [string]: boolean } = {}

--- How long, in ms, a server may take to answer as it starts before the
--- status line says it isn't answering.
M.patience = 30000

-- When each server not answering yet was first seen starting, by key.
local since: { [string]: number } = {}

-- Whether the server `key` names has been starting longer than
-- `M.patience`; the first time, it wakes then to draw the status again.
local function waited(key: string): boolean
	local now = greed.now()
	local first = since[key]
	if first == nil then
		since[key] = now
		local patience = M.patience
		greed.spawn(function()
			greed.sleep(patience + 1)
		end)
		return false
	end
	return now - first > M.patience
end

local function program(language: string): string | false
	local known: (string | false)? = programs[language]
	if known ~= nil then
		return known
	end
	local found: string | false = false
	local commands: { { string } } = greed.lsp.servers()[language] or {}
	for _, command in commands do
		if greed.which(command[1]) then
			found = core.project.basename(command[1]) or command[1]
			break
		end
	end
	programs[language] = found
	return found
end

--- What names `language`'s server in `root`, for `progress` and `work`:
--- its main one, or the one called `name` beside it.
function M.key(language: string, root: string?, name: string?): string
	local which = if name and name ~= language then `{language}/{name}` else language
	return if root then `{which} {root}` else which
end

--- Takes in a `$/progress` notification from the server `key` names.
function M.progress(key: string, params: any)
	local token, value = tostring(params.token), params.value or {}
	local list: { Work } = working[key] or {}
	working[key] = list
	local at
	for i, work in list do
		if work.token == token then
			at = i
		end
	end
	if value.kind == "begin" then
		table.insert(list, {
			token = token,
			title = value.title or "",
			message = value.message,
			percentage = value.percentage,
		})
	elseif value.kind == "report" and at then
		list[at].message = value.message or list[at].message
		list[at].percentage = value.percentage or list[at].percentage
	elseif value.kind == "end" and at then
		table.remove(list, at)
	end
end

--- What the status line shows for `buffer`'s server, or nil without one.
function M.text(buffer: greed.Buffer): string?
	local language = buffer:language()
	-- Servers start only for files, so a buffer without a path, like an
	-- agent's transcript, has none to show.
	if language == nil or buffer:path() == nil then
		return nil
	end
	local commands = greed.lsp.servers()[language]
	if commands == nil then
		return nil
	end
	local name: string | false = program(language)
	if not name then
		local wanted = commands[1]
		return `{wanted and wanted[1] or "server"} not installed`
	end
	-- Held back in a project you haven't trusted, as it would run the
	-- project's code: it says how to let it start.
	if greed.lsp.waits(buffer) then
		return `{name} waits for :trust`
	end
	local root = greed.lsp.root(buffer)
	local key = M.key(language, root)
	if greed.lsp.capabilities(buffer) == nil then
		-- A server that stopped took its work with it.
		working[key] = nil
		for _, failed in greed.lsp.failures() do
			if failed.language == language and failed.name == language and failed.root == root then
				return `{name} failed, see :health`
			end
		end
		if seen[key] then
			return `{name} stopped`
		end
		return if waited(key) then `{name} not answering, see :health` else `{name} starting`
	end
	seen[key] = true
	since[key] = nil
	local work = M.work(key)
	local text = if work then `{name}: {work}` else name
	-- The servers running beside it, by name, with their work.
	local roots: { [number]: string } = {}
	for _, running in greed.lsp.running() do
		roots[running.id] = running.root
	end
	for _, other in greed.lsp.servers_of(buffer) do
		if other.name ~= language then
			local busy = M.work(M.key(language, roots[other.id], other.name))
			text ..= if busy then ` · {other.name}: {busy}` else ` · {other.name}`
		end
	end
	return text
end

--- What the server `key` names is working on, e.g. "indexing 3/10 40%",
--- or nil when it's idle. The oldest work shows.
function M.work(key: string): string?
	local work = (working[key] or {})[1]
	if work == nil then
		return nil
	end
	local what = string.lower(work.title)
	if work.message and work.message ~= "" then
		what ..= ` {work.message}`
	end
	if work.percentage then
		what ..= ` {math.floor(work.percentage)}%`
	end
	return what
end

greed.lsp.on_notification("$/progress", function(params, language, root, _server, name)
	M.progress(M.key(language, root, name), params)
end)

-- A server installed since gets found the next time a file opens.
greed.on("buffer.opened", function()
	table.clear(programs)
end)

statusline.add("right", "server", function(ctx)
	return M.text(ctx.buffer)
end, "style")

return M
