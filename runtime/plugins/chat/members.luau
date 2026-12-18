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

-- What the panel shows: the room, and what its service said of it.
local state: { key: string?, room: string?, members: Members?, trouble: string? } = {}
local buffer: greed.Buffer? = nil
local view: core.UiView? = nil
-- Set off by alt-m, on again by it.
local hidden = false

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
		local everyone = table.clone(members.members)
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

-- The panel showing the members, if one does.
local function panel(): greed.View?
	local b = buffer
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

local function made(): (greed.Buffer, core.UiView)
	local b, v = buffer, view
	if b and b:valid() and v then
		return b, v
	end
	local new = greed.create_buffer("chat-members", "", { readonly = true })
	new:set_line_numbers(false)
	local mounted = ui.mount(new, function()
		return M.render(state.members, state.trouble)
	end, {}, { draw = false })
	new:set_kept(true)
	buffer, view = new, mounted
	return new, mounted
end

-- The members' count by the panel's title, once the service said it.
local function label()
	local shown, got = panel(), state.members
	if shown then
		shown:set_label(if got then tostring(got.total) else nil)
	end
end

-- Asks the room's service who's in it and redraws, unless another room
-- was shown meanwhile.
local function fetch(key: string, room: string)
	local can = backend.can[backend.split(key)]
	local got: any, why: string? = nil, "Its service doesn't list members."
	if can and can.members then
		got, why = accounts.ask(key, "members", { room = room })
	end
	if state.key ~= key or state.room ~= room then
		return
	end
	state.members, state.trouble = got, if got then nil else why or "can't list members"
	label()
	if view then
		view:redraw()
	end
end

--- Shows room `room` of account `key` in the panel, opening it.
function M.show(key: string, room: string)
	local b, mounted = made()
	if panel() == nil then
		greed.panel(b, { side = "right", width = WIDTH, title = M.TITLE, focus = false })
		label()
	end
	if state.key ~= key or state.room ~= room then
		state.key, state.room, state.members, state.trouble = key, room, nil, nil
		label()
		mounted:redraw()
		greed.spawn(fetch, key, room)
	end
end

--- Closes the panel.
function M.close()
	local shown = panel()
	if shown then
		shown:close()
	end
end

--- Shows the panel for the room in `window`, or closes it there; it stays
--- as asked until asked again.
function M.toggle(window: greed.View)
	local r = room.of(window:buffer())
	if panel() or r == nil then
		hidden = true
		M.close()
	else
		hidden = false
		M.show(r.account, r.room)
	end
end

-- The room focused, when its panel should follow it.
local function follow(window: greed.View)
	if not window:is_pane() then
		return
	end
	local r = room.of(window:buffer())
	if r == nil or r.thread then
		return
	end
	local _, cols = window:size()
	local wide = (cols or 0) + (if panel() then WIDTH else 0) >= 120
	if panel() or (greed.option.get("chat-members") and wide and not hidden) then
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
	if event.view == greed.view() then
		follow(event.view)
	end
end)

return M
