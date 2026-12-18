-- Version control: signs beside lines added (+), changed (~) and removed
-- (-) since the last commit, with jj, or git where there's no .jj.
--
--   ] g / [ g   next / previous change; ] G / [ G the last and first
--   m i g       the change under the cursor; m a g its lines
--   space g d   open the change under the cursor in place (or click its
--               sign): what it removed, and buttons to revert or stage it
--   space g r   put the change under the cursor back the way it was
--   space g b   who last changed this line, and when
--   space g s   every change since the last commit, in one multibuffer
--   space u c   commit just the latest operation's files, named after it
--   space g a   stage the change under the cursor (git), or squash it into
--               @- (jj)
--   space g S   what's staged (git), to unstage hunks and commit
--
-- With jj the comparison is with the working copy's parent (@-), so the
-- signs show what the change you're working on does to the file. With git
-- it's with what's staged, so staged changes lose their signs.
--
-- In a shell, the rows of `git status`, `git log`, `jj st` and `jj log`
-- are changed files, commits and revisions to act on.

local core = require("@core")
local greed = require("@greed")
local multibuffer = require("@multibuffer")
local operations = require("@operations")
local picker = require("@picker")
local repos = require("@self/repo")
local shell = require("@shell")
local statusline = require("@statusline")
local staging = require("@self/staging")
require("@self/stack")
require("@self/rows")

export type Repo = repos.Repo
local repo_of, locate, vcs = repos.repo_of, repos.locate, repos.run

local M = {}

--- Finding the repository a path is in, and running jj or git there.
M.repo = repos
--- Diffs as text: buffers showing them, and patches for single hunks.
M.diffs = require("@self/diffs")
--- The history of some lines: why they're as they are.
M.why = require("@self/why")

greed.option.define({
	name = "vcs-signs",
	doc = "Show signs beside lines changed since the last commit",
	default = true,
})

-- A change since the last commit, in the buffer as it is now: where it is,
-- what was there before and what is now, and the buffer's id.
type Change = {
	from: number,
	to: number,
	old: string,
	new: string,
	at: number,
	kind: "+" | "~" | "-",
	buffer: number,
}

-- What each buffer's file was at the last commit, by buffer id; false for
-- files outside a repository and files that aren't text.
local bases: { [number]: string | false } = {}
-- Goes up with each edit, so only the latest edit's redraw runs.
local generation = 0

-- The file at `relative` in `repo` as changes are counted from: with jj the
-- working copy's parent, with git what's staged (the last commit unless
-- something was staged). "" if it's new, nil if it isn't text, like an
-- image, which has no lines to compare.
local function base_text(repo: Repo, relative: string): string?
	local text = if repo.kind == "jj"
		then vcs(repo, { "file", "show", "-r", "@-", "--", `root-file:"{relative}"` })
		else vcs(repo, { "show", `:{relative}` })
	if text and utf8.len(text) == nil then
		return nil
	end
	return text or ""
end

-- The repository each buffer's file is in, by buffer id.
local located: { [number]: Repo } = {}
-- Lines added, changed and removed in each buffer, by id.
local counts: { [number]: { [string]: number } } = {}
-- Each repository's branch by root: with jj the nearest bookmark and the
-- working copy's change, e.g. "main · nwpr".
local branches: { [string]: string? } = {}

local function read_branch(repo: Repo)
	local trimmed = repos.trimmed
	local name
	if repo.kind == "jj" then
		local change =
			trimmed(repo, { "log", "-r", "@", "--no-graph", "-T", "change_id.shortest(4)" })
		local bookmark = trimmed(repo, {
			"log",
			"-r",
			"latest(heads(::@ & bookmarks()))",
			"--no-graph",
			"-T",
			'local_bookmarks.map(|b| b.name()).join(" ")',
		})
		name = if bookmark and change then `{bookmark} · {change}` else change
	else
		-- Detached: the commit instead.
		name = trimmed(repo, { "branch", "--show-current" })
			or trimmed(repo, { "rev-parse", "--short", "HEAD" })
	end
	branches[repo.root] = name
end

-- The changes since the last commit, in order.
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
		table.insert(out, {
			from = from,
			to = from + #hunk.text,
			old = old,
			new = hunk.text,
			at = hunk.from,
			kind = kind,
			buffer = buffer:id(),
		})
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

-- The changes opened in place in each buffer, by buffer id and then where
-- they start in the last commit's text, which edits don't move.
local opened: { [number]: { [number]: boolean } } = {}

-- The marks of `change`, opened in place: its lines tinted, the text it
-- removed under them (removed lines alone under the line before), and
-- buttons to put it back, stage it (git) or close it.
local function opened_marks(buffer: greed.Buffer, change: Change, marks: { greed.Mark })
	local first, last = lines_of(buffer, change)
	if change.kind ~= "-" then
		table.insert(marks, {
			from = buffer:line_start(first),
			to = buffer:line_start(last),
			style = `{STYLE[change.kind]}.line`,
			line = true,
		})
	end
	local under = if change.kind == "-" then math.max(first - 1, 0) else last
	local removed: { greed.MarkLine } = {}
	for line in string.gmatch(change.old, "[^\n]*\n?") do
		if line ~= "" then
			local text = string.gsub(string.gsub(line, "\n$", ""), "\t", "    ")
			table.insert(removed, { { text = `- {text}`, style = "diff.minus.line" } })
		end
	end
	if #removed > 0 then
		local start = buffer:line_start(under)
		table.insert(marks, { from = start, to = start, style = "", lines = removed })
	end
	local anchor = buffer:line_start(if change.kind == "-" then under else first)
	-- With jj, staging squashes the change into the working copy's parent.
	local repo = located[buffer:id()]
	local stage = if repo and repo.kind == "jj" then "⤵ squash" else "+ stage"
	local buttons = {
		{ "↺ revert", "revert-change" },
		{ stage, "stage-change" },
		{ "✕", "toggle-change" },
	}
	for _, button in buttons do
		table.insert(marks, {
			from = anchor,
			to = anchor,
			style = "ui.button",
			text = button[1],
			eol = true,
			action = button[2],
		})
	end
end

local function mark(buffer: greed.Buffer)
	local marks: { greed.Mark } = {}
	local signs = greed.option.get("vcs-signs") == true
	local count = { ["+"] = 0, ["~"] = 0, ["-"] = 0 }
	local was, open = opened[buffer:id()] or {}, {}
	for _, change in changes(buffer) do
		local first, last = lines_of(buffer, change)
		count[change.kind] += if change.kind == "-"
			then math.max(1, select(2, string.gsub(change.old, "\n", "")))
			else last - first + 1
		if signs then
			for line = first, last do
				-- Only the sign is styled; the text keeps its own colours.
				-- Clicking it opens the change in place, or closes it.
				local start = buffer:line_start(line)
				local sign: string = change.kind
				table.insert(marks, {
					from = start,
					to = start,
					style = STYLE[change.kind],
					sign = sign,
					action = "toggle-change",
				})
			end
		end
		if was[change.at] then
			open[change.at] = true
			opened_marks(buffer, change, marks)
		end
	end
	-- Changes put back or staged are gone, and so is their being open.
	opened[buffer:id()] = open
	counts[buffer:id()] = count
	buffer:decorate("vcs", marks)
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

greed.on("buffer.closed", function(event: greed.BufferClosed)
	bases[event.id], located[event.id], counts[event.id] = nil, nil, nil
	opened[event.id] = nil
end)

-- What a buffer's changes are counted from may have changed elsewhere, by
-- a commit or `git add` in a terminal: reads it again, and marks the
-- buffer again if it did.
local function recheck(buffer: greed.Buffer)
	local repo, relative = locate(buffer)
	if repo == nil or relative == nil then
		return
	end
	local base: string | false = base_text(repo, relative) or false
	if base ~= bases[buffer:id()] then
		bases[buffer:id()] = base
		mark(buffer)
	end
end

--- How often, in ms, branches and what shown files are compared with are
--- read again, so commits, checkouts and staging done elsewhere show.
M.every = 5000

greed.spawn(function()
	while true do
		greed.sleep(M.every)
		local roots: { [string]: Repo } = {}
		for _, repo in located do
			roots[repo.root] = repo
		end
		for _, repo in roots do
			pcall(read_branch, repo)
		end
		for id in located do
			local buffer = greed.buffer(id)
			if buffer and next(buffer:views()) then
				pcall(recheck, buffer)
			end
		end
	end
end)

--- The branch of the repository folder `dir` is in, as the status line
--- shows it ("main", or with jj "main · nwpr"); nil outside one. It asks
--- jj or git, so it waits.
function M.branch(dir: string): string?
	local repo = repo_of(dir .. "/.")
	if repo == nil then
		return nil
	end
	read_branch(repo)
	return branches[repo.root]
end

-- A shell's prompt shows the branch as the status line does, jj's too.
shell.branch_finder(M.branch)

-- The branch and the lines changed in the buffer, e.g. "main +3 ~1 -2".
statusline.add("right", "branch", function(ctx)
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
greed.on("buffer.saved", function(event: greed.BufferChanged)
	refresh(event.buffer)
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
	end
end)

greed.on("option.changed", function(event)
	if event.name == "vcs-signs" then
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
	name = "next-change",
	doc = "Go to the next change since the last commit",
	run = function(ctx)
		goto_change(ctx, true)
	end,
})

greed.command({
	name = "prev-change",
	doc = "Go to the previous change since the last commit",
	run = function(ctx)
		goto_change(ctx, false)
	end,
})

for _, last in { false, true } do
	greed.command({
		name = if last then "last-change" else "first-change",
		doc = if last
			then "Go to the last change since the last commit"
			else "Go to the first change since the last commit",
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

-- The change since the last commit on the cursor's line, if there is one.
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
		name = if around then "select-around-change" else "select-inside-change",
		doc = if around
			then "Select the lines of the change since the last commit under the cursor"
			else "Select the text of the change since the last commit under the cursor",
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

-- Every change since the last commit, in one multibuffer -------------------

-- How each file changed in `repo` since the last commit, by path from its
-- root: its letter (M, A, D, R, C; a file git doesn't know is A), and
-- whether all of it is staged, with git.
type FileState = { path: string, kind: string, staged: boolean }
local function file_states(repo: Repo): { FileState }
	local out: { FileState } = {}
	if repo.kind == "jj" then
		for line in string.gmatch(vcs(repo, { "diff", "--summary" }, true) or "", "[^\n]+") do
			local kind, path = string.match(line, "^(%a) (.+)$")
			if kind and path then
				-- A rename shows as "R dir/{old => new}"; the file is the new name.
				path = string.gsub(path, "{[^}]* => ([^}]*)}", "%1")
				table.insert(out, { path = path, kind = kind, staged = false })
			end
		end
	else
		for line in string.gmatch(vcs(repo, { "status", "--porcelain", "-uall" }) or "", "[^\n]+") do
			-- The first column is what's staged, the second the file against it.
			local index, tree, path =
				string.sub(line, 1, 1), string.sub(line, 2, 2), string.sub(line, 4)
			local kind = if tree == " " then index elseif tree == "?" then "A" else tree
			path = string.match(path, " %-> (.+)$") or path
			table.insert(out, { path = path, kind = kind, staged = tree == " " })
		end
	end
	return out
end

-- The files changed since the last commit in `repo`, by path from its
-- root, with git what's not staged; deleted ones are left out, having
-- nothing to show.
local function changed_files(repo: Repo): { string }
	local files = {}
	for _, state in file_states(repo) do
		if state.kind ~= "D" and not state.staged then
			table.insert(files, state.path)
		end
	end
	table.sort(files)
	return files
end

-- The tree marks the files changed since the last commit by their letter.
-- It asks without being able to run programs, so this vouches for reading
-- the status, and only that.
local MARK_STYLES = { M = "diff.delta", R = "diff.delta", A = "diff.plus", C = "diff.plus" }
local function marks_in(root: string): { [string]: core.FileMark }
	local marks: { [string]: core.FileMark } = {}
	local repo = repo_of(root .. "/.")
	if repo == nil then
		return marks
	end
	for _, state in file_states(repo) do
		if state.kind ~= "D" then
			marks[`{repo.root}/{state.path}`] =
				{ text = state.kind, style = MARK_STYLES[state.kind] }
		end
	end
	return marks
end

core.file.marker("vcs", function(root: string): { [string]: core.FileMark }
	return greed.vouch(marks_in, root)
end)

-- `n` of `word`, with an "s" for more than one.
local function count(n: number, word: string): string
	return `{n} {word}{if n == 1 then "" else "s"}`
end

--- Shows every change in the repository the project is in, as a
--- multibuffer: with jj since the working copy's parent, with git what's
--- not staged. Edit it to change the files; `space g r` puts the change
--- under the cursor back and `space g a` stages it. `refreshing` closes it
--- when nothing's left.
function M.show_changes(refreshing: boolean?)
	local repo = repo_of(greed.project.current().root .. "/.")
	if repo == nil then
		error("the project isn't in a repository", 0)
	end
	local excerpts: { multibuffer.Excerpt } = {}
	-- Files that aren't text, like images, have no lines to show.
	local files: { string } = {}
	for _, relative in changed_files(repo) do
		local path = `{repo.root}/{relative}`
		local text = core.file.text(path)
		local base = base_text(repo, relative)
		if text and base and utf8.len(text) then
			table.insert(files, relative)
			for _, excerpt in multibuffer.diff(path, relative, base, text) do
				table.insert(excerpts, excerpt)
			end
		end
	end
	local staged = ""
	if repo.kind == "git" then
		local names = vcs(repo, { "diff", "--cached", "--name-only" }) or ""
		local _, n = string.gsub(names, "\n", "")
		staged = if n > 0 then `; {count(n, "file")} staged (space g S)` else ""
	end
	if #excerpts == 0 then
		greed.echo(
			if repo.kind == "jj" then "nothing changed since @-" else `nothing to stage{staged}`
		)
		if refreshing then
			multibuffer.close()
		end
		return
	end
	local since = if repo.kind == "jj" then "since the working copy's parent" else "not staged"
	local summary = `{count(#excerpts, "change")} in {count(#files, "file")} {since}{staged}`
	local view = multibuffer.open(excerpts, {
		summary = summary,
		context = 2,
		base = function(path)
			return base_text(repo, string.sub(path, #repo.root + 2))
		end,
		refresh = function()
			M.show_changes(true)
		end,
	})
	multibuffer.show(view, "Changes")
end

greed.command({
	name = "changes",
	doc = "Show every change since the last commit in one buffer, to read, edit or put back",
	run = function()
		M.show_changes()
	end,
})

greed.command({
	name = "toggle-change",
	doc = "Open the change under the cursor in place, to see what it removed and put it back or stage it; again closes it",
	run = function(ctx)
		local buffer = ctx.buffer
		local change = change_shown_at(buffer, buffer:line_of(ctx.view:cursor()))
		if change == nil then
			greed.echo("no change here")
			return
		end
		local open = opened[buffer:id()] or {}
		open[change.at] = if open[change.at] then nil else true
		opened[buffer:id()] = open
		mark(buffer)
	end,
})

-- `change` as it is now in its buffer, found again by where it starts in
-- the last commit's text, or else by what it changed: putting back or
-- staging others moves it. Nil once it's gone.
local function current(change: Change): (greed.Buffer?, Change?)
	local buffer = greed.buffer(change.buffer)
	if buffer == nil then
		return nil, nil
	end
	local found = changes(buffer)
	for _, now in found do
		if now.at == change.at and now.old == change.old and now.new == change.new then
			return buffer, now
		end
	end
	for _, now in found do
		if now.old == change.old and now.new == change.new then
			return buffer, now
		end
	end
	return buffer, nil
end

local function revert(buffer: greed.Buffer, change: Change)
	buffer:edit(function(e)
		e:replace(change.from, change.to, change.old)
	end)
end

-- Stages the file at `path` as `text`: with git in what's staged, with jj
-- by squashing it into the working copy's parent. False and why when it
-- can't.
local function stage_as(path: string, text: string): (boolean, string?)
	local absolute = core.project.resolve(path)
	local repo = repo_of(absolute)
	if repo == nil then
		return false, "it isn't in a repository"
	end
	local relative = string.sub(absolute, #repo.root + 2)
	local ok, why
	if repo.kind == "jj" then
		-- jj reads the file, so it must hold what the change was found in.
		local file = greed.load(path)
		if file:modified() then
			file:save()
		end
		ok, why = staging.squash(repo, relative, text, file:text())
	else
		ok, why = staging.stage(repo, relative, text)
	end
	if ok then
		refresh(greed.load(path))
	end
	return ok, why
end

-- Stages `change` of `buffer` alone: its file as it was with that change
-- made.
local function stage(buffer: greed.Buffer, change: Change): (boolean, string?)
	local base: (string | false)? = bases[buffer:id()]
	local path = buffer:path()
	if not base or path == nil then
		return false, "it isn't in a repository"
	end
	local text = string.sub(base, 1, change.at)
		.. change.new
		.. string.sub(base, change.at + #change.old + 1)
	return stage_as(path, text)
end

-- What staging is called where `buffer`'s file is.
local function staging_word(buffer: greed.Buffer): string
	local repo = located[buffer:id()]
	return if repo and repo.kind == "jj" then "squash" else "stage"
end

greed.command({
	name = "revert-change",
	doc = "Put the change under the cursor back the way it was at the last commit",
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
		revert(buffer, change)
	end,
})

greed.command({
	name = "stage-change",
	doc = "Stage the change under the cursor for the next git commit, leaving the rest; with jj, squash it into the working copy's parent",
	run = function(ctx)
		local buffer = ctx.buffer
		local pos = ctx.view:cursor()
		if buffer:kind() == "multibuffer" then
			local path, text = multibuffer.change_at(buffer, pos)
			if path == nil or text == nil then
				greed.echo("no change here")
				return
			end
			local ok, why = stage_as(path, text)
			if not ok then
				greed.echo(`can't stage: {why}`)
			end
			M.show_changes(true)
			return
		end
		local change = change_shown_at(buffer, buffer:line_of(pos))
		if change == nil then
			greed.echo("no change here")
			return
		end
		local ok, why = stage(buffer, change)
		if not ok then
			greed.echo(`can't {staging_word(buffer)}: {why}`)
		end
	end,
})

local function what_it_did(change: Change): string
	return if change.kind == "+" then "added" elseif change.kind == "-" then "removed" else "changed"
end

-- What a change is called: what it did, and to which lines.
local function label(buffer: greed.Buffer, change: Change): string
	local first, last = lines_of(buffer, change)
	local what = what_it_did(change)
	local path = buffer:path()
	local file = if path then `{core.project.relative(path)}:` else ""
	return `{what} line{if last > first then "s" else ""} {file}{first + 1}`
end

local function object(buffer: greed.Buffer, change: Change): core.Object
	return {
		kind = "change",
		id = `change:{buffer:id()}:{change.at}`,
		label = label(buffer, change),
		value = change,
		buffer = buffer,
		from = change.from,
		to = change.to,
	}
end

-- Changes are objects: listed, inspected and pinned like any other, so an
-- agent can see them and act on them.
core.objects.kind({
	name = "change",
	doc = "A change since the last commit, in a file that's open: with git since what's staged, with jj since the working copy's parent",
	key = function(change: Change)
		return `{change.buffer}:{change.at}`
	end,
	list = function()
		local out = {}
		for id in located do
			local buffer = greed.buffer(id)
			if buffer then
				for _, change in changes(buffer) do
					table.insert(out, object(buffer, change))
				end
			end
		end
		return out
	end,
	get = function(key)
		local id, at = string.match(key, "^(%d+):(%d+)$")
		local buffer = if id then greed.buffer(tonumber(id) :: number) else nil
		if buffer == nil then
			return nil
		end
		for _, change in changes(buffer) do
			if change.at == tonumber(at) then
				return object(buffer, change)
			end
		end
		return nil
	end,
	inspect = function(change: Change)
		local buffer = greed.buffer(change.buffer)
		local repo, relative = nil, nil
		if buffer then
			repo, relative = locate(buffer)
		end
		local first = if buffer then lines_of(buffer, change) + 1 else nil
		return {
			-- From the repository's root.
			file = relative,
			repository = if repo then repo.root else nil,
			line = first,
			kind = what_it_did(change),
			removed = change.old,
			added = change.new,
		}
	end,
})

-- The changes the selection touches, as things to act on together: the
-- last first, so putting back or staging one doesn't move those before.
core.actions.finder({
	name = "change",
	find = function(view, range)
		local buffer = view:buffer()
		local top = buffer:line_of(math.min(range.anchor, range.head))
		local bottom = buffer:line_of(math.max(range.anchor, range.head))
		local found: { core.Target } = {}
		for _, change in changes(buffer) do
			local first, last = lines_of(buffer, change)
			if change.kind == "-" then
				first = math.max(first - 1, 0)
			end
			if first <= bottom and last >= top then
				local target = core.objects.target(object(buffer, change))
				target.group = "changes"
				table.insert(found, 1, target)
			end
		end
		return found
	end,
})
core.actions.action({
	kind = "change",
	name = "revert",
	doc = "Put it back the way it was at the last commit",
	danger = true,
	says = function(target)
		return `put back {target.label}`
	end,
	run = function(target)
		local buffer, change = current(target.value)
		if buffer and change then
			revert(buffer, change)
		end
	end,
})
core.actions.action({
	kind = "change",
	name = "stage",
	doc = "Stage it for the next commit; with jj, squash it into the working copy's parent",
	run = function(target)
		local buffer, change = current(target.value)
		if buffer == nil or change == nil then
			greed.echo(`{target.label} is gone`)
			return
		end
		local ok, why = stage(buffer, change)
		if not ok then
			greed.echo(`can't {staging_word(buffer)}: {why}`)
		end
	end,
})
core.actions.command("change", "blame", "blame-line", "Who last changed the line, and when")

core.actions.action({
	kind = "file",
	name = "diff",
	doc = "What changed in it since the last commit, in a buffer",
	run = function(target)
		local path = core.project.resolve(target.value)
		local repo = repo_of(path)
		if repo == nil then
			greed.echo(`{core.project.short(path)} isn't in a repository`)
			return
		end
		local relative = string.sub(path, #repo.root + 2)
		local args = if repo.kind == "jj"
			then { "diff", "--git", relative }
			else { "diff", "HEAD", "--", relative }
		local text, err = vcs(repo, args, true)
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
	name = "blame-line",
	doc = "Show who last changed the line under the cursor, and when",
	run = function(ctx)
		local repo, relative = locate(ctx.buffer)
		if repo == nil or relative == nil then
			greed.echo("this file isn't in a repository")
			return
		end
		local line = ctx.buffer:line_of(ctx.view:cursor()) + 1
		local out = if repo.kind == "jj"
			then vcs(repo, { "file", "annotate", "-r", "@", "--", `root-file:"{relative}"` })
			else vcs(repo, { "blame", "-L", `{line},{line}`, "--", relative })
		if out == nil then
			greed.echo("no history for this line")
			return
		end
		local text: string = if repo.kind == "jj"
			then string.split(out :: string, "\n")[line] or ""
			else out :: string
		-- Just the who and when, not the line's text again.
		greed.echo(string.match(text, "^[^)]*%)") or string.match(text, "^[^:]*") or "")
	end,
})

--- The files changed in the repository `dir` is in, as absolute paths: with
--- jj in the working copy's change, with git since the last commit, leaving
--- out deleted ones. Nil and why not outside a repository.
function M.changed_files(dir: string): ({ string }?, string?)
	local repo = repo_of(dir .. "/.")
	if repo == nil then
		return nil, "not in a repository"
	end
	local out = {}
	for _, relative in changed_files(repo) do
		table.insert(out, `{repo.root}/{relative}`)
	end
	return out, nil
end

greed.command({
	name = "pick-changed-file",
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

--- The changes in progress in the repository `dir` is in, as a diff: with
--- jj the working copy's change; with git what's staged, or everything when
--- nothing is. Also which it is ("jj" or "git"), or nil and why not.
function M.diff(dir: string): (string?, string?)
	local repo = repo_of(dir .. "/.")
	if repo == nil then
		return nil, "not in a repository"
	end
	if repo.kind == "jj" then
		return vcs(repo, { "diff", "--git" }, true), "jj"
	end
	local staged = vcs(repo, { "diff", "--cached" })
	if staged and staged ~= "" then
		return staged, "git"
	end
	return vcs(repo, { "diff" }), "git"
end

--- Describes the changes in progress in the repository `dir` is in with
--- `message`: with jj the working copy's description; with git a commit of
--- what's staged. Returns false and why when it can't.
function M.describe(dir: string, message: string): (boolean, string?)
	local repo = repo_of(dir .. "/.")
	if repo == nil then
		return false, "not in a repository"
	end
	local args = if repo.kind == "jj"
		then { "jj", "describe", "-m", message }
		else { "git", "commit", "-q", "-m", message }
	local done, err = greed.process.run(args, { cwd = repo.root })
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
		return false, "the files aren't in a repository"
	end
	local relative: { string } = {}
	-- jj reads paths as patterns, so each is quoted as one exact file.
	local exact: { string } = {}
	for _, path in paths do
		local buffer = greed.load(path)
		if buffer:modified() then
			buffer:save()
		end
		local from_root = string.sub(core.project.resolve(path), #repo.root + 2)
		table.insert(relative, from_root)
		table.insert(exact, `file:"{(string.gsub(from_root, '["\\]', "\\%0"))}"`)
	end
	local steps: { { string } } = if repo.kind == "jj"
		then { { "commit", "-m", message, table.unpack(exact) } }
		else {
			{ "add", "--", table.unpack(relative) },
			{ "commit", "-q", "-m", message, "--", table.unpack(relative) },
		}
	for _, args in steps do
		local done, err = greed.process.run({ repo.kind, table.unpack(args) }, { cwd = repo.root })
		if done == nil or done.code ~= 0 then
			return false, if done then done.stderr else err
		end
	end
	return true, nil
end

greed.command({
	name = "operation-commit",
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

greed.keymap.bind({ role = "command" }, {
	["] g"] = "next-change",
	["[ g"] = "prev-change",
	["] G"] = "last-change",
	["[ G"] = "first-change",
})
-- Helix's text object keys for them.
greed.keymap.bind({ style = "helix", role = "command" }, {
	["m i g"] = "select-inside-change",
	["m a g"] = "select-around-change",
})

greed.keymap.bind({ layer = "leader" }, {
	["g s"] = "changes",
	["g l"] = "change-stack",
	["g g"] = "pick-changed-file",
	["g r"] = "revert-change",
	["g d"] = "toggle-change",
	["g a"] = "stage-change",
	["g S"] = "staged",
	["g b"] = "blame-line",
	["u c"] = "operation-commit",
})

return M
