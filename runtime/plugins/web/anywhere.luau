-- The page from anywhere: paired devices reach it over iroh, through a
-- relay, with no network of yours to join. A program beside greed,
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
	doc = "The iroh relay devices reach this machine through. It passes on what it can't read; devices keep its address when they pair",
	default = "https://euc1-1.relay.n0.iroh.link",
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

type Launch = (relay: string, address: string) -> (greed.Child?, string?)

--- Tests put a program of their own in here. It isn't vouched for, unlike
--- greed-iroh, so it's no way for a plugin to run others.
M.launch = nil :: Launch?

-- Starts greed-iroh, vouched for: which program it is, only you or a plugin
-- that may run programs can say.
local function launch(relay: string, address: string): (greed.Child?, string?)
	local program = core.file.companion("web-iroh-program", "greed-iroh")
	return greed.vouch(function(): (greed.Child?, string?)
		return greed.process.spawn(
			{ program, "serve", relay, address },
			{ env = core.file.companion_env() }
		)
	end)
end

type Running = {
	child: greed.Child,
	-- What it was started for, which says when to start it again.
	relay: string,
	address: string,
	-- This machine's secret key, which it has.
	secret: string,
	-- Whether it has reached the relay.
	online: boolean,
}

local running: Running? = nil
local problem: string? = nil

-- This machine on iroh, kept beside the devices and readable only by you:
-- its secret key, 64 hex digits, and its public one, which devices know it
-- by, once the program said it.
type Kept = { secret: string, machine: string? }

local function file(): string
	local data = devices.dirs.data
	if data == nil then
		error("Greed has no data folder to keep its iroh key in", 0)
	end
	return `{data}/web-iroh-key.json`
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
	local rest = ""
	while true do
		local text = mine.child:read()
		if text == nil then
			break
		end
		local lines, left = core.text.whole_lines(rest .. text)
		rest = left
		for _, line in lines do
			local said = greed.json.decode(line)
			if type(said) == "table" then
				if type(said.machine) == "string" and said.machine ~= machine() then
					keep({ secret = mine.secret, machine = said.machine })
				end
				if said.online == true and running == mine then
					mine.online = true
					problem = nil
				end
			end
		end
	end
	if running == mine then
		-- It wasn't asked to end; the next look starts it again. Why stays
		-- known until one reaches the relay.
		running = nil
		local why = string.match(mine.child:stderr(), "greed%-iroh: (.-)%s*$")
		problem = why or "greed-iroh ended"
	end
end

--- The relay in use, `web-relay`.
function M.relay(): string
	return tostring(greed.option.get("web-relay"))
end

local function stop()
	local was = running
	running = nil
	if was then
		was.child:close()
	end
end

--- Has the program run for the page's server at `address` ("127.0.0.1:7676"),
--- or for none (nil), if `web-anywhere` is on.
function M.reconcile(address: string?)
	if address == nil or greed.option.get("web-anywhere") ~= true then
		-- Stopping closes the connections there are.
		stop()
		problem = nil
		return
	end
	local relay = M.relay()
	if running and running.address == address and running.relay == relay then
		return
	end
	stop()
	local got, key = pcall(secret)
	if not got then
		problem = tostring(key)
		return
	end
	local start: Launch = M.launch or launch
	local child, why = start(relay, address)
	if child == nil then
		problem = `couldn't start greed-iroh: {why}`
		return
	end
	child:write(key .. "\n")
	local mine: Running =
		{ child = child, relay = relay, address = address, secret = key, online = false }
	running = mine
	greed.spawn(hear, mine)
end

--- Why a device from anywhere can't pair yet, or nil.
function M.trouble(): string?
	if problem then
		return `Devices can't connect from anywhere: {problem}`
	elseif greed.option.get("web-page") == "" then
		return "Set web-page to where the page is hosted, for a link that works from anywhere; this one is for the page served here."
	elseif machine() == nil then
		return "Greed is still starting for devices from anywhere; run :web-pair again in a moment."
	elseif running and not running.online then
		return `Not connected to the relay {M.relay()} yet, which devices from anywhere need.`
	end
	return nil
end

--- The link that pairs a device from anywhere with `code`: the page, and
--- after the `#`, which browsers send nowhere, this machine's key, its relay
--- and the code. Any session can make it. Nil without `web-page`, or before
--- the hub's program first ran.
function M.link(code: string): string?
	local page = string.gsub(tostring(greed.option.get("web-page")), "/+$", "")
	local key = machine()
	if page == "" or key == nil then
		return nil
	end
	local relay = core.text.percent_encode(M.relay())
	return `{page}/#machine={key}&relay={relay}&pair={code}`
end

return M
