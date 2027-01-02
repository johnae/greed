-- Files that go to the page a piece at a time, as it asks: what's attached
-- to a chat message or a mail.

local greed = require("@greed")

local M = {}

--- The biggest file that goes to the page, and how much of one goes at a
--- time, in bytes.
M.MOST = 50 * 1024 * 1024
M.PIECE = 512 * 1024

--- Why a file that's too big doesn't go.
function M.too_big(): string
	return `it's over {M.MOST // (1024 * 1024)} MB`
end

-- The piece `bytes` are, as the page gets it, of a file `size` long.
local function piece(bytes: string, size: number): { [string]: any }
	return { data = greed.base64.encode(bytes), size = size }
end

-- Where the page wants a piece from, in bytes.
local function start(from: any): number
	return math.max(0, math.floor(tonumber(from) or 0))
end

--- The piece of the file at `path` from byte `from` on, in base64, and the
--- `size` of it all, or nil and why.
function M.of_file(path: string, from: any): (any, string?)
	local stat, trouble = greed.fs.stat(path)
	if stat == nil then
		return nil, trouble or "it's gone"
	elseif stat.size > M.MOST then
		return nil, M.too_big()
	end
	local bytes, why = greed.fs.read_bytes(path, M.PIECE, start(from))
	if bytes == nil then
		return nil, why
	end
	return piece(bytes, stat.size), nil
end

--- The piece of file `name` from byte `from` on, in base64, and the `size`
--- of it all, or nil and why. `fetch` gets the file, kept in `kept` until the
--- last piece went.
function M.of(
	kept: { [string]: string },
	name: string,
	from: any,
	fetch: () -> (string?, string?)
): (any, string?)
	local whole = kept[name]
	if whole == nil then
		local bytes, why = fetch()
		if bytes == nil then
			return nil, why
		end
		whole = bytes
	end
	if #whole > M.MOST then
		return nil, M.too_big()
	end
	local at = start(from)
	if at + M.PIECE < #whole then
		kept[name] = whole
	else
		kept[name] = nil
	end
	return piece(string.sub(whole, at + 1, at + M.PIECE), #whole), nil
end

return M
