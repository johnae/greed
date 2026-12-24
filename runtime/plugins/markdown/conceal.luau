-- Drawing over Markdown, a few lines at a time: plugins that hide markup
-- (this one, notes) say which buffers they draw and how to draw a range of
-- lines, and after an edit only the lines it changed are drawn again, with
-- any blocks spanning lines it touched or moved (structure.affected).
-- Hidden text that `reveal = "auto"` marks show while typing needs nothing
-- drawn again as the mode changes.

local greed = require("@greed")
local core = require("@core")
local structure = require("./structure")

type Structure = structure.Structure

export type Concealer = {
	--- The namespace of its marks.
	ns: string,
	--- Whether it draws over `buffer` at all.
	wants: (buffer: greed.Buffer) -> boolean,
	--- The marks starting on lines `first` to `last` of `buffer`, whose
	--- structure is `s`.
	draw: (buffer: greed.Buffer, s: Structure, first: number, last: number) -> { greed.Mark },
}

type Entry = { concealer: Concealer, drawn: { [number]: boolean } }

local M = {}

local entries: { Entry } = {}

-- Each buffer's structure when it last changed, to see what an edit moved.
local seen: { [number]: Structure } = {}

-- The buffers being drawn a part at a time (`start`), each with a token of
-- its own, so starting over ends the drawing that was going on.
local going: { [number]: {} } = {}

-- How many lines are drawn at a time in a file longer than that, with room
-- for keys and frames in between.
local PART = 200

-- How long (ms) a file in a view that was never drawn waits for that.
local UNSEEN = 1000

-- Draws `entry` over `buffer`: all of it, or lines `first` to `last` if it
-- was drawn before or `sighted` (some lines of a buffer not drawn yet, with
-- the rest to follow). Returns whether it did.
local function paint(
	entry: Entry,
	buffer: greed.Buffer,
	first: number?,
	last: number?,
	sighted: boolean?
): boolean
	local c, id = entry.concealer, buffer:id()
	if not c.wants(buffer) then
		if entry.drawn[id] or going[id] then
			buffer:decorate(c.ns, {})
			entry.drawn[id] = nil
		end
		return false
	end
	local s = structure.of(buffer)
	seen[id] = s
	local partly = first ~= nil and last ~= nil and (entry.drawn[id] or sighted)
	local from, to = 0, #s.lines - 1
	if partly then
		from, to = math.min(first :: number, to), math.min(last :: number, to)
	end
	-- A drawing that fails (a rule from your config, say) leaves the marks
	-- as they were.
	local ok, marks = pcall(c.draw, buffer, s, from, to)
	if not ok then
		greed.echo(`{c.ns} can't draw: {marks}`)
		return false
	elseif partly then
		buffer:decorate(c.ns, marks, { from = s.starts[from + 1], to = s.starts[to + 2] })
	else
		buffer:decorate(c.ns, marks)
		entry.drawn[id] = true
	end
	return true
end

-- Draws what isn't drawn yet of `buffer`: a short one at once, a long one
-- first where views show it and the rest just after, a part at a time, so
-- opening it doesn't hold the first frame up. What was being drawn of it
-- starts over.
local function start(buffer: greed.Buffer)
	local id = buffer:id()
	local begun = going[id] ~= nil
	going[id] = nil
	local waiting: { Entry } = {}
	for _, entry in entries do
		if entry.drawn[id] then
			continue
		elseif entry.concealer.wants(buffer) then
			table.insert(waiting, entry)
		elseif begun then
			buffer:decorate(entry.concealer.ns, {})
		end
	end
	if #waiting == 0 then
		return
	elseif buffer:line_count() <= PART then
		for _, entry in waiting do
			paint(entry, buffer)
		end
		return
	end
	-- Blocks are drawn whole. An entry that fails isn't tried again for each
	-- part, and one whose plugin was unloaded meanwhile is left out.
	local function part(from: number, to: number): number
		local first, last = structure.covering(structure.of(buffer), from, to)
		for i = #waiting, 1, -1 do
			local entry = waiting[i]
			if
				entry.drawn[id]
				or not table.find(entries, entry)
				or not paint(entry, buffer, first, last, true)
			then
				table.remove(waiting, i)
			end
		end
		return last
	end
	local unseen = false
	for _, view in buffer:views() do
		local rows = view:size()
		if rows then
			local top = view:scroll()
			part(top, top + rows)
		else
			unseen = true
		end
	end
	local token = {}
	going[id] = token
	greed.spawn(function()
		local from = 0
		-- A view not drawn yet says its size once it is ("view.resized"),
		-- which starts this over: the first frame comes before the rest.
		greed.sleep(if unseen then UNSEEN else 0)
		while going[id] == token do
			-- Not `line_count`, which also counts lone carriage returns.
			if from >= #structure.of(buffer).lines or #waiting == 0 then
				going[id] = nil
				for _, entry in waiting do
					entry.drawn[id] = true
				end
				return
			end
			from = part(from, from + PART - 1) + 1
			greed.sleep(0)
		end
	end)
end

-- Draws `entry` over `buffer` again in full, or if that's still going on,
-- from the start.
local function again(entry: Entry, buffer: greed.Buffer)
	if entry.drawn[buffer:id()] then
		paint(entry, buffer)
	else
		start(buffer)
	end
end

--- Draws over the buffers `concealer` wants, now and as they change, until
--- the plugin that called this goes. Returns what draws a buffer (or all of
--- them) again in full, as after an option changed.
function M.add(concealer: Concealer): (buffer: greed.Buffer?) -> ()
	local entry: Entry = { concealer = concealer, drawn = {} }
	local take = core.registry.put(entries, entry)
	local function redraw(buffer: greed.Buffer?)
		if buffer then
			if buffer:valid() then
				again(entry, buffer)
			end
			return
		end
		for _, open in greed.buffers() do
			again(entry, open)
		end
	end
	greed.plugin.cleanup(function()
		take()
		for _, open in greed.buffers() do
			if entry.drawn[open:id()] or going[open:id()] then
				open:decorate(concealer.ns, {})
			end
		end
	end)
	redraw()
	return redraw
end

--- Draws `buffer` again in full, every concealer's marks: for a change that
--- reaches past the lines it touched, like a value others are drawn from.
function M.redraw(buffer: greed.Buffer)
	if buffer:valid() then
		for _, entry in entries do
			if entry.drawn[buffer:id()] then
				paint(entry, buffer)
			end
		end
		start(buffer)
	end
end

greed.on("buffer.opened", function(event: greed.BufferChanged)
	local buffer = event.buffer
	local id = buffer:id()
	for _, entry in entries do
		entry.drawn[id] = nil
	end
	start(buffer)
end)

-- A buffer made with its text already in it (a page a plugin shows, a
-- preview) never opens or changes, so it's drawn the first time a view
-- shows it: views report their size when first drawn, and what's in sight
-- is drawn in that frame.
greed.on("view.resized", function(event: greed.ViewResized)
	start(event.view:buffer())
end)

greed.on("buffer.changed", function(event: greed.BufferChanged)
	local buffer = event.buffer
	if not buffer:valid() then
		return
	end
	local id = buffer:id()
	local wanted = false
	for _, entry in entries do
		wanted = wanted or entry.concealer.wants(buffer)
	end
	local first, last = nil :: number?, nil :: number?
	local old, from, to = seen[id], event.from_line, event.to_line
	if wanted and old and from and to then
		local s = structure.update(buffer, old, from, to)
		first, last = structure.affected(old, s, from, to)
	elseif not wanted then
		seen[id] = nil
		if from and to then
			structure.follow(buffer, from, to)
		end
	end
	for _, entry in entries do
		paint(entry, buffer, first, last)
	end
end)

greed.on("buffer.closed", function(event: greed.BufferClosed)
	seen[event.id], going[event.id] = nil, nil
	structure.forget(event.id)
	for _, entry in entries do
		entry.drawn[event.id] = nil
	end
end)

return M
