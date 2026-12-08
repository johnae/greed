-- git's output in the shell as things: the files `git status` lists are
-- changed files (diff, stage, restore), `git log`'s lines commits (show,
-- checkout, cherry-pick, revert). Actions name the repository the block
-- ran in, so an old block still acts there.

local core = require("@core")
local shell = require("@shell")

type Block = shell.Block
type Shell = shell.Shell
type Table = shell.Table
type Thing = shell.Thing

-- `text`'s lines, without the carriage returns a terminal adds.
local function lines_of(text: string): { string }
	return string.split((string.gsub(text, "\r", "")), "\n")
end

-- What's left of `line` after the graph `git log --graph` draws before it.
local GRAPH = {
	" ",
	"│",
	"├",
	"┤",
	"─",
	"╮",
	"╯",
	"╭",
	"╰",
	"┬",
	"┴",
	"┼",
	"|",
	"/",
	"\\",
	"~",
	"*",
}
local function ungraphed(line: string): string
	local stripped = true
	while stripped do
		stripped = false
		for _, piece in GRAPH do
			if string.sub(line, 1, #piece) == piece then
				line = string.sub(line, #piece + 1)
				stripped = true
			end
		end
	end
	return line
end

-- What a two-letter code of `git status -s` says: what happened to the
-- file and whether that's staged.
local CODES: { [string]: string } = {
	M = "modified",
	A = "added",
	D = "deleted",
	R = "renamed",
	C = "copied",
	U = "conflict",
	T = "type changed",
	["?"] = "untracked",
}

-- The path a rename leads to: `old -> new`.
local function renamed(path: string): string
	return string.match(path, " %-> (.+)$") or path
end

-- A table of changed files from `rows`, each `{ status, staged, path }`,
-- on the lines `at`.
local function files_table(rows: { { string } }, at: { number }): Table?
	if #rows == 0 then
		return nil
	end
	local out: { { [string]: string } } = {}
	for _, row in rows do
		local cells: { [string]: string } = { STATUS = row[1], STAGED = row[2], PATH = row[3] }
		table.insert(out, cells)
	end
	return { columns = { "STATUS", "STAGED", "PATH" }, rows = out, at = at }
end

-- `git status`, short (`-s`, `--porcelain`) or long.
shell.parser("^git status", function(text: string): any
	local rows: { { string } } = {}
	local at: { number } = {}
	local section: string? = nil
	for i, line in lines_of(text) do
		local code, path = string.match(line, "^([ MADRCUT?!][ MADRCUT?!]) (.+)$")
		local heading = string.match(line, "^(%u[%a ]+):$")
		local name, file = string.match(line, "^%s+(%a[%a ]*):%s+(.+)$")
		if heading then
			section = heading
		elseif code and path and section == nil then
			local x, y = string.sub(code, 1, 1), string.sub(code, 2, 2)
			local status = CODES[if y ~= " " then y else x] or code
			local staged = if x == " " or x == "?" then "no" elseif y == " " then "yes" else "partly"
			table.insert(rows, { status, staged, renamed(path) })
			table.insert(at, i)
		elseif name and file and section then
			local staged = if string.find(section, "to be committed", 1, true) then "yes" else "no"
			table.insert(rows, { name, staged, renamed(file) })
			table.insert(at, i)
		elseif section and string.find(section, "Untracked", 1, true) then
			local untracked = string.match(line, "^%s+([^%s(].*)$")
			if untracked then
				table.insert(rows, { "untracked", "no", untracked })
				table.insert(at, i)
			end
		end
	end
	return files_table(rows, at)
end)

-- `git log`, as one line each (`--oneline`, with `--graph` too) or in full.
shell.parser("^git log", function(text: string): any
	local rows: { { [string]: string } } = {}
	local at: { number } = {}
	local open: { [string]: string }? = nil
	for i, line in lines_of(text) do
		local plain = ungraphed(line)
		local full = string.match(plain, "^commit (%x+)")
		local sha, subject = string.match(plain, "^(%x%x%x%x%x%x%x+) (.*)$")
		if full then
			local commit: { [string]: string } = { SHA = string.sub(full, 1, 12), SUBJECT = "" }
			open = commit
			table.insert(rows, commit)
			table.insert(at, i)
		elseif open then
			if open.SUBJECT == "" and plain ~= "" and not string.match(plain, "^%a+:") then
				open.SUBJECT = plain
			end
		elseif sha and subject then
			local commit: { [string]: string } = { SHA = sha, SUBJECT = subject }
			table.insert(rows, commit)
			table.insert(at, i)
		end
	end
	return if #rows > 0 then { columns = { "SHA", "SUBJECT" }, rows = rows, at = at } else nil
end)

-- `git branch`, with `-v` the commit each is on.
shell.parser(
	"^git branch",
	[[line start mark: one of "*+ " " " name: ("(" until ")" ")" or 1+ none of " ")
		optional (1+ space commit: 7+ hex " " subject: until text end)]]
)

-- `git remote -v`: each remote's address for fetching and for pushing.
shell.parser(
	"^git remote %-v",
	[[line start name: until "\t" "\t" url: until " (" " (" use: until ")" ")"]]
)

-- `git stash list`.
shell.parser(
	"^git stash list",
	[[line start stash: ("stash@{" until "}" "}") ": " on: until ": " ": " message: until text end]]
)

-- What a block of a repository's command keeps: the repository's root.
local function repository(marker: string): (block: Block, sh: Shell) -> any
	return function(block: Block, _sh: Shell): any
		return core.project.nearest(block.cwd, marker)
	end
end

-- A changed file on `row`, in the repository at `root`.
local function changed_file(row: { [string]: string }, root: string, block: Block): Thing?
	local path = row.PATH
	if path == nil or path == "" then
		return nil
	end
	local full = core.project.resolve(path, block.cwd)
	return {
		kind = "changed-file",
		label = path,
		key = full,
		value = { path = full, status = row.STATUS, staged = row.STAGED, root = root },
		cells = { PATH = { kind = "file", label = path, value = full } },
	}
end

shell.kind({
	name = "git-status",
	match = "^git status",
	capture = repository(".git"),
	row = function(row: { [string]: string }, root: any, block: Block): Thing?
		return changed_file(row, root, block)
	end,
	called = function(): (string, string)
		return "changed file", "changed files"
	end,
})

shell.kind({
	name = "git-log",
	match = "^git log",
	capture = repository(".git"),
	row = function(row: { [string]: string }, root: any): Thing?
		local sha = row.SHA
		if sha == nil or sha == "" then
			return nil
		end
		return {
			kind = "commit",
			label = `{sha} {row.SUBJECT or ""}`,
			key = sha,
			value = { sha = sha, subject = row.SUBJECT, root = root },
		}
	end,
	called = function(): (string, string)
		return "commit", "commits"
	end,
})

core.objects.kind({ name = "changed-file", doc = "A file git says has changed, by its path" })
core.objects.kind({
	name = "commit",
	doc = "A git commit, by its hash",
	refs = function(value: any): { string }
		return if type(value) == "table"
				and type(value.sha) == "string"
				and #value.sha >= 7
			then { string.lower(string.sub(value.sha, 1, 7)) }
			else {}
	end,
})

-- `git` with `args`, in the repository at `value.root`.
local function git(args: string, value: any): string
	return `git -C {shell.quote(value.root)} {args}`
end

shell.action_command("changed-file", "diff", function(value: any): string
	return git(`diff HEAD -- {shell.quote(value.path)}`, value)
end, { doc = "What changed in it", default = true })
shell.action_command("changed-file", "stage", function(value: any): string
	return git(`add -- {shell.quote(value.path)}`, value)
end, { doc = "Stage it for the next commit" })
shell.action_command("changed-file", "unstage", function(value: any): string
	return git(`restore --staged -- {shell.quote(value.path)}`, value)
end, { doc = "Take it out of what's staged" })
shell.action_command("changed-file", "restore", function(value: any): string
	return git(`restore -- {shell.quote(value.path)}`, value)
end, { doc = "Throw away its changes", danger = true })
core.actions.action({
	kind = "changed-file",
	name = "open",
	doc = "Open it here",
	run = function(target)
		core.file.open(target.value.path)
	end,
})

shell.action_command("commit", "show", function(value: any): string
	return git(`show {value.sha}`, value)
end, { doc = "Its message and what it changed", default = true })
shell.action_command("commit", "checkout", function(value: any): string
	return git(`checkout {value.sha}`, value)
end, { doc = "Make the working copy what it was there" })
shell.action_command("commit", "cherry-pick", function(value: any): string
	return git(`cherry-pick {value.sha}`, value)
end, { doc = "Make the same change on top of where you are" })
shell.action_command("commit", "revert", function(value: any): string
	return git(`revert {value.sha}`, value)
end, { doc = "A new commit undoing it", danger = true })

return {}
