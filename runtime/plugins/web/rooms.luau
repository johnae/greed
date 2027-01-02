-- Your chat on the page, for devices that may see it: the rooms of every
-- account, and a room or a thread to read and write in. All of it goes
-- through the chat plugin's views of the chat service, as the editor's
-- rooms do, so the accounts and their secrets stay where they are.

local greed = require("@greed")
local chat = require("@chat")

local backend = chat.backend

local M = {}

--- How a message reaches a connection, and which connections see the chat;
--- init.luau puts its own in.
M.page = {
	send = function(_connection: number, _message: { [string]: any }) end,
	connections = function(): { number }
		return {}
	end,
}

--- How large a picture is sent, its longest side in pixels: among the
--- messages, where it's as wide as a phone, and opened.
M.SMALL = 1200
M.LARGE = 1600

--- The largest picture fetched to be shown, in bytes.
M.PICTURE_MOST = 20 * 1024 * 1024

--- Makes a picture a JPEG at most so large; tests put their own in.
M.jpeg = greed.image.jpeg

--- The biggest video or recording played on the page, and how much of one
--- goes at a time, in bytes.
M.FILE_MOST = 50 * 1024 * 1024
M.PIECE = 512 * 1024

-- The room, or with `thread` the thread in it, a connection has open.
-- Changes go to it once it has what was there (`ready`), and before that into
-- `items`, which it's about to get. `files` are those it's fetching,
-- by their message's event, until it has the last of each.
type Open = {
	account: string,
	room: string,
	thread: string?,
	ready: boolean,
	items: { any }?,
	files: { [string]: string },
}
local open: { [number]: Open } = {}

-- What each connection was last sent of the rooms, as JSON.
local last_sent: { [number]: string } = {}

-- The rooms of each account as last heard, by account key.
local known: { [string]: { any } } = {}

--- Whether there are chat accounts on this machine.
function M.there(): boolean
	return backend.has_accounts()
end

-- The rooms to show of account `key`: those you're in, each with the space
-- or team it's in by name.
local function shown(key: string, all: { any }): { any }
	local names: { [string]: string } = {}
	for _, one in all do
		if one.kind == "space" then
			names[one.id] = one.name
		end
	end
	local out: { any } = {}
	for _, one in chat.sorted(all) do
		if one.kind ~= "invite" then
			table.insert(out, {
				account = key,
				id = one.id,
				name = one.name,
				kind = one.kind,
				topic = one.topic,
				unread = one.unread,
				mentions = one.mentions,
				muted = one.muted,
				active = one.active,
				presence = one.presence,
				space = if one.parent then names[one.parent] else nil,
			})
		end
	end
	return out
end

-- What the page is sent about the rooms: each account with how it does,
-- and the rooms of all of them.
local function message(): { [string]: any }
	local accounts: { any } = {}
	local rooms: { any } = {}
	for _, key in chat.accounts.keys() do
		local account = backend.accounts[key]
		table.insert(accounts, {
			key = key,
			name = account.name or account.id,
			state = account.state.state,
			why = account.state.why,
		})
		for _, one in known[key] or {} :: { any } do
			table.insert(rooms, one)
		end
	end
	return {
		type = "rooms",
		accounts = greed.json.array(accounts),
		rooms = greed.json.array(rooms),
	}
end

-- Sends the rooms to each connection that sees the chat, if they changed
-- since it was last sent them.
local function tell()
	local connections = M.page.connections()
	if #connections == 0 then
		return
	end
	local now = message()
	local text = greed.json.encode(now)
	for _, connection in connections do
		if last_sent[connection] ~= text then
			last_sent[connection] = text
			M.page.send(connection, now)
		end
	end
end

-- Asks for account `key`'s rooms, and sends them where the chat is seen.
local function fetch(key: string)
	local rooms = chat.accounts.ask(key, "rooms")
	if rooms then
		known[key] = shown(key, rooms)
	end
	tell()
end

--- Sends the rooms to a connection that just signed in and sees the chat: as
--- they're known, then as they are. Waits.
function M.welcome()
	if not M.there() then
		return
	end
	backend.start()
	tell()
	for _, key in chat.accounts.keys() do
		greed.spawn(fetch, key)
	end
end

local function same(a: Open, account: string, room: string, thread: string?): boolean
	return a.account == account and a.room == room and a.thread == thread
end

-- Closes what `connection` has open.
local function close(connection: number)
	local was = open[connection]
	open[connection] = nil
	if was then
		greed.spawn(backend.close_timeline, was.account, was.room, was.thread)
	end
end

--- Forgets `connection`, which closed.
function M.closed(connection: number)
	last_sent[connection] = nil
	close(connection)
end

backend.on_rooms(function(key: string)
	if #M.page.connections() > 0 then
		greed.spawn(fetch, key)
	else
		-- Asked for again when somebody looks.
		known[key] = nil
	end
end)

backend.on_accounts(function()
	if #M.page.connections() > 0 then
		for _, key in chat.accounts.keys() do
			if known[key] == nil then
				greed.spawn(fetch, key)
			end
		end
		tell()
	end
end)

backend.on_timeline(function(key: string, room: string, thread: string?, changes: { any })
	for connection, one in open do
		if not same(one, key, room, thread) then
			continue
		end
		if one.ready then
			M.page.send(connection, {
				type = "room-changed",
				account = key,
				room = room,
				thread = thread,
				changes = greed.json.array(changes),
			})
		elseif one.items then
			chat.rooms.apply(one.items, changes)
		end
	end
end)

backend.on_typing(function(key: string, room: string, who: { string })
	for connection, one in open do
		if one.ready and same(one, key, room, nil) then
			M.page.send(connection, {
				type = "room-typing",
				account = key,
				room = room,
				who = greed.json.array(who),
			})
		end
	end
end)

-- The chat's owner started again: what's open is asked for anew.
backend.on_reset(function()
	for connection, one in open do
		greed.spawn(function()
			local opened =
				chat.accounts.ask(one.account, "timeline", { room = one.room, thread = one.thread })
			if opened and open[connection] == one then
				M.page.send(connection, {
					type = "room-changed",
					account = one.account,
					room = one.room,
					thread = one.thread,
					changes = { { op = "reset", items = greed.json.array(opened.items) } },
				})
			end
		end)
	end
end)

--- Calls `listener` with each new message that's for you, as `chat-alerts`
--- says which are.
function M.on_alert(listener: () -> ())
	backend.on_alerted(function()
		listener()
	end)
end

-- The picture message `event` carries in the room `one`, at most `longest`
-- pixels along either side, as a JPEG in base64. Made from the picture
-- itself: a service's thumbnail may be tiny (Mattermost's is 120 pixels), so
-- that's only for one that's too big or that can't be read.
local function picture(one: Open, event: string, longest: number): (any, string?)
	local service, id = backend.split(one.account)
	local trouble: string? = nil
	for _, thumbnail in { false, true } do
		local params = { account = id, room = one.room, event = event, thumbnail = thumbnail }
		local bytes, why = backend.media(service, params)
		if bytes and #bytes > M.PICTURE_MOST then
			bytes, why = nil, "it's too big to show here"
		end
		local jpeg: string? = nil
		if bytes then
			jpeg, why = M.jpeg(bytes, longest)
		end
		if jpeg then
			return { jpeg = greed.base64.encode(jpeg) }
		end
		trouble = trouble or why
	end
	return nil, trouble
end

-- The file message `event` carries in `one`, fetched unless it's being sent.
local function file_of(one: Open, event: string): (string?, string?)
	local kept = one.files[event]
	if kept then
		return kept, nil
	end
	local service, id = backend.split(one.account)
	local params = { account = id, room = one.room, event = event, thumbnail = false }
	local bytes, why = backend.media(service, params)
	if bytes and #bytes > M.FILE_MOST then
		return nil, `it's over {M.FILE_MOST // (1024 * 1024)} MB`
	end
	return bytes, why
end

-- The piece of it from byte `from`, and the size of it all.
local function piece(one: Open, event: string, from: number): (any, string?)
	local bytes, why = file_of(one, event)
	if bytes == nil then
		return nil, why
	end
	if from + M.PIECE < #bytes then
		one.files[event] = bytes
	else
		one.files[event] = nil
	end
	return {
		data = greed.base64.encode(string.sub(bytes, from + 1, from + M.PIECE)),
		size = #bytes,
	}
end

type Asked = { [string]: any }

-- What a page may have done in the room it has open, by name.
local IN_ROOM: { [string]: (one: Open, asked: Asked) -> (any, string?) } = {
	-- Older messages come as changes; `more` says whether there are any.
	back = function(one)
		return chat.accounts.ask(one.account, "timeline.back", {
			room = one.room,
			thread = one.thread,
		})
	end,
	read = function(one)
		return chat.accounts.ask(one.account, "read", { room = one.room })
	end,
	send = function(one, asked)
		local text = tostring(asked.text or "")
		if string.match(text, "%S") == nil then
			return nil, "there's nothing to send"
		end
		return chat.accounts.ask(one.account, "send", {
			room = one.room,
			thread = one.thread,
			text = text,
			reply_to = if type(asked.reply_to) == "string" then asked.reply_to else nil,
		})
	end,
	react = function(one, asked)
		return chat.accounts.ask(one.account, "react", {
			room = one.room,
			event = tostring(asked.event),
			key = tostring(asked.key),
		})
	end,
	picture = function(one, asked)
		local longest = if asked.large == true then M.LARGE else M.SMALL
		return picture(one, tostring(asked.event), longest)
	end,
	file = function(one, asked)
		local from = math.max(0, math.floor(tonumber(asked.from) or 0))
		return piece(one, tostring(asked.event), from)
	end,
	preview = function(one, asked)
		local url = tostring(asked.url)
		if not string.match(url, "^https?://") or not chat.rooms.can_preview(one.account) then
			return {}
		end
		local preview, why =
			chat.accounts.ask(one.account, "preview", { room = one.room, url = url })
		return { preview = preview }, why
	end,
}

-- Opens the room (or thread) `asked` names for `connection`, in place of
-- what it had open: its messages.
local function enter(connection: number, asked: Asked): (any, string?)
	close(connection)
	local account, room = tostring(asked.account), tostring(asked.room)
	if backend.accounts[account] == nil then
		return nil, "that account isn't signed in here"
	end
	local one: Open = {
		account = account,
		room = room,
		thread = if type(asked.thread) == "string" then asked.thread else nil,
		ready = false,
		files = {},
	}
	open[connection] = one
	local opened, why = backend.open_timeline(one.account, one.room, one.thread)
	if opened == nil then
		return nil, why
	end
	one.items = opened.items
	-- What started the thread, which its latest replies may not reach.
	local first = if one.thread then chat.rooms.started(account, room, one.thread) else nil
	one.ready, one.items = true, nil
	return {
		items = greed.json.array(opened.items),
		first = first,
		plays = true,
		previews = greed.option.get("chat-previews") == true,
	}
end

--- Does what the page asks of the chat for `connection`: `{ type = "chat",
--- n, what }`, `what` being `open` (with `account`, `room` and maybe
--- `thread`), `find` (the room's name, and the thread message `event` is in),
--- `close`, or one of these in the room that's open: `back`,
--- `read`, `send` (`text`, `reply_to`), `react` (`event`, `key`),
--- `picture` (`event`, `large`), `file` (`event`, `from` that many bytes in)
--- and `preview` (`url`). `open` says whether it `plays` files and shows
--- `previews`, and what's `first` in a thread. It hears
--- `{ type = "chat", n, got }` or `why` not. Each names the room,
--- so one meant for another isn't done in this one.
function M.asked(connection: number, asked: Asked)
	local what = asked.what
	local got: any, why: string? = nil, nil
	if what == "open" then
		got, why = enter(connection, asked)
	elseif what == "find" then
		got, why = chat.locate(
			tostring(asked.account),
			tostring(asked.room),
			if type(asked.event) == "string" then asked.event else nil
		)
	elseif what == "close" then
		close(connection)
		got = true
	else
		local one = open[connection]
		local run = IN_ROOM[what]
		if run == nil then
			why = "Greed doesn't know that"
		elseif one == nil or not same(one, asked.account, asked.room, asked.thread) then
			why = "that room isn't open any more"
		else
			got, why = run(one, asked)
		end
	end
	M.page.send(connection, {
		type = "chat",
		n = asked.n,
		got = if why then nil elseif got == nil then true else got,
		why = why,
	})
end

return M
