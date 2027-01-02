-- The devices paired with the web page, and the one-time codes that pair
-- them. Kept in Greed's data folder, readable only by you. Any session may
-- read them, but only the hub writes: two sessions writing at once would
-- undo each other, and a device let go could come back. Only hashes are
-- kept: a device's token stays on the device.

local greed = require("@greed")

local M = {}

--- What a device may be let see, in the order shown, with what it is in
--- words. One just paired sees what's `first`.
M.AREAS = {
	{ name = "agents", what = "your agents, assistant and todos", first = true },
	{ name = "chat", what = "your chat", first = false },
	{ name = "mail", what = "your mail", first = false },
}

--- A paired device: its name as it said it, when it was paired and last
--- seen (seconds, like `os.time()`), the hash of its token, where its
--- browser takes push messages for it, if it asked for them, and which
--- `M.AREAS` it may see, if you changed that (`M.sees`).
export type Device = {
	id: string,
	name: string,
	created: number,
	seen: number?,
	hash: string,
	push: string?,
	may: { [string]: boolean }?,
}

-- A pairing code not used yet: its hash, and until when it works.
type Code = { hash: string, expires: number }

type Kept = { devices: { Device }, codes: { Code } }

--- How long a pairing code works, in seconds.
M.CODE_LIFE = 600

--- Greed's data folder, where the devices are kept; tests point it
--- elsewhere.
M.dirs = { data = greed.fs.dirs().data }

--- Where the devices and codes are kept, if there's a place.
function M.file(): string?
	local data = M.dirs.data
	return if data then `{data}/web-devices.json` else nil
end

-- Fails when there's a file it can't read: taking that as no devices would
-- let them all go.
local function read(): Kept
	local path = M.file()
	if path == nil or greed.fs.stat(path) == nil then
		return { devices = {}, codes = {} }
	end
	local text, why = greed.fs.read(path)
	local kept = if text then greed.json.decode(text) else nil
	if type(kept) ~= "table" then
		error(`can't read the paired devices: {why or path .. " isn't JSON"}`, 0)
	end
	return {
		devices = if type(kept.devices) == "table" then kept.devices else {},
		codes = if type(kept.codes) == "table" then kept.codes else {},
	}
end

local function write(kept: Kept)
	local path = M.file()
	if path == nil then
		error("Greed has no data folder to keep paired devices in")
	end
	local now = os.time()
	local codes: { Code } = {}
	for _, code in kept.codes do
		if code.expires > now then
			table.insert(codes, code)
		end
	end
	assert(greed.fs.write(
		path,
		greed.json.encode({
			devices = greed.json.array(kept.devices),
			codes = greed.json.array(codes),
		}),
		{ private = true }
	))
end

--- The paired devices, oldest first.
function M.list(): { Device }
	return read().devices
end

--- Whether `device` may see `area`, one of `M.AREAS`.
function M.sees(device: Device, area: string): boolean
	local may = device.may
	if type(may) == "table" and may[area] ~= nil then
		return may[area] == true
	end
	for _, one in M.AREAS do
		if one.name == area then
			return one.first
		end
	end
	return false
end

--- Whether device `id` is still paired and may see `area` now.
function M.allowed(id: string, area: string): boolean
	for _, device in M.list() do
		if device.id == id then
			return M.sees(device, area)
		end
	end
	return false
end

--- A one-time code and its hash, which pairs nothing until the hub expects
--- it (`M.expect`).
function M.fresh(): (string, string)
	local code = greed.hash.random(16)
	return code, greed.hash.sha256(code)
end

--- Lets the code with `hash` pair one device within `M.CODE_LIFE` seconds.
function M.expect(hash: string)
	local kept = read()
	table.insert(kept.codes, { hash = hash, expires = os.time() + M.CODE_LIFE })
	write(kept)
end

--- Has the code with `hash` pair nothing any more.
function M.drop(hash: string)
	local kept = read()
	for i, code in kept.codes do
		if code.hash == hash then
			table.remove(kept.codes, i)
			write(kept)
			return
		end
	end
end

--- Makes a one-time code that pairs one device within `M.CODE_LIFE`
--- seconds.
function M.code(): string
	local code, hash = M.fresh()
	M.expect(hash)
	return code
end

--- Pairs a device named `name` with `code`, which then no longer works:
--- the device and the token it signs in with from then on. Nil and why for
--- a code that's wrong, used or too old.
function M.pair(code: string, name: string): (Device?, string?, string?)
	local kept = read()
	local hash = greed.hash.sha256(code)
	local now = os.time()
	for i, waiting in kept.codes do
		if waiting.hash == hash then
			table.remove(kept.codes, i)
			if waiting.expires <= now then
				write(kept)
				return nil, nil, "this pairing code is too old; make a new one with :web-pair"
			end
			local token = greed.hash.random(32)
			local device: Device = {
				id = greed.hash.random(6),
				name = string.sub(name, 1, 60),
				created = now,
				seen = now,
				hash = greed.hash.sha256(token),
			}
			table.insert(kept.devices, device)
			write(kept)
			return device, token, nil
		end
	end
	return nil, nil, "this pairing code isn't one Greed made, or it was used already"
end

--- How long, in seconds, a device may go unseen before it has to be
--- paired again.
M.IDLE = 60 * 24 * 3600

--- How often, in seconds, it's noted that a device was seen.
M.SEEN_EVERY = 300

--- The device that signs in with `token`, marked as seen now; nil for one
--- that isn't paired, was let go, or wasn't seen for `M.IDLE` (which lets
--- it go).
function M.find(token: string): Device?
	local hash = greed.hash.sha256(token)
	local kept = read()
	local now = os.time()
	for i, device in kept.devices do
		if device.hash == hash then
			local ago = now - (device.seen or device.created)
			if ago > M.IDLE then
				table.remove(kept.devices, i)
				write(kept)
				return nil
			end
			if device.seen == nil or ago >= M.SEEN_EVERY then
				device.seen = now
				write(kept)
			end
			return device
		end
	end
	return nil
end

--- Sets where device `id` takes push messages (nil: it takes none). False
--- if there's no such device.
function M.set_push(id: string, endpoint: string?): boolean
	local kept = read()
	for _, device in kept.devices do
		if device.id == id then
			device.push = endpoint
			write(kept)
			return true
		end
	end
	return false
end

--- Lets device `id` see `area`, or no longer. False if there's no such
--- device or area.
function M.let_see(id: string, area: string, on: boolean): boolean
	local kept = read()
	for _, device in kept.devices do
		if device.id == id then
			local may: { [string]: boolean } = {}
			local known = false
			for _, one in M.AREAS do
				known = known or one.name == area
				may[one.name] = if one.name == area then on else M.sees(device, one.name)
			end
			if known then
				device.may = may
				write(kept)
			end
			return known
		end
	end
	return false
end

--- Lets go of device `id`, so its token no longer signs in. False if
--- there's none.
function M.revoke(id: string): boolean
	local kept = read()
	for i, device in kept.devices do
		if device.id == id then
			table.remove(kept.devices, i)
			write(kept)
			return true
		end
	end
	return false
end

return M
