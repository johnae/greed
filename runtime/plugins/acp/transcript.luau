-- A session's transcript: a buffer of what you and the agent said and what
-- it did, with a box at the bottom to write the next message in. The
-- history above the box is read-only (`buffer:set_readonly_before`): you
-- can move, search and copy there, and typing or pasting there goes in the
-- box (`core.writable`). Text in the box is yours.
--
--   Claude in ~/src/greed (workspace greed-claude-1)
--
--   ▍ You
--   ▍ Fix the off-by-one in the pager
--
--   ▍ Claude
--   ▍ Found it in pager.rs.
--   ▍ ✓ Edit pager.rs · +1 -1
--   ▍ ✗ Run cargo test · 12 lines ▸
--   ▍ ? Allow Run cargo test?
--
--   ╭─ Claude · Plan · Sonnet ────── alt-enter sends · ctrl-c stops ─╮
--   │ Allow Run cargo test?  [y] Allow once  [n] Reject              │
--   │ now add a test                                                 │
--   ╰─  waiting for you  tab to answer · esc rejects with your message ─╯
--
-- The box's top line is in the buffer and marks where the history ends,
-- with the row of choices for a question under it (question.luau); its
-- sides and bottom, the bars beside messages and the status in the
-- bottom line are decorations, so copying text leaves them out. The status
-- and running tools animate (with the effects option on) only while the
-- agent works or waits for you.

local greed = require("@greed")
local core = require("@core")
local markdown = require("@markdown")
local service = require("@service")
local blocks_ui = require("@ui")
local session = require("./session")
local question = require("./question")
local code = require("./code")
local compact = require("./compact")
local auto = require("./auto")

type Session = session.Session

local M = {}

local HINTS = "alt-enter sends · ctrl-c stops"
-- Before them while something runs in the background.
local BACKGROUND_HINT = "alt-b lists · "

-- The box's width when no view shows the transcript yet.
local DEFAULT_WIDTH = 60

-- What a running tool's mark turns through, with effects on.
local SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

-- How often the status redraws while the agent works: each frame of an
-- animation, or each second for the time alone.
local FRAME_MS = 80
local SECOND_MS = 1000

--- The spinner's frame at `now`, on greed.now()'s clock; a frame shows
--- for `FRAME_MS`.
function M.spinner_frame(now: number): string
	return SPINNER[(now // FRAME_MS) % #SPINNER + 1]
end
M.FRAME_MS = FRAME_MS
local spinner_frame = M.spinner_frame

-- What the mark of work left running in the background turns through:
-- slower and quieter than the spinner, since the agent itself rests.
local BREATH = { "◌", "◔", "◑", "◕", "●", "◕", "◑", "◔" }

-- Each tool status's mark in its row, and the mark's style.
local GLYPH: { [string]: string } = {
	completed = "✓",
	failed = "✗",
	in_progress = "◐",
	pending = "○",
}
local GLYPH_STYLE: { [string]: string } = {
	completed = "agent.done",
	failed = "agent.failed",
	in_progress = "agent.working",
	pending = "agent.hint",
}

local width = core.text.width
local ui = core.ui

--- A row you can act on with enter, tab or a click, by 0-based line, and
--- what it stands for: a tool call's id, a thought's (`thought_id`), a
--- question waiting (`question:N`) or a shell block's fence (`code:N`).
export type Row = { line: number, key: string }

--- What stands for the thought at `index` of a session's entries among
--- the tool calls drawn on each line (`tool_at`), to fold it.
function M.thought_id(index: number): string
	return `thought:{index}`
end

--- The index among a session's entries of the thought `id` stands for
--- (`thought_id`), if it's one.
function M.thought_of(id: string): number?
	return tonumber(string.match(id, "^thought:(%d+)$"))
end

-- How many of a thought's newest lines show while it comes in.
local THOUGHT_TAIL = 3

-- How long a thought of one line may be to show whole, with nothing to
-- unfold.
local SHORT_THOUGHT = 100

-- The newest lines of `text`, a thought, wrapped to `room` cells less
-- their indent: up to `THOUGHT_TAIL`, leaving out the start of its first
-- line, which shows above them.
local function thought_tail(text: string, room: number): { string }
	local cells = math.max(room - 4, 10)
	-- Enough of the end for the rows shown, in whole characters.
	local ending = core.text.ending(text, THOUGHT_TAIL * cells * 4)
	local rows: { string } = {}
	for _, line in string.split(ending, "\n") do
		for _, wrapped in string.split(core.text.reflow(line, cells), "\n") do
			if string.find(wrapped, "%S") then
				table.insert(rows, core.text.clip(wrapped, cells))
			end
		end
	end
	if ending == text then
		table.remove(rows, 1)
	end
	return table.move(rows, math.max(#rows - THOUGHT_TAIL + 1, 1), #rows, 1, {})
end

-- Whether `s` is working on a thought, the newest of its entries.
local function thinking(s: Session): boolean
	local last = s.entries[#s.entries]
	return s.status == "working" and last ~= nil and last.kind == "thought"
end

-- How long since `since` (on greed.now()'s clock): 9s, 2m 05s.
local function elapsed(since: number): string
	return core.time.duration(greed.now() - since, true)
end

-- What a line of the history stands for: the tool call or thought drawn on
-- it (`tool_at`), the row you can act on there (`Row`), and whether it's
-- what you or the agent said. Only what was said shows as Markdown; the
-- rest (headings, tools and their output, plans, questions) shows as it is.
type Value = { tool: string?, row: string?, said: boolean? }

-- A line of the history: its text, its marks counted from its start, what
-- it stands for and where a running tool's mark is, to animate it.
type Said = {
	text: string,
	marks: { greed.Mark },
	value: Value?,
	spin: { from: number, to: number }?,
}

-- Lines being added, and who said them: yours have a background, the first
-- with a "›" in front (`opening`).
type Lines = { lines: { Said }, speaker: ("user" | "agent")?, opening: boolean? }

local function add(out: Lines, text: string, style: string?, from: number?, to: number?): Said
	local marks: { greed.Mark } = {}
	if style then
		table.insert(marks, { from = from or 0, to = to or #text, style = style })
	end
	if out.speaker == "user" then
		table.insert(marks, { from = 0, to = #text, style = "agent.you", line = true })
		if out.opening then
			-- Over the first of the two spaces every line of yours starts with.
			table.insert(
				marks,
				{ from = 0, to = 1, style = "agent.you.bar", text = "›", overlay = true }
			)
			out.opening = false
		end
	end
	local line: Said = { text = text, marks = marks }
	table.insert(out.lines, line)
	return line
end

local function gap(out: Lines)
	out.speaker = nil
	add(out, "")
end

-- What was said, a line each, shown as Markdown.
local function body(out: Lines, text: string, style: string?)
	for _, line in string.split(text, "\n") do
		add(out, "  " .. line, style).value = { said = true }
	end
end

-- A gap each time the speaker changes: your message starts with a "›" on
-- its background; the agent's turn runs on plain, its footer (a "turn"
-- entry) saying who answered and how long it took.
local function heading(out: Lines, who: "user" | "agent")
	if out.speaker ~= who then
		gap(out)
		out.speaker = who
		out.opening = who == "user"
	end
end

-- The lines of entry `index` of `s`, `e`, drawn `room` cells wide after
-- lines `speaker` said.
local function entry_lines(
	s: Session,
	index: number,
	e: any,
	speaker: ("user" | "agent")?,
	room: number
): { Said }
	local out: Lines = { lines = {}, speaker = speaker }
	if e.kind == "user" or e.kind == "agent" then
		heading(out, e.kind)
		body(out, string.match(e.text, "^(.-)%s*$") or e.text)
		return out.lines
	elseif e.kind == "note" then
		gap(out)
		add(out, `  {e.text}`, "comment")
		return out.lines
	elseif e.kind == "turn" then
		-- Under the agent's turn, dim: who answered and how long it took.
		local heading = greed.option.get("agent-heading")
		if heading == "none" then
			return out.lines
		end
		local by = if heading == "model" then e.model or s.name else s.name
		local took = if e.took then ` · {core.time.duration(e.took, true)}` else ""
		add(out, `  {by}{took}`, "agent.hint")
		return out.lines
	end
	heading(out, "agent")
	if e.kind == "thought" then
		local id = M.thought_id(index)
		local first_row = true
		local function row(line: string, style: string)
			local value: Value = { tool = id }
			if first_row then
				value.row = id
				first_row = false
			end
			add(out, line, style).value = value
		end
		local text = core.text.trim(e.text)
		local thought = string.split(text, "\n")
		local first = thought[1]
		local tokens = M.tokens(compact.estimate(#e.text))
		if index == #s.entries and thinking(s) and not e.open then
			-- Still coming in: its first line, its newest lines and a count
			-- that goes up, so a long one doesn't look stuck.
			row(`  … {core.text.clip(first, room - 4)}`, "comment")
			for _, line in thought_tail(text, room) do
				row(`    {line}`, "comment")
			end
			local took = elapsed(e.since or s.since or greed.now())
			row(`    thinking · {tokens} tokens · {took}`, "agent.hint")
		else
			-- Folded to its first line, tab shows the rest. The line doesn't
			-- wrap: the view cuts it at its edge, so it's the same at any
			-- width and a resize leaves it as it is.
			local mark = if e.open
				then "▾"
				elseif #thought == 1 and width(first) <= SHORT_THOUGHT then "…"
				else "▸"
			row(`  {mark} thought, {tokens} tokens · {first}`, "comment")
			if e.open then
				for i = 2, #thought do
					row(`    {thought[i]}`, "comment")
				end
			else
				local line = out.lines[#out.lines]
				table.insert(line.marks, { from = 0, to = #line.text, style = "", nowrap = true })
			end
		end
	elseif e.kind == "tool" and session.left(e.tool) then
		-- A doc it wrote for you: a card, which enter or a click opens.
		local left: any = session.left(e.tool)
		local named = `  ▤ {session.first_line(left.title)}`
		local text = `{named} · enter opens it`
		local line = add(out, text, "agent.hint", #named)
		table.insert(line.marks, 1, { from = 2, to = 2 + #"▤", style = "agent.working" })
		table.insert(line.marks, { from = 0, to = #text, style = "", nowrap = true })
		local id: string = e.tool.id
		line.value = { tool = id, row = id }
	elseif e.kind == "tool" then
		local tool = e.tool
		local id: string = tool.id
		local status = tool.status or "pending"
		local glyph = GLYPH[status] or GLYPH.pending
		-- A title of several lines, like a script it runs, shows its first
		-- and how many there are; opened, the rest under it. A command the
		-- agent says what it's for shows that, and opened the command.
		local described = tool.description ~= nil
		local title_lines = string.split(tool.description or tool.title, "\n")
		local command_lines: { string } = if described and tool.command
			then string.split(tool.command, "\n")
			else {}
		local more = #title_lines > 1 or #command_lines > 0 or #tool.output > 1
		local text = `  {glyph} {title_lines[1]}`
		local named = #text
		local summary = table.concat(tool.detail, " · ")
		if #title_lines > 1 then
			summary = `{#title_lines} lines` .. (if summary == "" then "" else ` · {summary}`)
		end
		if summary ~= "" then
			text ..= ` · {summary}`
		end
		-- A helper's call: what it does, and its own transcript.
		if tool.helper then
			text ..= " · enter shows it"
		end
		-- An edit waiting to be allowed: what it would change, folded.
		if
			tool.kind == "edit"
			and tool.status == "pending"
			and #tool.output > 0
			and not tool.open
		then
			text ..= " · tab shows the change"
		end
		if more then
			text ..= if tool.open then " ▾" else " ▸"
		end
		local glyph_at = { from = 2, to = 2 + #glyph }
		local line = add(out, text, "agent.hint", named)
		table.insert(line.marks, 1, {
			from = glyph_at.from,
			to = glyph_at.to,
			style = GLYPH_STYLE[status] or "agent.hint",
		})
		-- One row however long: the view cuts it at its edge, so it's the
		-- same at any width.
		table.insert(line.marks, { from = 0, to = #text, style = "", nowrap = true })
		-- The command it runs, coloured as shell, where the title shows it.
		local command = if tool.command and not described
			then string.split(tool.command, "\n")[1]
			else ""
		local command_at = if command ~= "" then string.find(text, command, 1, true) else nil
		if command_at then
			table.insert(line.marks, {
				from = command_at - 1,
				to = command_at - 1 + #command,
				style = "",
				language = "bash",
			})
		end
		-- What runs in the background turns in the box, not up here.
		if status == "in_progress" and not tool.background then
			line.spin = glyph_at
		end
		local value: Value = { tool = id }
		if tool.helper or more then
			value.row = id
		end
		line.value = value
		if tool.open then
			-- The rest of a script it runs, as shell too.
			for i = 2, #title_lines do
				local rest = add(out, `    {title_lines[i]}`)
				rest.value = { tool = id }
				if command_at then
					table.insert(
						rest.marks,
						{ from = 4, to = #rest.text, style = "", language = "bash" }
					)
				end
			end
			for _, command_line in command_lines do
				local whole = add(out, `    {command_line}`)
				whole.value = { tool = id }
				table.insert(
					whole.marks,
					{ from = 4, to = #whole.text, style = "", language = "bash" }
				)
			end
			-- An edit's change, in the language of the file it changes.
			local file = tool.locations and tool.locations[1]
			local language = if tool.kind == "edit" and file
				then string.match(file, "%.([%w_]+)$")
				else nil
			for _, output in tool.output do
				-- An edit's change shows as a diff: gone lines and new ones.
				local diff = if tool.kind == "edit" then string.sub(output, 1, 2) else ""
				local style = if diff == "- "
					then "diff.minus"
					elseif diff == "+ " then "diff.plus"
					else "comment"
				local said = add(out, `    {output}`, style)
				said.value = { tool = id }
				if language and (diff == "- " or diff == "+ " or diff == "  ") then
					table.insert(
						said.marks,
						{ from = 6, to = #said.text, style = "", language = language }
					)
				end
			end
		end
	elseif e.kind == "plan" then
		for _, item in e.items do
			local mark = if item.status == "completed"
				then "✓"
				elseif item.status == "in_progress" then "›"
				else "·"
			add(out, `  {mark} {item.text}`, "comment")
		end
	elseif e.kind == "permission" then
		-- The tool's row above shows the whole of a long title.
		local asked = session.first_line(e.permission.title)
		if e.chosen then
			add(out, `  ? {asked}: {e.chosen}`, "comment")
		else
			add(out, `  ? {session.wording(e.permission)}`, "agent.working").value =
				{ row = `question:{index}` }
			local flagged = e.permission.flagged
			if flagged then
				add(out, `    {flagged}`, "diagnostic.sign.warning")
			end
			-- The whole of what it would do, while you decide.
			local preview = e.permission.preview
			if preview then
				for _, line in string.split(preview, "\n") do
					add(out, `    {line}`, "comment")
				end
			end
		end
	end
	return out.lines
end

-- What entry `index` of `s`, `e`, draws from, after lines `speaker` said:
-- it's drawn again only when this changes. `e` itself is in it, so a
-- history put in place of another is drawn anew.
local function version(s: Session, index: number, e: any, speaker: string?): string
	local v = `{e}|{speaker}|{e.kind}`
	if e.kind == "thought" then
		local live = index == #s.entries and thinking(s) and not e.open
		v ..= `|{#e.text}|{e.open}|{live}`
		if live then
			-- Its time counts up.
			v ..= `|{greed.now() // SECOND_MS}`
		end
	elseif e.kind == "tool" then
		local tool = e.tool
		local output = tool.output
		v ..= `|{tool.status}|{tool.kind}|{tool.open}|{tool.helper ~= nil}|{tool.title}`
		v ..= `|{tool.description}|{tool.command}|{tool.opens and tool.opens.title}`
		v ..= `|{table.concat(tool.detail, " · ")}|{#output}|{output[#output]}`
	elseif e.kind == "plan" then
		for _, item in e.items do
			v ..= `|{item.status}:{item.text}`
		end
	elseif e.kind == "permission" then
		v ..= `|{e.chosen}|{e.permission.title}`
	elseif e.kind == "turn" then
		v ..= `|{e.took}|{e.model}|{greed.option.get("agent-heading")}`
	else
		v ..= `|{#e.text}|{string.sub(e.text, -16)}`
	end
	return v
end

-- Per transcript buffer: the node the message at each index drew last and
-- what it was for, so the many that didn't change cost next to nothing in a
-- long history.
type Kept = {
	s: Session,
	entry: any,
	kind: string,
	text: string,
	speaker: string?,
	said: string,
	node: core.UiNode,
}
local kept: { [number]: { [number]: Kept } } = {}

-- `lines` as a view's lines: a running tool's mark tagged "spin".
local function laid(lines: { Said }): { core.UiLine }
	local out: { core.UiLine } = {}
	for _, line in lines do
		local spin = line.spin
		if spin then
			local before: core.UiSpan = {
				text = string.sub(line.text, 1, spin.from),
				marks = line.marks,
				value = line.value,
			}
			local mark: core.UiSpan =
				{ text = string.sub(line.text, spin.from + 1, spin.to), tag = "spin" }
			local after: core.UiSpan = { text = string.sub(line.text, spin.to + 1) }
			table.insert(out, { before, mark, after })
		else
			table.insert(out, { { text = line.text, marks = line.marks, value = line.value } })
		end
	end
	return out
end

-- A part of the view laid out by `lines(cells)`.
local function part(lines: (cells: number) -> { Said }): core.UiNode
	return {
		lay = function(cells: number): { core.UiLine }
			return laid(lines(cells))
		end,
	}
end

--- The id of the folded run of steps starting at entry `index`, which tab
--- opens like a tool call (`steps_of` gives the index back).
function M.steps_id(index: number): string
	return `steps:{index}`
end

function M.steps_of(id: string): number?
	return tonumber(string.match(id, "^steps:(%d+)$"))
end

-- Whether entry `index` of `s` can fold into a run of steps: a tool call
-- that's done and shut, or a thought between them that's no longer coming.
local function foldable(s: Session, index: number): boolean
	local e = s.entries[index] :: any
	if e.kind == "thought" then
		return index < #s.entries and not e.open
	end
	local tool = if e.kind == "tool" then e.tool else nil
	return tool ~= nil
		and (tool.status == "completed" or tool.status == "failed")
		and not tool.open
		and tool.helper == nil
		and session.left(tool) == nil
		and not tool.background
end

-- The last entry of the run of steps from `first`, and how many tool calls
-- it holds; it ends on a tool call.
local function run_from(s: Session, first: number): (number, number)
	local last, calls = first, 0
	local i = first
	while i <= #s.entries and foldable(s, i) do
		if (s.entries[i] :: any).kind == "tool" then
			last, calls = i, calls + 1
		end
		i += 1
	end
	return last, calls
end

-- What a kind of tool call adds up to, as words for how many.
local DID: { [string]: (n: number) -> string } = {
	read = function(n)
		return `read {n}`
	end,
	edit = function(n)
		return if n == 1 then "1 edit" else `{n} edits`
	end,
	execute = function(n)
		return `ran {n}`
	end,
	search = function(n)
		return if n == 1 then "1 search" else `{n} searches`
	end,
	fetch = function(n)
		return `fetched {n}`
	end,
}
local DID_ORDER = { "read", "search", "edit", "execute", "fetch" }

-- The line a folded run of steps, entries `first` to `last` of `s`, shows
-- as: how many and of what, and whether any failed.
local function steps_line(s: Session, first: number, last: number): string
	local count, failed, by_kind, other = 0, 0, {} :: { [string]: number }, 0
	for i = first, last do
		local e = s.entries[i] :: any
		if e.kind == "tool" then
			count += 1
			if e.tool.status == "failed" then
				failed += 1
			end
			local kind = e.tool.kind or ""
			if DID[kind] then
				by_kind[kind] = (by_kind[kind] or 0) + 1
			else
				other += 1
			end
		end
	end
	local parts = { `{if failed > 0 then GLYPH.failed else GLYPH.completed} {count} steps` }
	for _, kind in DID_ORDER do
		local n = by_kind[kind]
		if n then
			table.insert(parts, DID[kind](n))
		end
	end
	if other > 0 then
		table.insert(parts, `{other} other`)
	end
	if failed > 0 then
		table.insert(parts, `{failed} failed`)
	end
	return `  {table.concat(parts, " · ")} ▸`
end

greed.option.define({
	name = "agent-fold-steps",
	doc = "Runs of at least this many finished tool calls in a row fold to one line in an agent's transcript, which tab opens; 0 never folds",
	default = 3,
})

-- The history of `s`: its title, then each entry a part of its own, so
-- only the one that changed is drawn again, then what you sent while it
-- worked.
-- An answer with ```ui fences in it (`e`, entry `index`), into `parts`:
-- its prose as usual, each fence a live block once it's written, which
-- keeps what you picked in it as the answer goes on streaming in.
local function ui_parts(
	parts: { core.UiNode },
	buffer: greed.Buffer,
	s: Session,
	index: number,
	e: any,
	before: ("user" | "agent")?,
	said: string
)
	local speaker: ("user" | "agent")? = before
	for n, piece in blocks_ui.split(e.text) do
		local key = `entry:{index}:{said}:{n}`
		if piece.ui then
			local version, build = blocks_ui.inline(
				`{buffer:id()}:{index}:{n}`,
				piece.text,
				piece.closed,
				"agent",
				function()
					local view = ui.of(buffer)
					if view then
						view:soon()
					end
				end
			)
			table.insert(
				parts,
				ui.keyed(key, version, function()
					local node = build()
					-- Indented as the answer's lines are.
					return {
						lay = function(cells: number): { core.UiLine }
							local lines = node.lay(math.max(cells - 2, 10))
							for _, line in lines do
								table.insert(line, 1, { text = "  " })
							end
							return lines
						end,
					}
				end)
			)
		else
			local shown = { kind = "agent", text = piece.text }
			local from: ("user" | "agent")? = speaker
			table.insert(
				parts,
				ui.keyed(key, `{e}|{from}|{#piece.text}|{string.sub(piece.text, -16)}`, function()
					return part(function(cells: number)
						return entry_lines(s, index, shown, from, cells)
					end)
				end, { any_width = true })
			)
		end
		speaker = "agent"
	end
end

local function history(buffer: greed.Buffer, s: Session): { core.UiNode }
	local title = M.title(s)
	local parts: { core.UiNode } = {}
	if title ~= "" then
		table.insert(
			parts,
			part(function()
				local out: Lines = { lines = {} }
				add(out, title, "markup.heading")
				return out.lines
			end)
		)
	end
	if s.loading then
		return parts
	end
	local nodes = kept[buffer:id()] or {}
	kept[buffer:id()] = nodes
	local thoughts = greed.option.get("agent-thoughts") ~= false
	-- The agent's headings say this, so a change draws its entries again.
	local said = M.speaker(s)
	local speaker: ("user" | "agent")? = nil
	local fold_at = tonumber(greed.option.get("agent-fold-steps")) or 0
	-- The entries a folded run of steps covers are drawn by its line; an
	-- opened run's are drawn each as usual, and don't fold again.
	local folded_to = 0
	local opened_to = 0
	for index, entry in s.entries do
		local e = entry :: any
		if index <= folded_to then
			continue
		end
		if fold_at > 0 and index > opened_to and e.kind == "tool" and foldable(s, index) then
			local last, calls = run_from(s, index)
			if calls >= fold_at then
				-- Opened, the line folds it again and each step follows as
				-- usual; folded, the line stands for them all.
				local open = e.steps_open
				local before: ("user" | "agent")? = speaker
				local text = if open then `  ▾ {calls} steps` else steps_line(s, index, last)
				local key = if open then `steps:{index}:{said}` else `entry:{index}:{said}`
				local v = if open
					then `{e}|{before}|open|{calls}`
					else `{e}|{before}|{last}|{s.entries[last]}|{text}`
				table.insert(
					parts,
					ui.keyed(key, v, function()
						return part(function()
							local out: Lines = { lines = {}, speaker = before }
							heading(out, "agent")
							local line = add(out, text, "agent.hint")
							line.value = { tool = M.steps_id(index), row = M.steps_id(index) }
							return out.lines
						end)
					end, { any_width = true })
				)
				speaker = "agent"
				if not open then
					folded_to = last
					continue
				end
				opened_to = last
			end
		end
		if e.kind == "thought" and (not thoughts or not string.find(e.text or "", "%S")) then
			continue
		end
		local before: ("user" | "agent")? = speaker
		speaker = if e.kind == "user" then "user" elseif e.kind == "note" then nil else "agent"
		-- Everything is the same at any width but a thought still coming
		-- in, the last entry, whose newest lines are cut to fit.
		local wraps = e.kind ~= "thought" or index < #s.entries
		local message = e.kind == "agent" or e.kind == "user"
		if message then
			local was = nodes[index]
			if
				was
				and was.text == e.text
				and was.entry == e
				and was.speaker == before
				and was.kind == e.kind
				and was.said == said
				and was.s == s
			then
				table.insert(parts, was.node)
				continue
			end
		end
		if e.kind == "agent" and string.find(e.text, "```ui", 1, true) then
			ui_parts(parts, buffer, s, index, e, before, said)
			continue
		end
		local node = ui.keyed(`entry:{index}:{said}`, version(s, index, e, before), function()
			return part(function(cells: number)
				return entry_lines(s, index, e, before, cells)
			end)
		end, { any_width = wraps })
		if message then
			nodes[index] = {
				s = s,
				entry = e,
				kind = e.kind,
				text = e.text,
				speaker = before,
				said = said,
				node = node,
			}
		end
		table.insert(parts, node)
	end
	table.insert(
		parts,
		part(function()
			local out: Lines = { lines = {} }
			-- What you sent while it worked, dimmed at the end until it goes.
			local queued, images = s.queued or {}, s.queued_images
			if #queued > 0 or images then
				gap(out)
				out.speaker = "user"
				out.opening = true
				-- Up in the box takes yours back, Greed's stay.
				add(
					out,
					if session.queued_by_you(s) then "  queued · up takes it back" else "  queued",
					"comment"
				)
				if #queued > 0 then
					body(out, table.concat(queued, "\n\n"), "comment")
				end
				if images then
					body(out, session.chips(images), "comment")
				end
			end
			gap(out)
			return out.lines
		end)
	)
	return parts
end

greed.option.define({
	name = "agent-box",
	doc = "What the line under an agent's message box shows before its status, in the order it gives way when space is short: "
		.. "agent, auto (only when Greed answers its questions), mode (when not the one it started in), model, effort, keys, "
		.. 'fields added with acp.box_field and "text in quotes"',
	default = "auto model mode effort keys",
})

greed.option.define({
	name = "agent-title",
	doc = "What the line above an agent's transcript says, in its order: agent, model, folder (in ~/where, or in mail for an "
		.. "agent in the mail service's own session), "
		.. 'workspace, fields added with acp.box_field and "text in quotes"; empty for no line',
	default = "agent folder workspace",
})

greed.option.define({
	name = "agent-pane-title",
	doc = "Whether a panel or float showing an agent has the agent's name as its title",
	default = true,
})

greed.option.define({
	name = "agent-heading",
	doc = 'Who the line under each of the agent\'s turns says answered: its "model", falling back to the agent\'s name, or the agent\'s "name"; "none" leaves the line out',
	default = "model",
	choices = { "model", "name", "none" },
})

-- What `agent-box` can show besides the fields added with `box_field`.
local BOX_FIELDS = { "agent", "auto", "mode", "model", "effort", "keys" }

--- Fields plugins and your config add to what `agent-box` can show, by
--- name: each says its text for a session, or nil to show nothing.
local custom: { [string]: (s: Session) -> string? } = {}

--- Adds a field `agent-box` can show as `name`: `text` gives what it says
--- for a session, or nil for nothing. It goes when the plugin adding it
--- does.
function M.box_field(name: string, text: (s: Session) -> string?)
	assert(string.match(name, "^[%w%-]+$"), "a field's name is letters, digits and -")
	greed.plugin.cleanup(core.registry.set(custom, name, text))
end

--- The words of `option` (`agent-box` unless given), in its order: field
--- names, and text in double quotes shown as it is.
function M.box_fields(option: string?): { string }
	return core.text.fields(tostring(greed.option.get(option or "agent-box") or ""))
end

-- What `field` says for `s`: a quoted text as it is, a field added with
-- `box_field` as it says (nil when it fails), nil for one unknown.
local function custom_text(s: Session, field: string): string?
	local quoted = string.match(field, '^"(.*)"$')
	if quoted then
		return if quoted ~= "" then quoted else nil
	end
	local text = custom[field]
	if text == nil then
		return nil
	end
	local ok, said = pcall(text, s)
	if ok and type(said) == "string" and said ~= "" then
		return (string.gsub(said, "\n", " "))
	end
	return nil
end

-- The name of the mode or model `id` among `list`.
local function name_in(list: { session.Mode }, id: string?): string?
	for _, item in list do
		if item.id == id then
			return item.name
		end
	end
	return nil
end

-- Where an agent works from, as its title says: the service, in the
-- folder of the service whose session this is (a path of Greed's own data
-- that says little), else the folder from ~.
local function where(root: string): string
	local here = service.here()
	if here then
		local tail = `/services/{here}`
		local path = string.gsub(root, "\\", "/")
		if string.sub(path, -#tail) == tail then
			return here
		end
	end
	return core.project.tilde(root)
end

--- The line above the transcript of `s`, as `agent-title` says: "" for
--- none.
function M.title(s: Session): string
	local text: { [string]: string? } = {
		agent = s.named or s.name,
		model = name_in(s.models, s.model),
		folder = `in {where(s.root)}`,
		workspace = if s.workspace then `(workspace {s.workspace.name})` else nil,
	}
	local shown: { string } = {}
	for _, field in M.box_fields("agent-title") do
		local said = if text[field] ~= nil then text[field] else custom_text(s, field)
		if said then
			table.insert(shown, said)
		end
	end
	return table.concat(shown, " ")
end

--- What heads the agent's turns in `s`: its model or its name, as
--- `agent-heading` says.
function M.speaker(s: Session): string
	if greed.option.get("agent-heading") == "model" then
		return name_in(s.models, s.model) or s.name
	end
	return s.name
end

-- What the box's line says of `s` before its status, as `agent-box` asks:
-- the agent, whether Greed answers its questions (auto), its mode, model,
-- effort and the fields added, each a field's name and its text; and
-- whether to show the keys to send and stop.
local function box_text(s: Session): ({ { field: string, text: string } }, boolean)
	local text: { [string]: string? } = {
		agent = s.named or s.name,
		auto = if auto.on(s) then "auto" else nil,
		mode = if s.mode ~= s.first_mode and s.mode ~= "auto"
			then name_in(s.modes, s.mode)
			else nil,
		model = name_in(s.models, s.model),
		effort = if s.effort then `effort {s.effort}` else nil,
	}
	local shown: { { field: string, text: string } } = {}
	local keys = false
	for _, field in M.box_fields() do
		if field == "keys" then
			keys = true
		elseif not table.find(BOX_FIELDS, field) then
			text[field] = custom_text(s, field)
		end
		local said = text[field]
		if said then
			table.insert(shown, { field = field, text = said })
		end
	end
	return shown, keys
end

--- A count of tokens in a few characters: 950, 14.2k, 200k, 1.1M.
function M.tokens(count: number): string
	if count < 1000 then
		return tostring(math.floor(count))
	elseif count < 1e6 then
		local k = count / 1000
		return if k < 100 then string.format("%.1fk", k) else string.format("%dk", math.floor(k))
	end
	return string.format("%.1fM", count / 1e6)
end

-- A theme entry's color, when it's a "#rrggbb" one.
local function color(name: string, key: "fg" | "bg"): { number }?
	local entry = greed.theme.get(name)
	return core.effects.rgb(entry and (entry :: any)[key])
end

-- `text` with light going through it, `t` of the way, as pieces; nil when
-- the theme's colors can't be mixed.
local function shimmer(text: string, t: number): { any }?
	local fore = color("agent.working", "fg")
	if fore == nil then
		return nil
	end
	local glow = color("ui.glow", "fg") or { 255, 255, 255 }
	local chars = {}
	for _, code in utf8.codes(text) do
		table.insert(chars, utf8.char(code))
	end
	local pieces = {}
	for i, level in core.effects.wave(#chars, t) do
		table.insert(
			pieces,
			{ text = chars[i], style = `=fg:{core.effects.mix(fore, glow, level)}` }
		)
	end
	return pieces
end

-- The "waiting for you" chip, its background `level` of the way to the
-- transcript's, for a pulse, when the theme's colors can be mixed.
local function chip(text: string, level: number): { text: string, style: string }
	local back = color("agent.waiting", "bg")
	local fore = color("agent.waiting", "fg")
	local under = color("ui.panel", "bg") or color("ui.text", "bg")
	if level == 0 or back == nil or fore == nil or under == nil then
		return { text = text, style = "agent.waiting" }
	end
	local mix = core.effects.mix
	return { text = text, style = `=fg:{mix(fore, back, level)} bg:{mix(back, under, level)} bold` }
end

local function busy(s: Session): boolean
	return s.status == "working" or s.status == "waiting"
end

-- Whether the status of `s` moves: it's busy, or something it left in the
-- background runs.
local function lively(s: Session): boolean
	return busy(s) or (s.status == "idle" and #session.running_tasks(s) > 0)
end

-- The time `s`'s status is drawn at: now while it animates (it works or
-- waits, effects on), else nil to draw it still. Every drawing of it uses
-- this, or one in between would draw it still and it would flicker.
local function moment(s: Session): number?
	return if lively(s) and core.effects.enabled() then greed.now() else nil
end

-- What the status says the agent does while a tool of each kind (as ACP
-- names them) runs.
local DOING: { [string]: string } = {
	read = "reading",
	edit = "editing",
	delete = "deleting",
	move = "moving",
	search = "searching",
	execute = "running",
	think = "thinking",
	fetch = "fetching",
}

-- The kind of the tool `s` runs now, if it said.
local function running_kind(s: Session): string?
	local tools = s.tools
	if tools == nil then
		return nil
	end
	for _, tool in tools do
		if tool.title == s.tool and tool.status ~= "completed" and tool.status ~= "failed" then
			return tool.kind
		end
	end
	return nil
end

-- How full the context is, as a style: plain, then yellow, then red.
local function fill_style(used: number, window: number): string
	local share = used / window
	return if share >= 0.8
		then "agent.failed"
		elseif share >= 0.5 then "agent.working"
		else "agent.hint"
end

--- The line under the box for `s`, `cells` wide, as pieces with styles:
--- what `agent-box` asks for (as `box_text` says) and what the agent is
--- doing, for how long, on the left; the keys and how much of its context
--- it has used on the right. When they don't all fit, the keys go first,
--- then the fields from the last, then the context. `now` is the clock,
--- for animations; nil draws them still. `hint` says how to answer while
--- the agent waits for you.
function M.bottom(s: Session, cells: number, now: number?, hint: string?): { any }
	local status: { any } = {}
	local function piece(text: string, style: string)
		table.insert(status, { text = text, style = style })
	end
	-- What follows what it's doing: how many messages wait, and for how long
	-- it's been at it.
	local queued = if s.queued and #s.queued > 0 then #s.queued elseif s.queued_images then 1 else 0
	local background = session.running_tasks(s)
	local after = (if queued > 0 then ` · {queued} queued` else "")
		.. (if busy(s) and s.since then ` · {elapsed(s.since)}` else "")
	local breath = if now then BREATH[(now // 400) % #BREATH + 1] else "◌"
	-- While it works too, what it left running shows as its own.
	local behind = if #background > 0 and s.status ~= "idle"
		then `  {breath} {#background} in background`
		else ""
	if s.status == "working" then
		piece(if now then spinner_frame(now) else "●", "agent.working")
		piece(" ", "agent.hint")
		local helpers = if s.helpers then #s.helpers else 0
		-- A word for what it does, never a whole command: the tool's row
		-- above says what that is.
		local doing = if helpers > 0
			then `waiting for {helpers} {if helpers == 1 then "helper" else "helpers"}`
			elseif s.tool then DOING[running_kind(s) or ""] or "working"
			else s.doing or "working"
		doing = core.text.clip(doing, math.max(cells - 9 - width(after), 10))
		local lit = if now then shimmer(doing, (now % 1600) / 1600) else nil
		if lit then
			table.move(lit, 1, #lit, #status + 1, status)
		else
			piece(doing, "agent.working")
		end
	elseif s.status == "waiting" then
		local level = if now then (math.sin(now / 250) + 1) / 2 * 0.6 else 0
		table.insert(status, chip(" waiting for you ", level))
		if hint and hint ~= "" then
			piece(` {hint}`, "agent.hint")
		end
	elseif s.status == "starting" then
		piece(if s.loading then "loading the conversation…" else "starting…", "agent.hint")
	elseif s.status == "exited" then
		piece("exited", "agent.failed")
	elseif s.problem then
		piece(core.text.clip(s.problem, math.max(cells - 8, 10)), "agent.failed")
	elseif #background > 0 then
		-- Its turn is done but not all it started: you can write, and it
		-- may go on by itself when what runs ends.
		local newest = background[#background]
		local since = ` · {elapsed(newest.started)}`
		piece(breath, "agent.working")
		piece(` {#background} in background`, "agent.working")
		local room = cells - 24 - width(since)
		if room > 10 then
			piece(` · {core.text.clip(newest.description, room)}`, "agent.hint")
		end
		piece(since, "agent.hint")
	else
		piece("ready", "agent.hint")
	end
	if after ~= "" then
		piece(after, "agent.hint")
	end
	if behind ~= "" then
		piece(behind, "agent.working")
	end
	local fields, keys = box_text(s)
	local hints = if keys then (if #background > 0 then BACKGROUND_HINT .. HINTS else HINTS) else ""
	local context, context_style = "", "agent.hint"
	if s.tokens then
		context = if s.window
			then `{M.tokens(s.tokens)} ({math.floor(s.tokens / s.window * 100 + 0.5)}%)`
			else `{M.tokens(s.tokens)} tokens`
		if s.window then
			context_style = fill_style(s.tokens, s.window)
		end
	end
	local used = 0
	for _, p in status do
		used += width(p.text)
	end
	-- The card's bar takes two cells, and two keep the right off the left.
	local function room(): number
		local n = cells - 2 - used
		for _, f in fields do
			n -= width(f.text) + 3
		end
		local right = width(hints)
			+ width(context)
			+ (if hints ~= "" and context ~= "" then 3 else 0)
		return n - (if right > 0 then right + 2 else 0)
	end
	if room() < 0 then
		hints = ""
	end
	while room() < 0 and #fields > 0 do
		table.remove(fields)
	end
	if room() < 0 then
		context = ""
	end
	local out: { any } = {}
	for _, f in fields do
		table.insert(
			out,
			{ text = f.text, style = if f.field == "auto" then "agent.auto" else "agent.box.title" }
		)
		table.insert(out, { text = " · ", style = "agent.hint" })
	end
	table.move(status, 1, #status, #out + 1, out)
	local gap = room()
	if hints ~= "" or context ~= "" then
		table.insert(out, { text = string.rep(" ", gap + 2) })
		if hints ~= "" then
			table.insert(out, { text = hints, style = "agent.hint" })
			if context ~= "" then
				table.insert(out, { text = " · ", style = "agent.hint" })
			end
		end
		if context ~= "" then
			table.insert(out, { text = context, style = context_style })
		end
	end
	return out
end

-- Where the box's top line starts, and where it (with the row of choices
-- under it, if one shows) ends in `buffer`, if it's still there.
local function prompt_head(buffer: greed.Buffer): (number?, number?)
	local mark = buffer:decorations("acp-prompt")[1]
	if mark then
		return mark.from, mark.to
	end
	return nil, nil
end

local function prompt_end(buffer: greed.Buffer): number?
	local _, stop = prompt_head(buffer)
	return stop
end

--- Where what you write in the box starts, if the box is there and has a
--- line to write in.
function M.prompt_start(buffer: greed.Buffer): number?
	local stop = prompt_end(buffer)
	if stop == nil then
		return nil
	end
	local start = buffer:line_start(buffer:line_of(stop) + 1)
	return if start > stop then start else nil
end

--- What's written in the box.
function M.prompt(buffer: greed.Buffer): string
	local start = M.prompt_start(buffer)
	return if start then buffer:slice(start, buffer:len()) else ""
end

-- Per transcript buffer: its session, the lines nobody said
-- (`plain_lines`), the shell blocks in it as last drawn, the box's head
-- (its size, the row of choices and their marks) and whether its
-- status is ticking. Its view (`core.ui`) knows what each line is.
local shown: { [number]: Session } = {}
local plains: { [number]: { [number]: boolean } } = {}
local blocks: { [number]: { code.Code } } = {}
local heads: { [number]: { size: number, marks: { greed.Mark } } } = {}
-- The status clock running for each transcript buffer, with its buffer; a
-- newer clock put in its place stops the old one.
local ticking: { [number]: { buffer: greed.Buffer } } = {}
-- The plugin's own handle on each transcript buffer, for drawing above the
-- box, which is read-only to you.
local owned: { [number]: greed.Buffer } = {}
-- Per transcript buffer: the rows you can act on, worked out when first
-- asked for after a draw, the one highlighted (`M.pick`) by its key, where
-- in the box the cursor was before, counted from the end, and what was in
-- the box when last drawn, so typing drops the highlight.
local actionable: { [number]: { Row } } = {}
local picked: { [number]: string } = {}
local picked_from: { [number]: number } = {}
local drafts: { [number]: string } = {}

-- The view drawing `buffer`, if it's a transcript; other buffers drawn
-- with `core.ui` have values of their own.
local function view_of(buffer: greed.Buffer): core.UiView?
	return if shown[buffer:id()] then ui.of(buffer) else nil
end

-- What `line` of `buffer` stands for, as last drawn.
local function value_at(buffer: greed.Buffer, line: number): Value?
	local view = view_of(buffer)
	return if view then view:value_on(line) else nil
end

-- The lines of `buffer` that aren't what you or the agent said, as
-- `markdown.plain` takes them, looked up as they're asked for: the
-- history's tools and headings and the box's head, but not what you write
-- in the box.
local function plain_lines(buffer: greed.Buffer): { [number]: boolean }
	return setmetatable({}, {
		__index = function(_, line: number): boolean?
			local view = view_of(buffer)
			if view == nil or line >= buffer:line_of(view:input_start()) then
				return nil
			end
			local value = value_at(buffer, line)
			return not (value and value.said)
		end,
	}) :: any
end

--- The shell code block `pos` in `buffer` is on, if you or the agent wrote
--- it above the box.
function M.code_at(buffer: greed.Buffer, pos: number): code.Code?
	return code.at(buffer, pos, prompt_head(buffer), plains[buffer:id()])
end

--- The id of the tool call drawn on `line` of `buffer`, if any.
function M.tool_at(buffer: greed.Buffer, line: number): string?
	local value = value_at(buffer, line)
	return value and value.tool
end

--- The first line tool call `id` is drawn on in `buffer`, if it is.
function M.line_of_tool(buffer: greed.Buffer, id: string): number?
	local view = view_of(buffer)
	return view and view:line_of(function(value: Value): boolean
		return value.tool == id
	end)
end

-- How wide the box is: the widest view of `buffer`, less a cell so it
-- never wraps.
local function box_width(buffer: greed.Buffer): number
	local widest = 0
	for _, view in buffer:views() do
		local _, cols = view:size()
		widest = math.max(widest, cols or 0)
	end
	return if widest > 0 then math.max(widest - 1, 20) else DEFAULT_WIDTH
end

-- The rows of `buffer` you can act on, as last drawn, top to bottom.
local function rows_of(buffer: greed.Buffer): { Row }
	local id = buffer:id()
	local known = actionable[id]
	if known then
		return known
	end
	local rows: { Row } = {}
	local view = view_of(buffer)
	if view then
		view:each(function(line: number, value: Value)
			if value.row then
				table.insert(rows, { line = line, key = value.row })
			end
		end)
	end
	local drawn_blocks = blocks[id]
	if drawn_blocks then
		for n, block in drawn_blocks do
			table.insert(rows, { line = block.open, key = `code:{n}` })
		end
	end
	table.sort(rows, function(a: Row, b: Row)
		return a.line < b.line
	end)
	actionable[id] = rows
	return rows
end

-- The highlighted row of `buffer`, if one is.
local function picked_row(buffer: greed.Buffer): Row?
	local key = picked[buffer:id()]
	if key == nil then
		return nil
	end
	for _, row in rows_of(buffer) do
		if row.key == key then
			return row
		end
	end
	return nil
end

-- Binds the keys of `buffer`, whose box holds `draft`, for the question
-- it shows (question.luau) and, over them, for the highlighted row.
local function bind(buffer: greed.Buffer, draft: string)
	local keys = question.keys(buffer, draft)
	if picked[buffer:id()] then
		local over: { [string]: string } = keys or {}
		over.enter = "agent-answer"
		over.tab = "agent-fold"
		over.esc = "agent-row-drop"
		keys = over
	end
	buffer:set_keys(keys)
end

-- Draws the highlight over the row picked in `buffer`, dropping it when the
-- row went.
local function draw_pick(buffer: greed.Buffer)
	local row = picked_row(buffer)
	if row == nil then
		picked[buffer:id()] = nil
		buffer:decorate("acp-pick", {})
		return
	end
	local from = buffer:line_start(row.line)
	buffer:decorate(
		"acp-pick",
		{ { from = from, to = buffer:line_end(row.line), style = "agent.picked", line = true } }
	)
end

-- Draws what changes without the text changing: the box's sides around
-- what you write, its bottom line with the status, and the running tools'
-- marks. With `now`, animations are drawn at that time.
local function live(buffer: greed.Buffer, s: Session, now: number?)
	local start = prompt_head(buffer)
	if start == nil then
		buffer:decorate("acp-live", {})
		buffer:set_keys(nil)
		buffer:set_pinned(0)
		return
	end
	local draft = M.prompt(buffer)
	local id = buffer:id()
	-- Typing in the box drops the highlight.
	if drafts[id] ~= nil and drafts[id] ~= draft and picked[id] then
		picked[id] = nil
		draw_pick(buffer)
	end
	drafts[id] = draft
	bind(buffer, draft)
	local cells = box_width(buffer)
	-- A card from the box's top line down, on the background your messages
	-- have, the line under it saying what the agent does.
	local marks = ui.input_card(
		buffer,
		buffer:line_of(start),
		cells,
		"ui.input",
		"ui.input.bar",
		M.bottom(s, cells, now, question.hint(s, draft)) :: greed.MarkLine
	)
	if now then
		local frame = spinner_frame(now)
		local view = view_of(buffer)
		local running: { { from: number, to: number } } = if view then view:spots("spin") else {}
		for _, mark in running do
			table.insert(marks, {
				from = mark.from,
				to = mark.to,
				style = "agent.working",
				text = frame,
				overlay = true,
			})
		end
	end
	buffer:decorate("acp-live", marks)
end

-- While `s` works, waits for you or has work running in the background,
-- redraws `buffer`'s status as time goes: each frame with effects on, else
-- each second for the time.
local function tick(buffer: greed.Buffer, s: Session)
	local id = buffer:id()
	if ticking[id] or not lively(s) then
		return
	end
	local clock = { buffer = buffer }
	ticking[id] = clock
	greed.spawn(function()
		-- It starts from a draw, which counted this second.
		local second = greed.now() // SECOND_MS
		while lively(s) and shown[id] == s and ticking[id] == clock do
			local animate = core.effects.enabled()
			local now = greed.now()
			-- A thought coming in counts its time in the history.
			if thinking(s) and now // SECOND_MS ~= second then
				second = now // SECOND_MS
				pcall(M.render, buffer, s)
			end
			pcall(live, buffer, s, if animate then now else nil)
			greed.sleep(if animate then FRAME_MS else SECOND_MS)
		end
		if ticking[id] ~= clock then
			return
		end
		ticking[id] = nil
		if shown[id] == s then
			pcall(live, buffer, s, nil)
		end
	end)
end

-- The box's head for `s` in `buffer`, `cells` wide: an empty line (the
-- card's first row, which ends the history), the row of choices for a
-- question under it and the images pasted for your next message. What it
-- was is kept for drawing the choices after.
local function head(buffer: greed.Buffer, s: Session, cells: number): { Said }
	local out: { Said } = { { text = "", marks = {} } }
	local size = 0
	local row, row_marks = question.row(buffer, s, cells)
	if row then
		table.insert(out, { text = row, marks = {} })
		size += 1 + #row
	end
	local marks = table.clone(row_marks)
	local attached = s.attached
	if attached then
		-- Each image a chip, its marks counted from the row's start.
		local chips = ""
		for _, chip in session.chip_list(attached) do
			chips ..= "  "
			local from = size + #chips
			chips ..= chip
			table.insert(marks, { from = from, to = size + #chips, style = "ui.chip" })
		end
		chips ..= " · alt-x drops them"
		table.insert(out, { text = chips, marks = {} })
		size += 1 + #chips
	end
	heads[buffer:id()] = { size = size, marks = marks }
	return out
end

-- What `buffer` shows of the session in its state: the history, then the
-- box's head, what you write coming under it.
local function render(buffer: greed.Buffer, state: { [string]: any }): core.UiNode
	local s: Session = state.s
	local parts = history(buffer, s)
	table.insert(
		parts,
		part(function(cells: number)
			return head(buffer, s, cells)
		end)
	)
	return ui.column(parts)
end

-- Draws what goes with the history just drawn in `buffer`: the box's head
-- and its choices, the shell blocks' buttons, the highlight and the box.
local function drawn(buffer: greed.Buffer, view: core.UiView)
	local id = buffer:id()
	local s = shown[id]
	local made = heads[id]
	local stop = view:input_start() - 1
	local at = stop - made.size
	buffer:decorate("acp-prompt", { { from = at, to = stop, style = "agent.box" } })
	local row_at = at + 1
	local marks: { greed.Mark } = {}
	for _, mark in made.marks do
		local moved = table.clone(mark)
		moved.from += row_at
		moved.to += row_at
		table.insert(marks, moved)
	end
	buffer:decorate("acp-choices", marks)
	blocks[id] = code.draw(buffer, at, plains[id])
	actionable[id] = nil
	draw_pick(buffer)
	live(buffer, s, moment(s))
end

-- Draws `s` in `buffer` (see `M.render`): only the entries that changed.
local function draw(buffer: greed.Buffer, s: Session)
	local id = buffer:id()
	-- Drawn as the plugin, which may change the history, though a command's
	-- handle (yours) may not.
	buffer = owned[id] or buffer
	shown[id] = s
	local view = view_of(buffer)
	if view == nil then
		-- The box at the bottom from the first message, as the chat's is.
		buffer:set_at_bottom(true)
		ui.mount(buffer, function(state)
			return render(buffer, state)
		end, { s = s }, {
			ns = "acp",
			width = box_width,
			input = true,
			keys = false,
			after = function(drawn_view: core.UiView)
				drawn(buffer, drawn_view)
			end,
		})
	else
		view.state.s = s
		view:redraw()
	end
	tick(buffer, s)
end

-- Per transcript buffer being drawn: the session to draw again once that
-- draw is done, if something asked meanwhile, or false.
local drawing: { [number]: Session | false } = {}

--- Redraws the history of `s` in `buffer`, changing only what changed so a
--- reply streaming in only adds to the end.
---
--- A long history takes more than a task's time slice to work out, so a
--- draw can pause before it shows it. Another draw in that pause would have
--- the first show an older history after it. So a buffer is drawn by one
--- call at a time, and a call while it draws has it draw again once it's
--- done.
function M.render(buffer: greed.Buffer, s: Session)
	local id = buffer:id()
	if drawing[id] ~= nil then
		drawing[id] = s
		return
	end
	local pending: Session? = s
	local ok, problem = true, nil
	while ok and pending do
		drawing[id] = false
		ok, problem = pcall(draw, buffer, pending)
		pending = drawing[id] or nil
	end
	drawing[id] = nil
	if not ok then
		error(problem, 0)
	end
end

--- A new transcript buffer for `s`, with an empty box to write in.
function M.create(s: Session): greed.Buffer
	-- Agents write Markdown, which shows as such, its markup hidden except
	-- on the line you're on.
	local buffer = greed.create_buffer("agent-transcript", "", { language = "markdown" })
	buffer:set_line_numbers(false)
	buffer:set_kept(true)
	owned[buffer:id()] = buffer
	-- The box's top line, its row of choices and the images' chips aren't
	-- Markdown either; what you write under them is.
	plains[buffer:id()] = plain_lines(buffer)
	markdown.plain(buffer, plains[buffer:id()])
	M.render(buffer, s)
	return buffer
end

--- Puts `text` in the box in place of what's there, and `view`'s cursor at
--- its end if given.
function M.set_prompt(buffer: greed.Buffer, text: string, view: greed.View?)
	local stop = prompt_end(buffer)
	if stop == nil then
		return
	end
	local line = buffer:line_of(stop)
	if line + 1 < buffer:line_count() then
		local start = buffer:line_start(line + 1)
		-- Kept out of undo, so undo in the box takes back only typing.
		buffer:edit(function(e)
			e:replace(start, buffer:len(), text)
		end, { undo = false })
	end
	if view then
		view:set_cursor(buffer:len())
	end
end

--- Empties the box.
function M.clear_prompt(buffer: greed.Buffer)
	M.set_prompt(buffer, "")
end

-- A view follows what the agent adds while its cursor is in the box:
-- drawing keeps the cursor where it is, and the view on it, so a cursor
-- moved up into the history stays there and the view with it.

--- Puts the cursor in `view` at the end of what's in the box.
function M.focus_prompt(view: greed.View)
	local pos = view:buffer():len()
	view:set_cursor(pos)
end

--- The row you can act on that `line` of `buffer` is, if it's one.
function M.row_at(buffer: greed.Buffer, line: number): Row?
	for _, row in rows_of(buffer) do
		if row.line == line then
			return row
		end
	end
	return nil
end

--- The row highlighted in `buffer` (`M.pick`), if one is.
M.picked = picked_row

--- Moves the highlight in the transcript `view` shows over the rows you
--- can act on: `by` -1 to the one above (from the box, the newest), 1 to
--- the one below, and from the newest back to the box. The cursor goes
--- to the row, so the view shows it, and back to where it was in the box
--- after. Returns whether a row is highlighted.
function M.pick(view: greed.View, by: number): boolean
	local buffer = view:buffer()
	local id = buffer:id()
	local rows = rows_of(buffer)
	local current = picked_row(buffer)
	local found = if current then table.find(rows, current) else nil
	local index: number
	if found == nil then
		if by > 0 or #rows == 0 then
			return false
		end
		local head = prompt_head(buffer)
		local cursor = view:cursor()
		picked_from[id] = if head and cursor >= head then buffer:len() - cursor else 0
		index = #rows
	else
		index = found + by
		if index > #rows then
			M.unpick(view, true)
			return false
		end
		index = math.max(index, 1)
	end
	local row = rows[index]
	picked[id] = row.key
	draw_pick(buffer)
	view:set_cursor(buffer:line_start(row.line))
	bind(buffer, M.prompt(buffer))
	return true
end

--- Drops the highlight in the transcript `view` shows; with `back`, the
--- cursor goes back to where it was in the box.
function M.unpick(view: greed.View, back: boolean?)
	local buffer = view:buffer()
	local id = buffer:id()
	if picked[id] == nil then
		return
	end
	picked[id] = nil
	draw_pick(buffer)
	bind(buffer, M.prompt(buffer))
	if back then
		view:set_cursor(math.max(buffer:len() - (picked_from[id] or 0), 0))
	end
end

-- Moving the cursor off the highlighted row drops the highlight.
greed.on("selection.changed", function(event: greed.SelectionChanged)
	local view = event.view
	if not view:valid() or view ~= greed.view() then
		return
	end
	local buffer = view:buffer()
	local row = picked_row(buffer)
	if row and buffer:line_of(view:cursor()) ~= row.line then
		M.unpick(view)
	end
end)

-- The box's sides follow what you write.
greed.on("buffer.changed", function(event: greed.BufferChanged)
	local s = shown[event.buffer:id()]
	if s then
		live(event.buffer, s, moment(s))
	end
end)

question.on_redraw(M.render)
question.on_box(M.prompt, M.clear_prompt)

-- The box's bar shows whether what you type goes into it.
greed.plugin.cleanup(core.writable.on_typing_into(function(buffer)
	local s = shown[buffer:id()]
	if s then
		live(buffer, s, moment(s))
	end
end))

-- What answers a question, and the hint saying so, depend on the mode.
greed.on("mode.changed", function()
	for _, buffer in greed.buffers() do
		local s = shown[buffer:id()]
		if s then
			live(buffer, s, moment(s))
		end
	end
end)

-- Effects turned on or off: each status clock starts again at its new pace,
-- rather than at the end of a second it was sleeping.
greed.on("option.changed", function(event: greed.OptionChanged)
	if event.name ~= "effects" then
		return
	end
	for id, clock in table.clone(ticking) do
		ticking[id] = nil
		local s = shown[id]
		if s and clock.buffer:valid() then
			tick(clock.buffer, s)
		end
	end
end)

greed.on("buffer.closed", function(event: greed.BufferClosed)
	shown[event.id] = nil
	plains[event.id] = nil
	blocks[event.id] = nil
	heads[event.id] = nil
	owned[event.id] = nil
	drawing[event.id] = nil
	kept[event.id] = nil
	actionable[event.id] = nil
	picked[event.id] = nil
	picked_from[event.id] = nil
	drafts[event.id] = nil
end)

return M
