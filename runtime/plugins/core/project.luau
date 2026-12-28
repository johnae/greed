-- Projects: the folders being worked on. The editor can have several open,
-- each with its own main view and panels; `:project PATH` opens one (or
-- switches to it), `:project-close` closes the shown one, `:session` goes to
-- another session (each runs in its own process), and `space P` picks
-- between projects and sessions.
--
-- Other folders can be added to a project (`:project-add PATH`), like the
-- library an app uses: searching, picking files and agents then cover them
-- too (`M.roots`). They're yours to add, kept in Greed's data folder and
-- never read from the project, so a repository can't add any.
--
-- A project's root is the nearest folder, from a file up, holding one of
-- `markers`. Change them from your config, e.g. to stop at Rust workspaces:
--
--     table.insert(require("@core").project.markers, 1, "Cargo.lock")

local greed = require("@greed")
local keys = require("./keys")
local unsaved = require("./unsaved")
local text_width = require("./text").width

local M = {}

--- Files or folders that mark a project's root, checked in order in each
--- folder going up.
M.markers = { ".jj", ".git" }

local function parent(dir: string): string?
	local up = string.match(dir, "^(.*)/[^/]*$")
	return if up == nil or dir == "/" then nil elseif up == "" then "/" else up
end

-- `path` from the folder Greed started in when it's relative.
local function absolute(path: string): string
	return if string.sub(path, 1, 1) == "/" then path else `{greed.fs.cwd()}/{path}`
end

--- The last part of `path`, its file or folder name ("main.rs" for
--- "src/main.rs", "src" for "src/"); nil when it has none, as for "/".
function M.basename(path: string): string?
	return string.match(path, "([^/]+)/*$")
end

--- `path` as a full path with `.`, `..` and doubled slashes worked out,
--- from the folder Greed started in when it's relative. Symbolic links
--- aren't followed.
function M.clean(path: string): string
	local full = absolute(path)
	local parts: { string } = {}
	for part in string.gmatch(full, "[^/]+") do
		if part == ".." then
			table.remove(parts)
		elseif part ~= "." then
			table.insert(parts, part)
		end
	end
	return "/" .. table.concat(parts, "/")
end

--- Whether `path` is `folder` or inside it, once both are cleaned up
--- (`M.clean`), so "src/../../x" isn't inside "src".
function M.inside(path: string, folder: string): boolean
	local p, f = M.clean(path), M.clean(folder)
	return p == f or f == "/" or string.sub(p, 1, #f + 1) == f .. "/"
end

--- Whether what's at `path` is really in `folder`, with links followed on
--- both sides: a link in the folder that leads out of it isn't inside, nor
--- what would be made through it. For deciding what may be read or written.
function M.really_inside(path: string, folder: string): boolean
	return M.inside(greed.fs.real(path), greed.fs.real(folder))
end

--- The nearest folder from `dir` up holding `marker` (a file or folder,
--- like ".git"), if one does.
function M.nearest(dir: string, marker: string): string?
	local at: string? = M.clean(dir)
	while at do
		if greed.fs.stat(at .. "/" .. marker) then
			return at
		end
		at = parent(at)
	end
	return nil
end

-- In each thread running `M.within`, the folder standing for the project
-- and the project it's of.
type Standing = { dir: string, of: string }
local standing_in: { [thread]: Standing } = setmetatable({}, { __mode = "k" }) :: any

--- The root of the shown project, whichever file you're in, which paths go
--- from by default; inside `within`, its folder.
function M.current(): string
	local standing = standing_in[coroutine.running()]
	return if standing then standing.dir else greed.project.current().root
end
local base = M.current

--- Runs `f` with the folder `dir` standing for the project in this thread:
--- `root()` without a path, `resolve` and `relative` go from it. For an
--- agent in a workspace of its own, whose tools should see the workspace.
--- The folders added to the project at `of` (default: the shown one) go
--- with it.
function M.within<T>(dir: string, f: () -> T, of: string?): T
	local thread = coroutine.running()
	local before = standing_in[thread]
	standing_in[thread] = { dir = M.clean(dir), of = of or greed.project.current().root }
	local ok, result = pcall(f)
	standing_in[thread] = before
	if not ok then
		error(result, 0)
	end
	return result
end

--- The root of the project `path` (a file or folder) is in: the nearest
--- folder up holding a marker, or the folder itself when none does.
--- Without a path, the current buffer's file is used, or else the shown
--- project's root; inside `within`, its folder.
function M.root(path: string?): string
	local within = if path == nil then standing_in[coroutine.running()] else nil
	if within then
		return within.dir
	end
	local start = path or greed.view():buffer():path()
	if start == nil then
		return base()
	end
	local first = M.clean(start)
	local info = greed.fs.stat(first)
	local folder = if info and info.kind == "dir" then first else parent(first)
	local dir = folder
	while dir do
		for _, marker in M.markers do
			if greed.fs.stat(dir .. "/" .. marker) then
				return dir
			end
		end
		dir = parent(dir)
	end
	return folder or base()
end

-- The first line of the file at `path`, trimmed, if there's one.
local function first_line(path: string): string?
	local text = greed.fs.read(path)
	local line = text and string.match(text, "^%s*([^\n]*)")
	local trimmed = line and string.match(line, "^(.-)%s*$")
	return if trimmed and trimmed ~= "" then trimmed else nil
end

--- What tells the repository the folder `root` is in apart from others,
--- the same in all its jj workspaces and git worktrees: the folder its
--- store is in (jj's `.jj/repo`, git's common `.git`). Outside a
--- repository, `root` itself.
function M.identity(root: string): string
	local dir: string? = M.clean(root)
	while dir do
		if greed.fs.stat(`{dir}/.jj`) then
			local store = `{dir}/.jj/repo`
			local info = greed.fs.stat(store)
			-- A workspace's store is a file saying where the repository's is.
			local points = if info and info.kind == "file" then first_line(store) else nil
			return if points then M.resolve(points, `{dir}/.jj`) else store
		end
		local dot = `{dir}/.git`
		local info = greed.fs.stat(dot)
		if info then
			-- A worktree's .git is a file naming its folder in the
			-- repository's, and that folder says where the repository's is.
			local gitdir = if info.kind == "file" then first_line(dot) else nil
			local linked = gitdir and string.match(gitdir, "^gitdir:%s*(.+)$")
			if linked == nil then
				return dot
			end
			local folder = M.resolve(linked, dir)
			local common = first_line(`{folder}/commondir`)
			return if common then M.resolve(common, folder) else folder
		end
		dir = parent(dir)
	end
	return root
end

-- How many recent projects are remembered.
local RECENT = 30

-- A list of folders kept in the cache, one per line, as `name`.
local function list_file(name: string): string?
	local cache = greed.fs.dirs().cache
	return if cache then `{cache}/{name}` else nil
end

local function read_list(name: string): { string }
	local file = list_file(name)
	local text = file and greed.fs.read(file)
	local roots = {}
	for _, line in string.split(text or "", "\n") do
		if line ~= "" then
			table.insert(roots, line)
		end
	end
	return roots
end

-- Puts `root` first in list `name`, keeping at most `limit`.
local function add_to_list(name: string, root: string, limit: number)
	local file = list_file(name)
	if file == nil then
		return
	end
	local roots = { root }
	for _, other in read_list(name) do
		if other ~= root and #roots < limit then
			table.insert(roots, other)
		end
	end
	greed.fs.write(file, table.concat(roots, "\n") .. "\n")
end

--- The roots of projects opened lately, newest first, from any session.
function M.recent(): { string }
	return read_list("recent-projects")
end

local function remember(root: string)
	add_to_list("recent-projects", root, RECENT)
end

--- The roots of projects you trusted to run their own code: their config
--- (`.greed/init.luau`), language servers and formatting on save.
function M.trusted(): { string }
	return read_list("trusted-projects")
end

greed.option.define({
	name = "project-trust",
	doc = '"ask": a project you haven\'t trusted runs none of its own code (its .greed config, '
		.. "language servers, formatting on save) until you say so, asked once when a file of "
		.. 'it opens; "off": every project runs them',
	default = "ask",
	choices = { "ask", "off" },
})

-- The folders whose code may run: the projects you trusted and your own
-- config; nil when every project's may.
local function trusted_folders(): { string }?
	if greed.option.get("project-trust") == "off" then
		return nil
	end
	local folders = M.trusted()
	local config = greed.fs.dirs().config
	if config then
		table.insert(folders, config)
	end
	return folders
end

--- Whether `path` (a file or folder) is in a project you trusted to run its
--- own code, or every project may.
function M.trusts(path: string): boolean
	-- As core, which keeps the list; the plugin asking may not read files.
	local folders = greed.vouch(trusted_folders)
	if folders == nil then
		return true
	end
	for _, folder in folders do
		if M.inside(path, folder) then
			return true
		end
	end
	return false
end

-- Language servers start only in trusted folders: a server runs the
-- project's code (rust-analyzer its build scripts).
local function gate()
	greed.lsp.trust(trusted_folders())
end
gate()
greed.on("option.changed", function(event: greed.OptionChanged)
	if event.name == "project-trust" then
		gate()
	end
end)

-- Runs the config in project `root`'s `.greed` folder if it has one and it's
-- trusted, or says how to trust it.
local function run_config(root: string)
	local dir = `{root}/.greed`
	if greed.fs.stat(`{dir}/init.luau`) == nil then
		return
	end
	if not M.trusts(root) then
		greed.echo(`{root} has its own Greed config in .greed/ - :trust runs it`)
		return
	end
	local name = M.basename(root) or root
	local ok, err = pcall(greed.plugin.load, dir, `project/{name}`)
	if not ok then
		greed.echo(`project config: {err}`)
	end
end

--- Shows the project `path` (a file or folder; `~/x`, or relative to the
--- shown project's root) is in, opening it if it isn't open yet, and the
--- file if it's one. Returns its id.
function M.open(path: string): number
	-- "~/infra" and paths from the shown project's root, as typed.
	local full = M.resolve(path)
	local root = M.root(full)
	remember(root)
	local id: number? = nil
	for _, project in greed.project.list() do
		if project.root == root then
			greed.project.switch(project.id)
			id = project.id
		end
	end
	if id == nil then
		id = greed.project.open(root)
		run_config(root)
	end
	-- A file named opens there.
	local info = greed.fs.stat(full)
	if info and info.kind == "file" then
		greed.open(full)
	end
	return id :: number
end

--- The buffers in the shown project that have unsaved changes.
function M.unsaved_buffers(): { greed.Buffer }
	local current = greed.project.current().id
	local found = {}
	for _, buffer in greed.buffers() do
		if buffer:project() == current and unsaved.unsaved(buffer) then
			table.insert(found, buffer)
		end
	end
	return found
end

--- The files in the shown project that have unsaved changes, named as
--- `name` names them.
function M.unsaved(): { string }
	local found = {}
	for _, buffer in M.unsaved_buffers() do
		table.insert(found, M.name(buffer))
	end
	return found
end

-- `path` with a leading `~` as the home folder, or nil if it has none.
local function from_home(path: string): string?
	local home = greed.fs.dirs().home
	if home and (path == "~" or string.sub(path, 1, 2) == "~/") then
		return home .. string.sub(path, 2)
	end
	return nil
end

--- A typed path as a full one: "~/src" from the home folder, "src" from the
--- folder Greed started in.
function M.expand(path: string): string
	return from_home(path) or absolute(path)
end

--- `path` as a full path: "~/x" from the home folder, a relative one from
--- `root` (default: the shown project's root), with `.`, `..` and doubled
--- slashes worked out. Agents and tools take paths relative to the project
--- this way, wherever Greed was started.
function M.resolve(path: string, root: string?): string
	local full = from_home(path) or path
	if string.sub(full, 1, 1) ~= "/" then
		full = `{root or base()}/{full}`
	end
	return M.clean(full)
end

--- `path` as shown in the project at `root` (default: the shown one):
--- relative to its root when inside it, otherwise in full.
function M.relative(path: string, root: string?): string
	local from = M.clean(root or base())
	local full = M.resolve(path, from)
	if full == from then
		return "."
	elseif from == "/" then
		return string.sub(full, 2)
	elseif string.sub(full, 1, #from + 1) == from .. "/" then
		return string.sub(full, #from + 2)
	end
	return full
end

--- The full path `path` with the home folder written as "~", as in
--- "~/src/greed".
function M.tilde(path: string): string
	local home = greed.fs.dirs().home
	if home == nil then
		return path
	elseif path == home then
		return "~"
	elseif string.sub(path, 1, #home + 1) == home .. "/" then
		return "~" .. string.sub(path, #home + 1)
	end
	return path
end

--- `path` short enough to show: relative inside the project at `root`
--- (default: the shown one), from "~" under the home folder, otherwise in
--- full.
function M.short(path: string, root: string?): string
	local shown = M.relative(path, root)
	return if string.sub(shown, 1, 1) == "/" then M.tilde(shown) else shown
end

--- A buffer's file as `short` shows it, for messages: "src/main.rs", or
--- "an unnamed buffer" without one.
function M.name(buffer: greed.Buffer): string
	local path = buffer:path()
	return if path then M.short(path) else "an unnamed buffer"
end

-- Where the folders added to each project are kept, by its root.
local function folders_file(): string?
	local data = greed.fs.dirs().data
	return if data then `{data}/project-folders.json` else nil
end

-- The folders added to every project, by its root, and whether the file
-- they're in could be read (or isn't there yet).
local function every_folder(): ({ [string]: { string } }, boolean)
	local file = folders_file()
	local out: { [string]: { string } } = {}
	if file == nil or greed.fs.stat(file) == nil then
		return out, true
	end
	local ok, said = pcall(function()
		return greed.json.decode(greed.fs.read(file) or "")
	end)
	if ok and type(said) == "table" then
		for root, list in said do
			if type(root) == "string" and type(list) == "table" then
				out[root] = {}
				for _, path in list do
					if type(path) == "string" then
						table.insert(out[root], path)
					end
				end
			end
		end
	end
	return out, ok and type(said) == "table"
end

-- The root of the project whose added folders count in this thread.
local function folders_of(root: string?): string
	local standing = standing_in[coroutine.running()]
	return M.clean(root or (if standing then standing.of else greed.project.current().root))
end

local function keep_folders(root: string, list: { string })
	local file = folders_file()
	if file == nil then
		error("Greed has no data folder to keep a project's folders in", 0)
	end
	local every, readable = every_folder()
	if not readable then
		error(`{M.tilde(file)} can't be read: fix it or delete it first`, 0)
	end
	local all: { [string]: { string }? } = every :: any
	all[root] = if #list > 0 then list else nil
	local wrote, why = greed.fs.write(file, greed.json.encode(all))
	if not wrote then
		error(`couldn't keep the project's folders: {why}`, 0)
	end
end

--- The folders you added to the project at `root` (default: the shown one)
--- that are there, as full paths with links followed.
function M.folders(root: string?): { string }
	-- As core, which keeps the list; the plugin asking may not read files.
	return greed.vouch(function()
		local out = {}
		local all: { string } = every_folder()[folders_of(root)] or {}
		for _, path in all do
			local info = greed.fs.stat(path)
			-- One that became a link since isn't the folder you added.
			if info and info.kind == "dir" and greed.fs.real(path) == path then
				table.insert(out, path)
			end
		end
		return out
	end)
end

--- The shown project's root (`current`), then the folders added to it: what
--- searching and listing "the project" covers.
function M.roots(): { string }
	local out = { M.current() }
	for _, folder in M.folders() do
		table.insert(out, folder)
	end
	return out
end

-- Why `full` can't be added to the project at `root`, or nil: only a folder
-- apart from it, and never one with Greed's own files or all of yours.
local function not_a_folder(full: string, root: string): string?
	local info = greed.fs.stat(full)
	if info == nil or info.kind ~= "dir" then
		return `there's no folder {M.tilde(full)}`
	end
	local dirs = greed.fs.dirs()
	if full == "/" or (dirs.home and M.inside(greed.fs.real(dirs.home), full)) then
		return `{M.tilde(full)} is too much to add: pick a folder in it`
	elseif M.inside(full, root) then
		return `{M.tilde(full)} is in the project already`
	elseif M.inside(root, full) then
		return `{M.tilde(full)} has the project in it`
	end
	for _, own in { dirs.config or "", dirs.data or "", dirs.cache or "" } do
		local real = if own == "" then nil else greed.fs.real(own)
		if real and (M.inside(full, real) or M.inside(real, full)) then
			return `{M.tilde(full)} has Greed's own files`
		end
	end
	return nil
end

--- Adds the folder at `path` to the project at `root` (default: the shown
--- one), so searching, picking files and agents cover it too. It returns
--- the folder as added, links followed, or nil and why it can't.
function M.add_folder(path: string, root: string?): (string?, string?)
	local of = folders_of(root)
	local full = greed.fs.real(M.resolve(path))
	local why = not_a_folder(full, greed.fs.real(of))
	if why then
		return nil, why
	end
	local list: { string } = {}
	local had: { string } = every_folder()[of] or {}
	for _, other in had do
		if M.inside(full, other) then
			return nil, `{M.tilde(other)} is added already`
		elseif not M.inside(other, full) then
			table.insert(list, other)
		end
	end
	table.insert(list, full)
	keep_folders(of, list)
	return full, nil
end

--- Takes the folder at `path` out of the project at `root` (default: the
--- shown one) again: its path, or its name if only one has it. It returns
--- the folder, or nil and why not.
function M.remove_folder(path: string, root: string?): (string?, string?)
	local of = folders_of(root)
	local list: { string } = every_folder()[of] or {}
	local full = M.resolve(path)
	local at = table.find(list, full) or table.find(list, greed.fs.real(full))
	if at == nil then
		for i, other in list do
			if M.basename(other) == path then
				if at then
					return nil, `several folders are called {path}: give its path`
				end
				at = i
			end
		end
	end
	if at == nil then
		return nil, `{path} isn't added to this project`
	end
	local gone = list[at]
	table.remove(list, at)
	keep_folders(of, list)
	return gone, nil
end

greed.command({
	name = "project-add",
	doc = "Add another folder to this project: searching, picking files and agents cover it too",
	args = {
		{ name = "path", doc = "The folder", complete = "file", type = "string" },
	},
	run = function(ctx)
		local added, why = M.add_folder(ctx.values.path)
		if added == nil then
			error(why, 0)
		end
		greed.echo(`added {M.tilde(added)} to this project`)
	end,
})

greed.command({
	name = "project-remove",
	doc = "Take a folder added with project-add out of this project again",
	args = {
		{ name = "path", doc = "The folder, or its name", complete = "file", type = "string" },
	},
	run = function(ctx)
		local gone, why = M.remove_folder(ctx.values.path)
		if gone == nil then
			error(why, 0)
		end
		greed.echo(`{M.tilde(gone)} isn't in this project any more`)
	end,
})

greed.command({
	name = "project",
	doc = "Open a project, or switch to it if it's open",
	args = {
		{
			name = "path",
			doc = "A folder or file in the project",
			complete = "file",
			type = "string",
		},
	},
	run = function(ctx)
		M.open(ctx.values.path)
	end,
})

greed.command({
	name = "project-close",
	doc = "Close the shown project, unless it has unsaved changes (force closes anyway)",
	run = function(ctx)
		local unsaved = M.unsaved()
		if #unsaved > 0 and not ctx.force then
			error("unsaved changes in " .. table.concat(unsaved, ", "), 0)
		end
		if not greed.project.close(greed.project.current().id) then
			error("this is the only project open; :q quits", 0)
		end
	end,
})

greed.command({
	name = "session",
	doc = "Go to another session: a running one by name, or a project's (started if needed)",
	args = {
		{
			name = "to",
			doc = "A session's name, or a folder or file",
			complete = "file",
			type = "string",
		},
	},
	run = function(ctx)
		local to: string = ctx.values.to
		for _, session in greed.session.list() do
			if session.name == to then
				greed.session.switch({ name = to })
				return
			end
		end
		greed.session.switch({ path = to })
	end,
})

greed.command({
	name = "session-back",
	doc = "Go back to the session you were in before, on whichever machine (space B)",
	run = function()
		greed.session.switch({ back = true })
	end,
})

greed.command({
	name = "session-home",
	doc = "Go back to this machine: the session here you were in last, or this folder's",
	run = function()
		greed.session.switch({ home = true })
	end,
})

greed.keymap.bind({ layer = "leader" }, { B = "session-back" })

-- When `window-new` last asked for a window: the window that attaches soon
-- after is that one, and gets a layout of its own.
local window_asked = -math.huge
local WINDOW_WAIT = 30000

greed.command({
	name = "window-new",
	doc = "Open another window on this session, laid out on its own, as a terminal's new window does; space P in it goes to another project",
	run = function()
		local name = greed.session.current()
		if name == nil or greed.client.current().kind ~= "gui" then
			greed.echo("another window opens from a window (greed --gui)")
			return
		end
		window_asked = greed.now()
		greed.session.switch({ name = name, window = true })
	end,
})

greed.on("client.attached", function(event: greed.ClientAttached)
	if greed.now() - window_asked <= WINDOW_WAIT then
		window_asked = -math.huge
		greed.client.set_layout("independent", event.client)
	end
end)

greed.keymap.bind({}, { ["ctrl-N"] = "window-new" })

--- Trusts project `root` to run its own code: its config in .greed/, run
--- now and whenever it opens, its language servers and formatting on save.
function M.trust(root: string)
	add_to_list("trusted-projects", root, math.huge)
	gate()
	run_config(root)
end

-- The folder to trust for `buffer` at `path`: its project, or the folder
-- its language server would run in when that's above the project, as a
-- Cargo.toml above a folder that isn't in a repository is.
local function trust_root(buffer: greed.Buffer, path: string): string
	local root = M.root(path)
	local server = greed.lsp.root(buffer)
	if server and M.inside(root, server) then
		return M.clean(server)
	end
	return root
end

greed.command({
	name = "trust",
	doc = "Trust the shown project to run its own code: its config in .greed/, language "
		.. "servers and formatting on save",
	run = function(ctx)
		local root = greed.project.current().root
		local path = ctx.buffer:path()
		if path then
			local wanted = trust_root(ctx.buffer, path)
			if M.inside(root, wanted) then
				root = wanted
			end
		end
		M.trust(root)
		greed.echo(`trusted {M.tilde(root)}`)
	end,
})

-- The projects asked about this session, not to ask again.
local asked: { [string]: boolean } = {}

-- A file opening in a project you haven't trusted, whose language server
-- waits for that, as it would run the project's code, asks once whether
-- to trust the project. One that only reads files starts anyway.
--- Asks whether to trust the project at `root`, in a box in the middle of
--- the screen that stays until it's answered: `y` trusts it, `n` or `esc`
--- doesn't. Returns whether you trusted it.
function M.ask_trust(root: string): boolean
	local lines = {
		M.tilde(root),
		"",
		"Its language server and formatting on save would run",
		"its code: build scripts, config files.",
		"",
		"y  trust it     n  not now",
	}
	local width = 0
	for _, line in lines do
		width = math.max(width, text_width(line))
	end
	local buffer = greed.create_buffer("trust", table.concat(lines, "\n"), { readonly = true })
	buffer:set_line_numbers(false)
	local view = greed.float(buffer, {
		title = "Trust this project?",
		width = width + 4,
		height = #lines + 2,
		anchor = "center",
		focus = false,
	})
	-- The file may be one an agent opened while you were typing.
	keys.wait_for_pause()
	local key
	repeat
		key = greed.next_key()
	until key == "y" or key == "n" or key == "esc"
	pcall(view.close, view)
	if key == "y" then
		M.trust(root)
		greed.echo(`trusted {M.tilde(root)}`)
		return true
	end
	greed.echo(":trust trusts it later")
	return false
end

greed.on("buffer.opened", function(event: greed.BufferChanged)
	local buffer = event.buffer
	local path = buffer:path()
	if path == nil or M.trusts(path) or not greed.lsp.waits(buffer) then
		return
	end
	local root = trust_root(buffer, path)
	if asked[root] then
		return
	end
	asked[root] = true
	M.ask_trust(root)
end)

greed.command({
	name = "project-config",
	doc = "Run the shown project's own config in .greed/, if you trusted it",
	run = function()
		run_config(greed.project.current().root)
	end,
})

-- `greed FILE` or `greed FOLDER` in a session that's already running: show
-- that project, and the file if it's one.
greed.on("client.attached", function(event: greed.ClientAttached)
	local path = event.path
	if path == nil then
		return
	end
	M.open(path)
	-- A file that isn't there yet opens to be written; one that is opened
	-- with its project.
	if greed.fs.stat(path) == nil then
		greed.open(path)
	end
end)

return M
