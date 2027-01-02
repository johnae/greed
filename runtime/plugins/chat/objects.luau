-- Rooms and messages as objects (`core.objects`), so what's done to one
-- works wherever it's shown, by you or an agent: in its room, among what a
-- search found, in the inspector. A room's id is
-- `chat-room:service id|room`, a message's has its event after that, and
-- either finds it again. A message relates to its room, its thread and what
-- was said around it; a room to its latest messages. Reading them leaves
-- rooms unread.

local greed = require("@greed")
local core = require("@core")
local backend = require("./backend")
local accounts = require("./accounts")
local index = require("./index")
local room = require("./room")
local search = require("./search")
local found_page = require("./found")

-- How many of a room's latest messages it relates to.
local LATEST = 20
-- How many messages before and after one are around it.
local BEFORE = 10
local AFTER = 5

local OUTSIDE = "the user's chat, written by other people"

-- A room, as its object's value has it.
type Listed = { account: string, room: backend.Room }
-- A message, as its object's value has it (`room.message`).
type Message = { place: room.Place, item: backend.Item }

-- A time as agents and the inspector show it.
local function iso(ms: number): string
	return core.time.iso_text(ms // 1000)
end

local function room_object(account: string, one: backend.Room): core.Object
	return {
		kind = "chat-room",
		id = `chat-room:{account}|{one.id}`,
		label = one.name,
		value = { account = account, room = one },
	}
end

-- The messages `query` finds in room `room_id` of `account`, newest first;
-- none when they can't be searched.
local function find(account: string, room_id: string, query: string): { search.Found }
	-- The ids go in the query between quotes.
	if string.find(account .. room_id .. query, "[\n\\]") then
		return {}
	end
	return search.search(query, { account = account, room = room_id }) or {}
end

-- `found` from number `first` to `last`, the oldest first, as objects.
local function oldest_first(found: { search.Found }, first: number, last: number): { core.Object }
	local out: { core.Object } = {}
	for i = math.min(last, #found), math.max(first, 1), -1 do
		table.insert(out, search.object(found[i]))
	end
	return out
end

-- Message `event` of room `room_id`: as an open room has it, or else as
-- it's kept to search.
local function message(account: string, room_id: string, event: string): core.Object?
	local item, name = room.find(account, room_id, event)
	if item then
		return room.message({ account = account, room = room_id, name = name }, item)
	end
	local found = find(account, room_id, `event:"{event}"`)[1]
	return if found then search.object(found) else nil
end

-- The thread `value` is in or starts, its first message first; none when
-- nobody answered it.
local function thread_of(value: Message): { core.Object }
	local place, item = value.place, value.item
	local root = item.thread or item.event
	if root == nil then
		return {}
	end
	local replies = find(place.account, place.room, `thread:"{root}"`)
	if #replies == 0 then
		return {}
	end
	local out = oldest_first(replies, 1, #replies)
	local first = message(place.account, place.room, root)
	if first then
		table.insert(out, 1, first)
	end
	return out
end

-- What was said in the room right before and after `value`, outside
-- threads; nothing when more was said since than a search gives.
local function around(value: Message): { core.Object }
	local place, item = value.place, value.item
	-- Dates are your days and a message's is UTC's, so a day more.
	local day = os.date("!%Y-%m-%d", item.at // 1000 + 86400)
	local said: { search.Found } = {}
	local at: number? = nil
	for _, found in find(place.account, place.room, `date:..{day}`) do
		local this = found.item.event == item.event
		if this or found.item.thread == nil then
			table.insert(said, found)
		end
		if this then
			at = #said
		end
	end
	return if at then oldest_first(said, at - AFTER, at + BEFORE) else {}
end

return function(chat: any)
	-- Room `room_id` of `account`, in a list; an empty one when it isn't there.
	local function room_by_id(account: string, room_id: string): { core.Object }
		if backend.has_accounts() then
			backend.start()
		end
		if backend.accounts[account] == nil then
			return {}
		end
		local rooms: { backend.Room } = chat.rooms_of(account) or {}
		for _, one in rooms do
			if one.id == room_id then
				return { room_object(account, one) }
			end
		end
		return {}
	end

	--- What room `room_id` of `account` is called, and the thread message
	--- `event` is in, when it's in one: where to open it. Nil and why when it
	--- isn't there. May wait.
	local function locate(
		account: string,
		room_id: string,
		event: string?
	): ({ name: string, thread: string? }?, string?)
		local one = room_by_id(account, room_id)[1]
		if one == nil then
			return nil,
				if backend.accounts[account]
					then "that room isn't among yours any more"
					else "that chat account isn't signed in here"
		end
		local said = if event then message(account, room_id, event) else nil
		return { name = one.label, thread = if said then said.value.item.thread else nil }, nil
	end

	-- Shows room `room_id` of `account`, at message `event` if given.
	local function open(account: string?, room_id: string?, event: string?)
		if account == nil or room_id == nil then
			greed.echo("that isn't a link to your chat")
			return
		end
		greed.spawn(function()
			local found, why = locate(account, room_id, event)
			if found then
				room.open(account, room_id, found.name, found.thread, greed.view(), event)
			else
				greed.echo(`chat: {why}`)
			end
		end)
	end

	core.objects.kind({
		name = "chat-room",
		doc = "Your chat rooms, channels and direct messages",
		outside = OUTSIDE,
		personal = true,
		list = function(): { core.Object }
			local out: { core.Object } = {}
			for _, account in accounts.keys() do
				local rooms: { backend.Room } = chat.rooms_of(account) or {}
				for _, one in rooms do
					table.insert(out, room_object(account, one))
				end
			end
			return out
		end,
		get = function(key: string): core.Object?
			local account, room_id = string.match(key, "^([^|]+)|([^|]+)$")
			return if account and room_id then room_by_id(account, room_id)[1] else nil
		end,
		open = function(key: string)
			open(string.match(key, "^([^|]+)|([^|]+)$"))
		end,
		key = function(value: Listed): string
			return `{value.account}|{value.room.id}`
		end,
		inspect = function(value: Listed): { [string]: any }
			local one = value.room
			return {
				account = value.account,
				name = one.name,
				kind = one.kind,
				topic = one.topic,
				unread = one.unread,
				mentions = one.mentions,
				muted = one.muted,
				encrypted = one.encrypted,
				active = if one.active then iso(one.active) else nil,
			}
		end,
		relations = function(value: Listed): { [string]: { core.Object } }
			local out: { [string]: { core.Object } } = {
				messages = oldest_first(find(value.account, value.room.id, ""), 1, LATEST),
			}
			if value.room.parent then
				out.space = room_by_id(value.account, value.room.parent)
			end
			return out
		end,
	})

	core.objects.kind({
		name = "chat-message",
		doc = "Messages in your chat rooms, by the account, room and event they have",
		outside = OUTSIDE,
		personal = true,
		get = function(key: string): core.Object?
			local account, room_id, event = string.match(key, "^([^|]+)|([^|]+)|([^|]+)$")
			return if account and room_id and event then message(account, room_id, event) else nil
		end,
		open = function(key: string)
			open(string.match(key, "^([^|]+)|([^|]+)|([^|]+)$"))
		end,
		key = function(value: Message): string
			return index.key(value.place.account, value.place.room, value.item.event or "")
		end,
		inspect = function(value: Message): { [string]: any }
			local item = value.item
			return {
				room = value.place.name,
				from = item.sender.name,
				from_id = item.sender.id,
				at = iso(item.at),
				text = item.text,
				mine = item.mine,
				edited = item.edited,
				in_thread = item.thread ~= nil,
				reactions = if item.reactions and #item.reactions > 0 then item.reactions else nil,
				file = if item.media then item.media.name else nil,
			}
		end,
		relations = function(value: Message): { [string]: { core.Object } }
			local place = value.place
			return {
				room = room_by_id(place.account, place.room),
				thread = thread_of(value),
				around = if value.item.thread then {} else around(value),
			}
		end,
		refs = function(value: Message): { string }
			return greed.index.refs(value.item.text)
		end,
	})

	-- The room under the cursor in the list of rooms, or the one you're in
	-- where there's no message under it.
	core.actions.finder({
		name = "chat-room",
		find = function(view: greed.View, range: greed.Range): { core.Target }?
			local listed: Listed? = chat.listed_at(view:buffer(), range.head)
			if listed == nil then
				return nil
			end
			return { core.objects.target(room_object(listed.account, listed.room)) }
		end,
	})

	core.actions.action({
		kind = "chat-room",
		name = "open",
		doc = "Open it: a room, an invite to answer, or a space's rooms",
		run = function(target: core.Target)
			chat.enter(target.value.account, target.value.room, greed.view())
		end,
	})

	core.actions.action({
		kind = "chat-room",
		name = "mark read",
		doc = "Mark everything in it as read",
		-- An agent reading your chat leaves it unread for you.
		yours = true,
		offers = function(target: core.Target): boolean
			return target.value.room.unread > 0
		end,
		run = function(target: core.Target)
			local listed: Listed = target.value
			local _, why = accounts.ask(listed.account, "read", { room = listed.room.id })
			greed.echo(if why then `chat: {why}` else `{listed.room.name} is read`)
		end,
	})

	core.actions.action({
		kind = "chat-room",
		name = "search",
		doc = "Search its messages",
		offers = function(target: core.Target): boolean
			return target.value.room.kind ~= "invite" and target.value.room.kind ~= "space"
		end,
		run = function(target: core.Target)
			local listed: Listed = target.value
			found_page.ask(greed.view(), { account = listed.account, room = listed.room.id })
		end,
	})
	core.actions.set_default("chat-room", "open")
	return locate
end
