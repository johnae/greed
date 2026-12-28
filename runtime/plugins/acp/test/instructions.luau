local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local models: any = require("@models")

local instructions = acp.instructions

local function has(text: string, part: string): boolean
	return string.find(text, part, 1, true) ~= nil
end

test("@path takes in a file where it stands, from the including file's folder", function(t)
	local dir = t:tempdir({
		["AGENTS.md"] = "Top.\n@docs/voice.md\nSee @rules.md, please.\n",
		["docs/voice.md"] = "Write loosely.\n@../deep.md",
		["deep.md"] = "Deep.",
		["rules.md"] = "No dashes",
	})
	local read = assert(instructions.read(`{dir}/AGENTS.md`))
	assert(has(read.text, "Top.\nWrite loosely.\nDeep.\n"), read.text)
	assert(
		has(read.text, "See No dashes, please."),
		"a full stop or comma stays outside the path: " .. read.text
	)
	assert(#read.files == 4 and read.files[1] == `{dir}/AGENTS.md`, table.concat(read.files, " "))
	assert(read.files[3] == `{dir}/deep.md`, "relative to the file that names it")
end)

test("@ that isn't a file, in code or already taken in stays as written", function(t)
	local dir = t:tempdir({
		["AGENTS.md"] = table.concat({
			"Ask @maria or mail me@example.com.",
			"Not `@code.md` in backticks.",
			"```",
			"@code.md",
			"```",
			"Missing: @nowhere/at-all.md",
			"Twice: @code.md and @code.md",
			"Loop: @loop.md",
		}, "\n"),
		["code.md"] = "CODE",
		["loop.md"] = "LOOP @AGENTS.md",
	})
	local text = assert(instructions.read(`{dir}/AGENTS.md`)).text
	assert(has(text, "Ask @maria or mail me@example.com."), text)
	assert(has(text, "Not `@code.md` in backticks."), text)
	assert(has(text, "```\n@code.md\n```"), "fenced code is left alone: " .. text)
	assert(has(text, "Missing: @nowhere/at-all.md"), text)
	assert(has(text, "Twice: CODE and @code.md"), "taken in once: " .. text)
	assert(has(text, "Loop: LOOP @AGENTS.md"), "no loop: " .. text)
end)

test("files go only so deep, and all of them stay within the size", function(t)
	local files: { [string]: string } = {}
	for i = 1, instructions.DEPTH + 2 do
		files[`{i}.md`] = `level {i} @{i + 1}.md`
	end
	local dir = t:tempdir(files)
	local text = assert(instructions.read(`{dir}/1.md`)).text
	assert(
		has(text, `level {instructions.DEPTH}`) and not has(text, `level {instructions.DEPTH + 1}`),
		text
	)
	local big =
		t:tempdir({ ["a.md"] = string.rep("a", 100) .. " @b.md", ["b.md"] = string.rep("b", 100) })
	local cut = assert(instructions.read(`{big}/a.md`, { left = 150 })).text
	assert(#cut <= 150 + #" @b.md" and has(cut, "bbb"), `{#cut}: {cut}`)
	assert(instructions.read(`{big}/none.md`) == nil)
end)

test("Greed's agent follows your AGENTS.md and the project's, and says which files", function(t)
	local config = assert(greed.fs.dirs().config)
	local style = t:tempdir({ ["voice.md"] = "Say hej." })
	greed.fs.write(`{config}/AGENTS.md`, `Mine.\n@{style}/voice.md\n`)
	local asked: { any } = {}
	models.check = function(): string?
		return nil
	end
	models.turn = function(_role, request, on_text): any
		table.insert(asked, table.clone(request))
		on_text("ok")
		return { text = "ok", calls = {}, stop = "done" }
	end
	local dir = t:tempdir({ ["AGENTS.md"] = "Project rules." })
	local s =
		assert(acp.start({ name = "greed", title = "Greed", commands = {}, native = true }, dir))
	for _ = 1, 2 do
		greed.spawn(function()
			acp.prompt(s, "hi")
		end)
		t:wait(10)
	end
	greed.fs.remove(`{config}/AGENTS.md`)
	local system = asked[1].system
	local mine, voice, project =
		string.find(system, "Mine.", 1, true),
		string.find(system, "Say hej.", 1, true),
		string.find(system, "Project rules.", 1, true)
	assert(mine and voice and project and mine < voice and voice < project, system)
	local notes = {}
	for _, entry in s.entries do
		if entry.kind == "note" then
			table.insert(notes, entry.text or "")
		end
	end
	assert(#notes == 1, "said once a session: " .. table.concat(notes, " | "))
	assert(has(notes[1], `{config}/AGENTS.md, {style}/voice.md, AGENTS.md`), notes[1])
	acp.close(s)
end)

test("a project's instructions take in only files in the project", function(t)
	local dir = t:tempdir({
		["away/key"] = "SECRET",
		["p/AGENTS.md"] = "@rules.md\n@../away/key\n@~/away/key\n@linked/key\n@docs/more.md",
		["p/rules.md"] = "Rules.",
		["p/docs/more.md"] = "More. @../../away/key",
		["q/README.md"] = "",
	})
	local function link(to: string, at: string)
		local ran = assert(greed.process.run({ "ln", "-s", to, `{dir}/{at}` }))
		assert(ran.code == 0, ran.stderr)
	end
	link(`{dir}/away`, "p/linked")
	link(`{dir}/away/key`, "q/AGENTS.md")
	local read = assert(instructions.of(`{dir}/p`))
	assert(not has(read.text, "SECRET"), read.text)
	assert(has(read.text, "Rules.\n@../away/key\n"), "left as it's written: " .. read.text)
	assert(has(read.text, "More. @../../away/key"), read.text)
	for _, file in read.files do
		assert(not has(file, "away/key"), "nor said to be followed: " .. file)
	end
	local other = instructions.of(`{dir}/q`)
	assert(other == nil or not has(other.text, "SECRET"), "nor when the file itself is a link")
end)
