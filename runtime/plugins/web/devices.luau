-- The devices paired with the web page, and the one-time codes that pair
-- them. Kept in Greed's data folder, readable only by you, so any session
-- can make a code and the hub's page can take it. Only hashes are kept: a
-- device's token stays on the device.

local greed = require("@greed")

local M = {}

--- A paired device: its name as it said it, when it was paired and last
--- seen (seconds, like `os.time()`), the hash of its token, and where its
--- browser takes push messages for it, if it asked for them.
export type Device = {
	id: string,
	name: string,
	created: number,
	seen: number?,
	hash: string,
	push: string?,
}

-- A pairing code not used yet: its hash, and until when it works.
type Code = { hash: string, expires: number }

type Kept = { devices: { Device }, codes: { Code } }

--- How long a pairing code works, in seconds.
M.CODE_LIFE = 600

--- Greed's data folder, where the devices are kept; tests point it
--- elsewhere.
M.dirs = { data = greed.fs.dirs().data }

local function file(): string?
	local data = M.dirs.data
	return if data then `{data}/web-devices.json` else nil
end

local function read(): Kept
	local path = file()
	local text = if path then greed.fs.read(path) else nil
	local kept = if text then greed.json.decode(text) else nil
	if type(kept) ~= "table" then
		return { devices = {}, codes = {} }
	end
	return {
		devices = if type(kept.devices) == "table" then kept.devices else {},
		codes = if type(kept.codes) == "table" then kept.codes else {},
	}
end

local function write(kept: Kept)
	local path = file()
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

--- Makes a one-time code that pairs one device within `M.CODE_LIFE`
--- seconds.
function M.code(): string
	local code = greed.hash.random(16)
	local kept = read()
	table.insert(kept.codes, { hash = greed.hash.sha256(code), expires = os.time() + M.CODE_LIFE })
	write(kept)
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

--- The device that signs in with `token`, marked as seen now; nil for one
--- that isn't paired, was let go, or wasn't seen for `M.IDLE` (which lets
--- it go).
function M.find(token: string): Device?
	local hash = greed.hash.sha256(token)
	local kept = read()
	local now = os.time()
	for i, device in kept.devices do
		if device.hash == hash then
			if now - (device.seen or device.created) > M.IDLE then
				table.remove(kept.devices, i)
				write(kept)
				return nil
			end
			device.seen = now
			write(kept)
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
