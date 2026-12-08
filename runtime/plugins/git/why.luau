-- "Why is this here": the history of some lines. `space G w` shows, for the
-- selected lines, each commit that made them as they are, newest first,
-- with who made it, when, its message and its diff. Agents get the same as
-- the `why` tool, so asking "why does this check exist?" comes with the
-- commits that added it: `git log -L`, every commit that touched the lines.
local greed = require("@greed")
local core = require("@core")
local agent = require("@agent")
local multibuffer = require("@multibuffer")
local diffs = require("./diffs")
local repos = require("./repo")

type Repo = repos.Repo

local M = {}

-- How many commits are shown at most.
local LIMIT = 20

local function history(
	repo: Repo,
	relative: string,
	first: number,
	last: number
): (string?, string?)
	local text = repos.run(repo, {
		"log",
		`-n{LIMIT}`,
		"--no-color",
		"--format=%h  %an  %ar%n%n%B",
		`-L{first},{last}:{relative}`,
	})
	if text == nil or text == "" then
		return nil, "git has no history for these lines"
	end
	return text, nil
end

--- The history of lines `first` to `last` (from 1) of the file at `path`:
--- each commit that made them as they are, newest first. Nil and why not.
function M.history(path: string, first: number, last: number): (string?, string?)
	local absolute = core.project.resolve(path)
	local repo = repos.repo_of(absolute)
	if repo == nil then
		return nil, "the file isn't in a repository"
	end
	local relative = string.sub(absolute, #repo.root + 2)
	local text, err = history(repo, relative, first, last)
	if text == nil then
		return nil, err
	end
	local which = if first == last then `line {first}` else `lines {first}-{last}`
	return `Why {which} of {relative} are as they are\n\n{text}`, nil
end

greed.command({
	name = "git-why-lines",
	doc = "Show how the selected lines came to be: each commit that made them, with its message and diff",
	run = function(ctx)
		local path = ctx.buffer:path()
		if path == nil then
			greed.echo("this buffer has no file")
			return
		end
		local selection = ctx.view:selection()
		local range = selection.ranges[selection.primary]
		local from, to = core.text.span(range)
		local first = ctx.buffer:line_of(from) + 1
		local last = ctx.buffer:line_of(math.max(from, to - 1)) + 1
		local text, err = M.history(path, first, last)
		if text == nil then
			greed.echo(err :: string)
			return
		end
		multibuffer.show(diffs.buffer("git-why", text), "Why")
	end,
})

agent.tool({
	name = "why",
	group = "history",
	description = "How some lines of a file came to be: each commit that made them as they are, newest first, with who, when, its message and diff",
	input = agent.schema.object({
		path = { type = "string" },
		from_line = { type = "integer", description = "First line, from 1" },
		to_line = { type = "integer", description = "Last line; the first if left out" },
	}, { "path", "from_line" }),
	run = function(args)
		local text, err = M.history(args.path, args.from_line, args.to_line or args.from_line)
		if text == nil then
			error(err, 0)
		end
		return text
	end,
})

greed.keymap.bind({ kind = "git-why" }, { q = "multibuffer-close" })

return M
