-- A conversation with an agent in another session, shown in this one: what
-- was said, followed as it goes, and a prompt to go on in it. What you ask
-- your assistant shows here, so you never have to go to its session.

local greed = require("@greed")
local core = require("@core")
local hub = require("@hub")
local markdown = require("@markdown")
local picker = require("@picker")

local M = {}

local KIND = "assistant"

--- How long changes gather before they're drawn, in milliseconds.
M.DRAW = 50

--- Following a conversation and calling its session's methods. Tests put
--- theirs in their place.
M.stream = hub.stream
M.call = hub.call

--- The status of the session at `place`. Tests put theirs in its place.
function M.status(place: hub.Place): { [string]: any }
	return hub.machine()[place.session] or {}
end

type Shown = {
	buffer: greed.Buffer,
	view: greed.View?,
	place: hub.Place,
	id: string,
	title: string,
	-- What the conversation has so far, as conversations.luau sends it, and
	-- its state.
	entries: { { [string]: any } },
	state: { [string]: any },
	-- Why it isn't followed any more.
	ended: string?,
	child: greed.Child?,
	drawing: boolean,
}

-- The conversations shown, by their buffer.
local shown: { [number]: Shown } = {}

-- What the agent of the conversation asks you now, if anything: its session
-- may have other questions, for other agents.
local function asking(s: Shown): hub.Asked?
	local status = M.status(s.place)
	local agents: { any } = status.agents or {}
	local questions: { hub.Asked } = status.asking or {}
	for _, one in agents do
		if one.id == s.id then
			for _, asked in questions do
				if asked.id == one.asked_by then
					return asked
				end
			end
		end
	end
	return nil
end

-- The permission the conversation waits for, which its session shows in its
-- transcript, if any: the oldest, as they're answered in order.
local function permission(s: Shown): { [string]: any }?
	if s.ended or s.state.status ~= "waiting" then
		return nil
	end
	for _, entry in s.entries do
		if entry.permission and entry.chosen == nil then
			return entry.permission
		end
	end
	return nil
end

-- An entry as it's shown; nil for what isn't, like its thoughts.
local function text_of(entry: { [string]: any }): string?
	local text = core.text.trim(tostring(entry.text or ""))
	local tool: { [string]: any }? = entry.tool
	if entry.kind == "user" then
		return `**You:** {text}`
	elseif entry.kind == "agent" and text ~= "" then
		return text
	elseif tool then
		local failed = if tool.status == "failed" then " (failed)" else ""
		return `· {core.text.visible(tostring(tool.title))}{failed}`
	elseif entry.kind == "note" then
		return `· {text}`
	elseif entry.permission and entry.chosen == nil then
		return `● asks: {core.text.visible(tostring(entry.permission.title))}`
	end
	return nil
end

-- What's under the conversation: what it does or waits for now, and the keys.
local function foot(s: Shown): string
	local asked = asking(s)
	if s.ended then
		return `{s.ended} · o goes to its session · q closes`
	elseif permission(s) then
		return "a answers · o goes to its session · q closes"
	elseif asked then
		return `● {core.text.visible(asked.title)}\n\na answers · o goes to its session · q closes`
	elseif s.state.status == "working" or #s.entries == 0 then
		return "working… · o goes to its session · q closes"
	end
	local failed = if s.state.failed then `failed: {s.state.failed}\n\n` else ""
	return `{failed}enter asks more · o goes to its session · q closes`
end

local function draw(s: Shown)
	local buffer = s.buffer
	if not buffer:valid() then
		return
	end
	local parts: { string } = {}
	for _, entry in s.entries do
		local text = text_of(entry)
		if text then
			table.insert(parts, text)
		end
	end
	local said = table.concat(parts, "\n\n")
	local all = `{said}\n\n{foot(s)}\n`
	-- Whoever reads at the end goes on there; who scrolled up stays.
	local at_end: { greed.View } = {}
	for _, view in buffer:views() do
		if view:cursor() >= buffer:len() - 1 then
			table.insert(at_end, view)
		end
	end
	buffer:set_readonly(false)
	buffer:edit(function(e)
		e:replace(0, buffer:len(), all)
	end)
	buffer:set_readonly(true)
	buffer:decorate("assistant", { { from = #said, to = #all, style = "comment" } })
	for _, view in at_end do
		view:set_cursor(buffer:len())
	end
end

-- Draws `s` soon, once for a burst of changes.
local function draw_soon(s: Shown)
	if s.drawing then
		return
	end
	s.drawing = true
	greed.spawn(function()
		greed.sleep(M.DRAW)
		s.drawing = false
		draw(s)
	end)
end

-- Takes in `change`, as `agent/follow` sends one.
local function take(s: Shown, change: any)
	if type(change) ~= "table" then
		return
	end
	local from = tonumber(change.from) or 1
	for i = #s.entries, from, -1 do
		table.remove(s.entries, i)
	end
	local new: { any } = change.entries or {}
	table.move(new, 1, #new, #s.entries + 1, s.entries)
	s.state = change.session or s.state
	draw_soon(s)
end

-- Follows the conversation `s` shows, from its start.
local function follow(s: Shown)
	s.entries, s.state, s.ended = {}, {}, nil
	local child, why = M.stream(s.place, { "follow", s.id }, function(change)
		take(s, change)
	end, function(ended: string?)
		s.child = nil
		s.ended = ended or "the conversation ended"
		draw_soon(s)
	end)
	s.child = child
	if child == nil then
		s.ended = why or "can't follow it"
	end
end

--- Shows the conversation `id` of the session at `place`, called `title`, in
--- a panel, or goes to where it shows, following it again when that ended.
function M.open(place: hub.Place, id: string, title: string)
	for _, s in shown do
		if s.id == id and s.place.session == place.session and s.view then
			s.view:focus()
			if s.ended then
				-- Its session started again, and the id may be another
				-- conversation's now.
				s.title = title
				s.buffer:set_name(title)
				s.view:set_title(title)
				follow(s)
				draw(s)
			end
			return
		end
	end
	local buffer = greed.create_buffer(KIND, "", { readonly = true, language = "markdown" })
	buffer:set_name(title)
	buffer:set_line_numbers(false)
	-- All of it is written again at every change.
	buffer:forget_history()
	local s: Shown = {
		buffer = buffer,
		place = place,
		id = id,
		title = title,
		entries = {},
		state = {},
		drawing = false,
	}
	shown[buffer:id()] = s
	draw(s)
	local view = greed.panel(buffer, { side = "right", width = "45%", title = title })
	s.view = view
	view:set_cursor(buffer:len())
	follow(s)
	draw(s)
end

-- Closed, it isn't followed any more; the conversation goes on.
greed.on("view.closed", function(event: greed.ViewClosed)
	for id, s in shown do
		if s.view and s.view:id() == event.view then
			shown[id] = nil
			if s.child then
				s.child:kill()
			end
		end
	end
end)

-- What it asks you comes with its session's status.
hub.on_changed(function()
	for _, s in shown do
		draw_soon(s)
	end
end)

-- The conversation in the focused view.
local function here(): Shown?
	return shown[greed.view():buffer():id()]
end

greed.command({
	name = "assistant-more",
	doc = "Ask more in the conversation with your assistant, or on a link, open it",
	run = function()
		local s = here()
		local link = if s then markdown.link_at(s.buffer, greed.view():cursor()) else nil
		if link then
			core.file.open_link(link)
			return
		end
		local text = if s and not s.ended then core.prompt.ask(`Ask {s.title}`) else nil
		-- Once it ended, its id may be another conversation's.
		if s and s.ended then
			greed.echo(`can't ask more: {s.ended}`)
		elseif s and text and core.text.trim(text) ~= "" then
			local _, why = M.call(s.place, "agent/send", { id = s.id, text = text })
			if why then
				greed.echo(`can't ask: {why}`)
			end
		end
	end,
})

-- Asks you to pick one of the answers to `asked`, which the conversation
-- `s` waits for, and sends it there.
local function allow(s: Shown, asked: { [string]: any })
	-- The whole of what you'd allow, and why it wasn't allowed already.
	local locations: { string } = asked.locations or {}
	local about: { string } = {}
	for _, part in
		{
			asked.flagged or "",
			asked.command or "",
			asked.url or "",
			asked.preview or "",
			table.concat(locations, "\n"),
		}
	do
		if part ~= "" then
			table.insert(about, tostring(part))
		end
	end
	local options: { any } = asked.options or {}
	local items: { picker.Item } = {}
	for _, option in options do
		table.insert(items, { label = option.name, value = option.id, kind = option.kind })
	end
	local function preview(): picker.Preview?
		return { text = core.text.visible(table.concat(about, "\n\n")) }
	end
	picker.pick(core.text.visible(tostring(asked.title)), items, function(item)
		local confirmed: boolean? = nil
		if asked.firm and not string.match(tostring(item.kind), "^reject") then
			greed.echo(`{item.label}: sure? y/n`)
			confirmed = greed.next_key() == "y"
			greed.echo("")
			if not confirmed then
				return
			end
		end
		local _, why = M.call(s.place, "agent/answer", {
			id = s.id,
			question = asked.id,
			option = item.value,
			confirmed = confirmed,
		})
		if why then
			greed.echo(`can't answer: {why}`)
		end
	end, { preview = if #about > 0 then preview else nil })
end

greed.command({
	name = "assistant-answer",
	doc = "Answer what your assistant asks you",
	run = function()
		local s = here()
		local asked = if s then asking(s) else nil
		local permitted = if s then permission(s) else nil
		if s and permitted then
			allow(s, permitted)
		elseif s and asked then
			hub.answer_here(s.place, asked)
		else
			greed.echo("it asks nothing now")
		end
	end,
})

core.risk.editor_command("assistant-answer", "answers for the user what an agent asked them")

greed.command({
	name = "assistant-open",
	doc = "Go to the session of the conversation shown here",
	run = function()
		local s = here()
		if s then
			hub.go_to_agent({
				session = s.place.session,
				via = s.place.via,
				agent = { id = s.id },
			})
		end
	end,
})

greed.keymap.bind({ kind = KIND }, {
	enter = "assistant-more",
	a = "assistant-answer",
	o = "assistant-open",
	q = "quit",
})

core.about.kind(KIND, function(): string
	return "a conversation with the user's assistant, an agent in a session of its own"
end)
core.outside.kind(KIND, "an agent's answers, which quote what it read")

return M
