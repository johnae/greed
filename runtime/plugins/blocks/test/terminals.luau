local test = require("@greed/test")
local greed = require("@greed")

local function text(): string
	return greed.view():buffer():text()
end

-- What the terminal blocks of the focused buffer show under them, and the
-- buttons on their fences.
local function shown(): string
	local out = {}
	for _, mark in greed.view():buffer():decorations("blocks.terminals") do
		local lines = mark.lines
		if lines then
			for _, line in lines do
				if type(line) == "string" then
					table.insert(out, line)
				else
					local parts = {}
					for _, piece in line do
						table.insert(parts, piece.text)
					end
					table.insert(out, table.concat(parts))
				end
			end
		end
	end
	return table.concat(out, "\n")
end

local function buttons(): { string }
	local out = {}
	for _, mark in greed.view():buffer():decorations("blocks.terminals") do
		if mark.text then
			table.insert(out, mark.text)
		end
	end
	return out
end

local function showing(pattern: string): () -> boolean
	return function()
		return string.find(shown(), pattern) ~= nil
	end
end

-- A Markdown page whose blocks run, with the cursor on `fence`.
local function page(t: test.TestContext, body: string, fence: string)
	greed.option.set("terminal-shell", "sh")
	t:buffer("---\ngreed: run\n---\n\n" .. body .. "|")
	local buffer = greed.view():buffer()
	buffer:set_language("markdown")
	-- An edit draws the buttons.
	t:keys("i space backspace esc")
	greed.view():set_cursor(assert((string.find(text(), fence, 1, true))))
end

test("a terminal block runs under it, typing a line each press, then you type", function(t)
	page(t, "```terminal\necho one\necho two\n```\n", "```terminal")
	assert(table.find(buttons(), "▶ start"), table.concat(buttons(), "|"))
	t:run("block-run")
	t:wait_for(function()
		return table.find(buttons(), "▶ echo one") ~= nil
	end)
	assert(table.find(buttons(), "■ stop") and table.find(buttons(), "⤓ keep"))
	t:run("block-run")
	t:wait_for(showing("\n│ one\n"))
	t:run("block-run")
	t:wait_for(showing("\n│ two\n"))
	assert(not string.find(text(), "\none\n", 1, true), "what it printed isn't in the file")
	-- Its lines all typed, pressing it types into it.
	t:run("block-run")
	assert(greed.mode.get() == "terminal-block", greed.mode.get())
	t:keys("e c h o space t h r e e enter")
	t:wait_for(showing("\n│ three\n"))
	assert(string.find(shown(), "ctrl-\\ stops", 1, true), shown())
	t:keys("ctrl-\\")
	assert(greed.mode.get() ~= "terminal-block", "ctrl-\\ stops typing into it")
	assert(not string.find(text(), "three", 1, true), "nothing typed into the file")
	-- Keeping saves what it shows as the block's result.
	t:run("block-terminal-keep")
	local saved = text()
	assert(string.find(saved, "```\n\n```result\n", 1, true), saved)
	assert(
		string.find(saved, "\none\n", 1, true) and string.find(saved, "\nthree\n", 1, true),
		saved
	)
	t:run("block-stop")
	t:wait_for(showing("exited"))
	assert(table.find(buttons(), "▶ start again"), table.concat(buttons(), "|"))
	-- Stopped, stopping again takes it away.
	assert(table.find(buttons(), "✕ close"), table.concat(buttons(), "|"))
	t:run("block-stop")
	assert(shown() == "", shown())
	assert(table.find(buttons(), "▶ start"), table.concat(buttons(), "|"))
end)

test("an empty terminal block types into it right away", function(t)
	page(t, "```terminal rows=4\n```\n", "```terminal")
	t:run("block-run")
	assert(greed.mode.get() == "terminal-block", greed.mode.get())
	t:keys("e c h o space h i enter")
	t:wait_for(showing("\n│ hi\n"))
	-- Four rows and the line saying what to do.
	local _, breaks = string.gsub(shown(), "\n", "")
	assert(breaks == 4, shown())
	t:keys("ctrl-\\")
end)

test("shell= picks a terminal block's shell", function(t)
	page(t, '```terminal shell="env PS1=picked> sh"\n```\n', "```terminal")
	t:run("block-run")
	t:wait_for(showing("│ picked> "))
	t:keys("ctrl-\\")
end)

test("run=terminal terminal=NAME types a block into the terminal block named so", function(t)
	page(
		t,
		"```bash run=terminal terminal=demo\necho sent\n```\n\n```terminal id=demo\n```\n",
		"```bash"
	)
	t:run("block-run")
	t:wait_for(showing("\n│ sent\n"))
	assert(greed.mode.get() ~= "terminal-block", "sending doesn't type into it")
end)

test("a terminal block's terminal ends when the block goes", function(t)
	page(t, "```terminal\n```\n\nafter\n", "```terminal")
	t:run("block-run")
	t:keys("ctrl-\\")
	t:wait_for(showing("│"))
	local buffer = greed.view():buffer()
	local from = assert((string.find(text(), "```terminal", 1, true)))
	local to = assert((string.find(text(), "after", 1, true)))
	buffer:edit(function(e)
		e:delete(from - 1, to - 1)
	end)
	t:wait(60)
	assert(shown() == "", shown())
end)

test("a terminal block is as wide as its pane, and keeps to it as that changes", function(t)
	page(t, "```terminal rows=4\nstty size\nstty size\n```\n", "```terminal")
	t:screen(70, 24)
	t:run("block-run")
	t:run("block-run")
	local _, wide = greed.view():size()
	t:wait_for(showing(`\n│ 4 {(wide :: number) - 2}\n`))
	t:screen(50, 24)
	local _, narrow = greed.view():size()
	assert((narrow :: number) < (wide :: number), "a narrower pane")
	t:run("block-run")
	t:wait_for(showing(`\n│ 4 {(narrow :: number) - 2}\n`))
end)

test("cols= sets a terminal block's width, as far as the pane has room", function(t)
	page(t, "```terminal rows=3 cols=30\nstty size\n```\n", "```terminal")
	t:screen(80, 24)
	t:run("block-run")
	t:run("block-run")
	t:wait_for(showing("\n│ 3 30\n"))
	assert(not string.find(shown(), "columns fit", 1, true), shown())
	-- Narrower than it asks, it fits the pane, and says so.
	t:screen(26, 24)
	t:wait_for(showing("of its 30 columns fit here"))
end)
