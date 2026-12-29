local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local core = require("@core")
local models: any = require("@models")
local transcript = require("../transcript")
local session = require("../session")

local FAKE: acp.Agent = {
	name = "fake",
	title = "Fake",
	commands = { { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh` } },
}

-- A session of the fake agent with its transcript in the main view, where
-- `t:draw` shows it, ready.
local function start(t: test.TestContext): any
	local s = assert(acp.start(FAKE, t:tempdir({ ["a.txt"] = "one\ntwo\n" })))
	acp.show(s)
	local panel = greed.view()
	local buffer = panel:buffer()
	panel:close()
	greed.view():show(buffer)
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	return s
end

-- Types `keys` at the end of the box.
local function type_in(t: test.TestContext, keys: string)
	local view = greed.view()
	local pos = view:buffer():len()
	view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	t:keys(`i {keys} esc`)
end

-- Sends `text` and waits until the agent is no longer working.
local function send(t: test.TestContext, s: any, text: string)
	local keys = {}
	for char in string.gmatch(text, ".") do
		table.insert(keys, if char == " " then "space" else char)
	end
	type_in(t, table.concat(keys, " "))
	t:keys("alt-enter")
	t:wait_for(function()
		return s.status ~= "working"
	end)
	t:wait(30)
end

-- The screen's rows, without the status line, as one string.
local function screen(t: test.TestContext, width: number?): string
	local rows = t:draw(width or 70, 16)
	table.remove(rows)
	return table.concat(rows, "\n")
end

-- What the box's bottom line says.
local function bottom(): string
	local text = ""
	for _, mark in greed.view():buffer():decorations("acp-live") do
		for _, piece in (mark.lines or {})[1] or {} do
			text ..= piece.text
		end
	end
	return text
end

-- The choice highlighted in the box.
local function highlighted(): string?
	for _, mark in greed.view():buffer():decorations("acp-choices") do
		if mark.style == "ui.menu.selected" then
			return mark.text
		end
	end
	return nil
end

-- `drawn` with runs of rule and of spaces as one, to compare the shape.
local function squeeze(drawn: string): string
	local out = string.gsub(drawn, " +", " ")
	while string.find(out, "──", 1, true) do
		out = string.gsub(out, "──", "─")
	end
	return out
end

-- What the line under the box says, its runs of spaces as one.
local function under(): string
	return (string.gsub(squeeze(bottom()), " $", ""))
end

test("you write in a card that says the model and the keys under it", function(t)
	start(t)
	assert(under() == "▎ Small · ready alt-enter sends · ctrl-c stops", under())
	assert(
		string.find(squeeze(screen(t)), "\n ▎ \n ▎ \n ▎ Small · ready", 1, true),
		screen(t)
	)
end)

test("agent-box picks what the line under the box shows, and :agent-box toggles one", function(t)
	local s = start(t)
	-- Drawn once, so the line has the view's width.
	screen(t)
	greed.option.set("agent-box", "agent auto mode model effort keys")
	t:wait(30)
	-- The mode it started in and manual answering say nothing.
	assert(under() == "▎ Fake · Small · ready alt-enter sends · ctrl-c stops", under())
	s.mode = "plan"
	s.effort = "high"
	s.auto = true
	greed.option.set("agent-box", "effort model mode auto")
	t:wait(30)
	assert(under() == "▎ effort high · Small · Plan · auto · ready", under())
	t:run("agent-box", { "model" })
	local box = tostring(greed.option.get("agent-box"))
	assert(box == "effort mode auto", box)
	t:run("agent-box", { "keys" })
	t:wait(30)
	assert(
		under() == "▎ effort high · Plan · auto · ready alt-enter sends · ctrl-c stops",
		under()
	)
	greed.option.set("agent-box", "")
	t:wait(30)
	assert(under() == "▎ ready", under())
	greed.option.set("agent-box", "auto model mode effort keys")
end)

test("the box shows text in quotes and fields added with box_field", function(t)
	local s = start(t)
	acp.box_field("where", function(of: any)
		return if of == s then "here" else nil
	end)
	acp.box_field("nothing", function()
		return nil
	end)
	acp.box_field("broken", function(): string?
		error("oops")
	end)
	greed.option.set("agent-box", '"work laptop" model where nothing broken unknown')
	t:wait(30)
	assert(under() == "▎ work laptop · Small · here · ready", under())
	t:run("agent-box", { '"work laptop"' })
	local box = tostring(greed.option.get("agent-box"))
	assert(box == "model where nothing broken unknown", box)
	greed.option.set("agent-box", "auto model mode effort keys")
end)

test("in a narrow view the line under the box gives way from its last field", function(t)
	local s = start(t)
	s.mode = "plan"
	s.effort = "high"
	greed.option.set("agent-box", "agent model mode effort keys")
	screen(t, 22)
	t:wait(200)
	screen(t, 22)
	assert(under() == "▎ Fake · ready", under())
	greed.option.set("agent-box", "auto model mode effort keys")
end)

test("the agent's turns end with its model, or its name, and how long they took", function(t)
	local s = start(t)
	send(t, s, "hello")
	assert(string.find(screen(t), "   Hello there\n   Small · 0s", 1, true), screen(t))
	greed.option.set("agent-heading", "name")
	t:wait(30)
	assert(string.find(screen(t), "   Hello there\n   Fake · 0s", 1, true), screen(t))
	greed.option.set("agent-heading", "none")
	t:wait(30)
	assert(not string.find(screen(t), "0s", 1, true), screen(t))
	assert(string.find(screen(t), "  Hello there", 1, true), screen(t))
	greed.option.set("agent-heading", "model")
end)

test("the line above the transcript says what agent-title asks, or nothing", function(t)
	start(t)
	-- The first line above the history, which sits at the bottom of the view.
	assert(string.find(screen(t), "^%s*Fake in "), screen(t))
	acp.box_field("mood", function()
		return "calm"
	end)
	greed.option.set("agent-title", 'model "·" mood nothing')
	t:wait(30)
	assert(string.find(screen(t), "^%s*Small · calm\n"), screen(t))
	greed.option.set("agent-title", "")
	t:wait(30)
	assert(not string.find(screen(t), "Fake", 1, true), screen(t))
	assert(string.find(screen(t), "^%s*▎"), "nothing above the box: " .. screen(t))
	greed.option.set("agent-title", "agent folder workspace")
end)

test("in a service's session, an agent in its folder says the service", function(t)
	local services = require("@service")
	local was = services.session
	services.session = function(): string?
		return "mail.service"
	end
	local root = t:tempdir({ ["services/mail/.keep"] = "" }) .. "/services/mail"
	local s = assert(acp.start(FAKE, root))
	assert(string.find(transcript.title(s), "Fake in mail", 1, true), transcript.title(s))
	local elsewhere = assert(acp.start(FAKE, t:tempdir({})))
	assert(
		not string.find(transcript.title(elsewhere), "in mail", 1, true),
		"another folder shows as it is"
	)
	services.session = was
	assert(
		not string.find(transcript.title(s), "in mail", 1, true),
		"in any other session, the folder"
	)
end)

test("agent-pane-title off shows agents in floats without a title", function(t)
	-- The title the float showing a new session gets.
	local function titled(): string?
		local s = assert(acp.start(FAKE, t:tempdir({})))
		acp.show(s, "float")
		local spec = greed.view():float_spec()
		acp.stop(s)
		return spec and spec.title
	end
	assert(titled() == "Fake", "the agent's name by default")
	greed.option.set("agent-pane-title", false)
	local title = titled()
	greed.option.set("agent-pane-title", true)
	assert(title == nil, tostring(title))
end)

test("agent-pane-title changes the title of a float already open", function(t)
	local s = assert(acp.start(FAKE, t:tempdir({})))
	acp.show(s, "float")
	local view = greed.view()
	greed.option.set("agent-pane-title", false)
	local off = view:float_spec()
	greed.option.set("agent-pane-title", true)
	local on = view:float_spec()
	acp.stop(s)
	assert(off and off.title == nil, tostring(off and off.title))
	assert(on and on.title == "Fake", tostring(on and on.title))
end)

test("the card grows with what you write, a bar before each row", function(t)
	start(t)
	type_in(t, "h i enter t h e r e")
	local drawn = squeeze(screen(t))
	assert(
		string.find(drawn, "\n ▎ \n ▎ hi \n ▎ there \n ▎ Small · ready", 1, true),
		drawn
	)
	-- Every row of the card, the line under it too, is on its background.
	local rows = 0
	for _, mark in greed.view():buffer():decorations("acp-live") do
		if mark.style == "ui.input" and mark.line then
			rows += 1
		end
	end
	assert(rows == 3, `the top row and the two you wrote: {rows}`)
end)

test("a box that grew and emptied again gives the transcript its rows back", function(t)
	local s = start(t)
	send(t, s, "long")
	local before = screen(t)
	assert(string.find(before, "And a closing line.", 1, true), before)
	local lines = {}
	for n = 1, 20 do
		table.insert(lines, `l i n e space {n % 10} enter`)
	end
	type_in(t, table.concat(lines, " "))
	assert(not string.find(screen(t), "And a closing line.", 1, true), "the box filled the view")
	t:keys("i")
	for _ = 1, 160 do
		t:keys("backspace")
	end
	t:keys("esc")
	local after = screen(t)
	assert(after == before, after)
	acp.stop(s)
end)

test("in a narrow view the keys give way first", function(t)
	start(t)
	screen(t, 40)
	t:wait(200)
	screen(t, 40)
	assert(under() == "▎ Small · ready", under())
end)

test("your messages start with a › on a background; the agent's are plain", function(t)
	local s = start(t)
	send(t, s, "hello")
	local drawn = screen(t)
	assert(string.find(drawn, "\n › hello ", 1, true), drawn)
	assert(string.find(drawn, "\n\n   Hello there\n   Small · ", 1, true), drawn)
	local buffer = greed.view():buffer()
	local yours, marked = 0, 0
	for _, mark in buffer:decorations("acp") do
		if mark.style == "agent.you" and mark.line then
			yours += 1
		elseif mark.text == "›" then
			marked += 1
		end
	end
	assert(yours == 1, `your message has a background: {yours}`)
	assert(marked == 1, `and a › before it: {marked}`)
end)

test("the status says what the agent does and for how long, then that it's ready", function(t)
	local s = start(t)
	type_in(t, "b u s y")
	t:keys("alt-enter")
	t:wait_for(function()
		return s.tool ~= nil
	end)
	t:wait(2100)
	local drawn = screen(t)
	assert(string.find(drawn, "  ◐ Run tests\n", 1, true), "a running tool: " .. drawn)
	-- A word for what it does, not the tool's title: that's in its row.
	assert(string.find(under(), "▎ Small · ● running · 2s", 1, true), under())
	t:keys("ctrl-c")
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	assert(string.find(under(), "▎ Small · ready", 1, true), under())
end)

test("waiting on you shows as a chip, and how much context is used on the right", function(t)
	local s = start(t)
	screen(t)
	send(t, s, "usage")
	assert(
		string.find(under(), "· ready alt-enter sends · ctrl-c stops · 14.2k (7%)", 1, true),
		under()
	)
	send(t, s, "edit a.txt")
	assert(
		string.find(under(), "waiting for you y/n or enter answers · esc rejects · 0s", 1, true),
		under()
	)
	assert(
		string.find(screen(t), "  ○ Edit a.txt\n", 1, true),
		"it waits to start: " .. screen(t)
	)
	acp.stop(s)
end)

test("the context used turns yellow past half the window, and red past four fifths", function(t)
	local s = start(t)
	local function style(): string?
		for _, mark in greed.view():buffer():decorations("acp-live") do
			for _, piece in (mark.lines or {})[1] or {} do
				if string.find(piece.text, "%%%)$") then
					return piece.style
				end
			end
		end
		return nil
	end
	local cases: { { percent: number, style: string } } = {
		{ percent = 10, style = "agent.hint" },
		{ percent = 60, style = "agent.working" },
		{ percent = 90, style = "agent.failed" },
	}
	for _, case in cases do
		s.tokens, s.window = case.percent * 1000, 100000
		s.changed()
		t:wait(30)
		assert(style() == case.style, `{case.percent}%: {style()}`)
	end
	acp.stop(s)
end)

test("with effects on, a running tool and the status spin; without, they stay still", function(t)
	local s = start(t)
	type_in(t, "b u s y")
	t:keys("alt-enter")
	t:wait_for(function()
		return s.tool ~= nil
	end)
	t:wait(30)
	local buffer = greed.view():buffer()
	local function spinners(): { string }
		local out = {}
		for _, mark in buffer:decorations("acp-live") do
			if mark.overlay then
				table.insert(out, mark.text :: string)
			end
		end
		return out
	end
	assert(#spinners() == 0, "still without effects")
	greed.option.set("effects", true)
	s.changed()
	t:wait(100)
	local first = spinners()[1]
	assert(first and string.find("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏", first, 1, true), tostring(first))
	assert(not string.find(under(), "· ● ", 1, true), "the status spins too")
	t:wait(170)
	assert(spinners()[1] ~= first, "it turns")
	t:keys("ctrl-c")
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	assert(#spinners() == 0, "nothing moves once it's done")
	greed.option.set("effects", false)
end)

test("tool rows say what came back in a few words, never as JSON", function(t)
	local dir = t:tempdir({ ["a.txt"] = "one\ntwo\n" })
	greed.open(dir .. "/a.txt")
	local at = 0
	models.turn = function(_role, _request, on_text)
		at += 1
		if at == 1 then
			return {
				text = "",
				calls = {
					{ id = "c1", name = "focus", input = {} },
					{ id = "c2", name = "read", input = { path = dir .. "/a.txt" } },
					{ id = "c3", name = "buffers", input = {} },
				},
				stop = "tools",
				tokens = 1234,
			},
				nil
		end
		on_text("Done.")
		return { text = "Done.", calls = {}, stop = "done", tokens = 1500 }, nil
	end
	local s =
		assert(acp.start({ name = "greed", title = "Greed", commands = {}, native = true }, dir))
	greed.spawn(function()
		acp.prompt(s, "look")
	end)
	t:wait_for(function()
		return s.status == "idle"
	end)
	-- Its transcript is drawn again a moment after it changes.
	t:wait(30)
	local rows: { string } = {}
	for _, entry in s.entries do
		local tool = entry.tool
		if tool then
			table.insert(rows, `{tool.title} · {table.concat(tool.detail, " · ")}`)
		end
	end
	assert(rows[1] == "focus · a.txt", rows[1])
	assert(rows[2] == "read a.txt · 2 lines", rows[2])
	assert(rows[3] == "buffers · 1 item", rows[3])
	acp.show(s)
	assert(string.find(bottom(), "1.5k (1%)", 1, true), bottom())
end)

test("the status says whether Greed's agent waits for the model, thinks or writes", function(t)
	local dir = t:tempdir({ ["a.txt"] = "one\n" })
	models.roles.agent = { provider = "mistral", model = "test-model" }
	local seen: { string } = {}
	local function look()
		greed.sleep(50)
		table.insert(seen, (string.match(bottom(), "^▎ .- · %S+ (.-) · %d+s") or bottom()))
	end
	local at = 0
	models.turn = function(_role, _request, on_text, _on_open, on_thinking, on_calling)
		at += 1
		look()
		if at == 1 then
			on_thinking("Which file?")
			look()
			on_calling()
			look()
			return {
				text = "",
				calls = { { id = "c1", name = "project", input = {} } },
				stop = "tools",
			},
				nil
		end
		on_text("Done.")
		look()
		return { text = "Done.", calls = {}, stop = "done" }, nil
	end
	local s =
		assert(acp.start({ name = "greed", title = "Greed", commands = {}, native = true }, dir))
	acp.show(s)
	t:wait(30)
	greed.spawn(function()
		acp.prompt(s, "look")
	end)
	t:wait_for(function()
		return s.status == "idle"
	end)
	local said = table.concat(seen, " | ")
	assert(said == "waiting for mistral | thinking | writing | waiting for mistral | writing", said)
	models.roles.agent = nil
end)

-- What's typed in the box once no question shows in it.
local function draft(): string
	return transcript.prompt(greed.view():buffer())
end

-- Asks to edit a.txt and waits for the question.
local function ask(t: test.TestContext, s: any)
	send(t, s, "edit a.txt")
	local status = s.status
	assert(status == "waiting", status)
	local text = greed.view():buffer():text()
	assert(string.find(text, "[y] Allow once  [n] Reject", 1, true) ~= nil, text)
end

-- Waits for the agent to hear the answer, and returns what was chosen last.
local function answered(t: test.TestContext, s: any): string
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	local last = "?"
	for chosen in string.gmatch(greed.view():buffer():text(), "%? Edit a%.txt: ([^\n]*)") do
		last = chosen
	end
	return last
end

test("a question shows as choices in the box; letters answer outside typing", function(t)
	local s = start(t)
	ask(t, s)
	assert(string.find(bottom(), "y/n or enter answers · esc rejects", 1, true), bottom())
	t:keys("n")
	assert(answered(t, s) == "Reject", greed.view():buffer():text())
	assert(not string.find(greed.view():buffer():text(), "[y]", 1, true), "the row is gone")
end)

test("while you type, tab then enter answers and what you typed stays in the box", function(t)
	local s = start(t)
	ask(t, s)
	-- An empty box takes letters as answers, but h and i aren't any.
	t:keys("i h")
	t:keys("i")
	assert(
		string.find(
			bottom(),
			" waiting for you  tab to answer · esc esc rejects with your message",
			1,
			true
		),
		bottom()
	)
	-- With something typed, letters type.
	t:keys("y")
	local status = s.status
	assert(status == "waiting", "y typed rather than answered")
	-- So does enter, and the arrows move in the text.
	assert(highlighted() == nil, tostring(highlighted()))
	t:keys("enter left right a")
	status = s.status
	assert(status == "waiting", "enter typed rather than answered")
	assert(draft() == "hiy\na", draft())
	-- Tab highlights a choice, and typing on drops it.
	t:keys("tab")
	assert(highlighted() == "[y] Allow once", tostring(highlighted()))
	assert(string.find(bottom(), "enter answers · esc", 1, true), bottom())
	t:keys("b")
	assert(highlighted() == nil, tostring(highlighted()))
	t:keys("enter")
	status = s.status
	assert(status == "waiting", "typed on, so enter types again")
	t:keys("tab tab")
	assert(highlighted() == "[n] Reject", tostring(highlighted()))
	t:keys("enter")
	assert(answered(t, s) == "Reject", greed.view():buffer():text())
	assert(draft() == "hiy\nab\n", draft())
	assert(greed.mode.get() == "helix-insert", greed.mode.get())
end)

test("a choice moved to in normal mode isn't highlighted once you type again", function(t)
	local s = start(t)
	ask(t, s)
	t:keys("i h i esc tab")
	assert(highlighted() == "[n] Reject", tostring(highlighted()))
	t:keys("i")
	assert(highlighted() == nil, tostring(highlighted()))
	-- Typing on drops the highlight for the very next key too.
	t:keys("tab b enter")
	local status = s.status
	assert(status == "waiting", "enter typed rather than answered")
end)

test("esc rejects the question, and with an empty box nothing more is sent", function(t)
	local s = start(t)
	ask(t, s)
	t:keys("esc")
	assert(answered(t, s) == "Reject", greed.view():buffer():text())
	local text = greed.view():buffer():text()
	assert(string.find(text, "Left it alone.", 1, true), text)
	assert(not string.find(text, "[y]", 1, true), "the row is gone")
	local users = 0
	for _, entry in s.entries do
		if entry.kind == "user" then
			users += 1
		end
	end
	assert(users == 1, "only the first message went: " .. text)
end)

test("esc with a message in the box rejects and sends the message next", function(t)
	local s = start(t)
	ask(t, s)
	t:keys("i h e l l o")
	-- The first esc leaves insert mode, as always; the second rejects.
	t:keys("esc")
	assert(not core.style.is_typing(), "out of insert mode")
	t:keys("esc")
	t:wait_for(function()
		return string.find(greed.view():buffer():text(), "Hello there", 1, true) ~= nil
	end)
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	local text = greed.view():buffer():text()
	assert(string.find(text, "? Edit a.txt: Reject", 1, true), text)
	local rejected = string.find(text, "Left it alone.", 1, true)
	local sent = string.find(text, "\n  hello\n", rejected, true)
	assert(rejected and sent and sent > rejected, "the message went once the turn ended: " .. text)
	assert(draft() == "", draft())
end)

test("sending while the agent asks rejects the question with the message", function(t)
	local s = start(t)
	ask(t, s)
	t:keys("i h e l l o alt-enter")
	t:wait_for(function()
		return string.find(greed.view():buffer():text(), "Hello there", 1, true) ~= nil
	end)
	t:wait(30)
	local text = greed.view():buffer():text()
	assert(string.find(text, "? Edit a.txt: Reject", 1, true), text)
	assert(draft() == "", draft())
end)

test("clicking a choice answers with it", function(t)
	local s = start(t)
	ask(t, s)
	local rows = t:draw(70, 16)
	for row, text in rows do
		local at = string.find(text, "[n] Reject", 1, true)
		if at then
			local col = utf8.len(string.sub(text, 1, at - 1)) :: number
			t:mouse("press", col + 1, row - 1)
			t:mouse("release", col + 1, row - 1)
			break
		end
	end
	assert(answered(t, s) == "Reject", greed.view():buffer():text())
end)

test("in Vim's style letters answer in normal mode, tab and enter while typing", function(t)
	greed.option.set("editing-style", "vim")
	local s = start(t)
	ask(t, s)
	t:keys("y")
	assert(answered(t, s) == "Allow once", greed.view():buffer():text())
	-- Again, now typing with something in the box.
	ask(t, s)
	t:keys("i")
	t:keys("o")
	t:keys("k")
	t:keys("tab enter")
	assert(answered(t, s) == "Allow once", greed.view():buffer():text())
	assert(draft() == "ok", draft())
	greed.option.set("editing-style", "helix")
end)

test("in the vscode style letters answer only while the box is empty", function(t)
	local s = start(t)
	-- Asked from Helix's style, which `send` types in.
	ask(t, s)
	greed.option.set("editing-style", "vscode")
	local view = greed.view()
	view:set_cursor(view:buffer():len())
	t:keys("o")
	t:keys("n")
	local status = s.status
	assert(status == "waiting", "n typed rather than answered")
	t:keys("tab enter")
	assert(answered(t, s) == "Allow once", greed.view():buffer():text())
	assert(draft() == "on", draft())
	-- With the box empty again, a letter answers.
	t:keys("backspace")
	t:keys("backspace")
	greed.option.set("editing-style", "helix")
	ask(t, s)
	greed.option.set("editing-style", "vscode")
	t:keys("n")
	assert(answered(t, s) == "Reject", greed.view():buffer():text())
	greed.option.set("editing-style", "helix")
end)

test("in the vscode style ctrl-c copies a selection, and stops the agent without one", function(t)
	local s = start(t)
	type_in(t, "b u s y")
	t:keys("alt-enter")
	t:wait_for(function()
		return s.tool ~= nil
	end)
	greed.option.set("editing-style", "vscode")
	local view = greed.view()
	view:set_selection({ ranges = { { anchor = 0, head = 4 } }, primary = 1 })
	t:keys("ctrl-c")
	local status = s.status
	assert(status == "working", "a selection is copied, the agent goes on")
	view:set_cursor(view:buffer():len())
	t:keys("ctrl-c")
	t:wait_for(function()
		return s.status == "idle"
	end)
	greed.option.set("editing-style", "helix")
end)

test("undo in the box takes back only typing, never what the transcript drew", function(t)
	local s = start(t)
	send(t, s, "hello")
	local buffer = greed.view():buffer()
	local sent = buffer:text()
	t:run("undo")
	assert(buffer:text() == sent, "what was sent and the reply stay: " .. buffer:text())
	type_in(t, "n e x t")
	assert(buffer:text() == sent .. "next", buffer:text())
	t:run("undo")
	assert(buffer:text() == sent, buffer:text())
end)

test("the agent's Markdown shows as Markdown, its markup hidden", function(t)
	local s = start(t)
	send(t, s, "markdown")
	local drawn = screen(t, 70)
	assert(string.find(drawn, "Some bold and code, then:", 1, true), drawn)
	assert(not string.find(drawn, "**bold**", 1, true), "the stars are hidden: " .. drawn)
	assert(not string.find(drawn, "`code`", 1, true), "the backticks too: " .. drawn)
	-- While you type in the box, it shows as you typed it, as on the line you
	-- type on in a Markdown file.
	local view = greed.view()
	local pos = view:buffer():len()
	view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	t:keys("i * * x * *")
	assert(string.find(screen(t, 70), "**x**", 1, true), screen(t, 70))
	t:keys("esc")
	acp.stop(s)
end)

test("a thought still coming in shows its first line, its last lines and a count", function(t)
	local s = start(t)
	local lines = { "Planning the fix." }
	for i = 1, 6 do
		table.insert(lines, `step {i} of the plan`)
	end
	-- One long line at the end, as a model thinking in one paragraph writes.
	table.insert(lines, string.rep("word ", 40) .. "newest")
	local text = table.concat(lines, "\n")
	s.status = "working"
	s.since = greed.now()
	table.insert(s.entries, { kind = "thought", text = text, since = greed.now() - 250000 })
	s.changed()
	t:wait(30)
	local drawn = screen(t, 70)
	local tokens = math.ceil(#text / 4)
	assert(string.find(drawn, "  … Planning the fix.\n", 1, true), drawn)
	assert(not string.find(drawn, "step 4", 1, true), "only the last lines: " .. drawn)
	assert(string.find(drawn, "newest\n", 1, true), "the newest words show: " .. drawn)
	assert(string.find(drawn, `    thinking · {tokens} tokens · 4m 1`, 1, true), drawn)
	-- Each line fits the view.
	for row in string.gmatch(drawn, "[^\n]+") do
		assert((utf8.len(row) or 0) <= 70, row)
	end
	-- More comes in, and the time goes on.
	s.entries[#s.entries].text ..= "\nthen the test"
	s.changed()
	t:wait(1100)
	drawn = screen(t, 70)
	assert(string.find(drawn, "then the test\n", 1, true), drawn)
	assert(string.find(drawn, "· 4m 11s", 1, true), "a second later: " .. drawn)
	-- The turn ends: folded to its first line with how long it was.
	s.status = "idle"
	s.changed()
	t:wait(30)
	drawn = screen(t, 70)
	tokens = math.ceil(#s.entries[#s.entries].text / 4)
	assert(
		string.find(drawn, `  ▸ thought, {tokens} tokens · Planning the fix.\n`, 1, true),
		drawn
	)
	assert(not string.find(drawn, "    thinking", 1, true), drawn)
	assert(not string.find(drawn, "then the test", 1, true), drawn)
end)

test("a short thought still coming in shows its first line once", function(t)
	local s = start(t)
	s.status = "working"
	local text = "Look at a.txt.\nIt's short."
	table.insert(s.entries, { kind = "thought", text = text, since = greed.now() })
	s.changed()
	t:wait(30)
	local drawn = screen(t, 70)
	local _, shown = string.gsub(drawn, "Look at a.txt.", "")
	assert(shown == 1 and string.find(drawn, "    It's short.\n", 1, true), drawn)
end)

test("a thought is done once something comes after it", function(t)
	local s = start(t)
	s.status = "working"
	s.since = greed.now()
	table.insert(s.entries, { kind = "thought", text = "Look at a.txt.\nIt's short." })
	table.insert(s.entries, { kind = "agent", text = "Reading it." })
	s.changed()
	t:wait(30)
	local drawn = screen(t, 70)
	assert(string.find(drawn, "▸ thought, 7 tokens · Look at a.txt.\n", 1, true), drawn)
	assert(not string.find(drawn, "    thinking", 1, true), drawn)
	s.status = "idle"
	s.changed()
end)

test("a tool's output shows exactly as it is, its stars and backticks too", function(t)
	local s = start(t)
	send(t, s, "stars")
	local view = greed.view()
	local text = view:buffer():text()
	local at = (string.find(text, "Run python", 1, true) :: number) - 1
	view:set_selection({ ranges = { { anchor = at, head = at } }, primary = 1 })
	t:keys("tab")
	-- The cursor away from it, so nothing is shown as written for being on
	-- the cursor's line.
	view:set_cursor(0)
	local drawn = screen(t, 70)
	assert(string.find(drawn, "def f(**kwargs):", 1, true), drawn)
	assert(string.find(drawn, "return *ptr, `x`", 1, true), drawn)
	assert(string.find(drawn, "- not a list", 1, true), drawn)
	acp.stop(s)
end)

test("what you write in the box keeps its colour, the grey stays on the sides", function(t)
	start(t)
	type_in(t, "h i")
	local buffer = greed.view():buffer()
	local typed = buffer:len() - 2
	for _, mark in buffer:decorations("acp-live") do
		assert(
			not (mark.style == "agent.box" and mark.from <= typed and mark.to > typed),
			`the box's style covers what you wrote: {mark.from}-{mark.to}`
		)
	end
end)

-- Waits until `s` asks something again, or is done.
local function settled(t: test.TestContext, s: any)
	t:wait_for(function()
		return s.status == "waiting" or s.status == "idle"
	end)
	t:wait(30)
end

test("questions one after another are each answered with y while typing", function(t)
	local s = start(t)
	type_in(t, "t w i c e")
	t:keys("alt-enter")
	settled(t, s)
	t:keys("i")
	for n = 1, 2 do
		local text = greed.view():buffer():text()
		assert(s.status == "waiting", `question {n}: {s.status}\n{text}`)
		assert(string.find(text, "[y] Allow once", 1, true), `question {n} shows\n{text}`)
		t:keys("y")
		settled(t, s)
	end
	local text = greed.view():buffer():text()
	assert(s.status == "idle", `{s.status}\n{text}`)
	assert(string.find(text, "Both done.", 1, true), text)
	assert(draft() == "", "nothing typed: " .. draft())
end)

test("after a click answers, typing goes in the box", function(t)
	local s = start(t)
	ask(t, s)
	local rows = t:draw(70, 16)
	for row, text in rows do
		local at = string.find(text, "[n] Reject", 1, true)
		if at then
			local col = utf8.len(string.sub(text, 1, at - 1)) :: number
			t:mouse("press", col + 1, row - 1)
			t:mouse("release", col + 1, row - 1)
			break
		end
	end
	assert(answered(t, s) == "Reject", greed.view():buffer():text())
	t:keys("i o k esc")
	assert(draft() == "ok", draft())
end)

test(
	"a tool's title of several lines shows its first and how many, the question its first",
	function(t)
		local s = start(t)
		send(t, s, "script")
		local drawn = screen(t, 70)
		assert(string.find(drawn, "  ○ Run echo one · 2 lines ▸\n", 1, true), drawn)
		assert(
			not string.find(drawn, "echo **two**", 1, true),
			"the rest once it's opened: " .. drawn
		)
		assert(string.find(drawn, "? Allow Run echo one …?", 1, true), drawn)
		assert(string.find(drawn, "▎ Allow Run echo one …?", 1, true), drawn)
		acp.stop(s)
	end
)

-- Sends `text` the way the transcript does, leaving the cursor where it is,
-- and waits until the agent is done.
local function prompt(t: test.TestContext, s: any, text: string)
	greed.spawn(function()
		acp.prompt(s, text)
	end)
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(60)
end

test("with the cursor in the box, what the agent adds scrolls into view", function(t)
	local s = start(t)
	for _ = 1, 3 do
		send(t, s, "markdown")
	end
	local view = greed.view()
	view:set_cursor(view:buffer():len())
	screen(t)
	prompt(t, s, "markdown")
	assert(view:cursor() == view:buffer():len(), "the cursor stayed in the box")
	assert(string.find(screen(t), "ready", 1, true), "the box shows: " .. screen(t))
end)

-- Adds a row for tool call `id` to `s`, with `output` lines, and draws it.
local function tool_row(s: any, id: string, output: { string }?): any
	local tool = {
		id = id,
		title = `look at {id}`,
		status = "completed",
		detail = { "done" },
		output = output or {},
		open = false,
	}
	s.tools[id] = tool
	table.insert(s.entries, { kind = "tool", tool = tool })
	return tool
end

-- The line the row highlighted in the transcript shown is on, if one is.
local function highlighted_line(): number?
	local buffer = greed.view():buffer()
	local mark = buffer:decorations("acp-pick")[1]
	return if mark then buffer:line_of(mark.from) else nil
end

-- The line tool call `id`'s row is on in the transcript shown.
local function row_of(id: string): number
	return assert(transcript.line_of_tool(greed.view():buffer(), id), id)
end

test("moved up into the history, the cursor stays while a row ticks below it", function(t)
	local s = start(t)
	send(t, s, "hello")
	-- A helper's row ticks each second, with the agent's words after it.
	local ticking = tool_row(s, "h1")
	ticking.status = "in_progress"
	table.insert(s.entries, { kind = "agent", text = "and after it\nmore words" })
	s.status = "working"
	s.since = greed.now()
	s.changed()
	t:wait(60)
	local view = greed.view()
	local buffer = view:buffer()
	assert(string.find(screen(t), "▎", 1, true), "the box is on screen: " .. screen(t))
	local below = (string.find(buffer:text(), "more words", 1, true) or 1) - 1
	assert(below > 0, "words below the row")
	for _, at in { 0, below } do
		view:set_cursor(at)
		screen(t)
		for second = 1, 3 do
			ticking.detail = { `{second}s` }
			s.changed()
			t:wait(400)
			screen(t)
			assert(view:cursor() == at, `{at}: the cursor went to {view:cursor()}`)
		end
	end
	-- Back in the box, it follows the end again.
	view:set_cursor(buffer:len())
	table.insert(s.entries, { kind = "agent", text = "the end" })
	s.status = "idle"
	s.changed()
	t:wait(60)
	assert(view:cursor() == buffer:len(), "following")
	assert(string.find(screen(t), "the end", 1, true), screen(t))
end)

test("alt-up highlights the newest row to act on, enter opens it, typing", function(t)
	local s = start(t)
	send(t, s, "hello")
	local older = tool_row(s, "t1", { "one", "two" })
	local newer = tool_row(s, "t2", { "three", "four" })
	s.changed()
	t:wait(60)
	type_in(t, "h i")
	t:keys("i alt-up")
	assert(highlighted_line() == row_of("t2"), tostring(highlighted_line()))
	t:keys("alt-up")
	assert(highlighted_line() == row_of("t1"), tostring(highlighted_line()))
	t:keys("alt-down")
	assert(highlighted_line() == row_of("t2"), tostring(highlighted_line()))
	t:keys("enter")
	assert(newer.open and not older.open, "enter unfolded the newer one")
	assert(core.style.is_typing(), "still typing")
	assert(draft() == "hi", draft())
	assert(highlighted_line() == row_of("t2"), "it stays highlighted")
	t:keys("tab")
	assert(not newer.open, "tab folds it")
	-- Typing drops the highlight and goes in the box.
	t:keys("!")
	assert(highlighted_line() == nil, "typing drops it")
	assert(draft() == "hi!", draft())
	-- Down past the newest goes back to the box.
	t:keys("alt-up alt-down")
	assert(highlighted_line() == nil, "back in the box")
	assert(greed.view():cursor() == greed.view():buffer():len(), "at the end")
end)

test("esc drops the highlight, and then rejects a question as always", function(t)
	local s = start(t)
	ask(t, s)
	tool_row(s, "t1", { "one", "two" })
	s.changed()
	t:wait(60)
	type_in(t, "")
	t:keys("i alt-up")
	local line = highlighted_line()
	assert(line ~= nil, "a row is highlighted")
	t:keys("esc")
	assert(highlighted_line() == nil, "esc drops it")
	assert(core.style.is_typing(), "still typing")
	assert(greed.view():cursor() == greed.view():buffer():len(), "back in the box")
	assert(s.status == "waiting", "the question still waits")
	t:keys("esc esc")
	assert(answered(t, s) == "Reject", "esc rejects as before")
end)

test("moving off the highlighted row drops the highlight", function(t)
	local s = start(t)
	send(t, s, "hello")
	tool_row(s, "t1", { "one", "two" })
	s.changed()
	t:wait(60)
	t:keys("alt-up")
	assert(highlighted_line() == row_of("t1"), tostring(highlighted_line()))
	greed.view():set_cursor(0)
	t:wait(30)
	assert(highlighted_line() == nil, "moving away drops it")
end)

test("a click on a row opens it, and a click in the box puts the cursor there", function(t)
	local s = start(t)
	send(t, s, "hello")
	local tool = tool_row(s, "t1", { "one", "two" })
	s.changed()
	t:wait(60)
	local function click(text: string)
		local rows = t:draw(70, 16)
		for row, drawn in rows do
			local at = string.find(drawn, text, 1, true)
			if at then
				local col = utf8.len(string.sub(drawn, 1, at - 1)) :: number
				t:mouse("press", col + 1, row - 1)
				t:mouse("release", col + 1, row - 1)
				return
			end
		end
		error(`{text} isn't on screen`)
	end
	click("look at t1")
	assert(tool.open, "the click unfolded it")
	assert(greed.view():buffer():line_of(greed.view():cursor()) == row_of("t1"), "on its row")
	click("look at t1")
	assert(not tool.open, "a click folds it again")
	type_in(t, "h i")
	t:keys("esc")
	greed.view():set_cursor(0)
	click("hi")
	local view = greed.view()
	assert(view:cursor() >= assert(transcript.prompt_start(view:buffer())), "in the box")
end)

test("scrolled up in the history, the view stays where you are and the box stays", function(t)
	local s = start(t)
	for _ = 1, 3 do
		send(t, s, "markdown")
	end
	greed.view():set_cursor(0)
	assert(string.find(screen(t), "ready", 1, true), "the box is still at the bottom")
	prompt(t, s, "hello")
	assert(greed.view():cursor() == 0, "the cursor stayed")
	assert(string.find(screen(t), "Fake in", 1, true), "still at the top: " .. screen(t))
end)

test("a selection in the history isn't taken away by what the agent adds", function(t)
	local s = start(t)
	send(t, s, "hello")
	greed.view():set_selection({ ranges = { { anchor = 0, head = 4 } }, primary = 1 })
	screen(t)
	prompt(t, s, "hello")
	local range = greed.view():selection().ranges[1]
	assert(range.anchor == 0 and range.head == 4, `{range.anchor}-{range.head}`)
end)

test("tool lines are drawn without Markdown's colours, what was said with them", function(t)
	local s = start(t)
	send(t, s, "stars")
	send(t, s, "markdown")
	t:wait(60)
	local buffer = greed.view():buffer()
	local text = buffer:text()
	local function plain_at(needle: string): boolean
		local at = (string.find(text, needle, 1, true) :: number) - 1
		for _, mark in buffer:marks_at(at) do
			if mark.plain then
				return true
			end
		end
		return false
	end
	assert(plain_at("Run python"), "a tool's row")
	assert(not plain_at("Some **bold**"), "the agent's words")
	acp.stop(s)
end)

-- The language the marks over `needle` in the transcript shown ask for.
local function language_at(needle: string): string?
	local buffer = greed.view():buffer()
	local at = string.find(buffer:text(), needle, 1, true)
	assert(at, `{needle} in the transcript`)
	for _, mark in buffer:marks_at(at - 1) do
		if mark.language then
			return mark.language
		end
	end
	return nil
end

test("the command a tool runs is coloured as shell, opened all of it", function(t)
	local s = start(t)
	send(t, s, "stars")
	t:wait(60)
	assert(language_at("python") == "bash", "the command in the row")
	assert(language_at("Run python") == nil, "not the rest of the title")

	send(t, s, "script")
	assert(language_at("echo one") == "bash")
	s.tools.t5.open = true
	s.changed()
	t:wait(60)
	assert(language_at("echo **two**") == "bash", "the script's other lines")
	acp.stop(s)
end)

test("a command the agent says what it's for shows that, opened the command", function(t)
	local s = start(t)
	send(t, s, "describe")
	t:wait_for(function()
		return s.tools.t6 and s.tools.t6.status == "completed"
	end)
	t:wait(60)
	local text = greed.view():buffer():text()
	assert(string.find(text, "✓ Run the tests · 2 lines ▸", 1, true), text)
	assert(not string.find(text, "make test", 1, true), "the command waits until it's opened")
	s.tools.t6.open = true
	s.changed()
	t:wait(60)
	assert(language_at("make test") == "bash", "the command, opened")
	assert(language_at(" tail") == "bash", "all its lines")
	acp.stop(s)
end)

test("an edit's change is coloured as its file's language", function(t)
	local s = start(t)
	send(t, s, "hello")
	local tool = tool_row(s, "e1", { "- local a = 1", "+ local a = 2" })
	tool.kind = "edit"
	tool.locations = { "/src/x.luau" }
	tool.open = true
	s.changed()
	t:wait(60)
	assert(language_at("local a = 1") == "luau")
	assert(language_at("local a = 2") == "luau")
	local other = tool_row(s, "e2", { "+ all: build" })
	other.kind = "edit"
	other.locations = { "/src/Makefile" }
	other.open = true
	s.changed()
	t:wait(60)
	assert(language_at("all: build") == nil, "a file with no extension has none")
	acp.stop(s)
end)

test("shell code in a transcript has run, prompt, agent and copy buttons", function(t)
	local s = start(t)
	send(t, s, "code")
	local buffer = greed.view():buffer()
	local found: { string } = {}
	for _, mark in buffer:decorations("acp-code") do
		table.insert(found, mark.action or "")
	end
	assert(#found == 8, `four buttons on each of two blocks: {table.concat(found, " ")}`)
	-- Run runs it in the project's shell, in the agent's folder.
	local text = buffer:text()
	local fence = string.find(text, "```sh", 1, true)
	assert(fence, "a sh block")
	greed.view():set_cursor(fence - 1)
	-- Enter on the fence offers its buttons to pick from.
	t:keys("esc enter")
	local offered = table.concat(t:floats(), "\n")
	assert(string.find(offered, "▶ run", 1, true), offered)
	t:keys("esc")
	local chat = greed.view()
	chat:set_cursor(fence - 1)
	t:run("agent-code-run")
	local shell = require("@shell")
	local sh = assert(shell.list()[1], "a shell")
	local block = assert(sh.blocks[#sh.blocks])
	t:wait_for(function()
		return block.status ~= "running"
	end)
	assert(
		block.command == "echo from the chat" and block.output == "from the chat\n",
		block.output
	)
	assert(block.cwd == s.cwd, "where the agent works")
	-- What came of it goes with the next message, once.
	t:wait_for(function()
		return s.ran ~= nil
	end)
	local report = s.ran[1]
	assert(string.find(report, "<shell-run>", 1, true), report)
	assert(string.find(report, "echo from the chat", 1, true), report)
	assert(string.find(report, "and it succeeded", 1, true), report)
	assert(string.find(report, "from the chat\n", 1, true), report)
	local fresh = session.fresh_context(s, nil)
	assert(fresh and string.find(fresh, report, 1, true), fresh)
	assert(s.ran == nil and session.fresh_context(s, nil) == nil, "only once")
	-- Prompt puts it at the shell's prompt in a float; run from there, it
	-- goes with the next message too.
	chat:focus()
	t:run("agent-code-prompt")
	t:wait_for(function()
		return greed.view():buffer() == sh.buffer
	end)
	assert(
		greed.view() ~= greed.tab.current().panes[1],
		"in a float, the transcript left as it was"
	)
	assert(greed.tab.current().panes[1]:buffer() == buffer)
	local count = #sh.blocks
	t:keys("enter")
	t:wait_for(function()
		return s.ran ~= nil
	end)
	assert(
		#sh.blocks == count + 1 and string.find(s.ran[1], "echo from the chat", 1, true),
		s.ran[1]
	)
	s.ran = nil
	greed.view():close()
	-- Agent runs it asks the agent to, as a message of yours.
	chat:focus()
	chat:set_cursor(fence - 1)
	t:run("agent-code-ask")
	t:wait_for(function()
		for _, entry in s.entries do
			if entry.kind == "user" and string.find(entry.text, "Run this for me", 1, true) then
				return string.find(entry.text, "echo from the chat", 1, true) ~= nil
			end
		end
		return false
	end)
	-- A console block's commands are its lines after `$ `; a risky one asks.
	local console = string.find(text, "```console", 1, true)
	assert(console, "a console block")
	greed.view():set_cursor(console - 1)
	t:run("agent-code-copy")
	local copied = greed.clipboard.get()
	assert(copied and copied[1] == "kill 999999", copied and copied[1])
	local before = #sh.blocks
	greed.spawn(function()
		greed.run("agent-code-run")
	end)
	t:keys("n")
	assert(#sh.blocks == before, "n leaves it be")
	assert(acp.code.risky("ls\nsudo rm -rf x") and not acp.code.risky("echo kill"))
	assert(acp.code.risky("cd x && rm -rf y") and acp.code.risky("git push -f"))
	assert(acp.code.risky("git push origin fix-foo") == "sends commits to a remote")
	assert(not acp.code.risky("git status && ls"))
end)

-- A 1 by 1 pixel PNG.
local PIXEL = assert(
	greed.base64.decode(
		"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
	)
)

-- What the agent said last in `s`.
local function last_said(s: any): string
	for i = #s.entries, 1, -1 do
		if s.entries[i].kind == "agent" then
			return s.entries[i].text
		end
	end
	return ""
end

test("a file dropped on a transcript goes with the next message, and stays where it is", function(t)
	local s = start(t)
	local dir = t:tempdir({ ["my notes.zip"] = "PK", ["shot.png"] = PIXEL })
	core.paste.arrived(`{dir}/my\\ notes.zip `)
	assert(s.attached and #s.attached == 1, "attached")
	t:wait(30)
	assert(string.find(greed.view():buffer():text(), "📎 my notes.zip · 2 B", 1, true), "shown")
	t:run("agent-drop-images")
	assert(s.attached == nil and greed.fs.stat(`{dir}/my notes.zip`), "dropped, not deleted")
	t:run("agent-attach", { `{dir}/my notes.zip` })
	t:run("agent-attach", { `{dir}/shot.png` })
	assert(s.attached[2].width == 1, "an image goes as one")
	core.paste.arrived("/not/there.zip ")
	assert(#s.attached == 2, "other text is pasted")
end)

test("an image pasted in a transcript goes with the next message", function(t)
	local s = start(t)
	t:clipboard_image(nil)
	t:run("paste-image")
	assert(table.find(t:messages(), "there's no image on the clipboard"), "says when there's none")
	t:clipboard_image(PIXEL)
	t:run("paste-image")
	assert(s.attached and #s.attached == 1, "attached")
	t:wait(30)
	assert(
		string.find(greed.view():buffer():text(), "🖼 image 1 · 1×1", 1, true),
		"its chip in the box"
	)
	local buffer = greed.view():buffer()
	local chip = buffer:decorations("acp-choices")[1]
	assert(chip and chip.style == "ui.chip", "drawn as a chip")
	assert(
		string.sub(buffer:text(), chip.from + 1, chip.to) == "🖼 image 1 · 1×1",
		"over its text"
	)
	-- An agent that can't see images gets the file's path instead.
	send(t, s, "pictures")
	assert(last_said(s) == "image no, file yes", last_said(s))
	assert(s.attached == nil, "sent with the message")
	-- Before the agent's answer and the turn's end.
	local user = s.entries[#s.entries - 2]
	assert(user.kind == "user" and string.find(user.text, "🖼 image 1", 1, true), user.text)
	-- One that sees them gets the image too.
	local sees = assert(acp.start({
		name = "seeing",
		title = "Seeing",
		commands = { { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh`, "images" } },
	}, t:tempdir()))
	t:wait_for(function()
		return sees.status == "idle"
	end)
	assert(sees.sees_images, "it said it takes images")
	acp.show(sees)
	t:run("paste-image")
	t:run("agent-drop-images")
	assert(sees.attached == nil, "alt-x drops them")
	t:run("paste-image")
	send(t, sees, "pictures")
	assert(last_said(sees) == "image yes, file yes", last_said(sees))
end)

test("Greed's own agent gets pasted images when its model sees them", function(t)
	local got: any = nil
	models.turn = function(_role, request, on_text)
		got = request.said[#request.said]
		on_text("Seen.")
		return { text = "Seen.", calls = {}, stop = "done", tokens = 10 }, nil
	end
	local s = assert(
		acp.start({ name = "greed", title = "Greed", commands = {}, native = true }, t:tempdir())
	)
	acp.show(s)
	t:clipboard_image(PIXEL)
	local function ask()
		got = nil
		t:run("paste-image")
		greed.spawn(function()
			acp.prompt(s, "what's this?")
		end)
		t:wait_for(function()
			return got ~= nil and s.status == "idle"
		end)
	end
	models.sees_images = function()
		return true
	end
	ask()
	assert(got.images and #got.images == 1, "the image's file goes with it")
	assert(greed.fs.read_bytes(got.images[1]) == PIXEL, "and holds the image")
	assert(not string.find(got.text, "can't see images", 1, true), got.text)
	-- A model that doesn't see them gets the file's path, and that it can't.
	models.sees_images = function()
		return false
	end
	ask()
	assert(got.images == nil, "no image")
	assert(string.find(got.text, "You can't see images", 1, true), got.text)
end)

-- The transcript above the box.
local function history(): string
	local buffer = greed.view():buffer()
	local text = buffer:text()
	return string.sub(text, 1, (transcript.prompt_start(buffer) or #text + 1) - 1)
end

-- Presses `keys`, the last of which edits above the box and is refused.
local function refused(t: test.TestContext, keys: string)
	local err: unknown = nil
	local ok = xpcall(function()
		t:keys(keys)
	end, function(e)
		err = e
	end)
	assert(not ok and string.find(tostring(err), "read-only", 1, true), tostring(err))
end

test("typing above the box, in normal mode or typing, writes in the box", function(t)
	local s = start(t)
	send(t, s, "hello")
	local before = history()
	local view = greed.view()
	view:set_cursor(0)
	t:keys("i h i esc")
	assert(history() == before, history())
	assert(draft() == "hi", draft())
	-- Normal mode's keys still move and select up there.
	view:set_cursor(0)
	t:keys("w")
	assert(view:cursor() < #before, "moved in the transcript")
	t:keys("a !")
	assert(draft() == "hi!", draft())
	-- Moved up while typing, the next key types in the box too.
	view:set_cursor(0)
	t:keys("?")
	t:keys("esc")
	assert(history() == before, history())
	assert(draft() == "hi!?", draft())
end)

test("in Vim's style typing above the box writes in the box", function(t)
	greed.option.set("editing-style", "vim")
	local s = start(t)
	send(t, s, "hello")
	local before = history()
	local view = greed.view()
	view:set_cursor(0)
	t:keys("i o k esc")
	assert(history() == before, history())
	assert(draft() == "ok", draft())
	view:set_cursor(0)
	t:keys("A !")
	t:keys("esc")
	assert(draft() == "ok!", draft())
	greed.option.set("editing-style", "helix")
end)

test("deleting and pasting above the box leave the transcript as it was", function(t)
	local s = start(t)
	send(t, s, "hello")
	local before = history()
	local view = greed.view()
	view:set_selection({ ranges = { { anchor = 0, head = 4 } }, primary = 1 })
	refused(t, "d")
	assert(history() == before, history())
	refused(t, "x d")
	assert(history() == before, history())
	-- Backspace at the start of the box does nothing: it doesn't join it
	-- to its top.
	view:set_cursor(view:buffer():len())
	t:keys("i backspace esc")
	assert(history() == before, history())
	-- A paste goes in the box.
	greed.clipboard.set("pasted")
	view:set_cursor(0)
	t:keys("p")
	assert(history() == before, history())
	assert(draft() == "pasted", draft())
	view:set_cursor(0)
	require("@core").paste.paste(view, "!")
	assert(history() == before, history())
	assert(draft() == "pasted!", draft())
	-- Undo takes back what you put in the box, never the transcript.
	t:run("undo")
	t:run("undo")
	assert(history() == before, history())
end)

test("a selection in the transcript copies", function(t)
	local s = start(t)
	send(t, s, "hello")
	local text = history()
	local at = string.find(text, "Hello there", 1, true) :: number
	local view = greed.view()
	view:set_selection({ ranges = { { anchor = at - 1, head = at + 10 } }, primary = 1 })
	t:keys("y")
	local copied = greed.clipboard.get()
	assert(copied and copied[1] == "Hello there", tostring(copied and copied[1]))
	-- And in the vscode style.
	greed.option.set("editing-style", "vscode")
	view:set_selection({ ranges = { { anchor = at - 1, head = at + 4 } }, primary = 1 })
	t:keys("ctrl-c")
	copied = greed.clipboard.get()
	assert(copied and copied[1] == "Hello", tostring(copied and copied[1]))
	greed.option.set("editing-style", "helix")
end)

test("with the cursor above the box a question's keys still answer", function(t)
	local s = start(t)
	ask(t, s)
	greed.view():set_cursor(0)
	t:keys("n")
	assert(answered(t, s) == "Reject", greed.view():buffer():text())
	ask(t, s)
	greed.view():set_cursor(0)
	t:keys("enter")
	assert(answered(t, s) == "Allow once", greed.view():buffer():text())
end)

test("in the vscode style a key typed above the box types in it", function(t)
	local s = start(t)
	send(t, s, "hello")
	local before = history()
	greed.option.set("editing-style", "vscode")
	local view = greed.view()
	view:set_selection({ ranges = { { anchor = 0, head = 4 } }, primary = 1 })
	t:keys("o k")
	assert(history() == before, history())
	assert(draft() == "ok", draft())
	view:set_cursor(0)
	refused(t, "delete")
	assert(history() == before, history())
	greed.option.set("editing-style", "helix")
end)

test("a long transcript drawn by its tick and an update at once keeps one box", function(t)
	local s = start(t)
	local buffer = greed.view():buffer()
	-- Long enough that drawing it takes more than a task's time slice.
	for n = 1, 3000 do
		table.insert(s.entries, {
			kind = "tool",
			tool = {
				id = `c{n}`,
				title = `read file{n}.txt`,
				status = "completed",
				detail = { "3 lines" },
				output = {},
				open = false,
			},
		})
	end
	s.status = "working"
	s.since = greed.now()
	table.insert(s.entries, { kind = "thought", text = "Thinking it over", since = greed.now() })
	s.changed()
	type_in(t, "h i")
	local function check(step: string)
		local text = buffer:text()
		local boxes = #buffer:decorations("acp-prompt")
		assert(boxes == 1, `{step}: {boxes} boxes\n{string.sub(text, -600)}`)
		local _, counters = string.gsub(text, "thinking · ", "")
		assert(counters == 1, `{step}: {counters} counters\n{string.sub(text, -600)}`)
		-- The box's top comes right after the history, and what you typed
		-- right after it.
		local tail = string.match(text, "thinking · [^\n]*\n\n\n(.*)$")
		assert(tail == "hi", `{step}: {string.sub(text, -600)}`)
	end
	-- Each update lands on the second the status ticks on, so the two draw
	-- at once.
	t:wait(1000)
	check("start")
	for round = 1, 5 do
		s.entries[#s.entries].text ..= `\nstep {round}`
		s.changed()
		t:wait(1000)
		check(`round {round}`)
		assert(string.find(buffer:text(), `step {round}\n`, 1, true), `round {round}`)
	end
	s.status = "idle"
	s.changed()
	t:wait(30)
	local text = buffer:text()
	assert(string.find(text, "tokens · Thinking it over", 1, true), string.sub(text, -600))
	assert(string.match(text, "\n\n\nhi$"), string.sub(text, -600))
end)

-- The Markdown marks over the history of the transcript in the main view,
-- as text to compare.
local function history_marks(): string
	local buffer = greed.view():buffer()
	local stop = assert(buffer:decorations("acp-prompt")[1]).from
	local out: { string } = {}
	for _, mark in buffer:decorations("markdown") do
		if mark.from < stop then
			table.insert(
				out,
				`{mark.from}-{mark.to} {mark.style} {mark.text or ""} {mark.conceal} {buffer:slice(
					mark.from,
					mark.to
				)}`
			)
		end
	end
	table.sort(out)
	return table.concat(out, "\n")
end

test("an answer streamed in pieces looks as the same answer drawn at once", function(t)
	local s = start(t)
	local snippets = {
		"It speaks the protocol:\n\n- **TUI**: draws frames as cells.\n- **GUI** (`greed --gui`): draws on the GPU.\n\nDone.",
		"# Heading\n\nSome `code` and **bold** here.\n\n## Next\n\n1. one\n2. **two**",
		"Text then a list:\n- a *b* c\n- `d` e\n\n> quoted **x**\n\n```sh\necho **x**\n```",
	}
	for n, text in snippets do
		-- Drawn at once, in a transcript of its own.
		table.insert(s.entries, { kind = "agent", text = text })
		local old = greed.view():buffer()
		greed.view():show(greed.create_buffer("scratch", ""))
		old:close()
		acp.show(s)
		local panel = greed.view()
		local buffer = panel:buffer()
		panel:close()
		greed.view():show(buffer)
		t:wait(30)
		local fresh = history_marks()
		if n == 1 then
			-- An indented list's first item has its bullet, after the bar.
			greed.view():set_cursor(greed.view():buffer():len())
			local drawn = screen(t, 70)
			assert(string.find(drawn, "  • TUI: draws frames as cells.\n", 1, true), drawn)
		end
		table.remove(s.entries)
		s.changed()
		t:wait(30)
		-- Streamed: in two pieces at each byte, and in pieces of three.
		local splits: { { number } } = {}
		for at = 1, #text - 1 do
			table.insert(splits, { at })
		end
		local threes = {}
		for at = 3, #text - 1, 3 do
			table.insert(threes, at)
		end
		table.insert(splits, threes)
		for _, cuts in splits do
			s.status = "working"
			local entry = { kind = "agent", text = "" }
			table.insert(s.entries, entry)
			for _, cut in cuts do
				entry.text = string.sub(text, 1, cut)
				s.changed()
				t:wait(25)
			end
			entry.text = text
			s.status = "idle"
			s.changed()
			t:wait(25)
			local streamed = history_marks()
			if streamed ~= fresh then
				local a, b = {}, {}
				for _, line in string.split(streamed, "\n") do
					a[line] = true
				end
				for _, line in string.split(fresh, "\n") do
					b[line] = true
				end
				local diff = {}
				for line in a do
					if not b[line] then
						table.insert(diff, "+ " .. line)
					end
				end
				for line in b do
					if not a[line] then
						table.insert(diff, "- " .. line)
					end
				end
				error(`snippet {n} cut at {table.concat(cuts, ",")}:\n{table.concat(diff, "\n")}`)
			end
			table.remove(s.entries)
			s.changed()
			t:wait(25)
		end
	end
	acp.stop(s)
end)

test("a long command running shows under the box as a word, never itself, and fits", function()
	local command =
		"Run cd /home/me/src; find / -maxdepth 6 -name core-plugins -type d 2>/dev/null | grep -v proc | head"
	local s: any = {
		status = "working",
		tool = command,
		tools = { t1 = { title = command, kind = "execute", status = "in_progress" } },
		modes = {},
		models = {},
		since = greed.now() - 5000,
		tokens = 1500,
		window = 200000,
	}
	for _, cells in { 30, 100 } do
		local line = "▎ "
		for _, piece in transcript.bottom(s, cells) do
			line ..= piece.text
		end
		assert(core.text.width(line) <= cells, `{core.text.width(line)} > {cells}: {line}`)
		assert(string.find(line, "● running · 5s", 1, true), line)
		assert(not string.find(line, "Run cd", 1, true), line)
	end
end)

test("other views drawn with core.ui aren't read as transcripts", function(t)
	t:buffer("|")
	local buffer = greed.create_buffer("test-ui", "", { readonly = true })
	greed.view():show(buffer)
	core.ui.mount(buffer, function()
		return core.ui.column({
			core.ui.line({ { text = "one", value = 1 } }),
			core.ui.line({ { text = "two", value = 2 } }),
		})
	end)
	-- Moving about runs the transcript's handlers, which leave it alone.
	t:keys("j k j")
	assert(transcript.tool_at(buffer, 0) == nil)
	assert(transcript.row_at(buffer, 1) == nil)
end)

test("an image sent while the agent works is queued with the message, and shown so", function(t)
	local s = start(t)
	t:clipboard_image(PIXEL)
	t:run("paste-image")
	s.status = "working"
	t:run("agent-send")
	assert(s.attached == nil, "taken from the box")
	assert(s.queued_images and #s.queued_images == 1, "queued")
	t:wait(30)
	local text = greed.view():buffer():text()
	assert(string.find(text, "  queued · up takes it back\n  🖼 image 1", 1, true), text)
	local words, images = session.take_queued(s)
	assert(words == "" and images and #images == 1, "taken out together")
	s.status = "idle"
end)

test(
	"typing in the box while it works keeps the status animated, never still for a moment",
	function(t)
		local s = start(t)
		greed.option.set("effects", true)
		s.status = "working"
		s.since = greed.now()
		s.changed()
		t:wait(50)
		-- Typed in the box, looked at before the next frame of the animation.
		local buffer = greed.view():buffer()
		buffer:edit(function(e)
			e:insert(buffer:len(), "h")
		end)
		-- A still status starts with a dot; an animated one with the spinner.
		assert(not string.find(bottom(), "^╰─ ●"), bottom())
		s.status = "idle"
		greed.option.set("effects", false)
	end
)

test("up in the box brings back what you sent, down goes forward again", function(t)
	local s = start(t)
	send(t, s, "hello")
	send(t, s, "usage")
	local view = greed.view()
	view:set_cursor(view:buffer():len())
	t:keys("i up")
	assert(draft() == "usage", draft())
	t:keys("up")
	assert(draft() == "hello", draft())
	t:keys("up")
	assert(draft() == "hello", "nothing older: " .. draft())
	t:keys("down")
	assert(draft() == "usage", draft())
	t:keys("down")
	assert(draft() == "", "back to what was typed: " .. draft())
	-- What's typed narrows it to the messages starting with it.
	t:keys("h up")
	assert(draft() == "hello", draft())
end)

test("a short transcript sits at the bottom of its view, the box on the edge", function(t)
	start(t)
	local rows = t:draw(70, 16)
	table.remove(rows)
	assert(rows[1] == "", "empty above: " .. table.concat(rows, "\n"))
	assert(string.find(rows[#rows], "^ ▎ Small · ready"), table.concat(rows, "\n"))
end)

test("a question shows the whole of what the call would do while it waits", function(t)
	local s = start(t)
	local chosen: string? = nil
	greed.spawn(function()
		chosen = session.ask(
			s,
			"chat_send #ops",
			"execute",
			session.ONCE,
			nil,
			true,
			nil,
			nil,
			"To ops\n\n> deploying now\n> back in five"
		)
	end)
	t:wait(30)
	local drawn = screen(t, 80)
	assert(string.find(drawn, "? Allow chat_send #ops?", 1, true), drawn)
	assert(string.find(drawn, "\n     To ops", 1, true), drawn)
	assert(string.find(drawn, "\n     > deploying now", 1, true), drawn)
	assert(string.find(drawn, "\n     > back in five", 1, true), drawn)
	acp.choose(s, "no")
	t:wait_for(function()
		return chosen ~= nil
	end)
	t:wait(30)
	assert(not string.find(screen(t, 80), "deploying now", 1, true), "gone once answered")
end)

test("an image sent alone while the agent asks waits, and leaves the question be", function(t)
	local s = start(t)
	ask(t, s)
	-- A 1x1 PNG, as a phone might send on its own.
	local png = greed.base64.decode(
		"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
	) :: string
	assert(acp.attach(s, png))
	assert(acp.send(s, "") == nil)
	t:wait(30)
	assert(s.status == "waiting", s.status)
	assert(s.queued_images and #s.queued_images == 1, "the image waits its turn")
	acp.close(s)
end)

test("a ui block in an answer is live, and keeps what you picked as more streams in", function(t)
	local s = start(t)
	local entry =
		{ kind = "agent", text = "Here you go:\n\n```ui\nstate({ on = false })\nreturn {\n" }
	table.insert(s.entries, entry)
	s.changed()
	t:wait(30)
	local drawn = screen(t, 70)
	assert(string.find(drawn, "writing an interface, 3 lines", 1, true), drawn)
	entry.text ..= [[
	Toggle({ bind = "on", label = "Verbose" }),
	Value({ label = "now", of = if state.on then "on" else "off" }),
}
```
]]
	s.changed()
	t:wait(30)
	drawn = screen(t, 70)
	assert(string.find(drawn, "☐ Verbose", 1, true), drawn)
	assert(not string.find(drawn, "Toggle(", 1, true), "the block's text isn't shown: " .. drawn)
	local view = greed.view()
	local at = assert((string.find(view:buffer():text(), "Verbose", 1, true)))
	view:set_selection({ ranges = { { anchor = at - 1, head = at - 1 } }, primary = 1 })
	t:keys("enter")
	t:wait(50)
	assert(string.find(screen(t, 70), "☑ Verbose", 1, true), screen(t, 70))
	entry.text ..= "\nThat's it."
	s.changed()
	t:wait(50)
	drawn = screen(t, 70)
	assert(string.find(drawn, "☑ Verbose", 1, true), drawn)
	assert(string.find(drawn, "now: on", 1, true), drawn)
	assert(string.find(drawn, "That's it.", 1, true), drawn)
end)

test("enter on a field's label in an answer asks for the field, not a question", function(t)
	local s = start(t)
	table.insert(s.entries, {
		kind = "agent",
		text = '```ui\nstate({ q = "" })\nreturn { Field({ bind = "q", label = "Search" }), Value({ label = "got", of = state.q }) }\n```\n',
	})
	s.changed()
	t:wait(30)
	local view = greed.view()
	local at = assert((string.find(view:buffer():text(), "Search", 1, true)))
	view:set_selection({ ranges = { { anchor = at - 1, head = at - 1 } }, primary = 1 })
	t:keys("enter")
	t:keys("l a m p enter")
	t:wait(50)
	assert(string.find(screen(t, 70), "got: lamp", 1, true), screen(t, 70))
end)

test(
	"a question about a command full of quotes and percent signs shows, in auto mode too",
	function(t)
		local s = start(t)
		s.auto = true
		local command =
			[[ps -eo pid,pcpu,args | awk 'NR>1{printf "%s,%s,\"%s\"\n",$1,$2,$3 > "procs.csv"}']]
		greed.spawn(function()
			session.ask(s, `Run {command}`, "execute", session.ONCE, nil, nil, command)
		end)
		t:wait(100)
		local drawn = screen(t, 80)
		assert(string.find(drawn, "waiting for you", 1, true), drawn)
		acp.choose(s, "no")
		t:wait(30)
	end
)

test("a long memory to keep is there in full, over a row that fits its choices", function(t)
	local s = start(t)
	local memory = string.rep("use jj, not git, ", 15) .. "always"
	local options = {
		{ id = "once", name = "Remember", kind = "allow_once" },
		{ id = "no", name = "Don't", kind = "reject_once" },
	}
	local chosen: string? = nil
	greed.spawn(function()
		chosen = session.ask(
			s,
			`Remember for this project: {memory}`,
			"edit",
			options,
			nil,
			true,
			nil,
			nil,
			"Why: you said so\nIt goes in ~/memory.md",
			true
		)
	end)
	t:wait(30)
	local drawn = screen(t, 80)
	assert(string.find(drawn, "always", 1, true), drawn)
	assert(string.find(drawn, "[y] Remember  [n] Don't", 1, true), drawn)
	acp.choose(s, "no")
	t:wait_for(function()
		return chosen ~= nil
	end)
	t:wait(30)
	assert(string.find(screen(t, 80), ": Don't", 1, true), "what you said is kept")
end)

-- Asks `s` something with an "always" choice, from the editor's side.
local function ask_always(
	t: test.TestContext,
	s: any
): { chosen: string?, note: string?, done: boolean }
	local result: { chosen: string?, note: string?, done: boolean } = { done = false }
	local options = {
		{ id = "once", name = "Allow once", kind = "allow_once" },
		{ id = "always", name = "Allow always", kind = "allow_always" },
		{ id = "no", name = "Reject", kind = "reject_once" },
	}
	greed.spawn(function()
		result.chosen, result.note = session.ask(s, "Run cargo test", "execute", options, nil, true)
		result.done = true
	end)
	t:wait(30)
	local drawn = screen(t, 90)
	assert(string.find(drawn, "[a] Allow always", 1, true), drawn)
	return result
end

test("allow always by key takes a second press, and esc takes the first back", function(t)
	local s = start(t)
	local result = ask_always(t, s)
	t:keys("a")
	t:wait(30)
	assert(not result.done, "one a doesn't answer")
	assert(string.find(screen(t, 90), "a or enter again", 1, true), screen(t, 90))
	assert(string.find(bottom(), "allows always · esc takes it back", 1, true), bottom())
	t:keys("esc")
	t:wait(30)
	assert(not result.done, "esc took the first press back rather than rejecting")
	assert(not string.find(screen(t, 90), "a or enter again", 1, true), screen(t, 90))
	t:keys("a enter")
	t:wait_for(function()
		return result.done
	end)
	assert(result.chosen == "always", tostring(result.chosen))
end)

test("y answers at once while always waits for its second press", function(t)
	local s = start(t)
	local result = ask_always(t, s)
	t:keys("a y")
	t:wait_for(function()
		return result.done
	end)
	assert(result.chosen == "once", tostring(result.chosen))
end)

test("what was in the box before a question stays out of its rejection", function(t)
	local s = start(t)
	type_in(t, "h e l l o")
	local result = ask_always(t, s)
	assert(string.find(bottom(), "esc rejects", 1, true), bottom())
	assert(not string.find(bottom(), "with your message", 1, true), bottom())
	t:keys("esc")
	t:wait_for(function()
		return result.done
	end)
	assert(result.chosen == "no", tostring(result.chosen))
	assert(result.note == nil, tostring(result.note))
	assert(draft() == "hello", draft())
end)

test("sending a message written before a question doesn't reject it", function(t)
	local s = start(t)
	type_in(t, "h e l l o")
	local result = ask_always(t, s)
	t:keys("alt-enter")
	t:wait(50)
	assert(not result.done, "the question still waits")
	assert(session.queued_by_you(s), "the message waits its turn")
	acp.choose(s, "no")
	t:wait_for(function()
		return result.done
	end)
end)

test("what you write once a question came goes with its rejection", function(t)
	local s = start(t)
	type_in(t, "h i")
	local result = ask_always(t, s)
	type_in(t, "space t h e r e")
	assert(string.find(bottom(), "esc rejects with your message", 1, true), bottom())
	t:keys("esc")
	t:wait_for(function()
		return result.done
	end)
	assert(result.chosen == "no", tostring(result.chosen))
	assert(result.note == "hi there", tostring(result.note))
end)
