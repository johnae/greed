-- The page from anywhere: paired devices reach it over iroh, through
-- relays, with no network of yours to join. A program beside greed,
-- greed-iroh, takes their connections and passes them on to the page's own
-- server, which signs them in as any other.

local greed = require("@greed")
local core = require("@core")
local devices = require("./devices")

local M = {}

greed.option.define({
	name = "web-anywhere",
	doc = "Let paired devices reach the web page from anywhere, over iroh (https://iroh.computer), through web-relay",
	default = false,
	needs = "web",
})

greed.option.define({
	name = "web-relay",
	doc = "The iroh relays devices reach this machine through, spaces between, the one to use first: the next is for when it can't be reached. They pass on what they can't read",
	default = "https://eu1.relay.meshknit.com https://euc1-1.relay.n0.iroh.link",
	needs = "web",
})

greed.option.define({
	name = "web-page",
	doc = "Where devices from anywhere load the page itself, an https address",
	default = "https://app.greed.rs",
	needs = "web",
})

greed.option.define({
	name = "web-iroh-program",
	doc = "The greed-iroh to run, if not the one that came with Greed",
	default = "",
	needs = "proc",
})

type Launch = (address: string, relays: { string }) -> (greed.Child?, string?)

--- Tests put a program of their own in here. It isn't vouched for, unlike
--- greed-iroh, so it's no way for a plugin to run others.
M.launch = nil :: Launch?

-- Starts greed-iroh, vouched for: which program it is, only you or a plugin
-- that may run programs can say.
local function launch(address: string, relays: { string }): (greed.Child?, string?)
	local program = core.file.companion("web-iroh-program", "greed-iroh")
	return greed.vouch(function(): (greed.Child?, string?)
		return greed.process.spawn(
			{ program, "serve", address, table.unpack(relays) },
			{ env = core.file.companion_env() }
		)
	end)
end

type Running = {
	child: greed.Child,
	-- What it was started for, which says when to start it again.
	relays: { string },
	address: string,
	-- This machine's secret key, which it has.
	secret: string,
	-- The relays it's connected to.
	online: { [string]: boolean },
}

local running: Running? = nil
local problem: string? = nil

-- This machine on iroh, kept beside the devices and readable only by you:
-- its secret key, 64 hex digits, and its public one, which devices know it
-- by, once the program said it.
type Kept = { secret: string, machine: string? }

--- Where that's kept, if there's a place.
function M.file(): string?
	local data = devices.dirs.data
	return if data then `{data}/web-iroh-key.json` else nil
end

local function file(): string
	return M.file() or error("Greed has no data folder to keep its iroh key in", 0)
end

local function keep(kept: Kept)
	assert(greed.fs.write(file(), greed.json.encode(kept), { private = true }))
end

local function kept(): Kept?
	local text = greed.fs.read(file())
	local said = if text then greed.json.decode(text) else nil
	if type(said) ~= "table" or type(said.secret) ~= "string" then
		return nil
	end
	return {
		secret = said.secret,
		machine = if type(said.machine) == "string" then said.machine else nil,
	}
end

-- This machine's secret key, made the first time. Only the session that
-- runs the program makes it, and never in place of one it can't read:
-- paired devices would lose the machine.
local function secret(): string
	local found = kept()
	if found then
		return found.secret
	end
	if greed.fs.stat(file()) then
		error(`can't read {file()}; delete it to start over, and pair your devices again`, 0)
	end
	local made = greed.hash.random(32)
	keep({ secret = made, machine = nil })
	return made
end

-- This machine's public key; nil until the program first ran.
local function machine(): string?
	local found = kept()
	return found and found.machine
end

-- Hears what the program says until it ends.
local function hear(mine: Running)
	local read = core.text.line_reader()
	while true do
		local text = mine.child:read()
		if text == nil then
			break
		end
		for _, line in read(text) do
			local said = greed.json.decode(line)
			if type(said) == "table" then
				if type(said.machine) == "string" and said.machine ~= machine() then
					keep({ secret = mine.secret, machine = said.machine })
				end
				if type(said.relay) == "string" and running == mine then
					mine.online[said.relay] = said.online == true
					if said.online == true then
						problem = nil
					end
				end
			end
		end
	end
	if running == mine then
		-- It wasn't asked to end; the next look starts it again. Why stays
		-- known until one reaches a relay.
		running = nil
		local why = string.match(mine.child:stderr(), "greed%-iroh: (.-)%s*$")
		problem = why or "greed-iroh ended"
	end
end

--- The relays in use, `web-relay`, the preferred one first.
function M.relays(): { string }
	local out: { string } = {}
	for relay in string.gmatch(tostring(greed.option.get("web-relay")), "%S+") do
		-- The same one twice would have the machine push itself out of it.
		local plain = string.gsub(relay, "/+$", "")
		if not table.find(out, plain) then
			table.insert(out, plain)
		end
	end
	return out
end

-- The preferred one of the relays this machine is connected to; nil in a
-- session that doesn't run the program.
local function connected(): string?
	local online = if running then running.online else {}
	for _, relay in M.relays() do
		if online[relay] then
			return relay
		end
	end
	return nil
end

local function stop()
	local was = running
	running = nil
	if was then
		was.child:close()
	end
end

--- Has the program run for the page's server at `address` ("127.0.0.1:7676"),
--- or for none (nil), if `web-anywhere` is on and `web-relay` names any.
function M.reconcile(address: string?)
	local relays = M.relays()
	if address == nil or greed.option.get("web-anywhere") ~= true or #relays == 0 then
		-- Stopping closes the connections there are.
		stop()
		problem = nil
		return
	end
	if
		running
		and running.address == address
		and table.concat(running.relays, " ") == table.concat(relays, " ")
	then
		return
	end
	stop()
	local got, key = pcall(secret)
	if not got then
		problem = tostring(key)
		return
	end
	local start: Launch = M.launch or launch
	local child, why = start(address, relays)
	if child == nil then
		problem = `couldn't start greed-iroh: {why}`
		return
	end
	child:write(key .. "\n")
	local mine: Running =
		{ child = child, relays = relays, address = address, secret = key, online = {} }
	running = mine
	greed.spawn(hear, mine)
end

--- Why a device from anywhere can't pair yet, or nil.
function M.trouble(): string?
	if problem then
		return `Devices can't connect from anywhere: {problem}`
	elseif greed.option.get("web-page") == "" then
		return "Set web-page to where the page is hosted, for a link that works from anywhere."
	elseif #M.relays() == 0 then
		return "web-relay is empty; devices from anywhere need a relay."
	elseif machine() == nil then
		return "Greed is still starting for devices from anywhere; the code shows here in a moment."
	elseif running and connected() == nil then
		return `Not connected to a relay yet, which devices from anywhere need ({table.concat(
			M.relays(),
			", "
		)}).`
	end
	return nil
end

--- The link that pairs a device from anywhere with `code`: the page, and
--- after the `#`, which browsers send nowhere, this machine's key, one of its
--- relays (the device hears of the others once paired) and the code. Any
--- session can make it. Nil without `web-page` or `web-relay`, or before the
--- hub's program first ran.
function M.link(code: string): string?
	local page = string.gsub(tostring(greed.option.get("web-page")), "/+$", "")
	local key = machine()
	local relay = connected() or M.relays()[1]
	if page == "" or key == nil or relay == nil then
		return nil
	end
	return `{page}/#machine={key}&relay={core.text.percent_encode(relay)}&pair={code}`
end

return M
