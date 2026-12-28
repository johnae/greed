-- The list of your agents, in a floating view: those waiting for you first,
-- then this repository's, then those of your other projects, sessions and
-- machines, then what the repository keeps from before:
--
--   Agents   New agent
--   enter shows · ctrl-a actions · r resume · m mark · p t w s pane, tab, ...
--
--   Claude    Fix the off-by-one in the pager  waiting for you: npm test  just now   14.2k tokens
--   Greed     Add a test for the pager         idle                       4 min ago  3.1k tokens
--   Claude    Move the relay                   ⠋ working                  just now                in relay on eris
--   Claude 2  Look at the parser               saved                      2 h ago                 in greed-b
--
-- Drawn with `core.ui`, again as sessions change, the cursor staying on its
-- session as the rows change places; the commands acting on it are in
-- init.luau.

local greed = require("@greed")
local core = require("@core")
local session = require("./session")
local saved = require("./saved")
local transcript = require("./transcript")
local terminal = require("@terminal")
local agent_api = require("@agent")

type Session = session.Session

local ui = core.ui

local M = {}

--- A line of the list: a session running or that ran (`session`), one
--- kept from before (`saved`), an agent running in a terminal
--- (`terminal`), as its hooks say, or one in another session of yours
--- (`elsewhere`).
export type Row = {
	--- Tells it apart while the list is redrawn, for marks.
	key: string,
	session: Session?,
	saved: saved.Saved?,
	terminal: terminal.Term?,
	elsewhere: agent_api.Elsewhere?,
	agent: string,
	title: string,
	--- A session's status, "failed" after a turn that failed, or "saved".
	status: string,
	--- What it waits on you for, or why it failed or exited, when it says.
	reason: string?,
	--- When it last did something, in seconds since 1970.
	time: number,
	tokens: number?,
	--- How far its turn's plan has come, like "3/5".
	progress: string?,
	--- The folder it works in: this project, another workspace of the
	--- repository or another project; empty for one elsewhere.
	root: string,
	--- The name of its agent's workspace of its own, if it has one.
	workspace: string?,
}

local HINTS = "enter shows · ctrl-a actions · r resume · h resume here · m mark · p t w s pane, tab, float, panel · "
	.. "n new · f fork · d diff · b bring in · R review · ctrl-c stop · x close · / filter · q quit"

local STATUS: { [string]: string } = {
	starting = "starting",
	idle = "idle",
	working = "● working",
	waiting = "waiting for you",
	exited = "exited",
	failed = "failed",
	saved = "saved",
}

local STATUS_STYLE: { [string]: string } = {
	working = "diff.plus",
	waiting = "diagnostic.warning",
	exited = "comment",
	failed = "diagnostic.error",
	saved = "comment",
}

-- The narrow list's mark by each session, by its status.
local STATUS_MARK: { [string]: string } = {
	working = "●",
	waiting = "◆",
	failed = "✗",
	idle = "✓",
}

-- The most of what you asked first that a line shows, in characters.
local TITLE_WIDTH = 40

-- The most of why a session failed that a line shows, in characters.
local REASON_WIDTH = 50

-- The narrow list's title in the drawer.
local DRAWER_TITLE = "Agents"

type Open = {
	view: core.UiView,
	--- Where it's shown: the float, or a panel in the drawer, where the
	--- list is narrow, a session a line with its status.
	shown: greed.View,
	drawer: boolean,
	--- The project it lists the repository's sessions for.
	root: string,
	marked: { [string]: boolean },
	filter: string,
	ticking: boolean,
}

-- The lists open, by their buffers' ids: the float and those in drawers.
local opens: { [number]: Open } = {}
local floating: Open? = nil
local source: (root: string) -> { Row } = function()
	return {}
end

--- Sets what the list shows: its rows as they are now.
function M.source(rows: (root: string) -> { Row })
	source = rows
end

local function where(row: Row, root: string): string
	if row.elsewhere then
		return `in {row.elsewhere.place}`
	end
	local parts = {}
	if row.root ~= root then
		table.insert(parts, `in {core.project.basename(row.root) or row.root}`)
	end
	if row.workspace then
		table.insert(parts, `workspace {row.workspace}`)
	end
	return table.concat(parts, ", ")
end

local function matches(cells: { string }, filter: string): boolean
	if filter == "" then
		return true
	end
	local text = string.lower(table.concat(cells, " "))
	return string.find(text, string.lower(filter), 1, true) ~= nil
end

-- The drawer's list: a line for each session, its title and status.
local function render_narrow(o: Open): core.UiNode
	local shown: { Row } = {}
	for _, row in source(o.root) do
		local cells = { row.agent, row.title, STATUS[row.status] or row.status, where(row, o.root) }
		if matches(cells, o.filter) then
			table.insert(shown, row)
		end
	end
	if o.shown:valid() then
		core.drawer.label(o.shown, DRAWER_TITLE, if #shown > 0 then tostring(#shown) else nil)
	end
	if #shown == 0 then
		return ui.line({ ui.span(" No agents yet", "ui.meta") })
	end
	return ui.list(shown, function(row: Row): { core.UiSpan }
		local marked = o.marked[row.key]
		return {
			{ text = " ", line = if marked then "ui.selection" else nil },
			{
				text = if marked then "*" else STATUS_MARK[row.status] or "○",
				style = if marked then nil else STATUS_STYLE[row.status],
				tag = if row.status == "working" then "spin" else nil,
			},
			ui.span(" " .. row.title),
			ui.span(if row.elsewhere then `  {row.elsewhere.place}` else "", "ui.meta"),
		}
	end, {
		cut = true,
		-- How far it's come while it works, otherwise how it is.
		meta = function(row: Row): { core.UiSpan }
			local working = row.status == "working"
			local text = if working then row.progress or "" else STATUS[row.status] or row.status
			return { ui.span(text, "ui.meta") }
		end,
	})
end

-- The list as widgets: its heading, the keys, and a line for each session
-- the filter lets through, the row as its value.
local function render(o: Open): core.UiNode
	if o.drawer then
		return render_narrow(o)
	end
	local heading: { core.UiSpan } = {
		ui.span("Agents", "markup.heading"),
		ui.span("   "),
		{
			text = " New agent ",
			style = "ui.button",
			press = function()
				greed.run("agent-new")
			end,
		},
	}
	if o.filter ~= "" then
		table.insert(heading, ui.span(`   / {o.filter}`))
	end
	local now = os.time()
	local lines: { core.UiGridRow } = {}
	for _, row in source(o.root) do
		local status = (STATUS[row.status] or row.status)
			.. if row.reason then `: {core.text.clip(row.reason, REASON_WIDTH)}` else ""
		local cells = {
			row.agent,
			core.text.clip(row.title, TITLE_WIDTH),
			status,
			core.time.ago(now - row.time),
			if row.tokens then `{transcript.tokens(row.tokens)} tokens` else "",
			where(row, o.root),
		}
		if matches(cells, o.filter) then
			local marked = o.marked[row.key]
			table.insert(lines, {
				value = row,
				line = if marked then "ui.selection" else nil,
				cells = {
					{ ui.span(if marked then "* " else "  "), ui.span(cells[1], "keyword") },
					{ ui.span(cells[2]) },
					{
						{
							text = cells[3],
							style = STATUS_STYLE[row.status],
							tag = if row.status == "working" then "spin" else nil,
						},
					},
					{ ui.span(cells[4], "comment") },
					{ ui.span(cells[5], "comment") },
					{ ui.span(cells[6], "comment") },
				},
			})
		end
	end
	local body: core.UiNode = if #lines > 0
		then ui.grid(lines)
		else ui.line({
			ui.span(
				if o.filter ~= ""
					then "Nothing matches the filter."
					else "No agents yet: n starts one."
			),
		})
	return ui.column({ ui.line(heading), ui.line({ ui.span(HINTS, "comment") }), ui.gap(), body })
end

-- Whether `o` is still open.
local function live(o: Open): boolean
	return opens[o.view.buffer:id()] == o
end

-- Spins the working rows' marks while there are any and effects are on.
local function tick(o: Open)
	if o.ticking then
		return
	end
	o.ticking = true
	greed.spawn(function()
		while live(o) and #o.view:spots("spin") > 0 and core.effects.enabled() do
			local frame = transcript.spinner_frame(greed.now())
			local marks: { greed.Mark } = {}
			for _, spot in o.view:spots("spin") do
				table.insert(marks, {
					from = spot.from,
					to = spot.from + #"●",
					style = "diff.plus",
					text = frame,
					overlay = true,
				})
			end
			pcall(function()
				o.view.buffer:decorate("agents-spin", marks)
			end)
			greed.sleep(transcript.FRAME_MS)
		end
		o.ticking = false
		if live(o) then
			pcall(function()
				o.view.buffer:decorate("agents-spin", {})
			end)
		end
	end)
end

--- Redraws the lists open.
function M.render()
	for id, o in opens do
		if o.view.buffer:valid() then
			o.view:redraw()
			tick(o)
		else
			opens[id] = nil
		end
	end
end

--- Whether `buffer` is a list, in its float or a drawer.
function M.is(buffer: greed.Buffer): boolean
	return opens[buffer:id()] ~= nil
end

--- The folder the list in `buffer` is for, if it's one.
function M.root(buffer: greed.Buffer): string?
	local o = opens[buffer:id()]
	return if o then o.root else nil
end

--- Closes the list's float, or only if it shows `buffer` when given;
--- whether it did. Lists in drawers stay.
function M.close(buffer: greed.Buffer?): boolean
	local o = floating
	if o == nil or (buffer and o.view.buffer ~= buffer) then
		return false
	end
	floating = nil
	opens[o.view.buffer:id()] = nil
	if o.shown:valid() then
		o.shown:close()
	end
	return true
end

-- Puts the cursor on the list's first session.
local function to_first(o: Open)
	local buffer = o.view.buffer
	local first = if o.drawer then 0 else 3
	o.shown:set_cursor(buffer:line_start(math.min(first, buffer:line_count() - 1)))
end

-- A list of `root`'s sessions in a new buffer, shown by `show`.
local function list(root: string, drawer: boolean, show: (greed.Buffer) -> greed.View): Open
	local buffer = greed.create_buffer("agents", "", { readonly = true })
	buffer:set_line_numbers(false)
	local o: Open = {
		shown = show(buffer),
		drawer = drawer,
		root = root,
		marked = {},
		filter = "",
		ticking = false,
		view = nil :: any,
	}
	o.view = ui.mount(buffer, function()
		return render(o)
	end, {}, {
		key = function(row: Row): string
			return row.key
		end,
	})
	opens[buffer:id()] = o
	to_first(o)
	tick(o)
	return o
end

--- Opens the list in a floating view, in place of one open already, and
--- puts the cursor on its first session.
function M.open(root: string)
	M.close()
	floating = list(root, false, function(buffer)
		return greed.float(buffer, { title = "Agents", width = "90%", height = "60%" })
	end)
end

--- Opens a narrow list in the drawer, under what's open there, and
--- returns its view.
function M.open_drawer(root: string): greed.View
	return list(root, true, function(buffer)
		return core.drawer.panel(
			buffer,
			{ title = DRAWER_TITLE, height = 8, fit = true, focus = false }
		)
	end).shown
end

--- The row under the cursor in the list.
function M.at_cursor(ctx: greed.Context): Row?
	local o = opens[ctx.buffer:id()]
	if o == nil then
		return nil
	end
	return o.view:value_at(ctx.view:cursor())
end

--- The marked rows, in the order shown, or the one under the cursor.
function M.chosen(ctx: greed.Context): { Row }
	local o = opens[ctx.buffer:id()]
	if o == nil then
		return {}
	end
	local out: { Row } = {}
	for _, row in o.view:values() do
		if o.marked[row.key] then
			table.insert(out, row)
		end
	end
	local here = M.at_cursor(ctx)
	if #out == 0 and here then
		table.insert(out, here)
	end
	return out
end

--- Marks the row under the cursor, or unmarks it, and moves to the next.
function M.mark(ctx: greed.Context)
	local o = opens[ctx.buffer:id()]
	local row = M.at_cursor(ctx)
	if o == nil or row == nil then
		return
	end
	o.marked[row.key] = not o.marked[row.key]
	M.render()
	local next = ctx.buffer:line_of(ctx.view:cursor()) + 1
	if next < ctx.buffer:line_count() and o.view:value_at(ctx.buffer:line_start(next)) then
		ctx.view:set_cursor(ctx.buffer:line_start(next))
	end
end

--- Asks for text to narrow the list to the sessions that have it, as it's
--- typed; esc puts back the filter there was.
function M.filter(ctx: greed.Context)
	local o = opens[ctx.buffer:id()]
	if o == nil then
		return
	end
	local before = o.filter
	local function set(text: string)
		o.filter = text
		M.render()
		to_first(o)
	end
	core.prompt.open({
		title = "Filter agents",
		text = before,
		on_change = set,
		on_submit = set,
		on_cancel = function()
			set(before)
		end,
	})
end

greed.on("buffer.closed", function(event: greed.BufferClosed)
	if floating and floating.view.buffer:id() == event.id then
		floating = nil
	end
	opens[event.id] = nil
end)

greed.on("view.closed", function(event)
	for id, o in opens do
		if o.shown:id() == event.view then
			opens[id] = nil
			if floating == o then
				floating = nil
			end
		end
	end
end)

return M
