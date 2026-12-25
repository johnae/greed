-- Reviewing actions that destroy or stop something before they run: a
-- float listing each, what it will do (the command it runs) and a warning
-- where one is due (production), every one ticked. `space` ticks or
-- unticks the one at the cursor, `a` ticks them all, `enter` runs the
-- ticked ones and `esc` (or `q`) runs none.

local greed = require("@greed")
local keys = require("./keys")

local M = {}

--- One thing to run: what it is, what it will do, a warning, and the
--- whole of it (`shows`), drawn in full under the list.
export type Item = { label: string, says: string?, warning: string?, shows: string? }

type Open = {
	view: greed.View,
	items: { Item },
	ticked: { boolean },
	done: greed.Signal,
}

-- What each client is reviewing, by its id.
local opened: { [number]: Open } = {}

-- Lines above the items.
local HEADER = 2

-- The lines under the list showing what items `shows` in full: below it,
-- so a line of the list stays one item to tick.
local function shown(items: { Item }): { string }
	local lines: { string } = {}
	for i, item in items do
		local shows = item.shows
		if shows then
			table.insert(lines, "")
			table.insert(lines, if #items > 1 then `{i}. {item.label}` else item.label)
			table.insert(lines, "")
			for _, line in string.split(shows, "\n") do
				table.insert(lines, `  {line}`)
			end
		end
	end
	return lines
end

local function draw(o: Open)
	local lines = { "enter runs what's ticked · space ticks · a all · esc none", "" }
	for i, item in o.items do
		local line = `{if o.ticked[i] then "[x]" else "[ ]"} {item.label}`
		if item.says then
			line ..= `   {item.says}`
		end
		if item.warning then
			line ..= `   ({item.warning})`
		end
		table.insert(lines, line)
	end
	local below = shown(o.items)
	table.move(below, 1, #below, #lines + 1, lines)
	local buffer = o.view:buffer()
	local cursor = o.view:cursor()
	buffer:set_readonly(false)
	buffer:edit(function(e)
		e:replace(0, buffer:len(), table.concat(lines, "\n"))
	end)
	buffer:set_readonly(true)
	local marks: { greed.Mark } = { { from = 0, to = buffer:line_end(0), style = "comment" } }
	for i, item in o.items do
		if item.warning then
			local line = HEADER + i - 1
			marks[#marks + 1] =
				{ from = buffer:line_start(line), to = buffer:line_end(line), style = "error" }
		end
	end
	buffer:decorate("review", marks)
	o.view:set_cursor(math.clamp(cursor, buffer:line_start(HEADER), buffer:len()))
end

local function mine(): Open?
	return opened[greed.client.id()]
end

-- Closes `o`, unless it's answered already.
local function finish(o: Open, ran: boolean)
	local open = false
	for client, other in opened do
		if other == o then
			opened[client] = nil
			open = true
		end
	end
	if not open then
		return
	end
	if o.view:valid() then
		o.view:close()
	end
	o.done:send(if ran then o.ticked else false)
end

type Wrap = (what: string, review: () -> { boolean }?, close: () -> ()) -> { boolean }?

-- What runs the reviews of agents' actions (core.actions.around_review).
local around: Wrap? = nil

--- See core.actions.around_review.
function M.around(wrap: Wrap): () -> ()
	around = wrap
	return function()
		if around == wrap then
			around = nil
		end
	end
end

-- A review asked for: what's open for it, and whether it's taken back.
type Asked = { open: Open?, gone: boolean }

-- Shows the review `asked` for, as M.ask says, unless it's taken back first.
local function show(title: string, items: { Item }, unasked: boolean?, asked: Asked): { boolean }?
	if unasked then
		keys.wait_while_typing()
	end
	if asked.gone then
		return nil
	end
	local current = mine()
	if current then
		finish(current, false)
	end
	local buffer = greed.create_buffer("review", "", { readonly = true })
	local o: Open = {
		view = greed.float(buffer, {
			title = title,
			width = "80%",
			height = math.min(#items + #shown(items) + HEADER + 2, 40),
		}),
		items = items,
		ticked = table.create(#items, true),
		done = greed.signal(),
	}
	opened[greed.client.id()] = o
	asked.open = o
	local bound = {
		space = "review-tick",
		a = "review-tick-all",
		enter = "review-run",
		esc = "review-none",
		q = "review-none",
	}
	if unasked then
		keys.hold(buffer, bound)
	else
		buffer:set_keys(bound)
	end
	draw(o)
	local answer = o.done:wait()
	return if answer then answer else nil
end

--- Shows `items` under `title` to review, every one ticked, and waits:
--- which were left ticked when `enter` ran them, by place, or nil when
--- `esc` ran none. With `unasked`, an agent's doing rather than yours, it
--- waits while you're typing, and takes keys once you've paused.
function M.ask(title: string, items: { Item }, unasked: boolean?): { boolean }?
	local asked: Asked = { gone = false }
	local function review(): { boolean }?
		return show(title, items, unasked, asked)
	end
	local wrap = around
	if not unasked or wrap == nil then
		return review()
	end
	return wrap(title, review, function()
		asked.gone = true
		if asked.open then
			finish(asked.open, false)
		end
	end)
end

greed.command({
	name = "review-tick",
	doc = "In a review, tick or untick the action at the cursor",
	run = function(ctx)
		local o = mine()
		local at = ctx.buffer:line_of(ctx.view:cursor()) - HEADER + 1
		if o and o.ticked[at] ~= nil then
			o.ticked[at] = not o.ticked[at]
			draw(o)
		end
	end,
})

greed.command({
	name = "review-tick-all",
	doc = "In a review, tick every action, or untick them all when they are",
	run = function()
		local o = mine()
		if o then
			local all = not table.find(o.ticked, false)
			for i in o.ticked do
				o.ticked[i] = not all
			end
			draw(o)
		end
	end,
})

greed.command({
	name = "review-run",
	doc = "In a review, run the ticked actions",
	run = function()
		local o = mine()
		if o then
			finish(o, true)
		end
	end,
})

greed.command({
	name = "review-none",
	doc = "In a review, run none of the actions",
	run = function()
		local o = mine()
		if o then
			finish(o, false)
		end
	end,
})

-- A review whose float closed some other way runs none.
greed.on("view.closed", function(event: greed.ViewClosed)
	for _, o in table.clone(opened) do
		if o.view:id() == event.view then
			finish(o, false)
		end
	end
end)

return M
