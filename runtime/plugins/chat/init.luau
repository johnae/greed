-- Chat: Matrix and Mattermost in Greed. In the chat session (`greed chat`)
-- a sidebar lists your rooms and channels, those with something unread
-- first, then each space (or team) with its rooms under it, and rooms open
-- beside it; `:chat` opens the same sidebar elsewhere, or with `chat-list`
-- a float of the tab, rooms opening in its place. `:chat-go` (`alt-g`)
-- goes to any room or person by name. A room shows its messages, kept up
-- to date, and a box under them where `enter` sends what's written (as Markdown)
-- and `alt-enter` starts a new line; `enter` on a space offers the rooms
-- it holds. `:chat-login` signs in to a server, by password or through the
-- browser; `:chat-logout` signs out. The services run as programs of their
-- own (backend.luau).

local greed = require("@greed")
local core = require("@core")
local picker = require("@picker")
local panes = require("@panes")
local statusline = require("@statusline")
local backend = require("@self/backend")
local accounts = require("@self/accounts")
local encryption = require("@self/encryption")
local alerts = require("@self/alerts")
local search = require("@self/search")
local found_page = require("@self/found")
local index = require("@self/index")
local join = require("@self/join")
local room = require("@self/room")
local members = require("@self/members")

local ui = core.ui

local M = {}

M.backend = backend
M.accounts = accounts
M.alerts = alerts
M.search = search
M.found = found_page
M.index = index
M.join = join
M.members = members

-- The list of rooms, while it's open.
type List = {
	buffer: greed.Buffer,
	view: core.UiView,
	--- Each account's rooms, by "service id".
	rooms: { [string]: { backend.Room } },
	--- What's wrong with each account's encryption, where something is.
	encryption: { [string]: string? },
	trouble: string?,
}

local list: List? = nil

-- Each account's rooms as last heard, by "service id": what the list
-- shows, and what a room's header and the unread count know of a room
-- whether the list is open or not.
local known_rooms: { [string]: { backend.Room } } = {}

--- A server as the list names it: its address without the scheme or a
--- slash at the end ("https://matrix.org/" is "matrix.org"), so it fits
--- a sidebar.
function M.host(server: string): string
	local bare = string.gsub(server, "^%a+://", "")
	return (string.gsub(bare, "/+$", ""))
end

--- A room's marker: what kind of room it is.
function M.marker(room: backend.Room): string
	if room.kind == "direct" then
		return "@"
	elseif room.kind == "group" then
		return "@@"
	elseif room.kind == "invite" then
		return "+"
	elseif room.kind == "space" then
		return "◆"
	end
	return "#"
end

--- Someone's presence as the Members panel's dot, for plain text: nothing
--- when it isn't known.
function M.presence(presence: string?): string
	if presence == nil then
		return ""
	end
	return " " .. string.gsub(members.dot(presence).text, " $", "")
end

--- Opens room `room` of account `key` in `window`.
function M.room(key: string, shown: backend.Room, window: greed.View?)
	room.open(key, shown.id, shown.name, nil, window)
end

--- Opens what `one` of account `key` is in `window`: a room, an invite to
--- answer, or a space's rooms to browse. May wait, so it runs in a
--- coroutine.
function M.enter(key: string, one: backend.Room, window: greed.View)
	if one.kind == "invite" then
		join.answer(key, one.id, one.name, window)
	elseif one.kind == "space" then
		join.browse(key, one.id, one.name, window)
	else
		M.room(key, one, window)
	end
end

--- Account `key`'s rooms, as last heard, or asked for the first time; nil
--- when they can't be. May wait.
function M.rooms_of(key: string): { backend.Room }?
	if known_rooms[key] == nil then
		known_rooms[key] = accounts.ask(key, "rooms")
	end
	return known_rooms[key]
end

--- Whether room `a` comes before `b` in lists: those with mentions, then
--- unread, then the most recently active, then by name.
function M.ahead(a: backend.Room, b: backend.Room): boolean
	if (a.mentions > 0) ~= (b.mentions > 0) then
		return a.mentions > 0
	end
	if (a.unread > 0) ~= (b.unread > 0) then
		return a.unread > 0
	end
	if (a.active or 0) ~= (b.active or 0) then
		return (a.active or 0) > (b.active or 0)
	end
	return a.name < b.name
end

--- The rooms to list, unread and recent first; spaces are `grouped`'s.
function M.sorted(rooms: { backend.Room }): { backend.Room }
	local out: { backend.Room } = {}
	for _, room in rooms do
		if room.kind ~= "space" then
			table.insert(out, room)
		end
	end
	table.sort(out, M.ahead)
	return out
end

--- A space (or team) with the rooms of yours in it, as the list shows it;
--- the first group, with no space, has the rooms in none.
export type Group = { space: backend.Room?, rooms: { backend.Room } }

--- `rooms` grouped by the space they're in: those in none first, then
--- each space by name, each group's rooms as `sorted` orders them.
function M.grouped(rooms: { backend.Room }): { Group }
	local spaces: { backend.Room } = {}
	local by: { [string]: Group } = {}
	for _, one in rooms do
		if one.kind == "space" then
			table.insert(spaces, one)
			by[one.id] = { space = one, rooms = {} }
		end
	end
	table.sort(spaces, function(a: backend.Room, b: backend.Room): boolean
		return a.name < b.name
	end)
	local loose: Group = { space = nil, rooms = {} }
	for _, one in M.sorted(rooms) do
		local group = if one.parent then by[one.parent] else nil
		table.insert((group or loose).rooms, one)
	end
	local out = { loose }
	for _, space in spaces do
		table.insert(out, by[space.id])
	end
	return out
end

-- A room as the list has it: its account, and whether it's under a space.
type Listed = { account: string, room: backend.Room, under: boolean }

-- A room's line in the list, its name indented under a space's; a direct
-- message's marker is the other person's presence, where it's known.
local function room_spans(listed: Listed): { core.UiSpan }
	local one = listed.room
	local strong = one.unread > 0 or one.kind == "space"
	local marker = if one.presence
		then members.dot(one.presence)
		else ui.span(M.marker(one) .. " ", "ui.meta")
	return {
		ui.span(if listed.under then "   " else " "),
		marker,
		ui.span(one.name, if strong then "keyword" else nil),
	}
end

-- Its mentions and unread messages, by the right edge.
local function room_counts(listed: Listed): { core.UiSpan }
	local one = listed.room
	return {
		ui.span(if one.mentions > 0 then `@{one.mentions} ` else "", "diagnostic.sign.warning"),
		ui.span(if one.unread > 0 then tostring(one.unread) else "", "function"),
	}
end

-- The sidebar's title, as the drawer has it.
local ROOMS = "Rooms"

-- The panel showing the list of rooms, if one does (set below).
local sidebar: () -> greed.View?

-- A line like a search box over the rooms, which opens chat-go.
local function jump_line(): core.UiNode
	local function go()
		greed.run("chat-go")
	end
	return ui.line({
		{ text = " ", press = go },
		{ text = " jump to…  ", style = "ui.chip", press = go },
		{ text = "  alt-g", style = "ui.faint", press = go },
	})
end

-- The saved searches, a line each over the rooms; `search` is its value.
local function search_lines(): core.UiNode
	local lines: { core.UiNode } = {}
	for _, saved in found_page.searches do
		local function press()
			found_page.show(saved, nil, greed.view())
		end
		local value = { search = saved }
		table.insert(
			lines,
			ui.line({
				{ text = " ≡ ", style = "ui.meta", value = value, press = press },
				{ text = saved.name, value = value, press = press },
			})
		)
	end
	return ui.column(lines)
end

local function render_list(o: List): core.UiNode
	local parts: { core.UiNode } = {}
	if o.trouble then
		table.insert(parts, ui.text(o.trouble, "diagnostic.error"))
	end
	local keys: { string } = {}
	for key in backend.accounts do
		table.insert(keys, key)
	end
	table.sort(keys)
	if #keys == 0 then
		table.insert(parts, ui.text("No accounts yet: :chat-login signs in.", "ui.meta"))
	end
	-- The accounts' count by the sidebar's title.
	local panel = sidebar()
	if panel then
		local n = #keys
		core.drawer.label(
			panel,
			ROOMS,
			if n > 0 then `{n} {if n == 1 then "account" else "accounts"}` else nil
		)
	end
	if #keys > 0 then
		table.insert(parts, jump_line())
		table.insert(parts, ui.gap())
		if #found_page.searches > 0 then
			table.insert(parts, search_lines())
			table.insert(parts, ui.gap())
		end
	end
	for _, key in keys do
		local account = backend.accounts[key]
		local state = account.state.state
		-- One line however long what went wrong is: the sidebar is narrow.
		local said = if state == "trouble"
			then `  {core.text.clip(account.state.why or "trouble", 28)}`
			elseif state == "syncing" then "  syncing…"
			else ""
		local where = account.name or M.host(account.server)
		table.insert(
			parts,
			ui.line({
				ui.span(" " .. string.upper(`{account.service} · {where}`), "ui.panel.title"),
				ui.span(said, if state == "trouble" then "diagnostic.error" else "ui.faint"),
			})
		)
		local unverified = o.encryption[key]
		if unverified then
			table.insert(parts, ui.text(unverified, "diagnostic.warning"))
		end
		local listed: { Listed } = {}
		local rooms: { backend.Room } = o.rooms[key] or {}
		for _, group in M.grouped(rooms) do
			local space = group.space
			if space then
				table.insert(listed, { account = key, room = space, under = false })
			end
			for _, one in group.rooms do
				table.insert(listed, { account = key, room = one, under = space ~= nil })
			end
		end
		table.insert(parts, ui.list(listed, room_spans, { meta = room_counts, cut = true }))
		table.insert(parts, ui.gap())
	end
	return ui.column(parts)
end

-- Fetches account `key`'s rooms into the list, and draws it again.
local function fetch_rooms(o: List, key: string)
	local service, id = backend.split(key)
	local rooms, why = backend.ask(service, "rooms", { account = id })
	local can = backend.can[service]
	if can and can.encryption then
		local state = backend.ask(service, "encryption.state", { account = id })
		o.encryption[key] = if state then encryption.trouble(state) else nil
	end
	if rooms then
		o.rooms[key] = rooms
		-- What a fetch before the account was ready said no longer holds.
		o.trouble = nil
	else
		o.trouble = why
	end
	if o.buffer:valid() then
		o.view:redraw()
	end
	-- The bar over a room shows what's unread in each.
	room.redraw()
	-- So does the header over each room.
	for _, buffer in greed.buffers() do
		if buffer:kind() == "chat-room" then
			core.header.refresh(buffer)
		end
	end
end

-- Accounts whose rooms a header is asking for.
local asking_rooms: { [string]: boolean } = {}

-- Asks for `account`'s rooms, for a room's header shown before the list
-- was, and sets the headers again with them.
local function learn_rooms(account: string)
	if asking_rooms[account] then
		return
	end
	asking_rooms[account] = true
	greed.spawn(function()
		local rooms = accounts.ask(account, "rooms")
		asking_rooms[account] = nil
		if rooms then
			known_rooms[account] = rooms
			for _, buffer in greed.buffers() do
				if buffer:kind() == "chat-room" then
					core.header.refresh(buffer)
				end
			end
		end
	end)
end

-- Room `room_id` of account `account` as last heard, if it was.
local function listed_room(account: string, room_id: string): backend.Room?
	if backend.accounts[account] == nil then
		return nil
	end
	local rooms = known_rooms[account]
	if rooms == nil then
		learn_rooms(account)
		return nil
	end
	for _, one in rooms do
		if one.id == room_id then
			return one
		end
	end
	return nil
end

-- A room pane's header: its marker and name, then its topic and whether
-- it's encrypted, as far as the list knows them. A thread's has what started
-- it, which stays there while its replies scroll.
core.header.kind("chat-room", function(view: greed.View): greed.StatusParts?
	local r = room.of(view:buffer())
	if r == nil then
		return nil
	end
	local found = listed_room(r.account, r.room)
	local left: { greed.StatusSegment } = {
		"  ", -- in line with the room's margin
		{
			text = `{if found then M.marker(found) else "#"} {r.name}`,
			style = "ui.pane.header.file",
		},
	}
	if r.thread then
		table.insert(left, "  thread")
		local first = room.first_of(r)
		if first then
			local style = room.author_style(first.sender, first.mine)
			table.insert(left, { text = `  {first.sender.name}`, style = style })
			table.insert(left, { text = `  {room.line_of(first, 300)}`, style = "ui.text" })
			return { left = left }
		end
	end
	local about: { string } = {}
	if found and found.topic and found.topic ~= "" then
		table.insert(about, core.text.clip((string.gsub(found.topic, "%s+", " ")), 60))
	end
	if found and found.encrypted then
		table.insert(about, "e2e")
	end
	if #about > 0 then
		table.insert(left, { text = "  " .. table.concat(about, " · "), style = "ui.meta" })
	end
	return { left = left }
end)

-- Puts `window`'s cursor in list `o` on room `left` (the one just left),
-- or else on the first room, rather than an account's name.
local function on_room(o: List, window: greed.View, left: { account: string, room: string }?)
	local line = o.view:line_of(function(value: any): boolean
		return value ~= nil
			and value.room ~= nil
			and (left == nil or (value.account == left.account and value.room.id == left.room))
	end) or o.view:line_of(function(value: any): boolean
		return value ~= nil and value.room ~= nil
	end)
	if line then
		window:set_cursor(o.buffer:line_start(line))
	end
end

-- Shows list `o` in `window`, in place of the room there, on that room.
local function show_list(o: List, window: greed.View)
	local left = room.of(window:buffer())
	window:show(o.buffer)
	on_room(o, window, left)
end

--- The tab's float showing chat (the list or a room), if there is one.
local function chat_float(): greed.View?
	for _, view in panes.floats.all() do
		local kind = view:buffer():kind()
		if kind == "chat" or kind == "chat-room" then
			return view
		end
	end
	return nil
end

-- A new list of rooms, filled as the services answer, its cursor put on
-- the first room in each view showing it by then.
local function new_list(): List
	local buffer = greed.create_buffer("chat", "", { readonly = true })
	buffer:set_line_numbers(false)
	local o: List
	local view = ui.mount(buffer, function()
		return render_list(o)
	end, {}, {
		key = function(value: any): string
			local saved: found_page.Saved? = value.search
			return if saved then `search {saved.name}` else `{value.account} {value.room.id}`
		end,
		draw = false,
	})
	local made: List =
		{ buffer = buffer, view = view, rooms = known_rooms, encryption = {}, trouble = nil }
	o = made
	list = o
	view:redraw()
	buffer:set_kept(true)
	greed.spawn(function()
		backend.start()
		for key in backend.accounts do
			fetch_rooms(o, key)
		end
		view:redraw()
		for _, shown in buffer:views() do
			if view:value_at(shown:cursor()) == nil then
				on_room(o, shown, nil)
			end
		end
	end)
	return o
end

--- The list of rooms in a float of the tab, which `alt-f` hides and shows
--- like the others; one there already comes to the front, showing the
--- list again where it showed a room.
function M.list()
	local shown = chat_float()
	if shown then
		panes.floats.focus(shown)
		-- The rooms, rather than the room it shows: the bar over a room
		-- has the ones opened.
		local o = list
		if shown:buffer():kind() == "chat-room" and o and o.buffer:valid() then
			show_list(o, shown)
		end
		return
	end
	local o = new_list()
	panes.floats.show(o.buffer, { title = "Chat", width = "70%", height = "80%" })
	-- The rooms may be there already, filled before it showed.
	local float = chat_float()
	if float then
		on_room(o, float, nil)
	end
end

sidebar = function(): greed.View?
	local o = list
	if o == nil or not o.buffer:valid() then
		return nil
	end
	for _, view in o.buffer:views() do
		if not view:is_pane() and not table.find(panes.floats.all(), view) then
			return view
		end
	end
	return nil
end

-- Opens the sidebar if it isn't open, without moving to it.
local function open_sidebar()
	if sidebar() then
		return
	end
	local o = if list and list.buffer:valid() then list else new_list()
	-- / searches messages here, so the drawer's filter stays out of it.
	local panel = core.drawer.panel(o.buffer, { title = ROOMS, focus = false, filter = false })
	on_room(o, panel, nil)
end

--- The list of rooms as a sidebar, a panel on the left, with the rooms
--- opening in the main view beside it; the one there already is focused.
--- It's the drawer's `chat` section, so it shares the drawer's column.
function M.sidebar()
	open_sidebar()
	local shown = sidebar()
	if shown then
		shown:focus()
	end
end

core.drawer.section("chat", { open = open_sidebar, view = sidebar })

greed.option.define({
	name = "chat-status",
	doc = "Whether the status line shows how many messages are unread in your rooms",
	default = false,
})

-- Unread messages in each account's rooms, by account key, for the status
-- line; counted while chat-status is on.
local unread: { [string]: number } = {}

local function ready(key: string): boolean
	local account = backend.accounts[key]
	return account ~= nil and account.state.state == "ready"
end

local function count_unread(key: string)
	local rooms = accounts.ask(key, "rooms")
	-- Logged out while it asked, it isn't counted.
	if rooms == nil or not ready(key) then
		unread[key] = nil
		return
	end
	known_rooms[key] = rooms
	local n = 0
	for _, one in rooms do
		n += one.unread or 0
	end
	unread[key] = n
end

-- Counts each ready account again, forgetting those gone or logged out.
local function count_all()
	for key in unread do
		if not ready(key) then
			unread[key] = nil
		end
	end
	for key in backend.accounts do
		if ready(key) then
			greed.spawn(function()
				count_unread(key)
			end)
		end
	end
end

local function status_on(): boolean
	return greed.option.get("chat-status") == true
end

greed.on("option.changed", function(event: greed.OptionChanged)
	if event.name == "chat-status" and event.value == true then
		count_all()
	end
end)

backend.on_rooms(function(key: string)
	if status_on() then
		greed.spawn(function()
			count_unread(key)
		end)
	end
end)

backend.on_accounts(function()
	if status_on() then
		count_all()
	end
end)

statusline.add("right", "chat", function()
	if not status_on() then
		return nil
	end
	local n = 0
	for _, count in unread do
		n += count
	end
	return if n > 0
		then { text = `chat {n}`, style = "ui.statusline.message", action = "chat" }
		else nil
end, "position")

backend.on_rooms(function(key: string)
	local o = list
	if o and o.buffer:valid() then
		greed.spawn(function()
			fetch_rooms(o, key)
		end)
	elseif known_rooms[key] then
		-- Without the list, what's known is kept up to date for the rest.
		learn_rooms(key)
	end
end)

-- The accounts that were ready when the list last heard, by key.
local was_ready: { [string]: boolean } = {}

-- An account that just became ready has its rooms fetched: asked before
-- it signed in, it had none to give, and a quiet one may not say its
-- rooms changed for minutes.
backend.on_accounts(function()
	local o = list
	local now_ready: { [string]: boolean } = {}
	for key, account in backend.accounts do
		now_ready[key] = account.state.state == "ready"
	end
	if o and o.buffer:valid() then
		for key, ready in now_ready do
			if ready and not was_ready[key] then
				greed.spawn(function()
					fetch_rooms(o, key)
				end)
			end
		end
		o.view:redraw()
	end
	was_ready = now_ready
end)

greed.command({
	name = "chat",
	doc = "Your rooms and channels, as the chat-list option says: a sidebar on the left, or a float of the tab",
	run = function()
		if greed.option.get("chat-list") == "float" and not backend.here() then
			M.list()
		else
			M.sidebar()
		end
	end,
})

greed.option.define({
	name = "chat-list",
	doc = 'Where :chat shows your rooms outside the chat session: "sidebar", a panel on the left, or "float"',
	default = "sidebar",
	choices = { "sidebar", "float" },
})

--- How a room reads in `:chat-go`: its marker, name, what's unread and,
--- with several accounts, whose it is.
function M.go_label(key: string, one: backend.Room, several: boolean): string
	local parts = { `{M.marker(one)} {one.name}{M.presence(one.presence)}` }
	if one.mentions > 0 then
		table.insert(parts, `@{one.mentions}`)
	elseif one.unread > 0 then
		table.insert(parts, tostring(one.unread))
	end
	if several then
		local account = backend.accounts[key]
		table.insert(parts, if account then account.name or account.id else key)
	end
	return table.concat(parts, " · ")
end

--- Every room of every account to go to, as `sorted` orders them across
--- accounts, then writing to someone new for each account that can find
--- people. Waits, so it runs in a coroutine.
function M.go_items(): { picker.Item }
	backend.start()
	local keys = accounts.keys()
	local several = #keys > 1
	local all: { backend.Room } = {}
	local whose: { [backend.Room]: string } = {}
	for _, key in keys do
		local found: { backend.Room } = M.rooms_of(key) or {}
		for _, one in found do
			whose[one] = key
			table.insert(all, one)
		end
	end
	local items: { picker.Item } = {}
	for _, one in M.sorted(all) do
		local key = whose[one]
		table.insert(
			items,
			{ label = M.go_label(key, one, several), value = { account = key, room = one } }
		)
	end
	for _, key in accounts.keys("people") do
		local label = if several then `Write to someone… · {key}` else "Write to someone…"
		table.insert(items, { label = label, value = { account = key } })
	end
	return items
end

-- Opens what `chosen` of `go_items` is in `window`: a room, an invite to
-- answer, a space to browse, or someone to write to.
local function go_to(chosen: picker.Item, window: greed.View)
	local value = chosen.value
	local one: backend.Room? = value.room
	if one == nil then
		join.direct(value.account, window)
	else
		M.enter(value.account, one, window)
	end
end

-- A new pane on the `side` of `window`, or of the tab's pane when
-- `window` isn't one (the sidebar), for something to open in.
local function split_of(window: greed.View, side: "right" | "down"): greed.View
	local pane = if window:is_pane() then window else greed.tab.current().active
	return pane:split(side)
end

greed.command({
	name = "chat-go",
	doc = "Go to a room, channel or person by name, those with something unread first, or write to someone new; alt-enter or ctrl-v opens it beside, ctrl-s below",
	run = function(ctx)
		local window = ctx.view
		greed.spawn(function()
			local items = M.go_items()
			if #items == 0 then
				greed.echo("no chat accounts: :chat-login signs in")
				return
			end
			-- Each in its own coroutine: opening one can wait on the owner.
			local function beside(_items: { picker.Item }, current: picker.Item?)
				if current then
					greed.spawn(go_to, current, split_of(window, "right"))
				end
			end
			picker.pick("Go to", items, function(chosen)
				greed.spawn(go_to, chosen, window)
			end, {
				keys = {
					["alt-enter"] = beside,
					["ctrl-v"] = beside,
					["ctrl-s"] = function(_items, current)
						if current then
							greed.spawn(go_to, current, split_of(window, "down"))
						end
					end,
				},
			})
		end)
	end,
})

greed.command({
	name = "chat-sidebar",
	doc = "Your rooms and channels as a sidebar on the left, rooms opening beside it",
	run = function()
		M.sidebar()
	end,
})

greed.command({
	name = "chat-session",
	doc = "Go to the chat session, starting it if it isn't running",
	run = function()
		greed.session.switch({ name = backend.SESSION })
	end,
})

greed.command({
	name = "chat-open",
	doc = "In the list of rooms: open the room or saved search under the cursor, answer its invite, or offer a space's rooms",
	run = function(ctx)
		local o = list
		if o == nil or o.buffer ~= ctx.buffer then
			return
		end
		local value = o.view:value_at(ctx.view:cursor())
		if value and value.search then
			found_page.show(value.search, nil, ctx.view)
		elseif value then
			greed.spawn(M.enter, value.account, value.room, ctx.view)
		end
	end,
})

greed.command({
	name = "chat-leave",
	doc = "Leave the room under the cursor in the list, or the room you're in, after asking",
	run = function(ctx)
		local o = list
		local r = room.of(ctx.buffer)
		if r then
			greed.spawn(join.leave, r.account, r.room, r.name, function()
				room.on_leave(ctx.view)
			end)
		elseif o and o.buffer == ctx.buffer then
			local value = o.view:value_at(ctx.view:cursor())
			if value and value.room then
				greed.spawn(join.leave, value.account, value.room.id, value.room.name)
			end
		end
	end,
})

-- Asks for each of `fields`: their values by name, or nil if cancelled.
local function ask_fields(fields: { any }, why: string?): { [string]: string }?
	if why then
		greed.echo(why)
	end
	local values: { [string]: string } = {}
	for _, field in fields do
		local answer = core.prompt.ask(field.label, nil, { secret = field.secret == true })
		if answer == nil then
			return nil
		end
		values[field.name] = answer
	end
	return values
end

-- Sign-ins whose browser may come back by themselves, or whose link may
-- come through `greed link`, by login id.
local waiting: { [string]: string } = {}

-- Goes through a sign-in's steps from `step` until it's done or given up.
local function follow(service: string, login: string, first: any)
	local step = first
	while step do
		local kind = step.step
		local answer: any = nil
		if kind == "ask" then
			local values = ask_fields(step.fields, step.why)
			if values == nil then
				backend.ask(service, "login.cancel", { login = login })
				return
			end
			answer = values
		elseif kind == "open" then
			-- Where no browser opens, as in a session on another machine, the
			-- link goes to your clipboard to open in yours.
			local opened = core.file.open_web(step.url)
			if not opened then
				greed.clipboard.set(step.url)
			end
			local where = if opened
				then "Signing in in the browser. If it doesn't come back by itself,"
				else "No browser here, so the sign-in link is copied: open it in yours, then"
			local link = core.prompt.ask(`{where} paste {step.paste or "the link it ends on"}`)
			if link == nil or link == "" then
				-- It may come back by itself (`login.step`) or through
				-- `greed link`.
				return
			end
			if waiting[login] == nil then
				-- The link came another way meanwhile.
				return
			end
			waiting[login] = nil
			answer = { link = link }
		elseif kind == "code" then
			greed.echo(`Go to {step.url} and enter {step.code}`)
			return
		elseif kind == "done" then
			-- The owner took the account in and kept its secret.
			greed.echo(`signed in as {step.account.name or step.account.id}`)
			return
		elseif kind == "failed" then
			greed.echo(`chat: {step.why}`)
			return
		else
			greed.echo(`chat: this sign-in needs {kind}, which isn't here yet`)
			return
		end
		local next_step, why =
			backend.ask(service, "login.answer", { login = login, values = answer })
		if next_step == nil then
			greed.echo(`chat: {why}`)
			return
		end
		step = next_step
	end
end

backend.on_step(function(login: string, step: any)
	local service = waiting[login]
	if service then
		waiting[login] = nil
		greed.spawn(function()
			follow(service, login, step)
		end)
	end
end)

--- Hands `link`, the one a browser sign-in ended on, to the sign-in
--- waiting for it: a `mattermost:` link to Mattermost's, one of Greed's own
--- (`io.github.johnae:`, as OAuth may end on) to Matrix's, any other to the
--- first waiting. Whether one took it.
function M.link(link: string): boolean
	local wanted = if string.match(link, "^mattermost:")
		then "mattermost"
		elseif string.match(link, "^io%.github%.johnae:") then "matrix"
		else nil
	for login, service in waiting do
		if wanted == nil or service == wanted then
			waiting[login] = nil
			greed.spawn(function()
				local values = { link = link }
				local step, why =
					backend.ask(service, "login.answer", { login = login, values = values })
				if step then
					follow(service, login, step)
				else
					greed.echo(`chat: {why}`)
				end
			end)
			return true
		end
	end
	return false
end

greed.command({
	name = "chat-link",
	doc = "Finish signing in with the link the browser ended on (what `greed link` hands over)",
	args = { { name = "link", doc = "the link", type = "string" } },
	run = function(ctx)
		-- A sign-in started in another session waits there.
		if not M.link(ctx.values.link) then
			local _, why = backend.pass_link(ctx.values.link)
			greed.echo(if why then `chat: {why}` else "passed on to the sign-in waiting for it")
		end
	end,
})

backend.on_link(function(link: string)
	M.link(link)
end)

-- A mattermost: link, or one of Greed's own, opened in Greed as a sign-in
-- in the browser ends on, finishes signing in.
for _, scheme in { "mattermost", "io.github.johnae" } do
	core.file.link_scheme(scheme, function(uri: string)
		if not M.link(uri) then
			greed.echo("no sign-in is waiting for that link")
		end
	end)
end

greed.command({
	name = "chat-login",
	doc = "Sign in to a Matrix or Mattermost server",
	run = function()
		local items = {}
		for _, service in backend.SERVICES do
			table.insert(items, { label = service, value = service })
		end
		picker.pick("Sign in to", items, function(chosen)
			local service: string = chosen.value
			greed.spawn(function()
				local server = core.prompt.ask(`The {service} server, like example.org`)
				if server == nil or server == "" then
					return
				end
				local methods, why = backend.ask(service, "login.methods", { server = server })
				if methods == nil then
					greed.echo(`chat: {why}`)
					return
				end
				local offered = {}
				for _, method in methods do
					local label = if method.kind == "password"
						then "Password"
						elseif method.kind == "browser" then `In the browser: {method.name}`
						else method.kind
					table.insert(offered, { label = label, value = method })
				end
				picker.pick("Sign in with", offered, function(how)
					greed.spawn(function()
						local started, trouble = backend.ask(
							service,
							"login.start",
							{ server = server, method = how.value }
						)
						if started == nil then
							greed.echo(`chat: {trouble}`)
							return
						end
						waiting[started.login] = service
						follow(service, started.login, started.step)
					end)
				end)
			end)
		end)
	end,
})

greed.command({
	name = "chat-logout",
	doc = "Sign out of a chat account, and forget it",
	run = function()
		local items = {}
		for key, account in backend.accounts do
			table.insert(
				items,
				{ label = `{account.name or account.id} ({account.service})`, value = key }
			)
		end
		picker.pick("Sign out of", items, function(chosen)
			greed.spawn(function()
				local why = backend.logout(chosen.value)
				greed.echo(if why then `chat: {why}` else "signed out")
			end)
		end)
	end,
})

greed.keymap.bind({ kind = "chat" }, {
	enter = "chat-open",
	["/"] = "chat-search",
	["+"] = "chat-join",
	["-"] = "chat-leave",
	["alt-g"] = "chat-go",
})

greed.command({
	name = "chat-members",
	doc = "Shows or hides the Members panel of the room you're in: who's in it, online first, and what's pinned",
	run = function()
		members.toggle(greed.view())
	end,
})

greed.keymap.bind({ kind = "chat-room" }, { ["alt-g"] = "chat-go", ["alt-m"] = "chat-members" })
greed.keymap.bind({ layer = "leader" }, {
	["M g"] = "chat-go",
	["M s"] = "chat",
	["M w"] = "chat-write",
	["M j"] = "chat-join",
	["M /"] = "chat-search",
})
core.back.provide("chat", "chat-close")

-- The chat session opens on the list, and keeps the accounts connected.
greed.on("editor.started", function()
	if backend.here() then
		M.sidebar()
	end
end)

core.about.kind("chat", function(): string
	return "Greed's chat: the list of the user's Matrix and Mattermost rooms"
end)

--- The room view (room.luau).
M.rooms = room
M.apply = room.apply
M.runs_on = room.runs_on

-- What's unread in a room, for the bar over a room, as the list knows it.
room.unread = function(account: string, room_id: string): number
	local one = listed_room(account, room_id)
	return if one then one.unread else 0
end

-- Leaving a room goes back to the list, on that room: to the sidebar,
-- the room staying beside it, or else the list in its place.
room.on_leave = function(view: greed.View)
	local left = room.of(view:buffer())
	local o = list
	if o == nil or not o.buffer:valid() or view:buffer() == o.buffer then
		return
	end
	local panel = sidebar()
	if panel then
		panel:focus()
		on_room(o, panel, left)
	else
		show_list(o, view)
	end
end

-- A room asked for from the sidebar opens in the main view beside it.
room.window_for = function(view: greed.View): greed.View
	return if view == sidebar() then greed.tab.current().active else view
end

--- The room under `at` in the list of rooms, when `buffer` is it: its
--- account and the room.
function M.listed_at(buffer: greed.Buffer, at: number): { account: string, room: backend.Room }?
	local o = list
	local value = if o and o.buffer == buffer then o.view:value_at(at) else nil
	return if value and value.room then value else nil
end

--- Where room `room_id` of an account, or a message in it, opens
--- (objects.luau).
M.locate = require("@self/objects")(M)

-- Agents' tools for chat, while there are agents (tools.luau).
local function offer_tools()
	require("@self/tools")(M)
end

if table.find(greed.plugin.list(), "agent") then
	offer_tools()
end
greed.on("plugin.loaded", function(event: greed.PluginLoaded)
	if event.name == "agent" then
		offer_tools()
	end
end)

return M
