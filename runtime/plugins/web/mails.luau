-- Your mail on the page, for devices that may see it: what a search finds,
-- a thread to read, and marking, archiving and trashing it. All of it goes
-- through the mail plugin's view of the mail service, as the editor's list
-- does, so the accounts and their passwords stay where they are. A message's
-- HTML goes as the text it reads as: nothing in it is loaded.

local greed = require("@greed")
local mail = require("@mail")
local pieces = require("./pieces")

local backend = mail.backend

local M = {}

--- How a message reaches a connection, and which connections see the mail;
--- init.luau puts its own in.
M.page = {
	send = function(_connection: number, _message: { [string]: any }) end,
	connections = function(): { number }
		return {}
	end,
}

--- How many messages a list finds at first, and at most when more is asked
--- for; a thread's are one row.
M.SOME = 50
M.MOST = 500

--- The most text of one message, and of a whole thread, that's sent, in
--- bytes, with what its links lead to. A link longer than `LINK_MOST` shows
--- as text.
M.LONGEST = 200 * 1024
M.THREAD_MOST = 500 * 1024
M.LINK_MOST = 4096

-- How wide HTML is laid out, in cells: wide enough that a paragraph is one
-- line, which the page wraps to its own width.
local WIDE = 1000

-- How long, in ms, the mail may go on changing before the page hears of it: a
-- sync says each step.
local SETTLES = 300

--- Whether there's mail on this machine.
function M.there(): boolean
	return backend.configured()
end

-- What the page hears about the mail as a whole: the searches to pick from,
-- each with how many unread it finds, and what keeps accounts from syncing.
local function message(): { [string]: any }
	local searches: { any } = {}
	for _, saved in mail.searches do
		table.insert(searches, {
			name = saved.name,
			query = saved.query,
			unread = mail.count_unread(saved.query),
		})
	end
	return {
		type = "mails",
		searches = greed.json.array(searches),
		stuck = greed.json.array(backend.stuck_lines()),
	}
end

-- Tells each connection that sees the mail that it changed.
local function tell()
	if #M.page.connections() == 0 then
		return
	end
	local now = message()
	-- Counting waited on the mail service: who sees the mail is asked after.
	for _, connection in M.page.connections() do
		M.page.send(connection, now)
	end
end

local waiting = false

-- Tells once for what changes in a moment.
local function changed()
	if waiting or #M.page.connections() == 0 then
		return
	end
	waiting = true
	greed.spawn(function()
		greed.sleep(SETTLES)
		waiting = false
		tell()
	end)
end

backend.on_changed(changed)
backend.on_busy(changed)

--- Sends how the mail stands to those who see it, one of them just signed
--- in. Waits.
function M.welcome()
	if M.there() then
		tell()
	end
end

type Asked = { [string]: any }

-- The keys `asked` names, or nil.
local function keys_of(asked: Asked): { string }?
	if type(asked.keys) ~= "table" or #asked.keys == 0 then
		return nil
	end
	local keys: { string } = {}
	for _, key in asked.keys do
		table.insert(keys, tostring(key))
	end
	return keys
end

-- The threads a search finds, newest first, and whether there are `more`.
local function list(asked: Asked): (any, string?)
	local parsed, problem = mail.query(tostring(asked.query or mail.START))
	if parsed == nil then
		return nil, problem
	end
	local most = math.clamp(math.floor(tonumber(asked.most) or M.SOME), 1, M.MOST)
	parsed.view.limit = most + 1
	local found, why = mail.search(parsed)
	if found == nil then
		return nil, why or "the mail can't be searched now"
	end
	local more = #found > most
	if more then
		table.remove(found)
	end
	local rows: { any } = {}
	for _, row in mail.threads(found) do
		table.insert(rows, {
			key = row.key,
			from = mail.who(row.from),
			subject = row.subject,
			date = row.date,
			unread = row.unread,
			flagged = row.flagged,
			tags = mail.tag_text(row.tags),
			attached = row.attached,
			found = greed.json.array(row.found or { row.key }),
		})
	end
	return { rows = greed.json.array(rows), more = more and most < M.MOST }
end

-- A line as the page gets it: its text, or spans when some are styled or
-- lead somewhere.
type Span = { text: string, style: string?, link: string? }
type Line = string | { Span }

-- What `one` says, a line each, the same as plain text, and how many bytes
-- each line takes: every link in it brings what it leads to.
local function lines_of(one: mail.Message): ({ Line }, { string }, { number })
	local lines: { Line }, texts: { string }, sizes: { number } = {}, {}, {}
	local rendered = if one.html then backend.get().render(one.key, WIDE) else nil
	if rendered then
		for _, line in rendered.lines do
			local spans: { Span }, said: { string } = {}, {}
			local styled, size = false, 1
			for _, span in line do
				local link = if span.link then rendered.links[span.link + 1] else nil
				if link and #link > M.LINK_MOST then
					link = nil
				end
				local says = span.text
				-- The space that sets a table's columns apart is as wide as
				-- it's laid out.
				if span.style ~= "code" then
					says = string.gsub(says, "    +", "   ")
				end
				styled = styled or span.style ~= nil or link ~= nil
				size += #says + (if link then #link else 0)
				table.insert(spans, { text = says, style = span.style, link = link })
				table.insert(said, says)
			end
			local text = table.concat(said)
			table.insert(texts, text)
			table.insert(sizes, size)
			table.insert(lines, if styled then spans else text)
		end
		return lines, texts, sizes
	end
	local text = string.gsub(one.text or "", "\r\n", "\n")
	for line in string.gmatch(text .. "\n", "(.-)\n") do
		table.insert(texts, line)
		table.insert(sizes, #line + 1)
		table.insert(lines, line)
	end
	return lines, texts, sizes
end

-- The text of `one` in parts, those it quotes apart, cut after `most` bytes;
-- how many it took, and whether it was cut.
local function parts_of(one: mail.Message, most: number): ({ any }, number, boolean)
	local lines, texts, sizes = lines_of(one)
	local last, size = 0, 0
	for i, its in sizes do
		size += its
		if size > most then
			break
		end
		last = i
	end
	local parts: { any } = {}
	local function part(from: number, to: number, quoted: boolean)
		to = math.min(to, last)
		if from <= to then
			table.insert(parts, {
				quoted = quoted,
				lines = greed.json.array(table.move(lines, from, to, 1, {})),
			})
		end
	end
	local rest = 1
	for _, run in mail.quoted_runs(texts) do
		part(rest, run.from - 1, false)
		part(run.from, run.to, true)
		rest = run.to + 1
	end
	part(rest, #lines, false)
	return parts, math.min(size, most), last < #lines
end

-- The thread `named` is in, by a message's key here or its Message-ID, as
-- links have either. Reading it marks it read, as in the editor.
local function read(named: string): (any, string?)
	local thread, why = backend.get().thread(named)
	if thread == nil then
		local key, trouble = backend.get().find(named)
		if key then
			thread, why = backend.get().thread(key)
		else
			why = trouble or why
		end
	end
	if thread == nil then
		return nil, why or "that mail isn't here: it may not have synced yet"
	end
	local left = M.THREAD_MOST
	local messages: { any } = {}
	-- The latest first, so what's cut is the oldest.
	for i = #thread.messages, 1, -1 do
		local one = thread.messages[i]
		local parts, size, cut = parts_of(one, math.min(M.LONGEST, left))
		left -= size
		local attached: { any } = {}
		for n, a in one.attachments do
			table.insert(attached, { index = n - 1, name = a.name, mime = a.mime, size = a.size })
		end
		table.insert(messages, 1, {
			key = one.key,
			from = one.from,
			who = mail.who(one.from),
			to = one.to,
			cc = if one.cc ~= "" then one.cc else nil,
			date = one.date,
			unread = one.unread,
			-- Its text hasn't come from the server yet.
			coming = one.text == nil and not one.html,
			parts = greed.json.array(parts),
			cut = cut,
			attached = greed.json.array(attached),
		})
	end
	if mail.any(thread, "unread") then
		backend.get().act({ thread.key }, "read")
	end
	return {
		key = thread.key,
		subject = thread.subject,
		flagged = mail.any(thread, "flagged"),
		messages = greed.json.array(messages),
	}
end

-- What the page may do to mail. Nothing here deletes for good.
local ACTIONS = { "read", "unread", "flag", "unflag", "archive", "trash" }

local function act(asked: Asked): (any, string?)
	local keys = keys_of(asked)
	if keys == nil or table.find(ACTIONS, asked.action) == nil then
		return nil, "Greed doesn't know that"
	end
	local count, why, in_trash, undo = backend.get().act(keys, asked.action)
	if count == nil then
		return nil, why or "it couldn't be changed"
	elseif in_trash and in_trash > 0 then
		return nil, "it's in the trash already; deleting it for good is done in Greed"
	end
	return { changed = count, undo = undo }
end

-- The piece of thing number `index` attached to message `key` from byte
-- `from` on, and the size of it all.
local function file(asked: Asked): (any, string?)
	local index = math.floor(tonumber(asked.index) or 0)
	local path, why = backend.get().attachment(tostring(asked.key), index)
	if path == nil then
		return nil, why
	end
	return pieces.of_file(path, asked.from)
end

--- Does what the page asks of the mail for `connection`: `{ type = "mail",
--- n, what }`, `what` being `list` (`query`, and `most` messages), `read`
--- (the thread `key` is in), `act` (`action` on the messages `keys`), `undo`
--- (the change `undo` numbers, as `act` gave), `sync`, or `file` (`key`, `index`, `from` that many
--- bytes in). It hears `{ type = "mail", n, got }` or `why` not.
function M.asked(connection: number, asked: Asked)
	local what = asked.what
	local got: any, why: string? = nil, nil
	if not M.there() then
		why = "there's no mail on this machine"
	elseif what == "list" then
		got, why = list(asked)
	elseif what == "read" then
		got, why = read(tostring(asked.key))
	elseif what == "act" then
		got, why = act(asked)
	elseif what == "undo" then
		local number = tonumber(asked.undo)
		if number then
			got, why = backend.get().undo(number)
		else
			why = "nothing to undo"
		end
	elseif what == "sync" then
		backend.get().sync()
		got = true
	elseif what == "file" then
		got, why = file(asked)
	else
		why = "Greed doesn't know that"
	end
	M.page.send(connection, {
		type = "mail",
		n = asked.n,
		got = if why then nil elseif got == nil then true else got,
		why = why,
	})
end

return M
