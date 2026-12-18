-- A file tree in a side panel, the drawer's `files` section. `space e`
-- opens the drawer (or moves to it, or closes it if you're in it). In the
-- tree: enter or l opens a file or folds a folder, h folds the folder
-- you're in, r reads the disk again, q closes;
-- a makes a file (or a folder, ending in /), R renames, d deletes (to the
-- trash, where there is one); e shows the folder on the cursor as a buffer
-- to edit many names at once (the folders plugin). Hidden and ignored files
-- are left out, like in the file picker.
--
-- It's only a plugin: to turn it off, `greed.plugin.unload("tree")` from your
-- config.

local greed = require("@greed")
local core = require("@core")

type Node = {
	path: string,
	name: string,
	dir: boolean,
	depth: number,
}

local ui = core.ui

type Tree = {
	view: greed.View,
	buffer: greed.Buffer,
	root: string,
	-- Folders shown open.
	expanded: { [string]: boolean },
	-- One node per line, as read from the disk last, and what draws them,
	-- each line's value its node.
	nodes: { Node },
	drawn: core.UiView,
	-- The file shown when the tree was last outside focus, as an absolute path.
	open: string?,
	-- What the file markers last gave, by full path.
	marks: { [string]: core.FileMark },
	-- How many times the marks were asked for, so an older answer coming
	-- after a newer one is dropped.
	asked: number,
}

-- Each project has its own tree, in its own panel.
local trees: { [number]: Tree } = {}

local function join(dir: string, name: string): string
	return if dir == "/" then "/" .. name else dir .. "/" .. name
end

local function collect(t: Tree, dir: string, depth: number)
	local entries: { greed.DirEntry } = greed.fs.list(dir) or {}
	for _, entry in entries do
		local path = join(dir, entry.name)
		table.insert(t.nodes, { path = path, name = entry.name, dir = entry.dir, depth = depth })
		if entry.dir and t.expanded[path] then
			collect(t, path, depth + 1)
		end
	end
end

-- The node on the cursor's line.
local function current(t: Tree): Node?
	return t.drawn:value_at(t.view:cursor())
end

local M = {}

--- Nerd Font icons, shown with the `tree-icons` option set to "nerd": for
--- folders, open folders, files, and files by extension. Add your own:
--- `require("@tree").icons.extensions.zig = "\u{e6a9}"`.
M.icons = {
	folder = "\u{f07b}",
	open = "\u{f07c}",
	file = "\u{f15b}",
	extensions = {
		json = "\u{e60b}",
		lua = "\u{e620}",
		luau = "\u{e620}",
		md = "\u{e609}",
		nix = "\u{f313}",
		rs = "\u{e7a8}",
	} :: { [string]: string },
}

local function icon_of(node: Node, expanded: boolean): string
	if node.dir then
		return if expanded then M.icons.open else M.icons.folder
	end
	local extension = string.match(node.name, "%.([^.]+)$")
	return extension and M.icons.extensions[extension] or M.icons.file
end

-- The tree's nodes, a line each: a guide down the side for each folder a
-- node is in, its icon, its name, the file shown outside it marked.
local function draw(t: Tree): core.UiNode
	local nerd = greed.option.get("tree-icons") == "nerd"
	return ui.list(t.nodes, function(node: Node): { core.UiSpan }
		local expanded = t.expanded[node.path] == true
		local icon = if nerd
			then icon_of(node, expanded) .. " "
			elseif not node.dir then "  "
			elseif expanded then "▾ "
			else "▸ "
		local name = node.name .. (if node.dir then "/" else "")
		local guides: core.UiSpan = {
			text = " " .. string.rep("│ ", node.depth),
			style = if node.depth > 0 then "ui.tree.guide" else nil,
			line = if node.path == t.open then "ui.tree.open" else nil,
		}
		return {
			guides,
			ui.span(icon),
			ui.span(name, if node.dir then "ui.tree.directory" else nil),
		}
	end, {
		cut = true,
		meta = function(node: Node): { core.UiSpan }
			local mark = t.marks[node.path]
			return if mark then { ui.span(mark.text, mark.style) } else {}
		end,
	})
end

-- Asks the file markers (`core.file.marker`) again what to mark in `t`,
-- and draws it when they've answered; they may wait, on a program say.
local function remark(t: Tree)
	t.asked += 1
	local asked = t.asked
	greed.spawn(function()
		local marks = core.file.marks(t.root)
		if t.asked ~= asked then
			return
		end
		-- A folder with marked files in it gets a dot, folded or not, in the
		-- style of the first of them by path, so it's the same each time.
		local paths: { string } = {}
		for path in marks do
			table.insert(paths, path)
		end
		table.sort(paths)
		for _, path in paths do
			local mark = marks[path]
			local folder = string.match(path, "^(.*)/[^/]*$")
			while folder and #folder > #t.root and marks[folder] == nil do
				marks[folder] = { text = "•", style = mark.style }
				folder = string.match(folder, "^(.*)/[^/]*$")
			end
		end
		t.marks = marks
		if trees[greed.project.current().id] == t then
			t.drawn:redraw()
		end
	end)
end

-- Reads the tree from the disk again and draws it, keeping the cursor on
-- `keep` (a path) or on the node it was on.
local function render(t: Tree, keep: string?)
	t.nodes = {}
	collect(t, t.root, 0)
	-- Outside the tree, the file shown is the one to mark.
	if greed.view() ~= t.view then
		t.open = greed.view():buffer():path()
	end
	t.drawn:redraw()
	local line = keep
		and t.drawn:line_of(function(node: Node): boolean
			return node.path == keep
		end)
	if line then
		t.view:set_cursor(t.buffer:line_start(line))
	end
	t.buffer:decorate("tree-hover", {})
end

-- The tree shown in the current project, if it has one.
local function shown(): Tree?
	return trees[greed.project.current().id]
end

greed.on("view.closed", function(event)
	for project, t in trees do
		if t.view:id() == event.view then
			trees[project] = nil
		end
	end
end)

function M.close()
	local project = greed.project.current().id
	local t = trees[project]
	if t then
		t.view:close()
		trees[project] = nil
	end
end

--- Opens the tree on `root` (default: the project's root) and focuses it.
--- One open already goes to `root` where it is in the drawer.
function M.open(root: string?)
	local dir = if root then core.project.resolve(root) else core.project.root()
	local open = greed.view():buffer():path()
	-- The folder's path from "~" when it's short, otherwise its name.
	local where = core.project.tilde(dir)
	if core.text.width(where) > 20 then
		where = core.project.basename(dir) or where
	end
	local was = shown()
	if was and was.view:valid() then
		was.root, was.expanded, was.nodes, was.marks = dir, {}, {}, {}
		was.open = open
		core.drawer.label(was.view, "Files", where)
		was.view:focus()
		render(was)
		remark(was)
		return
	end
	local buffer = greed.create_buffer("tree", "", { readonly = true })
	local view = core.drawer.panel(buffer, { title = "Files", label = where, fit = true })
	local t: Tree
	t = {
		view = view,
		buffer = buffer,
		root = dir,
		expanded = {},
		nodes = {},
		open = open,
		marks = {},
		asked = 0,
		drawn = ui.mount(
			buffer,
			function()
				return draw(t)
			end,
			nil,
			{
				ns = "tree",
				keys = false,
				draw = false,
				key = function(node: Node): string
					return node.path
				end,
			}
		),
	}
	trees[greed.project.current().id] = t
	render(t)
	remark(t)
end

--- Opens the tree on the project, if it isn't open, with the folders
--- `path` is in unfolded and the cursor on it.
function M.reveal(path: string)
	local t = shown()
	if t == nil or not core.project.inside(path, t.root) then
		M.open()
		t = shown()
	end
	if t == nil or not core.project.inside(path, t.root) then
		greed.echo(`{core.project.short(path)} isn't in the project`)
		return
	end
	local folder = string.match(path, "^(.*)/[^/]*$")
	while folder and #folder > #t.root do
		t.expanded[folder] = true
		folder = string.match(folder, "^(.*)/[^/]*$")
	end
	render(t, path)
	t.view:focus()
end

for _, kind in { "file", "folder" } do
	core.actions.action({
		kind = kind,
		name = "reveal in tree",
		doc = "Show it in the file tree",
		run = function(target)
			M.reveal(target.value)
		end,
	})
end

greed.command({
	name = "tree",
	doc = "Open the file tree, move to it, or close it if you're in it",
	run = function()
		local t = shown()
		if t == nil then
			M.open()
		elseif greed.view() == t.view then
			M.close()
		else
			render(t)
			t.view:focus()
		end
	end,
})

greed.command({
	name = "tree-open",
	doc = "Open the file on the cursor, or fold or unfold the folder",
	run = function()
		local t = shown()
		local node = t and current(t)
		if t == nil or node == nil then
			return
		end
		if node.dir then
			if t.expanded[node.path] then
				t.expanded[node.path] = nil
			else
				t.expanded[node.path] = true
			end
		else
			core.file.open(node.path)
		end
		render(t, node.path)
	end,
})

greed.command({
	name = "tree-fold",
	doc = "Fold the folder on the cursor, or the one it's in",
	run = function()
		local t = shown()
		local node = t and current(t)
		if t == nil or node == nil then
			return
		end
		if node.dir and t.expanded[node.path] then
			t.expanded[node.path] = nil
			render(t, node.path)
			return
		end
		local parent = string.match(node.path, "^(.*)/[^/]*$")
		if parent then
			t.expanded[parent] = nil
			render(t, parent)
		end
	end,
})

greed.command({
	name = "tree-refresh",
	doc = "Read the tree from the disk again",
	run = function()
		local t = shown()
		if t then
			render(t)
			remark(t)
		end
	end,
})

greed.command({
	name = "tree-close",
	doc = "Close the file tree",
	run = M.close,
})

-- The folder new files go in from `node`: itself, or the one it's in.
local function folder_of(t: Tree, node: Node?): string
	if node == nil then
		return t.root
	end
	return if node.dir then node.path else string.match(node.path, "^(.*)/[^/]*$") or t.root
end

greed.command({
	name = "tree-add",
	doc = "Make a file in the folder on the cursor, or a folder with a / at the end",
	run = function()
		local t = shown()
		if t == nil then
			return
		end
		local dir = folder_of(t, current(t))
		local name =
			core.prompt.ask(`new in {core.project.short(dir, t.root)}/ (end with / for a folder)`)
		if name == nil or string.match(name, "^%s*$") then
			return
		end
		local path = `{dir}/{name}`
		if greed.fs.stat(path) then
			error(`{name} is there already`, 0)
		end
		t.expanded[dir] = true
		if string.sub(name, -1) == "/" then
			path = string.sub(path, 1, -2)
			greed.fs.mkdir(path)
		else
			local parent = string.match(path, "^(.*)/[^/]+$")
			if parent then
				greed.fs.mkdir(parent)
			end
			greed.fs.write(path, "")
		end
		render(t, path)
	end,
})

greed.command({
	name = "tree-rename",
	doc = "Rename or move the file or folder on the cursor; open files go along",
	run = function()
		local t = shown()
		local node = t and current(t)
		if t == nil or node == nil then
			return
		end
		local parent = string.match(node.path, "^(.*)/[^/]*$") or t.root
		local view = core.prompt.open({
			title = "rename to",
			text = node.name,
			selected = true,
			on_submit = function(name)
				if name == "" or name == node.name then
					return
				end
				local to = if string.find(name, "/", 1, true)
					then core.project.resolve(name, t.root)
					else `{parent}/{name}`
				core.file.rename(node.path, to)
				render(t, to)
			end,
		})
		view:focus()
	end,
})

greed.command({
	name = "tree-edit",
	doc = "Show the folder on the cursor, or the one its file is in, as a buffer to edit its files' names",
	run = function()
		local t = shown()
		if t == nil then
			return
		end
		core.file.open(folder_of(t, current(t)))
	end,
})

greed.command({
	name = "tree-delete",
	doc = "Delete the file or folder on the cursor, after you press y",
	run = function()
		local t = shown()
		local node = t and current(t)
		if t == nil or node == nil then
			return
		end
		if core.file.confirm_remove(node.path) then
			render(t)
		end
	end,
})

greed.option.define({
	name = "tree-icons",
	doc = 'Icons by the names in the file tree: "none", or "nerd" for a Nerd Font\'s',
	default = "none",
	choices = { "none", "nerd" },
})

-- A save may change what's marked, as a file now differs from its commit.
-- Asking takes a snapshot of jj's working copy (an operation in its log),
-- so saves close together, as saving all or saving as you go, are asked
-- for once, a moment after the last.
local SAVES_SETTLE_MS = 500
local saved_at: number? = nil
greed.on("buffer.saved", function()
	local due = saved_at == nil
	saved_at = greed.now()
	if not due then
		return
	end
	greed.spawn(function()
		repeat
			greed.sleep(SAVES_SETTLE_MS)
		until greed.now() - (saved_at or 0) >= SAVES_SETTLE_MS
		saved_at = nil
		local t = shown()
		if t then
			remark(t)
		end
	end)
end)

greed.on("option.changed", function(event)
	if event.name == "tree-icons" then
		for _, t in trees do
			render(t)
		end
	end
end)

-- Lights up the row under the mouse in `t`, or none.
local function hover(t: Tree, pos: number?)
	if pos == nil then
		t.buffer:decorate("tree-hover", {})
		return
	end
	local line = t.buffer:line_of(pos)
	local from, to = t.buffer:line_start(line), t.buffer:line_end(line)
	t.buffer:decorate(
		"tree-hover",
		{ { from = from, to = to, style = "ui.tree.hover", line = true } }
	)
end

-- In the tree, a click opens a file or folds a folder, and the row under
-- the mouse lights up.
core.mouse.claim("tree", function(event)
	local t = shown()
	if t == nil or event.view ~= t.view then
		return false
	end
	if event.kind == "move" then
		hover(t, event.pos)
	elseif event.kind == "press" and event.button == "left" and event.pos then
		t.view:set_cursor(event.pos)
		greed.run("tree-open")
		return true
	end
	return false
end)

-- Once the mouse is off the tree, nothing in it is lit up.
greed.on("mouse", function(event: greed.MouseEvent)
	if event.kind == "move" and (event.view == nil or event.view:buffer():kind() ~= "tree") then
		for _, t in trees do
			hover(t, nil)
		end
	end
end)

core.drawer.section("files", {
	open = function()
		local t = shown()
		if t then
			render(t)
		else
			M.open()
		end
	end,
	view = function(): greed.View?
		local t = shown()
		return t and t.view
	end,
})

greed.keymap.bind({ kind = "tree" }, {
	enter = "tree-open",
	l = "tree-open",
	h = "tree-fold",
	r = "tree-refresh",
	a = "tree-add",
	R = "tree-rename",
	d = "tree-delete",
	e = "tree-edit",
})
core.back.provide("tree", "tree-close")

return M
