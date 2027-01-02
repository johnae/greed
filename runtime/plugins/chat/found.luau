-- What a chat search finds, as a page to read from like the mail list: a row
-- a thread, with what started it and who wrote last, or a row a message
-- outside of any. `enter` opens the thread and `q` there comes back. Over it
-- are the searches kept, `M.searches`, which sit over the rooms too; the
-- first is the threads you take part in.

local greed = require("@greed")
local core = require("@core")
local backend = require("./backend")
local room = require("./room")
local search = require("./search")

local ui = core.ui

local M = {}

--- A search kept: `yours` leaves only threads you started or wrote in.
export type Saved = { name: string, query: string, yours: boolean? }

-- The threads you take part in.
local THREADS: Saved = { name = "Threads", query = "is:thread", yours = true }

--- The searches kept, over the rooms and the page. Set them in your config:
--- `require("@chat").found.searches = { { name = "Infra", query = "in:infra" } }`.
M.searches = { THREADS }

--- The most messages a search looks at.
M.MOST = 1000

--- A row: a thread, or a message in none, by where it is.
export type Row = {
	account: string,
	room: string,
	room_name: string,
	thread: string?,
	--- What started the thread, where it's known, else the newest found.
	about: backend.Item,
	--- The newest message found in it, and how many were.
	newest: backend.Item,
	count: number,
}

type Page = {
	buffer: greed.Buffer,
	view: core.UiView,
	saved: Saved,
	only: search.Only?,
	--- None yet while it's searching.
	rows: { Row }?,
	trouble: string?,
	--- What was in its place, to go back to.
	before: greed.Buffer?,
	--- How many times it searched, so a slow answer to an older one is left.
	asked: number,
}

local page: Page? = nil

local function thread_key(account: string, room_id: string, thread: string): string
	return `{account}|{room_id}|{thread}`
end

--- `found` (newest first) a row a thread, or a message in none.
function M.rows(found: { search.Found }): { Row }
	local rows: { Row } = {}
	local by: { [string]: Row } = {}
	-- A message others found answer is what started their thread.
	local answered: { [string]: boolean } = {}
	for _, one in found do
		if one.item.thread then
			answered[thread_key(one.account, one.room, one.item.thread)] = true
		end
	end
	for _, one in found do
		local item = one.item
		local event = item.event or ""
		local key = thread_key(one.account, one.room, item.thread or event)
		local row = by[key]
		if row then
			row.count += 1
			if item.thread == nil then
				row.about = item
			end
			continue
		end
		local made: Row = {
			account = one.account,
			room = one.room,
			room_name = one.room_name,
			thread = item.thread or (if answered[key] then event else nil),
			about = item,
			newest = item,
			count = 1,
		}
		by[key] = made
		table.insert(rows, made)
	end
	return rows
end

-- The messages that started `rows`' threads, as far as they're kept, by
-- `thread_key`.
local function started(rows: { Row }): { [string]: backend.Item }
	local asked: { string } = {}
	for _, row in rows do
		local thread = row.thread
		if thread and row.about.event ~= thread and not string.find(thread, '["\\\n]') then
			table.insert(asked, `event:"{thread}"`)
		end
	end
	local out: { [string]: backend.Item } = {}
	-- Not all at once: a query has its limits.
	for from = 1, #asked, 100 do
		local some = table.move(asked, from, math.min(from + 99, #asked), 1, {})
		local found: { search.Found } = search.search(table.concat(some, " OR "), nil, M.MOST) or {}
		for _, one in found do
			out[thread_key(one.account, one.room, one.item.event or "")] = one.item
		end
	end
	return out
end

-- The threads you wrote in, by `thread_key`.
local function written_in(): { [string]: boolean }
	local out: { [string]: boolean } = {}
	local found: { search.Found } = search.search("is:thread is:mine", nil, M.MOST) or {}
	for _, one in found do
		out[thread_key(one.account, one.room, one.item.thread or "")] = true
	end
	return out
end

--- What `saved` finds, in every account or in `only`, newest first; nil and
--- why. Waits.
function M.gather(saved: Saved, only: search.Only?): ({ Row }?, string?)
	local found, why = search.search(saved.query, only, M.MOST)
	if found == nil then
		return nil, why
	end
	local rows = M.rows(found)
	local first = started(rows)
	local mine = if saved.yours then written_in() else {}
	local out: { Row } = {}
	for _, row in rows do
		local key = thread_key(row.account, row.room, row.thread or "")
		row.about = first[key] or row.about
		if not saved.yours or mine[key] or (row.thread and row.about.mine) then
			table.insert(out, row)
		end
	end
	return out, nil
end

-- What `item` says, on one line.
local function line_of(item: backend.Item): string
	return core.text.clip((string.gsub(core.text.trim(item.text), "%s+", " ")), 200)
end

-- A row: what it's about, then who wrote last in it.
local function row_spans(row: Row): { core.UiSpan }
	local about, newest = row.about, row.newest
	local spans = {
		ui.span(" "),
		ui.span(about.sender.name, room.author_style(about.sender, about.mine)),
		ui.span(`  {line_of(about)}`),
	}
	if newest.event ~= about.event then
		table.insert(spans, ui.span(`  ↳ {newest.sender.name}: {line_of(newest)}`, "ui.meta"))
	end
	return spans
end

-- How many were found in it, its room and when, by the right edge.
local function row_meta(row: Row): { core.UiSpan }
	return {
		ui.span(if row.count > 1 then `({row.count})  ` else "", "ui.meta"),
		ui.span(`{row.room_name}  `, "function"),
		ui.span(room.when(row.newest.at), "ui.meta"),
	}
end

local function render(o: Page): core.UiNode
	local tabs: { core.UiTab } = {}
	for _, saved in M.searches do
		table.insert(tabs, {
			label = saved.name,
			current = saved == o.saved,
			press = function()
				M.show(saved, nil, greed.view())
			end,
		})
	end
	local parts: { core.UiNode } = { ui.tabs(tabs) }
	if not table.find(M.searches, o.saved) then
		table.insert(parts, ui.line({ ui.span(` {o.saved.query}`, "markup.heading") }))
	end
	table.insert(parts, ui.gap())
	local rows = o.rows
	if o.trouble then
		table.insert(parts, ui.text(` {o.trouble}`, "diagnostic.error"))
	elseif rows == nil then
		table.insert(parts, ui.text(" searching…", "ui.meta"))
	elseif #rows == 0 then
		local none = if o.saved.yours then "No threads of yours yet." else "Nothing found."
		table.insert(parts, ui.text(` {none}`, "ui.meta"))
	else
		table.insert(parts, ui.list(rows, row_spans, { meta = row_meta, cut = true }))
	end
	return ui.column(parts)
end

-- Searches again and draws what it finds.
local function refresh(o: Page)
	o.asked += 1
	local asked = o.asked
	local rows, why = M.gather(o.saved, o.only)
	if asked ~= o.asked or not o.buffer:valid() then
		return
	end
	local first = o.rows == nil
	o.rows, o.trouble = rows or {}, why
	o.view:redraw()
	if first then
		local line = o.view:line_of(function(value: any): boolean
			return value ~= nil
		end)
		for _, view in o.buffer:views() do
			view:set_cursor(if line then o.buffer:line_start(line) else 0)
		end
	end
end

local function new_page(saved: Saved): Page
	local buffer = greed.create_buffer("chat-found", "", { readonly = true })
	buffer:set_line_numbers(false)
	buffer:set_kept(true)
	local o: Page
	local view = ui.mount(buffer, function()
		return render(o)
	end, {}, {
		key = function(value: any): string
			return thread_key(value.account, value.room, value.thread or value.newest.event or "")
		end,
		keys = false,
		draw = false,
	})
	local made: Page = {
		buffer = buffer,
		view = view,
		saved = saved,
		only = nil,
		rows = nil,
		trouble = nil,
		before = nil,
		asked = 0,
	}
	o = made
	return o
end

--- Shows what `saved` finds, in every account or in `only`, in `window`.
function M.show(saved: Saved, only: search.Only?, window: greed.View)
	local target = room.window_for(window)
	if target ~= greed.view() then
		target:focus()
	end
	local known = page
	local o = if known and known.buffer:valid() then known else new_page(saved)
	page = o
	o.saved, o.only, o.rows, o.trouble = saved, only, nil, nil
	local here = target:buffer()
	if here ~= o.buffer then
		o.before = here
		target:show(o.buffer)
	end
	o.buffer:set_name(`chat · {saved.name}`)
	o.view:redraw()
	greed.spawn(refresh, o)
end

--- Asks what to search for in the search box, in every account or in
--- `only`, and shows what it finds in `window`.
function M.ask(window: greed.View, only: search.Only?)
	core.search_box.open({
		title = if only then "Search this room" else "Search chat",
		history = "chat",
		source = backend.source,
		on_submit = function(text: string)
			if core.text.trim(text) ~= "" then
				M.show({ name = text, query = text }, only, window)
			end
		end,
	})
end

-- The row under `view`'s cursor.
local function row_at(view: greed.View): Row?
	local o = page
	return if o and o.buffer == view:buffer() then o.view:value_at(view:cursor()) else nil
end

greed.command({
	name = "chat-search",
	doc = "Search your chat messages; in a room, that room's",
	run = function(ctx: greed.Context)
		local r = room.of(ctx.buffer)
		M.ask(ctx.view, if r then { account = r.account, room = r.room } else nil)
	end,
})

greed.command({
	name = "chat-threads",
	doc = "The chat threads you take part in, the latest first, and your other saved searches",
	run = function(ctx: greed.Context)
		-- Yours may have other searches before it, or not have it.
		local threads = THREADS
		for _, saved in M.searches do
			if saved.yours then
				threads = saved
				break
			end
		end
		M.show(threads, nil, ctx.view)
	end,
})

greed.command({
	name = "chat-found-open",
	doc = "In what a chat search found: open the thread or message under the cursor",
	run = function(ctx: greed.Context)
		local row, o = row_at(ctx.view), page
		if row == nil or o == nil then
			return
		end
		-- A thread of yours is read from its start, a search goes to what it
		-- found.
		local at = if o.saved.yours then nil else row.newest.event
		local opened = room.open(row.account, row.room, row.room_name, row.thread, ctx.view, at)
		opened.from = o.buffer
	end,
})

-- Shows the saved search `by` after the one shown.
local function step(by: number, window: greed.View)
	local o = page
	if o == nil or #M.searches == 0 then
		return
	end
	local at = table.find(M.searches, o.saved) or (if by > 0 then 0 else 1)
	M.show(M.searches[(at - 1 + by) % #M.searches + 1], nil, window)
end

greed.command({
	name = "chat-found-next",
	doc = "Show what the next saved chat search finds",
	run = function(ctx: greed.Context)
		step(1, ctx.view)
	end,
})

greed.command({
	name = "chat-found-previous",
	doc = "Show what the saved chat search before finds",
	run = function(ctx: greed.Context)
		step(-1, ctx.view)
	end,
})

greed.keymap.bind({ kind = "chat-found" }, {
	enter = "chat-found-open",
	["/"] = "chat-search",
	["alt-g"] = "chat-go",
	tab = "chat-found-next",
	["shift-tab"] = "chat-found-previous",
})
greed.keymap.bind({ layer = "leader" }, { ["M t"] = "chat-threads" })

core.back.provide("chat-found", function(view: greed.View): boolean
	local before = if page then page.before else nil
	if before == nil then
		return false
	end
	if before:valid() then
		view:show(before)
	else
		-- A room closed since.
		room.on_leave(view)
	end
	return true
end)

-- Back from a thread, it may have something new.
room.on_return = function(buffer: greed.Buffer)
	local o = page
	if o and o.buffer == buffer then
		greed.spawn(refresh, o)
	end
end

-- While it's shown, new messages come in too, a burst of them at once.
local waiting = false
backend.on_rooms(function()
	local o = page
	if waiting or o == nil or not o.buffer:valid() or #o.buffer:views() == 0 then
		return
	end
	waiting = true
	greed.spawn(function()
		greed.sleep(1000)
		waiting = false
		if o.buffer:valid() and o.rows then
			refresh(o)
		end
	end)
end)

core.actions.finder({
	name = "chat-found",
	find = function(view: greed.View): { core.Target }?
		local row = row_at(view)
		if row == nil then
			return nil
		end
		local place: room.Place = {
			account = row.account,
			room = row.room,
			name = row.room_name,
			thread = row.thread,
		}
		return { core.objects.target(room.message(place, row.newest)) }
	end,
})

core.items.provide("chat-found", function(view: greed.View): { number }
	local starts: { number } = {}
	local o = page
	if o and o.buffer == view:buffer() then
		o.view:each(function(line: number)
			table.insert(starts, o.buffer:line_start(line))
		end)
	end
	return starts
end)

core.outside.kind("chat-found", "chat messages the user searched for")
core.about.kind("chat-found", function(): string
	return if page
		then `What a search of the user's chat finds: {page.saved.query}`
		else "What a search of the user's chat finds"
end)

return M
