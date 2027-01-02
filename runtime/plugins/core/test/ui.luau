local test = require("@greed/test")
local greed = require("@greed")
local core = require("@core")

local ui = core.ui

-- A buffer of its own in the main view, for a view to be mounted in.
local function shown(t: test.TestContext): greed.Buffer
	t:buffer("|")
	local buffer = greed.create_buffer("test-ui", "", { readonly = true })
	greed.view():show(buffer)
	buffer:set_line_numbers(false)
	return buffer
end

local function text_of(buffer: greed.Buffer): string
	return buffer:slice(0, buffer:len())
end

test("a view draws its state, and again when it's set", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function(state)
		return ui.column({
			ui.line({ ui.span("Count: "), ui.span(tostring(state.n), "markdown.value") }),
			ui.text("Words wrap at the width of the view they're in, at spaces."),
		})
	end, { n = 1 })
	local text = text_of(buffer)
	assert(string.find(text, "Count: 1\nWords wrap", 1, true), text)
	view:set({ n = 2 })
	assert(string.find(text_of(buffer), "Count: 2", 1, true), text_of(buffer))
	assert(ui.of(buffer) == view)
end)

test("enter presses the widget at the cursor, tab goes to the next", function(t)
	local buffer = shown(t)
	local pressed: { string } = {}
	local view: core.UiView
	view = ui.mount(buffer, function(state)
		return ui.column({
			ui.button("One", function()
				table.insert(pressed, "one")
			end),
			ui.line({ ui.span("between") }),
			ui.button("Two", function()
				table.insert(pressed, "two")
			end),
			ui.toggle("Loud", state.loud, function(on: boolean)
				view:set({ loud = on })
			end),
		})
	end, { loud = false })
	t:keys("enter")
	assert(pressed[1] == "one", pressed[1])
	t:keys("tab enter")
	assert(pressed[2] == "two", pressed[2])
	t:keys("tab enter")
	assert(string.find(text_of(buffer), "☑ Loud", 1, true), text_of(buffer))
	t:keys("tab")
	assert(greed.view():cursor() == 0, "round to the first")
	t:keys("shift-tab")
	local line = buffer:line_of(greed.view():cursor())
	assert(line == 3, `back to the last: {line}`)
end)

test("a field asks for its value", function(t)
	local buffer = shown(t)
	local view: core.UiView
	view = ui.mount(buffer, function(state)
		return ui.field("Name", state.name, function(value: string)
			view:set({ name = value })
		end)
	end, { name = "ada" })
	assert(text_of(buffer) == "Name: [ ada ]", text_of(buffer))
	greed.view():set_selection({ ranges = { { anchor = 7, head = 7 } }, primary = 1 })
	t:keys("enter")
	t:keys("backspace backspace backspace b o b enter")
	assert(text_of(buffer) == "Name: [ bob ]", text_of(buffer))
end)

test("enter on a field's label asks for its value too", function(t)
	local buffer = shown(t)
	local view: core.UiView
	view = ui.mount(buffer, function(state)
		return ui.field("Name", state.name, function(value: string)
			view:set({ name = value })
		end)
	end, { name = "ada" })
	greed.view():set_selection({ ranges = { { anchor = 1, head = 1 } }, primary = 1 })
	t:keys("enter")
	t:keys("backspace backspace backspace b o b enter")
	assert(text_of(buffer) == "Name: [ bob ]", text_of(buffer))
end)

test("enter before two widgets on a line presses the nearer", function(t)
	local buffer = shown(t)
	local pressed = 0
	ui.mount(buffer, function()
		return ui.line({
			{ text = "label " },
			{
				text = "one",
				press = function()
					pressed += 1
				end,
			},
			{ text = " " },
			{
				text = "two",
				press = function()
					pressed += 10
				end,
			},
		})
	end, {})
	greed.view():set_selection({ ranges = { { anchor = 1, head = 1 } }, primary = 1 })
	t:keys("enter")
	assert(pressed == 1, tostring(pressed))
end)

test("drawing again changes only the lines that changed, so the cursor stays", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function(state)
		local lines: { core.UiNode } = {}
		for i = 1, 5 do
			table.insert(
				lines,
				ui.line({ ui.span(if i == state.changed then "new" else `line {i}`) })
			)
		end
		if state.more then
			table.insert(lines, ui.line({ ui.span("added") }))
		end
		return ui.column(lines)
	end, { changed = 0, more = false })
	local at = buffer:line_start(4) + 2
	greed.view():set_selection({ ranges = { { anchor = at, head = at } }, primary = 1 })
	view:set({ changed = 2 })
	assert(text_of(buffer) == "line 1\nnew\nline 3\nline 4\nline 5", text_of(buffer))
	assert(greed.view():cursor() == buffer:line_start(4) + 2, "still on line 5")
	view:set({ more = true })
	assert(string.find(text_of(buffer), "line 5\nadded", 1, true), text_of(buffer))
	view:set({ more = false, changed = 0 })
	assert(text_of(buffer) == "line 1\nline 2\nline 3\nline 4\nline 5", text_of(buffer))
end)

test(
	"a span with newlines in it stays on its line, so drawing again leaves nothing behind",
	function(t)
		local buffer = shown(t)
		local view = ui.mount(buffer, function(state)
			return ui.column({
				ui.line({ ui.span("top") }),
				ui.line({ ui.span(state.why) }),
				ui.line({ ui.span("bottom") }),
			})
		end, { why = "failed\n\tat one\n\tat two" })
		assert(text_of(buffer) == "top\nfailed \tat one \tat two\nbottom", text_of(buffer))
		view:set({ why = "failed again\n\tat three" })
		view:set({ why = "fine" })
		assert(text_of(buffer) == "top\nfine\nbottom", text_of(buffer))
	end
)

test("a cursor kept on a line that changed lands on a whole character", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function(state)
		return ui.column({ ui.line({ ui.span(state.text) }) })
	end, { text = "abcdef" })
	greed.view():set_selection({ ranges = { { anchor = 2, head = 2 } }, primary = 1 })
	-- "·" is two bytes: byte 2 is inside the second one.
	view:set({ text = "a··" })
	assert(greed.view():cursor() == 1, tostring(greed.view():cursor()))
end)

test("a table lines up its columns and opens a row when pressed", function(t)
	local buffer = shown(t)
	local opened: { string } = {}
	ui.mount(buffer, function()
		return ui.table({
			columns = { "name", { name = "total", title = "Total" } },
			rows = { { name = "ann", total = 10 }, { name = "bob", total = 200 } },
			on_open = function(row)
				table.insert(opened, row.name)
			end,
		})
	end)
	local text = text_of(buffer)
	assert(string.find(text, "│ name │ Total │", 1, true), text)
	assert(string.find(text, "│ ann  │    10 │\n│ bob  │   200 │", 1, true), text)
	local bob = buffer:line_start(4) + #"│ "
	greed.view():set_selection({ ranges = { { anchor = bob, head = bob } }, primary = 1 })
	t:keys("enter")
	assert(opened[1] == "bob", opened[1])
end)

test("text shown whole loses nothing at any width", function()
	local text = "touch  /a/very/long/path/with/åäö/日本語/in it \\\n  && echo 'two  spaces'"
	for cells = 2, 90 do
		local lines: { string } = {}
		for _, line in ui.whole(text).lay(cells) do
			assert(#line == 1)
			assert(core.text.width(line[1].text) <= cells, `{cells}: {line[1].text}`)
			table.insert(lines, line[1].text)
		end
		assert(
			table.concat(lines) == string.gsub(text, "\n", ""),
			`{cells}: {table.concat(lines, "|")}`
		)
	end
	-- After the break at the space there's still no room for a wide one.
	for _, line in ui.whole(" 1234567日本").lay(8) do
		assert(core.text.width(line[1].text) <= 8, line[1].text)
	end
	-- Emoji made of several characters can't push a command's end out of
	-- sight in a box.
	local hiding = `echo {string.rep("❤️", 12)};rm -rf x`
	for cells = 10, 60 do
		local drawn = ""
		for _, line in ui.box("", ui.whole(hiding)).lay(cells) do
			for _, span in line do
				drawn ..= span.text
			end
		end
		local bare = string.gsub(drawn, " ", "")
		for _, border in { "─", "│", "╭", "╮", "╰", "╯" } do
			bare = string.gsub(bare, border, "")
		end
		assert(bare == string.gsub(hiding, " ", ""), `{cells}: {drawn}`)
	end
	local lines = ui.whole("one two three").lay(8)
	assert(lines[1][1].text == "one two " and lines[2][1].text == "three", "at a space")
end)

test("a table narrower than its columns gives up room from the widest", function()
	local node = ui.table({
		columns = { "a", "b" },
		rows = { { a = string.rep("x", 30), b = "short" } },
	})
	local text = ui.draw(node, 20)
	for _, line in string.split(text, "\n") do
		assert(core.text.width(line) <= 20, line)
	end
end)

test("a table's columns take the room they're given, as wide as it gets", function()
	local long = string.rep("word ", 30)
	local node =
		ui.table({ columns = { "unit", "message" }, rows = { { unit = "a", message = long } } })
	local function row_width(cells: number): number
		local row = string.split(ui.draw(node, cells), "\n")[4]
		return core.text.width(row)
	end
	local narrow, wide = row_width(80), row_width(140)
	assert(narrow <= 80 and narrow > 70, `fills 80: {narrow}`)
	assert(wide <= 140 and wide > 130, `fills 140: {wide}`)
	-- Room enough, nothing is cut.
	assert(not string.find(ui.draw(node, 200), "…", 1, true))
	-- widest still caps a column when asked.
	local capped = ui.table({ columns = { "message" }, rows = { { message = long } }, widest = 20 })
	assert(core.text.width(string.split(ui.draw(capped, 200), "\n")[4]) == 24)
end)

test("a plain table has a header line and rows spread over the width, sorted as asked", function()
	local rows = {
		{ name = "web", age = "3d" },
		{ name = "db", age = "40m" },
		{ name = "cache", age = "2h" },
	}
	local styled: { string } = {}
	local node = ui.table({
		columns = { "name", "age" },
		rows = rows,
		plain = true,
		sort = "-age",
		style = function(row)
			table.insert(styled, row.name)
			return if row.name == "db" then "error" else nil
		end,
		marked = function(row)
			return row.name == "cache"
		end,
		more = true,
	})
	local text, marks = ui.draw(node, 30)
	local lines = string.split(text, "\n")
	assert(not string.find(text, "│", 1, true), text)
	assert(string.find(lines[1], "^name%s+age↓"), lines[1])
	assert(core.text.width(lines[2]) >= 29, "spread over the width")
	assert(string.find(lines[2], "^web") and string.find(lines[3], "^cache"), text)
	assert(string.find(lines[4], "^db") and lines[5] == "…", text)
	-- Unmarked rows are asked for their style, in the order shown.
	assert(table.concat(styled, ",") == "web,db", table.concat(styled, ","))
	local function style_on(line: number): string?
		local start = 0
		for i = 1, line - 1 do
			start += #lines[i] + 1
		end
		for _, mark in marks do
			if mark.from == start and mark.style ~= "" then
				return mark.style
			end
		end
		return nil
	end
	assert(style_on(3) == "ui.chip.active", "a marked row")
	assert(style_on(4) == "error", "a row's own style")
	assert(style_on(2) == nil, "no style, no mark")
end)

test("a table cell with tabs or line breaks stays one line, lined up", function()
	local node = ui.table({
		columns = { "message", "unit" },
		rows = { { message = "\tindented\r\nnext", unit = "a" }, { message = "plain", unit = "b" } },
	})
	local text = ui.draw(node, 60)
	assert(not string.find(text, "[\t\r]"), text)
	assert(string.find(text, "│  indented  next │ a    │", 1, true), text)
	assert(string.find(text, "│ plain           │ b    │", 1, true), text)
end)

test("a table beside something that fills its room keeps its columns in a row", function()
	local names = ui.table({
		columns = { "category", "stock" },
		rows = {
			{ category = "garden furniture", stock = 6311 },
			{ category = "blue tools", stock = 6170 },
		},
	})
	-- A rule fills whatever room it's given, as a chart does.
	local text = ui.draw(ui.row({ ui.rule(), names }), 40)
	assert(string.find(text, "garden furniture", 1, true), text)
	assert(not string.find(text, "…", 1, true), text)
	assert(string.find(text, "───", 1, true), text)
end)

test("a grid lines its cells up, its rows' values found under the cursor", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function(state)
		local rows: { core.UiGridRow } = {}
		for _, item in state.items do
			table.insert(rows, {
				value = item,
				line = if item.marked then "ui.selection" else nil,
				cells = {
					{ ui.span(item.name, "keyword") },
					{
						{
							text = item.status,
							tag = if item.status == "working" then "spin" else nil,
						},
					},
					{ ui.span(item.note or "") },
				},
			})
		end
		return ui.grid(rows)
	end, {
		items = {
			{ key = "a", name = "Claude", status = "working", note = "in greed-b" },
			{ key = "b", name = "Greed 2", status = "idle", marked = true },
		} :: { any },
	})
	local text = text_of(buffer)
	assert(text == "Claude   working  in greed-b\nGreed 2  idle", text)
	local second = buffer:line_start(1) + 3
	assert(view:value_at(second).key == "b" and view:value_at(0).key == "a")
	assert(#view:values() == 2 and view:values()[2].key == "b")
	local spots = view:spots("spin")
	assert(#spots == 1 and buffer:slice(spots[1].from, spots[1].to) == "working")
	local lined = false
	for _, mark in buffer:decorations("ui") do
		lined = lined
			or (
				mark.line == true
				and mark.style == "ui.selection"
				and mark.from == buffer:line_start(1)
			)
	end
	assert(lined, "the marked row's line is styled")
end)

test("with a key, each cursor stays on its item as the lines change places", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function(state)
		return ui.list(state.items, function(item: { key: string })
			return { ui.span(item.key) }
		end)
	end, { items = { { key = "one" }, { key = "two" }, { key = "three" } } }, {
		key = function(item: { key: string }): string
			return item.key
		end,
	})
	local two = buffer:line_start(1) + 1
	greed.view():set_selection({ ranges = { { anchor = two, head = two } }, primary = 1 })
	view:set({ items = { { key = "three" }, { key = "one" }, { key = "two" } } })
	assert(text_of(buffer) == "three\none\ntwo", text_of(buffer))
	assert(greed.view():cursor() == buffer:line_start(2) + 1, "still on two, a letter in")
end)

test("a keyed part is laid out again only when its version changes", function(t)
	local buffer = shown(t)
	local built: { [string]: number } = {}
	local function message(key: string, version: number, text: string): core.UiNode
		return ui.keyed(key, version, function()
			built[key] = (built[key] or 0) + 1
			return ui.line({ ui.span(text, "markdown.value") })
		end)
	end
	local view = ui.mount(buffer, function(state)
		local parts: { core.UiNode } = { ui.line({ ui.span(`{#state.said} said`) }) }
		for i, said in state.said do
			table.insert(parts, message(`m{i}`, #said, said))
		end
		return ui.column(parts)
	end, { said = { "hello", "how" } })
	assert(text_of(buffer) == "2 said\nhello\nhow", text_of(buffer))
	view:set({ said = { "hello", "how are" } })
	view:set({ said = { "hello", "how are you" } })
	assert(text_of(buffer) == "2 said\nhello\nhow are you", text_of(buffer))
	assert(built.m1 == 1 and built.m2 == 3, `{built.m1} {built.m2}`)
	-- The first message's style is still on it.
	local styled = false
	for _, mark in buffer:decorations("ui") do
		styled = styled or (mark.from == buffer:line_start(1) and mark.style == "markdown.value")
	end
	assert(styled, "the part not drawn again keeps its marks")
end)

test("widgets in parts not drawn again still press", function(t)
	local buffer = shown(t)
	local pressed: { string } = {}
	local view = ui.mount(buffer, function(state)
		return ui.column({
			ui.keyed("top", 1, function()
				return ui.button("Top", function()
					table.insert(pressed, "top")
				end)
			end),
			ui.line({ ui.span(`n = {state.n}`) }),
			ui.keyed("bottom", state.n, function()
				return ui.button(`Bottom {state.n}`, function()
					table.insert(pressed, `bottom {state.n}`)
				end)
			end),
		})
	end, { n = 1 })
	view:set({ n = 2 })
	view:set({ n = 3 })
	t:keys("enter")
	t:keys("tab enter")
	assert(table.concat(pressed, ",") == "top,bottom 3", table.concat(pressed, ","))
	assert(text_of(buffer) == " Top \nn = 3\n Bottom 3 ", text_of(buffer))
end)

test("parts come, go and change places", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function(state)
		local parts: { core.UiNode } = {}
		for _, name in state.names do
			table.insert(
				parts,
				ui.keyed(name, 1, function()
					return ui.column({ ui.line({ ui.span(name) }), ui.line({ ui.span("-") }) })
				end)
			)
		end
		return ui.column(parts)
	end, { names = { "a", "b", "c" } })
	view:set({ names = { "a", "c" } })
	assert(text_of(buffer) == "a\n-\nc\n-", text_of(buffer))
	view:set({ names = { "c", "a", "d" } })
	assert(text_of(buffer) == "c\n-\na\n-\nd\n-", text_of(buffer))
	view:set({ names = {} })
	assert(text_of(buffer) == "", text_of(buffer))
	view:set({ names = { "b" } })
	assert(text_of(buffer) == "b\n-", text_of(buffer))
	local values = view:values()
	assert(#values == 0)
end)

test("values and spots are found in parts not drawn again", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function(state)
		return ui.column({
			ui.keyed("head", 1, function()
				return ui.line({ { text = "head", value = "h", tag = "x" } })
			end),
			ui.line({ { text = `n {state.n}`, value = state.n } }),
			ui.keyed("tail", 1, function()
				return ui.line({ { text = "tail", value = "t", tag = "x" } })
			end),
		})
	end, { n = 1 })
	view:set({ n = 22 })
	assert(view:value_at(0) == "h" and view:value_at(buffer:line_start(1)) == 22)
	assert(view:value_at(buffer:line_start(2)) == "t")
	local values = view:values()
	assert(#values == 3 and values[3] == "t")
	local spots = view:spots("x")
	assert(#spots == 2 and buffer:slice(spots[2].from, spots[2].to) == "tail")
end)

test("on a line of several things, value_at gives the one at the position", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function()
		return ui.column({
			ui.line({ { text = "top" } }),
			ui.line({
				{ text = " one ", value = 1 },
				{ text = " " },
				{ text = " two ", value = 2 },
			}),
		})
	end)
	local start = buffer:line_start(1)
	assert(view:value_at(start + 1) == 1 and view:value_at(start + 7) == 2)
	assert(view:value_at(start + 5) == 1, "between them, the line's")
end)

test("soon draws a burst of changes once", function(t)
	local buffer = shown(t)
	local draws = 0
	local view = ui.mount(buffer, function(state)
		draws += 1
		return ui.line({ ui.span(state.text) })
	end, { text = "" })
	local before = draws
	for i = 1, 50 do
		view:soon({ text = `token {i}` })
	end
	assert(draws == before, "not drawn yet")
	t:wait_for(function()
		return text_of(buffer) == "token 50"
	end)
	assert(draws == before + 1, `drawn {draws - before} times`)
end)

test("a span's own marks go along with it, where it's drawn", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function(state)
		return ui.column({
			ui.line({ ui.span(state.head) }),
			ui.line({
				ui.span("> "),
				{
					text = "said",
					marks = {
						{ from = 0, to = 1, style = "agent.bar", text = "▍", overlay = true },
					},
				},
			}),
		})
	end, { head = "one" }, { ns = "mine" })
	view:set({ head = "longer" })
	local mark = buffer:decorations("mine")[1]
	assert(mark and mark.overlay and mark.text == "▍", "the span's mark is there")
	assert(mark.from == buffer:line_start(1) + 2, `{mark.from}`)
	assert(#buffer:decorations("ui") == 0, "in the view's own namespace")
end)

test("a view with an input keeps what's written after it as it is", function(t)
	local buffer = greed.create_buffer("test-ui", "", {})
	t:buffer("|")
	greed.view():show(buffer)
	local view = ui.mount(buffer, function(state)
		local parts: { core.UiNode } = {}
		for _, said in state.said do
			table.insert(parts, ui.line({ ui.span(said) }))
		end
		table.insert(parts, ui.line({ ui.span("── box ──") }))
		return ui.column(parts)
	end, { said = { "hello" } }, { input = true })
	assert(text_of(buffer) == "hello\n── box ──\n", text_of(buffer))
	assert(view:input_start() == #"hello\n── box ──\n")
	greed.view():set_cursor(buffer:len())
	t:keys("i d r a f t")
	assert(text_of(buffer) == "hello\n── box ──\ndraft", text_of(buffer))
	view:set({ said = { "hello", "there", "more" } })
	assert(text_of(buffer) == "hello\nthere\nmore\n── box ──\ndraft", text_of(buffer))
	assert(greed.view():cursor() == buffer:len(), "the cursor stays in the input")
	view:set({ said = {} })
	assert(text_of(buffer) == "── box ──\ndraft", text_of(buffer))
	assert(view:input() == "draft")
	-- What it draws can't be typed in.
	assert(buffer:readonly_before() == view:input_start())
end)

test("each gives the lines with values, in order", function(t)
	local buffer = shown(t)
	local view = ui.mount(buffer, function()
		return ui.column({
			ui.keyed("a", 1, function()
				return ui.line({ { text = "one", value = "x" } })
			end),
			ui.line({ ui.span("nothing") }),
			ui.line({ { text = "two", value = "y" } }),
		})
	end)
	local seen: { string } = {}
	view:each(function(line: number, value: any)
		table.insert(seen, `{line}={value}`)
	end)
	assert(table.concat(seen, " ") == "0=x 2=y", table.concat(seen, " "))
end)

test("matched picks out the characters a fuzzy search matched", function()
	local spans = ui.matched("héllo world", greed.fuzzy_positions("hlw", "héllo world"))
	local parts: { string } = {}
	for _, span in spans do
		table.insert(parts, `{span.text}:{span.style or ""}`)
	end
	assert(
		table.concat(parts, "|") == "h:ui.menu.match|é:|l:ui.menu.match|lo :|w:ui.menu.match|orld:",
		table.concat(parts, "|")
	)
	local all = ui.matched("abc", {})
	assert(#all == 1 and all[1].text == "abc" and all[1].style == nil)
end)

test(
	"line_of and value_on find lines by value, and draw = false waits for the first redraw",
	function(t)
		local buffer = shown(t)
		local items: { string } = {}
		local view = ui.mount(buffer, function()
			return ui.list(items, function(item: string)
				return { ui.span(item) }
			end)
		end, nil, { draw = false })
		assert(text_of(buffer) == "", "nothing drawn yet")
		items = { "a", "b", "c" }
		view:redraw()
		assert(text_of(buffer) == "a\nb\nc", text_of(buffer))
		assert(greed.view():cursor() == 0, "the first drawing leaves the cursor at the top")
		assert(view:line_of(function(item: string): boolean
			return item == "c"
		end) == 2)
		assert(view:line_of(function(): boolean
			return false
		end) == nil)
		assert(view:value_on(1) == "b" and view:value_on(9) == nil)
	end
)

test(
	"with the input above, what's typed on the first line stays and the view goes under it",
	function(t)
		local buffer = greed.create_buffer("test-ui", "", {})
		t:buffer("|")
		greed.view():show(buffer)
		local view = ui.mount(buffer, function(state)
			local lines: { core.UiNode } = {}
			for _, name in state.names do
				table.insert(lines, ui.line({ { text = name, value = name, style = "keyword" } }))
			end
			return ui.column(lines)
		end, { names = { "one", "two" } }, { input = true, above = true })
		assert(text_of(buffer) == "\none\ntwo", text_of(buffer))
		t:keys("i t w esc")
		assert(view:input() == "tw", view:input())
		view:set({ names = { "two" } })
		assert(text_of(buffer) == "tw\ntwo", text_of(buffer))
		assert(view:value_on(1) == "two" and view:value_on(0) == nil)
		assert(view:line_of(function(name: string): boolean
			return name == "two"
		end) == 1)
		-- Its marks are where it is now, after the typing.
		local mark = buffer:decorations("ui")[1]
		assert(mark and mark.from == 3 and mark.to == 6, mark and `{mark.from}-{mark.to}`)
		t:keys("i o esc")
		view:set({ names = { "two", "three" } })
		assert(text_of(buffer) == "two\ntwo\nthree", text_of(buffer))
		local spots = 0
		for _, m in buffer:decorations("ui") do
			spots += 1
			assert(buffer:slice(m.from, m.to) == "two" or buffer:slice(m.from, m.to) == "three")
		end
		assert(spots == 2, `{spots} marks`)
	end
)

test("a view over an input can have no lines, leaving only the input", function(t)
	local buffer = greed.create_buffer("test-ui", ":", {})
	t:buffer("|")
	greed.view():show(buffer)
	local view = ui.mount(buffer, function(state)
		return ui.list(state.matches, function(name: string)
			return { ui.span(name) }
		end)
	end, { matches = {} }, { input = true })
	assert(text_of(buffer) == ":", text_of(buffer))
	assert(view:input() == ":" and view:input_start() == 0)
	view:set({ matches = { "write", "wq" } })
	assert(text_of(buffer) == "write\nwq\n:", text_of(buffer))
	assert(view:input() == ":")
	view:set({ matches = {} })
	assert(text_of(buffer) == ":", text_of(buffer))
	view:set({ matches = { "quit" } })
	assert(text_of(buffer) == "quit\n:", text_of(buffer))
end)

test("a list marks its current row, and opens a row when pressed", function(t)
	local buffer = shown(t)
	local opened: { string } = {}
	local view = ui.mount(buffer, function(state)
		return ui.list({ "one", "two", "three" }, function(item: string)
			return { ui.span(item) }
		end, {
			current = state.current,
			open = function(item: string)
				table.insert(opened, item)
			end,
		})
	end, { current = 2 })
	local function selected(): { string }
		local out: { string } = {}
		for _, mark in buffer:decorations("ui") do
			if mark.line and mark.style == "ui.menu.selected" then
				table.insert(out, buffer:slice(mark.from, mark.to))
			end
		end
		return out
	end
	assert(table.concat(selected(), ",") == "two", table.concat(selected(), ","))
	view:set({ current = 3 })
	assert(table.concat(selected(), ",") == "three", table.concat(selected(), ","))
	t:keys("enter")
	assert(opened[1] == "one", opened[1])
end)

test("a part that fits any width keeps its lines when the view resizes", function(t)
	local buffer = shown(t)
	local laid = { wraps = 0, cut = 0 }
	ui.mount(buffer, function()
		return ui.column({
			ui.keyed("said", 1, function()
				laid.wraps += 1
				return ui.line({ ui.span("words the view wraps") })
			end, { any_width = true }),
			ui.keyed("tool", 1, function()
				laid.cut += 1
				return ui.line({ ui.span("cut to the width") })
			end),
		})
	end)
	assert(laid.wraps == 1 and laid.cut == 1)
	t:draw(60, 20)
	t:wait(250)
	assert(laid.wraps == 1, `laid out again: {laid.wraps}`)
	assert(laid.cut >= 2, "the other one is laid out for the new width")
end)

test("a burst of resizes draws at once, then once more where it ends", function(t)
	local buffer = shown(t)
	local draws = 0
	ui.mount(buffer, function()
		draws += 1
		return ui.line({ ui.span("x") })
	end)
	draws = 0
	for cols = 60, 79 do
		t:draw(cols, 20)
	end
	assert(draws == 1, `drawn {draws} times at once`)
	t:wait(350)
	assert(draws == 2, `then once for where it ended, drawn {draws} times`)
end)

test("progress shows a bar and how far, or how much so far", function()
	local half = ui.draw(ui.progress("indexing", 50, 100), 80)
	assert(
		half
			== "indexing ▕██████████░░░░░░░░░░▏ 50 of 100",
		half
	)
	local big = ui.draw(ui.progress("indexing", 40000, 143691), 80)
	assert(string.find(big, "40,000 of 143,691", 1, true) ~= nil, big)
	local open = ui.draw(ui.progress("syncing", 2500), 80)
	assert(open == "syncing: 2,500", open)
end)

test("ui.markdown styles inline code and emphasis, the markers left out", function()
	local laid =
		core.ui.markdown("**12-20 00:00** `user@1.service` (_notice_) a_b ~~old~~ *").lay(80)
	assert(#laid == 1, `one line: {#laid}`)
	local text, styles = "", {} :: { [string]: string }
	for _, span in laid[1] do
		text ..= span.text
		if span.style then
			styles[span.text] = span.style
		end
	end
	assert(text == "12-20 00:00 user@1.service (notice) a_b old *", text)
	assert(styles["12-20 00:00"] == "markdown.bold", "bold, across its space")
	assert(styles["user@1.service"] == "markdown.code")
	assert(styles["notice"] == "markdown.italic")
	assert(styles["old"] == "markdown.strike")
	assert(styles["a_b"] == nil, "snake_case isn't emphasis")
	-- Wrapping keeps each word's style.
	local narrow = core.ui.markdown("plain **bold words here**").lay(12)
	assert(#narrow == 2, `two lines: {#narrow}`)
	assert(narrow[2][1].text == "words here" and narrow[2][1].style == "markdown.bold")
end)

test("ui.markdown keeps code's lines and lines tables up; prose still wraps", function()
	local text = table.concat({
		"Total: 2 (HIGH: 2) and then a long sentence that goes on and on past the edge",
		"```",
		"┌─────────┬──────────────────┬──────────┬────────────────────────────────┐",
		"│ Library │ Vulnerability    │ Severity │ Title                          │",
		"```",
		"| Name | Size |",
		"|------|-----:|",
		"| a | 12 |",
		"| longer | 3 |",
	}, "\n")
	local lines: { string } = {}
	for _, line in core.ui.markdown(text).lay(40) do
		local parts: { string } = {}
		for _, span in line do
			table.insert(parts, span.text)
		end
		table.insert(lines, table.concat(parts))
	end
	local said = table.concat(lines, "\n")
	-- Prose wraps to the width.
	assert(lines[1] == "Total: 2 (HIGH: 2) and then a long", lines[1])
	-- Code doesn't: each line one line, cut at the edge.
	local box = string.match(said, "\n(┌[^\n]*)") or ""
	assert(core.text.width(box) <= 40 and string.find(box, "…", 1, true), box)
	assert(
		not string.find(said, "\n───", 1, true),
		"not wrapped onto the next line: " .. said
	)
	-- A table's columns line up.
	assert(string.find(said, "| a      |   12 |", 1, true), said)
	assert(string.find(said, "| longer |    3 |", 1, true), said)
end)

test("an input card puts a bar and a background on every row, a line under it", function(t)
	t:buffer("first\nsecond|")
	local buffer = greed.view():buffer()
	buffer:set_line_numbers(false)
	buffer:decorate("card", ui.input_card(buffer, 0, 30, "ui.input", "ui.input.bar", "under it"))
	local rows = t:draw(40, 5)
	assert(rows[1] == "▎ first" and rows[2] == "▎ second", rows[1] .. "|" .. rows[2])
	assert(string.find(rows[3], "^▎ under it"), rows[3])
	local backgrounds = 0
	for _, mark in buffer:decorations("card") do
		if mark.style == "ui.input" and mark.line then
			backgrounds += 1
		end
	end
	assert(backgrounds == 2, `a background on each row: {backgrounds}`)
	-- Laid out narrower than the view, the line under it still reaches its edge.
	local _, cols = greed.view():size()
	local filled = 0
	for _, mark in ui.input_card(buffer, 0, 30, "ui.input", "ui.input.bar", "under it") do
		local lines: { any } = mark.lines or {}
		for _, line in lines do
			for _, piece in line :: { any } do
				filled += core.text.width(piece.text)
			end
		end
	end
	assert(filled == cols, `{filled} of {cols}`)
	-- Narrower than the card, the view cuts its line rather than wrapping it.
	rows = t:draw(12, 5)
	assert(rows[3] and not string.find(rows[4] or "", "it", 1, true), table.concat(rows, "|"))
end)

test("an input card stays at the bottom while what's above it scrolls", function(t)
	local said = {}
	for n = 1, 20 do
		table.insert(said, `said {n}`)
	end
	t:buffer(table.concat(said, "\n") .. "\nwriting|")
	local buffer = greed.view():buffer()
	buffer:set_line_numbers(false)
	buffer:decorate("card", ui.input_card(buffer, 20, 30, "ui.input", "ui.input.bar", "under it"))
	assert(buffer:pinned() == 1, `pinned {buffer:pinned()}`)
	-- Up at the top of what was said, the card is still there.
	greed.view():set_cursor(0)
	local rows = t:draw(40, 6)
	assert(rows[1] == "said 1", table.concat(rows, "|"))
	assert(
		rows[4] == "▎ writing" and string.find(rows[5], "^▎ under it"),
		table.concat(rows, "|")
	)
end)

test("an input card's bar shows whether what you type goes into it", function(t)
	local was = core.style.current().name
	core.style.set("helix")
	t:buffer("said\n|")
	local buffer = greed.view():buffer()
	buffer:set_readonly_before(buffer:line_start(1))
	local heard = 0
	local stop = core.writable.on_typing_into(function(changed)
		if changed:id() == buffer:id() then
			heard += 1
		end
	end)
	local function bar(): string?
		for _, mark in ui.input_card(buffer, 1, 20, "ui.input", "ui.input.bar") do
			if mark.text == "▎ " then
				return mark.style
			end
		end
		return nil
	end
	assert(bar() == "ui.input.bar.idle", `reading, it waits: {bar()}`)
	t:keys("i")
	assert(bar() == "ui.input.bar", `typing goes into it: {bar()}`)
	assert(heard == 1, `told to draw it again: {heard}`)
	t:keys("esc")
	assert(bar() == "ui.input.bar.idle" and heard == 2, "and back")
	stop()
	core.style.set(was)
end)

test("spread puts its right part a cell in from the edge, cutting the left to fit", function()
	local function text(line: { core.UiSpan }): string
		local out = ""
		for _, span in line do
			out ..= span.text
		end
		return out
	end
	local row = ui.spread({ ui.span("lexer.rs", nil) }, { ui.span("M", "diff.delta") })
	assert(text(row.lay(14)[1]) == "lexer.rs    M", text(row.lay(14)[1]))
	assert(text(row.lay(8)[1]) == "lexe… M", text(row.lay(8)[1]))
	local bare = ui.spread({ ui.span("lexer.rs") }, {})
	assert(text(bare.lay(14)[1]) == "lexer.rs", "nothing on the right, nothing added")
end)

test("a list with cut keeps each item on one line, cut at the width", function()
	local function spans(name: string): { core.UiSpan }
		return { ui.span(name) }
	end
	local long = "a room with a name far too long"
	local cut = ui.list({ long, "short" }, spans, { cut = true }).lay(10)
	assert(#cut == 2 and cut[1][1].text == "a room wi…", cut[1][1].text)
	local wrapped = ui.list({ long }, spans).lay(10)
	assert(wrapped[1][1].text == long, "without cut it's whole, for the view to wrap")
end)

test("a list row with a label on the right is one widget, the gap in it too", function(t)
	local buffer = shown(t)
	local opened: { string } = {}
	ui.mount(buffer, function()
		return ui.list({ "one", "two" }, function(item: string): { core.UiSpan }
			return { ui.span(item) }
		end, {
			meta = function(): { core.UiSpan }
				return { ui.span("3", "ui.meta") }
			end,
			open = function(item: string)
				table.insert(opened, item)
			end,
		})
	end, {})
	t:keys("tab enter")
	assert(opened[1] == "two", `tab skips the label: {opened[1]}`)
	t:draw(40, 10)
	local area = assert(greed.view():area(), "the view is drawn")
	t:mouse("press", area.x + 20, area.y)
	t:mouse("release", area.x + 20, area.y)
	t:keys("enter")
	assert(opened[2] == "one", `the gap is the row's widget: {opened[2]}`)
end)

test("a rule goes across the width, its label in the middle", function()
	local line = ui.rule("Today", "message.day").lay(20)[1]
	local text = line[1].text .. line[2].text .. line[3].text
	assert(text == "────── Today ───────", text)
	assert(line[1].style == "ui.rule" and line[2].style == "message.day")
	local bare = ui.rule().lay(5)[1]
	assert(bare[1].text .. bare[2].text .. bare[3].text == "─────")
end)

test("a language's lines in a box are one text to highlight, the border left out", function()
	local lines: { core.UiLine } = {
		{ { text = "if true; then", language = "bash" } },
		{ { text = "  echo hi", language = "bash" } },
		{ { text = "fi", language = "bash" } },
	}
	local node = ui.box("", {
		lay = function()
			return lines
		end,
	})
	local text, marks = ui.draw(node, 30)
	local languages: { greed.Mark }, plain: { string } = {}, {}
	for _, mark in marks do
		if mark.language then
			table.insert(languages, mark)
		elseif mark.plain then
			table.insert(plain, string.sub(text, mark.from + 1, mark.to))
		end
	end
	assert(#languages == 1, `{#languages} language marks`)
	local covered = string.sub(text, languages[1].from + 1, languages[1].to)
	assert(string.sub(covered, 1, 13) == "if true; then", covered)
	assert(string.sub(covered, -2) == "fi", covered)
	assert(table.find(plain, "│ ") and table.find(plain, " │"), table.concat(plain, "|"))
	-- What isn't left out is the code and its newlines.
	local kept = covered
	for _, border in plain do
		kept = string.gsub(kept, (string.gsub(border, "%p", "%%%0")), "")
	end
	kept = string.gsub(kept, " +\n", "\n")
	assert(kept == "if true; then\n  echo hi\nfi", kept)
end)

test("ui.markdown shows links as what they're called, and a press follows them", function()
	local followed: { string } = {}
	local function spans(text: string, cells: number): { core.UiSpan }
		local out: { core.UiSpan } = {}
		local lines = core.ui
			.markdown(text, function(target)
				table.insert(followed, target)
			end)
			.lay(cells)
		for _, line in lines do
			for _, span in line do
				table.insert(out, span)
			end
		end
		return out
	end
	local shown = spans("**See** [Anna's question](thing:a%20b) or https://x.y/z.", 80)
	local said = ""
	for _, span in shown do
		said ..= span.text
		if span.press then
			assert(span.style == "markdown.link")
			span.press()
		end
	end
	assert(said == "See Anna's question or https://x.y/z.", said)
	assert(table.concat(followed, " ") == "thing:a%20b https://x.y/z", table.concat(followed, " "))
	local pressed = 0
	for _, span in spans("go to [a long name](thing:b)", 9) do
		pressed += if span.press then 1 else 0
	end
	assert(pressed == 2, "on both lines it's on")
	for _, span in spans("`[a](thing:b)`", 80) do
		assert(span.press == nil, "code is code")
	end
end)
