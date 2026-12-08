-- Git: what changed in a file since what's staged, shown in the file
-- itself, and everything around a change.
--
--   space G n / space G p   next / previous change; space G N / space G P
--                        the last and first
--   m i G / m a G      the change under the cursor; m a G its lines
--   space G r   put the change under the cursor back the way it was
--   space G b   who last changed this line, and when
--   space G s   the files git tracks with changes not staged, one picked
--             to open at its first change
--   space G u   the untracked files, one picked to open
--   space G d   the file's unstaged diff in the results panel, on the
--             change under the cursor
--   space G c   commit just the latest operation's files, named after it
--   space G a   stage the change under the cursor
--   space G S   what's staged, to unstage hunks and commit
--
-- Lines added, changed and removed since what's staged get a sign beside
-- them and a tint across them; a line removed keeps its sign on the line
-- it was removed from. Clicking a sign shows the file's unstaged
-- diff in the results panel. The comparison is with what's staged, so a
-- change loses its marks once you stage it.
--
-- In a shell, the rows of `git status` and `git log` are changed files and
-- commits to act on.

local core = require("@core")
local greed = require("@greed")
local multibuffer = require("@multibuffer")
local operations = require("@operations")
local picker = require("@picker")
local repos = require("@self/repo")
local shell = require("@shell")
local statusline = require("@statusline")
local diffs = require("@self/diffs")
local staging = require("@self/staging")
require("@self/rows")

export type Repo = repos.Repo
local repo_of, locate, git = repos.repo_of, repos.locate, repos.run

local M = {}

--- Finding the repository a path is in, and running git there.
M.repo = repos
--- Diffs as text: buffers showing them, and patches for single hunks.
M.diffs = diffs
--- The history of some lines: why they're as they are.
M.why = require("@self/why")

greed.option.define({
	name = "git-signs",
	doc = "Show signs beside lines changed since what's staged",
	default = true,
})

-- A change since what's staged, in the buffer as it is now: where it is,
-- and what was there before.
type Change = { from: number, to: number, old: string, at: number, kind: "+" | "~" | "-" }

-- What each buffer's file was at what's staged, by buffer id; false for
-- files outside a repository and files that aren't text.
local bases: { [number]: string | false } = {}
-- Goes up with each edit, so only the latest edit's redraw runs.
local generation = 0

-- The file at `relative` in `repo` as changes are counted from: what's
-- staged (the last commit unless something was staged). "" if it's new, nil
-- if it isn't text, like an image, which has no lines to compare.
local function base_text(repo: Repo, relative: string): string?
	local text = git(repo, { "show", `:{relative}` })
	if text and utf8.len(text) == nil then
		return nil
	end
	return text or ""
end

-- The repository each buffer's file is in, by buffer id.
local located: { [number]: Repo } = {}
-- Lines added, changed and removed in each buffer, by id.
local counts: { [number]: { [string]: number } } = {}
-- Each repository's branch by root.
local branches: { [string]: string? } = {}

local function read_branch(repo: Repo)
	-- Detached: the commit instead.
	local name = repos.trimmed(repo, { "branch", "--show-current" })
		or repos.trimmed(repo, { "rev-parse", "--short", "HEAD" })
	branches[repo.root] = name
end

-- The changes since what's staged, in order.
local function changes(buffer: greed.Buffer): { Change }
	local base: (string | false)? = bases[buffer:id()]
	if not base then
		return {}
	end
	local out: { Change } = {}
	-- Hunks are in the old text; `shift` turns their places into the new one's.
	local shift = 0
	for _, hunk in greed.diff(base, buffer:text()) do
		local from = hunk.from + shift
		local old = string.sub(base, hunk.from + 1, hunk.to)
		local kind: "+" | "~" | "-" = if old == "" then "+" elseif hunk.text == "" then "-" else "~"
		table.insert(
			out,
			{ from = from, to = from + #hunk.text, old = old, at = hunk.from, kind = kind }
		)
		shift += #hunk.text - #old
	end
	return out
end

-- The first and last lines a change covers; a removal covers the line it
-- was removed from.
local function lines_of(buffer: greed.Buffer, change: Change): (number, number)
	local first = buffer:line_of(math.min(change.from, buffer:len()))
	local last = if change.to > change.from then buffer:line_of(change.to - 1) else first
	return first, last
end

local STYLE: { [string]: string } =
	{ ["+"] = "diff.plus", ["~"] = "diff.delta", ["-"] = "diff.minus" }
-- The style of the whole lines a change touches, nil to leave the lines be.
local LINE_STYLE: { [string]: string? } =
	{ ["+"] = "diff.plus.line", ["~"] = "diff.delta.line", ["-"] = nil }

local function mark(buffer: greed.Buffer)
	local marks: { greed.Mark } = {}
	local signs = greed.option.get("git-signs") == true
	local count = { ["+"] = 0, ["~"] = 0, ["-"] = 0 }
	local _, relative = locate(buffer)
	for _, change in changes(buffer) do
		local first, last = lines_of(buffer, change)
		count[change.kind] += if change.kind == "-"
			then math.max(1, select(2, string.gsub(change.old, "\n", "")))
			else last - first + 1
		local line_style = LINE_STYLE[change.kind]
		if line_style then
			-- The whole line, over its full width, and past its end.
			table.insert(marks, {
				from = buffer:line_start(first),
				to = buffer:line_end(last),
				style = line_style,
				line = true,
			})
		end
		if signs then
			for line = first, last do
				-- Only the sign is styled; the text keeps its own colours.
				local start = buffer:line_start(line)
				local sign: string = change.kind
				table.insert(marks, {
					from = start,
					to = start,
					style = STYLE[change.kind],
					sign = sign,
					-- Clicking any of the change's signs opens the file's
					-- unstaged changes, scrolled to the change.
					action = if relative ~= nil then `git-diff-file {relative} {first}` else nil,
				})
			end
		end
	end
	counts[buffer:id()] = count
	buffer:decorate("git", marks)
end

local function refresh(buffer: greed.Buffer)
	local repo, relative = locate(buffer)
	local id = buffer:id()
	if repo then
		located[id] = repo
	else
		located[id] = nil
	end
	local base = if repo and relative then base_text(repo, relative) else nil
	bases[id] = base or false
	if repo then
		read_branch(repo)
	end
	mark(buffer)
end

-- The diff panels open in the results panel, by the view that shows one:
-- which repository, file and buffer its diff is of. Keyed by the view,
-- which the results panel reuses for whatever it shows, rather than by
-- the buffer, a fresh one each time a diff is opened.
type Panel = { repo: Repo, relative: string, buffer: greed.Buffer, view: greed.View }
local panels: { [number]: Panel } = {}

-- The changes of `relative` in `repo` as a diff of the file as the buffer
-- being edited has it, or "" when nothing changed or it can't be read.
local function buffer_diff(repo: Repo, relative: string): string
	local buffer = greed.buffer_for(`{repo.root}/{relative}`)
	local text = if buffer then buffer:text() else greed.fs.read(`{repo.root}/{relative}`)
	if text == nil then
		return ""
	end
	local base = base_text(repo, relative)
	return greed.unified(base or "", text)
end

-- Refills the diff panel for `entry` with the file's changes as they are
-- now, keeping each view showing it on its line. The text is written only
-- when it changed, since an edit sends every view's cursor to wherever
-- the edit lands it.
local function refill(entry: Panel)
	if entry.view:valid() == false or entry.view:buffer():kind() ~= "git-diff" then
		return
	end
	local buffer = entry.view:buffer()
	if buffer:id() ~= entry.buffer:id() then
		-- The panel moved on to another file's diff.
		return
	end
	local diff = buffer_diff(entry.repo, entry.relative)
	if diff == "" then
		if buffer:text() ~= "nothing changed\n" then
			diffs.fill(buffer, "nothing changed\n")
		end
		return
	end
	if buffer:text() == diff then
		return
	end
	local at = {}
	for _, view in buffer:views() do
		at[view:id()] = buffer:line_of(view:cursor())
	end
	diffs.fill(buffer, diff)
	for _, view in buffer:views() do
		local line = at[view:id()]
		if line then
			view:set_cursor(buffer:line_start(math.min(line, buffer:line_count() - 1)))
		end
	end
end

-- Refills every diff panel whose file is `path`, any spelling of it.
local function refill_panels(path: string?)
	if path == nil then
		return
	end
	local full = core.project.resolve(path)
	for _, entry in panels do
		if core.project.resolve(`{entry.repo.root}/{entry.relative}`) == full then
			refill(entry)
		end
	end
end

greed.on("buffer.closed", function(event: greed.BufferClosed)
	bases[event.id], located[event.id], counts[event.id] = nil, nil, nil
end)

greed.on("view.closed", function(event: greed.ViewClosed)
	panels[event.view] = nil
end)

-- Commits and checkouts made elsewhere show within a few seconds, in the
-- signs and the diff panels both.
greed.spawn(function()
	while true do
		greed.sleep(5000)
		local roots: { [string]: Repo } = {}
		for _, repo in located do
			roots[repo.root] = repo
		end
		local files: { string } = {}
		for _, entry in panels do
			if
				entry.view:valid() and not table.find(files, `{entry.repo.root}/{entry.relative}`)
			then
				table.insert(files, `{entry.repo.root}/{entry.relative}`)
			end
		end
		for _, repo in roots do
			pcall(read_branch, repo)
		end
		for _, path in files do
			local buffer = greed.buffer_for(path)
			if buffer then
				refresh(buffer)
				refill_panels(path)
			end
		end
	end
end)

--- The branch of the repository folder `dir` is in, as the status line
--- shows it ("main"); nil outside one. It asks git, so it waits.
function M.branch(dir: string): string?
	local repo = repo_of(dir .. "/.")
	if repo == nil then
		return nil
	end
	read_branch(repo)
	return branches[repo.root]
end

-- A shell's prompt shows the branch the same way, unless the vcs plugin
-- has its own finder for jj's too: whichever was added later is asked
-- (the latest finder wins), and the vcs plugin's covers this one while
-- both are loaded.
shell.branch_finder(M.branch)

-- While the vcs plugin is loaded, its own piece shows the branch for jj
-- and git both; two pieces would say it twice. The vcs plugin loads after
-- this one at startup and can come and go while the editor runs, so both
-- loadings are heard.
local with_vcs = table.find(greed.plugin.list(), "vcs") ~= nil
greed.on("plugin.loaded", function(event: greed.PluginLoaded)
	if event.name == "vcs" then
		with_vcs = true
	end
end)
greed.on("plugin.unloaded", function(event: greed.PluginUnloaded)
	if event.name == "vcs" then
		with_vcs = false
	end
end)

-- The branch and the lines changed in the buffer, e.g. "main +3 ~1 -2".
statusline.add("right", "branch", function(ctx)
	if with_vcs then
		return nil
	end
	local id = ctx.buffer:id()
	local repo = located[id]
	local branch = repo and branches[repo.root]
	if branch == nil then
		return nil
	end
	local parts = { branch }
	for _, kind in { "+", "~", "-" } do
		local n = counts[id] and counts[id][kind] or 0
		if n > 0 then
			table.insert(parts, `{kind}{n}`)
		end
	end
	return table.concat(parts, " ")
end, "problems")

greed.on("buffer.opened", function(event: greed.BufferChanged)
	refresh(event.buffer)
end)

-- Saving may follow a commit made elsewhere, so the base is read again.
-- A diff panel of the file follows, since what it compares with moved.
greed.on("buffer.saved", function(event: greed.BufferChanged)
	refresh(event.buffer)
	refill_panels(event.buffer:path() or "")
end)

greed.on("buffer.changed", function(event: greed.BufferChanged)
	local buffer = event.buffer
	if not bases[buffer:id()] then
		return
	end
	generation += 1
	local mine = generation
	greed.sleep(100)
	if mine == generation then
		pcall(mark, buffer)
		refill_panels(buffer:path() or "")
	end
end)

greed.on("option.changed", function(event)
	if event.name == "git-signs" then
		for _, buffer in greed.buffers() do
			if bases[buffer:id()] then
				mark(buffer)
			end
		end
	end
end)

local function goto_change(ctx: greed.Context, forward: boolean)
	local buffer = ctx.buffer
	local line = buffer:line_of(ctx.view:cursor())
	local found = changes(buffer)
	local target: number? = nil
	if forward then
		for _, change in found do
			local first = lines_of(buffer, change)
			if first > line then
				target = first
				break
			end
		end
	else
		for i = #found, 1, -1 do
			local first = lines_of(buffer, found[i])
			if first < line then
				target = first
				break
			end
		end
	end
	if target == nil then
		greed.echo("no more changes")
		return
	end
	local at = buffer:line_start(target)
	ctx.view:set_cursor(at)
end

greed.command({
	name = "git-next-change",
	doc = "Go to the next change since what's staged",
	run = function(ctx)
		goto_change(ctx, true)
	end,
})

greed.command({
	name = "git-prev-change",
	doc = "Go to the previous change since what's staged",
	run = function(ctx)
		goto_change(ctx, false)
	end,
})

for _, last in { false, true } do
	greed.command({
		name = if last then "git-last-change" else "git-first-change",
		doc = if last
			then "Go to the last change since what's staged"
			else "Go to the first change since what's staged",
		run = function(ctx)
			local buffer = ctx.buffer
			local found = changes(buffer)
			local change = found[if last then #found else 1]
			if change == nil then
				greed.echo("no changes")
				return
			end
			local at = buffer:line_start((lines_of(buffer, change)))
			ctx.view:set_cursor(at)
		end,
	})
end

-- The change since what's staged on the cursor's line, if there is one.
local function change_here(ctx: greed.Context): Change?
	local buffer = ctx.buffer
	local line = buffer:line_of(ctx.view:cursor())
	for _, change in changes(buffer) do
		local first, last = lines_of(buffer, change)
		if first <= line and line <= last then
			return change
		end
	end
	return nil
end

-- The change shown on `line`, with the lines it shows on: lines only
-- removed show under the line before where they were.
local function change_shown_at(buffer: greed.Buffer, line: number): (Change?, number, number)
	for _, change in changes(buffer) do
		local first, last = lines_of(buffer, change)
		if change.kind == "-" then
			first = math.max(first - 1, 0)
		end
		if first <= line and line <= last then
			return change, first, last
		end
	end
	return nil, 0, 0
end

for _, around in { false, true } do
	greed.command({
		name = if around then "git-select-around-change" else "git-select-inside-change",
		doc = if around
			then "Select the lines of the change since what's staged under the cursor"
			else "Select the text of the change since what's staged under the cursor",
		run = function(ctx)
			local change = change_here(ctx)
			if change == nil then
				return
			end
			local buffer = ctx.buffer
			local from, to = change.from, change.to
			if around then
				local first, last = lines_of(buffer, change)
				from = buffer:line_start(first)
				to = if last + 1 < buffer:line_count()
					then buffer:line_start(last + 1)
					else buffer:len()
			end
			ctx.view:set_selection({ ranges = { { anchor = from, head = to } }, primary = 1 })
		end,
	})
end

-- Every change not staged, one file at a time ----------------------------

-- The `git status --porcelain -uall` lines of `repo`, by path from its
-- root: the files git tracks with changes that aren't staged (the second
-- column), and the untracked ones (`??`), each listed on its own rather
-- than by its folder. The tracked-but-deleted are left out, having nothing
-- to show. Renames come under the name they lead to.
local function status_files(repo: Repo): { changed: { string }, untracked: { string } }
	local out = { changed = {}, untracked = {} }
	for line in string.gmatch(git(repo, { "status", "--porcelain", "-uall" }) or "", "[^\n]+") do
		local unstaged, path = string.sub(line, 2, 2), string.sub(line, 4)
		path = string.match(path, " %-> (.+)$") or path
		if unstaged == "?" then
			table.insert(out.untracked, path)
		elseif unstaged ~= " " and unstaged ~= "D" then
			table.insert(out.changed, path)
		end
	end
	table.sort(out.changed)
	table.sort(out.untracked)
	return out
end

-- `n` of `word`, with an "s" for more than one.
local function count(n: number, word: string): string
	return `{n} {word}{if n == 1 then "" else "s"}`
end

-- The line in a diff's text its hunk covering `line` (counting from 0 in
-- the file as it is) starts at, counting from 0; nil when none covers it.
-- Each hunk's header says where its +lines begin and how many there are,
-- so the one holding `line` is found without reading the hunks' bodies.
local function diff_hunk_of(text: string, line: number): number?
	local found: number? = nil
	local at = 0
	for row in string.gmatch(text .. "\n", "([^\n]*)\n") do
		local first, shown = string.match(row, "^@@ %-%d+,?%d* %+(%d+),?(%d*)")
		if first then
			local covers = if shown == "" then 1 else tonumber(shown :: string) or 0
			if
				line + 1 >= (tonumber(first) :: number)
				and line + 1 < (tonumber(first) :: number) + math.max(covers, 1)
			then
				found = at
			end
		end
		at += 1
	end
	return found
end

-- The changes of `relative`, a file in `repo`, as a diff in the results
-- panel, replacing what it showed, scrolled to the hunk covering `line`
-- (counting from 0 in the file as it is; nil for the first). The diff is
-- of the file as its buffer has it, so the panel follows every change as
-- it's made. False and why when there's nothing to show.
local function show_diff(repo: Repo, relative: string, line: number?): (boolean, string?)
	local diff = buffer_diff(repo, relative)
	if diff == "" then
		return false, "nothing changed in it"
	end
	local buffer = diffs.buffer("git-diff", diff)
	buffer:set_name(`diff {core.project.short(`{repo.root}/{relative}`)}`)
	local view = multibuffer.show(buffer, "Changes")
	panels[view:id()] = { repo = repo, relative = relative, buffer = buffer, view = view }
	if line then
		local at = diff_hunk_of(diff, line)
		if at then
			view:set_cursor(buffer:line_start(at))
		end
	end
	return true, nil
end

-- The files of `files`, paths from `repo`'s root, as picker items to open
-- in the editor at their first change.
local function file_items(repo: Repo, files: { string }): { picker.Item }
	local items: { picker.Item } = {}
	for _, relative in files do
		table.insert(items, { label = relative, value = `{repo.root}/{relative}` })
	end
	return items
end

-- Picks `files` under `title`, opening the one picked in the editor at
-- its first change, the file itself being where its changes are read,
-- edited, put back (`space G r`) and staged (`space G a`).
local function pick_files(repo: Repo, title: string, files: { string }): boolean
	if #files == 0 then
		return false
	end
	picker.pick(title, file_items(repo, files), function(item)
		local full = item.value :: string
		core.file.open(full)
		local buffer = greed.load(full)
		-- Opening fires buffer.opened, whose handler runs after the pick
		-- does; the base is read now so the first change is known.
		refresh(buffer)
		local first = changes(buffer)[1]
		local line = if first then (lines_of(buffer, first)) else 0
		core.file.open_at(full, line)
	end)
	return true
end

--- Lists the files git tracks with changes that aren't staged; picking one
--- opens it in the editor at its first change, to read, edit, put back
--- (`space G r`) and stage (`space G a`).
function M.show_changes()
	local repo = repo_of(greed.project.current().root .. "/.")
	if repo == nil then
		error("the project isn't in a git repository", 0)
	end
	local files = status_files(repo)
	if not pick_files(repo, "Changed files", files.changed) then
		local names = git(repo, { "diff", "--cached", "--name-only" }) or ""
		local _, n = string.gsub(names, "\n", "")
		greed.echo(
			`nothing to stage{if n > 0 then `; {count(n, "file")} staged (space G S)` else ""}`
		)
	end
end

--- Lists the repository's untracked files, each on its own rather than by
--- its folder; picking one shows it whole, its changes being all of it.
function M.show_untracked()
	local repo = repo_of(greed.project.current().root .. "/.")
	if repo == nil then
		error("the project isn't in a git repository", 0)
	end
	if not pick_files(repo, "Untracked files", status_files(repo).untracked) then
		greed.echo("no untracked files")
	end
end

greed.command({
	name = "git-changes",
	doc = "List the files git tracks with changes that aren't staged; pick one for its changes",
	run = function()
		M.show_changes()
	end,
})

greed.command({
	name = "git-untracked",
	doc = "List the untracked files, one by one; pick one to read and edit it",
	run = function()
		M.show_untracked()
	end,
})

greed.command({
	name = "git-diff-file",
	doc = "Show what isn't staged in a file, in the panel, from the change under the cursor",
	args = {
		{ name = "path", doc = "The file, from the repository's root" },
		{
			name = "line",
			doc = "The 0-based line its change is on; the cursor's without it",
			optional = true,
		},
	},
	run = function(ctx)
		local repo = repo_of(greed.project.current().root .. "/.")
		local relative = ctx.args[1]
		if repo == nil then
			error("the project isn't in a git repository", 0)
		elseif relative == nil then
			local buffer_repo, in_repo = locate(ctx.buffer)
			if buffer_repo == nil or in_repo == nil then
				greed.echo("no file to diff")
				return
			end
			repo, relative = buffer_repo, in_repo
		else
			relative = string.sub(core.project.resolve(relative), #repo.root + 2)
		end
		-- With no line given, the change under the cursor: the sign's
		-- action passes the line it's on, a keypress passes its cursor's.
		local line = tonumber(ctx.args[2] :: string) or ctx.buffer:line_of(ctx.view:cursor())
		local shown, why = show_diff(repo, relative, line)
		if not shown then
			greed.echo(core.project.short(`{repo.root}/{relative}`) .. ": " .. (why :: string))
		end
	end,
})

greed.command({
	name = "git-revert-change",
	doc = "Put the change under the cursor back the way it was at what's staged",
	run = function(ctx)
		local buffer = ctx.buffer
		if buffer:kind() == "multibuffer" then
			local ok, why = multibuffer.revert(buffer, ctx.view:cursor())
			if not ok then
				greed.echo(why :: string)
			end
			return
		end
		local change = change_shown_at(buffer, buffer:line_of(ctx.view:cursor()))
		if change == nil then
			greed.echo("no change here")
			return
		end
		buffer:edit(function(e)
			e:replace(change.from, change.to, change.old)
		end)
	end,
})

greed.command({
	name = "git-stage-change",
	doc = "Stage the change under the cursor for the next commit, leaving the rest",
	run = function(ctx)
		local buffer = ctx.buffer
		local pos = ctx.view:cursor()
		local path, text
		if buffer:kind() == "multibuffer" then
			path, text = multibuffer.change_at(buffer, pos)
		else
			local change = change_shown_at(buffer, buffer:line_of(pos))
			local base: (string | false)? = bases[buffer:id()]
			if change and base then
				path = buffer:path()
				local new = string.sub(buffer:text(), change.from + 1, change.to)
				text = string.sub(base, 1, change.at)
					.. new
					.. string.sub(base, change.at + #change.old + 1)
			end
		end
		local repo = if path then repo_of(core.project.resolve(path)) else nil
		if repo == nil or path == nil or text == nil then
			greed.echo("no change here")
			return
		end
		path, text = path :: string, text :: string
		local ok, why =
			staging.stage(repo, string.sub(core.project.resolve(path), #repo.root + 2), text)
		if not ok then
			greed.echo(`can't stage: {why}`)
			return
		end
		refresh(greed.load(path))
		refill_panels(core.project.resolve(path))
	end,
})

-- The change under the cursor, as a thing to act on.
core.actions.finder({
	name = "change",
	find = function(view, range)
		local buffer = view:buffer()
		local change, first, last = change_shown_at(buffer, buffer:line_of(range.head))
		if change == nil then
			return nil
		end
		local what = if change.kind == "+"
			then "added"
			elseif change.kind == "-" then "removed"
			else "changed"
		return {
			{
				kind = "change",
				label = `{what} line{if last > first then "s" else ""} {first + 1}`,
				value = change,
				from = change.from,
				to = change.to,
			},
		}
	end,
})
core.actions.command(
	"change",
	"revert",
	"git-revert-change",
	"Put it back the way it was at what's staged"
)
core.actions.command("change", "blame", "git-blame-line", "Who last changed the line, and when")
core.actions.command("change", "stage", "git-stage-change", "Stage it for the next commit")

core.actions.action({
	kind = "file",
	name = "diff",
	doc = "What changed in it since the last commit, in a buffer",
	run = function(target)
		local path = core.project.resolve(target.value)
		local repo = repo_of(path)
		if repo == nil then
			greed.echo(`{core.project.short(path)} isn't in a git repository`)
			return
		end
		local relative = string.sub(path, #repo.root + 2)
		local text, err = git(repo, { "diff", "HEAD", "--", relative })
		if text == nil then
			greed.echo(`can't diff it: {err}`)
		elseif text == "" then
			greed.echo(`{core.project.short(path)} hasn't changed`)
		else
			local buffer = greed.create_buffer("diff", text, { readonly = true, language = "diff" })
			buffer:set_name(`diff {core.project.short(path)}`)
			greed.view():show(buffer)
		end
	end,
})

greed.command({
	name = "git-blame-line",
	doc = "Show who last changed the line under the cursor, and when",
	run = function(ctx)
		local repo, relative = locate(ctx.buffer)
		if repo == nil or relative == nil then
			greed.echo("this file isn't in a git repository")
			return
		end
		local line = ctx.buffer:line_of(ctx.view:cursor()) + 1
		local out = git(repo, { "blame", "-L", `{line},{line}`, "--", relative })
		if out == nil then
			greed.echo("no history for this line")
			return
		end
		-- Just the who and when, not the line's text again.
		greed.echo(string.match(out, "^[^)]*%)") or string.match(out, "^[^:]*") or "")
	end,
})

--- The files changed in the repository `dir` is in, as absolute paths:
--- since the last commit, leaving out deleted ones. Nil and why not outside
--- a git repository.
function M.changed_files(dir: string): ({ string }?, string?)
	local repo = repo_of(dir .. "/.")
	if repo == nil then
		return nil, "not in a git repository"
	end
	local out = {}
	local files = status_files(repo)
	for _, part in { files.changed, files.untracked } do
		for _, relative in part do
			table.insert(out, relative)
		end
	end
	table.sort(out)
	for i, relative in out do
		out[i] = `{repo.root}/{relative}`
	end
	return out, nil
end

greed.command({
	name = "git-pick-changed-file",
	doc = "Open a file changed since the last commit",
	run = function()
		local root = core.project.root()
		local files, err = M.changed_files(root)
		if files == nil then
			greed.echo(err :: string)
			return
		elseif #files == 0 then
			greed.echo("nothing changed")
			return
		end
		local items = {}
		for _, path in files do
			table.insert(items, { label = core.project.relative(path, root), value = path })
		end
		picker.pick("Changed files", items, function(item)
			core.file.open(item.value)
		end)
	end,
})

--- The changes in progress in the repository `dir` is in, as a diff:
--- what's staged, or everything when nothing is. Also which kind ("git"),
--- or nil and why not.
function M.diff(dir: string): (string?, string?)
	local repo = repo_of(dir .. "/.")
	if repo == nil then
		return nil, "not in a git repository"
	end
	local staged = git(repo, { "diff", "--cached" })
	if staged and staged ~= "" then
		return staged, "git"
	end
	return git(repo, { "diff" }), "git"
end

--- Describes the changes in progress in the repository `dir` is in with
--- `message`: a commit of what's staged. Returns false and why when it
--- can't.
function M.describe(dir: string, message: string): (boolean, string?)
	local repo = repo_of(dir .. "/.")
	if repo == nil then
		return false, "not in a git repository"
	end
	local done, err = greed.process.run(
		{ "git", "commit", "-q", "-m", message },
		{ cwd = repo.root }
	)
	if done == nil or done.code ~= 0 then
		return false, if done then done.stderr else err
	end
	return true, nil
end

--- Saves the buffers of `paths` (files in one repository) and commits just
--- them with `message`, leaving any other changes as they were. Returns
--- false and why when it can't.
function M.commit(paths: { string }, message: string): (boolean, string?)
	local repo = if paths[1] then repo_of(paths[1]) else nil
	if repo == nil then
		return false, "the files aren't in a git repository"
	end
	local relative: { string } = {}
	for _, path in paths do
		local buffer = greed.load(path)
		if buffer:modified() then
			buffer:save()
		end
		table.insert(relative, string.sub(core.project.resolve(path), #repo.root + 2))
	end
	local steps: { { string } } = {
		{ "add", "--", table.unpack(relative) },
		{ "commit", "-q", "-m", message, "--", table.unpack(relative) },
	}
	for _, args in steps do
		local done, err = greed.process.run({ "git", table.unpack(args) }, { cwd = repo.root })
		if done == nil or done.code ~= 0 then
			return false, if done then done.stderr else err
		end
	end
	return true, nil
end

greed.command({
	name = "git-operation-commit",
	doc = "Save the files of the latest operation (or the one being reviewed) and commit just them, named after it",
	run = function(ctx)
		local op = operations.target(ctx.buffer)
		if op == nil or #op.files == 0 then
			greed.echo("no operation with changes to commit")
			return
		end
		local paths = {}
		for _, file in op.files do
			table.insert(paths, file.path)
		end
		local ok, why = M.commit(paths, op.name)
		greed.echo(if ok then `committed "{op.name}"` else `can't commit: {why}`)
	end,
})

greed.keymap.bind({ layer = "leader" }, {
	["G n"] = "git-next-change",
	["G p"] = "git-prev-change",
	["G N"] = "git-last-change",
	["G P"] = "git-first-change",
	["G s"] = "git-changes",
	["G u"] = "git-untracked",
	["G d"] = "git-diff-file",
	["G g"] = "git-pick-changed-file",
	["G r"] = "git-revert-change",
	["G a"] = "git-stage-change",
	["G S"] = "git-staged",
	["G b"] = "git-blame-line",
	["G w"] = "git-why-lines",
	["G c"] = "git-operation-commit",
})
-- Helix's text object keys, upper-case while the vcs plugin has the
-- lower-case ones for jj and git both.
greed.keymap.bind({ style = "helix", role = "command" }, {
	["m i G"] = "git-select-inside-change",
	["m a G"] = "git-select-around-change",
})

return M
