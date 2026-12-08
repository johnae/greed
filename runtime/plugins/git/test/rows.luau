-- The rows of `git status` and `git log` in a shell, as the git plugin
-- reads them. Each sample is printed by a stand-in for the program and run
-- as typed, so a change in how they're read shows here first.

local test = require("@greed/test")
local greed = require("@greed")
local core = require("@core")
local shell = require("@shell")

type Shell = typeof(shell.open())
type Block = typeof(assert(shell.run(shell.open(), "true")))

-- A sample: the line run, what it printed, what its rows are called, and
-- the id (with the label, when given) of each row that's an object.
type Sample = {
	name: string,
	line: string,
	output: string,
	many: string,
	rows: { { id: string, label: string? } },
}

local SAMPLES: { Sample } = {
	{
		name = "git status -s",
		line = "git status -s",
		output = " M a.txt\n D c.txt\nRM b.txt -> moved.txt\n?? new.txt\n",
		many = "changed files",
		rows = {
			{ id = "changed-file:DIR/a.txt", label = "a.txt" },
			{ id = "changed-file:DIR/c.txt" },
			{ id = "changed-file:DIR/moved.txt", label = "moved.txt" },
			{ id = "changed-file:DIR/new.txt" },
		},
	},
	{
		name = "git status",
		line = "git status",
		output = [[
On branch main
Changes to be committed:
  (use "git restore --staged <file>..." to unstage)
	modified:   a.txt
	renamed:    b.txt -> moved.txt

Changes not staged for commit:
  (use "git add/rm <file>..." to update what will be committed)
  (use "git restore <file>..." to discard changes in working directory)
	deleted:    c.txt

Untracked files:
  (use "git add <file>..." to include in what will be committed)
	new.txt

]],
		many = "changed files",
		rows = {
			{ id = "changed-file:DIR/a.txt" },
			{ id = "changed-file:DIR/moved.txt" },
			{ id = "changed-file:DIR/c.txt" },
			{ id = "changed-file:DIR/new.txt" },
		},
	},
	{
		name = "git log --oneline",
		line = "git log --oneline",
		output = "8c16b60 second (wip)\nb84a092 first commit\n",
		many = "commits",
		rows = {
			{ id = "commit:8c16b60", label = "8c16b60 second (wip)" },
			{ id = "commit:b84a092" },
		},
	},
	{
		name = "git log --oneline --graph",
		line = "git log --oneline --graph",
		output = "*   d4e5f6a Merge branch 'topic'\n|\\  \n| * 8c16b60 second (wip)\n|/  \n* b84a092 first commit\n",
		many = "commits",
		rows = { { id = "commit:d4e5f6a" }, { id = "commit:8c16b60" }, { id = "commit:b84a092" } },
	},
	{
		name = "git log",
		line = "git log -2",
		output = [[
commit 8c16b60bf9b582865f56f13a745300eee4ca98fe
Author: t <a@b>
Date:   Sat Oct 10 20:32:27 2026 +0200

    second (wip)

commit b84a0926491ee1c7d27222fa19ab4742a99f0879
Author: t <a@b>
Date:   Sat Oct 10 20:32:27 2026 +0200

    first commit
]],
		many = "commits",
		rows = {
			{ id = "commit:8c16b60bf9b5", label = "8c16b60bf9b5 second (wip)" },
			{ id = "commit:b84a0926491e", label = "b84a0926491e first commit" },
		},
	},
}

-- A shell in a folder whose `bin` comes first on PATH, the folder given.
local function open(t: test.TestContext, files: { [string]: string }): (Shell, string)
	local dir = t:tempdir(files)
	greed.option.set("shell-fallback", "sh")
	t:run("shell")
	local sh = assert(shell.of(greed.view():buffer()))
	sh.cwd = dir
	local path = assert(greed.process.run({ "printenv", "PATH" })).stdout
	sh.env.PATH = `{dir}/bin:{string.gsub(path, "\n$", "")}`
	return sh, dir
end

local function ran(t: test.TestContext, sh: Shell, line: string): Block
	local block = assert(shell.run(sh, line, { view = greed.view() }))
	t:wait_for(function()
		return block.status ~= "running"
	end)
	return block
end

-- The objects `block`'s rows are.
local function rows_of(sh: Shell, block: Block): { core.Object }
	local here = assert(core.objects.get(`shell-block:{sh.buffer:id()}.{block.number}`))
	return core.objects.related(here).rows or {}
end

for _, sample in SAMPLES do
	test(`{sample.name}: rows are {sample.many}`, function(t)
		local sh, dir = open(t, {
			["bin/git"] = `#!/bin/sh\ncat "$(dirname "$0")/output"\n`,
			["bin/output"] = sample.output,
			[".git/HEAD"] = "",
		})
		assert(greed.process.run({ "chmod", "+x", `{dir}/bin/git` }))
		local block = ran(t, sh, sample.line)
		assert(block.table, `no table in: {block.output}`)
		local many = if block.called then block.called.many else "nothing"
		assert(many == sample.many, `{sample.many} expected, got {many}`)
		local found = rows_of(sh, block)
		assert(#found == #sample.rows, `{#sample.rows} rows expected, got {#found}`)
		for i, want in sample.rows do
			local id = string.gsub(want.id, "DIR", dir)
			assert(found[i].id == id, `row {i}: {id} expected, got {found[i].id}`)
			assert(want.label == nil or found[i].label == want.label, found[i].label)
		end
	end)
end

-- A shell whose `git` prints `output`, whatever it's asked.
local function printing(t: test.TestContext, output: string): Shell
	local sh, dir = open(t, {
		["bin/git"] = `#!/bin/sh\ncat "$(dirname "$0")/output"\n`,
		["bin/output"] = output,
	})
	assert(greed.process.run({ "chmod", "+x", `{dir}/bin/git` }))
	return sh
end

-- Runs `object`'s action `name` and gives back the command it ran.
local function act(t: test.TestContext, sh: Shell, object: core.Object, name: string): string
	local count = #sh.blocks
	assert(core.objects.act(object, name), name)
	t:wait_for(function()
		return #sh.blocks > count and sh.blocks[#sh.blocks].status ~= "running"
	end)
	return sh.blocks[#sh.blocks].command
end

test("changed files and commits run git in their repository", function(t)
	local sh = printing(t, " M a.txt\n")
	local dir = sh.cwd
	greed.fs.write(`{dir}/.git/HEAD`, "")
	ran(t, sh, "git status -s")
	local file = assert(core.objects.get(`changed-file:{dir}/a.txt`))
	local diffed = act(t, sh, file, "diff")
	assert(diffed == `git -C {dir} diff HEAD -- {dir}/a.txt`, diffed)
	assert(act(t, sh, file, "stage") == `git -C {dir} add -- {dir}/a.txt`)
	assert(assert(core.objects.related(file).path)[1].id == `file:{dir}/a.txt`)
end)

test("this machine's git status lists changed files that stage for real", function(t)
	if greed.which("git") == nil then
		return
	end
	local sh, dir = open(t, { ["notes.txt"] = "hello\n" })
	ran(t, sh, "git init -q")
	local status = ran(t, sh, "git status -s")
	assert(status.called and status.called.many == "changed files", status.output)
	local notes = assert(core.objects.get(`changed-file:{dir}/notes.txt`), status.output)
	assert(core.objects.inspect(notes).status == "untracked")
	act(t, sh, notes, "stage")
	ran(t, sh, "git status -s")
	local staged = assert(core.objects.get(`changed-file:{dir}/notes.txt`))
	local state = core.objects.inspect(staged)
	assert(state.status == "added" and state.staged == "yes", state.status)
end)

test("git branch, remote -v and stash list are read as tables", function()
	local tables = shell.tables
	local branches = assert(
		tables.parse(
			"* (no branch) c484b81e fix: a\n  hoard       2107a4ed feat: b\n  main\n",
			"git branch -v"
		)
	)
	assert(
		table.concat(branches.columns, ",") == "mark,name,commit,subject",
		table.concat(branches.columns, ",")
	)
	assert(branches.rows[1].name == "(no branch)" and branches.rows[2].commit == "2107a4ed")
	assert(branches.rows[3].name == "main" and branches.rows[3].commit == nil)
	local remotes = assert(
		tables.parse(
			"origin\tgit@host:a/b.git (fetch)\norigin\tgit@host:a/b.git (push)\n",
			"git remote -v"
		)
	)
	assert(
		remotes.rows[2].use == "push" and remotes.rows[1].url == "git@host:a/b.git",
		remotes.rows[2].use
	)
	local stashes = assert(
		tables.parse(
			"stash@{0}: WIP on main: c484b81e fix\nstash@{1}: On hoard: notes\n",
			"git stash list"
		)
	)
	assert(
		stashes.rows[2].stash == "stash@{1}" and stashes.rows[2].message == "notes",
		stashes.rows[2].message
	)
	assert(tables.parse("", "git stash list") == nil, "nothing stashed is no table")
end)
