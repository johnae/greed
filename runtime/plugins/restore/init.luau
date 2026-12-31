-- Session restore: a session remembers the files open and where the cursor
-- was, and its tabs: their panes, what those show, and the terminals in
-- them (the same ones, when another greed took this session's place;
-- otherwise run again, unless what they ran is risky; then a shell). It opens
-- them again when it starts, unless it was quit: then it starts clean,
-- except with `restore-after-quit` or after an upgrade. Written down when
-- it starts and quits and when a file is opened, closed or saved, per
-- session name in the cache, so it only works for editors running as a
-- session (which `greed` is, unless GREED_NO_SESSION is set).

local greed = require("@greed")
local core = require("@core")
local saved_layouts = require("@panes").saved

greed.option.define({
	name = "restore-session",
	doc = "Open the files a session had open when it starts again after it ended without being quit, as in a crash or a restart",
	default = true,
})

greed.option.define({
	name = "restore-after-quit",
	doc = "Restore a session when it starts again after it was quit, too",
	default = false,
})

type Saved = {
	files: { string },
	shown: string?,
	cursor: number?,
	--- Its tabs, as `panes.saved` describes one.
	tabs: { any }?,
	--- Whether the session was quit, rather than ending some other way.
	quit: boolean?,
}

local M = {}

--- The session whose files are remembered; nil when the editor isn't one.
function M.name(): string?
	return greed.session.current()
end

--- Whether the session was started fresh, without restoring.
function M.fresh(): boolean
	return greed.session.fresh()
end

--- Whether the session was started to be restored even after a quit, as
--- for an upgrade.
function M.restoring(): boolean
	return greed.session.restoring()
end

--- Whether the session has started and restored what it would: until
--- then, opening a file doesn't write down what's open, which would lose
--- what's to be restored.
M.started = false

local function file(): string?
	local name = M.name()
	local cache = greed.fs.dirs().cache
	if name == nil or cache == nil then
		return nil
	end
	return `{cache}/sessions/{name}.json`
end

-- The tabs, described to open again.
local function shown_tabs(): { any }
	local out = {}
	for _, tab in greed.tab.list() do
		table.insert(out, saved_layouts.describe(tab.id, true))
	end
	return out
end

--- Writes down the open files and tabs, and with `quit` that the session
--- was quit.
function M.save(quit: boolean?)
	local path = file()
	if path == nil or greed.option.get("restore-session") ~= true then
		return
	end
	local files: { string } = {}
	for _, buffer in greed.buffers() do
		local p = buffer:path()
		if p and buffer:kind() == "file" then
			table.insert(files, p)
		end
	end
	table.sort(files)
	local view = greed.view()
	local main = view:buffer():path()
	greed.fs.write(
		path,
		greed.json.encode({
			files = greed.json.array(files),
			shown = main,
			cursor = main and view:cursor(),
			tabs = shown_tabs(),
			quit = quit or nil,
		})
	)
end

-- What a Greed that held several projects in a session wrote down (before
-- 0.6), as this one does: the project the session is for. The others are
-- named once, to go to.
local function from_several(saved: any): Saved?
	local root = greed.project.current().root
	local own: any = nil
	local others: { string } = {}
	for _, project in saved.projects do
		if project.root == root then
			own = project
		elseif #project.files > 0 then
			table.insert(others, core.project.tilde(project.root))
		end
	end
	if #others > 0 then
		greed.echo(`a session is for one project now: space P goes to {table.concat(others, ", ")}`)
	end
	return own
		and {
			files = own.files,
			shown = own.shown,
			cursor = own.cursor,
			tabs = own.tabs,
			quit = saved.quit,
		}
end

local function read(): Saved?
	local path = file()
	local text = path and greed.fs.read(path)
	if text == nil then
		return nil
	end
	local saved = greed.json.decode(text)
	if type(saved) ~= "table" then
		return nil
	elseif type(saved.projects) == "table" then
		return from_several(saved)
	end
	return if type(saved.files) == "table" then saved else nil
end

-- Opens the files, and shows the one shown if the session wasn't started
-- with another.
local function reopen(saved: Saved)
	local before = greed.view():buffer():path()
	for _, path in saved.files do
		if greed.fs.stat(path) then
			greed.open(path)
		end
	end
	if before then
		greed.open(before)
	elseif saved.shown and greed.fs.stat(saved.shown) then
		local view = greed.view()
		greed.open(saved.shown)
		view:set_cursor(math.min(saved.cursor or 0, view:buffer():len()))
	end
end

-- `tree` (a tab, as described) with each terminal that ran something risky
-- (`core.risk`) made a plain shell, so starting again doesn't run it.
local function safe(tree: any): any
	if type(tree.children) == "table" then
		for _, child in tree.children do
			safe(child)
		end
	elseif type(tree.terminal) == "table" and core.risk.of(table.concat(tree.terminal, " ")) then
		tree.terminal = true
	end
	return tree
end

-- Opens the tabs again: the first in the tab shown, unless that shows a
-- file the session was started with (`keep_shown`). A single tab showing
-- one file is what `reopen` did already.
local function reopen_tabs(saved: Saved, keep_shown: boolean)
	local list = saved.tabs
	if list == nil or #list == 0 then
		return
	end
	local only = list[1]
	if #list == 1 and only.children == nil and only.terminal == nil then
		return
	end
	local start = greed.tab.current().id
	for i, tree in list do
		local problem = saved_layouts.open_saved(safe(tree), { here = i == 1 and not keep_shown })
		if problem then
			greed.echo(`restoring a tab: {problem}`)
		end
	end
	greed.tab.switch(start)
end

-- Opens the files and tabs. A file the session was started with stays
-- shown.
local function reopen_all(saved: Saved)
	local started_with_file = greed.view():buffer():path() ~= nil
	reopen(saved)
	reopen_tabs(saved, started_with_file)
end

--- Opens what `save` wrote down, unless the session was quit (see
--- `restore-after-quit`).
function M.restore()
	local wanted = greed.option.get("restore-session") == true and not M.fresh()
	local saved = if wanted then read() else nil
	local after_quit = greed.option.get("restore-after-quit") == true or M.restoring()
	-- Files opened along the way are written down once it's done, and what
	-- the session starts with is too, for when it ends without quitting.
	local ok, err = true, nil
	if saved and (after_quit or not saved.quit) then
		ok, err = pcall(reopen_all, saved)
	end
	M.started = true
	M.save()
	if not ok then
		error(err, 0)
	end
end

-- What's open now, for a session that ends without quitting.
local function changed()
	if M.started then
		M.save()
	end
end

greed.on("editor.started", M.restore)
greed.on("editor.quitting", function()
	M.save(true)
end)
greed.on("buffer.saved", function()
	M.save()
end)
greed.on("buffer.opened", changed)
greed.on("buffer.closed", changed)

return M
