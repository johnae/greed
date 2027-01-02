local test = require("@greed/test")
local greed = require("@greed")
local core = require("@core")
local chat = require("@chat")

local backend = chat.backend

-- A Matrix service with one account and two rooms; what it was asked to
-- send goes in `sent`. Gives the way to send its notifications.
-- What the fake service was asked, other than rooms: {method, params}.
local asked: { { method: string, params: any } } = {}
-- When set, the fake service can't say who's in a room.
local members_down = false

local function fake(sent: { any }?): (method: string, params: any) -> ()
	table.clear(asked)
	backend.reset()
	local items = {
		{
			id = "d",
			kind = "day",
			at = 1792660000000,
			sender = { id = "", name = "" },
			text = "",
			replies = 0,
			reactions = {},
			edited = false,
			mine = false,
		},
		{
			id = "c1",
			kind = "change",
			at = 1792660000000,
			sender = { id = "@bea:x", name = "Bea" },
			text = "Bea joined",
			replies = 0,
			reactions = {},
			edited = false,
			mine = false,
		},
		{
			id = "c2",
			kind = "change",
			at = 1792660000000,
			sender = { id = "@bea:x", name = "Bea" },
			text = "Bea named the room",
			replies = 0,
			reactions = {},
			edited = false,
			mine = false,
		},
		{
			id = "1",
			event = "$1",
			kind = "message",
			at = 1792660000000,
			sender = { id = "@bea:x", name = "Bea" },
			text = "lunch at noon?",
			replies = 0,
			reactions = { { key = "👍", count = 2, mine = true } },
			edited = false,
			mine = false,
		},
		{
			id = "3",
			event = "$3",
			kind = "message",
			at = 1792660030000,
			sender = { id = "@anna:x", name = "Anna" },
			text = "noon is fine",
			replies = 2,
			reactions = {},
			edited = false,
			mine = true,
		},
	}
	local notify = backend.use("matrix", {
		rooms = function(): any
			return {
				{
					id = "!quiet:x",
					account = "@anna:x",
					name = "Quiet",
					kind = "room",
					unread = 0,
					mentions = 0,
					favourite = false,
					muted = false,
					encrypted = false,
					active = 1,
				},
				{
					id = "!plans:x",
					account = "@anna:x",
					name = "Plans",
					topic = "What we plan,\n  and when",
					kind = "room",
					unread = 3,
					mentions = 1,
					favourite = false,
					muted = false,
					encrypted = true,
					active = 2,
				},
				{
					id = "!crew:x",
					account = "@anna:x",
					name = "Crew",
					kind = "space",
					unread = 0,
					mentions = 0,
					favourite = false,
					muted = false,
					encrypted = false,
					active = 0,
				},
			}
		end,
		timeline = function(params: any): any
			table.insert(asked, { method = "timeline", params = params })
			return { items = items }
		end,
		send = function(params: any)
			if sent then
				table.insert(sent, params)
			end
			return nil
		end,
		["react"] = function(params: any)
			table.insert(asked, { method = "react", params = params })
			return nil
		end,
		["edit"] = function(params: any)
			table.insert(asked, { method = "edit", params = params })
			return nil
		end,
		["redact"] = function(params: any)
			table.insert(asked, { method = "redact", params = params })
			return nil
		end,
		["read"] = function(params: any)
			table.insert(asked, { method = "read", params = params })
			return nil
		end,
		["typing"] = function(params: any)
			table.insert(asked, { method = "typing", params = params })
			return nil
		end,
		vote = function(params: any)
			table.insert(asked, { method = "vote", params = params })
			return nil
		end,
		preview = function(params: any): any
			table.insert(asked, { method = "preview", params = params })
			return { url = params.url, title = "Plots of land" }
		end,
		["timeline.close"] = function()
			return nil
		end,
		members = function(params: any): any
			table.insert(asked, { method = "members", params = params })
			if members_down then
				return nil, "server down"
			end
			return {
				members = {
					{ id = "@anna:x", name = "Anna", presence = "online", me = true },
					{ id = "@bea:x", name = "Bea", presence = "away", role = "admin", me = false },
					{ id = "@carl:x", name = "Carl", presence = "offline", me = false },
				},
				total = 5,
				pinned = { { event = "$1", text = "lunch at noon?\nand more" } },
			}
		end,
	}, { "members" })
	notify("account.changed", {
		id = "@anna:x",
		server = "https://x",
		name = "Anna",
		state = { state = "ready" },
	})
	return notify
end

test(
	"the list shows each account's rooms, those with mentions and unread first, then spaces",
	function(t)
		fake()
		t:buffer("|x")
		t:run("chat")
		t:wait(50)
		local text = greed.view():buffer():text()
		assert(string.find(text, "MATRIX · ANNA", 1, true), text)
		local plans = string.find(text, "Plans", 1, true)
		local quiet = string.find(text, "Quiet", 1, true)
		assert(plans and quiet and plans < quiet, text)
		local crew = string.find(text, "◆ Crew", 1, true)
		assert(crew and crew > quiet, "spaces come after the rooms in none: " .. text)
		assert(string.find(text, " # Plans +@1 3\n"), "counts by the edge: " .. text)
	end
)

test("enter opens a room: its messages, kept up to date, and a box that sends", function(t)
	local sent = {}
	local notify = fake(sent)
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	assert(greed.view():buffer():kind() == "chat")
	t:keys("enter")
	t:wait(50)
	local room = greed.view():buffer()
	assert(room:kind() == "chat-room", room:kind())
	local text = room:text()
	assert(string.find(text, "Bea", 1, true), text)
	assert(string.find(text, "lunch at noon?", 1, true), text)
	assert(
		string.find(text, "\n%d%d:%d%d  Bea joined · Bea named the room\n"),
		"changes in a row on one line: " .. text
	)
	-- The day has its year once that year is over.
	assert(string.find(text, "─ 22 Oct[ 0-9]* ─"), "a rule over the day: " .. text)
	assert(string.find(text, "👍 2", 1, true), "its reactions: " .. text)
	local chip = nil
	for _, mark in room:decorations("chat") do
		if mark.style == "ui.chip.active" then
			chip = mark
		end
	end
	assert(
		chip and string.sub(text, chip.from + 1, chip.to) == " 👍 2 ",
		"yours is a raised chip"
	)
	local replies = false
	for _, mark in room:decorations("chat") do
		replies = replies
			or (
				mark.style == "ui.chip"
				and string.sub(text, mark.from + 1, mark.to) == " ↳ 2 replies "
			)
	end
	assert(replies, "the replies are a chip too")
	local function placeholder(): boolean
		for _, mark in room:decorations("chat-card") do
			if mark.text == "Message Plans…" then
				return true
			end
		end
		return false
	end
	assert(placeholder(), "an empty box says where it goes")

	notify("timeline.changed", {
		account = "@anna:x",
		room = "!plans:x",
		changes = {
			{
				op = "insert",
				at = 2,
				item = {
					id = "2",
					event = "$2",
					kind = "message",
					at = 1792660060000,
					sender = { id = "@bea:x", name = "Bea" },
					text = "or one?",
					replies = 0,
					reactions = {},
					edited = false,
					mine = false,
				},
			},
		},
	})
	t:wait(50)
	text = room:text()
	assert(string.find(text, "or one?", 1, true), "a new message shows: " .. text)

	t:keys("i")
	t:type("noon works")
	assert(not placeholder(), "gone once you write")
	t:keys("enter")
	t:wait(50)
	assert(#sent == 1 and sent[1].text == "noon works", "it was sent")
	assert(sent[1].room == "!plans:x" and sent[1].account == "@anna:x")
	assert(not string.find(room:text(), "noon works", 1, true), "the box is empty again")
end)

test("a timeline two views have open closes with the last of them", function()
	local closed = 0
	backend.reset()
	backend.use("matrix", {
		timeline = function(): any
			return { items = {} }
		end,
		["timeline.close"] = function()
			closed += 1
			return nil
		end,
	})
	assert(backend.open_timeline("matrix @anna:x", "!plans:x", nil))
	assert(backend.open_timeline("matrix @anna:x", "!plans:x", nil))
	assert(backend.open_timeline("matrix @anna:x", "!plans:x", "$1"))
	backend.close_timeline("matrix @anna:x", "!plans:x", nil)
	assert(closed == 0, "one still shows it")
	backend.close_timeline("matrix @anna:x", "!plans:x", nil)
	assert(closed == 1)
	backend.close_timeline("matrix @anna:x", "!plans:x", "$1")
	assert(closed == 2, "a thread is its own")
end)

test("changes apply as the protocol says", function()
	local items: { any } = { { id = "a" }, { id = "b" }, { id = "c" } }
	chat.apply(items, {
		{ op = "set", at = 1, item = { id = "B" } },
		{ op = "remove", at = 0 },
		{ op = "insert", at = 0, item = { id = "z" } },
		{ op = "truncate", len = 2 },
	})
	assert(#items == 2 and items[1].id == "z" and items[2].id == "B", greed.json.encode(items))
	chat.apply(items, { { op = "reset", items = { { id = "x" } } } })
	assert(#items == 1 and items[1].id == "x")
	chat.apply(items, { { op = "clear" } })
	assert(#items == 0)
end)

test("an account ready before its sign-in's answer stays ready", function(t)
	backend.reset()
	local notify: any = nil
	notify = backend.use("matrix", {
		["login.methods"] = function()
			return { { kind = "password" } }
		end,
		["login.start"] = function()
			return {
				login = "l1",
				step = {
					step = "ask",
					fields = { { name = "user", label = "Username", secret = false } },
				},
			}
		end,
		["login.answer"] = function()
			-- Its sync is running already as the answer goes out.
			notify(
				"account.changed",
				{ id = "@anna:x", server = "https://x", state = { state = "ready" } }
			)
			return {
				step = "done",
				account = { id = "@anna:x", server = "https://x", state = { state = "syncing" } },
				secret = "the tokens",
			}
		end,
	})
	t:buffer("|x")
	t:run("chat-login")
	t:keys("enter")
	t:type("x.org")
	t:keys("enter")
	t:keys("enter")
	t:type("anna")
	t:keys("enter")
	t:wait(100)
	local account = assert(backend.accounts["matrix @anna:x"], "the account is there")
	assert(account.state.state == "ready", account.state.state)
end)

test("signing in with a password asks for each field, then keeps the account", function(t)
	backend.reset()
	local answered: any = nil
	backend.use("matrix", {
		["login.methods"] = function()
			return { { kind = "password" } }
		end,
		["login.start"] = function()
			return {
				login = "l1",
				step = {
					step = "ask",
					fields = {
						{ name = "user", label = "Username", secret = false },
						{ name = "password", label = "Password", secret = true },
					},
				},
			}
		end,
		["login.answer"] = function(params: any)
			answered = params
			return {
				step = "done",
				account = { id = "@anna:x", server = "https://x", state = { state = "syncing" } },
				secret = "the tokens",
			}
		end,
	})
	t:buffer("|x")
	t:run("chat-login")
	t:keys("enter") -- matrix, the first
	t:type("x.org")
	t:keys("enter")
	t:keys("enter") -- password, the only way
	t:type("anna")
	t:keys("enter")
	t:type("pw")
	t:keys("enter")
	t:wait(100)
	assert(answered and answered.values.user == "anna" and answered.values.password == "pw")
	assert(backend.accounts["matrix @anna:x"], "the account is there")
	local kept
	greed.spawn(function()
		kept = greed.secrets.get("chat-matrix")
	end)
	t:wait(100)
	assert(kept and string.find(kept, "the tokens", 1, true), tostring(kept))
end)

test("the real services start, agree on the protocol, and answer", function(t)
	backend.reset()
	for _, service in backend.SERVICES do
		local program = backend.program(service)
		if not string.find(program, "/", 1, true) then
			-- Not built beside this greed; nothing to try.
			continue
		end
		local accounts, why
		greed.spawn(function()
			accounts, why = backend.ask(service, "accounts", {})
		end)
		t:wait_for(function(): boolean
			return accounts ~= nil or why ~= nil
		end, 5000)
		assert(accounts and #accounts == 0, `{service}: {why}`)
	end
	backend.reset()
end)

test("messages are Markdown; a quote or list that would run on gets a blank line", function(t)
	assert(chat.runs_on("plans:\n- tomatoes"))
	assert(chat.runs_on("> remember the gloves"))
	assert(chat.runs_on("1. first"))
	assert(not chat.runs_on("just **words**"))
	assert(not chat.runs_on("```\ncode\n```"), "closed code doesn't run on")
	fake()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("enter")
	t:wait(50)
	local room = greed.view():buffer()
	assert(room:language() == "markdown", room:language())
end)

-- Opens the fake's Plans room, with the cursor on the message `event`.
local function on_message(t: any, event: string): greed.Buffer
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("enter")
	t:wait(50)
	local buffer = greed.view():buffer()
	local r = chat.rooms.of(buffer)
	assert(r, "a room is open")
	local line = r.view:line_of(function(value: any): boolean
		return value ~= nil and value.item.event == event
	end)
	assert(line, `no message {event}`)
	greed.view():set_cursor(buffer:line_start(line :: number))
	return buffer
end

-- The calls the fake service had of `method`.
local function calls(method: string): { any }
	local out = {}
	for _, call in asked do
		if call.method == method then
			table.insert(out, call.params)
		end
	end
	return out
end

test("a room open where nobody's attached isn't marked read, until someone is", function(t)
	local notify = fake()
	local rooms = chat.rooms :: any
	local attached = rooms.attached
	rooms.attached = function()
		return false
	end
	local changed = { account = "@anna:x", room = "!plans:x", changes = {} }
	local ok, err = pcall(function()
		on_message(t, "$1")
		notify("timeline.changed", changed)
		t:wait(50)
		assert(#calls("read") == 0, "nobody to read it")
		assert(not chat.rooms.shown("@anna:x", "!plans:x"), "shown to nobody")
	end)
	rooms.attached = attached
	assert(ok, tostring(err))
	t:wait(2100)
	notify("timeline.changed", changed)
	t:wait(50)
	assert(#calls("read") == 1, "read once someone's there")
end)

test("a room is marked read as it opens, and says who's writing", function(t)
	local notify = fake()
	on_message(t, "$1")
	t:wait(50)
	assert(#calls("read") == 1 and calls("read")[1].room == "!plans:x", "marked read")
	notify("typing.changed", { account = "@anna:x", room = "!plans:x", who = { "Bea" } })
	t:wait(50)
	local text = greed.view():buffer():text()
	assert(string.find(text, "Bea is writing…", 1, true), text)
	assert(string.find(text, "2 replies", 1, true), "how many replies a thread has: " .. text)
end)

test("alt-k reacts with an emoji picked", function(t)
	fake()
	on_message(t, "$1")
	t:keys("alt-k")
	t:keys("enter") -- 👍, the first
	t:wait(50)
	local reacted = calls("react")
	assert(
		#reacted == 1 and reacted[1].event == "$1" and reacted[1].key == "👍",
		greed.json.encode(asked)
	)
end)

test("a room's box is a card, and the line under it says what enter does now", function(t)
	fake()
	on_message(t, "$1")
	local drawn = table.concat(t:draw(120, 30), "\n")
	assert(string.find(drawn, "▎ enter sends", 1, true), drawn)
	t:keys("alt-r")
	drawn = table.concat(t:draw(120, 30), "\n")
	assert(string.find(drawn, "▎ answering ", 1, true), drawn)
end)

test("alt-e puts your message in the box; enter sends the change", function(t)
	fake()
	on_message(t, "$3")
	t:keys("alt-e")
	local drawn = table.concat(t:draw(80, 30), "\n")
	assert(string.find(drawn, "▎ changing your message", 1, true), drawn)
	t:keys("i")
	t:type(", or one")
	t:keys("enter")
	t:wait(50)
	local edits = calls("edit")
	assert(#edits == 1 and edits[1].event == "$3", greed.json.encode(asked))
	assert(edits[1].text == "noon is fine, or one", edits[1].text)
end)

test("alt-e on someone else's message changes nothing", function(t)
	fake()
	on_message(t, "$1")
	t:keys("alt-e")
	t:wait(50)
	local messages = t:messages()
	assert(string.find(messages[#messages], "only your own", 1, true), messages[#messages])
end)

test("alt-d deletes after asking; anything but y keeps it", function(t)
	fake()
	on_message(t, "$3")
	t:keys("alt-d")
	t:keys("n")
	t:wait(50)
	assert(#calls("redact") == 0, "kept")
	t:keys("alt-d")
	t:keys("y")
	t:wait(50)
	local deleted = calls("redact")
	assert(#deleted == 1 and deleted[1].event == "$3", greed.json.encode(asked))
end)

test("alt-t opens the thread; what's sent there goes in it; q goes back", function(t)
	local sent = {}
	fake(sent)
	local room = on_message(t, "$3")
	t:keys("alt-t")
	t:wait(50)
	local thread = greed.view():buffer()
	assert(thread:id() ~= room:id(), "the thread is a view of its own")
	local opened = calls("timeline")
	assert(opened[#opened].thread == "$3", greed.json.encode(opened))
	local drawn = table.concat(t:draw(120, 30), "\n")
	assert(string.find(drawn, "▎ in the thread", 1, true), drawn)
	t:keys("i")
	t:type("sure")
	t:keys("enter")
	t:wait(50)
	assert(
		#sent == 1 and sent[1].thread == "$3" and sent[1].text == "sure",
		greed.json.encode(sent)
	)
	-- Still writing after sending: esc stops, then q goes back.
	t:keys("esc")
	assert(
		greed.view():buffer():id() == thread:id(),
		"esc only stops writing: " .. greed.view():buffer():kind()
	)
	t:keys("q")
	assert(
		greed.view():buffer():id() == room:id(),
		greed.view():buffer():kind() .. " " .. greed.view():buffer():text()
	)
end)

test("a thread opens at what started it, its older replies fetched, ready to answer", function(t)
	local sent = {}
	local notify = fake(sent)
	local function said(n: number): any
		return {
			id = `t{n}`,
			event = `$t{n}`,
			kind = "message",
			at = 1792660030000 + n * 600000,
			sender = { id = "@bea:x", name = "Bea" },
			text = `reply {n}`,
			thread = "$3",
			replies = 0,
			reactions = {},
			edited = false,
			mine = false,
		}
	end
	local late = {}
	for n = 21, 40 do
		table.insert(late, said(n))
	end
	local room = on_message(t, "$3")
	backend.use("matrix", {
		timeline = function(params: any): any
			return { items = if params.thread then late else {} }
		end,
		["timeline.back"] = function(_: any): any
			local changes = {}
			for n = 20, 1, -1 do
				table.insert(changes, { op = "insert", at = 0, item = said(n) })
			end
			local started = said(0)
			started.event, started.thread, started.text = "$3", nil, "noon is fine"
			table.insert(changes, { op = "insert", at = 0, item = started })
			notify(
				"timeline.changed",
				{ account = "@anna:x", room = "!plans:x", thread = "$3", changes = changes }
			)
			return { more = false }
		end,
		send = function(params: any)
			table.insert(sent, params)
			return nil
		end,
	})
	t:keys("alt-t")
	t:wait(300)
	local thread = greed.view():buffer()
	assert(thread:id() ~= room:id() and thread:kind() == "chat-room", thread:kind())
	local function drawn(): string
		t:draw(100, 24)
		return table.concat(t:draw(100, 24), "\n")
	end
	local shown = drawn()
	assert(string.find(shown, "noon is fine", 1, true), shown)
	assert(string.find(shown, "reply 1%s"), shown)
	assert(not string.find(shown, "reply 40", 1, true), "not its latest: " .. shown)
	assert(string.find(shown, "in the thread", 1, true), "and the box: " .. shown)
	t:keys("i")
	t:type("sure")
	shown = drawn()
	assert(string.find(shown, "noon is fine", 1, true), "still while writing: " .. shown)
	t:keys("enter")
	t:wait(50)
	assert(#sent == 1 and sent[1].thread == "$3", greed.json.encode(sent))
	shown = drawn()
	assert(string.find(shown, "reply 40", 1, true), "down to where yours comes: " .. shown)
	assert(
		string.find(shown, "thread  Bea  noon is fine", 1, true),
		"what started it stays in the header: " .. shown
	)
	t:keys("esc q")
	assert(greed.view():buffer():id() == room:id())
	t:keys("alt-t")
	t:wait(50)
	shown = drawn()
	assert(string.find(shown, "noon is fine", 1, true), "again from its start: " .. shown)
end)

test("each day has a line over it, and a thread how many replies under its start", function(t)
	fake()
	local noon = (core.dates.moment("2026-10-20", "12:00") :: number) * 1000
	local function said(id: string, at: number, text: string): any
		return {
			id = id,
			event = `${id}`,
			kind = "message",
			at = at,
			sender = { id = "@bea:x", name = "Bea" },
			text = text,
			replies = 0,
			reactions = {},
			edited = false,
			mine = false,
		}
	end
	local midnight = noon + 12 * 3600 * 1000
	local start, marker = said("s", 0, ""), said("m", 0, "")
	start.kind, start.event = "start", nil
	marker.kind, marker.event = "read_marker", nil
	local thread = {
		start,
		said("3", noon, "did anyone run a load test?"),
		said("a", midnight - 60000, "not me"),
		marker,
		said("b", midnight + 60000, "me neither"),
	}
	on_message(t, "$3")
	backend.use("matrix", {
		timeline = function(params: any): any
			return { items = if params.thread then thread else {} }
		end,
		["timeline.back"] = function(_: any): any
			return { more = false }
		end,
	})
	t:keys("alt-t")
	t:wait(300)
	local text = table.concat(t:draw(100, 30), "\n")
	local at = 1
	for _, next_up in
		{
			"─ 20 Oct[ 0-9]* ─",
			"load test",
			"─ 2 replies ─",
			"not me",
			"─ 21 Oct[ 0-9]* ─",
			"Bea",
			"me neither",
		}
	do
		local from, to = string.find(text, next_up, at)
		assert(from and to, `{next_up} in its place: {text}`)
		at = to + 1
	end
	assert(not string.find(text, "1970", 1, true), "what has no time has no day: " .. text)
end)

test("scrolling a thread while its older replies come in is left alone", function(t)
	local notify = fake()
	on_message(t, "$3")
	local function said(n: number): any
		return {
			id = `t{n}`,
			event = `$t{n}`,
			kind = "message",
			at = 1792660030000 + n * 600000,
			sender = { id = "@bea:x", name = "Bea" },
			text = `reply {n}`,
			thread = "$3",
			replies = 0,
			reactions = {},
			edited = false,
			mine = false,
		}
	end
	local pages = 0
	backend.use("matrix", {
		timeline = function(params: any): any
			local items = {}
			for n = 101, if params.thread then 130 else 100 do
				table.insert(items, said(n))
			end
			return { items = items }
		end,
		["timeline.back"] = function(_: any): any
			pages += 1
			notify("timeline.changed", {
				account = "@anna:x",
				room = "!plans:x",
				thread = "$3",
				changes = { { op = "insert", at = 0, item = said(101 - pages) } },
			})
			return { more = pages < 3 }
		end,
	})
	t:keys("alt-t")
	t:draw(100, 24)
	assert(greed.view():scroll() == 0, tostring(greed.view():scroll()))
	greed.view():set_scroll(12)
	t:draw(100, 24)
	t:wait(600)
	t:draw(100, 24)
	assert(pages == 3, "all of it came: " .. pages)
	assert(greed.view():scroll() == 12, tostring(greed.view():scroll()))
end)

test("enter on a file fetches and opens it; :chat-attach sends one", function(t)
	fake()
	local dir = t:tempdir({ ["notes.txt"] = "tomatoes by the fence\n", ["beds.txt"] = "beans\n" })
	backend.use("matrix", {
		timeline = function(): any
			return {
				items = {
					{
						id = "5",
						event = "$5",
						kind = "file",
						at = 1792660000000,
						sender = { id = "@bea:x", name = "Bea" },
						text = "notes.txt",
						replies = 0,
						reactions = {},
						edited = false,
						mine = false,
						media = {
							name = "notes.txt",
							mime = "text/plain",
							size = 22,
							thumbnail = false,
						},
					},
				},
			}
		end,
		rooms = function(): any
			return {
				{
					id = "!plans:x",
					account = "@anna:x",
					name = "Plans",
					kind = "room",
					unread = 0,
					mentions = 0,
					favourite = false,
					muted = false,
					encrypted = false,
					active = 2,
				},
			}
		end,
		["media.get"] = function(params: any): any
			table.insert(asked, { method = "media.get", params = params })
			return { path = dir .. "/notes.txt" }
		end,
		upload = function(params: any)
			-- What the service would send, read while it's there.
			params.text = greed.fs.read(params.path)
			table.insert(asked, { method = "upload", params = params })
			return nil
		end,
		read = function()
			return nil
		end,
	})
	-- Small pieces, so both files go in several.
	local piece = backend.PIECE
	backend.PIECE = 5
	local room = on_message(t, "$5")
	local text = room:text()
	assert(string.find(text, "📄 notes.txt", 1, true), text)
	assert(string.find(text, "22 B", 1, true), "its size: " .. text)
	t:keys("enter")
	t:wait(100)
	local fetched = calls("media.get")
	assert(#fetched == 1 and fetched[1].event == "$5", greed.json.encode(asked))
	local shown = greed.view():buffer()
	assert(
		string.find(shown:text(), "tomatoes by the fence", 1, true),
		"it opened: " .. shown:text()
	)

	greed.view():show(room)
	t:run("chat-attach", { dir .. "/beds.txt" })
	t:wait(50)
	local sent = calls("upload")
	-- It goes to the owner as data, and the service sends the owner's copy.
	assert(#sent == 1 and sent[1].text == "beans\n", greed.json.encode(asked))
	assert(string.find(sent[1].path, "-beds.txt$") ~= nil, sent[1].path)
	assert(greed.fs.stat(sent[1].path) == nil, "the copy goes once it's sent")
	backend.PIECE = piece
end)

test("a browser sign-in finishes with the link :chat-link hands over", function(t)
	backend.reset()
	local answered: any = nil
	backend.use("mattermost", {
		["login.methods"] = function(): any
			return { { kind = "browser", id = "openid", name = "Keycloak" } }
		end,
		["login.start"] = function(): any
			return {
				login = "l2",
				step = {
					step = "open",
					url = "https://mm.example.com/oauth/openid/login",
					paste = "the link",
				},
			}
		end,
		["login.answer"] = function(params: any): any
			answered = params
			return {
				step = "done",
				account = {
					id = "u1@mm.example.com",
					server = "https://mm.example.com",
					state = { state = "syncing" },
				},
				secret = "token",
			}
		end,
	})
	greed.option.set("link-opener", "true")
	t:buffer("|x")
	t:run("chat-login")
	t:type("mattermost")
	t:keys("enter")
	t:type("mm.example.com")
	t:keys("enter")
	t:keys("enter") -- in the browser
	t:wait(50)
	local link = "mattermost://mm.example.com/login/desktop?client_token=a&server_token=b"
	t:run("chat-link", { link })
	t:wait(100)
	assert(answered and answered.values.link == link, greed.json.encode(answered))
	assert(backend.accounts["mattermost u1@mm.example.com"], "signed in")
	t:keys("esc") -- the paste prompt, not needed now

	-- With no browser here, the link is copied to open in yours, and the
	-- link it ends on pasted back.
	backend.reset()
	answered = nil
	backend.use("mattermost", {
		["login.methods"] = function(): any
			return { { kind = "browser", id = "openid", name = "Keycloak" } }
		end,
		["login.start"] = function(): any
			return {
				login = "l3",
				step = { step = "open", url = "https://mm.example.com/oauth/openid/login?t=3" },
			}
		end,
		["login.answer"] = function(params: any): any
			answered = params
			return { step = "failed", why = "done here" }
		end,
	})
	greed.option.set("link-opener", "false")
	t:run("chat-login")
	t:type("mattermost")
	t:keys("enter")
	t:type("mm.example.com")
	t:keys("enter")
	t:keys("enter") -- in the browser
	t:wait(50)
	local copied = greed.clipboard.get()
	assert(
		copied and copied[1] == "https://mm.example.com/oauth/openid/login?t=3",
		copied and copied[1]
	)
	assert(#t:floats() == 1, "only the prompt, not the link's float too")
	t:type(link)
	t:keys("enter")
	t:wait(50)
	assert(answered and answered.values.link == link, greed.json.encode(answered))
	greed.option.set("link-opener", "")
end)

-- A Matrix service that encrypts, with one account whose device isn't
-- verified; what it's asked goes in `asked`.
local function encrypting(): (method: string, params: any) -> ()
	table.clear(asked)
	backend.reset()
	local function record(method: string): (params: any) -> any
		return function(params: any): any
			table.insert(asked, { method = method, params = params })
			return nil
		end
	end
	local notify = backend.use("matrix", {
		rooms = function(): any
			return {}
		end,
		["encryption.state"] = function(): any
			return { recovery = "incomplete", verified = false }
		end,
		["encryption.recover"] = record("encryption.recover"),
		["verify.accept"] = record("verify.accept"),
		["verify.confirm"] = record("verify.confirm"),
		["verify.cancel"] = record("verify.cancel"),
	}, { "encryption" })
	notify("account.changed", {
		id = "@anna:x",
		server = "https://x",
		name = "Anna",
		state = { state = "ready" },
	})
	return notify
end

test("an unverified device says so; :chat-recover takes the key out of sight", function(t)
	encrypting()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	local text = greed.view():buffer():text()
	assert(string.find(text, "isn't verified", 1, true), text)
	t:keys("esc")
	t:run("chat-recover")
	t:type("EsTc 1234 abcd")
	t:keys("enter")
	t:wait(50)
	local recovered = calls("encryption.recover")
	assert(#recovered == 1 and recovered[1].key == "EsTc 1234 abcd", greed.json.encode(asked))
end)

test("another device asking is asked about; the emoji are shown to compare, once", function(t)
	local notify = encrypting()
	t:buffer("|x")
	notify(
		"verify.changed",
		{ account = "@anna:x", id = "v1", state = "asked", from = "Anna's phone" }
	)
	t:wait(50)
	t:type("y")
	t:keys("enter")
	t:wait(50)
	assert(
		#calls("verify.accept") == 1 and calls("verify.accept")[1].id == "v1",
		greed.json.encode(asked)
	)
	notify("verify.changed", {
		account = "@anna:x",
		id = "v1",
		state = "compare",
		emoji = { { "🐶", "Dog" }, { "🔑", "Key" } },
	})
	t:wait(50)
	local floats = t:floats()
	local shown = false
	for _, float in floats do
		if string.find(float, "🐶   🔑", 1, true) then
			shown = true
		end
	end
	assert(shown, "the emoji are shown")
	-- The other device saying they match first comes as compare again: the
	-- question already asked stays.
	notify("verify.changed", {
		account = "@anna:x",
		id = "v1",
		state = "compare",
		emoji = { { "🐶", "Dog" }, { "🔑", "Key" } },
	})
	t:wait(50)
	t:type("y")
	t:keys("enter")
	t:wait(50)
	local confirmed = calls("verify.confirm")
	assert(#confirmed == 1 and confirmed[1].same == true, greed.json.encode(asked))
end)

-- An alert from the fake in Plans, from Bea.
local function alert(notify: (method: string, params: any) -> (), extra: { [string]: any })
	local params: { [string]: any } = {
		account = "@anna:x",
		room = "!plans:x",
		room_name = "Plans",
		event = "$9",
		sender = { id = "@bea:x", name = "Bea" },
		body = "anna, lunch?",
		mention = true,
		direct = false,
	}
	for key, value in extra do
		params[key] = value
	end
	notify("alert", params)
end

local function needs_you(): boolean
	for _, need in core.attention.list() do
		if need.key == chat.alerts.key("matrix @anna:x", "!plans:x") then
			return true
		end
	end
	return false
end

test("an alert marks its room until you look; :chat-alerted goes there", function(t)
	greed.option.set("chat-alerts-desktop", false)
	greed.option.set("chat-alerts", "mentions")
	local notify = fake()
	t:buffer("|x")
	alert(notify, {})
	assert(needs_you(), "the room needs you")
	local need = core.attention.list()[1]
	assert(need.label == "Bea in Plans" and need.reason == "anna, lunch?", need.label)
	assert(need.tell == true, "the hub tells you of it")

	t:run("chat-alerted")
	t:wait(50)
	assert(chat.rooms.of(greed.view():buffer()), "the room is open")
	assert(not needs_you(), "looked at, it no longer needs you")

	-- A room you're looking at doesn't alert.
	alert(notify, { body = "here?" })
	assert(not needs_you(), "shown rooms don't alert")
end)

test("chat-alerts picks which messages alert", function()
	local function wanted(which: string, mention: boolean, direct: boolean): boolean
		greed.option.set("chat-alerts", which)
		return chat.alerts.wanted({
			room = "!r",
			room_name = "R",
			event = "$e",
			sender = { id = "@b:x", name = "B" },
			body = "hi",
			mention = mention,
			direct = direct,
		})
	end
	assert(wanted("mentions", true, false), "a mention")
	assert(wanted("mentions", false, true), "a direct message")
	assert(not wanted("mentions", false, false), "neither")
	assert(wanted("all", false, false), "all")
	assert(not wanted("off", true, true), "off")
	greed.option.set("chat-alerts", "mentions")
end)

test("a direct message is titled by who sent it; long ones are cut", function()
	local title, text = chat.alerts.said({
		room = "!d",
		room_name = "Bea",
		event = "$e",
		sender = { id = "@bea:x", name = "Bea" },
		body = string.rep("a", 300),
		mention = false,
		direct = true,
	})
	assert(title == "Bea", title)
	assert(#text < 300 and string.sub(text, -3) == "…", text)
end)

-- A Mattermost service with one channel, Ops, whose one post has a button
-- and a menu; what it was pressed and sent goes in `asked`.
local function integration(): (method: string, params: any) -> ()
	table.clear(asked)
	backend.reset()
	local notify = backend.use("mattermost", {
		rooms = function(): any
			return {
				{
					id = "ops",
					account = "anna",
					name = "Ops",
					kind = "room",
					unread = 0,
					mentions = 0,
					favourite = false,
					muted = false,
					encrypted = false,
				},
			}
		end,
		timeline = function(): any
			return {
				items = {
					{
						id = "p1",
						event = "p1",
						kind = "message",
						at = 1792660000000,
						sender = { id = "bot", name = "deploys" },
						text = "**Release 1.2**",
						replies = 0,
						reactions = {},
						edited = false,
						mine = false,
						actions = {
							{ id = "approve", name = "Approve" },
							{
								id = "where",
								name = "Where",
								options = { { text = "Prod", value = "prod" } },
							},
						},
						preview = {
							url = "https://plots.example/beds",
							title = "Garden plans",
							description = "Beds,\n tomatoes and compost",
							site = "Plots",
						},
					},
				},
			}
		end,
		commands = function(): any
			return { { trigger = "away", hint = "", description = "Set your status to away" } }
		end,
		send = function(params: any)
			table.insert(asked, { method = "send", params = params })
			return nil
		end,
		press = function(params: any)
			table.insert(asked, { method = "press", params = params })
			return nil
		end,
		read = function()
			return nil
		end,
		["timeline.close"] = function()
			return nil
		end,
	}, { "commands" })
	notify("account.changed", {
		id = "anna",
		server = "https://mm",
		name = "anna",
		state = { state = "ready" },
	})
	return notify
end

test("a message's buttons show; enter presses one, or picks from a menu", function(t)
	integration()
	local buffer = on_message(t, "p1")
	local text = buffer:text()
	assert(string.find(text, "[ Approve ] [ Where ▾ ]  (enter)", 1, true), text)
	t:keys("enter")
	t:keys("enter") -- Approve, the first
	t:wait(50)
	local pressed = calls("press")
	assert(
		#pressed == 1 and pressed[1].event == "p1" and pressed[1].action == "approve",
		greed.json.encode(asked)
	)
	t:keys("alt-b")
	t:keys("down")
	t:keys("enter") -- Where: Prod
	t:wait(50)
	pressed = calls("press")
	assert(
		#pressed == 2 and pressed[2].action == "where" and pressed[2].option == "prod",
		greed.json.encode(asked)
	)
end)

test("alt-/ picks a command into the box", function(t)
	integration()
	on_message(t, "p1")
	t:keys("alt-/")
	t:wait(50)
	t:keys("enter")
	t:wait(50)
	local r = chat.rooms.of(greed.view():buffer())
	assert(r and r.view:input() == "/away ", r and r.view:input())
end)

-- Messages the fake tells of, kept to search: Bea's in Plans, Cal's in
-- Quiet, and Anna's own in Plans.
local function told(notify: (method: string, params: any) -> ())
	local function said(room: string, name: string, event: string, who: string, text: string): any
		local id = `@{string.lower(who)}:x`
		return {
			room = room,
			room_name = name,
			event = event,
			sender = { id = id, name = who },
			at = 1792660000000 + #event,
			text = text,
			mine = who == "Anna",
			direct = false,
		}
	end
	notify("messages", {
		account = "@anna:x",
		messages = {
			said("!plans:x", "Plans", "$1", "Bea", "lunch at noon?"),
			said("!quiet:x", "Quiet", "$q1", "Cal", "lunch tomorrow, noon or so"),
			said("!plans:x", "Plans", "$a1", "Anna", "noon is fine"),
		},
	})
end

-- What `text` finds, as chat's search does it, by event.
local function finds(t: any, text: string, only: any?): { string }
	local events: { string } = {}
	local done = false
	greed.spawn(function()
		local found, why = chat.search.search(text, only)
		assert(found, why)
		for _, one in found do
			table.insert(events, one.item.event or "")
		end
		done = true
	end)
	t:wait_for(function(): boolean
		return done
	end)
	table.sort(events)
	return events
end

test(
	"as an account comes in, its rooms' older messages are kept, back to the horizon once",
	function(t)
		backend.reset()
		chat.index.BETWEEN = 0
		local now = os.time() * 1000
		local function said(event: string, text: string, ago: number): any
			return {
				room = "!yard:x",
				room_name = "Yard",
				event = event,
				sender = { id = "@cal:x", name = "Cal" },
				at = now - ago,
				text = text,
				mine = false,
				direct = false,
			}
		end
		-- The room's history, newest first, given two at a time.
		local history = {
			said("$y4", "rake", 1000),
			said("$y3", "hose", 2000),
			said("$y2", "shed", 3000),
			said("$y1", "spade", 4000),
		}
		local pages: { string } = {}
		local notify = backend.use("matrix", {
			rooms = function(): any
				return { { id = "!yard:x", account = "@anna:x", name = "Yard", kind = "room" } }
			end,
			history = function(params: any): any
				table.insert(pages, params.before or "newest")
				local from = tonumber(params.before) or 0
				local page = {}
				for i = from + 1, math.min(from + 2, #history) do
					table.insert(page, history[i])
				end
				return {
					messages = page,
					before = if from + 2 < #history then tostring(from + 2) else nil,
				}
			end,
		}, { "history" })
		local ready = { id = "@anna:x", server = "https://x", state = { state = "ready" } }
		notify("account.changed", ready)
		t:wait_for(function(): boolean
			return #pages == 2
		end)
		t:wait(50)
		assert(pages[1] == "newest" and pages[2] == "2", table.concat(pages, " "))
		local found = finds(t, "spade")
		assert(#found == 1 and found[1] == "$y1", table.concat(found, " "))

		-- Coming in again, as after a restart: back to where it has messages.
		backend.reset()
		backend.use("matrix", {
			rooms = function(): any
				return { { id = "!yard:x", account = "@anna:x", name = "Yard", kind = "room" } }
			end,
			history = function(params: any): any
				table.insert(pages, params.before or "newest")
				return { messages = { history[1], history[2] }, before = "2" }
			end,
		}, { "history" })
		table.clear(pages)
		notify("account.changed", ready)
		t:wait_for(function(): boolean
			return #pages == 1
		end)
		t:wait(100)
		assert(#pages == 1, "one page, which it had: " .. table.concat(pages, " "))
	end
)

test("a room that comes after its account is ready is caught up too, once", function(t)
	backend.reset()
	chat.index.BETWEEN = 0
	local now = os.time() * 1000
	-- As a first sync can be: ready with one room, the other one later.
	local rooms = { { id = "!yard:x", account = "@anna:x", name = "Yard", kind = "room" } }
	local walked: { string } = {}
	local notify = backend.use("matrix", {
		rooms = function(): any
			return rooms
		end,
		history = function(params: any): any
			table.insert(walked, params.room)
			local said = {
				room = params.room,
				room_name = if params.room == "!ops:x" then "Ops" else "Yard",
				event = `$in{params.room}`,
				sender = { id = "@cal:x", name = "Cal" },
				at = now - 1000,
				text = if params.room == "!ops:x" then "the deploy went out" else "rake",
				mine = false,
				direct = false,
			}
			return { messages = { said }, before = nil }
		end,
	}, { "history" })
	notify("account.changed", { id = "@anna:x", server = "https://x", state = { state = "ready" } })
	t:wait_for(function(): boolean
		return #walked == 1
	end)
	table.insert(rooms, { id = "!ops:x", account = "@anna:x", name = "Ops", kind = "room" })
	notify("rooms.changed", { account = "@anna:x" })
	t:wait_for(function(): boolean
		return #walked == 2
	end)
	notify("rooms.changed", { account = "@anna:x" })
	t:wait(100)
	assert(table.concat(walked, " ") == "!yard:x !ops:x", table.concat(walked, " "))
	local found = finds(t, "deploy")
	assert(#found == 1 and found[1] == "$in!ops:x", table.concat(found, " "))
end)

test("a message's newest text is kept, whatever order its edits come in", function(t)
	local notify = fake()
	local function said(text: string, at: number, changed: number?): any
		return {
			room = "!yard:x",
			room_name = "Yard",
			event = "$y1",
			sender = { id = "@cal:x", name = "Cal" },
			at = at,
			text = text,
			thread = if changed then nil else "$t",
			mine = false,
			direct = false,
			changed = changed,
		}
	end
	-- As history gives them, newest first: two edits, then the message.
	notify("messages", {
		account = "@anna:x",
		messages = { said("trowel", 3000, 3000), said("shovel", 2000, 2000) },
	})
	t:wait(50)
	notify("messages", { account = "@anna:x", messages = { said("spade", 1000) } })
	t:wait(50)
	assert(#finds(t, "trowel") == 1, "the newest text")
	assert(#finds(t, "shovel") == 0 and #finds(t, "spade") == 0, "not the older ones")
	local item: any = nil
	greed.spawn(function()
		local index = chat.index.index()
		assert(index)
		local items = index:items({ chat.index.key("matrix @anna:x", "!yard:x", "$y1") })
		item = (items or {})[1] or false
	end)
	t:wait_for(function(): boolean
		return item ~= nil
	end)
	assert(item and item.fields.at[1] == "1000", "the date it was written")
	assert(item.fields.thread[1] == "$t", "the thread the message is in")

	-- Edited again, live: the new text.
	notify("messages", { account = "@anna:x", messages = { said("rake", 4000, 4000) } })
	t:wait(50)
	assert(#finds(t, "rake") == 1 and #finds(t, "trowel") == 0, "edited again")
end)

test("ref: finds messages by the tickets they mention, bare once a link showed the key", function(t)
	local notify = fake()
	local function said(event: string, text: string): any
		return {
			room = "!ops:x",
			room_name = "Ops",
			event = event,
			sender = { id = "@bea:x", name = "Bea" },
			at = 1792660000000,
			text = text,
			mine = false,
			direct = false,
		}
	end
	notify("messages", {
		account = "@anna:x",
		messages = { said("$l", "flaky: https://jira.example.com/browse/PLAT-12") },
	})
	t:wait(50)
	notify(
		"messages",
		{ account = "@anna:x", messages = { said("$b", "PLAT-12 again, and PLAT-3") } }
	)
	t:wait(50)
	local found = finds(t, "ref:PLAT-12")
	table.sort(found)
	assert(table.concat(found, " ") == "$b $l", table.concat(found, " "))
	found = finds(t, "ref:plat-3")
	assert(table.concat(found, " ") == "$b", table.concat(found, " "))
end)

test("chat's search finds what the services told of, in Greed's query language", function(t)
	local notify = fake()
	told(notify)
	t:wait(50)
	local found = finds(t, "lunch")
	assert(#found == 2 and found[1] == "$1" and found[2] == "$q1", table.concat(found, " "))
	found = finds(t, "lunch from:bea")
	assert(#found == 1 and found[1] == "$1", table.concat(found, " "))
	found = finds(t, "noon in:quiet")
	assert(#found == 1 and found[1] == "$q1", table.concat(found, " "))
	found = finds(t, "noon is:mine")
	assert(#found == 1 and found[1] == "$a1", table.concat(found, " "))
	-- Deleted, it's found no more.
	notify("unsaid", { account = "@anna:x", room = "!quiet:x", event = "$q1" })
	t:wait(50)
	found = finds(t, "lunch")
	assert(#found == 1 and found[1] == "$1", table.concat(found, " "))
end)

test("search everywhere finds chat messages with in:chat", function(t)
	told(fake())
	t:wait(50)
	local labels: { string } = {}
	local done = false
	greed.spawn(function()
		local hits, troubles = core.everywhere.search("lunch from:bea in:chat")
		assert(#troubles == 0, table.concat(troubles, "; "))
		for _, hit in hits do
			table.insert(labels, `{hit.source}:{hit.label}`)
		end
		done = true
	end)
	t:wait_for(function(): boolean
		return done
	end)
	assert(
		#labels == 1 and labels[1] == "chat:Plans · Bea: lunch at noon?",
		table.concat(labels, " | ")
	)
end)

test("/ in the list searches every account; the message found opens in its room", function(t)
	local notify = fake()
	told(notify)
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("/")
	t:type("lunch from:bea")
	t:keys("enter")
	t:wait(100)
	t:keys("enter") -- the one found
	t:wait(100)
	local view = greed.view()
	local r = chat.rooms.of(view:buffer())
	assert(r and r.room == "!plans:x", "the room opens")
	local value = r.view:value_at(view:cursor())
	assert(value and value.item.event == "$1", "on the message found")
end)

test("a reply found opens its thread, at the reply", function(t)
	local notify = fake()
	notify("messages", {
		account = "@anna:x",
		messages = {
			{
				room = "!plans:x",
				room_name = "Plans",
				event = "$1",
				thread = "$3",
				sender = { id = "@bea:x", name = "Bea" },
				at = 1792660000000,
				text = "lunch at noon?",
				mine = false,
				direct = false,
			},
		},
	})
	t:wait(50)
	on_message(t, "$3")
	t:keys("alt-s")
	t:type("noon")
	t:keys("enter")
	t:wait(100)
	t:keys("enter")
	t:wait(100)
	local opened = calls("timeline")
	assert(opened[#opened].thread == "$3", greed.json.encode(opened))
	local here = core.objects.at(greed.view())[1]
	assert(here.label == "Bea: lunch at noon?", here.label)
end)

test("alt-s in a room searches only that room", function(t)
	local notify = fake()
	told(notify)
	t:wait(50)
	local only = { account = "matrix @anna:x", room = "!plans:x" }
	local found = finds(t, "noon", only)
	assert(#found == 2 and found[1] == "$1" and found[2] == "$a1", table.concat(found, " "))
	on_message(t, "$1")
	t:keys("alt-s")
	t:type("noon")
	t:keys("enter")
	t:wait(100)
	local picked = greed.view():buffer():text()
	assert(string.find(picked, "Anna  noon is fine", 1, true), picked)
	assert(not string.find(picked, "Quiet", 1, true), "only this room's: " .. picked)
end)

-- Keeps two threads of Plans, one Anna wrote in and one she didn't.
local function threads(notify: (method: string, params: any) -> ())
	local function said(event: string, who: string, text: string, at: number, thread: string?): any
		return {
			room = "!plans:x",
			room_name = "Plans",
			event = event,
			thread = thread,
			sender = { id = `@{string.lower(who)}:x`, name = who },
			at = 1792660000000 + at * 1000,
			text = text,
			mine = who == "Anna",
			direct = false,
		}
	end
	notify("messages", {
		account = "@anna:x",
		messages = {
			said("$t1", "Bea", "who brings the tent?", 1),
			said("$t2", "Anna", "I can", 2, "$t1"),
			said("$t3", "Cal", "the tent needs pegs", 3, "$t1"),
			said("$u1", "Cal", "broken lamp", 4),
			said("$u2", "Bea", "mine too", 5, "$u1"),
			said("$n1", "Cal", "see you there", 6),
		},
	})
end

test(
	"Threads lists the threads you're in; enter reads one from its start, q comes back",
	function(t)
		threads(fake())
		t:wait(50)
		t:buffer("|x")
		t:run("chat-threads")
		t:wait(100)
		local buffer = greed.view():buffer()
		assert(buffer:kind() == "chat-found", buffer:kind())
		local text = buffer:text()
		assert(
			string.find(text, "Bea  who brings the tent?  ↳ Cal: the tent needs pegs", 1, true),
			text
		)
		assert(not string.find(text, "lamp", 1, true), "a thread of others: " .. text)
		assert(not string.find(text, "see you", 1, true), "no thread: " .. text)
		t:keys("enter")
		t:wait(100)
		local r = chat.rooms.of(greed.view():buffer())
		assert(r and r.thread == "$t1", "the thread opens")
		t:run("chat-close")
		t:wait(50)
		assert(greed.view():buffer() == buffer, "back to the threads")
	end
)

test("a thread opened at a reply says what started it, before that's fetched", function(t)
	threads(fake())
	t:wait(50)
	t:buffer("|x")
	chat.rooms.open("matrix @anna:x", "!plans:x", "Plans", "$t1", nil, "$1")
	t:wait(100)
	local header = core.header.build(greed.view())
	local said = greed.json.encode(header)
	assert(string.find(said, "who brings the tent?", 1, true), said)
end)

test("q on what a room's search found goes to the rooms once that room is closed", function(t)
	threads(fake())
	t:wait(50)
	on_message(t, "$1")
	t:keys("alt-s")
	t:type("pegs")
	t:keys("enter")
	t:wait(100)
	t:keys("enter")
	t:wait(100)
	t:run("chat-close")
	t:wait(50)
	local found = greed.view():buffer()
	assert(found:kind() == "chat-found", found:kind())
	-- The room it was searched from closes.
	for _, buffer in greed.buffers() do
		if chat.rooms.of(buffer) then
			buffer:close()
		end
	end
	t:keys("q")
	t:wait(50)
	local kind = greed.view():buffer():kind()
	assert(kind == "chat", kind)
end)

test("a search shows a thread once, with what started it", function(t)
	threads(fake())
	t:wait(50)
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("/")
	t:type("tent")
	t:keys("enter")
	t:wait(100)
	local text = greed.view():buffer():text()
	local _, times = string.gsub(text, "who brings the tent", "")
	assert(times == 1, text)
	assert(string.find(text, "(2)", 1, true), "how many were found: " .. text)
end)

test("the saved searches are over the rooms; enter shows what one finds", function(t)
	threads(fake())
	t:wait(50)
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	local view = greed.view()
	local at = string.find(view:buffer():text(), "Threads", 1, true)
	assert(at, view:buffer():text())
	view:set_cursor(at - 1)
	t:keys("enter")
	t:wait(100)
	local text = greed.view():buffer():text()
	assert(string.find(text, "who brings the tent?", 1, true), text)
end)

test("the first link in a message, without what ends the sentence", function()
	local first = chat.rooms.first_link
	assert(
		first("see https://a.example/x.") == "https://a.example/x",
		first("see https://a.example/x.")
	)
	assert(first("(https://a.example/y) and http://b.example") == "https://a.example/y")
	assert(first("no link here") == nil)
end)

test("a preview that came with a message shows under it", function(t)
	integration()
	local buffer = on_message(t, "p1")
	local text = buffer:text()
	assert(
		string.find(text, "▎ Plots · Garden plans\n▎ Beds, tomatoes and compost", 1, true),
		text
	)
end)

test("a link is previewed by a service that can; once for each link", function(t)
	local notify = fake()
	backend.can.matrix = { previews = true }
	on_message(t, "$1")
	local item = {
		id = "9",
		event = "$9",
		kind = "message",
		at = 1792660060000,
		sender = { id = "@bea:x", name = "Bea" },
		text = "plots: https://plots.example/beds.",
		replies = 0,
		reactions = {},
		edited = false,
		mine = false,
	}
	notify("timeline.changed", {
		account = "@anna:x",
		room = "!plans:x",
		changes = { { op = "insert", at = 3, item = item } },
	})
	t:wait(100)
	local asked_for = calls("preview")
	assert(
		#asked_for == 1 and asked_for[1].url == "https://plots.example/beds",
		greed.json.encode(asked)
	)
	local text = greed.view():buffer():text()
	assert(string.find(text, "▎ plots.example · Plots of land", 1, true), text)
end)

-- A Matrix service whose one room is `shown` (an invite or a room), with a
-- directory listing Garden; what it's asked to join and leave goes in
-- `asked`.
local function joining(shown: { [string]: any }): (method: string, params: any) -> ()
	table.clear(asked)
	backend.reset()
	local function room(fields: { [string]: any }): { [string]: any }
		local made: { [string]: any } = {
			account = "@anna:x",
			unread = 0,
			mentions = 0,
			favourite = false,
			muted = false,
			encrypted = false,
		}
		for key, value in fields do
			made[key] = value
		end
		return made
	end
	local notify = backend.use("matrix", {
		rooms = function(): any
			return { room(shown) }
		end,
		directory = function(): any
			return {
				{
					id = "!garden:x",
					name = "Garden",
					topic = "Beds",
					members = 3,
					address = "#garden:x",
				},
			}
		end,
		join = function(params: any): any
			table.insert(asked, { method = "join", params = params })
			return { room = "!garden:x" }
		end,
		leave = function(params: any)
			table.insert(asked, { method = "leave", params = params })
			return nil
		end,
		timeline = function(): any
			return { items = {} }
		end,
		read = function()
			return nil
		end,
		["timeline.close"] = function()
			return nil
		end,
	})
	notify("account.changed", {
		id = "@anna:x",
		server = "https://x",
		name = "Anna",
		state = { state = "ready" },
	})
	return notify
end

test("+ offers the rooms you could join; the one picked is joined and opens", function(t)
	joining({ id = "!quiet:x", name = "Quiet", kind = "room" })
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("+")
	t:wait(50)
	t:keys("down")
	t:keys("enter") -- Garden
	t:wait(100)
	local joined = calls("join")
	assert(#joined == 1 and joined[1].room == "!garden:x", greed.json.encode(asked))
	local r = chat.rooms.of(greed.view():buffer())
	assert(r and r.room == "!garden:x" and r.name == "Garden", "Garden opens")
	assert(chat.join.label({
		id = "!g",
		name = "Garden",
		topic = "Beds",
		members = 3,
		address = "#garden:x",
	}) == "Garden · Beds · 3 members · #garden:x")
end)

test("+ joins a room by its address", function(t)
	joining({ id = "!quiet:x", name = "Quiet", kind = "room" })
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("+")
	t:wait(50)
	t:keys("enter") -- by its address or id
	t:wait(50)
	t:type("#garden:x")
	t:keys("enter")
	t:wait(100)
	local joined = calls("join")
	assert(#joined == 1 and joined[1].room == "#garden:x", greed.json.encode(asked))
end)

-- A Mattermost service with Town (read), Plans (unread) and a direct
-- message with Bea, that finds Cid and starts a direct message with him;
-- what it's asked goes in `asked`.
local function people_service(): (method: string, params: any) -> ()
	table.clear(asked)
	backend.reset()
	local function room(fields: { [string]: any }): { [string]: any }
		local made: { [string]: any } = {
			account = "anna",
			unread = 0,
			mentions = 0,
			favourite = false,
			muted = false,
			encrypted = false,
		}
		for key, value in fields do
			made[key] = value
		end
		return made
	end
	local notify = backend.use("mattermost", {
		rooms = function(): any
			return {
				room({ id = "town", name = "Town", kind = "room", active = 30 }),
				room({ id = "plans", name = "Plans", kind = "room", unread = 2, active = 10 }),
				room({ id = "bea", name = "Bea", kind = "direct", active = 20 }),
			}
		end,
		people = function(params: any): any
			table.insert(asked, { method = "people", params = params })
			return { { id = "u-cid", name = "Cid Lind", handle = "@cid" } }
		end,
		direct = function(params: any): any
			table.insert(asked, { method = "direct", params = params })
			return { room = "dm-cid", name = "Cid Lind" }
		end,
		timeline = function(): any
			return { items = {} }
		end,
		read = function()
			return nil
		end,
		["timeline.close"] = function()
			return nil
		end,
	}, { "people" })
	notify("account.changed", {
		id = "anna",
		server = "https://mm.x",
		name = "Anna",
		state = { state = "ready" },
	})
	return notify
end

test("a room's header knows its topic without the list open", function(t)
	fake()
	t:buffer("|x")
	local room = chat.rooms
	room.open("matrix @anna:x", "!plans:x", "Plans")
	local said = ""
	t:wait_for(function(): boolean
		local header = core.header.build(greed.view())
		said = ""
		local segments: { greed.StatusSegment } = (header and header.left) or {}
		for _, segment in segments do
			said ..= if type(segment) == "string" then segment else segment.text
		end
		return string.find(said, "What we plan", 1, true) ~= nil
	end)
	assert(said == "  # Plans  What we plan, and when · e2e", said)
end)

test("chat-go lists every room, unread first, and opens the one picked", function(t)
	people_service()
	t:buffer("|x")
	local labels = {}
	for _, item in chat.go_items() do
		table.insert(labels, item.label)
	end
	local want = { "# Plans · 2", "# Town", "@ Bea", "Write to someone…" }
	assert(table.concat(labels, "|") == table.concat(want, "|"), table.concat(labels, "|"))
	t:run("chat-go")
	t:wait(50)
	t:type("bea")
	t:keys("enter")
	t:wait(100)
	local r = chat.rooms.of(greed.view():buffer())
	assert(r and r.room == "bea" and r.name == "Bea", "Bea's direct messages open")
	assert(greed.view():buffer():title() == "Bea", "named for the buffer list")
end)

test("chat-go opens the pick beside with alt-enter, keeping the room there", function(t)
	people_service()
	t:buffer("|x")
	local first = greed.view()
	t:run("chat-go")
	t:wait(50)
	t:type("bea")
	t:keys("enter")
	t:wait(100)
	t:run("chat-go")
	t:wait(50)
	t:type("town")
	t:keys("alt-enter")
	t:wait(100)
	local here = chat.rooms.of(greed.view():buffer())
	assert(greed.view() ~= first and here and here.name == "Town", "Town in a new pane")
	local before = chat.rooms.of(first:buffer())
	assert(before and before.name == "Bea", "Bea stays where it was")
	assert(#greed.tab.current().panes == 2, "two panes")
end)

test("chat-write finds someone by name and opens a direct message with them", function(t)
	people_service()
	t:buffer("|x")
	t:run("chat-write")
	t:wait(50)
	t:type("cid")
	t:keys("enter")
	t:wait(50)
	t:keys("enter") -- Cid Lind · @cid
	t:wait(100)
	local found = calls("people")
	assert(#found == 1 and found[1].query == "cid", greed.json.encode(asked))
	local direct = calls("direct")
	assert(#direct == 1 and direct[1].user == "u-cid", greed.json.encode(asked))
	local r = chat.rooms.of(greed.view():buffer())
	assert(r and r.room == "dm-cid" and r.name == "Cid Lind", "the direct message opens")
end)

test("chat opens the rooms as a sidebar outside the chat session too", function(t)
	people_service()
	t:buffer("|x")
	greed.option.set("chat-list", "sidebar")
	t:run("chat")
	t:wait(50)
	local panel = greed.view()
	assert(panel:buffer():kind() == "chat" and not panel:is_pane(), "a panel shows the rooms")
	panel:close()
	-- It's the drawer's chat section too.
	greed.option.set("drawer", "chat")
	t:run("drawer")
	t:wait(50)
	assert(greed.view():buffer():kind() == "chat", "space e shows the rooms")
	t:run("drawer")
	assert(greed.view():buffer():kind() ~= "chat", "and closes them")
	greed.option.set("drawer", "files")
end)

test("with chat-status, the status line counts what's unread in your rooms", function(t)
	local notify = people_service()
	t:buffer("|x")
	local _, right = t:status()
	assert(not string.find(right or "", "chat", 1, true), "off by default: " .. tostring(right))
	greed.option.set("chat-status", true)
	t:wait(50)
	_, right = t:status()
	assert(string.find(right or "", "chat 2", 1, true), tostring(right))
	notify("account.changed", {
		id = "anna",
		server = "https://mm.x",
		name = "Anna",
		state = { state = "logged-out" },
	})
	t:wait(50)
	_, right = t:status()
	assert(
		not string.find(right or "", "chat", 1, true),
		"logged out, not counted: " .. tostring(right)
	)
	greed.option.set("chat-status", false)
end)

test("enter on an invite: n says no, y joins", function(t)
	joining({ id = "!plans:x", name = "Plans", kind = "invite" })
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("enter")
	t:keys("n")
	t:wait(50)
	local left = calls("leave")
	assert(#left == 1 and left[1].room == "!plans:x", greed.json.encode(asked))
	t:keys("enter")
	t:keys("y")
	t:wait(50)
	local joined = calls("join")
	assert(#joined == 1 and joined[1].room == "!plans:x", greed.json.encode(asked))
end)

test("- leaves the room under the cursor after asking", function(t)
	joining({ id = "!quiet:x", name = "Quiet", kind = "room" })
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("-")
	t:keys("x")
	t:wait(50)
	assert(#calls("leave") == 0, "anything but y keeps it")
	t:keys("-")
	t:keys("y")
	t:wait(50)
	local left = calls("leave")
	assert(#left == 1 and left[1].room == "!quiet:x", greed.json.encode(asked))
end)

-- Puts `item` (with what `extra` adds) into the fake's open Plans room.
local function arrives(notify: (method: string, params: any) -> (), extra: { [string]: any })
	local item: { [string]: any } = {
		id = "9",
		event = "$9",
		kind = "message",
		at = 1792660060000,
		sender = { id = "@bea:x", name = "Bea" },
		text = "",
		replies = 0,
		reactions = {},
		edited = false,
		mine = false,
	}
	for key, value in extra do
		item[key] = value
	end
	notify("timeline.changed", {
		account = "@anna:x",
		room = "!plans:x",
		changes = { { op = "insert", at = 3, item = item } },
	})
end

test("a poll shows its answers and votes; enter votes for the one picked", function(t)
	local notify = fake()
	on_message(t, "$1")
	arrives(notify, {
		kind = "poll",
		text = "What to plant?",
		poll = {
			question = "What to plant?",
			answers = {
				{ id = "t", text = "Tomatoes", votes = 2, mine = false },
				{ id = "b", text = "Beans", votes = 1, mine = true },
			},
			picks = 1,
			ended = false,
		},
	})
	t:wait(50)
	local buffer = greed.view():buffer()
	local text = buffer:text()
	assert(
		string.find(text, "○ Tomatoes  2 votes\n  ● Beans  1 vote\n  enter votes", 1, true),
		text
	)
	local r = chat.rooms.of(buffer)
	assert(r, "the room is open")
	local line = r.view:line_of(function(value: any): boolean
		return value ~= nil and value.item.event == "$9"
	end)
	greed.view():set_cursor(buffer:line_start(line :: number))
	t:keys("enter")
	t:keys("enter") -- Tomatoes
	t:wait(50)
	local voted = calls("vote")
	assert(
		#voted == 1 and voted[1].event == "$9" and voted[1].answers[1] == "t",
		greed.json.encode(asked)
	)
end)

test("a location shows where, and opens on OpenStreetMap", function(t)
	local notify = fake()
	on_message(t, "$1")
	arrives(notify, {
		kind = "location",
		text = "The allotment",
		location = { latitude = 59.3293, longitude = 18.0686 },
	})
	t:wait(50)
	local text = greed.view():buffer():text()
	assert(string.find(text, "📍 59.3293, 18.0686  enter opens the map", 1, true), text)
	assert(
		chat.rooms.map_link({ latitude = 59.3293, longitude = 18.0686 })
			== "https://www.openstreetmap.org/?mlat=59.3293&mlon=18.0686#map=16/59.3293/18.0686"
	)
end)

test("recordings play with mpv, else ffplay, where one is installed", function()
	local command = chat.rooms.player("/tmp/x.ogg")
	if greed.which("mpv") then
		assert(command and command[1] == "mpv" and command[#command] == "/tmp/x.ogg")
	elseif greed.which("ffplay") then
		assert(command and command[1] == "ffplay" and command[#command] == "/tmp/x.ogg")
	else
		assert(command == nil)
	end
end)

-- A Matrix service with the space Allotments, holding Beds (joined, so
-- listed under it) and Paths (not joined), and a room in no space.
local function allotments(): (method: string, params: any) -> ()
	table.clear(asked)
	backend.reset()
	local function room(fields: { [string]: any }): { [string]: any }
		local made: { [string]: any } = {
			account = "@anna:x",
			kind = "room",
			unread = 0,
			mentions = 0,
			favourite = false,
			muted = false,
			encrypted = false,
		}
		for key, value in fields do
			made[key] = value
		end
		return made
	end
	local notify = backend.use("matrix", {
		rooms = function(): any
			return {
				room({ id = "!kitchen:x", name = "Kitchen" }),
				room({ id = "!allot:x", name = "Allotments", kind = "space" }),
				room({ id = "!beds:x", name = "Beds", parent = "!allot:x" }),
			}
		end,
		space = function(params: any): any
			table.insert(asked, { method = "space", params = params })
			return {
				{ id = "!beds:x", name = "Beds", members = 4, joined = true, via = {} },
				{
					id = "!paths:x",
					name = "Paths",
					topic = "Gravel",
					members = 2,
					joined = false,
					via = { "far.example" },
				},
			}
		end,
		join = function(params: any): any
			table.insert(asked, { method = "join", params = params })
			return { room = params.room }
		end,
		timeline = function(): any
			return { items = {} }
		end,
		read = function()
			return nil
		end,
		["timeline.close"] = function()
			return nil
		end,
	})
	notify("account.changed", {
		id = "@anna:x",
		server = "https://x",
		name = "Anna",
		state = { state = "ready" },
	})
	return notify
end

test("rooms in a space are listed under it, after the rooms in none", function(t)
	allotments()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	local text = greed.view():buffer():text()
	local kitchen = string.find(text, " # Kitchen", 1, true)
	local space = string.find(text, "◆ Allotments", 1, true)
	local beds = string.find(text, "   # Beds", 1, true)
	assert(kitchen and space and beds and kitchen < space and space < beds, text)
end)

test(
	"enter on a space offers its rooms; one you're not in is joined through its servers",
	function(t)
		allotments()
		t:buffer("|x")
		t:run("chat")
		t:wait(50)
		local buffer = greed.view():buffer()
		local line = string.find(buffer:text(), "◆ Allotments", 1, true)
		assert(line, "the space is listed")
		greed.view():set_cursor(line - 1)
		t:keys("enter")
		t:wait(50)
		local listed = calls("space")
		assert(#listed == 1 and listed[1].room == "!allot:x", greed.json.encode(asked))
		t:keys("down")
		t:keys("enter") -- Paths, not joined
		t:wait(100)
		local joined = calls("join")
		assert(
			#joined == 1 and joined[1].room == "!paths:x" and joined[1].via[1] == "far.example",
			greed.json.encode(asked)
		)
		local r = chat.rooms.of(greed.view():buffer())
		assert(r and r.room == "!paths:x", "Paths opens")
		assert(
			chat.join.held_label({ id = "!b", name = "Beds", members = 4, joined = true })
				== "✓ Beds · 4 members"
		)
	end
)

test(
	":chat is one float of the tab, rooms open in it, and :chat again shows the rooms in it",
	function(t)
		local panes = require("@panes")
		greed.option.set("chat-list", "float")
		fake()
		t:buffer("|x")
		t:run("chat")
		t:wait(50)
		local window = greed.view()
		assert(window:buffer():kind() == "chat", window:buffer():kind())
		assert(table.find(panes.floats.all(), window), "a float of the tab, which alt-f hides")
		t:keys("enter")
		t:wait(50)
		assert(
			greed.view() == window and window:buffer():kind() == "chat-room",
			"the room opens in it"
		)
		panes.pane():focus()
		assert(greed.view() ~= window, "back in the file")
		t:run("chat")
		assert(#panes.floats.all() == 1, "still one chat float")
		assert(
			greed.view() == window and window:buffer():kind() == "chat",
			"it comes back showing the rooms"
		)
	end
)

test("the rooms opened show as a bar over a room; tab and alt and a number go to them", function(t)
	greed.option.set("chat-list", "float")
	fake()
	chat.rooms.forget_recent()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	local window = greed.view()
	local function in_room(): string?
		local r = chat.rooms.of(window:buffer())
		return if r then r.room else nil
	end
	t:keys("enter") -- Plans, with three unread
	t:wait(50)
	assert(not string.find(window:buffer():text(), " 1 Plans", 1, true), "no bar for one room")
	t:run("chat-close")
	local buffer = window:buffer()
	local plans = string.find(buffer:text(), "Plans", 1, true)
	assert(plans, "Plans is listed")
	assert(window:cursor() == buffer:line_start(buffer:line_of(plans - 1)), "back on the room left")
	local quiet = string.find(buffer:text(), "Quiet", 1, true)
	assert(quiet, "Quiet is listed")
	window:set_cursor(quiet - 1)
	t:keys("enter") -- Quiet
	t:wait(50)
	local text = window:buffer():text()
	assert(string.find(text, " 1 Plans 3  2 Quiet ", 1, true), text)
	assert(in_room() == "!quiet:x", "in Quiet")
	t:keys("tab")
	t:wait(50)
	assert(in_room() == "!plans:x", "tab goes round to Plans")
	t:keys("alt-2")
	t:wait(50)
	assert(in_room() == "!quiet:x", "alt-2 to Quiet")
end)

test(
	"in the chat session the rooms are a sidebar; a room opens beside it, q goes back to it",
	function(t)
		fake()
		t:buffer("|x")
		chat.sidebar()
		t:wait(50)
		local panel = greed.view()
		assert(panel:buffer():kind() == "chat" and not panel:is_pane(), "the list is a panel")
		local top = table.concat(t:screen(100, 20), "\n")
		assert(string.find(top, " ROOMS +1 ACCOUNT "), top)
		t:keys("enter") -- Plans
		t:wait(50)
		local main = greed.view()
		assert(
			main:is_pane() and main:buffer():kind() == "chat-room",
			"the room opens in the main view"
		)
		local header = core.header.build(main)
		local said = ""
		local segments: { greed.StatusSegment } = (header and header.left) or {}
		for _, segment in segments do
			said ..= if type(segment) == "string" then segment else segment.text
		end
		assert(said == "  # Plans  What we plan, and when · e2e", said)
		local rows = t:draw(100, 20)
		local drawn = false
		for _, row in rows do
			drawn = drawn or string.find(row, "# Plans  What we plan", 1, true) ~= nil
		end
		assert(drawn, "the header is drawn:\n" .. table.concat(rows, "\n"))
		assert(
			string.find(table.concat(rows, "\n"), "\n  lunch at noon?", 1, true),
			"a margin on the left:\n" .. table.concat(rows, "\n")
		)
		assert(string.find(panel:buffer():text(), "jump to…  ", 1, true), "a line to jump from")
		assert(panel:valid() and panel:buffer():kind() == "chat", "the sidebar stays")
		t:run("chat-close")
		assert(greed.view() == panel, "back to the sidebar")
		assert(main:buffer():kind() == "chat-room", "the room stays beside it")
		chat.sidebar()
		assert(greed.view() == panel, "one sidebar")
		local scratch = greed.create_buffer("scratch", "plain text")
		scratch:set_line_numbers(false)
		main:show(scratch)
		local after = t:draw(100, 20)
		assert(
			string.find(table.concat(after, "\n"), "plain text", 1, true) == 1,
			"no margin for a file: " .. after[1]
		)
		panel:close()
	end
)

test("a server is named without its scheme or a slash at the end", function()
	assert(chat.host("https://matrix.org/") == "matrix.org")
	assert(chat.host("http://127.0.0.1:38411") == "127.0.0.1:38411")
	assert(chat.host("mm.evroc.com") == "mm.evroc.com")
end)

test("an account's trouble takes one line of the list, however long", function(t)
	local notify = fake()
	notify("account.changed", {
		id = "@anna:x",
		server = "https://x",
		name = "Anna",
		state = {
			state = "trouble",
			why = "the server returned an error: [400 / M_SOMETHING] Requesting something it didn't like at all",
		},
	})
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	local text = greed.view():buffer():text()
	local line = string.match(text, "ANNA[^\n]*") or ""
	assert(
		string.find(line, "the server returned", 1, true) and string.find(line, "…", 1, true),
		line
	)
	assert(not string.find(text, "didn't like", 1, true), "cut, not wrapped: " .. text)
end)

test("a change in a room draws that message again, and what shows some of it", function(t)
	local notify = fake()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("enter")
	t:wait(50)
	local room = greed.view():buffer()
	local function message(id: string, who: string, text: string, reply_to: string?): any
		return {
			id = id,
			event = `${id}`,
			kind = "message",
			at = 1792660100000,
			sender = { id = `@{who}:x`, name = who },
			text = text,
			reply_to = reply_to,
			replies = 0,
			reactions = {},
			edited = false,
			mine = false,
		}
	end
	local function change(changes: { any })
		notify("timeline.changed", { account = "@anna:x", room = "!plans:x", changes = changes })
		t:wait(50)
	end
	-- Which messages are laid out, by id.
	local rooms: any = chat.rooms
	local laid: { string } = {}
	local item_node = rooms.item_node
	greed.plugin.cleanup(function()
		rooms.item_node = item_node
	end)
	rooms.item_node = function(item: any, ...: any): any
		table.insert(laid, item.id)
		return item_node(item, ...)
	end

	change({
		{ op = "insert", at = 5, item = message("ma", "Cal", "first words") },
		{ op = "insert", at = 6, item = message("mb", "Cal", "and then") },
		{ op = "insert", at = 7, item = message("mc", "Dan", "sure", "$ma") },
		{ op = "insert", at = 8, item = message("md", "Dan", "bye") },
	})
	assert(
		table.concat(laid, " ") == "ma mb mc md",
		"only the new ones: " .. table.concat(laid, " ")
	)

	table.clear(laid)
	change({ { op = "set", at = 5, item = message("ma", "Cal", "other words") } })
	assert(table.concat(laid, " ") == "ma mc", "it and its reply: " .. table.concat(laid, " "))
	local text = room:text()
	assert(string.find(text, "↳ Cal: other words", 1, true), text)
	assert(not string.find(text, "first words", 1, true), text)

	-- Without the message before it, the next says who wrote it.
	table.clear(laid)
	change({ { op = "remove", at = 5 } })
	assert(table.concat(laid, " ") == "mb mc", table.concat(laid, " "))
	text = room:text()
	assert(string.find(text, "Cal  %d%d:%d%d\nand then"), text)
	assert(string.find(text, "↳ a message further back", 1, true), text)

	table.clear(laid)
	notify("typing.changed", { account = "@anna:x", room = "!plans:x", who = { "Bea" } })
	t:wait(50)
	assert(#laid == 0, "someone writing draws no message: " .. table.concat(laid, " "))
	rooms.item_node = item_node
end)

test("a reply shows a line of what it answers above it", function(t)
	local notify = fake()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("enter")
	t:wait(50)
	local room = greed.view():buffer()
	local function reply(id: string, to: string, replied: any?): any
		return {
			id = id,
			event = `${id}`,
			kind = "message",
			at = 1792660090000,
			sender = { id = "@cal:x", name = "Cal" },
			text = `answer {id}`,
			reply_to = to,
			replied = replied,
			replies = 0,
			reactions = {},
			edited = false,
			mine = false,
		}
	end
	notify("timeline.changed", {
		account = "@anna:x",
		room = "!plans:x",
		changes = {
			-- To a message shown here: quoted from it.
			{ op = "insert", at = 3, item = reply("r1", "$1") },
			-- As the service says, when it has it.
			{
				op = "insert",
				at = 4,
				item = reply(
					"r2",
					"$gone",
					{ sender = { id = "@dan:x", name = "Dan" }, text = "old news\nmore" }
				),
			},
			-- Further back than what's shown.
			{ op = "insert", at = 5, item = reply("r3", "$older") },
		},
	})
	t:wait(50)
	local text = room:text()
	assert(string.find(text, "↳ Bea: lunch at noon?", 1, true), text)
	assert(string.find(text, "↳ Dan: old news", 1, true), text)
	assert(not string.find(text, "↳ Dan: old news\nmore", 1, true), "one line of it: " .. text)
	assert(string.find(text, "↳ a message further back", 1, true), text)
end)

test("open as text shows a message in a buffer of its own", function(t)
	fake()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("enter")
	t:wait(50)
	local r = assert(chat.rooms.of(greed.view():buffer()))
	local item = r.items[4]
	for _, action in core.actions.for_kind("chat-message") do
		if action.name == "open as text" then
			core.actions.run(
				action,
				{ kind = "chat-message", label = "", value = { place = r, item = item } }
			)
		end
	end
	t:wait(50)
	local shown = greed.view():buffer()
	assert(shown:kind() == "chat-text" and shown:text() == "lunch at noon?", shown:kind())
end)

test("] m and [ m go message by message in a room, a count going that many", function(t)
	fake()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	t:keys("enter")
	t:wait(50)
	local view = greed.view()
	local buffer = view:buffer()
	local function on(): string
		return buffer:line_text(buffer:line_of(view:cursor()))
	end
	view:set_cursor(0)
	t:keys("] m")
	assert(string.find(on(), "^Bea"), "Bea's message: " .. on())
	t:keys("] m")
	assert(string.find(on(), "^Anna"), "then Anna's: " .. on())
	t:keys("[ m")
	assert(string.find(on(), "^Bea"), "back to Bea's: " .. on())
	view:set_cursor(0)
	t:keys("2 ] m")
	assert(string.find(on(), "^Anna"), "two along: " .. on())
end)

test("] m outside anything made of items says so", function(t)
	t:buffer("|plain text")
	t:keys("] m")
	local messages = t:messages()
	assert(string.find(messages[#messages] or "", "made of items", 1, true), messages[#messages])
end)

-- Runs the agent tool `name` with `args`.
local function tool(name: string, args: { [string]: any }): any
	local agent = require("@agent")
	for _, found in agent.tools() do
		if found.name == name then
			return found.run(args, agent.caller())
		end
	end
	error(`no tool {name}`)
end

-- What an untrusted answer holds, decoded.
local function inside(answer: string): any
	local held = assert(string.match(answer, "\n(.*)\n</untrusted"), answer)
	return greed.json.decode(held)
end

-- A Matrix service with Plans and Quiet, Plans' history two messages long,
-- that keeps what it's sent in `sent`.
local function for_agents(sent: { any }): (method: string, params: any) -> ()
	table.clear(asked)
	backend.reset()
	local function room(id: string, name: string, unread: number): any
		return {
			id = id,
			account = "@anna:x",
			name = name,
			kind = "room",
			unread = unread,
			mentions = 0,
			favourite = false,
			muted = false,
			encrypted = false,
			active = 1792660000000,
		}
	end
	local notify = backend.use("matrix", {
		rooms = function(): any
			return { room("!quiet:x", "Quiet", 0), room("!plans:x", "Plans", 2) }
		end,
		history = function(params: any): any
			table.insert(asked, { method = "history", params = params })
			local function said(event: string, who: string, text: string): any
				return {
					room = "!plans:x",
					room_name = "Plans",
					event = event,
					sender = { id = `@{string.lower(who)}:x`, name = who },
					at = 1792660000000,
					text = text,
					mine = who == "Anna",
					direct = false,
				}
			end
			local lunch = said("$2", "Bea", "lunch at noon?")
			lunch.reactions = { { key = "🎉", count = 2, mine = true } }
			return {
				messages = { lunch, said("$1", "Anna", "hungry") },
				before = "older",
			}
		end,
		send = function(params: any)
			table.insert(sent, params)
			return nil
		end,
		react = function(params: any)
			table.insert(sent, params)
			return nil
		end,
	})
	notify("account.changed", {
		id = "@anna:x",
		server = "https://x",
		name = "Anna",
		state = { state = "ready" },
	})
	return notify
end

local function message_id(event: string): string
	return `chat-message:matrix @anna:x|!plans:x|{event}`
end

test("an agent lists the rooms, reads one and searches, marked as from outside", function(t)
	local notify = for_agents({})
	local rooms = tool("chat_rooms", {})
	assert(string.find(rooms, '^<untrusted%-%x+ source="the user\'s chat rooms"'), rooms)
	local listed = inside(rooms)
	assert(#listed == 2 and listed[1].name == "Plans" and listed[1].unread == 2, rooms)
	assert(listed[1].account == "matrix @anna:x" and listed[1].room == "!plans:x", rooms)
	local only = inside(tool("chat_rooms", { query = "qui" }))
	assert(#only == 1 and only[1].name == "Quiet", greed.json.encode(only))

	local read = tool("chat_read", { account = "matrix @anna:x", room = "!plans:x", limit = 5 })
	assert(string.find(read, 'source="messages in the chat room Plans"', 1, true), read)
	local said = inside(read)
	assert(said.before == "older" and #said.messages == 2, read)
	assert(said.messages[1].from == "Bea" and said.messages[1].text == "lunch at noon?", read)
	assert(said.messages[2].mine == true, read)
	local history = calls("history")
	assert(#history == 1 and history[1].limit == 5, greed.json.encode(asked))
	assert(
		not pcall(tool, "chat_read", { account = "nobody", room = "!plans:x" }),
		"an unknown account fails"
	)
	local link = `{said.link}{said.messages[1].event}`
	assert(link == core.objects.link(message_id(said.messages[1].event)), link)

	told(notify)
	t:wait(50)
	local found: any = nil
	greed.spawn(function()
		found = inside(tool("chat_search", { query = "lunch from:bea" }))
	end)
	t:wait_for(function(): boolean
		return found ~= nil
	end)
	assert(
		#found == 1 and found[1].room_name == "Plans" and found[1].from == "Bea",
		greed.json.encode(found)
	)
	assert(found[1].link == core.objects.link(message_id(found[1].event)), found[1].link)
end)

test("an agent sends a message only after asking, saying what goes where", function(t)
	local sent = {}
	for_agents(sent)
	local agent = require("@agent")
	for _, found in agent.tools() do
		if found.name == "chat_send" then
			assert(agent.asks(found), "sending asks")
			local why = agent.danger(
				found,
				{ account = "matrix @anna:x", room = "!plans:x", text = "on my\nway" }
			)
			assert(why == 'sends "on my way" to Plans as you', tostring(why))
		elseif
			found.name == "chat_rooms"
			or found.name == "chat_read"
			or found.name == "chat_search"
		then
			assert(not agent.asks(found), "reading doesn't")
		end
	end
	local done = tool(
		"chat_send",
		{ account = "matrix @anna:x", room = "!plans:x", text = "on my way", reply_to = "$2" }
	)
	assert(done == "sent to Plans", done)
	assert(
		#sent == 1 and sent[1].text == "on my way" and sent[1].reply_to == "$2",
		greed.json.encode(sent)
	)
	assert(
		not pcall(
			tool,
			"chat_send",
			{ account = "matrix @anna:x", room = "!plans:x", text = "/kick bea" }
		),
		"slash commands aren't sent"
	)
	assert(#sent == 1)
end)

test("an agent reacts only after asking, and never takes a reaction back", function(t)
	local sent = {}
	for_agents(sent)
	local agent = require("@agent")
	local args = { account = "matrix @anna:x", room = "!plans:x", event = "$2", emoji = "👍" }
	for _, found in agent.tools() do
		if found.name == "chat_react" then
			assert(agent.asks(found), "reacting asks")
			local why = agent.danger(found, args)
			assert(why == 'reacts 👍 to "lunch at noon?" in Plans as you', tostring(why))
		end
	end
	local done = tool("chat_react", args)
	assert(done == "reacted 👍 in Plans", done)
	assert(
		#sent == 1
			and sent[1].room == "!plans:x"
			and sent[1].event == "$2"
			and sent[1].key == "👍"
			and sent[1].add == true,
		greed.json.encode(sent)
	)
	assert(
		not pcall(
			tool,
			"chat_react",
			{ account = "matrix @anna:x", room = "!plans:x", event = "$2" }
		),
		"an emoji is needed"
	)
end)

test("agents send without asking only in the rooms chat-agents-send names", function()
	for_agents({})
	local agent = require("@agent")
	local core = require("@core")
	local by_name = {}
	for _, found in agent.tools() do
		by_name[found.name] = found
	end
	local function asks(name: string, room: string, account: string?): boolean
		local args = {
			account = account or "matrix @anna:x",
			room = room,
			text = "hi",
			event = "$2",
			emoji = "👍",
		}
		local risky = agent.danger(by_name[name], args) ~= nil
		assert(risky == agent.asks(by_name[name], args), "both ways of asking agree")
		return risky
	end
	assert(asks("chat_send", "!plans:x"), "asks by default")

	local function set(value: string)
		greed.option.set("chat-agents-send", value)
	end
	local ok, err = pcall(function()
		set("somewhere, #plans")
		assert(not asks("chat_send", "!plans:x"), "by name, whatever its case")
		assert(not asks("chat_react", "!plans:x"), "reacting too")
		assert(asks("chat_send", "!quiet:x"), "another room asks")
		assert(asks("chat_send", "!gone:x"), "a room that isn't there asks")
		assert(asks("chat_send", "!plans:x", "matrix @nobody:x"), "so does an unknown account")
		set("!quiet:x")
		assert(not asks("chat_send", "!quiet:x"), "by id")
		assert(asks("chat_send", "!plans:x"))
		set(" , ")
		assert(asks("chat_send", "!plans:x"), "an empty list names none")

		-- Someone else's room of the same name, in another account.
		local listed = true
		local theirs = "plans"
		local notify = backend.use("mattermost", {
			rooms = function(): any
				if not listed then
					error("not now", 0)
				end
				return {
					{ id = "abc", account = "me", name = theirs, kind = "direct", unread = 0 },
				}
			end,
		})
		local function mattermost(state: string)
			notify("account.changed", {
				id = "me",
				server = "https://mm",
				name = "Me",
				state = { state = state },
			})
		end
		mattermost("ready")
		set("plans")
		assert(asks("chat_send", "!plans:x"), "a name two rooms have asks")
		assert(asks("chat_send", "abc", "mattermost me"), "in either")
		theirs = "#Plans"
		assert(asks("chat_send", "!plans:x"), "a # in a room's own name doesn't tell them apart")
		assert(asks("chat_send", "abc", "mattermost me"))
		theirs = "lunch"
		assert(not asks("chat_send", "!plans:x"), "the only one of its name doesn't ask")
		mattermost("syncing")
		assert(asks("chat_send", "!plans:x"), "an account not connected yet may have another")
		mattermost("ready")
		set("abc")
		assert(not asks("chat_send", "abc", "mattermost me"), "an id says which")
		set("plans")
		theirs = "plans"
		listed = false
		assert(asks("chat_send", "!plans:x"), "and so does a name that can't be checked")
		assert(asks("chat_send", "abc", "mattermost me"), "a room that can't be named asks too")
	end)
	set("")
	if not ok then
		error(err, 0)
	end
	assert(
		core.risk.of_editor_command("set", { "chat-agents-send", "plans" }),
		"an agent can't add a room without asking"
	)
	assert(
		core.risk.of_editor_command("command-line-run"),
		"nor by typing it on the command line and running that"
	)
end)

test("an agent reading a room sees each message's reactions", function(t)
	for_agents({})
	local said = inside(tool("chat_read", { account = "matrix @anna:x", room = "!plans:x" }))
	local reactions = said.messages[1].reactions
	assert(
		reactions and reactions[1].key == "🎉" and reactions[1].count == 2 and reactions[1].mine,
		greed.json.encode(said.messages[1])
	)
	assert(said.messages[2].reactions == nil, "none, none shown")
end)

test("rooms changing many times close together are asked for once", function(t)
	local asked_rooms = 0
	backend.reset()
	local notify = backend.use("matrix", {
		rooms = function(): any
			asked_rooms += 1
			return {
				{
					id = "!a:x",
					account = "@anna:x",
					name = "A",
					kind = "room",
					unread = 0,
					mentions = 0,
					at = 0,
				},
			}
		end,
	})
	notify("account.changed", {
		id = "@anna:x",
		server = "https://x",
		name = "Anna",
		state = { state = "ready" },
	})
	local every = backend.ROOMS_EVERY
	backend.ROOMS_EVERY = 100
	t:buffer("|x")
	greed.option.set("chat-list", "sidebar")
	t:run("chat")
	t:wait(50)
	local before = asked_rooms
	for _ = 1, 5 do
		notify("rooms.changed", { account = "@anna:x" })
	end
	t:wait(300)
	backend.ROOMS_EVERY = every
	assert(asked_rooms - before == 1, `asked {asked_rooms - before} times`)
end)

test("with no chat account on this machine, reading and searching say so", function(t)
	for_agents({})
	local file = `{greed.fs.dirs().data}/chat/accounts.json`
	local had = greed.fs.read(file)
	greed.fs.write(file, "{}")
	local ok, why = pcall(tool, "chat_rooms", {})
	local found, trouble = chat.search.search("lunch")
	local hits, troubles = core.everywhere.search("lunch in:chat")
	greed.fs.write(file, had or "{}")
	assert(
		not ok and string.find(tostring(why), "no chat accounts on this machine", 1, true),
		tostring(why)
	)
	assert(found == nil and trouble == backend.NONE, tostring(trouble))
	assert(#hits == 0 and #troubles == 0, "search everywhere finds nothing, and that's no trouble")
end)

test(
	"the list fetches an account's rooms once it's ready, without waiting for a change",
	function(t)
		backend.reset()
		-- Like Mattermost, it has no rooms to give before it's signed in.
		local ready = false
		local notify = backend.use("matrix", {
			rooms = function(): (any, string?)
				if not ready then
					return nil, "not signed in yet"
				end
				return {
					{
						id = "!plans:x",
						account = "@anna:x",
						name = "Plans",
						kind = "room",
						unread = 0,
						mentions = 0,
						favourite = false,
						muted = false,
						encrypted = false,
						active = 1,
					},
				}
			end,
		})
		local function state(now: string)
			notify("account.changed", {
				id = "@anna:x",
				server = "https://x",
				name = "Anna",
				state = { state = now },
			})
		end
		state("connecting")
		t:buffer("|x")
		t:run("chat")
		t:wait(50)
		assert(not string.find(greed.view():buffer():text(), "Plans", 1, true), "not ready yet")
		ready = true
		state("ready")
		t:wait(50)
		local text = greed.view():buffer():text()
		assert(string.find(text, "Plans", 1, true), text)
		assert(
			not string.find(text, "not signed in yet", 1, true),
			"what it said before goes: " .. text
		)
	end
)

test("asking before an agent sends shows where it goes and the whole message", function()
	local sent = {}
	for_agents(sent)
	local agent = require("@agent")
	for _, found in agent.tools() do
		if found.name == "chat_send" then
			local shown = agent.preview(found, {
				account = "matrix @anna:x",
				room = "!plans:x",
				text = "on my way\nback by **five**",
				thread = "$1",
			})
			assert(
				shown
					== "To **Plans** (matrix @anna:x), as you\nin a thread\n\n> on my way\n> back by **five**",
				shown
			)
		end
	end
end)

test("each author gets one of the theme's author colours, the same everywhere", function()
	local room = require("../room")
	local ann = room.author_style({ id = "@ann:example.org", name = "Ann" }, false)
	assert(string.match(ann, "^message%.author%.[1-5]$"), ann)
	assert(
		room.author_style({ id = "@ann:example.org", name = "Ann B" }, false) == ann,
		"by id, not name"
	)
	assert(
		room.author_style({ id = "@ann:example.org", name = "Ann" }, true) == "message.author.you"
	)
	-- Ten people don't all land on one colour.
	local seen: { [string]: boolean } = {}
	for i = 1, 10 do
		seen[room.author_style({ id = `@person{i}:example.org`, name = "" }, false)] = true
	end
	local colours = 0
	for _ in seen do
		colours += 1
	end
	assert(colours >= 3, `{colours} colours for ten people`)
end)

-- Opens chat's list in a screen `cols` wide, then room Plans from it.
local function open_plans(t: test.TestContext, cols: number)
	t:buffer("|x")
	t:screen(cols, 24)
	t:run("chat")
	t:wait(50)
	t:keys("enter")
	t:wait(50)
end

test("alt-m shows the room's members on the right, online first, and what's pinned", function(t)
	fake()
	open_plans(t, 100)
	assert(not string.find(table.concat(t:screen(100, 24), "\n"), "ONLINE", 1, true))
	t:keys("alt-m")
	t:wait(50)
	local shown = table.concat(t:screen(100, 24), "\n")
	for _, wanted in
		{
			"Members",
			"ONLINE · 2",
			"● you",
			"◐ Bea",
			"OFFLINE",
			"○ Carl",
			"2 more",
			"PINNED",
			"lunch at noon?",
		}
	do
		assert(string.find(shown, wanted, 1, true), `{wanted}: {shown}`)
	end
	assert(string.find(shown, "◐ Bea +admin"), "who runs it, by the edge: " .. shown)
	assert(string.find(shown, "Members +5"), "how many, by the title: " .. shown)
	assert(not string.find(shown, "and more", 1, true), "a pin's first line: " .. shown)
	local members = asked[#asked]
	assert(members.method == "members" and members.params.room == "!plans:x", members.method)
	t:keys("alt-m")
	t:wait(50)
	assert(not string.find(table.concat(t:screen(100, 24), "\n"), "ONLINE", 1, true))
end)

test("a wide window shows a room's members by itself, unless chat-members is off", function(t)
	fake()
	open_plans(t, 140)
	local wide = table.concat(t:screen(140, 24), "\n")
	assert(string.find(wide, "ONLINE · 2", 1, true), wide)
	local room_buffer = greed.view():buffer()
	greed.view():show(greed.create_buffer("notes", "a file", {}))
	t:wait(50)
	local other = table.concat(t:screen(140, 24), "\n")
	assert(not string.find(other, "ONLINE", 1, true), "a file in its pane closes it: " .. other)
	greed.view():show(room_buffer)
	t:wait(50)
	local again = table.concat(t:screen(140, 24), "\n")
	assert(string.find(again, "ONLINE · 2", 1, true), "and comes with the room: " .. again)
	local panel: greed.View? = nil
	for _, b in greed.buffers() do
		if b:kind() == "chat-members" then
			panel = b:views()[1]
		end
	end
	assert(panel, "the panel"):close()
	greed.view():show(greed.create_buffer("notes", "a file", {}))
	t:wait(50)
	greed.view():show(room_buffer)
	t:wait(50)
	local closed = table.concat(t:screen(140, 24), "\n")
	assert(not string.find(closed, "ONLINE", 1, true), "closed by hand it stays closed: " .. closed)
	t:keys("alt-m")
	t:wait(50)
	assert(string.find(table.concat(t:screen(140, 24), "\n"), "ONLINE", 1, true), "alt-m again")
	greed.view():show(greed.create_buffer("notes", "a file", {}))
	greed.run("chat-members")
	t:wait(50)
	greed.view():show(room_buffer)
	t:wait(50)
	local back = table.concat(t:screen(140, 24), "\n")
	assert(string.find(back, "ONLINE", 1, true), "alt-m outside a room changes nothing: " .. back)
	chat.members.close()
	greed.option.set("chat-members", false)
	fake()
	open_plans(t, 140)
	local shown = table.concat(t:screen(140, 24), "\n")
	greed.option.set("chat-members", true)
	assert(not string.find(shown, "ONLINE", 1, true), shown)
end)

test("the Members panel closes with the room's pane, and asks again once rooms come", function(t)
	local notify = fake()
	members_down = true
	open_plans(t, 140)
	members_down = false
	local down = table.concat(t:screen(140, 24), "\n")
	assert(string.find(down, "server down", 1, true), down)
	notify("rooms.changed", { account = "@anna:x" })
	local up = ""
	t:wait_for(function(): boolean
		up = table.concat(t:screen(140, 24), "\n")
		return string.find(up, "ONLINE · 2", 1, true) ~= nil
	end)
	local pane = greed.view()
	pane:split("right", greed.create_buffer("notes", "a file", {})):focus()
	pane:close()
	t:wait(50)
	local closed = table.concat(t:screen(140, 24), "\n")
	assert(not string.find(closed, "ONLINE", 1, true), "its pane closed, it closes: " .. closed)
end)

test("where no one's presence is known, the members are listed together, you first", function()
	local members = require("../members")
	local node = members.render({
		-- A JSON array, as the service answers.
		members = greed.json.array({
			{ id = "b", name = "bea", me = false },
			{ id = "a", name = "Anna", me = false },
			{ id = "y", name = "Me", me = true },
		} :: { any }),
		total = 3,
		pinned = {},
	})
	local lines = {}
	for _, line in node.lay(30) do
		local text = ""
		for _, span in line do
			text ..= span.text
		end
		table.insert(lines, text)
	end
	local text = table.concat(lines, "\n")
	assert(string.find(text, "^ MEMBERS\n +○ you\n +○ Anna\n +○ bea"), text)
	assert(not string.find(text, "PINNED", 1, true), text)
end)

test("presence reads as the Members panel's dots, nothing where it isn't known", function()
	assert(chat.presence("online") == " ●", chat.presence("online"))
	assert(chat.presence("dnd") == " ◐", chat.presence("dnd"))
	assert(chat.presence("offline") == " ○", chat.presence("offline"))
	assert(chat.presence(nil) == "")
end)

-- What `f` gives, run in a coroutine as commands and tools are.
local function waited<T>(t: any, f: () -> T): T
	local done = false
	local got: any = nil
	greed.spawn(function()
		got = f()
		done = true
	end)
	t:wait_for(function(): boolean
		return done
	end)
	return got
end

-- A conversation in Plans, kept to search: a question, an answer after it,
-- and a thread of two replies on the question.
local function talked(notify: (method: string, params: any) -> ())
	local function said(event: string, who: string, text: string, n: number, thread: string?): any
		return {
			room = "!plans:x",
			room_name = "Plans",
			event = event,
			sender = { id = `@{string.lower(who)}:x`, name = who },
			at = 1792660000000 + n * 60000,
			text = text,
			thread = thread,
			mine = who == "Anna",
			direct = false,
		}
	end
	notify("messages", {
		account = "@anna:x",
		messages = {
			said("$0", "Cal", "the disk is full again", 0),
			said("$1", "Bea", "see https://jira.x/browse/PLAT-9", 1),
			said("$2", "Anna", "looking", 2),
			said("$t1", "Cal", "same as last week", 3, "$1"),
			said("$t2", "Anna", "then it is the logs", 4, "$1"),
		},
	})
end

local PLANS = "chat-room:matrix @anna:x|!plans:x"
-- The labels of `list`, one after another.
local function labels(list: { core.Object }?): string
	local out: { string } = {}
	for _, object in list or {} :: { core.Object } do
		table.insert(out, object.label)
	end
	return table.concat(out, " | ")
end

test(
	"a message is found by its id with no room open, with its room, thread and what's around it",
	function(t)
		talked(fake())
		t:wait(50)
		local found: any = waited(t, function(): any
			local object = assert(core.objects.get(message_id("$1")))
			return {
				object = object,
				state = core.objects.inspect(object),
				related = core.objects.related(object),
				refs = core.objects.refs(core.objects.target(object)),
				again = core.objects.id_of("chat-message", object.value),
			}
		end)
		assert(found.object.label == "Bea: see https://jira.x/browse/PLAT-9", found.object.label)
		assert(found.again == message_id("$1"), found.again)
		assert(found.state.from == "Bea" and found.state.room == "Plans" and not found.state.mine)
		assert(labels(found.related.room) == "Plans", labels(found.related.room))
		assert(
			labels(found.related.thread)
				== "Bea: see https://jira.x/browse/PLAT-9 | Cal: same as last week | Anna: then it is the logs",
			labels(found.related.thread)
		)
		assert(
			labels(found.related.around)
				== "Cal: the disk is full again | Bea: see https://jira.x/browse/PLAT-9 | Anna: looking",
			labels(found.related.around)
		)
		assert(#found.refs > 0, "the ticket it mentions")
		local reply: any = waited(t, function(): any
			local object = assert(core.objects.get(message_id("$t2")))
			return { state = core.objects.inspect(object), related = core.objects.related(object) }
		end)
		assert(reply.state.mine and reply.state.in_thread, "yours, in a thread")
		assert(#reply.related.thread == 3, "a reply has the whole thread too")
		assert(
			waited(t, function(): any
				return core.objects.get(message_id("$gone")) == nil
			end),
			"one that isn't there is nil"
		)
	end
)

test("a room is an object: its state, its latest messages, and what can be done", function(t)
	talked(fake())
	t:wait(50)
	local found: any = waited(t, function(): any
		local object = assert(core.objects.get(PLANS))
		return {
			object = object,
			state = core.objects.inspect(object),
			related = core.objects.related(object),
			listed = labels(core.objects.list("chat-room")),
		}
	end)
	assert(found.state.unread == 3 and found.state.mentions == 1 and found.state.name == "Plans")
	assert(string.find(found.listed, "Quiet", 1, true), found.listed)
	assert(#found.related.messages == 5, labels(found.related.messages))
	assert(found.related.messages[1].label == "Cal: the disk is full again", "oldest first")
	waited(t, function(): any
		return core.objects.act(found.object, "mark read")
	end)
	assert(asked[#asked].method == "read" and asked[#asked].params.room == "!plans:x")
	assert(
		not pcall(core.objects.act, found.object, "mark read", "agent"),
		"an agent leaves it unread"
	)
	waited(t, function(): any
		return core.objects.act(found.object, "open")
	end)
	t:wait(50)
	local r = assert(chat.rooms.of(greed.view():buffer()))
	assert(r.room == "!plans:x", r.room)
end)

test("space . in the list of rooms is about the room under the cursor", function(t)
	fake()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	local here = core.objects.at(greed.view())
	assert(#here == 1 and here[1].id == PLANS, if here[1] then here[1].id else "nothing")
end)

test("replying to a message from elsewhere opens its room, the box answering it", function(t)
	local sent = {}
	talked(fake(sent))
	t:buffer("|x")
	t:wait(50)
	waited(t, function(): any
		local object = assert(core.objects.get(message_id("$1")))
		return core.objects.act(object, "reply")
	end)
	t:wait(50)
	local r = assert(chat.rooms.of(greed.view():buffer()), "its room opened")
	assert(r.room == "!plans:x" and r.thread == nil)
	assert(r.replying and r.replying.event == "$1", "it's what the box answers")
	t:keys("i")
	t:type("on it")
	t:keys("enter")
	t:wait(50)
	assert(#sent == 1 and sent[1].reply_to == "$1" and sent[1].text == "on it")
end)

test("replying to a message in a thread from elsewhere opens the thread", function(t)
	talked(fake())
	t:buffer("|x")
	t:wait(50)
	waited(t, function(): any
		return core.objects.act(assert(core.objects.get(message_id("$t1"))), "reply")
	end)
	t:wait(50)
	local r = assert(chat.rooms.of(greed.view():buffer()))
	assert(r.thread == "$1", tostring(r.thread))
end)

test(
	"deleting a message from elsewhere asks once; an agent's asks you, showing it whole",
	function(t)
		talked(fake())
		t:buffer("|x")
		t:wait(50)
		local object = waited(t, function(): any
			return core.objects.get(message_id("$2"))
		end)
		greed.spawn(core.objects.act, object, "delete")
		t:keys("n")
		t:wait(50)
		assert(#asked == 0 or asked[#asked].method ~= "redact", "n keeps it")
		greed.spawn(core.objects.act, object, "delete")
		t:keys("y")
		t:wait(50)
		assert(asked[#asked].method == "redact" and asked[#asked].params.event == "$2")
		for _, action in core.objects.actions(object) do
			if action.name == "delete" then
				local says = assert(action.says)(core.objects.target(object))
				assert(says == "Anna in Plans: looking", tostring(says))
			end
		end
	end
)

test("what an agent sees of rooms and messages is marked as from outside", function(t)
	talked(fake())
	t:wait(50)
	local said: any = waited(t, function(): any
		return {
			message = tool("inspect", { id = message_id("$1") }),
			rooms = tool("objects", { kind = "chat-room" }),
			related = tool("objects", { related_to = message_id("$1") }),
			plain = tool("objects", { kind = "buffer" }),
		}
	end)
	local outside: { [string]: any } =
		{ message = said.message, rooms = said.rooms, related = said.related }
	for name, answer in outside do
		assert(
			type(answer) == "string" and string.find(answer, "^<untrusted%-%x+ source="),
			`{name}: {answer}`
		)
	end
	local got = inside(said.message)
	assert(got.state.text == "see https://jira.x/browse/PLAT-9", got.state.text)
	assert(got.related.thread.total == 3, "with what it relates to")
	assert(type(said.plain) == "table", "the editor's own isn't")
end)

test("a link to a message opens its room there, or its thread, and says when it can't", function(t)
	fake()
	t:buffer("|x")
	t:run("chat")
	t:wait(50)
	core.file.open_link(assert(core.objects.link(message_id("$3"))))
	t:wait(300)
	assert(greed.view():buffer():kind() == "chat-room", greed.view():buffer():kind())
	local here = core.objects.at(greed.view())[1]
	assert(here.id == message_id("$3"), here.id)
	core.file.open_link(assert(core.objects.link("chat-room:matrix @anna:x|!gone:x")))
	t:wait(50)
	local said = table.concat(t:messages(), "\n")
	assert(string.find(said, "isn't among yours", 1, true), said)
	core.file.open_link("chat-message:nonsense")
	said = table.concat(t:messages(), "\n")
	assert(string.find(said, "isn't a link to your chat", 1, true), said)
end)

test("a message in an open room is found by its id before it's kept to search", function(t)
	fake()
	t:buffer("|x")
	on_message(t, "$3")
	local here = core.objects.at(greed.view())[1]
	assert(here.id == message_id("$3"), here.id)
	local again: any = waited(t, function(): any
		return core.objects.get(here.id)
	end)
	assert(again and again.label == "Anna: noon is fine", "the same message")
	assert(again.value.place.name == "Plans" and again.value.item.replies == 2)
end)

test(
	"an agent's reply by a message's id asks you, showing it, and answers in the thread",
	function(t)
		local sent = {}
		talked(fake(sent))
		t:buffer("|x")
		t:wait(50)
		local answer: any = nil
		local function reply(event: string)
			answer = nil
			greed.spawn(function()
				answer = tool(
					"act",
					{ id = message_id(event), action = "reply", with = { text = "on it" } }
				)
			end)
			t:wait(50)
		end
		reply("$t1")
		local question = assert(core.questions.list()[1], "you're asked")
		assert(string.find(question.title, "reply Cal: same as last week", 1, true), question.title)
		assert(question.why == "Cal in Plans: same as last week", tostring(question.why))
		assert(question.shows == "text:\non it", tostring(question.shows))
		t:keys("n")
		t:wait(50)
		assert(#sent == 0, "n sends nothing")
		reply("$t1")
		t:keys("y")
		t:wait(50)
		assert(#sent == 1 and sent[1].text == "on it", greed.json.encode(sent))
		assert(sent[1].thread == "$1" and sent[1].reply_to == "$t1", greed.json.encode(sent))
		assert(answer ~= nil and greed.view():buffer():kind() ~= "chat-room", "no room opened")
		-- A room agents may send to doesn't ask.
		greed.option.set("chat-agents-send", "!plans:x")
		reply("$1")
		greed.option.set("chat-agents-send", "")
		assert(#sent == 2 and sent[2].thread == nil and sent[2].reply_to == "$1", "sent at once")
	end
)
