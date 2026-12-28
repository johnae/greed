-- Push messages to paired devices, so a phone hears that something waits
-- for you while the page isn't open. They're web push with VAPID and no
-- payload: the push service (Google's, Mozilla's or Apple's) learns only
-- that Greed sent something, and the page's service worker shows a notice
-- that says no more than that; the page shows what it is.

local greed = require("@greed")
local devices = require("./devices")

local M = {}

--- The push services a device's browser may name, by host: Chrome's (and
--- Android's), Firefox's and Safari's. Greed sends to no other host, so a
--- device can't make it send requests elsewhere.
M.SERVICES = {
	["fcm.googleapis.com"] = true,
	["updates.push.services.mozilla.com"] = true,
	["web.push.apple.com"] = true,
} :: { [string]: boolean }

--- How long a push waits at the push service for the device to come
--- online, in seconds.
M.TTL = 24 * 3600

--- How a push is sent; tests put their own in.
M.http = function(request: greed.HttpRequest): (greed.HttpResponse?, string?)
	return greed.http.request(request)
end

-- The host of `endpoint`, an https URL.
local function host_of(endpoint: string): string?
	return string.match(endpoint, "^https://([%w%.%-]+)/[%w%-%._~/:=%%]*$")
end

--- Why Greed won't push to `endpoint`, or nil when it will.
function M.refused(endpoint: any): string?
	if type(endpoint) ~= "string" or #endpoint > 1024 then
		return "that isn't a push address"
	end
	local host = host_of(endpoint)
	if host == nil or not M.SERVICES[host] then
		return `Greed pushes only through {table.concat(M.services(), ", ")}`
	end
	return nil
end

--- The push services' hosts, sorted.
function M.services(): { string }
	local out: { string } = {}
	for host in M.SERVICES do
		table.insert(out, host)
	end
	table.sort(out)
	return out
end

--- Where the key push requests are signed with is kept, if there's a place:
--- made the first time it's needed, beside the devices, readable only by you.
function M.file(): string?
	local data = devices.dirs.data
	return if data then `{data}/web-push-key.json` else nil
end

--- The key Greed signs pushes with: `public` goes to the page, which gives
--- it to the browser when it asks for push messages.
function M.key(): { private: string, public: string }
	local path = M.file()
	local text = if path then greed.fs.read(path) else nil
	local kept = if text then greed.json.decode(text) else nil
	if
		type(kept) == "table"
		and type(kept.private) == "string"
		and type(kept.public) == "string"
	then
		return { private = kept.private, public = kept.public }
	end
	if path == nil then
		error("Greed has no data folder to keep its push key in")
	end
	local made = greed.hash.es256_key()
	assert(greed.fs.write(path, greed.json.encode(made), { private = true }))
	return made
end

--- The VAPID token for a push to `endpoint`, good for twelve hours from
--- `now`: who sends (`subject`, a mailto: or https: URL) to which service.
function M.token(endpoint: string, now: number, subject: string): string
	local host = assert(host_of(endpoint), "an https push address")
	local function part(value: { [string]: any }): string
		return greed.base64.encode(greed.json.encode(value), true)
	end
	local signed = part({ typ = "JWT", alg = "ES256" })
		.. "."
		.. part({ aud = `https://{host}`, exp = now + 12 * 3600, sub = subject })
	return `{signed}.{greed.hash.es256_sign(M.key().private, signed)}`
end

--- Sends a push to `endpoint`, as `subject` (see `M.token`): "sent", or
--- "gone" when the service says the device doesn't take them any more, or
--- "failed" and why.
function M.send(endpoint: string, subject: string): (string, string?)
	local why = M.refused(endpoint)
	if why then
		return "failed", why
	end
	local response, err = M.http({
		url = endpoint,
		method = "POST",
		headers = {
			authorization = `vapid t={M.token(endpoint, os.time(), subject)}, k={M.key().public}`,
			ttl = tostring(M.TTL),
			urgency = "high",
			-- A newer push takes the place of one the device hasn't had yet.
			topic = "greed",
		},
		body = "",
		timeout = 10000,
	})
	if response == nil then
		return "failed", err
	elseif response.status >= 200 and response.status < 300 then
		return "sent", nil
	elseif response.status == 404 or response.status == 410 then
		return "gone", nil
	end
	return "failed", `the push service said {response.status}`
end

return M
