-- What agents don't get to read: files with keys of Greed's own, and
-- buffers made for your eyes only, like a code that pairs a phone.

local greed = require("@greed")
local core = require("@core")

local M = {}

--- What an agent is told when it asks for a private buffer.
M.REFUSED = "that's for the user's eyes only: agents don't read it"

-- Where each private file is, asked each time; nil when it has no place.
local files: { () -> string? } = {}

--- Keeps the file `where` gives the path of from agents. It goes when the
--- plugin that added it does.
function M.file(where: () -> string?)
	greed.plugin.cleanup(core.registry.put(files, where))
end

--- The paths of the private files.
function M.paths(): { string }
	local list: { string } = {}
	for _, where in files do
		local path = where()
		if path then
			table.insert(list, path)
		end
	end
	return list
end

--- Whether `path` is a private file, by any link to it.
function M.is(path: string): boolean
	local real = greed.fs.real(core.project.resolve(path))
	for _, private in M.paths() do
		if greed.fs.real(private) == real then
			return true
		end
	end
	return false
end

--- Whether `text`, like a command line, names a private file.
function M.named_in(text: string): boolean
	for _, path in M.paths() do
		local name = string.match(path, "[^/]+$")
		if name and string.find(text, name, 1, true) then
			return true
		end
	end
	return false
end

--- Fails if `path` is a private file.
function M.check(path: string)
	if M.is(path) then
		error(`{path} holds keys of Greed's own: agents don't read it`, 0)
	end
end

--- Whether `buffer` is for the user's eyes only, or shows a private file.
function M.hides(buffer: greed.Buffer): boolean
	local path = buffer:path()
	return buffer:private() or (path ~= nil and M.is(path))
end

--- Fails if agents don't read `buffer`.
function M.check_buffer(buffer: greed.Buffer)
	if M.hides(buffer) then
		error(M.REFUSED, 0)
	end
end

return M
