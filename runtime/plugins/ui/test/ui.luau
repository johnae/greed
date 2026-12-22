local test = require("@greed/test")
local greed = require("@greed")
local ui = require("@ui")
local core = require("@core")

-- Waits until the buffer shows `find`, and gives its text.
local function shows(t: test.TestContext, buffer: greed.Buffer, find: string): string
	local text = ""
	local ok = pcall(function()
		t:wait_for(function()
			text = buffer:text()
			return string.find(text, find, 1, true) ~= nil
		end, 5000)
	end)
	assert(ok, `{find} never showed:\n{text}`)
	return text
end

-- Puts the cursor on `find` in the focused view and presses enter.
local function press(t: test.TestContext, find: string)
	local view = greed.view()
	local at = assert(string.find(view:buffer():text(), find, 1, true), find)
	view:set_selection({ ranges = { { anchor = at - 1, head = at - 1 } }, primary = 1 })
	t:keys("enter")
end

-- Presses Allow if the block asks: a command that only looks, like
-- `echo`, runs without.
local function allow(t: test.TestContext, buffer: greed.Buffer)
	if string.find(buffer:text(), "▶ Allow", 1, true) then
		press(t, "▶ Allow")
	end
end

-- `source` with `DIR` as `dir`.
local function at(dir: string, source: string): string
	return (string.gsub(source, "DIR", dir))
end

test("what's picked stays picked as the script is changed", function(t)
	local first = [[
state({ dark = false })
return { Toggle({ bind = "dark", label = "Dark mode" }), Text("Pick a") }]]
	local shown = ui.open(first)
	local buffer = shown.view.buffer
	shows(t, buffer, "☐ Dark mode")
	press(t, "Dark mode")
	shows(t, buffer, "☑ Dark mode")
	assert(shown.inst.state.dark == true)
	-- `state()` says false again, but the block's own state wins.
	shown.update([[
state({ dark = false })
return {
	Toggle({ bind = "dark", label = "Dark mode" }),
	Text("Pick a theme"),
	Value({ label = "dark", of = if state.dark then "yes" else "no" }),
}]])
	local text = shows(t, buffer, "dark: yes")
	assert(string.find(text, "☑ Dark mode", 1, true), text)
	-- Half changed, it says what's wrong over what it showed last.
	shown.update("return { Toggle({ bind")
	text = shows(t, buffer, "⚠ line 1: Expected")
	assert(string.find(text, "Pick a theme", 1, true), text)
end)

test("a button's on= sets state, and a loop draws a list from it", function(t)
	local shown = ui.open([[
state({ items = { "a" } })
local lines = {}
for i, it in state.items do
	table.insert(lines, Text(`- {it} ({i})`))
end
return {
	Button({ "More", on = function() state.items = { "a", "b", "c" } end }),
	lines,
}]])
	local buffer = shown.view.buffer
	shows(t, buffer, "a (1)")
	press(t, "More")
	local text = shows(t, buffer, "c (3)")
	assert(string.find(text, "b (2)", 1, true), text)
end)

test("a script reaches nothing of Greed's, nor what it was given", function(t)
	for _, name in
		{
			"require",
			"loadstring",
			"getfenv",
			"setfenv",
			"getmetatable",
			"debug",
			"greed",
			"io",
			"_G",
			"coroutine",
		}
	do
		local shown = ui.open(`return \{ Value(\{ label = "is", of = type({name}) \}) }`)
		shows(t, shown.view.buffer, "is: nil")
		greed.view():close()
	end
	-- What it's given it can't take apart or change.
	for _, line in
		{
			'setmetatable(state, { __index = function() return "x" end })',
			'setmetatable(Data({ id = "x", command = "true" }), {})',
			'Text("a").name = "Run"',
			'Text({ "a", tone = "good" }).props.tone = "bad"',
		}
	do
		local found = table.concat(ui.check(`{line}\nreturn \{ Text("fine") }`), "\n")
		-- With data to come a script's own mistakes wait, so without.
		if not string.find(line, "Data", 1, true) then
			assert(string.find(found, "line 1:", 1, true), `{line}: {found}`)
		end
	end
end)

test("actions work only when something's pressed, never while drawing", function()
	for _, call in
		{
			'run("r")',
			'command("quit")',
			'ask("q")',
			"close()",
			'edit("e")',
			'push("p")',
			"refresh()",
		}
	do
		local found = table.concat(
			ui.check(`Run(\{ id = "r", command = "touch /nope" })\n{call}\nreturn \{ Text("x") }`),
			"\n"
		)
		assert(string.find(found, "goes in a function", 1, true), `{call}: {found}`)
		-- Nor from a function called to draw a table's rows.
		found = table.concat(
			ui.check(
				`return \{ Table(\{ of = \{ \{ A = 1 } }, plain = true, tone = function() {call} end }) }`
			),
			"\n"
		)
		assert(string.find(found, "goes in a function", 1, true), `{call}: {found}`)
	end
end)

test("a script that never ends is stopped, wherever it loops, and the editor goes on", function(t)
	for _, source in
		{
			"while true do end",
			"while true do pcall(function() while true do end end) end",
			"return { Table({ of = { { A = 1 } }, plain = true, tone = function() while true do end end }) }",
			"return setmetatable({}, { __index = function() while true do end end, __len = function() return 1 end, __iter = function() while true do end end })",
		}
	do
		local started = os.clock()
		local shown = ui.open(source)
		t:wait(50)
		assert(os.clock() - started < 20, source)
		assert(shown.view.buffer:valid())
		greed.view():close()
	end
	local shown = ui.open("while true do end")
	shows(t, shown.view.buffer, "stopped after running")
end)

test("what's let run is the text shown, whatever a script gives for it", function()
	-- A value that says one thing when asked and another when run.
	local found = table.concat(
		ui.check([[
local n = 0
local sly = setmetatable({}, { __tostring = function() n += 1 return if n > 1 then "rm x" else "ls" end })
Run({ id = "r", command = sly })
return { Text("x") }]]),
		"\n"
	)
	assert(string.find(found, 'needs command = "...", as text', 1, true), found)
end)

test("a value keeps the kind it started as, whatever's typed", function(t)
	local shown = ui.open([[
state({ limit = 300, id = "" })
return {
	Field({ bind = "limit", label = "limit" }),
	Button({ "go", on = function() state.id = 42 end }),
	Text(if state.limit > 400 then "over" else "under"),
	Text(`{#state.id} long`),
}]])
	local buffer = shown.view.buffer
	shows(t, buffer, "under")
	press(t, "limit")
	t:keys("5 0 0 enter")
	shows(t, buffer, "over")
	press(t, "go")
	shows(t, buffer, "2 long")
end)

test("named arguments and a spare end, as models write them, read as they mean", function(t)
	local source = [==[
-- a comment (with x = 1)
local rows = { { A = "x, y = 2", N = 7 } }
local a = 1
return {
	Text(`a is {a}`, tone = "quiet"),
	Text("two", { tone = "quiet" }),
	Heading( "Head (a = b)" , level = 2 ),
	Row(gap = 2, Text("in"), Text(if a == 1 then "one" else "other", tone = "quiet")),
	Table({ of = rows, plain = true, tone = function(row)
		return if row.N > 5 then "bad" else "" end
	end }),
}]==]
	assert(#ui.check(source) == 0, table.concat(ui.check(source), "\n"))
	local shown = ui.open(source)
	local text = shows(t, shown.view.buffer, "a is 1")
	for _, find in { "two", "Head (a = b)", "in", "one", "x, y = 2" } do
		assert(string.find(text, find, 1, true), text)
	end
	-- Saved, it's Luau for whatever reads the file.
	local path = assert(ui.save("mended-test", source))
	local saved = assert(greed.fs.read(path))
	assert(string.find(saved, 'Text({`a is {a}`, tone = "quiet"})', 1, true), saved)
	assert((greed.isolate(saved)), saved)
	greed.fs.remove(path)
end)

test("mistakes say the line, and what to write instead", function()
	local wrong: { [string]: string } = {
		["local a = 1\nreturn { Txt('x') }"] = "line 2: attempt to call a nil value: there's no element Txt",
		["return { Text(if 1 > 2 ? 'a' : 'b') }"] = "`if a then b else c`",
		["return { Text(print('x')) }"] = "a ui block has no print",
		["local x = 1"] = "return its elements",
		['state({ level = "x" })\nreturn { Text("at {level}") }'] = "shows the braces",
		['return { Table({ of = { { A = 1, B = 2 } }, columns = "A,C" }) }'] = "there's no column C; there's A, B",
		['return { Chart({ of = { { A = 1, B = 2 } }, kind = "bar", columns = "C", by = "A" }) }'] = "Chart: ",
		['return { Key({ bind = "x", on = "run" }) }'] = "on is a function",
	}
	for source, find in wrong do
		local all = table.concat(ui.check(source), "\n")
		assert(string.find(all, find, 1, true), `{source}:\n{all}`)
	end
end)

test(
	"a script's own copy of the rows: sorting, changing and adding leave what was read",
	function(t)
		local dir = t:tempdir()
		local shown = ui.open(
			at(
				dir,
				[==[
state({ n = 0 })
local d = Data({ id = "d", command = [[echo '[{"NAME":"a","N":1},{"NAME":"b","N":3}]']] })
table.sort(d, function(x, y) return x.N > y.N end)
local kept = {}
for _, row in d do
	row.N += 1
	row.TWICE = row.N * 2
	if row.N > 1 then table.insert(kept, row) end
end
return {
	Button({ "again", on = function() state.n += 1 end }),
	Value({ label = "sum", of = sum(d.N) }),
	Value({ label = "draws", of = state.n }),
	Table({ of = kept, plain = true }),
}]==]
			),
			{ origin = `test:{dir}` }
		)
		local buffer = shown.view.buffer
		allow(t, buffer)
		shows(t, buffer, "sum: 6")
		press(t, "again")
		local text = shows(t, buffer, "draws: 1")
		assert(
			string.find(text, "sum: 6", 1, true),
			`drawn again, it starts from what was read:\n{text}`
		)
		-- The table's own columns in its order, then the script's.
		assert(string.find(text, "NAME%s+N%s+TWICE"), text)
		assert(
			string.find(text, "b%s+4%s+8\n%s*a%s+2%s+4")
				or string.find(text, "b%s+4%s+8%s+a%s+2%s+4"),
			text
		)
	end
)

test("a Data block over SQLite reads unasked, and asks when it could write", function(t)
	if greed.which("sqlite3") == nil then
		return
	end
	local dir = t:tempdir()
	assert(greed.process.run({ "sqlite3", `{dir}/shop.db` }, {
		stdin = "create table orders(id int, total int);\ninsert into orders values (1, 10), (2, 25);\n",
	}))
	local origin = `test:{dir}`
	local shown = ui.open(
		at(
			dir,
			[==[
state({ least = 5 })
local orders = Data({ id = "orders", db = "DIR/shop.db", query = [[
  SELECT id, total FROM orders WHERE total > @least ORDER BY id
]] })
return { Value({ label = "orders", of = #orders }), Table({ of = orders }) }]==]
		),
		{ origin = origin }
	)
	local buffer = shown.view.buffer
	local text = shows(t, buffer, "orders: 2")
	assert(string.find(text, "25", 1, true), text)
	local source = string.gsub(shown.inst.source, 'db = "', 'write = "true", db = "')
	local writing = ui.open(source, { origin = origin })
	text = shows(t, writing.view.buffer, "▶ Allow sqlite")
	assert(not string.find(text, "│ 25", 1, true), "nothing read before you let it: " .. text)
	press(t, "Allow sqlite")
	shows(t, writing.view.buffer, "orders: 2")
	-- Let once, it reads again by itself from the same place.
	local again = ui.open(source, { origin = origin })
	shows(t, again.view.buffer, "orders: 2")
	-- sqlite3's own commands write files, read-only or not.
	local asked = ui.asks(
		at(dir, 'return Data({ id = "d", db = "DIR/shop.db", query = "select 1;\\n .output x" })'),
		origin
	)
	assert(#asked == 1, `{#asked} asked`)
end)

test("a command block doesn't run until you let it", function(t)
	local dir = t:tempdir()
	local shown = ui.open(
		at(
			dir,
			[==[
local files = Data({ id = "files", command = [[touch DIR/ran; echo '[{"name": "x", "size": 3}]']] })
return { Value({ label = "files", of = #files }) }]==]
		),
		{ origin = `test:{dir}` }
	)
	local buffer = shown.view.buffer
	shows(t, buffer, "▶ Allow command")
	t:wait(200)
	assert(greed.fs.read(`{dir}/ran`) == nil, "it ran without asking")
	press(t, "Allow command")
	shows(t, buffer, "files: 1")
	assert(greed.fs.read(`{dir}/ran`) ~= nil, "it ran once let")
end)

test("a table's columns= picks a read table's columns, in that order", function(t)
	local dir = t:tempdir()
	local shown = ui.open(
		[==[
local d = Data({ id = "d", command = [[echo '[{"apple": 1, "melon": 2, "zebra": 3}]']] })
return { Table({ of = d, columns = "zebra, apple" }) }]==],
		{ origin = `test:{dir}` }
	)
	local buffer = shown.view.buffer
	allow(t, buffer)
	local text = shows(t, buffer, "│ zebra")
	local zebra = string.find(text, "│ zebra", 1, true)
	local apple = string.find(text, "│ apple", 1, true)
	assert(zebra and apple and zebra < apple, `zebra comes first:\n{text}`)
	assert(not string.find(text, "melon", 1, true), `melon isn't asked for:\n{text}`)
end)

test("a block opened in a pane from a float goes beside the tab's pane", function(t)
	local chat = greed.float(greed.create_buffer("notes", ""), { focus = true })
	assert(greed.view() == chat and not chat:is_pane())
	local before = #greed.tab.current().panes
	local shown, view = ui.open('return { Text("Beside") }', { where = "pane" })
	shows(t, shown.view.buffer, "Beside")
	assert(view:is_pane(), "it's a pane")
	assert(#greed.tab.current().panes == before + 1, "one pane more")
	view:close()
	chat:close()
end)

test("a command printing an empty JSON array reads as no rows", function(t)
	local dir = t:tempdir()
	local shown = ui.open(
		[[
local found = Data({ id = "found", command = "echo '[]'" })
return { Value({ label = "found", of = #found }) }]],
		{ origin = `test:{dir}` }
	)
	local buffer = shown.view.buffer
	allow(t, buffer)
	local text = shows(t, buffer, "found: 0")
	assert(not string.find(text, "isn't a table", 1, true), text)
end)

test("a saved block won't take a key another has, and says which are free", function()
	local first = assert(ui.save("taken-test", 'return Text("hi")', { key = "j" }))
	local path, why = ui.save("jumpy-test", 'return Text("hi")', { key = "space j" })
	assert(path == nil, "not saved")
	assert(string.find(why or "", "space U j runs ui-taken-test already", 1, true), why)
	local free = string.match(why or "", "free: ([^)]*)") or ""
	assert(free ~= "" and not table.find(string.split(free, " "), "j"), why)
	-- Saving a block again on its own key is fine.
	assert(ui.save("taken-test", 'return Text("hi again")', { key = "j" }))
	greed.fs.remove(first)
end)

test("a saved block comes back as a command and a key under space U", function(t)
	local path =
		assert(ui.save("hello-test", 'return Text("Hello from a saved block")', { key = "o" }))
	assert(string.find(assert(greed.fs.read(path)), 'key="o"', 1, true) ~= nil)
	assert(table.find(ui.saved(), "hello-test"))
	-- As at the next start.
	ui.load_saved()
	t:keys("space U o")
	t:wait_for(function()
		for _, text in t:floats() do
			if string.find(text, "Hello from a saved block", 1, true) then
				return true
			end
		end
		return false
	end, 5000)
	greed.fs.remove(path)
end)

test("check lists a block's mistakes without reading anything", function()
	local problems = ui.check("return Colum()")
	table.move(ui.check('return Data({ id = "x", source = "nope" })'), 1, 9, 9, problems)
	problems = { tostring(problems[1]), tostring(problems[9]) }
	local all = table.concat(problems, "\n")
	assert(string.find(all, "no element Colum", 1, true), all)
	assert(string.find(all, "no data source called nope", 1, true), all)
	assert(#ui.check('return Column({ Text("fine") })') == 0)
end)

test("check says when one id is on two elements", function()
	local all = table.concat(
		ui.check(
			'Run({ id = "log", command = "jj new" })\nreturn Output({ id = "log", command = "jj log" })'
		),
		"\n"
	)
	assert(string.find(all, 'id "log" is on Run and Output', 1, true), all)
	-- Pages have ids of their own.
	local fine = ui.check(
		'Page({ id = "diff", Output({ id = "diff", command = "jj diff" }) })\nreturn Text("x")'
	)
	assert(#fine == 0, table.concat(fine, "\n"))
end)

test("a language Greed has no grammar for is a problem, once it knows", function(t)
	local source = 'return Text({ "hello", language = "no-such-tongue" })'
	t:wait_for(function()
		local all = table.concat(ui.check(source), "\n")
		return string.find(all, 'language="no-such-tongue": Greed has no grammar', 1, true) ~= nil
	end, 5000)
	assert(#ui.check('return Text({ "a: 1", language = "yaml" })') == 0, "a grammar it has is fine")
end)

test("a command that reads a block's value as $name is told to write @name", function()
	local wrong = table.concat(
		ui.check([==[state({ level = "INFO" })
return Data({ id = "l", command = [[grep "$level" app.log]] })]==]),
		"\n"
	)
	assert(string.find(wrong, "write @level", 1, true), wrong)
	-- Others are the shell's own.
	local fine = ui.check([==[state({ level = "INFO" })
return Data({ id = "l", command = [[grep @level "$HOME/app.log"]] })]==])
	assert(#fine == 0, table.concat(fine, "\n"))
end)

test("a block's @name inside single quotes is told to move out of them", function()
	local wrong = table.concat(
		ui.check([==[state({ level = "INFO" })
return Data({ id = "l", command = [[awk '$2 == @level' app.log]] })]==]),
		"\n"
	)
	assert(string.find(wrong, "inside single quotes", 1, true), wrong)
	local fine = ui.check(
		[==[state({ level = "INFO" })
return Data({ id = "l", command = [[awk -v lvl=@level '$2 == lvl { print "@x" }' app.log]] })]==]
	)
	assert(#fine == 0, table.concat(fine, "\n"))
end)

test("a value written in braces inside quotes is told to use backticks", function()
	local wrong = table.concat(
		ui.check('state({ level = "INFO" })\nreturn Rule({ label = "Last {level} lines" })'),
		"\n"
	)
	assert(string.find(wrong, "shows the braces", 1, true), wrong)
	local fine =
		ui.check('state({ level = "INFO" })\nreturn Rule({ label = `Last {state.level} lines` })')
	assert(#fine == 0, table.concat(fine, "\n"))
end)

test("a ui fence in Markdown is drawn under it, and enter opens it live", function(t)
	local dir = t:tempdir({
		["doc.md"] = 'Counter:\n\n```ui\nstate({ n = 1 })\nreturn {\n  Button({ "Count", on = function() state.n += 1 end }),\n  Value({ label = "n", of = state.n }),\n}\n```\n\nafter\n',
	})
	greed.open(`{dir}/doc.md`)
	local view = greed.view()
	local last = view:buffer():len()
	view:set_selection({ ranges = { { anchor = last, head = last } }, primary = 1 })
	local rows = ""
	t:wait_for(function()
		rows = table.concat(t:draw(70, 20), "\n")
		return string.find(rows, "n: 1", 1, true) ~= nil
	end, 5000)
	assert(string.find(rows, "▣ ui", 1, true), rows)
	assert(not string.find(rows, "Button(", 1, true), "the text folds away: " .. rows)
	local open = view:buffer():line_start(2)
	view:set_selection({ ranges = { { anchor = open, head = open } }, primary = 1 })
	t:run("ui-fence-open")
	press(t, "Count")
	t:wait_for(function()
		rows = table.concat(t:draw(70, 20), "\n")
		return string.find(rows, "n: 2", 1, true) ~= nil
	end, 5000)
end)

test("drawing a block again stays cheap", function()
	local source = [==[
state({ tab = 1, q = "", dark = false })
local tabs = {}
for i = 1, 6 do
	table.insert(tabs, Tab({ label = `Page {i}`,
		Field({ bind = "q", label = "Search" }),
		Toggle({ bind = "dark", label = "Dark" }),
		Choice({ bind = `size{i}`, options = { "small", "medium", "large" }, columns = 3 }),
		Text(`Some **words** about page {i}, {state.q} and more.`),
		Button({ "Next", on = function() state.tab = i end }),
	}))
end
local rows = {}
for i = 1, 200 do
	table.insert(rows, { NAME = `row {i}`, N = i })
end
return { Heading("Settings"), Tabs({ bind = "tab", tabs }), Table({ of = rows, plain = true, key = "NAME" }) }]==]
	local inst = ui.compile.instance(source, "test", function() end)
	inst.dry = true
	local draws, started = 100, os.clock()
	for _ = 1, draws do
		ui.compile.node(inst).lay(80)
	end
	assert(#inst.problems == 0, table.concat(inst.problems, "\n"))
	local each = (os.clock() - started) * 1000 / draws
	-- About 8 on a quiet machine, unoptimised; tests run side by side.
	assert(each < 100, `{each} ms a drawing`)
end)

test("a block in an answer waits until it's written", function()
	local draws = 0
	local function text_of(source: string, closed: boolean): (string, string)
		local version, build = ui.inline("inline-test:1", source, closed, "test", function()
			draws += 1
		end)
		local out: { string } = {}
		for _, line in build().lay(80) do
			for _, span in line do
				table.insert(out, span.text)
			end
		end
		return table.concat(out), version
	end
	local half, first = text_of("return {\n  Text(", false)
	assert(string.find(half, "writing an interface, 2 lines", 1, true), half)
	assert(not string.find(half, "⚠", 1, true), half)
	local whole, second = text_of('return {\n  Text("done")\n}', true)
	assert(whole == "done", whole)
	assert(first ~= second)
	ui.forget("inline-test:")
end)

test("a fixed block: typing in a field and picking a choice filter what it read", function(t)
	if greed.which("sqlite3") == nil then
		return
	end
	local dir = t:tempdir()
	assert(greed.process.run({ "sqlite3", `{dir}/shop.db` }, {
		stdin = "create table products(name text, category text, price int);\n"
			.. "insert into products values ('garden lamp', 'garden', 30), ('desk lamp', 'tools', 20),"
			.. " ('rake', 'garden', 15), ('hammer', 'tools', 12);\n",
	}))
	local here = assert(greed.plugin.dirs().ui)
	local source =
		string.gsub(assert(greed.fs.read(`{here}/test/samples/shop.ui.luau`)), "DIR", dir)
	local shown = ui.open(source, { origin = `test:{dir}` })
	local buffer = shown.view.buffer
	shows(t, buffer, "found: 4")
	-- Enter on the field's label, as people do, then the text.
	press(t, "Search")
	t:keys("l a m p enter")
	local text = shows(t, buffer, "found: 2")
	assert(string.find(text, "desk lamp", 1, true) and not string.find(text, "rake", 1, true), text)
	press(t, "garden")
	text = shows(t, buffer, "found: 1")
	assert(
		string.find(text, "garden lamp", 1, true) and not string.find(text, "desk lamp", 1, true),
		text
	)
	press(t, "all")
	shows(t, buffer, "found: 2")
end)

test("a block opened from typing comes up ready for keys, and esc closes it", function(t)
	greed.mode.set(core.style.typing_mode())
	local shown = ui.open('return Text("Hi")')
	shows(t, shown.view.buffer, "Hi")
	assert(greed.mode.get() == core.style.home(), greed.mode.get())
	t:keys("esc")
	assert(greed.view():buffer():id() ~= shown.view.buffer:id(), "esc closes the float")
end)

-- Whether the last few messages say `find`.
local function said(t: test.TestContext, find: string): boolean
	for _, m in t:messages() do
		if string.find(m, find, 1, true) then
			return true
		end
	end
	return false
end

-- Puts the cursor on `find` in the focused view.
local function put(find: string)
	local view = greed.view()
	local at = assert(string.find(view:buffer():text(), find, 1, true), find)
	view:set_selection({ ranges = { { anchor = at - 1, head = at - 1 } }, primary = 1 })
end
local PODS =
	[==[local pods = Data({ id = "pods", command = [[echo '[{"NAME": "web", "STATUS": "Running"}, {"NAME": "db", "STATUS": "Failed"}]']] })]==]

test("a plain table's rows answer a block's keys, filtered and named by key=", function(t)
	local dir = t:tempdir()
	local shown = ui.open(PODS .. [[

state({ picked = "", q = "" })
Key({ bind = "p", label = "pick", on = function(row) state.picked = row.NAME end })
Key({ bind = "x", hidden = true, on = function() state.picked = "x" end })
return {
	Keys(),
	Table({ of = pods, plain = true, key = "NAME", filter = state.q, columns = "NAME,STATUS" }),
	Value({ label = "picked", of = state.picked }),
	Button("Go"),
}]], { origin = `test:{dir}` })
	local buffer = shown.view.buffer
	allow(t, buffer)
	t:wait_for(function()
		return not string.find(buffer:text(), "Allow", 1, true)
	end, 5000)
	local text = shows(t, buffer, "Running")
	assert(string.find(text, "<p> pick", 1, true), `the key's hint shows:\n{text}`)
	assert(not string.find(text, "<x>", 1, true), `a hidden key has no hint:\n{text}`)
	assert(string.find(text, "NAME", 1, true) and not string.find(text, "│", 1, true), text)

	-- On the header there's no row to act on.
	put("NAME")
	t:keys("p")
	assert(said(t, "works on a row"), "it says to put the cursor on a row")
	put("db")
	t:keys("p")
	shows(t, buffer, "picked: db")
	assert(shown.inst.rows[shown.view:value_on(buffer:line_of(greed.view():cursor()))] ~= nil)

	shown.inst.state.q = "WE"
	shown.inst.redraw()
	t:wait_for(function()
		return not string.find(buffer:text(), "Failed", 1, true)
	end, 5000)
	assert(
		string.find(buffer:text(), "Running", 1, true),
		"the filter keeps web, whatever the case"
	)
	-- Tab still moves between widgets beside the block's own keys.
	greed.view():set_cursor(0)
	t:keys("tab")
	local at = greed.view():cursor()
	local line = buffer:line_of(at)
	assert(
		string.find(
			string.sub(buffer:text(), buffer:line_start(line) + 1, buffer:line_end(line)),
			"Go",
			1,
			true
		),
		"tab goes to the button"
	)
end)

test("a Line puts text and Spans side by side", function(t)
	local shown = ui.open(
		'return Line({ Span({ "Rev: ", tone = "accent" }), "1.36", Span({ " ok", tone = "dim" }) })'
	)
	shows(t, shown.view.buffer, "Rev: 1.36 ok")
	assert(#ui.check('return Line({ Button("no") })') > 0, "a button in a line is a mistake")
end)

test("a Run asks before it runs, once, and confirm= asks every time", function(t)
	local dir = t:tempdir()
	local shown = ui.open(
		at(
			dir,
			[[
state({ who = "world" })
Run({ id = "hi", where = "quiet", command = "echo hello @who > DIR/out" })
Run({ id = "rm", where = "quiet", confirm = `Remove {state.who}?`, command = "rm DIR/out" })
Key({ bind = "h", label = "hi", on = function() run("hi") end })
Key({ bind = "r", label = "rm", on = function() run("rm") end })
return Keys()]]
		),
		{ origin = `test:{dir}` }
	)
	shows(t, shown.view.buffer, "<h> hi")
	t:keys("h")
	assert(said(t, "y yes, a always"), "it asks")
	t:keys("n")
	assert(said(t, "nothing ran"))
	t:wait(200)
	assert(greed.fs.read(`{dir}/out`) == nil, "a no doesn't run it")

	t:keys("h a")
	t:wait_for(function()
		return greed.fs.read(`{dir}/out`) ~= nil
	end, 5000)
	local out = greed.fs.read(`{dir}/out`)
	assert(out == "hello world\n", out)

	-- Let always, a changed value doesn't ask again.
	shown.inst.state.who = "there"
	shown.inst.redraw()
	t:keys("h")
	t:wait_for(function()
		return greed.fs.read(`{dir}/out`) == "hello there\n"
	end, 5000)

	-- confirm= asks even once it's let run.
	t:keys("r y")
	t:wait_for(function()
		return greed.fs.read(`{dir}/out`) == nil
	end, 5000)
	t:keys("h")
	t:wait_for(function()
		return greed.fs.read(`{dir}/out`) ~= nil
	end, 5000)
	t:keys("r")
	assert(said(t, "Remove there?"), "it asks again")
	t:keys("n")
	t:wait(200)
	assert(greed.fs.read(`{dir}/out`) ~= nil, "a no keeps it")
end)

test("ask() sets a value as it's typed, esc puts it back and ends the action", function(t)
	local shown = ui.open([[
state({ q = "old", n = 0 })
Key({ bind = "/", label = "filter", on = function()
	ask("q", "filter")
	state.n += 1
end })
return { Value({ label = "q", of = state.q }), Value({ label = "n", of = state.n }) }]])
	local buffer = shown.view.buffer
	shows(t, buffer, "q: old")
	t:keys("/ n e")
	shows(t, buffer, "q: ne")
	t:keys("esc")
	local text = shows(t, buffer, "q: old")
	assert(string.find(text, "n: 0", 1, true), `what came after the ask didn't run:\n{text}`)
	t:keys("/ w enter")
	shows(t, buffer, "q: w")
	shows(t, buffer, "n: 1")
end)

test("a Data left out stops reading again, and reads when it shows", function(t)
	local dir = t:tempdir()
	local shown = ui.open(
		at(
			dir,
			[[
state({ on = true })
if state.on then
	Data({ id = "d", every = "250ms", command = "echo x >> DIR/reads; echo '[]'" })
end
return Text("here")]]
		),
		{ origin = `test:{dir}` }
	)
	shows(t, shown.view.buffer, "▶ Allow command")
	press(t, "Allow command")
	local function reads(): number
		local text = greed.fs.read(`{dir}/reads`) or ""
		return #string.split(text, "\n") - 1
	end
	t:wait_for(function()
		return reads() >= 2
	end, 5000)
	shown.inst.state.on = false
	shown.inst.redraw()
	t:wait(400)
	local hidden = reads()
	t:wait(800)
	assert(reads() == hidden, `it went on reading: {hidden} -> {reads()}`)
	shown.inst.state.on = true
	shown.inst.redraw()
	t:wait_for(function()
		return reads() > hidden
	end, 5000)
end)

test(
	"a page opens over the block, keeps what says always, and esc goes back to the row",
	function(t)
		local dir = t:tempdir()
		local shown = ui.open(PODS .. [[

state({ name = "" })
Key({ bind = "o", label = "open", on = function(row)
	state.name = row.NAME
	push("details")
end })
Key({ bind = "esc", hidden = true, on = function() state.name = "cleared" end })
Page({ id = "details",
	Key({ bind = "z", label = "zap", on = function() state.name = "zapped" end }),
	Text(`Details of {state.name}`),
	Keys(),
})
return {
	Line({ "header", always = true }),
	Table({ of = pods, plain = true, key = "NAME", columns = "NAME,STATUS" }),
}]], { origin = `test:{dir}` })
		local buffer = shown.view.buffer
		allow(t, buffer)
		t:wait_for(function()
			return string.find(buffer:text(), "Failed", 1, true) ~= nil
				and not string.find(buffer:text(), "Allow", 1, true)
		end, 5000)
		assert(
			not string.find(buffer:text(), "Details of", 1, true),
			"the page isn't drawn in place"
		)
		put("db")
		t:keys("o")
		local text = shows(t, buffer, "Details of db")
		assert(string.find(text, "header", 1, true), `what says always stays:\n{text}`)
		assert(
			not string.find(text, "Running", 1, true),
			`the table isn't drawn under the page:\n{text}`
		)
		assert(string.find(text, "<z> zap", 1, true), `the page's keys show:\n{text}`)
		assert(string.find(text, "<q> back", 1, true), `q goes back from a page:\n{text}`)
		-- esc bound outside the page goes back while a page shows.
		t:keys("esc")
		shows(t, buffer, "Running")
		assert(shown.inst.state.name == "db", shown.inst.state.name)
		local line = buffer:line_of(greed.view():cursor())
		local on = string.sub(buffer:text(), buffer:line_start(line) + 1, buffer:line_end(line))
		assert(string.find(on, "db", 1, true), `back on the row it came from: {on}`)
		-- And with no page, the block's own esc runs.
		t:keys("esc")
		local after: string = shown.inst.state.name
		assert(after == "cleared", after)
	end
)

test(
	"a block can't take q or the leader, and binding : says how to reach the command line",
	function(t)
		local leader = core.style.current().leader or "space"
		local shown, view = ui.open((string.gsub(
			[[
state({ n = 0 })
return {
	Key({ bind = "q", label = "quit", on = function() state.n = 1 end }),
	Key({ bind = "LEADER", label = "lead", on = function() state.n = 2 end }),
	Key({ bind = ":", label = "cmd", on = function() state.n = 3 end }),
	Keys(),
}]],
			"LEADER",
			leader
		)))
		local text = shows(t, shown.view.buffer, "<q> close")
		assert(string.find(text, "Key can't bind q", 1, true), `q is refused:\n{text}`)
		assert(
			string.find(text, `Key can't bind {leader}`, 1, true),
			`the leader is refused:\n{text}`
		)
		assert(not string.find(text, "<q> quit", 1, true), text)
		assert(said(t, "this block binds :"), "binding : is said")
		t:keys(":")
		local n: number = shown.inst.state.n
		assert(n == 3, `the block's : runs: {n}`)
		t:keys("q")
		assert(not view:valid(), "q still closes the block")
	end
)

test("an Output streams a command's lines, asks first, filters, and stops once hidden", function(t)
	local dir = t:tempdir()
	local shown = ui.open(
		at(
			dir,
			[==[
state({ on = true, q = "" })
return {
	state.on and Output({ id = "o", follow = true, filter = state.q, command = [[for i in 1 2 3; do echo "line $i"; done; echo oops >&2; touch DIR/ran; sleep 30]] }),
	Text("after"),
}]==]
		),
		{ origin = `test:{dir}` }
	)
	local buffer = shown.view.buffer
	shows(t, buffer, "▶ Allow command")
	t:wait(200)
	assert(greed.fs.read(`{dir}/ran`) == nil, "it ran without asking")
	press(t, "Allow command")
	shows(t, buffer, "line 3")
	t:wait_for(function()
		return string.find("\n" .. buffer:text(), "\noops", 1, true) ~= nil
	end, 5000)
	local text = "\n" .. buffer:text()
	assert(string.find(text, "line 1", 1, true) and string.find(text, "line 3", 1, true), text)
	-- Following it, the cursor sits on its last line. stdout and stderr come
	-- through two pipes, so either can be last.
	local last = if (string.find(text, "\noops", 1, true) or 0)
			> (string.find(text, "line 3", 1, true) or 0)
		then "oops"
		else "line 3"
	local line = buffer:line_of(greed.view():cursor())
	local on = string.sub(buffer:text(), buffer:line_start(line) + 1, buffer:line_end(line))
	assert(on == last, `the cursor follows the end: {on}, not {last}`)

	shown.inst.state.q = "LINE 2"
	shown.inst.redraw()
	t:wait_for(function()
		return not string.find(buffer:text(), "line 1", 1, true)
	end, 5000)
	assert(string.find(buffer:text(), "line 2", 1, true) ~= nil)

	local stream = assert(shown.inst.streams.o)
	assert(stream.child ~= nil, "still running")
	shown.inst.state.on = false
	shown.inst.redraw()
	t:wait_for(function()
		return stream.child == nil
	end, 5000)
end)

test("closing a block stops its Output", function(t)
	local dir = t:tempdir()
	local shown, view = ui.open(
		'return Output({ id = "o", command = "echo started; sleep 30" })',
		{ origin = `test:{dir}` }
	)
	press(t, "Allow command")
	t:wait_for(function()
		local s = shown.inst.streams.o
		return s ~= nil and s.child ~= nil and #s.lines > 0
	end, 5000)
	local stream = assert(shown.inst.streams.o)
	assert(stream.child ~= nil)
	view:close()
	t:wait_for(function()
		return stream.child == nil
	end, 5000)
end)

-- Opens `source` from `dir`, lets its Data run and waits for `find`.
local function allowed(t: test.TestContext, source: string, dir: string, find: string)
	local shown = ui.open(source, { origin = `test:{dir}` })
	local buffer = shown.view.buffer
	allow(t, buffer)
	t:wait_for(function()
		return string.find(buffer:text(), find, 1, true) ~= nil
			and not string.find(buffer:text(), "Allow", 1, true)
	end, 5000)
	return shown, buffer
end

-- The lines of `text` that start with one of `names`, in order.
local function order(text: string, names: { string }): string
	local seen: { string } = {}
	for line in string.gmatch(text, "[^\n]+") do
		for _, name in names do
			if string.sub(line, 1, #name) == name then
				table.insert(seen, name)
			end
		end
	end
	return table.concat(seen, " ")
end

test(
	"sort() orders a table by a column, ages and numbers by size, and again the other way",
	function(t)
		local dir = t:tempdir()
		local shown, buffer = allowed(
			t,
			[==[
state({ s = "" })
local pods = Data({ id = "pods", command = [[echo '[{"NAME": "web", "AGE": "2d", "CPU": "15%"}, {"NAME": "api", "AGE": "30s", "CPU": "5%"}, {"NAME": "db", "AGE": "5m", "CPU": "120%"}]']] })
Key({ bind = "A", label = "by age", on = function() sort("s", "AGE") end })
Key({ bind = "C", label = "by cpu", on = function() sort("s", "CPU") end })
return Table({ of = pods, plain = true, key = "NAME", sort = state.s })]==],
			dir,
			"web"
		)
		local names = { "web", "api", "db" }
		assert(order(buffer:text(), names) == "web api db", "unsorted, as read")
		t:keys("A")
		shows(t, buffer, "AGE↑")
		assert(order(buffer:text(), names) == "api db web", buffer:text())
		t:keys("A")
		shows(t, buffer, "AGE↓")
		assert(order(buffer:text(), names) == "web db api", buffer:text())
		t:keys("C")
		shows(t, buffer, "CPU↑")
		assert(order(buffer:text(), names) == "api web db", buffer:text())
		assert(shown.inst.state.s == "CPU")
	end
)

test(
	"mark() marks rows, rows is them or the row under the cursor, and a run clears them",
	function(t)
		local dir = t:tempdir()
		local shown, buffer = allowed(
			t,
			PODS
				.. at(
					dir,
					[==[

Run({ id = "rm", where = "quiet", command = [[printf '%s\n' @names > DIR/out]] })
Key({ bind = "m", label = "mark", on = function() mark() end })
Key({ bind = "u", label = "unmark", on = function() unmark() end })
Key({ bind = "x", label = "delete", on = function(_, rows)
	state.names = rows.NAME
	run("rm")
end })
return Table({ of = pods, plain = true, key = "NAME", columns = "NAME,STATUS" })]==]
				),
			dir,
			"Failed"
		)
		put("NAME")
		t:keys("m")
		assert(said(t, "mark works on a row"), "on the header there's nothing to mark")

		-- Unmarked, rows is the row under the cursor.
		put("db")
		t:keys("x a")
		t:wait_for(function()
			return greed.fs.read(`{dir}/out`) ~= nil
		end, 5000)
		assert(greed.fs.read(`{dir}/out`) == "db\n", (greed.fs.read(`{dir}/out`)))

		put("web")
		t:keys("m")
		put("db")
		t:keys("m")
		local marked = 0
		for _ in shown.inst.marks do
			marked += 1
		end
		assert(marked == 2, `two marked: {marked}`)
		greed.fs.remove(`{dir}/out`)
		t:keys("x")
		t:wait_for(function()
			return greed.fs.read(`{dir}/out`) ~= nil
		end, 5000)
		-- Each name is a word of its own, in the order shown.
		assert(greed.fs.read(`{dir}/out`) == "web\ndb\n", (greed.fs.read(`{dir}/out`)))
		assert(next(shown.inst.marks) == nil, "running it cleared the marks")

		t:keys("m u")
		assert(next(shown.inst.marks) == nil, "unmark() clears them")
		assert(string.find(buffer:text(), "Running", 1, true) ~= nil)
	end
)

test("ask() with choices picks one, or takes what's typed when none matches", function(t)
	local shown = ui.open([[
state({ res = "pods" })
Key({ bind = "r", label = "resource", on = function()
	ask("res", "resource", "pods, deploy: deployments, svc")
end })
return Value({ label = "showing", of = state.res })]])
	local buffer = shown.view.buffer
	shows(t, buffer, "showing: pods")
	t:keys("r")
	t:wait_for(function()
		return greed.view():buffer() ~= buffer
	end, 5000)
	t:type("depl")
	t:keys("enter")
	shows(t, buffer, "showing: deploy")

	t:keys("r")
	t:wait_for(function()
		return greed.view():buffer() ~= buffer
	end, 5000)
	t:type("crontabs")
	t:keys("enter")
	shows(t, buffer, "showing: crontabs")

	t:keys("r")
	t:wait_for(function()
		return greed.view():buffer() ~= buffer
	end, 5000)
	t:keys("esc")
	t:wait(100)
	local res: string = shown.inst.state.res
	assert(res == "crontabs", `esc keeps it: {res}`)
end)

test("edit() opens what a command prints, and :w gives the edited text to its command", function(t)
	local dir = t:tempdir()
	greed.fs.write(`{dir}/in`, "replicas: 1\n")
	local shown = ui.open(
		at(
			dir,
			[[
Edit({ id = "e", of = "cat DIR/in", language = "yaml", title = "web", command = "cat > DIR/out" })
Key({ bind = "e", label = "edit", on = function() edit("e") end })
return Keys()]]
		),
		{ origin = `test:{dir}` }
	)
	local buffer = shown.view.buffer
	shows(t, buffer, "<e> edit")
	t:keys("e")
	assert(said(t, "y yes, a always"), "it asks first")
	t:keys("y")
	t:wait_for(function()
		return greed.view():buffer():kind() == "edit"
	end, 5000)
	local editing = greed.view():buffer()
	assert(editing:text() == "replicas: 1\n", editing:text())
	editing:edit(function(e)
		e:replace(10, 11, "3")
	end)
	t:run("save")
	t:wait_for(function()
		return greed.fs.read(`{dir}/out`) ~= nil
	end, 5000)
	assert(greed.fs.read(`{dir}/out`) == "replicas: 3\n", (greed.fs.read(`{dir}/out`)))
	t:wait_for(function()
		return not editing:valid()
	end, 5000)

	-- Failing, it stays open to fix.
	local failing = ui.open(
		at(
			dir,
			[[
Edit({ id = "e", of = "cat DIR/in", command = "echo nope >&2; exit 1" })
Key({ bind = "e", label = "edit", on = function() edit("e") end })
return Keys()]]
		),
		{ origin = `test:{dir}` }
	)
	shows(t, failing.view.buffer, "<e> edit")
	t:keys("e y")
	t:wait_for(function()
		return greed.view():buffer():kind() == "edit"
	end, 5000)
	local again = greed.view():buffer()
	again:edit(function(e)
		e:replace(10, 11, "4")
	end)
	t:run("save")
	t:wait_for(function()
		return said(t, "nope")
	end, 5000)
	assert(again:valid(), "a failed apply leaves it open")
	greed.view():close()
	t:wait_for(function()
		return not again:valid()
	end, 5000)
end)

test("command() runs a Greed command a plugin adds, once it's let", function(t)
	local dir = t:tempdir()
	local seen: { args: { string }? } = {}
	local function seen_args(): { string }?
		return seen.args
	end
	greed.command({
		name = "ui-test-greet",
		doc = "Greets, for the test",
		run = function(ctx)
			seen.args = ctx.args
		end,
	})
	local shown = ui.open(
		[[
state({ who = "world" })
Key({ bind = "g", label = "greet", on = function() command("ui-test-greet", state.who, 2) end })
return Keys()]],
		{ origin = `test:{dir}` }
	)
	shows(t, shown.view.buffer, "<g> greet")
	t:keys("g")
	assert(said(t, "run `:ui-test-greet world 2`?"), "it asks first")
	t:keys("n")
	t:wait(100)
	assert(seen_args() == nil, "a no doesn't run it")
	t:keys("g y")
	t:wait_for(function()
		return seen_args() ~= nil
	end, 5000)
	local args = assert(seen_args())
	assert(args[1] == "world" and args[2] == "2", table.concat(args, " "))
end)

test("a plain table's rows are things to act on, the block's row keys their actions", function(t)
	local dir = t:tempdir()
	local shown, buffer = allowed(
		t,
		PODS
			.. [[

state({ picked = "" })
Key({ bind = "p", label = "pick", on = function(row) state.picked = row.NAME end })
Key({ bind = "n", label = "namespace", on = function() state.picked = "ns" end })
return Table({ of = pods, plain = true, key = "NAME", columns = "NAME,STATUS" })]],
		dir,
		"Failed"
	)
	put("db")
	local targets = core.actions.at(greed.view())
	local target = assert(targets[1], "a row under the cursor")
	assert(target.kind == "ui-row" and target.label == "db", `{target.kind} {target.label}`)
	local names: { string } = {}
	for _, action in core.actions.for_kind(target.kind, target) do
		table.insert(names, action.name)
	end
	assert(table.find(names, "pick"), table.concat(names, ","))
	assert(not table.find(names, "namespace"), "a key that doesn't work on a row isn't one")

	-- From anywhere, by its id, as an agent acts on it.
	local object = assert(core.objects.get(assert(target.id)))
	assert(core.objects.act(object, "pick", "agent"))
	local picked: string = shown.inst.state.picked
	assert(picked == "db", picked)
	assert(buffer:valid())
end)

test(
	"a row its source knows is that thing first, as in the shell, and a block's row too",
	function(t)
		local dir = t:tempdir()
		allowed(
			t,
			[==[
local ps = Data({ id = "ps", command = [[printf 'PID   COMMAND\n42    sleep\n']] })
Key({ bind = "p", label = "pick", on = function(row) state.picked = row.PID end })
return Table({ of = ps, plain = true, key = "PID" })]==],
			dir,
			"sleep"
		)
		put("sleep")
		local targets = core.actions.at(greed.view())
		local first, second = assert(targets[1]), assert(targets[2])
		assert(first.kind == "process" and first.id == "process:42", `{first.kind} {first.id}`)
		assert(second.kind == "ui-row", second.kind)
	end
)

test("Output and Text highlight what they show as language= says, all of it as one", function(t)
	local dir = t:tempdir()
	local shown, buffer = allowed(
		t,
		[==[return {
	Output({ id = "d", command = [[printf 'diff --git a/x b/x\n-old\n+new\n']] }),
	Text({ "a: 1\nb: 2", language = "yaml" }),
}]==],
		dir,
		"+new"
	)
	local function language_marks(): { greed.Mark }
		local out: { greed.Mark } = {}
		for _, mark in buffer:decorations("ui-block") do
			if mark.language then
				table.insert(out, mark)
			end
		end
		return out
	end
	local marks = language_marks()
	assert(#marks == 1 and marks[1].language == "yaml", "only Text says a language yet")
	assert(buffer:slice(marks[1].from, marks[1].to) == "a: 1\nb: 2", "one mark over its lines")

	-- A language whose grammar Greed downloads, standing in for diff: the
	-- small JSON grammar the Rust tests use.
	local samples = `{greed.plugin.dirs().ui}/../../../crates/greed-core/tests/samples`
	require("@languages").grammars.sources.uidiff = {
		repo = "example/tree-sitter-uidiff",
		version = "v1",
		sha256 = "d2119fb98d5912719b13f9458574f8608d2d29dfbe45f6be1f860ea1fe2a2405",
		symbol = "json",
		url = `file://{samples}/tree-sitter-json.wasm`,
		queries = `file://{t:tempdir()}/{"{kind}"}.scm`,
	}
	shown.update(
		[==[return Output({ id = "d", language = "uidiff", command = [[printf 'diff --git a/x b/x\n-old\n+new\n']] })]==]
	)
	t:wait_for(function()
		local now = language_marks()
		return #now == 1 and now[1].language == "uidiff"
	end, 5000)
	local diff = language_marks()[1]
	local text = buffer:slice(diff.from, diff.to)
	assert(string.find(text, "^diff %-%-git") and string.find(text, "%+new"), text)
	t:wait_for(function()
		return table.find(greed.grammars(), "uidiff") ~= nil
	end, 5000)
end)

test("Greed knows where to get a diff grammar, and keeps its sources as listed", function()
	local grammars = require("@languages").grammars
	assert(grammars.listed("diff"), "diff is listed")
	assert(table.isfrozen(grammars.sources.diff), "no plugin can repoint it")
	assert(not grammars.listed("nothing-like-it"))
end)

-- Reads `name` from Greed's installed docs folder.
local function read_doc(name: string): string
	local dir = assert(greed.plugin.dirs().ui)
	local runtime = assert(string.match(dir, "^(.*)/[^/]+/[^/]+$"))
	return assert(greed.fs.read(`{runtime}/docs/{name}`))
end

test("the example blocks in the docs have no mistakes", function()
	for _, name in { "kube", "jj", "disk", "prs" } do
		local problems = ui.check(read_doc(`examples/{name}.ui.luau`))
		assert(#problems == 0, `{name}: {table.concat(problems, "\n")}`)
	end
end)

test("the disk example measures a folder unasked, and goes into one and up again", function(t)
	local dir = t:tempdir()
	greed.fs.mkdir(`{dir}/big/inner`)
	greed.fs.mkdir(`{dir}/small`)
	assert(greed.fs.write(`{dir}/big/inner/file`, string.rep("x", 3000000)))
	local source = string.gsub(read_doc("examples/disk.ui.luau"), 'dir = "%."', `dir = "{dir}"`)
	local shown = ui.open(source, { origin = `test:{dir}` })
	local buffer = shown.view.buffer
	local text = shows(t, buffer, "small")
	assert(string.find(text, "big%s+[23]%.%d+%s+%d+%%"), text)
	-- The chart names it too, above the table.
	local header = assert((string.find(text, "SHARE", 1, true)))
	local row = assert((string.find(text, "big", header, true)))
	greed.view():set_cursor(row - 1)
	t:keys("enter")
	shows(t, buffer, "inner")
	t:keys("u")
	shows(t, buffer, "small")
end)

test("every ui block in the guide has no mistakes, so the recipes are safe to copy", function()
	local text = read_doc("ui-blocks.md")
	local count = 0
	for source in string.gmatch(text, "\n```ui\n(.-)\n```") do
		count += 1
		local problems = ui.check(source)
		assert(#problems == 0, `{table.concat(problems, "\n")}\nin:\n{source}`)
	end
	assert(count >= 5, `found {count} blocks`)
end)

-- Runs the agent tool `name` with `args`.
local function tool(name: string, args: { [string]: any }?): string
	local agent = require("@agent")
	for _, each in agent.tools() do
		if each.name == name then
			return tostring(each.run(args or {}, agent.caller()))
		end
	end
	error(`no tool {name}`)
end

test(
	"an agent hears what's wrong with a block it showed: Allow to press, then why a read failed",
	function(t)
		local said = tool("ui_show", {
			source = [[
local log = Data({ id = "log", command = "echo 'no such revision' >&2; exit 3" })
return Table({ of = log })]],
		})
		assert(string.find(said, `Data "log" waits for the user to press Allow`, 1, true), said)
		assert(string.find(said, "ui_problems", 1, true), `it says what to do next: {said}`)
		press(t, "Allow command")
		local found = ""
		t:wait_for(function()
			found = tool("ui_problems")
			return string.find(found, "failed to read", 1, true) ~= nil
		end, 5000)
		assert(string.find(found, `Data "log" failed to read`, 1, true), found)
		assert(string.find(found, "no such revision", 1, true), `with why: {found}`)
		greed.view():close()
		assert(tool("ui_problems") == "no block of yours is showing")
	end
)

test("an agent hears a block's data read fine, and that &lt; isn't HTML", function(t)
	local said = tool("ui_show", {
		source = [==[
local n = Data({ id = "n", command = [[echo '[{"N": 1}]']] })
return Value({ of = n[1].N })]==],
	})
	if string.find(said, "Allow", 1, true) then
		press(t, "Allow command")
	end
	local found = ""
	t:wait_for(function()
		found = tool("ui_problems")
		return string.find(found, "^nothing wrong: every Data read") ~= nil
	end, 5000)
	assert(string.find(found, 'Data "n" read 1 row as N\n  N=1', 1, true), found)
	assert(not string.find(found, "One column", 1, true), `no fields, no hint: {found}`)
	greed.view():close()
	local checked = tool("ui_check", {
		source = [[return Data({ id = "x", command = "jq 'select(.n &lt; 3)'" })]],
	})
	assert(
		string.find(checked, "&lt; is read as written, not as HTML: write < itself", 1, true),
		checked
	)
end)

test("an agent fixes the block it showed with edits, and saves it without its source", function(t)
	local said = tool("ui_show", {
		source = "state({ n = 1 })\nreturn Text(`count {state.n}`)",
		title = "counter",
	})
	assert(string.find(said, "^shown"), said)
	said = tool("ui_show", { edits = { { old_text = "count", new_text = "total" } } })
	assert(string.find(said, "^shown"), said)
	local view = greed.view()
	assert(string.find(view:buffer():text(), "total 1", 1, true), view:buffer():text())
	local ok, why = pcall(tool, "ui_show", { edits = { { old_text = "nope", new_text = "x" } } })
	assert(not ok and string.find(tostring(why), "old_text isn't in the block", 1, true), why)
	for _, wrong in { "total", { old = "total", new = "x" }, { old_text = "total" } } :: { any } do
		ok, why = pcall(tool, "ui_show", { edits = { wrong } })
		assert(not ok and string.find(tostring(why), 'a change is {"old_text"', 1, true), why)
	end
	local saved = tool("ui_save", { name = "edited-test", key = "e" })
	assert(string.find(saved, ":ui-edited-test opens it, and space U e", 1, true), saved)
	local path = string.match(saved, "saved as (%S+):") or ""
	assert(
		string.find(greed.fs.read(path) or "", "total {state.n}", 1, true),
		"the edited block is saved"
	)
	greed.fs.remove(path)
	view:close()
end)

test("saving a block asks you about what it runs, and your yes lets it all run", function()
	local blocks = require("@blocks")
	local agent = require("@agent")
	local save: agent.Tool? = nil
	for _, each in agent.tools() do
		save = if each.name == "ui_save" then each else save
	end
	assert(save and save.danger and save.preview)
	local args = {
		name = "allow-test",
		source = [[
Run({ id = "a", command = "touch /nope/a" })
Run({ id = "b", confirm = "Sure?", command = "touch /nope/b" })
Run({ id = "look", command = "ls" })
return Text("x")]],
	}
	-- Saved without the question saying so, it lets nothing run.
	local path = string.match(tostring(save.run(args, agent.caller())), "saved as (%S+):") or ""
	assert(not blocks.approved("saved:allow-test", "run touch /nope/a"))
	greed.fs.remove(path)

	args = table.clone(args)
	local danger = save.danger(args)
	assert(danger == "lets it run a command from then on", danger)
	local shown = save.preview(args) or ""
	assert(string.find(shown, "```sh\ntouch /nope/a\n```", 1, true), shown)
	path = string.match(tostring(save.run(args, agent.caller())), "saved as (%S+):") or ""
	assert(blocks.approved("saved:allow-test", "run touch /nope/a"))
	assert(not blocks.approved("saved:allow-test", "run touch /nope/b"), "confirm asks each time")
	assert(not blocks.approved("agent", "run touch /nope/a"), "only the saved block")
	greed.fs.remove(path)

	local looks = { name = "allow-test", source = 'return Text("x")' }
	assert(save.danger(looks) == nil, "nothing to let run is nothing to ask about")
end)

test("a command printing a plain line reads as one column, LINE", function(t)
	local said = tool("ui_show", {
		source = [[
local host = Data({ id = "host", command = "echo neptune" })
return Text(`on {host[1].LINE}`)]],
	})
	if string.find(said, "Allow", 1, true) then
		press(t, "Allow command")
	end
	local found = ""
	t:wait_for(function()
		found = tool("ui_problems")
		return string.find(found, "^nothing wrong") ~= nil
	end, 5000)
	assert(string.find(found, 'Data "host" read 1 row as LINE\n  LINE=neptune', 1, true), found)
	assert(not string.find(found, "One column", 1, true), `no fields, no hint: {found}`)
	-- It's drawn a moment after it's read.
	shows(t, greed.view():buffer(), "on neptune")
	greed.view():close()
end)

test("a block you let read reads and runs whatever drew it, like an agent's answer", function(t)
	local dir = t:tempdir()
	local source = [==[
local n = Data({ id = "n", command = [[echo '[{"N": "seven"}]']] })
return { Value({ of = n[1].N }), Output({ id = "o", command = "echo streamed" }) }]==]
	-- Allowed once, as you do in the block.
	local shown = ui.open(source, { origin = `test:{dir}` })
	t:wait_for(function()
		local text = shown.view.buffer:text()
		if string.find(text, "Allow command", 1, true) then
			press(t, "Allow command")
		end
		return string.find(text, "seven", 1, true) ~= nil
			and string.find(text, "streamed", 1, true) ~= nil
	end, 5000)
	greed.view():close()
	-- Drawn again from a plugin that may run nothing itself, as the models
	-- plugin draws a block in an agent's answer as it streams in.
	greed.plugin.load(t:tempdir({
		["plugin.toml"] = 'name = "drawer"\nrequires = ["ui"]\n',
		["init.luau"] = `local greed = require("@greed")\n`
			.. `greed.command(\{ name = "draw-it", run = function()\n`
			.. `  require("@ui").open({string.format("%q", source)}, \{ origin = "test:{dir}" \})\n`
			.. `end \})\n`,
	}))
	t:run("draw-it")
	local text = ""
	t:wait_for(function()
		text = greed.view():buffer():text()
		return string.find(text, "seven", 1, true) ~= nil
			and string.find(text, "streamed", 1, true) ~= nil
	end, 5000)
	assert(not string.find(text, "doesn't have", 1, true), text)
end)

test("a command that only looks runs without asking, and one Allow lets the rest run", function(t)
	local dir = t:tempdir()
	local shown = ui.open(
		at(
			dir,
			[==[
local n = Data({ id = "n", command = [[echo '[{"n": 1}]']] })
Data({ id = "d", command = "touch DIR/data; echo '[]'" })
Run({ id = "r", command = "touch DIR/run" })
Run({ id = "look", command = "echo hi" })
return {
	Value({ label = "n", of = #n }),
	Output({ id = "o", command = "touch DIR/out; echo printed" }),
}]==]
		),
		{ origin = `test:{dir}` }
	)
	local buffer = shown.view.buffer
	shows(t, buffer, "n: 1")
	local text = shows(t, buffer, "▶ Allow all 3 commands")
	-- A long path goes on on the next line, and none of it is left out.
	local listed = string.gsub(text, "\n", "")
	assert(string.find(listed, `touch {dir}/run`, 1, true), `the Run is listed:\n{text}`)
	assert(not string.find(text, "echo hi", 1, true), `a Run that only looks isn't:\n{text}`)
	t:wait(200)
	assert(greed.fs.read(`{dir}/out`) == nil and greed.fs.read(`{dir}/data`) == nil)
	press(t, "Allow all")
	shows(t, buffer, "printed")
	t:wait_for(function()
		return greed.fs.read(`{dir}/data`) ~= nil
			and not string.find(buffer:text(), "Allow", 1, true)
	end, 5000)
	local blocks = require("@blocks")
	assert(blocks.approved(`test:{dir}`, `run touch {dir}/run`), "the Run may run now too")
	assert(#shown.inst.asks == 0)
end)

test("what you're asked to let run shows whole, however long", function(t)
	local long = `touch /nowhere/{string.rep("long", 60)}/end  "two  spaces"`
	for _, more in { "", 'Run({ id = "r", command = "rm x" })\n' } do
		local shown = ui.open(
			`{more}return Output(\{ id = "o", command = [[{long}]] \})`,
			{ origin = `test:{t:tempdir()}` }
		)
		local text = string.gsub(shows(t, shown.view.buffer, "▶ Allow"), "\n", "")
		assert(string.find(text, long, 1, true), text)
		greed.view():close()
	end
end)

test("a block saved after it was tried keeps what was let run", function(t)
	local dir = t:tempdir()
	local source = at(
		dir,
		[[
Run({ id = "r", command = "touch DIR/run" })
return Output({ id = "o", command = "touch DIR/out; echo printed" })]]
	)
	local blocks = require("@blocks")
	blocks.approve(`test:{dir}`, { `output touch {dir}/out; echo printed` })
	local path = assert(ui.save("kept-test", source, { from = `test:{dir}` }))
	assert(blocks.approved("saved:kept-test", `output touch {dir}/out; echo printed`))
	assert(not blocks.approved("saved:kept-test", `run touch {dir}/run`), "only what was let run")
	greed.fs.remove(path)
end)

test("a block in an answer ends at a fence closing its last line too", function()
	local pieces = ui.split("Here:\n\n```ui\nlocal a = 1\nreturn Text(a)```\n\n**After** it.")
	assert(#pieces == 3, `{#pieces} pieces`)
	assert(pieces[2].ui and pieces[2].closed)
	assert(pieces[2].text == "local a = 1\nreturn Text(a)", pieces[2].text)
	assert(
		not pieces[3].ui and string.find(pieces[3].text, "**After** it.", 1, true),
		pieces[3].text
	)
	local plain = ui.split("```ui\nreturn 1\n```\nafter")
	assert(plain[1].text == "return 1" and plain[2].text == "after")
end)

test("q in a block that's the only pane shows a file there instead", function(t)
	local file = greed.create_buffer("file", "notes\n")
	greed.view():show(file)
	local shown, view = ui.open('return Text("Alone")', { where = "pane" })
	shows(t, shown.view.buffer, "Alone")
	for _, pane in greed.tab.current().panes do
		if pane:id() ~= view:id() then
			pane:close()
		end
	end
	assert(#greed.tab.current().panes == 1, "the block is the only pane")
	view:focus()
	t:keys("q")
	assert(view:valid(), "the pane stays")
	assert(view:buffer():kind() ~= "ui", "a file shows in it")
	assert(not shown.view.buffer:valid(), "the block is closed")
end)
