-- The Members panel on the right of a room: who's in it, online first
-- where the service says, those who run it marked, and what's pinned. It
-- follows the room focused.

local greed = require("@greed")
local core = require("@core")
local backend = require("./backend")
local accounts = require("./accounts")
local room = require("./room")

local ui = core.ui

local M = {}

export type Member = {
	id: string,
	name: string,
	presence: string?,
	role: string?,
	me: boolean,
}

export type Members = {
	members: { Member },
	total: number,
	pinned: { { event: string, text: string } },
}

--- The panel's title.
M.TITLE = "Members"

-- How many of those offline, or of all where no one's presence is known,
-- are listed before "N more".
local SHOWN = 12

local WIDTH = 30

greed.option.define({
	name = "chat-members",
	doc = "Whether a room shows its Members panel on the right, in a window at least 120 columns wide",
	default = true,
})

-- A project's Members panel: the room it shows and what its service said
-- of it. Each project has its own, as each has its own panels.
type Panel = {
	key: string?,
	room: string?,
	members: Members?,
	trouble: string?,
	buffer: greed.Buffer?,
	view: core.UiView?,
	-- Set by alt-m or closing the panel by hand, off again by alt-m.
	hidden: boolean,
	-- The panel's view while it's open, and whether M.close is closing it.
	shown_id: number?,
	closing: boolean,
	-- The pane of the room the panel shows.
	room_pane: number?,
}

local panels: { [number]: Panel } = {}

-- The current project's.
local function here(): Panel
	local id = greed.project.current().id
	local p = panels[id]
	if p == nil then
		local made: Panel = {
			key = nil,
			room = nil,
			members = nil,
			trouble = nil,
			buffer = nil,
			view = nil,
			hidden = false,
			shown_id = nil,
			closing = false,
			room_pane = nil,
		}
		panels[id] = made
		p = made
	end
	return p
end

--- A dot for whether someone's around: green online, amber away or busy,
--- faint when offline or not known.
function M.dot(presence: string?): core.UiSpan
	if presence == "online" then
		return ui.span("● ", "ui.state.ok")
	elseif presence == "away" or presence == "dnd" then
		return ui.span("◐ ", "ui.state.busy")
	end
	return ui.span("○ ", "ui.faint")
end

local function member_spans(m: Member): { core.UiSpan }
	return { ui.span(" "), M.dot(m.presence), ui.span(if m.me then "you" else m.name) }
end

local function member_meta(m: Member): { core.UiSpan }
	local said = m.role
	if said == nil and (m.presence == "away" or m.presence == "dnd") then
		said = m.presence
	end
	return { ui.span(said or "", "ui.faint") }
end

local function heading(text: string, count: number?): core.UiNode
	return ui.line({
		ui.span(" " .. string.upper(text), "ui.panel.title"),
		ui.span(if count then ` · {count}` else "", "ui.panel.title"),
	})
end

-- Those listed, the first `SHOWN`, and a line for the rest.
local function some(parts: { core.UiNode }, list: { Member }, more: number)
	local shown: { Member } = {}
	for i = 1, math.min(#list, SHOWN) do
		table.insert(shown, list[i])
	end
	table.insert(parts, ui.list(shown, member_spans, { meta = member_meta, cut = true }))
	local rest = more + #list - #shown
	if rest > 0 then
		table.insert(parts, ui.line({ ui.span(`   {rest} more`, "ui.faint") }))
	end
end

--- What the panel draws for `members`: online and offline apart where
--- presence is known, else everyone together, then what's pinned.
function M.render(members: Members?, trouble: string?): core.UiNode
	if trouble then
		return ui.text(" " .. trouble, "diagnostic.error")
	end
	if members == nil then
		return ui.text(" …", "ui.faint")
	end
	local parts: { core.UiNode } = {}
	local online: { Member }, offline: { Member } = {}, {}
	local known = false
	for _, m in members.members do
		known = known or m.presence ~= nil
		if m.me or (m.presence ~= nil and m.presence ~= "offline") then
			table.insert(online, m)
		else
			table.insert(offline, m)
		end
	end
	-- Those not listed, in a room bigger than what the service gives.
	local unlisted = math.max(members.total - #members.members, 0)
	if known then
		table.insert(parts, heading("online", #online))
		table.insert(parts, ui.list(online, member_spans, { meta = member_meta, cut = true }))
		table.insert(parts, ui.gap())
		table.insert(parts, heading("offline"))
		some(parts, offline, unlisted)
	else
		-- A list from the service is a JSON array, which won't clone.
		local everyone = table.move(members.members, 1, #members.members, 1, {})
		-- You first, then by name.
		table.sort(everyone, function(a: Member, b: Member): boolean
			if a.me ~= b.me then
				return a.me
			end
			return string.lower(a.name) < string.lower(b.name)
		end)
		table.insert(parts, heading("members"))
		some(parts, everyone, unlisted)
	end
	if #members.pinned > 0 then
		table.insert(parts, ui.gap())
		table.insert(parts, heading("pinned"))
		for _, pin in members.pinned do
			local first = "   " .. (string.match(pin.text, "^[^\n]*") or "")
			table.insert(parts, {
				lay = function(cells: number): { { core.UiSpan } }
					return { { ui.span(core.text.clip(first, cells)) } }
				end,
			})
		end
	end
	return ui.column(parts)
end

-- The view showing `p`'s members, if one does.
local function panel(p: Panel): greed.View?
	local b = p.buffer
	if b == nil or not b:valid() then
		return nil
	end
	for _, shown in b:views() do
		if not shown:is_pane() then
			return shown
		end
	end
	return nil
end

local function made(p: Panel): (greed.Buffer, core.UiView)
	local b, v = p.buffer, p.view
	if b and b:valid() and v then
		return b, v
	end
	local new = greed.create_buffer("chat-members", "", { readonly = true })
	new:set_line_numbers(false)
	local mounted = ui.mount(new, function()
		return M.render(p.members, p.trouble)
	end, {}, { draw = false })
	new:set_kept(true)
	p.buffer, p.view = new, mounted
	return new, mounted
end

-- The members' count by the panel's title, once the service said it.
local function label(p: Panel)
	local shown, got = panel(p), p.members
	if shown then
		shown:set_label(if got then tostring(got.total) else nil)
	end
end

-- Asks the room's service who's in it and redraws, unless another room
-- was shown meanwhile.
local function fetch(p: Panel, key: string, room: string)
	local can = backend.can[backend.split(key)]
	local got: any, why: string? = nil, "Its service doesn't list members."
	if can and can.members then
		got, why = accounts.ask(key, "members", { room = room })
	end
	if p.key ~= key or p.room ~= room then
		return
	end
	p.members, p.trouble = got, if got then nil else why or "can't list members"
	label(p)
	if p.view then
		p.view:redraw()
	end
end

--- Shows room `room` of account `key` in the project's panel, opening it.
--- It asks the service again when it opens.
function M.show(key: string, room: string)
	local p = here()
	local b, mounted = made(p)
	local opened = panel(p) == nil
	if opened then
		p.shown_id =
			greed.panel(b, { side = "right", width = WIDTH, title = M.TITLE, focus = false }):id()
		label(p)
	end
	local moved = p.key ~= key or p.room ~= room
	if moved then
		p.key, p.room, p.members = key, room, nil
		label(p)
	end
	if moved or opened then
		p.trouble = nil
		mounted:redraw()
		greed.spawn(fetch, p, key, room)
	end
end

local function close(p: Panel)
	local shown = panel(p)
	if shown then
		p.closing = true
		shown:close()
		p.closing = false
	end
end

--- Closes the project's panel. Closed this way it comes back with the
--- next room focused; closed by hand (`alt-m`, closing its view) it stays
--- away.
function M.close()
	close(here())
end

--- Shows the panel for the room in `window`, or closes it there; it stays
--- as asked until asked again.
function M.toggle(window: greed.View)
	local p = here()
	local r = room.of(window:buffer())
	if r == nil then
		greed.echo("the Members panel is for a room")
	elseif panel(p) then
		p.hidden = true
		close(p)
	else
		p.hidden = false
		p.room_pane = window:id()
		M.show(r.account, r.room)
	end
end

-- Whether there's room for the panel by itself: the window is 120 columns
-- or more (or, before the client said its size, the room's pane and the
-- panel together are).
local function wide(p: Panel, window: greed.View): boolean
	local size = greed.client.current().size
	if size then
		return size.width >= 120
	end
	local _, cols = window:size()
	return (cols or 0) + (if panel(p) then WIDTH else 0) >= 120
end

-- Whether the room's pane is in the tab shown.
local function room_shown(p: Panel): boolean
	for _, pane in greed.tab.current().panes do
		if pane:id() == p.room_pane then
			return true
		end
	end
	return false
end

-- The room focused, when its panel should follow it; the panel closes
-- when the pane of the room it shows goes to something else, or out of
-- sight with its tab.
local function follow(window: greed.View)
	if not window:is_pane() then
		return
	end
	local p = here()
	local r = room.of(window:buffer())
	if r == nil then
		if window:id() == p.room_pane or not room_shown(p) then
			close(p)
		end
		return
	end
	if r.thread then
		return
	end
	if panel(p) or (greed.option.get("chat-members") and wide(p, window) and not p.hidden) then
		p.room_pane = window:id()
		M.show(r.account, r.room)
	end
end

greed.on("view.focused", function(event: greed.ViewFocused)
	follow(event.view)
end)
-- A room opened before its view was drawn gets it once it is.
greed.on("view.resized", function(event: greed.ViewResized)
	if event.view == greed.view() then
		follow(event.view)
	end
end)
greed.on("selection.changed", function(event: greed.SelectionChanged)
	if event.view == greed.view() or event.view:id() == here().room_pane then
		follow(event.view)
	end
end)
greed.on("view.closed", function(event: greed.ViewClosed)
	for _, p in panels do
		if event.view == p.shown_id then
			p.shown_id = nil
			p.hidden = p.hidden or not p.closing
		elseif event.view == p.room_pane then
			p.room_pane = nil
			close(p)
		end
	end
end)
-- An account that couldn't say who's in a room may be able to once its
-- rooms come.
backend.on_rooms(function(key: string)
	for _, p in panels do
		local r = p.room
		if key == p.key and r and p.trouble and panel(p) then
			p.trouble = nil
			greed.spawn(fetch, p, key, r)
		end
	end
end)

return M
