-- A small toolkit for plugins' interfaces: a view is a function from its
-- state to a tree of widgets, drawn as a buffer's text and marks, so
-- search, copy, an agent's `read` and every editor key work on it as on
-- any text, in the terminal and the window alike.
--
--     local ui = require("@core").ui
--     local view = ui.mount(buffer, function(state)
--         return ui.column({
--             ui.line({ ui.span("Inbox", "markdown.heading.2") }),
--             ui.field("search", state.query, function(text) view:set({ query = text }) end),
--             ui.table({ columns = { "from", "subject" }, rows = state.mail, on_open = read }),
--         })
--     end, { query = "", mail = {} })
--
-- A node lays itself out for a width as lines of spans. A span that does
-- something when pressed (a button, a field, a row) is a widget: `enter`,
-- `space` or a click presses it, and `tab` and `shift-tab` go from one to
-- the next, the one the cursor is on highlighted. The cursor is the focus,
-- so each client has its own. Redrawing changes only the lines that
-- changed, so cursors stay where they were.

local greed = require("@greed")
local text_helpers = require("./text")
local buttons = require("./buttons")
local prompt = require("./prompt")
local formula = require("./formula")
local data = require("./data")
local atomic = require("./atomic")
local tables = require("./tables")
local writable = require("./writable")

local width, clip = text_helpers.width, text_helpers.clip

local M = {}

--- Text in a style; `press`, if given, makes it a widget pressing calls.
--- `value` is what it and its line stand for (a row's thing, a tab's),
--- found under the cursor with `View:value_at`; `tag` names where it is,
--- for `View:spots`; `line` is a style for the whole line it's on. `marks`
--- are marks of its own, counted from its start, like a bar drawn over its
--- first cell. `language` highlights it as that language, with the spans
--- of that language on the lines around it as one text; `plain` spans,
--- like a box's border, aren't part of it.
export type Span = {
	text: string,
	style: string?,
	press: (() -> ())?,
	value: any?,
	tag: string?,
	line: string?,
	marks: { greed.Mark }?,
	language: string?,
	plain: boolean?,
}

--- A line of spans.
export type Line = { Span }

--- A part of an interface: its lines, laid out for a width in cells. A
--- column has its `parts`; a keyed part its `key`, `version` and whether
--- it fits any width.
export type Node = {
	lay: (cells: number) -> { Line },
	parts: { Node }?,
	key: string?,
	version: any?,
	any_width: boolean?,
}

--- A mounted view: its buffer, its state, and what draws it.
export type View = {
	buffer: greed.Buffer,
	state: { [string]: any },
	--- Merges `patch` into the state and draws the view again.
	set: (self: View, patch: { [string]: any }) -> (),
	--- Merges `patch` (if any) into the state and draws the view again
	--- soon, once for everything set meanwhile, like tokens streaming in.
	soon: (self: View, patch: { [string]: any }?) -> (),
	--- Draws the view again, as its state says now.
	redraw: (self: View) -> (),
	--- Binds `keys` for its buffer alone, e.g. `{ d = "pod-describe" }`, besides
	--- tab and shift-tab moving between widgets; nil leaves only those.
	bind: (self: View, keys: { [string]: string }?) -> (),
	--- Stops drawing it; the buffer stays as it was last drawn.
	unmount: (self: View) -> (),
	--- The value of the span at `pos`, else of the line it's on.
	value_at: (self: View, pos: number) -> any,
	--- The values of its lines, top to bottom.
	values: (self: View) -> { any },
	--- Where the spans tagged `tag` are, as drawn last.
	spots: (self: View, tag: string) -> { { from: number, to: number } },
	--- Calls `f` with each line that has a value (0-based) and its value,
	--- top to bottom.
	each: (self: View, f: (line: number, value: any) -> ()) -> (),
	--- The first line (0-based) whose value `wanted` says yes to.
	line_of: (self: View, wanted: (value: any) -> boolean) -> number?,
	--- The value of 0-based `line`, if it has one.
	value_on: (self: View, line: number) -> any,
	--- Where what's written after it starts, for a view with an input.
	input_start: (self: View) -> number,
	--- What's written after it, for a view with an input.
	input: (self: View) -> string,
}

--- What a drawing says besides its text: each line's value (by 0-based
--- line) and where tagged spans are.
export type Drawn = {
	values: { [number]: any },
	spots: { [string]: { { from: number, to: number } } },
}

--- A span of `text`, in `style`.
function M.span(text: string, style: string?): Span
	return { text = text, style = style }
end

--- One line of `spans`. A view wraps it where it's wider, as any long line;
--- in a `row`, it's cut at its column's width.
function M.line(spans: { Span }): Node
	return {
		lay = function(_cells: number): { Line }
			return { table.clone(spans) }
		end,
	}
end

--- A tab: what it says, whether it's the one shown, and what pressing it
--- does.
export type Tab = { label: string, current: boolean, press: () -> () }

--- A line of tabs, like mail's saved searches over its list: each with
--- its number (as `alt` and the number go to it), the one shown picked out.
function M.tabs(tabs: { Tab }): Node
	local spans: { Span } = {}
	for i, tab in tabs do
		table.insert(spans, {
			text = ` {i} {tab.label} `,
			style = if tab.current then "markup.bold" else "comment",
			press = tab.press,
		})
	end
	return M.line(spans)
end

-- `line` cut at `cells` wide.
local function fit(line: Line, cells: number): Line
	local out: Line = {}
	local room = cells
	for _, span in line do
		if room <= 0 then
			break
		end
		local cut = table.clone(span)
		cut.text = clip(span.text, room)
		room -= width(cut.text)
		table.insert(out, cut)
	end
	return out
end

-- Spans one after another, as one line, the neighbours of one style
-- joined into one span, unless only one of them can be pressed.
local function joined(spans: Line): Line
	local out: Line = {}
	for _, span in spans do
		local last = out[#out]
		if last and last.style == span.style and last.press == span.press then
			last.text ..= span.text
		else
			table.insert(out, { text = span.text, style = span.style, press = span.press })
		end
	end
	return out
end

-- `paragraphs`, each a line of spans, wrapped at spaces to `cells`: each
-- paragraph starts a line, and each word keeps its style. A space between
-- two words of one style has it too, so `code with spaces` stays one run.
local function wrap(paragraphs: { Line }, cells: number): { Line }
	local out: { Line } = {}
	for _, paragraph in paragraphs do
		-- Its words, each the pieces of spans it's made of.
		local words: { Line } = {}
		local inside = false
		for _, span in paragraph do
			local text, at = span.text, 1
			while at <= #text do
				local gap, after = string.find(text, "%s+", at)
				local stop = if gap then gap - 1 else #text
				if stop >= at then
					local piece: Span = {
						text = string.sub(text, at, stop),
						style = span.style,
						press = span.press,
					}
					if inside then
						table.insert(words[#words], piece)
					else
						table.insert(words, { piece })
					end
					inside = true
				end
				if gap == nil then
					break
				end
				inside = false
				at = (after :: number) + 1
			end
		end
		local line: Line, used = {}, 0
		for _, word in words do
			local size = 0
			for _, piece in word do
				size += width(piece.text)
			end
			if #line > 0 and used + 1 + size > cells then
				table.insert(out, fit(joined(line), cells))
				line, used = {}, 0
			end
			if #line > 0 then
				local before, next = line[#line], word[1]
				local space: Span = { text = " " }
				if before.style == next.style and before.press == next.press then
					space.style, space.press = before.style, before.press
				end
				table.insert(line, space)
				used += 1
			end
			table.move(word, 1, #word, #line + 1, line)
			used += size
		end
		table.insert(out, fit(joined(line), cells))
	end
	return out
end

--- `text` in `style`, wrapped at spaces to the view's width; its own
--- line breaks start new lines.
function M.text(text: string, style: string?): Node
	local paragraphs: { Line } = {}
	for _, paragraph in string.split(text, "\n") do
		table.insert(paragraphs, { { text = paragraph, style = style } })
	end
	return {
		lay = function(cells: number): { Line }
			return wrap(paragraphs, cells)
		end,
	}
end

-- `text`, a line, in pieces at most `cells` wide, after a space where
-- there's one. Together they're `text` to the byte.
local function broken(text: string, cells: number): { string }
	local out: { string } = {}
	local whole = utf8.len(text) ~= nil
	-- Where the piece starts, and where the one after its last space would.
	local from, space, at = 1, 1, 1
	while at <= #text do
		local size = if whole then #utf8.char(utf8.codepoint(text, at)) else 1
		-- Measured together: characters can be wider side by side than each
		-- alone, like an emoji and what makes it one. Twice when the rest
		-- after a space has no room for this one either.
		while at > from and width(string.sub(text, from, at + size - 1)) > cells do
			local cut = if space > from then space else at
			table.insert(out, string.sub(text, from, cut - 1))
			from, space = cut, cut
		end
		at += size
		if string.sub(text, at - 1, at - 1) == " " then
			space = at
		end
	end
	table.insert(out, string.sub(text, from))
	return out
end

--- `text` in `style` as it is, all of it, for what has to be read in full,
--- like a command you're asked to let run: every space stays, and what's
--- wider than there's room for goes on on the next line, in a word too.
function M.whole(text: string, style: string?): Node
	return {
		lay = function(cells: number): { Line }
			local out: { Line } = {}
			for _, line in string.split(text, "\n") do
				for _, piece in broken(line, math.max(cells, 1)) do
					table.insert(out, { { text = piece, style = style } })
				end
			end
			return out
		end,
	}
end

--- Inline Markdown's emphasis, longest markers first, so ** isn't read as
--- two *: each kind's character, its marker's size, its style, and a
--- pattern giving where it starts, its text and where it ends. The
--- markdown plugin reads with it too.
M.EMPHASIS = {} :: { { char: string, size: number, style: string, pattern: string } }
local EMPHASIS = M.EMPHASIS
for _, kind in
	{
		{ char = "*", marker = "%*%*", size = 2, style = "markdown.bold" },
		{ char = "_", marker = "__", size = 2, style = "markdown.bold" },
		{ char = "~", marker = "~~", size = 2, style = "markdown.strike" },
		{ char = "*", marker = "%*", size = 1, style = "markdown.italic" },
		{ char = "_", marker = "_", size = 1, style = "markdown.italic" },
	}
do
	table.insert(EMPHASIS, {
		char = kind.char,
		size = kind.size,
		style = kind.style,
		pattern = `(){kind.marker}([^%s].-){kind.marker}()`,
	})
end

-- A piece of inline Markdown styled: where its markers start and end,
-- their size and its style.
type Styled = { from: number, to: number, size: number, style: string }

--- A line of inline Markdown as spans: `code` and bold, struck and italic
--- emphasis in their styles, their markers left out; the rest in `style`.
--- Marks don't nest, and `_` inside a word (snake_case) is just a `_`.
function M.inline(text: string, style: string?): Line
	local found: { Styled } = {}
	local function free(from: number, to: number): boolean
		for _, one in found do
			if from <= one.to and to >= one.from then
				return false
			end
		end
		return true
	end
	if string.find(text, "`", 1, true) then
		for from, to in string.gmatch(text, "()`[^`]+`()") do
			table.insert(found, {
				from = from :: number,
				to = (to :: number) - 1,
				size = 1,
				style = "markdown.code",
			})
		end
	end
	for _, kind in EMPHASIS do
		if not string.find(text, kind.char, 1, true) then
			continue
		end
		local start = 1
		while true do
			local from, inner, to = string.match(text, kind.pattern, start)
			if from == nil then
				break
			end
			local first, last = tonumber(from) :: number, (tonumber(to) :: number) - 1
			local word = kind.size == 1
				and kind.char == "_"
				and string.match(string.sub(text, first - 1, first - 1), "%w") ~= nil
			if free(first, last) and not word and not string.match(inner :: string, "%s$") then
				table.insert(
					found,
					{ from = first, to = last, size = kind.size, style = kind.style }
				)
				start = last + 1
			else
				start = first + 1
			end
		end
	end
	table.sort(found, function(a: Styled, b: Styled): boolean
		return a.from < b.from
	end)
	local out: Line = {}
	local at = 1
	for _, one in found do
		if one.from > at then
			table.insert(out, { text = string.sub(text, at, one.from - 1), style = style })
		end
		table.insert(
			out,
			{ text = string.sub(text, one.from + one.size, one.to - one.size), style = one.style }
		)
		at = one.to + 1
	end
	if at <= #text or #out == 0 then
		table.insert(out, { text = string.sub(text, at), style = style })
	end
	return out
end

-- `prose`, a line of Markdown, as spans (`inline`), its links as what they're
-- called: pressed, `follow` gets where they go.
local function linked(prose: string, follow: (target: string) -> ()): Line
	local out: Line = {}
	local at = 1
	local function plain(to: number)
		if to >= at then
			for _, span in M.inline(string.sub(prose, at, to)) do
				table.insert(out, span)
			end
		end
	end
	local from = 1
	while true do
		local first, last, label, target = string.find(prose, "%[([^%]]*)%]%(([^%s%)]+)%)", from)
		-- An address by itself, without the sentence's end.
		local bare, _, address = string.find(prose, "(https?://[^%s<>%)%]]+)", from)
		if bare and address and (first == nil or bare < first) then
			address = string.gsub(address, "[.,;:!?'\"]+$", "")
			first, last, label, target = bare, bare + #address - 1, address, address
		end
		if first == nil or last == nil or target == nil then
			break
		end
		local start, stop, goes = first :: number, last :: number, target :: string
		-- One in code is code.
		local _, ticks = string.gsub(string.sub(prose, 1, start - 1), "`", "")
		if ticks % 2 == 0 then
			plain(start - 1)
			table.insert(out, {
				text = if label and label ~= "" then label else goes,
				style = "markdown.link",
				press = function()
					follow(goes)
				end,
			})
			at = stop + 1
		end
		from = stop + 1
	end
	plain(#prose)
	return if #out > 0 then out else M.inline(prose)
end

--- Markdown `text` as `text` lays it out, prose wrapped to the view's
--- width and its inline markup styled (`inline`), except that code
--- (fenced) and tables keep their lines, cut short with … at the edge, so
--- a box-drawn table or a stack trace stays lined up. A table's columns
--- are lined up first. With `follow`, links in prose show as what they're
--- called, and pressing one calls it with where it goes.
function M.markdown(text: string, follow: ((target: string) -> ())?): Node
	-- Runs of lines: prose to wrap, or lines to keep as they are.
	local runs: { { kept: boolean, lines: { string } } } = {}
	local function spans(prose: string): Line
		return if follow then linked(prose, follow) else M.inline(prose)
	end
	local function add(kept: boolean, line: string)
		local last = runs[#runs]
		if last and last.kept == kept then
			table.insert(last.lines, line)
		else
			table.insert(runs, { kept = kept, lines = { line } })
		end
	end
	local lines = string.split(text, "\n")
	local i = 1
	while i <= #lines do
		local line = lines[i]
		if string.match(line, "^%s*```") then
			-- Fenced code, to its closing fence (or the end).
			add(true, line)
			i += 1
			while i <= #lines do
				local inside = lines[i]
				add(true, inside)
				i += 1
				if string.match(inside, "^%s*```") then
					break
				end
			end
		elseif string.match(line, "^%s*|") and tables.aligns(lines[i + 1] or "") then
			local rows: { string } = {}
			while i <= #lines and string.match(lines[i], "^%s*|") do
				table.insert(rows, lines[i])
				i += 1
			end
			local grid = tables.grid(rows)
			local lined: { string } = if grid
				then tables.write(grid, function(cell: string): number
					return width(cell)
				end)
				else rows
			for _, row in lined do
				add(true, row)
			end
		else
			add(false, line)
			i += 1
		end
	end
	return {
		lay = function(cells: number): { Line }
			local out: { Line } = {}
			for _, run in runs do
				if run.kept then
					for _, kept in run.lines do
						table.insert(out, { { text = clip(kept, cells) } })
					end
				else
					local paragraphs: { Line } = {}
					for _, prose in run.lines do
						table.insert(paragraphs, spans(prose))
					end
					for _, laid in wrap(paragraphs, cells) do
						table.insert(out, laid)
					end
				end
			end
			return out
		end,
	}
end

--- An empty line.
function M.gap(): Node
	return M.line({})
end

--- `children` one under another.
function M.column(children: { Node }): Node
	return {
		parts = children,
		lay = function(cells: number): { Line }
			local out: { Line } = {}
			for _, child in children do
				for _, line in child.lay(cells) do
					table.insert(out, line)
				end
			end
			return out
		end,
	}
end

--- A part `build` makes, laid out again only when `version` or the width
--- changes; until then a view keeps its lines, its marks and its place in
--- the buffer as they are. A history of messages, each keyed by its id and
--- versioned by its length, draws only the one streaming in. Keys are the
--- view's own, one per part; a part is kept among a column's parts. With
--- `any_width`, its lines don't depend on the width (the view wraps them,
--- like a message's text), so a resize keeps them too.
function M.keyed(key: string, version: any, build: () -> Node, opts: { any_width: boolean? }?): Node
	return {
		key = key,
		version = version,
		any_width = opts and opts.any_width,
		lay = function(cells: number): { Line }
			return build().lay(cells)
		end,
	}
end

-- How wide `line` is in cells.
local function line_width(line: Line): number
	local n = 0
	for _, span in line do
		n += width(span.text)
	end
	return n
end

--- `left`, with `right` against the right edge a cell in from it, as a
--- file's change or a session's progress sit in the drawer. `left` is cut
--- to leave room; the padding takes the first span's value, and `press`
--- (default: the first span's).
function M.spread(left: { Span }, right: { Span }, press: (() -> ())?): Node
	return {
		lay = function(cells: number): { Line }
			local meta = line_width(right)
			if meta == 0 then
				return { table.clone(left) }
			end
			local out = fit(left, cells - meta - 2)
			local first = left[1]
			table.insert(out, {
				text = string.rep(" ", math.max(cells - 1 - meta - line_width(out), 1)),
				value = first and first.value,
				press = press or (first and first.press),
			})
			for _, span in right do
				table.insert(out, table.clone(span))
			end
			return { out }
		end,
	}
end

--- A line across the width in "ui.rule", with `label` in the middle in
--- `style`, as a day starts in a chat room.
function M.rule(label: string?, style: string?): Node
	return {
		lay = function(cells: number): { Line }
			local text = if label and label ~= "" then ` {clip(label, cells - 4)} ` else ""
			local rest = cells - width(text)
			local left = rest // 2
			return {
				{
					{ text = string.rep("─", left), style = "ui.rule" },
					{ text = text, style = style },
					{ text = string.rep("─", rest - left), style = "ui.rule" },
				},
			}
		end,
	}
end

-- The widest line `node` draws when given `cells`.
local function natural(node: Node, cells: number): number
	local widest = 1
	for _, line in node.lay(cells) do
		widest = math.max(widest, line_width(line))
	end
	return widest
end

-- Widths for a row's children in `cells`. A child that fills whatever it's
-- given (a chart, a rule) shares what's left after the others, which get
-- what they need, so a table beside a chart keeps its columns. When even
-- they don't fit, the narrowest are served first and the rest split evenly.
local function shares(children: { Node }, cells: number, gap: number): { number }
	local n = #children
	local room = math.max(cells - gap * (n - 1), n)
	local needs: { number } = {}
	local fills: { number } = {}
	local sized: { number } = {}
	for i, child in children do
		needs[i] = natural(child, cells)
		table.insert(if needs[i] >= cells then fills else sized, i)
	end
	local budget = room - #fills * math.max(room // (2 * n), 1)
	table.sort(sized, function(a, b)
		return needs[a] < needs[b]
	end)
	local widths: { number } = {}
	for k, i in sized do
		widths[i] = math.max(math.min(needs[i], budget // (#sized - k + 1)), 1)
		budget -= widths[i]
		room -= widths[i]
	end
	for k, i in fills do
		widths[i] = math.max(room // (#fills - k + 1), 1)
		room -= widths[i]
	end
	return widths
end

--- `children` side by side, `gap` cells apart, sharing the width evenly
--- unless `widths` says how wide each is (the last taking what's left), or
--- with `fit` each as wide as it is, as a row of buttons.
function M.row(
	children: { Node },
	opts: { gap: number?, widths: { number }?, fit: boolean? }?
): Node
	local gap = (opts and opts.gap) or 2
	local fixed: { number } = (opts and opts.widths) or {}
	local fitted = opts ~= nil and opts.fit == true
	return {
		lay = function(cells: number): { Line }
			local n = #children
			local widths: { number } = if next(fixed) == nil and not fitted
				then shares(children, cells, gap)
				else {}
			local each = math.max((cells - gap * (n - 1)) // math.max(n, 1), 1)
			local used = 0
			for i = 1, n do
				local given = widths[i] or fixed[i]
				if fitted then
					given = natural(children[i], cells)
				end
				widths[i] = if given and i < n
					then given
					elseif i == n then math.max(cells - used - gap * (n - 1), 1)
					else each
				used += widths[i]
			end
			local laid: { { Line } } = {}
			local height = 0
			for i, child in children do
				laid[i] = child.lay(widths[i])
				height = math.max(height, #laid[i])
			end
			local out: { Line } = {}
			for r = 1, height do
				local line: Line = {}
				for i = 1, n do
					local part = fit(laid[i][r] or {}, widths[i])
					for _, span in part do
						table.insert(line, span)
					end
					if i < n then
						local pad = widths[i] - line_width(part) + gap
						table.insert(line, { text = string.rep(" ", math.max(pad, 0)) })
					end
				end
				table.insert(out, line)
			end
			return out
		end,
	}
end

-- The top border of a box `inner` cells wide inside, with `title` on it.
local function top_border(title: string, inner: number, border: string): Line
	local head = if title == "" then "" else ` {title} `
	local rest = string.rep("─", math.max(inner + 1 - width(head), 0))
	return { { text = "╭─" .. head .. rest .. "╮", style = border } }
end

--- `child` in a box with `title` on its top border, drawn in `style`.
function M.box(title: string, child: Node, style: string?): Node
	local border = style or "markdown.table"
	return {
		lay = function(cells: number): { Line }
			local inner = math.max(cells - 4, 1)
			local out: { Line } = { top_border(title, inner, border) }
			for _, laid in child.lay(inner) do
				local line = fit(laid, inner)
				local row: Line = { { text = "│ ", style = border, plain = true } }
				for _, span in line do
					table.insert(row, span)
				end
				local pad = string.rep(" ", math.max(inner - line_width(line), 0))
				table.insert(row, { text = pad, plain = true })
				table.insert(row, { text = " │", style = border, plain = true })
				table.insert(out, row)
			end
			table.insert(
				out,
				{ { text = "╰" .. string.rep("─", inner + 2) .. "╯", style = border } }
			)
			return out
		end,
	}
end

--- The top border of a box with `title` on it, drawn in `style`, as the
--- last line of a view whose input (see `M.mount`) is the box's inside,
--- framed by `M.input_sides`.
function M.box_top(title: string, style: string?): Node
	local border = style or "markdown.table"
	return {
		lay = function(cells: number): { Line }
			return { top_border(title, cells - 4, border) }
		end,
	}
end

--- Marks framing lines `first` (0-based) to the last of `buffer` as the
--- inside of a box `cells` wide, as what's written in an agent's box or
--- Hoard's: "│ " before each line and "│" after one short enough to
--- have it, and with `bottom`, that line under the last. The marks are
--- empty ranges, so `style` stays off what's written.
function M.input_sides(
	buffer: greed.Buffer,
	first: number,
	cells: number,
	style: string,
	bottom: greed.MarkLine?
): { greed.Mark }
	local marks: { greed.Mark } = {}
	local count = buffer:line_count()
	for line = first, count - 1 do
		local from = buffer:line_start(line)
		local to = if line + 1 < count then buffer:line_start(line + 1) - 1 else buffer:len()
		table.insert(
			marks,
			{ from = from, to = from, style = style, text = "│ ", wrapped = true }
		)
		-- Text after a line's end is drawn a cell from it.
		local pad = cells - 4 - width(buffer:slice(from, to))
		if pad >= 0 then
			table.insert(marks, {
				from = from,
				to = from,
				style = style,
				text = string.rep(" ", pad) .. "│",
				eol = true,
			})
		end
	end
	if bottom then
		local last = buffer:line_start(count - 1)
		table.insert(marks, { from = last, to = last, style = style, lines = { bottom } })
	end
	return marks
end

--- Marks drawing lines `first` (0-based) to the last of `buffer` as a
--- card, as the box you write in to an agent or a chat room: each row on `style`'s
--- background with `accent`'s "▎ " in front, and with `under`, that line
--- in the card under the last, `cells` wide. Nothing is drawn on the
--- right, so a view narrower than `cells` cuts the card without breaking
--- it. The bar and the line are empty ranges, so `accent` stays off what's
--- written. With `empty`, an empty box says it in "ui.input.hint", like
--- "Message #plans…". While what you type doesn't go into the box (see
--- core.writable's `typing_into`, which says when to draw it again), its
--- bar is `accent` with ".idle" after it, like "ui.input.bar.idle".
--- The card's lines stay at the bottom of the buffer's views while what's
--- above scrolls (`buffer:set_pinned`).
function M.input_card(
	buffer: greed.Buffer,
	first: number,
	cells: number,
	style: string,
	accent: string,
	under: greed.MarkLine?,
	empty: string?
): { greed.Mark }
	local marks: { greed.Mark } = {}
	local count = buffer:line_count()
	buffer:set_pinned(count - first)
	if not writable.typing_into(buffer) then
		accent ..= ".idle"
	end
	for line = first, count - 1 do
		local from = buffer:line_start(line)
		local to = if line + 1 < count then buffer:line_start(line + 1) - 1 else buffer:len()
		table.insert(marks, { from = from, to = to, style = style, line = true })
		table.insert(
			marks,
			{ from = from, to = from, style = accent, text = "▎ ", wrapped = true }
		)
	end
	local start = buffer:line_start(first)
	if empty and buffer:len() == start then
		table.insert(marks, { from = start, to = start, style = "ui.input.hint", text = empty })
	end
	if under then
		local pieces: { any } = { { text = "▎ ", style = accent } }
		local used = 2
		local given: { any } = if type(under) == "string"
			then { { text = under } }
			else under :: any
		for _, piece in given do
			table.insert(pieces, piece)
			used += width(piece.text)
		end
		-- Filled to the view's edge, as the card's lines above are, even
		-- when its pieces were laid out narrower.
		local fill = math.max(cells, M.width(buffer))
		if used < fill then
			table.insert(pieces, { text = string.rep(" ", fill - used) })
		end
		local last = buffer:line_start(count - 1)
		table.insert(marks, { from = last, to = last, style = style, lines = { pieces :: any } })
	end
	return marks
end

-- How many cells a progress bar takes.
local BAR = 20

--- How far something long has got: `label`, then a bar and "40,000 of
--- 143,691" when how much there is (`of`) is known, else just how much is
--- `done` so far.
function M.progress(label: string, done: number, of: number?): Node
	if of == nil or of <= 0 then
		return M.line({ M.span(`{label}: `, "comment"), M.span(text_helpers.count(done)) })
	end
	local filled = math.clamp(math.floor(done / of * BAR + 0.5), 0, BAR)
	return M.line({
		M.span(`{label} `, "comment"),
		M.span("▕", "comment"),
		M.span(string.rep("█", filled), "function"),
		M.span(string.rep("░", BAR - filled), "comment"),
		M.span("▏ ", "comment"),
		M.span(`{text_helpers.count(done)} of {text_helpers.count(of)}`),
	})
end

--- A button: its label in the theme's `ui.button` (a badge in the window),
--- calling `on_press` when pressed.
function M.button(label: string, on_press: () -> ()): Node
	return M.line({ { text = ` {label} `, style = "ui.button", press = on_press } })
end

--- A field: `label: [ value ]`; pressing it asks for a new value, which
--- goes to `on_change`.
function M.field(label: string, value: string, on_change: (value: string) -> ()): Node
	local shown = if value == "" then "    " else value
	return M.line({
		{ text = `{label}: ` },
		{
			text = `[ {shown} ]`,
			style = "markdown.field",
			press = function()
				greed.spawn(function()
					local typed = prompt.ask(label, value)
					if typed ~= nil then
						on_change(typed)
					end
				end)
			end,
		},
	})
end

--- A box to tick: `☑ label` or `☐ label`, pressing it giving `on_change`
--- the other.
function M.toggle(label: string, on: boolean, on_change: (on: boolean) -> ()): Node
	return M.line({
		{
			text = `{if on then "☑" else "☐"} {label}`,
			style = if on then "markdown.chosen" else "markdown.choice",
			press = function()
				on_change(not on)
			end,
		},
	})
end

--- A border across columns `widths` wide: `left`, `middle` between
--- columns and `right`, e.g. "├", "┼", "┤".
function M.border(widths: { number }, left: string, middle: string, right: string): string
	local parts: { string } = {}
	for _, w in widths do
		table.insert(parts, string.rep("─", w + 2))
	end
	return left .. table.concat(parts, middle) .. right
end

-- A table's column, as it's drawn.
type TableColumn = { name: string, title: string, right: boolean }

--- How `ui.table` draws: `columns` (names, or `{ name, title?, right? }`)
--- over `rows`, each a row of values by column name; pressing a row calls
--- `on_open` with it. `widest` caps each column at that many cells.
---
--- `plain` draws it as a terminal tool lists things: a header line, then a
--- row a line with no borders, the columns spread over the width, each
--- row its line's value (`View:value_at`). `sort` ("AGE", or "-AGE" for the
--- largest first) sorts the rows as `core.data.sort` does and shows which
--- way by the column's title. `style` gives a row's style; `marked` says
--- which rows are marked, drawn as an active chip. `more` adds a line
--- saying there's more than shown.
export type TableSpec = {
	columns: { any },
	rows: { { [string]: any } },
	on_open: ((row: { [string]: any }, index: number) -> ())?,
	widest: number?,
	plain: boolean?,
	sort: string?,
	style: ((row: { [string]: any }) -> string?)?,
	marked: ((row: { [string]: any }) -> boolean)?,
	more: boolean?,
}

--- A table, as `TableSpec` says. A column holding only numbers lines up
--- on the right. Columns take the room they're given, the widest giving
--- some up when there's too little.
function M.table(spec: TableSpec): Node
	local columns: { TableColumn } = {}
	local named: { data.Column } = {}
	for _, given in spec.columns do
		local c: any = if type(given) == "string" then { name = given } else given
		local right = c.right
		if right == nil then
			right = #spec.rows > 0
			for _, row in spec.rows do
				local v = row[c.name]
				right = right and (v == nil or type(v) == "number")
			end
		end
		table.insert(columns, { name = c.name, title = c.title or c.name, right = right })
		table.insert(named, { name = c.name })
	end
	local rows = spec.rows
	if spec.sort then
		local t: data.Table = { columns = named, rows = rows }
		rows = data.sort(t, spec.sort).rows
		local by, desc = data.sort_column(t, spec.sort)
		for _, c in columns do
			if c.name == by then
				c.title ..= if desc then "↓" else "↑"
			end
		end
	end
	-- A cell is one line: tabs and line breaks (a log line's, say) become
	-- spaces, so its width is what's drawn.
	local function show(value: any): string
		return if value == nil then "" else (string.gsub(formula.show(value), "%c", " "))
	end
	local plain = spec.plain == true
	local cell_style = if plain then nil else "markdown.table.cell"
	local styles: { [number]: string? } = {}
	for i, row in rows do
		styles[i] = if spec.marked and spec.marked(row)
			then "ui.chip.active"
			else (spec.style and spec.style(row)) or cell_style
	end
	-- Room taken besides the cells: borders and padding, or gaps.
	local around = if plain then 2 else 3
	local header = if plain then "shell.table.header" else "markdown.table.header"
	local border = "markdown.table"
	return {
		lay = function(cells: number): { Line }
			local widest = spec.widest or math.huge
			local widths: { number } = {}
			for i, c in columns do
				local w = width(c.title)
				for _, row in rows do
					w = math.max(w, width(show(row[c.name])))
				end
				widths[i] = math.clamp(w, 1, widest)
			end
			local function total(): number
				local n = if plain then -around else 1
				for _, w in widths do
					n += w + around
				end
				return n
			end
			-- Narrower until it fits: the widest columns give up room first.
			while total() > cells do
				local most, at = 0, 0
				for i, w in widths do
					if w > most then
						most, at = w, i
					end
				end
				if most <= 3 then
					break
				end
				widths[at] -= 1
			end
			if plain and #widths > 0 and total() < cells then
				local extra = (cells - total()) // #widths
				for i in widths do
					widths[i] += extra
				end
			end
			local function rule(left: string, middle: string, right: string): Line
				return { { text = M.border(widths, left, middle, right), style = border } }
			end
			local function padded(value: string, i: number, style: string?): string
				local shown = clip(value, widths[i])
				local room = widths[i] - width(shown)
				return if columns[i].right and style ~= header
					then string.rep(" ", room) .. shown
					else shown .. string.rep(" ", room)
			end
			local function cells_of(
				values: { string },
				style: string?,
				press: (() -> ())?,
				row: any?
			): Line
				if plain then
					local parts: { string } = {}
					for i, value in values do
						parts[i] = padded(value, i, style)
					end
					return {
						{
							text = table.concat(parts, "  "),
							style = style,
							press = press,
							value = row,
						},
					}
				end
				local line: Line = { { text = "│ ", style = border } }
				for i, value in values do
					table.insert(
						line,
						{ text = padded(value, i, style), style = style, press = press }
					)
					table.insert(
						line,
						{ text = if i < #values then " │ " else " │", style = border }
					)
				end
				return line
			end
			local titles: { string } = {}
			for _, c in columns do
				table.insert(titles, c.title)
			end
			local out: { Line } = if plain
				then { cells_of(titles, header) }
				else {
					rule("┌", "┬", "┐"),
					cells_of(titles, header),
					rule("├", "┼", "┤"),
				}
			local open = spec.on_open
			for index, row in rows do
				local values: { string } = {}
				for _, c in columns do
					table.insert(values, show(row[c.name]))
				end
				local press = if open
					then function()
						open(row, index)
					end
					else nil
				table.insert(out, cells_of(values, styles[index], press, row))
			end
			if not plain then
				table.insert(out, rule("└", "┴", "┘"))
			end
			if spec.more then
				table.insert(out, { M.span("…", "comment") })
			end
			return out
		end,
	}
end

--- A row of a grid: its cells, each some spans; what the row stands for
--- (`value`, under the cursor anywhere on its line); a style for its line.
export type GridRow = { cells: { { Span } }, value: any?, line: string? }

--- `rows` lined up in columns `gap` cells apart (2), without borders, like
--- a list of things with a few facts each. Each column is as wide as its
--- widest cell; a line ends where its last cell does.
function M.grid(rows: { GridRow }, opts: { gap: number? }?): Node
	local gap = (opts and opts.gap) or 2
	return {
		lay = function(_cells: number): { Line }
			local widths: { number } = {}
			for _, row in rows do
				for c, cell in row.cells do
					widths[c] = math.max(widths[c] or 0, line_width(cell))
				end
			end
			local out: { Line } = {}
			for _, row in rows do
				local line: Line = {}
				-- Cells up to the last one with something in it.
				local last = #row.cells
				while last > 0 and line_width(row.cells[last]) == 0 do
					last -= 1
				end
				for c = 1, last do
					local cell = row.cells[c]
					for _, span in cell do
						local placed = table.clone(span)
						placed.value = row.value
						table.insert(line, placed)
					end
					if c < last then
						local pad = widths[c] - line_width(cell) + gap
						table.insert(line, { text = string.rep(" ", pad), value = row.value })
					end
				end
				if #line == 0 then
					table.insert(line, { text = "", value = row.value })
				end
				line[1].line = row.line
				table.insert(out, line)
			end
			return out
		end,
	}
end

--- `text` as spans, the characters at `matched` (byte offsets, as
--- `greed.fuzzy_positions` gives them) in `style` ("ui.menu.match"), the
--- rest in `rest`: how a menu shows what a search matched.
function M.matched(text: string, matched: { number }, style: string?, rest: string?): { Span }
	local hit: { [number]: boolean } = {}
	for _, at in matched do
		hit[at] = true
	end
	local out: { Span } = {}
	local run: string, on = "", false
	for at, code in utf8.codes(text) do
		local now = hit[at - 1] == true
		if now ~= on and run ~= "" then
			table.insert(out, { text = run, style = if on then style or "ui.menu.match" else rest })
			run = ""
		end
		run ..= utf8.char(code)
		on = now
	end
	if run ~= "" or #out == 0 then
		table.insert(
			out,
			{ text = run :: string, style = if on then style or "ui.menu.match" else rest }
		)
	end
	return out
end

--- `items` one a line, each drawn as `spans(item)`, the item its line's
--- value. Pressing a line calls `open` with its item, except on a span
--- with a press of its own. The `current` one (by index) is marked as a
--- menu marks its selected row, for a list whose cursor is somewhere
--- else, like in a picker's query. With `meta`, what it gives for an item
--- sits against the right edge, as `spread` puts it. With `cut`, a line
--- too long for the width is cut there, as a sidebar's rows are; else the
--- view wraps it.
function M.list<T>(
	items: { T },
	spans: (item: T) -> { Span },
	opts: {
		open: ((item: T) -> ())?,
		current: number?,
		meta: ((item: T) -> { Span })?,
		cut: boolean?,
	}?
): Node
	local open = opts and opts.open
	local current = opts and opts.current
	local meta = opts and opts.meta
	local cut = opts ~= nil and opts.cut == true
	local lines: { Node } = {}
	for i, item in items do
		local parts = spans(item)
		local right = if meta then meta(item) else {}
		-- One press for the whole row, so it's one widget.
		local press = if open
			then function()
				open(item)
			end
			else nil
		for _, list in { parts, right } do
			for _, span in list do
				span.value = item
				span.press = span.press or press
			end
		end
		if i == current then
			if #parts == 0 then
				table.insert(parts, { text = "", value = item })
			end
			parts[1].line = "ui.menu.selected"
		end
		if line_width(right) > 0 then
			table.insert(lines, M.spread(parts, right, press))
		elseif cut then
			table.insert(lines, {
				lay = function(cells: number): { Line }
					return { fit(parts, cells) }
				end,
			})
		else
			table.insert(lines, M.line(parts))
		end
	end
	return M.column(lines)
end

-- Some lines drawn: their text and marks, from 0 at the first line's
-- start; each pressable span a mark whose action is `ui-press`, its data
-- the index of what it does in `presses`; each line's value by 0-based
-- line, where each span with a value is, and where tagged spans are. A
-- keyed part's also says what it was drawn for.
type Piece = {
	text: string,
	lines: { string },
	marks: { greed.Mark },
	presses: { () -> () },
	values: { [number]: any },
	valued: { { from: number, to: number, value: any } },
	spots: { [string]: { { from: number, to: number } } },
	key: string?,
	version: any,
	cells: number?,
}

local function piece_of(lines: { Line }): Piece
	local texts: { string } = {}
	local piece: Piece = {
		text = "",
		lines = texts,
		marks = {},
		presses = {},
		values = {},
		valued = {},
		spots = {},
	}
	local marks, presses, values, valued, spots =
		piece.marks, piece.presses, piece.values, piece.valued, piece.spots
	local at = 0
	-- Where the last pressable span ended, to join the next if it does the same.
	local last_press_end: number? = nil
	-- Text of one language so far, as one mark: it ends at a line with
	-- none of it.
	local run: greed.Mark? = nil
	for n, line in lines do
		local parts: { string } = {}
		local start = at
		local line_style: string? = nil
		local in_run = false
		for _, span in line do
			local from = at
			at += #span.text
			local language = span.language
			if language then
				if run and run.language == language then
					run.to = at
				else
					local started: greed.Mark =
						{ from = from, to = at, style = "", language = language }
					run = started
					table.insert(marks, started)
				end
				in_run = true
			end
			if span.plain and span.text ~= "" then
				table.insert(marks, { from = from, to = at, style = "", plain = true })
			end
			-- A line is one line of the buffer; a newline in a span would
			-- throw off where every later piece is. A space is as long.
			table.insert(parts, (string.gsub(span.text, "\n", " ")))
			if span.value ~= nil then
				if values[n - 1] == nil then
					values[n - 1] = span.value
				end
				table.insert(valued, { from = from, to = at, value = span.value })
			end
			line_style = line_style or span.line
			local tag = span.tag
			if tag then
				local list = spots[tag] or {}
				spots[tag] = list
				table.insert(list, { from = from, to = at })
			end
			if span.press then
				-- Spans side by side doing the same are one widget, like a
				-- list's row with its name and what's by the edge.
				if presses[#presses] ~= span.press or last_press_end ~= from then
					table.insert(presses, span.press)
				end
				last_press_end = at
				table.insert(marks, {
					from = from,
					to = at,
					style = span.style or "",
					action = "ui-press",
					data = { ui = #presses },
				})
			elseif span.style and span.text ~= "" then
				table.insert(marks, { from = from, to = at, style = span.style })
			end
			if span.marks then
				for _, mark in span.marks do
					local moved = table.clone(mark)
					moved.from += from
					moved.to += from
					table.insert(marks, moved)
				end
			end
		end
		if line_style then
			table.insert(
				marks,
				{ from = start, to = at, style = line_style :: string, line = true }
			)
		end
		if not in_run then
			run = nil
		end
		table.insert(texts, table.concat(parts))
		at += 1
	end
	piece.text = table.concat(texts, "\n")
	return piece
end

--- `node` as text and marks for `cells` wide: each pressable span a mark
--- whose action is `ui-press`, with its index in `presses`; and what else
--- the drawing says (`Drawn`).
function M.draw(node: Node, cells: number): (string, { greed.Mark }, { () -> () }, Drawn)
	local piece = piece_of(node.lay(cells))
	return piece.text, piece.marks, piece.presses, { values = piece.values, spots = piece.spots }
end

--- `lines` (a node laid out) as lines a mark shows under a line (a mark's
--- `lines`): drawn, not text, so their widgets can't be pressed.
function M.pieces(lines: { Line }): { greed.MarkLine }
	local out: { greed.MarkLine } = {}
	for _, line in lines do
		local pieces: { { text: string, style: string?, action: string? } } = {}
		for _, span in line do
			table.insert(pieces, { text = span.text, style = span.style })
		end
		table.insert(out, pieces)
	end
	return out
end

-- `node` laid out `cells` wide as pieces, top to bottom: each keyed part
-- one, taken from `cache` if it was drawn for the same version and width,
-- and the lines between them one each. Every keyed piece goes in `seen`.
local function flatten(
	node: Node,
	cells: number,
	cache: { [string]: Piece },
	seen: { [string]: Piece }
): { Piece }
	local out: { Piece } = {}
	local loose: { Line } = {}
	local function flush()
		if #loose > 0 then
			table.insert(out, piece_of(loose))
			loose = {}
		end
	end
	local function walk(part: Node)
		local key = part.key
		if key ~= nil then
			flush()
			local piece = cache[key]
			local stale = piece == nil
				or piece.version ~= part.version
				or (piece.cells ~= cells and not part.any_width)
			if stale then
				piece = piece_of(part.lay(cells))
				piece.key, piece.version, piece.cells = key, part.version, cells
			end
			seen[key] = piece
			if #piece.lines > 0 then
				table.insert(out, piece)
			end
		elseif part.parts then
			for _, child in part.parts do
				walk(child)
			end
		else
			for _, line in part.lay(cells) do
				table.insert(loose, line)
			end
		end
	end
	walk(node)
	flush()
	return out
end

-- Where byte `column` of 0-based `line` is, at most its end and moved back
-- to the start of the character it falls in, as the line may have changed.
local function at_column(buffer: greed.Buffer, line: number, column: number): number
	local start = buffer:line_start(line)
	local text = buffer:slice(start, buffer:line_end(line))
	local i = math.min(column, #text) + 1
	-- Back over continuation bytes (10xxxxxx).
	while i > 1 and bit32.band(string.byte(text, i) or 0, 0xC0) == 0x80 do
		i -= 1
	end
	return start + i - 1
end

-- Makes lines `first` to `last_a` (1-based) of the `total_a` lines of
-- `buffer` from 0-based line `base` on, which end at byte `stop`, read as
-- lines `first` to `last_b` of the `total_b` that `new(i)` gives, as one
-- edit of the lines that differ. A cursor in what's replaced stays on its
-- line and column, rather than going to either end of the new text.
local function replace_lines(
	buffer: greed.Buffer,
	base: number,
	stop: number,
	total_a: number,
	total_b: number,
	first: number,
	last_a: number,
	last_b: number,
	new: (i: number) -> string
)
	-- Line `i` of them, 0-based in the buffer.
	local function at(i: number): number
		return base + i - 1
	end
	local function old(i: number): string
		return buffer:slice(buffer:line_start(at(i)), buffer:line_end(at(i)))
	end
	while first <= last_a and first <= last_b and old(first) == new(first) do
		first += 1
	end
	while last_a >= first and last_b >= first and old(last_a) == new(last_b) do
		last_a -= 1
		last_b -= 1
	end
	if last_a < first and last_b < first then
		return
	end
	-- Lines `first` to `last_a` of the old text become `first` to `last_b`.
	local from = if first <= total_a then buffer:line_start(at(first)) else stop
	local to = if last_a >= first then buffer:line_end(at(last_a)) else from
	local lines: { string } = {}
	for i = first, last_b do
		table.insert(lines, new(i))
	end
	local text = table.concat(lines, "\n")
	if last_a < first then
		-- Only lines added: they join with a line break on the right side.
		text = if first <= total_a then text .. "\n" else "\n" .. text
	elseif last_b < first then
		-- Only lines taken away, with the line break before or after them.
		if first > 1 then
			from = buffer:line_end(at(first - 1))
		elseif last_a < total_a then
			to = buffer:line_start(at(last_a + 1))
		end
	end
	local inside: { { view: greed.View, line: number, column: number } } = {}
	for _, shown in buffer:views() do
		local pos = shown:cursor()
		if pos >= from and pos <= to then
			local line = buffer:line_of(pos)
			table.insert(
				inside,
				{ view = shown, line = line, column = pos - buffer:line_start(line) }
			)
		end
	end
	buffer:edit(function(e)
		e:replace(from, to, text)
	end, { undo = false })
	for _, kept in inside do
		local pos = at_column(buffer, math.min(kept.line, buffer:line_count() - 1), kept.column)
		kept.view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	end
end

-- A piece where it's drawn: where it starts (byte and 0-based line) and
-- the ids its widgets' presses have.
type Placed = { piece: Piece, at: number, line: number, ids: { number } }

-- What's mounted, by buffer id: its view, what each widget does by id, the
-- pieces drawn and the keyed ones to reuse.
type Mounted = {
	view: View,
	presses: { [number]: () -> () },
	next: number,
	placed: { Placed },
	cache: { [string]: Piece },
	--- The namespace of its marks.
	ns: string,
	--- Whether what's after it is an input, written there and kept.
	input: boolean,
	--- Whether its first line is an input instead, drawn below it.
	above: boolean,
	--- Whether a burst of resizes is being drawn, and whether another
	--- came since it was drawn last.
	resizing: boolean?,
	resized: boolean?,
}

-- Where what `placed` draws ends, from where it starts.
local function end_of(placed: { Placed }): number
	local last = placed[#placed]
	return if last then last.at + #last.piece.text else 0
end

-- Where `entry`'s view starts in `buffer`: the byte, and the 0-based line.
-- Its pieces' places count from there.
local function base(entry: Mounted, buffer: greed.Buffer): (number, number)
	if entry.above then
		return buffer:line_end(0) + 1, 1
	end
	return 0, 0
end

local mounted: { [number]: Mounted } = {}

-- `piece`'s marks for it drawn at `at`, its widgets given ids in `entry`.
local function marks_of(entry: Mounted, piece: Piece, at: number): ({ greed.Mark }, { number })
	local ids: { number } = {}
	for i, press in piece.presses do
		entry.next += 1
		entry.presses[entry.next] = press
		ids[i] = entry.next
	end
	local out: { greed.Mark } = {}
	for _, mark in piece.marks do
		local moved = table.clone(mark)
		moved.from += at
		moved.to += at
		local data: any = mark.data
		if mark.action == "ui-press" and data then
			moved.data = { ui = ids[data.ui] }
		end
		table.insert(out, moved)
	end
	return out, ids
end

local function forget_presses(entry: Mounted, placed: Placed)
	for _, id in placed.ids do
		entry.presses[id] = nil
	end
end

-- The one of `placed` drawn at 0-based `line`, if any.
local function placed_at(placed: { Placed }, line: number): Placed?
	local lo, hi = 1, #placed
	while lo <= hi do
		local mid = (lo + hi) // 2
		local p = placed[mid]
		if line < p.line then
			hi = mid - 1
		elseif line >= p.line + #p.piece.lines then
			lo = mid + 1
		else
			return p
		end
	end
	return nil
end

-- Draws `pieces` in `buffer` where `entry`'s were, changing only the text
-- and marks of the pieces that changed: a piece kept as it was (the same
-- keyed piece) keeps its lines and marks as they are.
local function place(buffer: greed.Buffer, entry: Mounted, pieces: { Piece })
	local old = entry.placed
	local function same(a: Piece, b: Piece): boolean
		return a == b or (a.key == nil and b.key == nil and a.text == b.text)
	end
	local head = 0
	while head < #old and head < #pieces and same(old[head + 1].piece, pieces[head + 1]) do
		head += 1
	end
	local tail = 0
	while
		tail < #old - head
		and tail < #pieces - head
		and same(old[#old - tail].piece, pieces[#pieces - tail])
	do
		tail += 1
	end
	-- The new pieces' places, and each line's text by number.
	local placed: { Placed } = {}
	local at, count = 0, 0
	for i, piece in pieces do
		placed[i] = { piece = piece, at = at, line = count, ids = {} }
		count += #piece.lines
		at += #piece.text + 1
	end
	local function new(i: number): string
		local p = placed_at(placed, i - 1)
		return if p then p.piece.lines[i - p.line] else ""
	end
	local function marks_from(from_index: number, to_index: number): { greed.Mark }
		local start = base(entry, buffer)
		local marks: { greed.Mark } = {}
		for i = from_index, to_index do
			local own, ids = marks_of(entry, placed[i].piece, start + placed[i].at)
			placed[i].ids = ids
			table.move(own, 1, #own, #marks + 1, marks)
		end
		return marks
	end
	-- What the view says of its lines holds from the edit on, for those it
	-- tells about the change.
	entry.placed = placed
	if #old == 0 or #pieces == 0 then
		local lines: { string } = {}
		for i = 1, count do
			table.insert(lines, new(i))
		end
		local text = table.concat(lines, "\n")
		if entry.input and #old == 0 then
			-- Drawn first above what's written there.
			if #pieces > 0 then
				buffer:edit(function(e)
					e:replace(0, 0, text .. "\n")
				end, { undo = false })
			end
		elseif entry.input then
			-- Nothing to draw now: only what's written there is left.
			local stop = end_of(old) + 1
			buffer:edit(function(e)
				e:replace(0, stop, "")
			end, { undo = false })
		elseif entry.above and #old == 0 then
			-- Drawn first under the line that's written in.
			buffer:edit(function(e)
				e:replace(buffer:line_end(0), buffer:len(), "\n" .. text)
			end, { undo = false })
		else
			-- Nothing drawn before (or now): the buffer is whatever it holds.
			local total, wanted = buffer:line_count(), math.max(count, 1)
			replace_lines(buffer, 0, buffer:len(), total, wanted, 1, total, wanted, new)
		end
		for _, was in old do
			forget_presses(entry, was)
		end
		buffer:decorate(entry.ns, marks_from(1, #placed))
		return
	end
	local total_a = old[#old].line + #old[#old].piece.lines
	local kept_after = 0
	for i = #old - tail + 1, #old do
		kept_after += #old[i].piece.lines
	end
	local first = (if head > 0 then placed[head].line + #pieces[head].lines else 0) + 1
	local start, line = base(entry, buffer)
	replace_lines(
		buffer,
		line,
		start + end_of(old),
		total_a,
		count,
		first,
		total_a - kept_after,
		count - kept_after,
		new
	)
	-- Marks: the changed pieces' as one, and those of a piece of loose lines
	-- that read the same but were drawn again.
	for i = head + 1, #old - tail do
		forget_presses(entry, old[i])
	end
	local function redecorate(from_index: number, to_index: number)
		local last = placed[to_index]
		local from = base(entry, buffer)
		-- To the line break after it, where a mark of a piece taken away
		-- may have been squeezed.
		local stop = from + last.at + #last.piece.text + 1
		buffer:decorate(
			entry.ns,
			marks_from(from_index, to_index),
			{ from = from + placed[from_index].at, to = stop }
		)
	end
	for i, p in placed do
		local was = if i <= head
			then old[i]
			elseif i > #pieces - tail then old[#old - (#pieces - i)]
			else nil
		if was and was.piece == p.piece then
			p.ids = was.ids
		elseif was then
			forget_presses(entry, was)
			redecorate(i, i)
		end
	end
	if head + 1 <= #pieces - tail then
		redecorate(head + 1, #pieces - tail)
	end
end

-- The value of 0-based `line` of `entry`'s view.
local function value_of(entry: Mounted, line: number): any
	local own = line - (if entry.above then 1 else 0)
	local p = placed_at(entry.placed, own)
	return if p then p.piece.values[own - p.line] else nil
end

--- How wide `buffer` is shown: the narrowest view of it, else 80 cells.
function M.width(buffer: greed.Buffer): number
	local least: number? = nil
	for _, view in buffer:views() do
		local _, cols = view:size()
		if cols then
			least = math.min(least or cols, cols)
		end
	end
	return least or 80
end

-- How long `View:soon` waits to draw, gathering what's set meanwhile.
local SOON_MS = 16

-- How often a view that goes on resizing is drawn again.
local RESIZE_MS = 100

--- Draws `render(state)` into `buffer` for the width of its views, and
--- again whenever the state is set or a view of it is resized. Gives the
--- view, whose `set` merges into its state. With `key`, which names a
--- line's value, each cursor stays on the line of the same value as the
--- lines change places, like a list's row as it's sorted again.
---
--- Drawing again changes only the lines that changed, and a `keyed` part
--- whose version is the same isn't laid out again at all, so a long view
--- that changes at one end costs what that end does.
---
--- Its marks go in namespace `ns` ("ui"); `width` says how many cells wide
--- to lay it out (`M.width`). With `input`, it's drawn at the start of the
--- buffer and what's written after it is an input, like a chat's box: kept
--- as it is, the view read-only before it. With `above` too, the buffer's
--- first line is the input instead, like a picker's query, and the view is
--- drawn under it, its lines counted from the buffer's. With `keys` false it leaves the
--- buffer's keys (tab and shift-tab to go between widgets) to its plugin.
--- `after` is called after each drawing before a frame shows it, to draw
--- what goes with it; it can't wait. With `draw` false it's first drawn at
--- the first `redraw` or `set`, so it can be mounted while what `render`
--- reads is still being made.
function M.mount(
	buffer: greed.Buffer,
	render: (state: { [string]: any }) -> Node,
	state: { [string]: any }?,
	opts: {
		key: ((value: any) -> string)?,
		ns: string?,
		width: ((buffer: greed.Buffer) -> number)?,
		input: boolean?,
		above: boolean?,
		keys: boolean?,
		after: ((view: View) -> ())?,
		draw: boolean?,
	}?
): View
	local key = opts and opts.key
	local width_of = opts and opts.width or M.width
	-- An input under it, or over it.
	local above = opts ~= nil and opts.input == true and opts.above == true
	local input = opts ~= nil and opts.input == true and not above
	local after = opts and opts.after
	local entry: Mounted
	local view: View
	-- Each view's cursor: its line's value's key, and how far along it.
	local function held(): { { view: greed.View, key: string, column: number } }
		local out = {}
		if key == nil then
			return out
		end
		for _, shown in buffer:views() do
			local pos = shown:cursor()
			local line = buffer:line_of(pos)
			local value = value_of(entry, line)
			if value ~= nil then
				table.insert(
					out,
					{ view = shown, key = key(value), column = pos - buffer:line_start(line) }
				)
			end
		end
		return out
	end
	local function line_keyed(wanted: string): number?
		return view:line_of(function(value: any): boolean
			return (key :: (any) -> string)(value) == wanted
		end)
	end
	local soon = false
	view = {
		buffer = buffer,
		state = state or {},
		set = function(self: View, patch: { [string]: any })
			for k, v in patch do
				self.state[k] = v
			end
			self:redraw()
		end,
		soon = function(self: View, patch: { [string]: any }?)
			if patch then
				for k, v in patch do
					self.state[k] = v
				end
			end
			if soon then
				return
			end
			soon = true
			greed.spawn(function()
				greed.sleep(SOON_MS)
				soon = false
				self:redraw()
			end)
		end,
		redraw = function(self: View)
			if mounted[buffer:id()] ~= entry or entry.view ~= self or not buffer:valid() then
				return
			end
			local cursors = held()
			local seen: { [string]: Piece } = {}
			local pieces = flatten(render(self.state), width_of(buffer), entry.cache, seen)
			entry.cache = seen
			if above and #pieces == 0 then
				-- An empty line, for the input to come before.
				pieces = { piece_of({ {} }) }
			end
			local first = #entry.placed == 0
			-- No frame shows the new text with the old marks.
			atomic(function()
				place(buffer, entry, pieces)
				if input then
					buffer:set_readonly_before(self:input_start())
				elseif first then
					-- The first drawing went in at the cursor, which it
					-- pushed to the end: back to the top, or the input's end.
					local pos = if above then buffer:line_end(0) else 0
					for _, shown in buffer:views() do
						shown:set_selection({
							ranges = { { anchor = pos, head = pos } },
							primary = 1,
						})
					end
				end
				if after then
					after(self)
				end
			end)
			for _, cursor in cursors do
				local line = line_keyed(cursor.key)
				if line and cursor.view:valid() then
					local pos = at_column(buffer, line, cursor.column)
					cursor.view:set_selection({
						ranges = { { anchor = pos, head = pos } },
						primary = 1,
					})
				end
			end
		end,
		bind = function(_self: View, keys: { [string]: string }?)
			local all: { [string]: string } = {}
			if not (opts and opts.keys == false) then
				all.tab = "ui-next"
				all["shift-tab"] = "ui-prev"
			end
			local given: { [string]: string } = keys or {}
			for key, command in given do
				all[key] = command
			end
			buffer:set_keys(if next(all) then all else nil)
		end,
		unmount = function(self: View)
			if mounted[buffer:id()] == entry and entry.view == self then
				mounted[buffer:id()] = nil
			end
		end,
		value_at = function(_self: View, pos: number): any
			local line = buffer:line_of(pos)
			local p = placed_at(entry.placed, line - (if entry.above then 1 else 0))
			if p then
				local rel = pos - base(entry, buffer) - p.at
				for _, span in p.piece.valued do
					if rel >= span.from and rel < span.to then
						return span.value
					end
				end
			end
			return value_of(entry, line)
		end,
		values = function(_self: View): { any }
			local out: { any } = {}
			for _, p in entry.placed do
				for line = 0, #p.piece.lines - 1 do
					local value = p.piece.values[line]
					if value ~= nil then
						table.insert(out, value)
					end
				end
			end
			return out
		end,
		spots = function(_self: View, tag: string): { { from: number, to: number } }
			local out: { { from: number, to: number } } = {}
			local start = base(entry, buffer)
			for _, p in entry.placed do
				local spots = p.piece.spots[tag]
				if spots then
					for _, spot in spots do
						local at = start + p.at
						table.insert(out, { from = at + spot.from, to = at + spot.to })
					end
				end
			end
			return out
		end,
		each = function(_self: View, f: (line: number, value: any) -> ())
			local first = if entry.above then 1 else 0
			for _, p in entry.placed do
				for line = 0, #p.piece.lines - 1 do
					local value = p.piece.values[line]
					if value ~= nil then
						f(first + p.line + line, value)
					end
				end
			end
		end,
		line_of = function(_self: View, wanted: (value: any) -> boolean): number?
			local first = if entry.above then 1 else 0
			for _, p in entry.placed do
				for line = 0, #p.piece.lines - 1 do
					local value = p.piece.values[line]
					if value ~= nil and wanted(value) then
						return first + p.line + line
					end
				end
			end
			return nil
		end,
		value_on = function(_self: View, line: number): any
			return value_of(entry, line)
		end,
		input_start = function(_self: View): number
			if entry.above or #entry.placed == 0 then
				return 0
			end
			return math.min(end_of(entry.placed) + 1, buffer:len())
		end,
		input = function(self: View): string
			if entry.above then
				return buffer:slice(0, buffer:line_end(0))
			end
			return buffer:slice(self:input_start(), buffer:len())
		end,
	}
	entry = {
		view = view,
		presses = {},
		next = 0,
		placed = {},
		cache = {},
		ns = opts and opts.ns or "ui",
		input = input,
		above = above,
	} :: Mounted
	mounted[buffer:id()] = entry
	if not (opts and opts.keys == false) then
		view:bind(nil)
	end
	greed.plugin.cleanup(function()
		view:unmount()
	end)
	if not (opts and opts.draw == false) then
		view:redraw()
	end
	return view
end

--- The view mounted in `buffer`, if one is.
function M.of(buffer: greed.Buffer): View?
	local entry = mounted[buffer:id()]
	return if entry then entry.view else nil
end

-- Which widget a `ui-press` mark is part of: spans of one share it.
local function widget_of(mark: greed.Mark): any
	local data = mark.data
	return if type(data) == "table" then data.ui else nil
end

-- The widgets of the view in `buffer`, by where they start.
local function widgets(buffer: greed.Buffer): { number }
	local entry = mounted[buffer:id()]
	local pressed: { { from: number, ui: any } } = {}
	for _, mark in buffer:decorations(if entry then entry.ns else "ui") do
		if mark.action == "ui-press" then
			table.insert(pressed, { from = mark.from, ui = widget_of(mark) })
		end
	end
	table.sort(
		pressed,
		function(a: { from: number, ui: any }, b: { from: number, ui: any }): boolean
			return a.from < b.from
		end
	)
	-- Spans of one widget, side by side, are one stop.
	local starts: { number } = {}
	local last: any = nil
	for _, one in pressed do
		if one.ui == nil or one.ui ~= last then
			table.insert(starts, one.from)
		end
		last = one.ui
	end
	return starts
end

-- Enter where no widget is presses the next one to the right on its line,
-- as a field's label goes with its box.
buttons.offer(function(buffer: greed.Buffer, pos: number): buttons.Button?
	local entry = mounted[buffer:id()]
	if entry == nil then
		return nil
	end
	local stop = buffer:line_end(buffer:line_of(pos))
	local found: greed.Mark? = nil
	for _, mark in buffer:decorations(entry.ns) do
		if
			mark.action == "ui-press"
			and mark.from > pos
			and mark.from <= stop
			and (found == nil or mark.from < found.from)
		then
			found = mark
		end
	end
	return if found
		then { text = buffer:slice(found.from, found.to), action = "ui-press", from = found.from }
		else nil
end)

greed.command({
	name = "ui-press",
	doc = "Press the widget at the cursor in a plugin's view, as clicking it does",
	run = function(ctx)
		local entry = mounted[ctx.buffer:id()]
		if entry == nil then
			return
		end
		for _, mark in ctx.buffer:marks_at(ctx.view:cursor()) do
			local data = mark.data
			if mark.action == "ui-press" and type(data) == "table" then
				local press = entry.presses[data.ui]
				if press then
					press()
				end
				return
			end
		end
	end,
})

-- Moves the cursor to the widget `by` (1 or -1) from it, round the ends.
local function step(ctx: greed.Context, by: number)
	local starts = widgets(ctx.buffer)
	if #starts == 0 then
		return
	end
	local here = ctx.view:cursor()
	local to: number
	if by > 0 then
		to = starts[1]
		for _, at in starts do
			if at > here then
				to = at
				break
			end
		end
	else
		to = starts[#starts]
		for i = #starts, 1, -1 do
			if starts[i] < here then
				to = starts[i]
				break
			end
		end
	end
	ctx.view:set_selection({ ranges = { { anchor = to, head = to } }, primary = 1 })
end

greed.command({
	name = "ui-next",
	doc = "Go to the next widget of a plugin's view",
	run = function(ctx)
		step(ctx, 1)
	end,
})

greed.command({
	name = "ui-prev",
	doc = "Go to the widget before in a plugin's view",
	run = function(ctx)
		step(ctx, -1)
	end,
})

-- The widget the cursor is on is highlighted, so it's plain which one
-- `enter` presses.
greed.on("selection.changed", function(event: greed.SelectionChanged)
	local buffer = event.view:buffer()
	local entry = mounted[buffer:id()]
	if entry == nil then
		return
	end
	-- The mark of widget `ui` at `pos`, if one is there.
	local function widget_at(pos: number, ui: any): greed.Mark?
		for _, mark in buffer:marks_at(pos) do
			if mark.action == "ui-press" and (ui == nil or widget_of(mark) == ui) then
				return mark
			end
		end
		return nil
	end
	local marks: { greed.Mark } = {}
	local mark = widget_at(event.view:cursor(), nil)
	if mark then
		local from, to = mark.from, mark.to
		local line = buffer:line_of(from)
		local start, stop = buffer:line_start(line), buffer:line_end(line)
		local ui = widget_of(mark)
		if from == to then
			-- A row's mark (a list's) is empty: the whole row lights up.
			from, to = start, stop
		elseif ui ~= nil then
			-- A widget of spans side by side, like a list's row with a label
			-- on the right, lights up whole.
			while from > start do
				local before = widget_at(from - 1, ui)
				if before == nil or before.from >= from then
					break
				end
				from = before.from
			end
			while to < stop do
				local after = widget_at(to, ui)
				if after == nil or after.to <= to then
					break
				end
				to = after.to
			end
		end
		table.insert(marks, { from = from, to = to, style = "ui.menu.selected" })
	end
	buffer:decorate(entry.ns .. "-focus", marks)
end)

-- A view resized is drawn for its new width at once; while it goes on
-- resizing, as when its edge is dragged, it's drawn again at most every
-- RESIZE_MS, and once more for where it ends.
greed.on("view.resized", function(event: greed.ViewResized)
	local entry = mounted[event.view:buffer():id()]
	if entry == nil then
		return
	end
	if entry.resizing then
		entry.resized = true
		return
	end
	entry.resizing = true
	entry.view:redraw()
	greed.spawn(function()
		greed.sleep(RESIZE_MS)
		while entry.resized do
			entry.resized = false
			entry.view:redraw()
			greed.sleep(RESIZE_MS)
		end
		entry.resizing = false
	end)
end)

greed.on("buffer.closed", function(event)
	mounted[event.id] = nil
end)

return M
