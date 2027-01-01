-- Where the assistant keeps what it has to know after a restart: its jobs,
-- how they are, and its reports, in Greed's data folder. Only its own
-- session writes there.

local greed = require("@greed")

local M = {}

--- Fails when what calls this may not write files, like another plugin
--- without `fs.write`: asked before anything changes, so one that can't keep
--- a yes can't say it for you either.
function M.may_write()
	local dir = M.folder()
	if dir then
		greed.fs.mkdir(dir)
	end
end

--- The folder, or nil when there's none to keep anything in.
function M.folder(): string?
	local data = greed.fs.dirs().data
	return if data then `{data}/assistant` else nil
end

--- What's kept as `name`, or nil.
function M.load(name: string): any
	local dir = M.folder()
	local text = if dir then greed.fs.read(`{dir}/{name}.json`) else nil
	local ok, value = pcall(greed.json.decode, text or "")
	return if ok and type(value) == "table" then value else nil
end

--- Keeps `value` as `name`.
function M.save(name: string, value: any)
	local dir = M.folder()
	if dir == nil then
		return
	end
	greed.fs.mkdir(dir)
	local ok, why =
		greed.fs.write(`{dir}/{name}.json`, greed.json.encode(value), { private = true })
	if not ok then
		greed.echo(`the assistant's {name} couldn't be kept: {why or "?"}`)
	end
end

return M
