-- The page phones and browsers reach Greed through: what waits for you and
-- what the agents on every machine are doing. The hub session of a machine
-- serves it (`web-serve`), on localhost, for `tailscale serve` or an ssh
-- tunnel to put in front, or from anywhere over iroh (`web-anywhere`), to
-- the devices you paired with `:web-pair`.
--
-- The page speaks JSON over a WebSocket. A device signs in first, with
-- `{ type = "pair", code, name }` once and `{ type = "hello", token }` from
-- then on; nothing else is answered until it has. After that it hears
-- `{ type = "status", machines, colors }` whenever what it shows changes.

local greed = require("@greed")
local core = require("@core")
local hub = require("@hub")
local agent = require("@agent")
local picker = require("@picker")
local projects = require("@projects")
local theme = require("@theme")
local assistant = require("@assistant")
local anywhere = require("@self/anywhere")
local devices = require("@self/devices")
local push = require("@self/push")
local rooms = require("@self/rooms")
local mails = require("@self/mails")
local pieces = require("@self/pieces")
local todos = require("@self/todos")

local ui = core.ui

local M = {}

M.anywhere = anywhere
M.devices = devices
M.push = push
M.rooms = rooms
M.mails = mails
M.pieces = pieces
M.todos = todos

agent.private_file(devices.file)
agent.private_file(anywhere.file)
agent.private_file(push.file)

--- How long, in milliseconds, a new connection has to sign in.
M.SIGN_IN_WITHIN = 10000

--- The longest message, in bytes, taken from who hasn't signed in.
M.SIGN_IN_MOST = 4096

--- How often, in milliseconds, devices hear what changed.
M.UPDATE_EVERY = 1000

greed.option.define({
	name = "web-serve",
	doc = "Serve the page phones and browsers reach Greed through, from this machine's hub session",
	default = false,
	needs = "web",
})

greed.option.define({
	name = "web-address",
	doc = "Where the web page listens: 127.0.0.1 for tailscale serve or an ssh tunnel to put in front",
	default = "127.0.0.1",
	needs = "web",
})

greed.option.define({
	name = "web-port",
	doc = "The port the web page listens on",
	default = 7676,
	needs = "web",
})

greed.option.define({
	name = "web-url",
	doc = 'The address devices reach the web page at, like "https://eris.tail1234.ts.net" from tailscale serve; empty for the address it listens on',
	default = "",
	needs = "web",
})

-- The pairing code drawn black on white whatever the theme, as cameras read
-- it best.
greed.theme.set({ ["web.qr"] = { fg = "#ffffff", bg = "#000000" } })

local server: greed.WebServer? = nil

-- Why the server couldn't start, last time it tried.
local problem: string? = nil

-- The connections that signed in, with their device.
local signed: { [number]: devices.Device } = {}

-- The photos each connection sent for its next message, as base64.
local photos: { [number]: { string } } = {}

-- Which connections show the page on screen; a device showing it gets no
-- push messages.
local visible: { [number]: boolean } = {}

-- Connections refused as they opened, which are heard no more.
local barred: { [number]: boolean } = {}

-- What each connection was sent last, as JSON, so it hears only changes.
local last_sent: { [number]: string } = {}

--- How a message reaches a connection, and how one is closed; tests put
--- their own in.
M.transport = {
	send = function(connection: number, text: string)
		if server then
			server:send(connection, text)
		end
	end,
	close = function(connection: number)
		if server then
			server:close(connection)
		end
	end,
}

local function send(connection: number, message: { [string]: any })
	M.transport.send(connection, greed.json.encode(message))
end

-- The agent each connection follows the transcript of, by its key, and
-- what follows it there.
type Followed = { key: string, child: greed.Child? }
local followed: { [number]: Followed } = {}

-- Stops following for `connection`.
local function unfollow(connection: number)
	local was = followed[connection]
	followed[connection] = nil
	local child = was and was.child
	if child then
		child:kill()
	end
end

--- Forgets `connection`, which closed.
function M.closed(connection: number)
	signed[connection] = nil
	last_sent[connection] = nil
	visible[connection] = nil
	photos[connection] = nil
	barred[connection] = nil
	unfollow(connection)
	rooms.closed(connection)
end

-- How what's in `area` reaches the connections that may see it.
local function page_of(area: string)
	return {
		send = send,
		connections = function(): { number }
			local out: { number } = {}
			for connection, device in signed do
				if devices.sees(device, area) then
					table.insert(out, connection)
				end
			end
			return out
		end,
	}
end
rooms.page = page_of("chat")
mails.page = page_of("mail")

-- A device as the page hears about it: whether it takes push messages, and
-- the key the browser needs to take them.
local function described(device: devices.Device): { [string]: any }
	return {
		id = device.id,
		name = device.name,
		push = device.push ~= nil,
		push_key = push.key().public,
	}
end

--- Where each agent the page shows is, by the key the page names it by:
--- its session (and the ssh host for another machine's) and its id there.
--- Made again with each snapshot; tests put their own in.
M.places = {} :: { [string]: { place: hub.Place, id: string } }

--- Where each question asked on a page is, by the key the page names it
--- by, and the question as its session says it. Made again with each
--- snapshot.
M.asks = {} :: { [string]: { place: hub.Place, asked: any } }

--- Where each session agents can be started in is, by the key the page
--- names it by.
M.sessions = {} :: { [string]: hub.Place }

--- The projects agents can be started in whose session may not run, by the
--- key the page names each by: its folder, and a session on its machine
--- that can start one there. As last asked for (`M.list_projects`).
M.projects = {} :: { [string]: { place: hub.Place, root: string } }

--- The session asked on each machine, by its name, as last asked for
--- projects: where folders are listed from too.
M.asked = {} :: { [string]: hub.Place }

-- Tells `connection` why it's refused, and closes it.
local function refuse(connection: number, why: string, kind: string?)
	send(connection, { type = "error", message = why, kind = kind })
	M.transport.close(connection)
	M.closed(connection)
	-- What it sent before it closed comes yet; that isn't heard.
	barred[connection] = true
end

--- An agent as the page shows it; one with a `key` can be opened, its
--- transcript followed and talked to.
export type Agent = {
	key: string?,
	label: string,
	agent: string?,
	status: string?,
	question: string?,
	doing: string?,
	said: string?,
	since: number?,
	failed: string?,
}

--- Questions that wait for you, to answer with `key`: an agent's on a page,
--- or with `pick` one that only its choices answer, `refuses` being the one
--- that says no and `shows` the whole of what a yes lets happen.
export type Asked = {
	key: string,
	title: string,
	why: string?,
	warning: string?,
	shows: string?,
	pick: boolean?,
	refuses: string?,
	questions: { { id: string, question: string, choices: { string } } },
}

--- A session as the page shows it: its agents and the questions waiting;
--- one with a `key` can have agents started in it. `service` marks one that
--- runs a service, like mail, and no project.
export type Session = {
	key: string?,
	name: string,
	service: boolean,
	root: string?,
	agents: { Agent },
	asking: { Asked },
}

--- A machine as the page shows it, its sessions by name. By its `id` a page
--- paired with several machines knows one that more than one of them reaches.
--- `assistant` is what this machine's assistant has: its jobs and reports.
export type Machine = {
	id: string?,
	name: string,
	here: boolean,
	sessions: { Session },
	assistant: { [string]: any }?,
}

local function text_or_nil(value: any): string?
	return if type(value) == "string" and value ~= "" then value else nil
end

-- The session `name` as the page shows it, from its status, where `place`
-- says it is; its agent sessions are noted in `M.places`, to open.
local function session_of(
	name: string,
	status: { [string]: any },
	place: hub.Place,
	machine: string
): Session
	local agents: { Agent } = {}
	if type(status.agents) == "table" then
		for _, said in status.agents do
			if type(said) == "table" then
				local id = text_or_nil(said.id)
				local key: string? = nil
				local opens = id
					and (
						string.match(id, "^agent%-session:%d+$")
						or string.match(id, "^terminal:%d+$")
					)
				if id and opens and not place.home then
					local found = `{machine}/{name}/{id}`
					M.places[found] = { place = place, id = id }
					key = found
				end
				table.insert(agents, {
					key = key,
					-- What you named it, as the agents list in the editor shows.
					label = text_or_nil(said.title) or text_or_nil(said.label) or text_or_nil(
						said.agent
					) or "agent",
					agent = text_or_nil(said.agent),
					-- A turn that failed shows as failed, with why, until the next.
					status = if text_or_nil(said.failed) and said.status == "idle"
						then "failed"
						else text_or_nil(said.status),
					failed = text_or_nil(said.failed),
					question = text_or_nil(said.question),
					doing = text_or_nil(said.doing) or text_or_nil(said.tool),
					said = text_or_nil(said.said),
					since = if type(said.since) == "number" then said.since else nil,
				})
			end
		end
	end
	-- Questions asked on a page, each with what's needed to answer it.
	local asking: { Asked } = {}
	if type(status.asking) == "table" and not place.home then
		for _, asked in status.asking do
			local title = if type(asked) == "table" then text_or_nil(asked.title) else nil
			local id = if type(asked) == "table" then text_or_nil(asked.id) else nil
			if title and id then
				local questions: { { id: string, question: string, choices: { string } } } = {}
				for _, q in (if type(asked.questions) == "table" then asked.questions else {}) do
					if type(q) == "table" and type(q.id) == "string" then
						local choices: { string } = {}
						for _, choice in (if type(q.choices) == "table" then q.choices else {}) do
							table.insert(choices, tostring(choice))
						end
						table.insert(questions, {
							id = q.id,
							question = tostring(q.question or q.id),
							choices = greed.json.array(choices),
						})
					end
				end
				local key = `{machine}/{name}/{id}`
				M.asks[key] = { place = place, asked = asked }
				table.insert(asking, {
					key = key,
					title = title,
					why = text_or_nil(asked.why),
					warning = text_or_nil(asked.warning),
					shows = text_or_nil(asked.shows),
					pick = if asked.pick == true then true else nil,
					refuses = text_or_nil(asked.refuses),
					questions = greed.json.array(questions),
				})
			end
		end
	end
	local key = if place.home then nil else `{machine}/{name}`
	if key then
		M.sessions[key] = place
	end
	return {
		key = key,
		name = name,
		service = string.match(name, "%.service$") ~= nil,
		root = text_or_nil(status.root),
		agents = greed.json.array(agents),
		asking = greed.json.array(asking),
	}
end

-- The page's colours, by the names its stylesheet has for them: the style of
-- the theme each is from, and which of its colours.
local COLORS: { [string]: { style: string, field: "fg" | "bg" } } = {
	bg = { style = "ui.text", field = "bg" },
	text = { style = "ui.text", field = "fg" },
	raised = { style = "ui.float", field = "bg" },
	high = { style = "ui.button", field = "bg" },
	sunk = { style = "ui.statusline", field = "bg" },
	rule = { style = "ui.rule", field = "fg" },
	accent = { style = "ui.statusline.tab", field = "bg" },
	idle = { style = "ui.statusline.mode", field = "bg" },
	host = { style = "ui.statusline.host", field = "bg" },
	you = { style = "agent.you.bar", field = "fg" },
	working = { style = "agent.working", field = "fg" },
	waiting = { style = "agent.waiting", field = "bg" },
	done = { style = "agent.done", field = "fg" },
	failed = { style = "agent.failed", field = "fg" },
	glow = { style = "ui.glow", field = "fg" },
}

-- The page's colours, `style` giving the theme's styles by name; nil when it
-- leaves them to the terminal, which the page can't see.
local function colors_from(style: (name: string) -> any): { [string]: string }?
	local out: { [string]: string } = {}
	for name, from in COLORS do
		local entry = style(from.style)
		local color = entry and ((entry.gui and entry.gui[from.field]) or entry[from.field])
		if type(color) ~= "string" or not string.match(color, "^#%x%x%x%x%x%x$") then
			return nil
		end
		out[name] = color
	end
	return out
end

--- The colours of the theme in use, which a page new here starts out with.
function M.colors(): { [string]: string }?
	return colors_from(greed.theme.get)
end

--- Every theme the page can show itself in, by name.
function M.themes(): { { name: string, colors: { [string]: string } } }
	local out = {}
	for _, name in theme.list() do
		local styles = theme.styles(name)
		local colors = colors_from(function(style)
			return styles[style]
		end)
		if colors then
			table.insert(out, { name = name, colors = colors })
		end
	end
	return out
end

--- How long, in seconds, an agent just started is known before its session
--- says it's there: the hub looks for new sessions only now and then.
M.BEGUN_FOR = 60

-- The agents started from the page lately, by key, and until when.
local begun: { [string]: { where: { place: hub.Place, id: string }, expires: number } } = {}

--- What the page shows: every machine the hub knows, this one first, and
--- their sessions and agents, and the colours to show it in.
function M.snapshot(): {
	type: string,
	machines: { Machine },
	colors: { [string]: string }?,
}
	table.clear(M.places)
	table.clear(M.asks)
	table.clear(M.sessions)
	for key, one in begun do
		if one.expires < os.time() then
			begun[key] = nil
		else
			M.places[key] = one.where
		end
	end
	local host = agent.host()
	local here = host.name
	local by: { [string]: Machine } = {}
	local machines: { Machine } = {}
	local function add(machine: string, id: string?, session: string, status: any, place: hub.Place)
		if type(status) ~= "table" then
			return
		end
		local found = by[machine]
		if found == nil then
			found = { id = id, name = machine, here = machine == here, sessions = {} } :: Machine
			by[machine] = found
			table.insert(machines, found)
		end
		found.id = found.id or id
		-- Another machine may be called the same; what it has isn't this one's to act on.
		if
			place.machine == nil
			and session == assistant.SESSION
			and type(status.assistant) == "table"
		then
			found.assistant = status.assistant
		end
		table.insert(found.sessions, session_of(session, status, place, machine))
	end
	local me = greed.session.current()
	if me then
		add(here, host.id, me, agent.status(), { session = me })
	end
	for _, found in hub.sessions() do
		local id = if found.machine then found.machine_id else host.id
		add(found.machine or here, id, found.session, found.status, found)
	end
	table.sort(machines, function(a: Machine, b: Machine): boolean
		if a.here ~= b.here then
			return a.here
		end
		return a.name < b.name
	end)
	for _, machine in machines do
		table.sort(machine.sessions, function(a: Session, b: Session): boolean
			return a.name < b.name
		end)
		machine.sessions = greed.json.array(machine.sessions)
	end
	if by[here] == nil then
		local own: Machine = {
			id = host.id,
			name = here,
			here = true,
			sessions = greed.json.array({} :: { Session }),
		}
		table.insert(machines, 1, own)
	end
	return { type = "status", machines = greed.json.array(machines), colors = M.colors() }
end

-- What the page is shown of `snapshot` on a device that may not see the
-- agents: which machine it reached, and the colours.
local function without_agents(snapshot: any): any
	local here: { Machine } = {}
	for _, machine in snapshot.machines :: { Machine } do
		if machine.here then
			local none = greed.json.array({} :: { Session })
			table.insert(
				here,
				{ id = machine.id, name = machine.name, here = true, sessions = none }
			)
		end
	end
	return { type = snapshot.type, machines = greed.json.array(here), colors = snapshot.colors }
end

-- Whether `a` and `b`, one device then and now, may see the same.
local function sees_same(a: devices.Device, b: devices.Device): boolean
	for _, area in devices.AREAS do
		if devices.sees(a, area.name) ~= devices.sees(b, area.name) then
			return false
		end
	end
	return true
end

-- Refuses the connections of devices that were let go, and ends those of
-- devices that may see something else now: they connect again by themselves,
-- and nothing they followed goes on.
local function refuse_changed()
	if next(signed) == nil then
		return
	end
	local ok, list = pcall(devices.list)
	if not ok then
		-- It can't tell now; it looks again in a second.
		return
	end
	local paired: { [string]: devices.Device } = {}
	for _, device in list do
		paired[device.id] = device
	end
	for connection, device in table.clone(signed) do
		local now = paired[device.id]
		if now == nil then
			refuse(connection, "this device was let go", "unpaired")
		elseif not sees_same(device, now) then
			refuse(connection, "what this device may see changed", "changed")
		end
	end
end

-- Sends each signed-in connection what the page shows, if it changed since
-- it was last sent.
local function update()
	refuse_changed()
	if next(signed) == nil then
		return
	end
	local snapshot = M.snapshot()
	local whole, less = greed.json.encode(snapshot), greed.json.encode(without_agents(snapshot))
	for connection, device in signed do
		local text = if devices.sees(device, "agents") then whole else less
		if last_sent[connection] ~= text then
			last_sent[connection] = text
			M.transport.send(connection, text)
		end
	end
end

local updating = false

-- Keeps the signed-in connections up to date while there are any.
local function keep_updating()
	if updating then
		return
	end
	updating = true
	greed.spawn(function()
		while next(signed) ~= nil do
			update()
			greed.sleep(M.UPDATE_EVERY)
		end
		updating = false
	end)
end

-- The host part of `host` (a Host header, "eris.ts.net:443", "[::1]:7676").
local function host_name(host: string): string
	return string.match(host, "^%[([^%]]+)%]") or string.match(host, "^[^:]+") or host
end

--- Whether a page at `origin` (nil from a client that isn't a browser)
--- reaching Greed as `host` may connect. The host must be this machine
--- (localhost, `web-address`) or `web-url`'s, so a site that points its
--- own name at 127.0.0.1 can't reach the hub. A browser's page must come
--- from the address it connects to, or from `web-url`.
function M.admits(origin: string?, host: string?): boolean
	if host == nil then
		return false
	end
	local url = M.url()
	local name = host_name(host)
	local here = name == "localhost"
		or name == "127.0.0.1"
		or name == "::1"
		or name == tostring(greed.option.get("web-address"))
		-- What web-address turned out to be, which greed-iroh connects to.
		or (server ~= nil and name == server.address)
		or name == string.match(url, "^https?://%[?([^%]/:]+)")
	if not here then
		return false
	end
	return origin == nil or origin == `http://{host}` or origin == `https://{host}` or origin == url
end

--- Takes a new connection, or refuses one that `M.admits` doesn't let in.
--- One that hasn't signed in within `M.SIGN_IN_WITHIN` milliseconds is
--- closed.
function M.opened(opened: greed.WebOpened)
	local connection = opened.connection
	if not M.admits(opened.origin, opened.host) then
		barred[connection] = true
		send(connection, {
			type = "error",
			message = `Greed doesn't take connections from {opened.origin or opened.host or "there"}; set web-url to the address you open the page at`,
			kind = "refused",
		})
		M.transport.close(connection)
		return
	end
	greed.sleep(M.SIGN_IN_WITHIN)
	if signed[connection] == nil then
		refuse(connection, "it took too long to sign in")
	end
end

local function signed_in(connection: number, device: devices.Device)
	signed[connection] = device
	last_sent[connection] = nil
	keep_updating()
	update()
	if signed[connection] and devices.sees(device, "chat") then
		greed.spawn(rooms.welcome)
	end
	if signed[connection] and devices.sees(device, "mail") then
		greed.spawn(mails.welcome)
	end
end

-- Where the agent `key` names is, or nil after telling `connection` it's gone.
local function place_of(
	connection: number,
	key: any,
	of: string?
): { place: hub.Place, id: string }?
	local where = if type(key) == "string" then M.places[key] else nil
	if where == nil then
		send(
			connection,
			{ type = "error", message = "that agent isn't here any more", agent = key, of = of }
		)
	end
	return where
end

--- Follows the transcript of the agent `key` names for `connection`, in
--- place of any it followed: `{ type = "transcript", agent, change }` for
--- the transcript now and each change (see acp's remote.luau), and
--- `{ type = "transcript-ended", agent, why }` when it can't be followed any
--- more, `why` if it said. With `tail` only its last entries come at first,
--- and `M.earlier` gives those before.
function M.open(connection: number, key: any, tail: boolean?)
	unfollow(connection)
	local where = place_of(connection, key)
	if where == nil then
		return
	end
	-- Noted before it starts, so what it says first isn't dropped.
	local mine: Followed = { key = key }
	followed[connection] = mine
	local args = { "follow", where.id }
	if tail then
		table.insert(args, tostring(M.TAIL))
	end
	local child, why = hub.stream(where.place, args, function(change)
		if followed[connection] == mine then
			send(connection, { type = "transcript", agent = key, change = change })
		end
	end, function(ended: string?)
		if followed[connection] == mine then
			followed[connection] = nil
			send(connection, { type = "transcript-ended", agent = key, why = ended })
		end
	end)
	if child == nil then
		followed[connection] = nil
		send(connection, { type = "error", message = why or "can't follow it", agent = key })
		return
	end
	mine.child = child
end

--- How many entries of a transcript a page gets at a time.
M.TAIL = 100

--- Sends `connection` entries of an agent's transcript before those it has:
--- `{ type = "earlier", agent, before }` is answered with the same and
--- `from`, where they start, and `entries`, or with `why` not.
function M.earlier(connection: number, message: { [string]: any })
	local where = place_of(connection, message.agent)
	if where == nil then
		return
	end
	local got, why = hub.call(
		where.place,
		"agent/entries",
		{ id = where.id, before = tonumber(message.before) or 1, last = M.TAIL }
	)
	local found = type(got) == "table"
	send(connection, {
		type = "earlier",
		agent = message.agent,
		before = message.before,
		from = if found then got.from else nil,
		entries = if found then got.entries else nil,
		why = if found then nil else why or "it didn't answer",
	})
end

--- The most photos one message takes.
M.PHOTOS = 10

--- Keeps a photo for the message `connection` sends next: `{ type =
--- "photo", data }`, `data` being a PNG, JPEG or GIF as base64. Each comes in
--- a message of its own, since a device's may be at most 1 MB.
function M.photo(connection: number, data: any)
	local kept = photos[connection] or {}
	-- One more than fits, so the message they're for is refused.
	if type(data) == "string" and #kept <= M.PHOTOS then
		table.insert(kept, data)
	end
	photos[connection] = kept
end

--- Hands on a piece of a file for the next message to an agent, `{ type =
--- "file", agent, ref, name, data, file, from }` (`agent/file`), and answers
--- `{ type = "file", agent, ref, file, size }`, or `why` not. `ref` is the
--- page's own name for it. The page sends the next piece when it hears.
function M.file(connection: number, message: { [string]: any })
	local where = place_of(connection, message.agent, "file")
	if where == nil then
		return
	end
	local got, why = hub.call(where.place, "agent/file", {
		id = where.id,
		name = message.name,
		data = message.data,
		file = message.file,
		from = message.from,
	})
	local found: { [string]: any } = if type(got) == "table" then got else {}
	send(connection, {
		type = "file",
		agent = message.agent,
		ref = message.ref,
		file = found.file,
		size = found.size,
		why = if found.file then nil else why or "it didn't answer",
	})
end

--- Sends `connection` an image of the transcript of an agent: `{ type =
--- "image", agent, image }` is answered with `{ type = "image", agent,
--- image, data, kind }`, `data` as base64 and `kind` its media type, or with
--- `why` when it can't be had.
function M.image(connection: number, message: { [string]: any })
	local key = message.agent
	local where = if type(key) == "string" then M.places[key] else nil
	local got: any, why: string? = nil, "that agent isn't here any more"
	if where then
		got, why =
			hub.call(where.place, "agent/image", { id = where.id, image = tostring(message.image) })
	end
	local answer: { [string]: any } = { type = "image", agent = key, image = message.image }
	if type(got) == "table" then
		answer.data, answer.kind = got.data, got.type
	else
		answer.why = why or "it can't be read"
	end
	send(connection, answer)
end

--- Sends `connection` what a slash command of an agent takes, to pick from:
--- `{ type = "choices", agent, name, path }`, `path` being the choices picked
--- on the way, is answered with the same and `step` (see `agent/choices`), or
--- `why` not.
function M.choices(connection: number, message: { [string]: any })
	local where = place_of(connection, message.agent, message.type)
	if where == nil then
		return
	end
	local got, why = hub.call(
		where.place,
		"agent/choices",
		{ id = where.id, name = message.name, path = message.path }
	)
	local found = type(got) == "table"
	send(connection, {
		type = "choices",
		agent = message.agent,
		name = message.name,
		path = message.path,
		step = if found then got else nil,
		why = if found then nil else why or "it didn't answer",
	})
end

-- What answers each of the page's questions about docs, in the plan plugin's
-- docs.luau.
local DOC_METHODS = { doc = "doc/read", docs = "doc/list", ["doc-file"] = "doc/file" }

--- Sends `connection` what it asks about the docs in the project of an
--- agent, or `why` not, along with what it asked:
---
--- - `{ type = "doc", agent, name }`: `doc`, that one.
--- - `{ type = "docs", agent }`: `docs`, those there are.
--- - `{ type = "doc-file", agent, name, path, from }`: `file`, a piece of an
---   image or a video the doc shows, `from` that many bytes in.
function M.docs(connection: number, message: { [string]: any })
	local kind = message.type
	local where = place_of(connection, message.agent, kind)
	if where == nil then
		return
	end
	local got, why = hub.call(
		where.place,
		DOC_METHODS[kind],
		{ name = message.name, path = message.path, from = message.from }
	)
	local found: any = if type(got) == "table" then got else nil
	send(connection, {
		type = kind,
		agent = message.agent,
		name = message.name,
		path = message.path,
		from = message.from,
		doc = if kind == "doc" then found else nil,
		docs = if found and kind == "docs" then greed.json.array(found.docs or {}) else nil,
		file = if kind == "doc-file" then found else nil,
		why = if found then nil else why or "it didn't answer",
	})
end

-- The key of the agent `id` at `place`, which just began, so it can be opened
-- before its session's status has it.
local function begin(place: hub.Place, id: string): string
	local key = `{place.machine or agent.host().name}/{place.session}/{id}`
	local where = { place = place, id = id }
	M.places[key] = where
	begun[key] = { where = where, expires = os.time() + M.BEGUN_FOR }
	return key
end

--- Sends a message to an agent, answers its question, stops it or picks what
--- a slash command takes, as you, for `connection`: `{ type = "send", agent,
--- text, files }`, which takes the photos sent before it along, `{ type = "answer",
--- agent, option, note? }`, `{ type = "stop", agent }` or `{ type =
--- "choose", agent, name, path }` or `{ type = "unqueue", agent }`. It hears
--- `{ type = "done", agent, of }`, with `opens`, the key of the agent to go
--- on in, when that's another now, and `text`, the messages taken back, or
--- an error saying why not.
function M.talk(connection: number, message: { [string]: any })
	local key = message.agent
	local images: { string }? = nil
	if message.type == "send" then
		images, photos[connection] = photos[connection], nil
	end
	local where = place_of(connection, key, message.type)
	if where == nil then
		return
	end
	if images and #images > M.PHOTOS then
		send(connection, {
			type = "error",
			message = `a message takes {M.PHOTOS} photos at most`,
			agent = key,
		})
		return
	end
	local method: string, params: { [string]: any }
	if message.type == "send" then
		method = "agent/send"
		params = {
			id = where.id,
			text = tostring(message.text or ""),
			images = images,
			files = if type(message.files) == "table" then message.files else nil,
		}
	elseif message.type == "stop" or message.type == "unqueue" then
		method = `agent/{message.type}`
		params = { id = where.id }
	elseif message.type == "choose" then
		method = "agent/choose"
		params = { id = where.id, name = message.name, path = message.path }
	else
		method = "agent/answer"
		params = {
			id = where.id,
			question = if type(message.question) == "string" then message.question else nil,
			option = tostring(message.option or ""),
			note = if type(message.note) == "string" then message.note else nil,
			confirmed = message.confirmed == true,
		}
	end
	local got, why = hub.call(where.place, method, params)
	if why then
		send(connection, { type = "error", message = why, agent = key, of = message.type })
		return
	end
	local id = if message.type == "choose" and type(got) == "table" then got.id else nil
	send(connection, {
		type = "done",
		agent = key,
		of = message.type,
		opens = if id then begin(where.place, tostring(id)) else nil,
		text = if message.type == "unqueue" and type(got) == "table" then got.text else nil,
	})
end

--- Tells `connection` where agents can be started besides the sessions
--- running, and which: for each machine, as it answers, `{ type =
--- "projects", machine, agents, projects }`, a project being `{ key, root }`.
--- A machine whose greed is too old to say is left out.
function M.list_projects(connection: number)
	-- A session on each machine to ask, one of a project if there is one.
	local asked = M.asked
	table.clear(asked)
	for _, machine in M.snapshot().machines do
		for _, session in machine.sessions do
			local place = if session.key then M.sessions[session.key] else nil
			if place and (asked[machine.name] == nil or not session.service) then
				asked[machine.name] = place
			end
		end
	end
	for machine, place in asked do
		greed.spawn(function()
			local kinds = hub.call(place, "agent/kinds", {})
			local known = hub.call(place, "web/projects", {})
			if type(kinds) ~= "table" or signed[connection] == nil then
				return
			end
			local found: { { key: string, root: string } } = {}
			for _, root in (if type(known) == "table" then known.projects else {}) do
				local key = `{machine}:{root}`
				M.projects[key] = { place = place, root = tostring(root) }
				table.insert(found, { key = key, root = tostring(root) })
			end
			send(connection, {
				type = "projects",
				machine = machine,
				agents = greed.json.array(kinds.agents or {}),
				projects = greed.json.array(found),
			})
		end)
	end
end

--- Tells `connection` the folders in folder `path` on `machine`: `{ type =
--- "folders", machine, path }` is answered with `{ type = "folders",
--- machine, asked, path, key, folders }`, `path` being where it is, `key`
--- what starts an agent there (a project's key) and `folders` their names;
--- or with `why` when it can't be.
function M.folders(connection: number, message: { [string]: any })
	local machine = tostring(message.machine)
	local asked = tostring(message.path)
	local place = M.asked[machine]
	local function answer(out: { [string]: any })
		out.type, out.machine, out.asked = "folders", machine, asked
		send(connection, out)
	end
	if place == nil then
		answer({ why = "that machine isn't known here" })
		return
	end
	greed.spawn(function()
		local found, why = hub.call(place, "web/folders", { path = asked })
		if type(found) ~= "table" then
			answer({ why = why or "it didn't answer" })
			return
		end
		local key = `{machine}:{found.path}`
		M.projects[key] = { place = place, root = tostring(found.path) }
		answer({ path = found.path, key = key, folders = greed.json.array(found.folders or {}) })
	end)
end

-- The session to start an agent in, for the session or project `key`
-- names, and its key; starts a project's session when it doesn't run. Nil
-- and why when it can't.
local function session_for(key: any): (hub.Place?, string?)
	if type(key) ~= "string" then
		return nil, "that's no project"
	elseif M.sessions[key] then
		return M.sessions[key], nil
	end
	local project = M.projects[key]
	if project == nil then
		return nil, "that session isn't here any more"
	end
	local from = project.place
	local started, why = hub.call(from, "web/session", { root = project.root })
	if type(started) ~= "table" then
		return nil, why or "its session didn't start"
	end
	return { session = tostring(started.session), via = from.via, machine = from.machine }, nil
end

--- Starts an agent for `connection`, in a session or a project: `{ type =
--- "new", place, agent, own }`, `place` being its key, answered with
--- `{ type = "started", place, agent }`, `agent` being the new one's key.
function M.start(connection: number, message: { [string]: any })
	local key = message.place
	local function failed(why: string)
		send(connection, { type = "error", message = why, place = key })
	end
	local device = signed[connection]
	local place, gone = session_for(key)
	if place == nil then
		failed(gone or "it didn't start")
		return
	end
	-- Starting a session takes a while, and the device may be let go meanwhile.
	if not devices.allowed(device.id, "agents") then
		return
	end
	local answer, why = hub.call(place, "agent/new", {
		agent = tostring(message.agent),
		own = message.own == true,
	})
	if type(answer) ~= "table" then
		failed(why or "it didn't answer")
		return
	end
	send(connection, { type = "started", place = key, agent = begin(place, tostring(answer.id)) })
end

--- Answers questions an agent asks on a page, as you, for `connection`:
--- `{ type = "reply", ask, answers }`, `answers` by question id. It hears
--- `{ type = "done", ask, of = "reply" }`, or an error saying why not.
function M.reply(connection: number, message: { [string]: any })
	local found = if type(message.ask) == "string" then M.asks[message.ask] else nil
	if found == nil or type(message.answers) ~= "table" then
		send(
			connection,
			{ type = "error", message = "those questions aren't asked any more", ask = message.ask }
		)
		return
	end
	local answers: { [string]: string } = {}
	for id, answer in message.answers do
		answers[tostring(id)] = tostring(answer)
	end
	local why = hub.answer(found.place, found.asked, answers)
	if why then
		send(connection, { type = "error", message = why, ask = message.ask })
	else
		send(connection, { type = "done", ask = message.ask, of = "reply" })
	end
end

-- What the page may have the assistant of this machine do, by the session
-- method's name after `assistant/`.
local ASSISTS =
	{ ask = true, report = true, run = true, done = true, job = true, ["job-do"] = true }

--- Has this machine's assistant do something, as you, for `connection`:
--- `{ type = "assistant", n, what, params }`, `what` being one of its session
--- methods (the assistant plugin's methods.luau) or `ask` with a `question`. It
--- hears `{ type = "assistant", n, got }`, with `opens`, the key of the
--- conversation when there's one to open, or `why` not.
function M.assist(connection: number, message: { [string]: any })
	local what, params = tostring(message.what), message.params
	local device = signed[connection]
	local got: any, why: string? = nil, nil
	if not ASSISTS[what] or type(params) ~= "table" then
		why = "Greed doesn't know that"
	else
		-- Starting its session takes a while, and the device may be let go meanwhile.
		assistant.call("assistant/ready", {})
		if not devices.allowed(device.id, "agents") then
			return
		end
		-- Asked from here, it's about nothing in particular.
		got, why = assistant.call(
			`assistant/{what}`,
			if what == "ask" then { question = params.question } else params
		)
	end
	local id = if type(got) ~= "table" then nil elseif what == "ask" then got.id else got.run
	send(connection, {
		type = "assistant",
		n = message.n,
		got = if type(got) == "table" then got else nil,
		why = why,
		opens = if type(id) == "string" then begin({ session = assistant.SESSION }, id) else nil,
	})
end

-- Whether `device` may see each of `devices.AREAS`, by name.
local function seen_by(device: devices.Device): { [string]: boolean }
	local sees: { [string]: boolean } = {}
	for _, area in devices.AREAS do
		sees[area.name] = devices.sees(device, area.name)
	end
	return sees
end

-- What a device hears as it signs in, `type` being "paired" or "welcome".
-- One from anywhere keeps `relays`, so it finds the machine after
-- `web-relay` changed, as long as one it knew is still there.
local function greeting(type: string, device: devices.Device): { [string]: any }
	local relays = if greed.option.get("web-anywhere") == true then anywhere.relays() else {}
	return {
		type = type,
		device = described(device),
		-- What it may see, which the page shows views for.
		sees = seen_by(device),
		relays = if #relays > 0 then relays else nil,
		-- That it takes photos and hands out images, which the page may be
		-- too new to count on.
		images = true,
		-- And that it takes other files.
		files = true,
		-- And that it lists what a slash command takes.
		choices = true,
		-- And the docs agents write.
		docs = true,
		-- And the images and videos in them.
		doc_files = true,
		unqueue = true,
		-- And the themes the page can pick from.
		themes = true,
		-- Whether there's chat on this machine, which it may see or not.
		chat = rooms.there(),
		-- And whether there's mail.
		mail = mails.there(),
		-- And what this machine's assistant is called, which it can ask.
		assistant = if devices.sees(device, "agents") then assistant.name() else nil,
	}
end

-- What a device has to see to send each type of message, one of
-- `devices.AREAS` or "any"; the agents for a type that isn't here.
local NEEDS: { [string]: string } = {
	chat = "chat",
	mail = "mail",
	themes = "any",
	visible = "any",
	subscribe = "any",
	unsubscribe = "any",
}

--- Handles a message from `connection`.
function M.receive(connection: number, text: string)
	if barred[connection] then
		return
	end
	if signed[connection] == nil and #text > M.SIGN_IN_MOST then
		refuse(connection, "sign in first")
		return
	end
	local message = greed.json.decode(text)
	if type(message) ~= "table" or type(message.type) ~= "string" then
		refuse(connection, "that's not a message Greed knows")
		return
	end
	if signed[connection] then
		if message.type == "pair" or message.type == "hello" then
			refuse(connection, "this connection is signed in already")
			return
		end
		refuse_changed()
		local device = signed[connection]
		if device == nil then
			return
		end
		local area = NEEDS[message.type] or "agents"
		if area ~= "any" and not devices.sees(device, area) then
			send(connection, {
				type = "error",
				message = "this device may not see that; :web-devices in Greed changes what it may",
				kind = "not-allowed",
				of = message.type,
			})
			return
		end
	end
	if message.type == "pair" then
		local code = message.code
		if type(code) ~= "string" then
			refuse(connection, "pairing needs a code from :web-pair", "unpaired")
			return
		end
		local name = if type(message.name) == "string" and message.name ~= ""
			then message.name
			else "a device"
		local device, token, why = devices.pair(code, name)
		if device == nil or token == nil then
			refuse(connection, why or "can't pair", "unpaired")
			return
		end
		local paired = greeting("paired", device)
		paired.token = token
		send(connection, paired)
		greed.echo(`paired {device.name}`)
		signed_in(connection, device)
	elseif message.type == "hello" then
		local device = if type(message.token) == "string" then devices.find(message.token) else nil
		if device == nil then
			refuse(connection, "this device isn't paired; pair it again with :web-pair", "unpaired")
			return
		end
		send(connection, greeting("welcome", device))
		signed_in(connection, device)
	elseif signed[connection] == nil then
		refuse(connection, "sign in first", "unpaired")
	elseif message.type == "open" then
		M.open(connection, message.agent, message.tail == true)
	elseif message.type == "earlier" then
		M.earlier(connection, message)
	elseif message.type == "close" then
		unfollow(connection)
	elseif message.type == "projects" then
		M.list_projects(connection)
	elseif message.type == "folders" then
		M.folders(connection, message)
	elseif message.type == "themes" then
		send(connection, { type = "themes", themes = greed.json.array(M.themes()) })
	elseif message.type == "chat" then
		rooms.asked(connection, message)
	elseif message.type == "mail" then
		mails.asked(connection, message)
	elseif message.type == "assistant" then
		M.assist(connection, message)
	elseif message.type == "new" then
		M.start(connection, message)
	elseif
		message.type == "send"
		or message.type == "answer"
		or message.type == "stop"
		or message.type == "unqueue"
		or message.type == "choose"
	then
		M.talk(connection, message)
	elseif message.type == "choices" then
		M.choices(connection, message)
	elseif DOC_METHODS[message.type] then
		M.docs(connection, message)
	elseif message.type == "photo" then
		M.photo(connection, message.data)
	elseif message.type == "file" then
		M.file(connection, message)
	elseif message.type == "image" then
		M.image(connection, message)
	elseif message.type == "reply" then
		M.reply(connection, message)
	elseif message.type == "visible" then
		visible[connection] = message.visible == true
	elseif message.type == "subscribe" then
		M.subscribe(connection, message.endpoint)
	elseif message.type == "unsubscribe" then
		M.subscribe(connection, nil)
	elseif message.type == "todos" then
		send(connection, todos.message())
	elseif message.type == "todo-add" or message.type == "todo-change" then
		local why = if message.type == "todo-add" then todos.add(message) else todos.change(message)
		if why then
			send(connection, { type = "error", message = why, of = message.type })
		else
			send(connection, { type = "done", of = message.type })
		end
		send(connection, todos.message())
	else
		send(connection, { type = "error", message = `Greed doesn't know {message.type}` })
	end
end

--- The address devices reach the page at.
function M.url(): string
	local url = greed.option.get("web-url")
	if type(url) == "string" and url ~= "" then
		return (string.gsub(url, "/+$", ""))
	end
	return `http://{greed.option.get("web-address")}:{greed.option.get("web-port")}`
end

--- Whether the page listens beyond this machine (`web-address` isn't a
--- loopback address), where its plain http can be read on the way.
function M.in_the_open(): boolean
	local address = tostring(greed.option.get("web-address"))
	return not (
		address == "localhost"
		or address == "::1"
		or string.match(address, "^127%.") ~= nil
	)
end

--- Whether this session serves the page: `web-serve` is on and it's the
--- machine's hub.
function M.serves(): boolean
	local me = greed.session.current()
	return greed.option.get("web-serve") == true and me ~= nil and hub.hub() == me
end

-- Stops serving and forgets every connection.
local function stop(running: greed.WebServer)
	running:stop()
	server = nil
	-- The server is gone, so it won't say they closed.
	for connection in table.clone(signed) do
		M.closed(connection)
	end
	table.clear(barred)
end

--- Starts or stops serving, as `M.serves` says.
function M.reconcile()
	local want = M.serves()
	if want and server == nil then
		local folder = greed.plugin.dirs().web
		local opts: greed.WebOptions = {
			address = tostring(greed.option.get("web-address")),
			port = tonumber(greed.option.get("web-port")),
			root = if folder then `{folder}/page` else nil,
			on_open = M.opened,
			on_message = M.receive,
			on_close = M.closed,
		}
		local ok, started = pcall(greed.web.serve, opts)
		if ok then
			server = started
			problem = nil
		else
			problem = tostring(started)
		end
	elseif not want and server then
		stop(server)
	end
	local now = server
	local address: string? = nil
	if now then
		local host = if string.find(now.address, ":", 1, true)
			then `[{now.address}]`
			else now.address
		address = `{host}:{now.port}`
	end
	anywhere.reconcile(address)
end

--- Has the device signed in on `connection` take push messages at
--- `endpoint` (its browser's push address), or none when nil; tells it
--- `{ type = "push", on }`.
function M.subscribe(connection: number, endpoint: any)
	local device = signed[connection]
	local why = if endpoint ~= nil then push.refused(endpoint) else nil
	if why then
		send(connection, { type = "error", message = why, of = "push" })
		return
	end
	devices.set_push(device.id, endpoint)
	device.push = endpoint
	send(connection, { type = "push", on = endpoint ~= nil })
end

--- What waits for you in `status` (a snapshot), one key for each thing:
--- an agent waiting or asking something, questions asked on a page, and
--- the assistant's reports, again when one's written anew.
function M.waiting(status: { machines: { Machine } }): { [string]: boolean }
	local out: { [string]: boolean } = {}
	for _, machine in status.machines do
		for _, session in machine.sessions do
			for _, said in session.agents do
				if said.status == "waiting" or said.question then
					local who = said.key or `{machine.name}/{session.name}/{said.label}`
					out[`{who}\n{said.question or ""}`] = true
				end
			end
			for _, asked in session.asking do
				out[asked.key] = true
			end
		end
		local reports = if machine.assistant then machine.assistant.reports else nil
		for _, report in (if type(reports) == "table" then reports else {}) :: { any } do
			if not report.done then
				out[`report:{report.id}\n{report.at}`] = true
			end
		end
	end
	return out
end

-- `web/projects`: the folders of the projects a session could be started
-- for on this machine, for the hub that serves the page.
agent.method("web/projects", function(request: greed.ControlRequest): { [string]: any }
	agent.conversations.yours(request)
	local roots: { string } = {}
	for _, known in projects.known() do
		if greed.fs.stat(known.path) then
			table.insert(roots, known.path)
		end
	end
	return { projects = greed.json.array(roots) }
end)

--- Where folders may be opened from a page: your home folder and what's in
--- it, as an absolute path without `..` or a trailing slash; nil and why
--- for anywhere else.
function M.folder(path: string, home: string): (string?, string?)
	if string.sub(home, 1, 1) ~= "/" then
		return nil, "there's no home folder here"
	end
	local full = if path == "~"
		then home
		elseif string.sub(path, 1, 2) == "~/" then home .. string.sub(path, 2)
		else path
	if string.sub(full, 1, 1) ~= "/" then
		return nil, "only folders in your home folder"
	end
	local parts: { string } = {}
	for part in string.gmatch(full, "[^/]+") do
		if part == ".." or part == "." then
			return nil, "a path with . or .. in it"
		end
		table.insert(parts, part)
	end
	full = "/" .. table.concat(parts, "/")
	local root = string.gsub(home, "/+$", "")
	if full ~= root and string.sub(full, 1, #root + 1) ~= root .. "/" then
		return nil, "only folders in your home folder"
	end
	return full, nil
end

-- `web/folders`: the folders in `path` on this machine, in your home folder,
-- hidden ones too.
agent.method("web/folders", function(request: greed.ControlRequest): { [string]: any }
	agent.conversations.yours(request)
	local params = request.params or {}
	local home = greed.fs.dirs().home or ""
	local path, refused = M.folder(tostring(params.path or "~"), home)
	if path == nil then
		error(refused, 0)
	end
	local entries, why = greed.fs.list(path, { hidden = true, ignored = true })
	if entries == nil then
		error(why or "there's no folder there", 0)
	end
	local folders: { string } = {}
	for _, entry in entries do
		if entry.dir then
			table.insert(folders, entry.name)
		end
	end
	return { path = path, folders = greed.json.array(folders) }
end)

-- `web/session`: the name of the session for the project at `root`, started
-- if it doesn't run.
agent.method("web/session", function(request: greed.ControlRequest): { [string]: any }
	agent.conversations.yours(request)
	local name, why = greed.session.start(nil, tostring((request.params or {}).root))
	if name == nil then
		error(why or "it didn't start", 0)
	end
	return { session = name }
end)

-- What waited at the last look; nil before the first.
local waited: { [string]: boolean }? = nil

-- Who pushes are from, as the push services want it: the page's address
-- when it's https, else a mailto: that reaches no one.
local function subject(): string
	local url = M.url()
	return if string.match(url, "^https://") then url else "mailto:greed@localhost"
end

--- Pushes to every device that takes push messages, may see `area` (one of
--- `devices.AREAS`) and doesn't show the page now. A device whose push
--- address is gone stops getting them.
function M.push_all(area: string)
	local showing: { [string]: boolean } = {}
	for connection, device in signed do
		if visible[connection] then
			showing[device.id] = true
		end
	end
	for _, device in devices.list() do
		local endpoint = device.push
		if endpoint and not showing[device.id] and devices.sees(device, area) then
			greed.spawn(function()
				local result, why = push.send(endpoint, subject())
				if result == "gone" then
					-- Unless it gave another one meanwhile.
					for _, now in devices.list() do
						if now.id == device.id and now.push == endpoint then
							devices.set_push(device.id, nil)
						end
					end
				elseif result == "failed" then
					problem = `can't push to {device.name}: {why}`
				end
			end)
		end
	end
end

-- The reminders that went off in the last day, looked for once a minute
-- (they go off on the minute).
local reminded: { at: number, keys: { [string]: boolean } }? = nil

local function reminders_now(): { [string]: boolean }
	local now = os.time()
	local last = reminded
	if last and now - last.at < 60 then
		return last.keys
	end
	local ok, keys = pcall(todos.reminded, now - 24 * 3600, now)
	local fresh = { at = now, keys = if ok then keys else {} }
	reminded = fresh
	return fresh.keys
end

--- Looks at what waits for you (in `status`, a snapshot, and `went`, the
--- reminders that went off, both looked at now unless given), and pushes
--- when something new does (`M.push_all`). The first look only notes what
--- waits, so starting the hub doesn't push for what waited already.
function M.watch(status: { machines: { Machine } }?, went: { [string]: boolean }?)
	local now = M.waiting(status or M.snapshot())
	for key in (went or reminders_now()) do
		now[key] = true
	end
	local before = waited
	waited = now
	if before == nil then
		return
	end
	for key in now do
		if not before[key] then
			M.push_all("agents")
			return
		end
	end
end

-- A chat message that's for you reaches the phone as it does the editor.
rooms.on_alert(function()
	if server then
		M.push_all("chat")
	end
end)

--- Lets go of device `id` and closes its connections. False if there's no
--- such device.
function M.revoke(id: string): boolean
	local there = devices.revoke(id)
	refuse_changed()
	return there
end

--- Lets device `id` see `area` (one of `devices.AREAS`), or no longer, and
--- has it connect again. False if there's no such device or area.
function M.let_see(id: string, area: string, on: boolean): boolean
	local there = devices.let_see(id, area, on)
	refuse_changed()
	return there
end

-- What changes the paired devices and codes, which only the hub does.
local changes: { [string]: (params: any) -> () } = {
	-- `web/revoke`: lets go of the device `id`.
	["web/revoke"] = function(params)
		M.revoke(tostring(params.id))
	end,
	-- `web/see`: the device `id` may see `area`, or with `on` false not.
	["web/see"] = function(params)
		if not M.let_see(tostring(params.id), tostring(params.area), params.on == true) then
			error("that device isn't paired any more", 0)
		end
	end,
	-- `web/code`: the code with `hash` pairs a device, or with `drop`
	-- nothing any more.
	["web/code"] = function(params)
		local hash = tostring(params.hash)
		if params.drop == true then
			devices.drop(hash)
		else
			devices.expect(hash)
		end
	end,
}

for name, change in changes do
	agent.method(name, function(request: greed.ControlRequest): { [string]: any }
		agent.conversations.yours(request)
		change(request.params or {})
		return {}
	end)
end

--- The session that writes the paired devices, nil for this one: the hub,
--- or this one when there's none. Tests put their own in.
function M.writer(): string?
	local me = greed.session.current()
	local other = if me then hub.hub() else nil
	return if other ~= me then other else nil
end

--- Makes the change `name` ("web/revoke", "web/see", "web/code") where the
--- devices are written. Nil once done, else why it couldn't.
function M.change(name: string, params: { [string]: any }): string?
	local writer = M.writer()
	if writer == nil then
		local ok, err: any = pcall(function(): any
			changes[name](params)
			return nil
		end)
		return if ok then nil else tostring(err)
	end
	local _, why = hub.call({ session = writer }, name, params)
	return why
end

--- `text` as lines of half blocks, two rows of the code a line, with a
--- border of two light modules around it, for the "web.qr" style (light
--- modules drawn, dark ones left as the style's black background).
function M.qr_lines(text: string): { string }
	local rows = greed.text.qr(text)
	local border = 2
	local size = #rows + border * 2
	local function dark(x: number, y: number): boolean
		local row = rows[y - border]
		return row ~= nil and row[x - border] == true
	end
	local lines: { string } = {}
	for y = 1, size, 2 do
		local line = {}
		for x = 1, size do
			-- Past the last row is border, as light as the rest of it.
			local top, bottom = not dark(x, y), y + 1 > size or not dark(x, y + 1)
			table.insert(
				line,
				if top and bottom then "█" elseif top then "▀" elseif bottom then "▄" else " "
			)
		end
		table.insert(lines, table.concat(line))
	end
	return lines
end

-- What's in the way of pairing, or could be better, to show with the code.
local function pairing_notes(): { core.UiNode }
	local notes: { core.UiNode } = {}
	local wanted = greed.option.get("web-serve") == true
	if not wanted then
		table.insert(
			notes,
			ui.text(
				"The page isn't served yet. Add these to your init.luau, the second for phones on any network:"
			)
		)
		table.insert(notes, ui.text('greed.option.set("web-serve", true)', "markup.raw"))
		table.insert(notes, ui.text('greed.option.set("web-anywhere", true)', "markup.raw"))
	elseif not M.serves() then
		local hub_name = hub.hub()
		table.insert(
			notes,
			ui.text(
				if hub_name
					then `This machine's hub, session {hub_name}, serves the page.`
					else "No session here serves the page yet."
			)
		)
	elseif problem then
		table.insert(notes, ui.text(`The page couldn't start: {problem}`))
	end
	local open = M.in_the_open()
	if open then
		table.insert(
			notes,
			ui.text(
				`The page listens on {greed.option.get("web-address")} without https: anyone on that network can see what it sends, a device's token too. Keep web-address 127.0.0.1 and put tailscale serve or an ssh tunnel in front.`
			)
		)
	end
	if not wanted then
		return notes
	end
	if greed.option.get("web-anywhere") == true then
		local why = anywhere.trouble()
		if why then
			table.insert(notes, ui.text(why))
		end
	elseif greed.option.get("web-url") == "" and not open then
		table.insert(
			notes,
			ui.text(
				`This link works on this machine only. For your phone, set web-anywhere, or run tailscale serve --bg {greed.option.get(
					"web-port"
				)} here and set web-url to the address it prints.`,
				"comment"
			)
		)
	end
	return notes
end

-- The link that pairs with `code`, nil while there's no way in from
-- anywhere yet.
local function pairing_link(code: string): string?
	local far = greed.option.get("web-anywhere") == true
	return if far then anywhere.link(code) else `{M.url()}/#pair={code}`
end

-- Opens the pairing link in your browser, or says why it can't.
local function open_pairing(link: string)
	greed.spawn(function()
		local opened, why = core.file.open_web(link)
		if not opened then
			greed.echo(`can't open a browser, y copies the link: {why}`)
		end
	end)
end

-- The code to scan and `link`, which is in it.
local function pairing(link: string?): core.UiNode
	local lines: { core.UiNode } = {}
	if link then
		table.insert(lines, ui.text("Scan this with your phone, or open the link in a browser."))
		table.insert(lines, ui.gap())
		for _, line in M.qr_lines(link) do
			table.insert(lines, ui.line({ ui.span(line, "web.qr") }))
		end
		table.insert(lines, ui.gap())
		-- On a line of its own, whole: the view wraps it, so it's all there
		-- to select too.
		table.insert(
			lines,
			ui.line({
				{
					text = link,
					style = "markdown.link",
					press = function()
						open_pairing(link)
					end,
				},
			})
		)
		table.insert(lines, ui.text("y copies the link, o opens it in your browser.", "comment"))
		table.insert(
			lines,
			ui.text(
				`It works once, and is new every {devices.CODE_LIFE // 60} minutes. This closes once a device paired, or with q.`,
				"comment"
			)
		)
	end
	for _, note in pairing_notes() do
		if #lines > 0 then
			table.insert(lines, ui.gap())
		end
		table.insert(lines, note)
	end
	return ui.column(lines)
end

-- The link each pairing window shows, by its buffer.
local pairing_links: { [number]: string? } = {}

--- How often the pairing code looks for a device that paired, in ms.
M.PAIR_LOOK = 1000

greed.command({
	name = "web-pair",
	doc = "Pair a phone or browser with this machine's web page: a code to scan, or a link to open",
	run = function()
		M.reconcile()
		-- The code shown, once the hub expects it, or why there's none.
		local code: string? = nil
		local trouble: string? = nil
		local hash, made = "", 0
		local function renew()
			local fresh, its_hash = devices.fresh()
			made = os.time()
			trouble = M.change("web/code", { hash = its_hash })
			code = if trouble then nil else fresh
			hash = its_hash
		end
		local known: { [string]: boolean } = {}
		for _, device in devices.list() do
			known[device.id] = true
		end
		local buffer = greed.create_buffer("web-pair", "", { readonly = true, private = true })
		buffer:set_line_numbers(false)
		local id = buffer:id()
		local view = greed.float(buffer, { title = "Pair a device", width = 76, height = "90%" })
		local drawn = ui.mount(buffer, function()
			local link = if code then pairing_link(code) else nil
			pairing_links[id] = link
			if trouble then
				return ui.text(trouble, "error")
			end
			return if code then pairing(link) else ui.text("Making a code…", "comment")
		end)
		-- The hub may still be connecting, and may be another session, so what
		-- it does is seen in the devices it keeps.
		greed.spawn(function()
			renew()
			while view:valid() do
				drawn:redraw()
				greed.sleep(M.PAIR_LOOK)
				for _, device in devices.list() do
					if view:valid() and not known[device.id] then
						view:close()
						greed.echo(`paired {device.name}; :web-devices changes what it may see`)
					end
				end
				if view:valid() and (trouble or os.time() - made >= devices.CODE_LIFE) then
					renew()
				end
			end
			pairing_links[id] = nil
			if code == nil then
				return
			end
			-- A code no longer shown pairs nothing, whoever saw it.
			local why = M.change("web/code", { hash = hash, drop = true })
			if why then
				greed.echo(`the pairing code works for a while still: {why}`)
			end
		end)
	end,
})

greed.command({
	name = "web-pair-close",
	doc = "Close the pairing code",
	run = function(ctx)
		ctx.view:close()
	end,
})

greed.command({
	name = "web-pair-copy",
	doc = "Copy the pairing link",
	run = function(ctx)
		local link = pairing_links[ctx.buffer:id()]
		if link then
			greed.clipboard.set(link)
			greed.echo("copied the link")
		end
	end,
})

greed.command({
	name = "web-pair-open",
	doc = "Open the pairing link in your browser",
	run = function(ctx)
		local link = pairing_links[ctx.buffer:id()]
		if link then
			open_pairing(link)
		end
	end,
})

greed.keymap.bind({ kind = "web-pair" }, {
	q = "web-pair-close",
	esc = "web-pair-close",
	y = "web-pair-copy",
	o = "web-pair-open",
})

-- What `device` may see, in words.
local function seen_words(device: devices.Device): string
	local names: { string } = {}
	for _, area in devices.AREAS do
		if devices.sees(device, area.name) then
			table.insert(names, area.name)
		end
	end
	return if #names > 0 then `sees {table.concat(names, " and ")}` else "sees nothing"
end

-- Lets device `id`, called `name`, go once you say so.
local function let_go(id: string, name: string)
	greed.echo(`let {name} go? y yes, n no`)
	if greed.next_key() == "y" then
		local why = M.change("web/revoke", { id = id })
		greed.echo(if why then `it's still paired: {why}` else "let go; it has to be paired again")
	else
		greed.echo("kept")
	end
end

-- Asks what to do with `device`: change what it may see, or let it go.
local function pick_change(device: devices.Device)
	local items: { picker.Item } = {}
	for _, area in devices.AREAS do
		local on = not devices.sees(device, area.name)
		table.insert(items, {
			label = if on then `Let it see {area.what}` else `Stop it from seeing {area.what}`,
			value = function()
				local why = M.change("web/see", { id = device.id, area = area.name, on = on })
				greed.echo(
					if why
						then `nothing changed: {why}`
						else `{device.name} {if on then "sees" else "no longer sees"} {area.what}`
				)
			end,
		})
	end
	table.insert(items, {
		label = "Let it go, so it has to be paired again",
		value = function()
			let_go(device.id, device.name)
		end,
	})
	picker.pick(`{device.name}, {seen_words(device)}`, items, function(item)
		greed.spawn(item.value)
	end)
end

greed.command({
	name = "web-devices",
	doc = "The devices paired with the web page; pick one to change what it may see or let it go",
	run = function()
		local items: { picker.Item } = {}
		for _, device in devices.list() do
			local seen = if device.seen then os.date("%Y-%m-%d %H:%M", device.seen) else "never"
			local paired = os.date("%Y-%m-%d", device.created)
			table.insert(items, {
				label = `{device.name}  {seen_words(device)}, paired {paired}, last seen {seen}`,
				value = device,
			})
		end
		if #items == 0 then
			greed.echo("no devices are paired; :web-pair pairs one")
			return
		end
		picker.pick("Paired devices", items, function(item)
			pick_change(item.value)
		end)
	end,
})

-- Serves while this is the hub, looking again as sessions come and go.
greed.on("editor.started", function()
	greed.spawn(function()
		while greed.session.current() do
			M.reconcile()
			if server then
				M.watch()
			else
				waited = nil
			end
			greed.sleep(hub.LOOK)
		end
	end)
end)

greed.on("option.changed", function(event: greed.OptionChanged)
	if string.sub(event.name, 1, 4) == "web-" then
		if server and (event.name == "web-address" or event.name == "web-port") then
			-- Listens again where it's told to.
			stop(server)
		end
		M.reconcile()
	end
end)

return M
