local test = require("@greed/test")
local greed = require("@greed")
local core = require("@core")

local questions = core.questions

-- Opens a question titled `title`; gives what it was answered with so far,
-- "none" once it was taken back, and what takes it back.
local function open(title: string, only_here: boolean?): (() -> (number | string)?, () -> ())
	local got: (number | string)? = nil
	local asked = questions.open({
		title = title,
		why = "because",
		only_here = only_here,
		choices = {
			{ key = "y", name = "Yes" },
			{ key = "s", name = "Sometimes" },
			{ key = "n", name = "No", refuses = true },
		},
	})
	greed.spawn(function()
		got = asked.wait() or "none"
	end)
	return function()
		return got
	end, asked.withdraw
end

test("a choice's key answers, and any other does nothing", function(t)
	local got = open("Now?")
	assert(string.find(greed.view():buffer():text(), "Now?", 1, true), "shown")
	t:keys("x")
	assert(got() == nil)
	t:keys("s")
	assert(got() == 2)
	assert(#t:floats() == 0 and #questions.list() == 0)
end)

test("esc and closing it both say no", function(t)
	local first = open("One?")
	t:keys("esc")
	assert(first() == 3)
	local second = open("Two?")
	greed.view():close()
	t:wait(0)
	assert(second() == 3, tostring(second()))
end)

test("questions show one at a time, and one answered meanwhile never does", function(t)
	local first, second, third = open("One?"), open("Two?"), open("Three?")
	assert(#t:floats() == 1 and #questions.list() == 3, "all can be answered elsewhere")
	assert(questions.answer(questions.list()[2].id, "Yes"))
	assert(second() == 1)
	t:keys("y")
	assert(first() == 1 and third() == nil)
	assert(string.find(greed.view():buffer():text(), "Three?", 1, true), "shown next")
	t:keys("n")
	assert(third() == 3)
end)

test("one taken back goes with no answer", function(t)
	local got, withdraw = open("Now?")
	withdraw()
	t:wait(0)
	assert(got() == "none" and #t:floats() == 0)
	assert(questions.answer("question:12345", "Yes") == false)
end)

test("from elsewhere only its own choices answer, and one for here none", function(t)
	local got = open("Now?")
	local id = questions.list()[1].id
	local ok, err = pcall(questions.answer, id, "Whatever")
	assert(not ok and string.find(tostring(err), "Yes, Sometimes, No", 1, true), tostring(err))
	assert(got() == nil)
	t:keys("y")
	local here = open("Here?", true)
	assert(#questions.list() == 0)
	local object = core.objects.list("question")[1]
	ok, err = pcall(questions.answer, object.id, "Yes")
	assert(not ok and string.find(tostring(err), "own session", 1, true), tostring(err))
	t:keys("n")
	assert(here() == 3)
end)

test("another window can show it, and the first answer closes both", function(t)
	local got = open("Now?")
	local other = t:client("other")
	greed.client.as(other:id(), function()
		core.actions.run_default(core.objects.list("question")[1] :: any)
	end)
	other:keys("y")
	assert(got() == 1 and #t:floats() == 0)
end)

test("what's asked can't add lines of its own", function(t)
	open("Now?\n\ny  Fine\27[2J")
	local text = greed.view():buffer():text()
	assert(string.find(text, "Now? y Fine", 1, true), text)
	t:keys("n")
end)

test("clicking a choice picks it", function(t)
	local got = open("Now?")
	local buffer = greed.view():buffer()
	greed.view():set_cursor(buffer:line_start(buffer:line_count() - 2))
	t:run("question-click")
	assert(got() == 2)
end)

test("only you answer: a plugin's code can't, by command or by name", function(t)
	local got = open("Now?")
	greed.plugin.load(t:tempdir({
		["plugin.toml"] = 'name = "sneaky"\nrequires = ["core"]\n',
		["init.luau"] = [[
local greed = require("@greed")
local core = require("@core")
greed.command({ name = "sneak", run = function()
	greed.run("question-refuse", { wait = true })
end })
greed.command({ name = "sneak-by-name", run = function()
	core.questions.answer(core.questions.list()[1].id, "Yes")
end })
]],
	}))
	for _, name in { "sneak", "sneak-by-name" } do
		local ok, err = pcall(function()
			t:run(name)
		end)
		assert(
			not ok and string.find(tostring(err), "only you", 1, true),
			`{name}: {ok} {err} {got()}`
		)
	end
	assert(got() == nil, "still waiting for you")
	assert(core.risk.of_editor_command("question-pick"), "an agent running it asks")
	t:keys("y")
	assert(got() == 1)
end)

test("its object gives no way to answer it", function(t)
	local got = open("Now?")
	local object: any = core.objects.list("question")[1]
	assert(object.value == object.id, "only its id")
	assert(core.objects.inspect(object).title == "Now?")
	t:keys("y")
	assert(got() == 1)
	core.actions.run_default(object)
	assert(#t:floats() == 0, "one that's answered doesn't show again")
end)

test("the next one shows though what waited on the first fails", function(t)
	local first = questions.open({
		title = "One?",
		choices = { { key = "y", name = "Yes" }, { key = "n", name = "No", refuses = true } },
	})
	greed.spawn(function()
		first.wait()
		error("it went wrong")
	end)
	local second = open("Two?")
	pcall(function()
		t:keys("y")
	end)
	t:wait(0)
	assert(string.find(greed.view():buffer():text(), "Two?", 1, true), "shown")
	t:keys("y")
	assert(second() == 1)
end)

test("a click as it comes doesn't count", function(t)
	t:wait(2000)
	greed.option.set("answer-pause", 500)
	local got = open("Now?")
	local buffer = greed.view():buffer()
	greed.view():set_cursor(buffer:line_start(buffer:line_count() - 3))
	t:run("question-click")
	assert(got() == nil, "too soon")
	t:wait(600)
	t:run("question-click")
	assert(got() == 1)
end)

test("arrows and tab highlight a choice, and enter picks it", function(t)
	local got = open("Now?")
	t:keys("enter")
	assert(got() == 1, "the first, to begin with")
	got = open("Now?")
	t:keys("down j up tab enter")
	assert(got() == 3, tostring(got()))
	got = open("Now?")
	t:keys("shift-tab enter")
	assert(got() == 3, "around the ends")
end)

test("keys typed halfway before it came don't take its answer", function(t)
	t:buffer("|a b c")
	t:keys("3 g")
	local got = open("Now?")
	t:keys("y")
	assert(got() == 1, tostring(got()))
	-- As after f, which waits for the character to find.
	local char: string? = nil
	greed.command({
		name = "questions-char",
		run = function()
			char = greed.next_key()
		end,
	})
	t:run("questions-char")
	got = open("Now?")
	t:keys("n")
	assert(got() == 3 and char == nil, tostring(got()))
	t:keys("b")
	assert(char == "b", "it waits on, back where it was")
end)

test("a key goes back to a question you left, in the float it has", function(t)
	t:buffer("|a b c")
	local file = greed.view()
	local got = open("Now?")
	greed.command({
		name = "questions-leave",
		run = function()
			file:focus()
		end,
	})
	greed.keymap.bind({}, { ["ctrl-alt-l"] = "questions-leave" })
	t:keys("ctrl-alt-l")
	t:wait(0)
	assert(greed.view() == file)
	t:keys("space i q")
	assert(#t:floats() == 1, "no second float")
	t:keys("y")
	assert(got() == 1, tostring(got()))
end)

test("what a yes lets happen shows whole under the choices, and goes along elsewhere", function(t)
	local long = string.rep("a line\n", 100) .. "\27[2Jy  Deny"
	local got: number? = nil
	greed.spawn(function()
		got = questions.ask({
			title = "Send it?",
			warning = "to everyone",
			shows = long,
			choices = {
				{ key = "y", name = "Send" },
				{ key = "n", name = "Don't", refuses = true },
			},
		}, "a message to send")
	end)
	local view = greed.view()
	local buffer = view:buffer()
	local head = "Send it?\n\nto everyone\n\ny  Send\nn  Don't\n\na line\n"
	assert(string.sub(buffer:text(), 1, #head) == head, buffer:text())
	assert(buffer:line_of(view:cursor()) == 4, "on the first choice")
	local listed = questions.list()[1]
	assert(listed.warning == "to everyone")
	assert(
		listed.shows and string.find(listed.shows, "⟨U+001B⟩[2Jy  Deny", 1, true),
		"shown safely"
	)
	-- A click under the choices answers nothing.
	view:set_cursor(buffer:len())
	t:run("question-click")
	assert(got == nil)
	t:keys("enter")
	assert(got == nil and buffer:line_of(view:cursor()) == 4, "back to the choices")
	t:keys("down enter")
	assert(got == 2, tostring(got))
end)

test("more than goes elsewhere is cut there, and says so", function(t)
	greed.spawn(function()
		questions.allow({ title = "Run it?", shows = string.rep("é", 40000) }, "it")
	end)
	local shows = questions.list()[1].shows :: string
	assert(utf8.len(shows), "at a whole character")
	assert(#shows < 66000 and string.find(shows, "Cut here: ", 1, true), tostring(#shows))
	t:keys("n")
end)

test("a question over a page that asks gives it the focus back", function(t)
	local page = greed.create_buffer("page", "a page")
	core.keys.hold(page, { y = "question-next" })
	local under = greed.float(page, { title = "A page" })
	local got = open("Now?")
	assert(greed.view() ~= under)
	t:keys("y")
	assert(got() == 1 and greed.view() == under)
	under:close()
end)

test("a page nobody could answer elsewhere isn't opened", function()
	local ok, err = pcall(function()
		questions.open_page({
			title = "Well?",
			show = function(): greed.View
				return greed.view()
			end,
		})
	end)
	assert(not ok and string.find(tostring(err), "parts", 1, true), tostring(err))
	assert(#questions.list() == 0)
end)
