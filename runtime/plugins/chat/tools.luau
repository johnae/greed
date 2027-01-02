-- Tools for agents: list the rooms, read one, search the messages, send
-- one and react to one. Reading leaves rooms unread. What they give back
-- was written by other people, so it goes between untrusted tags. Sending
-- and reacting ask you every time, saying what goes where, except in the
-- rooms `chat-agents-send` names.

local greed = require("@greed")
local core = require("@core")
local agent = require("@agent")
local backend = require("./backend")
local accounts = require("./accounts")
local index = require("./index")
local search = require("./search")

-- How many messages reading a room gives, by default and at most.
local SOME = 30
local MOST = 200

-- How much of a message the question before sending or reacting shows.
local SHOWN = 120

greed.option.define({
	name = "chat-agents-send",
	doc = "Rooms where agents may send messages and react as you without asking, by name or id, separated by commas",
	default = "",
})

-- Agents don't add rooms themselves.
core.risk.option("chat-agents-send", "changes where agents may send as you without asking")

local object = agent.schema.object

-- Every account's key, sorted.
local function keys(): { string }
	if not backend.has_accounts() then
		error(backend.NONE, 0)
	end
	backend.start()
	return accounts.keys()
end

-- Account `key`'s rooms, as its service lists them; an error when it can't.
local function rooms_of(key: string): { backend.Room }
	local rooms, why = accounts.ask(key, "rooms")
	if rooms == nil then
		error(`{key}: {why or "its rooms can't be listed now"}`, 0)
	end
	return rooms
end

-- The name room `room` of account `key` has, or the room's id.
local function name_of(key: string, room: string): string
	for _, one in rooms_of(key) do
		if one.id == room then
			return one.name
		end
	end
	return room
end

-- The account `key` names, or an error saying which there are.
local function account(key: any): string
	local given = tostring(key or "")
	if backend.accounts[given] then
		return given
	end
	error(`there's no chat account {given}; there are {table.concat(keys(), ", ")}`, 0)
end

local function iso(ms: number): string
	return core.time.iso_text(ms // 1000)
end

-- `text` on one line, cut to what the question before acting shows.
local function clipped(text: string): string
	return core.text.clip(string.gsub(text, "%s+", " "), SHOWN)
end

-- The name of the room `args` send to, or its id when the account isn't
-- known.
local function sent_to(args: { [string]: any }): string
	local key = tostring(args.account or "")
	local room = tostring(args.room)
	return if backend.accounts[key] then name_of(key, room) else room
end

-- What sending `args` does, for the question before it: the text, cut,
-- and where it goes.
local function sending(args: { [string]: any }): string
	return `sends "{clipped(tostring(args.text or ""))}" to {sent_to(args)} as you`
end

-- The whole of what sending does, for the question before it: where it
-- goes, and the message as it will read.
local function sent_in_full(args: { [string]: any }): string
	local lines = {
		`To **{core.text.literal(sent_to(args))}** ({core.text.literal(
			tostring(args.account or "")
		)}), as you`,
	}
	if args.thread then
		table.insert(lines, "in a thread")
	elseif args.reply_to then
		table.insert(lines, "as a reply")
	end
	table.insert(lines, "")
	for _, line in string.split(tostring(args.text or ""), "\n") do
		table.insert(lines, `> {line}`)
	end
	return table.concat(lines, "\n")
end

-- What reacting does, for the question before it: the emoji, the message
-- when it's among the room's latest, and where.
local function reacting(args: { [string]: any }): string
	local key = tostring(args.account or "")
	local room = tostring(args.room)
	if not backend.accounts[key] then
		return `reacts {args.emoji} to a message in {room} as you`
	end
	local what = "a message"
	local history = accounts.ask(key, "history", { room = room, limit = SOME })
	for _, said in if history then history.messages or {} else {} :: { any } do
		if said.event == args.event then
			what = `"{clipped(said.text)}"`
			break
		end
	end
	return `reacts {args.emoji} to {what} in {name_of(key, room)} as you`
end

-- Whether `chat-agents-send` names the room `args` go to. Other people
-- pick names too (a direct message has its person's), so a name counts
-- only when every account is connected and no other room has it; an id
-- always does.
local function allowed(args: { [string]: any }): boolean
	local wanted: { string } = {}
	for one in string.gmatch(greed.option.get("chat-agents-send") :: string, "[^,]+") do
		table.insert(wanted, core.text.trim(one))
	end
	local key, id = tostring(args.account), tostring(args.room)
	if #wanted == 0 or backend.accounts[key] == nil then
		return false
	elseif table.find(wanted, id) then
		return true
	end
	local name = name_of(key, id)
	if not backend.names_room(wanted, id, name) or not backend.all_ready() then
		return false
	end
	local same = 0
	for _, one in keys() do
		for _, room in rooms_of(one) do
			same += if backend.bare_name(room.name) == backend.bare_name(name) then 1 else 0
		end
	end
	return same == 1
end

return function(chat: any)
	chat.rooms.agents_may_send = allowed
	agent.group(
		"chat",
		"Your chat (Matrix and Mattermost): listing rooms, reading and searching them, and sending a message or reacting, which asks you"
	)

	agent.tool({
		name = "chat_rooms",
		group = "chat",
		description = "The user's chat rooms, channels and direct messages, every account: each one's "
			.. "account and room (for chat_read and chat_send), name, kind (room, direct, group, "
			.. "space, invite), how many messages are unread and mention the user, and when it was "
			.. "last active. Those with mentions or unread messages come first",
		input = object({
			query = { type = "string", description = "Only those whose names have these letters" },
		}),
		run = function(args)
			local query = string.lower(tostring(args.query or ""))
			local found: { { key: string, room: backend.Room } } = {}
			for _, key in keys() do
				for _, one in rooms_of(key) do
					if query == "" or string.find(string.lower(one.name), query, 1, true) then
						table.insert(found, { key = key, room = one })
					end
				end
			end
			table.sort(found, function(a, b): boolean
				return chat.ahead(a.room, b.room)
			end)
			local out: { any } = {}
			for _, one in found do
				table.insert(out, {
					account = one.key,
					room = one.room.id,
					name = one.room.name,
					kind = one.room.kind,
					unread = one.room.unread,
					mentions = one.room.mentions,
					active = if one.room.active then iso(one.room.active) else nil,
				})
			end
			return agent.untrusted(
				"the user's chat rooms",
				greed.json.encode(greed.json.array(out))
			)
		end,
	})

	agent.tool({
		name = "chat_read",
		group = "chat",
		description = "The latest messages of a chat room, newest first, by the account and room from "
			.. "chat_rooms or chat_search: who wrote each, when, its text, its event (to reply to it) "
			.. "and thread, and whether the user wrote it. Give `before` from an answer to read "
			.. "older ones. A link to a message, [like this](LINK), is `link` with its event right after. "
			.. "The room stays unread",
		input = object({
			account = { type = "string" },
			room = { type = "string" },
			limit = {
				type = "integer",
				description = `How many at most, {SOME} if left out, {MOST} at most`,
			},
			before = { type = "string", description = "The `before` an earlier answer gave" },
		}, { "account", "room" }),
		run = function(args)
			local key = account(args.account)
			local history, why = accounts.ask(key, "history", {
				room = tostring(args.room),
				before = args.before,
				limit = math.clamp(tonumber(args.limit) or SOME, 1, MOST),
			})
			if history == nil then
				error(why or "the room can't be read now", 0)
			end
			local out: { any } = {}
			for _, said in history.messages or {} :: { any } do
				table.insert(out, {
					event = said.event,
					from = said.sender.name,
					at = iso(said.at),
					text = said.text,
					thread = said.thread,
					mine = said.mine,
					reactions = if said.reactions and #said.reactions > 0
						then said.reactions
						else nil,
				})
			end
			return agent.untrusted(
				`messages in the chat room {name_of(key, tostring(args.room))}`,
				greed.json.encode({
					messages = greed.json.array(out),
					before = history.before,
					link = core.objects.link(
						`chat-message:{index.key(key, tostring(args.room), "")}`
					),
				})
			)
		end,
	})

	agent.tool({
		name = "chat_search",
		group = "chat",
		description = "Search the user's chat messages, every account, newest first: each one's "
			.. "account, room and room's name (for chat_read and chat_send), event, who wrote it, "
			.. "when, its text and `link`, for a link to it: [like this](LINK). The query is the "
			.. "chat search box's: words, from:, in:ROOM, date:2w.., is:mine, is:direct, - for not, OR",
		input = object({
			query = { type = "string", description = 'Like "deploy from:bea date:1w.."' },
			limit = { type = "integer", description = "How many at most, 50 if left out" },
		}, { "query" }),
		run = function(args)
			local limit = math.clamp(tonumber(args.limit) or 50, 1, MOST)
			local found, why = search.search(tostring(args.query))
			if found == nil then
				error(why or "the chat can't be searched now", 0)
			end
			local out: { any } = {}
			for i, one in found do
				if i > limit then
					break
				end
				table.insert(out, {
					account = one.account,
					room = one.room,
					room_name = one.room_name,
					event = one.item.event,
					from = one.item.sender.name,
					at = iso(one.item.at),
					text = one.item.text,
					link = core.objects.link(search.object(one).id),
				})
			end
			return agent.untrusted(
				`a search of the user's chat for "{args.query}"`,
				greed.json.encode(greed.json.array(out))
			)
		end,
	})

	agent.tool({
		name = "chat_send",
		group = "chat",
		kind = "edit",
		description = "Send a message as the user, to a room by the account and room from chat_rooms or "
			.. "chat_search, written as Markdown; `reply_to` (an event) answers a message, `thread` "
			.. "(its first message's event) writes in a thread. The user is asked every time, shown "
			.. "what goes where, except in rooms their chat-agents-send option names. Slash commands "
			.. "aren't sent",
		input = object({
			account = { type = "string" },
			room = { type = "string" },
			text = { type = "string" },
			reply_to = { type = "string" },
			thread = { type = "string" },
		}, { "account", "room", "text" }),
		danger = sending,
		preview = sent_in_full,
		allowed = allowed,
		run = function(args)
			local key = account(args.account)
			local text = tostring(args.text)
			if string.match(text, "^%s*/") then
				error("slash commands are the user's to run", 0)
			end
			local _, why = accounts.ask(key, "send", {
				room = tostring(args.room),
				text = text,
				reply_to = args.reply_to,
				thread = args.thread,
			})
			if why then
				error(why, 0)
			end
			return `sent to {name_of(key, tostring(args.room))}`
		end,
	})

	agent.tool({
		name = "chat_react",
		group = "chat",
		kind = "edit",
		description = "React to a message as the user, by the account and room from chat_rooms and "
			.. "the message's event from chat_read or chat_search, with an emoji (or a Mattermost "
			.. "emoji's name). It only adds: a reaction the user already gave stays. The user is "
			.. "asked every time, except in rooms their chat-agents-send option names",
		input = object({
			account = { type = "string" },
			room = { type = "string" },
			event = { type = "string" },
			emoji = { type = "string" },
		}, { "account", "room", "event", "emoji" }),
		danger = reacting,
		allowed = allowed,
		run = function(args)
			local key = account(args.account)
			local emoji = tostring(args.emoji or "")
			if emoji == "" then
				error("which emoji?", 0)
			end
			local _, why = accounts.ask(key, "react", {
				room = tostring(args.room),
				event = tostring(args.event),
				key = emoji,
				add = true,
			})
			if why then
				error(why, 0)
			end
			return `reacted {emoji} in {name_of(key, tostring(args.room))}`
		end,
	})
end
