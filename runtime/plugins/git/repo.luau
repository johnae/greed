-- Finding the git repository a file is in, and running git there.

local greed = require("@greed")
local core = require("@core")

local M = {}

export type Repo = { root: string }

local function parent(path: string): string?
	return string.match(path, "^(.*)/[^/]*$")
end

--- The git repository `path` is in, if any.
function M.repo_of(path: string): Repo?
	local dir = parent(path)
	while dir and dir ~= "" do
		if greed.fs.stat(dir .. "/.git") then
			return { root = dir }
		end
		dir = parent(dir)
	end
	return nil
end

--- See `core.project.identity`.
M.identity = core.project.identity

--- The repository `buffer`'s file is in, and the file's path from its root.
function M.locate(buffer: greed.Buffer): (Repo?, string?)
	local path = buffer:path()
	local repo = path and M.repo_of(path)
	if path == nil or repo == nil then
		return nil, nil
	end
	return repo, string.sub(path, #repo.root + 2)
end

--- Runs git `args` in `repo`'s root and returns what it printed, or nil and
--- why if it failed.
function M.run(repo: Repo, args: { string }): (string?, string?)
	local command = { "git", table.unpack(args) }
	local done, err = greed.process.run(command, { cwd = repo.root })
	if done == nil or done.code ~= 0 then
		local why = if done then done.stderr else err or ""
		return nil, string.match(why, "^%s*(.-)%s*$")
	end
	return done.stdout, nil
end

--- What `run` printed, without the whitespace around it, or nil if it
--- failed or printed nothing.
function M.trimmed(repo: Repo, args: { string }): string?
	local text = M.run(repo, args)
	local inner = text and string.match(text, "^%s*(.-)%s*$")
	return if inner and inner ~= "" then inner else nil
end

return M
