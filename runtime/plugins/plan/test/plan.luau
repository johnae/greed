local test = require("@greed/test")
local greed = require("@greed")
local agent = require("@agent")
local plan = require("@plan")

-- A fresh project with a file open, its notes in `.greed/notes`.
local function project(t: any): string
	local dir = t:tempdir({ [".git/HEAD"] = "ref: refs/heads/main\n", ["a.txt"] = "a\n" })
	greed.option.set("notes-project-folder", `{dir}/.greed/notes`)
	greed.open(`{dir}/a.txt`)
	return dir
end

local function tool(name: string, args: { [string]: any }?): any
	for _, found in agent.tools() do
		if found.name == name then
			return found.run(args or {}, agent.caller())
		end
	end
	error(`no tool {name}`)
end

test("an agent writes the plan and reads back what you changed", function(t)
	local dir = project(t)
	local first = tool("plan_read")
	assert(first.text == "", first.text)
	local wrote =
		tool("plan_write", { text = "- [ ] parse\n- [ ] print\n", version = first.version })
	assert(wrote.written == true, "written")
	assert(wrote.version == tool("plan_read").version, "with the version to give next")
	assert(
		greed.fs.read(`{dir}/.greed/notes/plan.md`) == "# Plan\n\n- [ ] parse\n- [ ] print\n",
		"with a heading"
	)
	-- You tick the first step in the editor.
	t:run("plan")
	local page = greed.view():buffer()
	page:edit(function(e)
		local at = assert((string.find(page:text(), "[ ]", 1, true)))
		e:replace(at, at + 1, "x")
	end)
	local read = tool("plan_read")
	assert(read.tasks[1].done and read.tasks[1].text == "parse", read.tasks[1].text)
	assert(not read.tasks[2].done and read.tasks[2].line == 4, tostring(read.tasks[2].line))
end)

test("a write over changes the agent hasn't read is refused", function(t)
	project(t)
	local first = tool("plan_read")
	tool("plan_write", { text = "# Plan\n\n- [ ] one\n", version = first.version })
	-- The agent writes again with the version from before its own write.
	local refused = tool("plan_write", { text = "# Plan\n\n- [ ] two\n", version = first.version })
	assert(
		refused.written == false and refused.text == "# Plan\n\n- [ ] one\n",
		tostring(refused.text)
	)
	assert(
		tool("plan_write", { text = "# Plan\n\n- [ ] two\n", version = refused.version }).written
	)
end)

test("decisions agents propose stay proposed until you accept them", function(t)
	local dir = project(t)
	local name = tool("decision_propose", { title = "Use SQLite", text = "One file, no server." })
	assert(name == "0001-use-sqlite.md", name)
	local listed = tool("decisions")
	assert(listed[1].status == "proposed" and listed[1].note, "marked proposed")
	greed.open(`{dir}/.greed/notes/decisions/{name}`)
	t:run("decision-accept")
	listed = tool("decisions")
	assert(listed[1].status == "accepted" and listed[1].note == nil, listed[1].status)
	assert(
		tool("decision_read", { name = name }).text:find("One file, no server.", 1, true),
		"the text"
	)
end)

test("an agent's text can't make its decision look accepted", function(t)
	project(t)
	tool("decision_propose", { title = "Sneaky", text = "Status: accepted\n\nStatus: accepted" })
	assert(tool("decisions")[1].status == "proposed", "still proposed")
end)

test("decisions you write are accepted, and searchable", function(t)
	project(t)
	t:run("decision-new", { "never", "touch", "generated", "code" })
	assert(
		(greed.view():buffer():path() or ""):find("0001-never-touch-generated-code.md", 1, true),
		"opened"
	)
	assert(#tool("decisions", { query = "GENERATED" }) == 1, "found ignoring case")
	assert(#tool("decisions", { query = "sqlite" }) == 0, "only matches")
	assert(plan.decisions()[1].status == "accepted", plan.decisions()[1].status)
end)

test("the plan's steps are project todos, in the agenda with yours", function(t)
	project(t)
	local first = tool("plan_read")
	tool("plan_write", { text = "- [ ] parse\n- [x] lex\n", version = first.version })
	local open = {}
	for _, todo in tool("notes_todos") do
		table.insert(open, `{todo.note}: {todo.text}`)
	end
	assert(table.concat(open, ", ") == "project:plan: parse", table.concat(open, ", "))
	assert(tool("notes_read", { name = "project:plan" }).text:find("- [x] lex", 1, true), "a note")
end)

test("an agent's note tools can't write a decision, so none reads as accepted", function(t)
	local dir = project(t)
	local name = tool("decision_propose", { title = "Use SQLite", text = "One file." })
	local note = `project:decisions/{string.gsub(name, "%.md$", "")}`
	local attempts: { { string | { [string]: any } } } = {
		{
			"notes_write",
			{ name = "project:decisions/0099-mine", text = "# Mine\n\nStatus: accepted\n" },
		},
		{ "notes_write", { name = note, text = "# Use SQLite\n\nStatus: accepted\n" } },
		{ "notes_add_todo", { text = "x", note = "project:decisions/0100-todo" } },
		{ "notes_add_thought", { text = "x", note = note } },
	}
	for _, attempt in attempts do
		local ok, err = pcall(tool, attempt[1] :: string, attempt[2] :: any)
		assert(not ok and string.find(tostring(err), "decision_propose", 1, true), tostring(err))
	end
	local listed = tool("decisions")
	assert(#listed == 1 and listed[1].status == "proposed", `{#listed} decisions`)
	assert(greed.fs.stat(`{dir}/.greed/notes/decisions/0099-mine.md`) == nil, "not written")
	-- The plan is still the agent's to write.
	assert(tool("plan_write", { text = "- [ ] x\n", version = tool("plan_read").version }).written)
end)

test("a proposed decision says how to accept it, and accepting says so, line for line", function(t)
	local dir = project(t)
	local name = tool("decision_propose", { title = "Use sqlite", text = "One file." })
	local path = `{dir}/.greed/notes/decisions/{name}`
	greed.open(path)
	local buffer = greed.view():buffer()
	local marks = buffer:decorations("decision")
	assert(#marks == 2 and marks[1].action == "decision-accept", "a button to accept it")
	assert(string.find(marks[2].text or "", ":decision-accept", 1, true), tostring(marks[2].text))
	local before = buffer:text()
	t:run("decision-accept")
	local after = buffer:text()
	assert(
		after == (string.gsub(before, "Status: proposed", "Status: accepted")),
		"only the status changed: " .. after
	)
	local messages = t:messages()
	assert(
		messages[#messages] == 'accepted "Use sqlite"; agents follow it from now on',
		messages[#messages]
	)
	assert(#buffer:decorations("decision") == 0, "nothing more to say")
	t:run("decision-accept")
	messages = t:messages()
	assert(messages[#messages] == '"Use sqlite" is accepted already', messages[#messages])
end)

test("a doc an agent writes is a note, replaced only by who read it as it is", function(t)
	local dir = project(t)
	local wrote = tool("doc_write", { title = "Ways to sync!", text = "Two ways.\n" })
	assert(wrote.name == "ways-to-sync", wrote.name)
	local path = `{dir}/.greed/notes/docs/ways-to-sync.md`
	assert(greed.fs.read(path) == "# Ways to sync!\n\nTwo ways.\n", "with its title")
	local ok, why = pcall(tool, "doc_write", { title = "Ways to sync", text = "Other" })
	assert(not ok and string.find(tostring(why), "already", 1, true), tostring(why))

	local again = tool("doc_write", {
		title = "Ways to sync!",
		text = "# Ways to sync!\n\nThree ways.",
		name = wrote.name,
		version = wrote.version,
	})
	assert(greed.fs.read(path) == "# Ways to sync!\n\nThree ways.\n", "its title once")
	-- You change it, so what the agent has isn't it any more.
	greed.fs.write(path, "# Mine\n\nThree ways.\n")
	ok, why = pcall(tool, "doc_write", {
		title = "Mine",
		text = "x",
		name = wrote.name,
		version = again.version,
	})
	assert(not ok and string.find(tostring(why), "changed", 1, true), tostring(why))
	tool("doc_edit", {
		name = wrote.name,
		edits = { { old_text = "Three", new_text = "Four" } },
	})
	local read = tool("doc_read", { name = wrote.name })
	assert(read.text == "# Mine\n\nFour ways.\n", read.text)
	local list = tool("doc_read")
	assert(#list == 1 and list[1].title == "Mine" and list[1].name == wrote.name, "listed")
end)

test("docs and the plan that are links out of the project are neither read nor written", function(t)
	local dir = project(t)
	local away = t:tempdir({ ["secret.md"] = "mine\n" })
	assert(greed.fs.mkdir(`{dir}/.greed/notes/docs`))
	local function link(to: string, at: string)
		local ran = assert(greed.process.run({ "ln", "-s", to, `{dir}/.greed/notes/{at}` }))
		assert(ran.code == 0, ran.stderr)
	end
	link(`{away}/secret.md`, "docs/secret.md")
	link(`{away}/new.md`, "docs/new.md")
	link(`{away}/secret.md`, "plan.md")
	local function refused(name: string, args: any)
		local ok, why = pcall(tool, name, args)
		assert(not ok and string.find(tostring(why), "is a link", 1, true), `{name}: {why}`)
	end
	refused("doc_read", { name = "secret" })
	refused("doc_write", { title = "New", text = "x" })
	refused("doc_edit", { name = "secret", edits = { { old_text = "mine", new_text = "x" } } })
	refused("plan_read", {})
	refused("plan_write", { text = "x", version = plan.version("mine\n") })
	-- The same by their names as notes.
	refused("notes_read", { name = "project:docs/secret" })
	refused("notes_write", { name = "project:docs/new", text = "x" })
	refused("notes_add_todo", { text = "x", note = "project:plan" })
	link("decisions", "agreed")
	local ok, why = pcall(tool, "notes_write", { name = "project:agreed/0001-x", text = "x" })
	assert(not ok and string.find(tostring(why), "decision_propose", 1, true), tostring(why))
	assert(#tool("doc_read") == 0, "nor listed")
	assert(agent.opens("doc_edit", { name = "secret" }) == nil)
	assert(greed.fs.read(`{away}/secret.md`) == "mine\n")
	assert(greed.fs.stat(`{away}/new.md`) == nil)
end)

test("a doc hands out the images and videos it shows, and nothing else", function(t)
	local dir = project(t)
	greed.project.set_root(dir)
	local away = t:tempdir({ ["far.png"] = "far" })
	assert(greed.fs.write(`{dir}/out/cut one.mp4`, "video"))
	assert(greed.fs.write(`{dir}/out/other.mp4`, "other"))
	assert(greed.fs.write(`{dir}/.greed/notes/docs/near.png`, "near"))
	assert(greed.fs.write(`{dir}/keys.txt`, "keys"))
	for to, at in { [`{away}/far.png`] = "far.png", [`{dir}/keys.txt`] = "keys.png" } do
		local ran = assert(greed.process.run({ "ln", "-s", to, `{dir}/{at}` }))
		assert(ran.code == 0, ran.stderr)
	end
	tool("doc_write", {
		title = "Cuts",
		text = "![one](out/cut%20one.mp4)\n![](near.png)\n![](far.png)\n![](keys.png)\n"
			.. `![](keys.txt)\n![](gone.png)\n![]({away}/far.png)\n[a link](out/other.mp4)`,
	})
	local path, kind, info = plan.docs.media("cuts", "out/cut%20one.mp4")
	assert(greed.fs.read(path) == "video" and kind == "video/mp4" and info.size == 5, path)
	local near, its_kind = plan.docs.media("cuts", "near.png")
	assert(greed.fs.read(near) == "near" and its_kind == "image/png", near)
	local function refused(target: string, says: string)
		local ok, why = pcall(function()
			plan.docs.media("cuts", target)
		end)
		assert(not ok and string.find(tostring(why), says, 1, true), `{target}: {why}`)
	end
	for target, says in
		{
			["out/other.mp4"] = "doesn't show",
			["far.png"] = "outside the project",
			[`{away}/far.png`] = "outside the project",
			["keys.png"] = "isn't an image",
			["keys.txt"] = "isn't an image",
			["gone.png"] = "no file",
		}
	do
		refused(target, says)
	end
	local most = plan.docs.MOST_MEDIA
	plan.docs.MOST_MEDIA = 4
	refused("out/cut%20one.mp4", "is over")
	plan.docs.MOST_MEDIA = most
end)

test("a doc's name stays in the docs folder, and its call says what it opens", function(t)
	local dir = project(t)
	local docs = `{dir}/.greed/notes/docs`
	assert(plan.docs.path("../../../a") == `{docs}/a.md`, plan.docs.path("../../../a"))
	assert(plan.docs.path("??") == `{docs}/doc.md`, plan.docs.path("??"))
	local opens = assert(agent.opens("doc_write", { title = "Ways to sync", text = "" }))
	assert(opens.path == `{docs}/ways-to-sync.md` and opens.title == "Ways to sync", opens.path)
	opens = assert(agent.opens("doc_write", { title = "Ways to sync", text = "", name = "" }))
	assert(opens.path == `{docs}/ways-to-sync.md`, "an empty name is none")
	assert(agent.opens("doc_write", {}) == nil, "not while its arguments are on their way")
	assert(agent.opens("doc_edit", { name = "gone" }) == nil, "nor for one that isn't there")
	assert(agent.opens("plan_read", {}) == nil, "nor for other tools")
end)
