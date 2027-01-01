local test = require("@greed/test")
local greed = require("@greed")
local agent = require("@agent")
local acp = require("@acp")
local core = require("@core")
local session = require("../session")
local transcript = require("../transcript")

local FAKE: acp.Agent = {
	name = "fake",
	title = "Fake",
	commands = { { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh` } },
}

-- Registered, so sessions with it can be taken up again.
acp.register(FAKE)

-- A session of the fake agent in `root`, its transcript shown and ready.
local function start(t: test.TestContext, root: string, own: boolean?): any
	local s, err = acp.start(FAKE, root, own)
	assert(s, err)
	acp.show(s)
	t:wait_for(function()
		return s.status == "idle" or s.status == "exited"
	end)
	t:wait(30)
	return s
end

-- Types `text` at the transcript's prompt and sends it, then waits for the
-- agent's turn to end, or for it to ask something.
local function send(t: test.TestContext, s: any, text: string)
	local view = greed.view()
	local pos = view:buffer():len()
	view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	local keys = {}
	for char in string.gmatch(text, ".") do
		table.insert(keys, if char == " " then "space" else char)
	end
	t:keys(`i {table.concat(keys, " ")} esc alt-enter`)
	t:wait_for(function()
		return s.status == "idle" or s.status == "waiting" or s.status == "exited"
	end)
	t:wait(30)
end

local function shown(): string
	return greed.view():buffer():text()
end

-- What the line under the box says.
local function under_box(): string
	local text = ""
	for _, mark in greed.view():buffer():decorations("acp-live") do
		for _, piece in (mark.lines or {})[1] or {} do
			text ..= piece.text
		end
	end
	return text
end

test("a message goes to the agent and its reply streams into the transcript", function(t)
	local dir = t:tempdir({})
	local s = start(t, dir)
	assert(greed.view():buffer():kind() == "agent-transcript")
	send(t, s, "hello")
	local text = shown()
	assert(string.find(text, "\n  hello\n", 1, true), text)
	assert(string.find(text, "  Hello there\n  Small · ", 1, true), text)
	local prompt = transcript.prompt(greed.view():buffer())
	assert(prompt == "", "the box is empty again: " .. tostring(prompt))
end)

test("the agent asks before an edit; enter answers, and an open file is edited", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a\n" })
	local file = greed.load(dir .. "/a.txt")
	local s = start(t, dir)
	send(t, s, "edit a.txt")
	-- Through a local, so the check doesn't pin `s.status` for the code after it.
	local status = s.status
	assert(status == "waiting", status)
	assert(string.find(shown(), "  ? Allow Edit a.txt?\n", 1, true), shown())
	assert(
		string.find(shown(), "\nAllow Edit a.txt?  [y] Allow once  [n] Reject\n", 1, true),
		shown()
	)
	local view = greed.view()
	view:set_selection({ ranges = { { anchor = 0, head = 0 } }, primary = 1 })
	t:keys("enter")
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	assert(file:text() == "edited\n", file:text())
	assert(not file:modified(), "and saved")
	local text = shown()
	assert(string.find(text, "? Edit a.txt: Allow once", 1, true), text)
	assert(string.find(text, "  ✓ Edit a.txt · +1 -1\n", 1, true), text)
	assert(string.find(text, "Edited it.", 1, true), text)
end)

test("rejecting an edit leaves the file alone", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a\n" })
	local s = start(t, dir)
	send(t, s, "edit a.txt")
	t:keys("alt-q n")
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	assert(greed.fs.read(dir .. "/a.txt") == "a\n")
	assert(string.find(shown(), "  ✗ Edit a.txt\n", 1, true), shown())
	assert(string.find(shown(), "Left it alone.", 1, true), shown())
end)

test("the agent reads what's in an open file, unsaved edits included", function(t)
	local dir = t:tempdir({ ["a.txt"] = "on disk" })
	local file = greed.load(dir .. "/a.txt")
	file:edit(function(e)
		e:replace(0, file:len(), "unsaved")
	end)
	local s = start(t, dir)
	send(t, s, "read a.txt")
	assert(string.find(shown(), "It says unsaved", 1, true), shown())
end)

test("a file with Greed's own keys isn't read to the agent", function(t)
	local dir = t:tempdir({ ["key.json"] = "SECRET" })
	agent.private_file(function()
		return `{dir}/key.json`
	end)
	local s = start(t, dir)
	send(t, s, "read key.json")
	assert(string.find(shown(), "It says", 1, true), shown())
	assert(not string.find(shown(), "SECRET", 1, true), shown())
end)

test("the agent runs programs in terminals it asks for", function(t)
	local s = start(t, t:tempdir({}))
	send(t, s, "run")
	assert(string.find(shown(), "It printed: from a terminal", 1, true), shown())
end)

test("ctrl-c stops the agent's turn", function(t)
	local s = start(t, t:tempdir({}))
	local view = greed.view()
	local pos = view:buffer():len()
	view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	t:keys("i w a i t esc alt-enter")
	local status = s.status
	assert(status == "working", status)
	t:keys("ctrl-c")
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	assert(string.find(shown(), "stopped by you", 1, true), shown())
	-- Which stays about that turn.
	send(t, s, "give cancelled")
	assert(string.find(shown(), "stopped: the agent ended its turn early", 1, true), shown())
end)

test("a turn the agent ends early says why in words", function(t)
	local s = start(t, t:tempdir({}))
	send(t, s, "give refusal")
	assert(string.find(shown(), "stopped: the model refused to go on", 1, true), shown())
	send(t, s, "give some_other_reason")
	assert(string.find(shown(), "stopped: some other reason", 1, true), shown())
end)

test("a message sent while an agent works goes as the next prompt once its turn ends", function(t)
	local s = start(t, t:tempdir({}))
	local view = greed.view()
	local pos = view:buffer():len()
	view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	t:keys("i s l o w esc alt-enter")
	local status = s.status
	assert(status == "working", status)
	t:keys("i h e l l o alt-enter")
	t:wait(30)
	assert(string.find(shown(), "  queued · up takes it back\n  hello\n", 1, true), shown())
	t:wait_for(function()
		return string.find(shown(), "Hello there", 1, true) ~= nil
	end)
	local text = shown()
	local slow = string.find(text, "Slow done.", 1, true)
	local sent = string.find(text, "\n  hello\n", slow, true)
	assert(slow and sent and sent > slow, text)
	assert(not string.find(text, "queued", 1, true), text)
end)

test("plans and failed tool calls show in the transcript", function(t)
	local s = start(t, t:tempdir({}))
	send(t, s, "plan")
	local text = shown()
	assert(
		string.find(text, "✓ look around", 1, true) and string.find(text, "› fix it", 1, true),
		text
	)
	assert(string.find(text, "  ✗ Run tests · 3 lines ▸\n", 1, true), text)
	-- One of its two steps done, as the drawer's list shows it.
	assert(session.progress(s) == "1/2", tostring(session.progress(s)))
	local _, footers = string.gsub(text, "\n  Small · ", "")
	assert(footers == 1, "one footer for the agent's turn: " .. text)
	-- tab on the tool call shows all its output, without the code fences.
	local view = greed.view()
	local at = (string.find(text, "✗ Run tests", 1, true) :: number) - 1
	view:set_selection({ ranges = { { anchor = at, head = at } }, primary = 1 })
	t:keys("tab")
	text = shown()
	assert(
		string.find(
			text,
			"✗ Run tests · 3 lines ▾\n    1 test failed\n    at pager.rs:3\n    expected 2\n",
			1,
			true
		),
		text
	)
	assert(not string.find(text, "```", 1, true), text)
	t:keys("tab")
	assert(string.find(shown(), "✗ Run tests · 3 lines ▸\n", 1, true), "folded again")
end)

test("when the agent exits, the transcript says so with what it said last", function(t)
	local s = start(t, t:tempdir({}))
	send(t, s, "quit")
	t:wait_for(function()
		return s.status == "exited"
	end)
	t:wait(30)
	assert(string.find(shown(), "the agent exited: bye from the fake agent", 1, true), shown())
end)

test("agents get greed mcp for this session, unless the option is off", function(t)
	local servers = acp.servers("work", "/bin/greed")
	assert(#servers == 1, "one server")
	local server = servers[1]
	assert(server.command == "/bin/greed" and server.args[1] == "mcp", "greed mcp")
	assert(
		server.env[1].name == "GREED_SESSION" and server.env[1].value == "work",
		"for this session"
	)
	assert(#acp.servers(nil, "/bin/greed") == 0, "outside a session there's nothing to connect to")
	greed.option.set("agent-greed-tools", false)
	assert(#acp.servers("work", "/bin/greed") == 0, "the option turns it off")
	greed.option.set("agent-greed-tools", true)
	-- Tests don't run as a session, so the agent is given none, as an array.
	local s = start(t, t:tempdir({}))
	send(t, s, "servers")
	assert(string.find(shown(), "servers: 0", 1, true), shown())
end)

test("only you, or code that may eval, change agent-greed-tools", function(t)
	t:buffer("|x")
	-- A plugin without eval tries, and fails; one with it may.
	local function setter(name: string, capabilities: string): string
		return t:tempdir({
			["plugin.toml"] = `name = "{name}"\ncapabilities = [{capabilities}]\n`,
			["init.luau"] = `local greed = require("@greed")\n`
				.. `greed.command(\{ name = "{name}-go", run = function()\n`
				.. `  local ok, err = pcall(greed.option.set, "agent-greed-tools", false)\n`
				.. `  greed.echo(if ok then "ok" else tostring(err))\n`
				.. `end \})\n`,
		})
	end
	greed.plugin.load(setter("plain", ""))
	t:run("plain-go")
	local messages = t:messages()
	local said = messages[#messages]
	assert(string.find(said, 'add "eval" to capabilities', 1, true), said)
	assert(greed.option.get("agent-greed-tools") == true, "unchanged")
	greed.plugin.load(setter("trusted", '"eval"'))
	t:run("trusted-go")
	assert(greed.option.get("agent-greed-tools") == false, "changed")
	greed.option.set("agent-greed-tools", true)
end)

test("the file you're in goes with a prompt as a block before it, once", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a\n" })
	greed.open(dir .. "/a.txt")
	local s = start(t, dir)
	send(t, s, "context")
	assert(string.find(shown(), "  with context\n", 1, true), shown())
	send(t, s, "context")
	assert(string.find(shown(), "  without context\n", 1, true), "unchanged: " .. shown())
end)

test("alt-m picks the agent's mode, and the transcript says which it's in", function(t)
	local s = start(t, t:tempdir({}))
	assert(string.find(under_box(), "▎ Small · ", 1, true), under_box())
	t:keys("alt-m")
	t:keys("P l a n enter")
	t:wait_for(function()
		return s.mode == "plan"
	end)
	t:wait(30)
	assert(string.find(under_box(), "▎ Small · Plan · ", 1, true), under_box())
end)

test("alt-M picks the agent's model, and the transcript says which", function(t)
	local s = start(t, t:tempdir({}))
	local model = s.model
	assert(model == "small" and #s.models == 2, tostring(model))
	assert(string.find(under_box(), "▎ Small · ", 1, true), under_box())
	t:keys("alt-M")
	t:keys("B i g enter")
	t:wait_for(function()
		return s.model == "berget/big"
	end)
	t:wait(30)
	assert(string.find(under_box(), "▎ Big · ", 1, true), under_box())
end)

test("an agent registered with a model starts with it", function(t)
	local agent: acp.Agent = table.clone(FAKE)
	agent.model = "berget/big"
	local s = assert(acp.start(agent, t:tempdir({})))
	t:wait_for(function()
		return s.status ~= "starting"
	end)
	t:wait(200)
	t:wait_for(function()
		return s.model == "berget/big"
	end)
end)

test("agents that offer models as a config option get theirs picked that way", function(t)
	local agent: acp.Agent = {
		name = "fake-config",
		commands = { { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh`, "config" } },
		model = "berget/big",
	}
	local s = assert(acp.start(agent, t:tempdir({})))
	t:wait_for(function()
		return s.status ~= "starting"
	end)
	t:wait(200)
	t:wait_for(function()
		return s.model == "berget/big"
	end)
	assert(s.model_option == "model" and #s.models == 2, tostring(s.model_option))
end)

test("policies answer questions for you; rules added later come first", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a\n" })
	local remove = acp.policy(function(_, permission)
		if permission.title == "Edit a.txt" then
			for _, option in permission.options do
				if option.kind == "reject_once" then
					return option.id
				end
			end
		end
		return nil
	end)
	local s = start(t, dir)
	send(t, s, "edit a.txt")
	assert(s.status == "idle", "nothing to wait for")
	assert(string.find(shown(), "? Edit a.txt: Reject (by policy)", 1, true), shown())
	assert(greed.fs.read(dir .. "/a.txt") == "a\n")
	remove()
end)

test("where an agent works shows in your file and the status line while it works", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a\n" })
	local file = greed.load(dir .. "/a.txt")
	local s = start(t, dir)
	assert(acp.status() == nil, "nothing to say while it's idle")
	send(t, s, "edit a.txt")
	local marks = file:decorations("agents")
	assert(#marks == 1, "a mark in the file it works on")
	assert(marks[1].sign == "◆" and marks[1].eol, "a sign and a note at the end of the line")
	assert(marks[1].text == "  ◆ Fake: waiting for you", tostring(marks[1].text))
	assert(acp.status() == "◆ 1 waiting for you", tostring(acp.status()))
	t:keys("alt-q y")
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	assert(#file:decorations("agents") == 0, "gone once it's done")
	assert(acp.status() == nil)
	acp.close(s)
end)

test("sessions are kept to take up again, until closed", function(t)
	local dir = t:tempdir({})
	local s = start(t, dir)
	send(t, s, "hello")
	local saved = acp.saved(dir)
	assert(#saved == 0, "a running session isn't offered")
	-- As after a restart: the agent stopped, but the session was kept.
	acp.stop(s)
	saved = acp.saved(dir)
	assert(#saved == 1 and saved[1].title == "hello" and saved[1].agent == "fake", "kept")
	local again, err = acp.resume(saved[1])
	assert(again, err)
	acp.show(again)
	t:wait_for(function()
		return again.status == "idle"
	end)
	t:wait(30)
	local text = shown()
	assert(string.find(text, "\n  an earlier question\n", 1, true), text)
	assert(string.find(text, "\n  an earlier answer\n", 1, true), text)
	-- What Greed sent with it stays out, and where you stopped it is a note.
	assert(string.find(text, "\n  stopped\n", 1, true), text)
	assert(string.find(text, "\n  try again\n", 1, true), text)
	assert(not string.find(text, "editor-context", 1, true), text)
	assert(not string.find(text, "shell-run", 1, true), text)
	assert(not string.find(text, "Request interrupted", 1, true), text)
	-- The summary Claude Code carries on from after compacting is a closed
	-- row, and what you said next a message of its own.
	assert(string.find(text, "conversation compacted", 1, true), text)
	assert(not string.find(text, "a summary for the agent", 1, true), text)
	assert(not string.find(text, "being continued", 1, true), text)
	acp.close(again)
	acp.close(s)
	assert(#acp.saved(dir) == 0, "closing forgets it")
end)

test("a session taken up shows once the agent has told all of it", function(t)
	local dir = t:tempdir({})
	local entry: any =
		{ agent = "fake", root = dir, session_id = "slow", title = "a task", time = 1 }
	local s, err = acp.resume(entry)
	assert(s, err)
	acp.show(s)
	local buffer = greed.view():buffer()
	t:wait_for(function()
		return #s.entries > 0
	end)
	t:wait(60)
	assert(s.status == "starting", s.status)
	assert(string.find(under_box(), "loading the conversation", 1, true), under_box())
	assert(not string.find(shown(), "an earlier question", 1, true), "not drawn as it comes")
	-- Something else drawing it meanwhile, as a resize does, shows no half.
	transcript.render(buffer, s)
	assert(not string.find(shown(), "an earlier question", 1, true), "nor by another draw")
	local version = buffer:version()
	t:wait_for(function()
		return buffer:version() ~= version
	end)
	local text = shown()
	assert(string.find(text, "\n  an earlier question\n", 1, true), text)
	assert(string.find(text, "\n  try again\n", 1, true), "all of it in one go: " .. text)
	assert(not string.find(under_box(), "loading", 1, true), under_box())
	acp.close(s)
end)

test("a session the agent stops telling shows what came, and why", function(t)
	local dir = t:tempdir({})
	local entry: any =
		{ agent = "fake", root = dir, session_id = "dies", title = "a task", time = 1 }
	local s, err = acp.resume(entry)
	assert(s, err)
	acp.show(s)
	t:wait_for(function()
		return s.status == "exited"
	end)
	t:wait(60)
	assert(string.find(shown(), "\n  an earlier question\n", 1, true), shown())
	assert(string.find(shown(), "the agent didn't start", 1, true), shown())
	acp.close(s)
end)

test("a fork starts with everything said so far", function(t)
	local dir = t:tempdir({})
	local s = start(t, dir)
	send(t, s, "hello")
	local fork, err = acp.fork(s)
	assert(fork, err)
	acp.show(fork)
	t:wait_for(function()
		return fork.status == "idle"
	end)
	t:wait(30)
	assert(fork.session_id == "s2", tostring(fork.session_id))
	local text = shown()
	assert(
		string.find(text, "Hello there", 1, true) and string.find(text, "forked from Fake", 1, true),
		text
	)
	acp.close(fork)
	acp.close(s)
end)

test("alt-a switches the agent's own auto mode, when it has one, and back", function(t)
	local s: any = start(t, t:tempdir({}))
	table.insert(s.modes, { id = "auto", name = "Auto" })
	local before = greed.option.get("agent-auto")
	local function press(mode: string)
		t:keys("alt-a")
		t:wait_for(function()
			return s.mode == mode
		end)
	end
	acp.show(s)
	t:run("agent-mode", { "plan" })
	t:wait_for(function()
		return s.mode == "plan"
	end)
	press("auto")
	assert(require("../auto").on(s), "the box says so")
	press("plan")
	assert(greed.option.get("agent-auto") == before, "Greed's own is as it was")
	acp.close(s)
end)

test("clearing an ACP session starts a new one and keeps the old to take up", function(t)
	local dir = t:tempdir({})
	local s = start(t, dir)
	send(t, s, "hello")
	assert(acp.set_model(s, "berget/big"))
	local fresh, err = acp.clear(s)
	assert(fresh, err)
	acp.show(fresh)
	t:wait_for(function()
		return fresh.model == "berget/big"
	end)
	t:wait(30)
	assert(not string.find(shown(), "Hello there", 1, true), shown())
	assert(fresh.model == s.model, `{fresh.model} for {s.model}`)
	assert(s.status == "exited" and table.find(acp.sessions(), s) == nil, "the old one stopped")
	-- The fake agent calls every session s1, so the old one's entry is the new one's.
	acp.close(fresh)
end)

test("a fork of an agent in a jj workspace gets a workspace with its edits", function(t)
	if greed.which("jj") == nil then
		return
	end
	local dir = t:repo("jj", { ["a.txt"] = "a\n" })
	local s = start(t, dir, true)
	send(t, s, "edit a.txt")
	local fork, err = acp.fork(s)
	assert(fork, err)
	local ws = fork.workspace
	assert(ws and s.workspace and ws.path ~= s.workspace.path, "a workspace of its own")
	assert(greed.fs.read(ws.path .. "/a.txt") == "edited\n", "with the edits made so far")
	acp.close(fork)
	acp.close(s)
end)

test("bringing in a described jj change keeps your description, asking nothing", function(t)
	if greed.which("jj") == nil then
		return
	end
	local dir = t:repo("jj", { ["a.txt"] = "a\n" })
	local s = start(t, dir, true)
	send(t, s, "edit a.txt")
	t:wait_for(function()
		return s.status == "idle"
	end)
	local workspaces = require("../workspaces")
	local ws = assert(s.workspace)
	assert(workspaces.run(ws, { "describe", "-m", "theirs" }))
	assert(greed.process.run({ "jj", "describe", "-m", "mine" }, { cwd = dir }))
	local ok, err = workspaces.bring(s)
	assert(ok, err)
	local log = greed.process.run(
		{ "jj", "log", "-r", "@", "--no-graph", "-T", "description" },
		{ cwd = dir }
	)
	assert(log and log.stdout == "mine\n", log and log.stdout)
	assert(greed.fs.read(dir .. "/a.txt") == "edited\n", "its edit came in")
	acp.close(s)
end)

test("an agent that isn't installed says what it needs", function(t)
	local s, err = acp.start(
		{ name = "nope", commands = { { "no-such-agent-here", "--acp" } } },
		t:tempdir({})
	)
	assert(s == nil and err == "nope isn't installed; it needs no-such-agent-here --acp", err)
end)

test("in a jj workspace of its own, the agent's change is brought in with b", function(t)
	if greed.which("jj") == nil then
		return
	end
	local dir = t:repo("jj", { ["a.txt"] = "a\n" })
	local s = start(t, dir, true)
	local ws = s.workspace
	assert(ws and ws.kind == "jj" and greed.fs.stat(ws.path), "it has a workspace")
	assert(s.cwd == ws.path)
	send(t, s, "edit a.txt")
	assert(
		string.find(shown(), "? Edit a.txt: Allow once (by policy)", 1, true),
		"its own edits needn't wait: " .. shown()
	)
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(greed.fs.read(ws.path .. "/a.txt") == "edited\n", "it edits its own copy")
	assert(greed.fs.read(dir .. "/a.txt") == "a\n", "not yours")
	t:run("agent-list")
	local listed = shown()
	assert(string.find(listed, "Fake  edit a.txt  idle", 1, true), listed)
	assert(string.find(listed, `workspace {ws.name}`, 1, true), listed)
	t:keys("g g j j j d")
	assert(string.find(shown(), "+edited", 1, true), shown())
	acp.list(dir)
	t:keys("g g j j j b")
	local done = greed.process.run({ "jj", "file", "show", "-r", "@", "a.txt" }, { cwd = dir })
	assert(done and done.stdout == "edited\n", done and done.stdout)
	t:keys("x y")
	assert(not greed.fs.stat(ws.path), "x removes its workspace")
	assert(#acp.sessions() == 0)
	local list = greed.process.run({ "jj", "workspace", "list" }, { cwd = dir })
	assert(list and not string.find(list.stdout, ws.name, 1, true), list and list.stdout)
end)

test("in a git worktree of its own, b applies what the agent changed", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\n" })
	local s = start(t, dir, true)
	local ws = s.workspace
	assert(ws and ws.kind == "git", "a worktree")
	send(t, s, "edit a.txt")
	t:wait_for(function()
		return s.status == "idle"
	end)
	local ok, err = acp.bring(s)
	assert(ok, err)
	assert(greed.fs.read(dir .. "/a.txt") == "edited\n", "brought in")
	acp.close(s)
	assert(not greed.fs.stat(ws.path))
end)

-- Runs the subagent tool with `args`, as an agent's call would.
local function subagent(args: { [string]: any }): (boolean, any)
	for _, tool in require("@agent").tools() do
		if tool.name == "subagent" then
			return pcall(tool.run, args, require("@agent").caller())
		end
	end
	error("no subagent tool")
end

test("a subagent works on a task in a session of its own and reports back", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a\n" })
	greed.open(`{dir}/a.txt`)
	local ok, result = subagent({ task = "hello", agent = "fake", here = true })
	assert(ok, tostring(result))
	assert(result.report == "Hello there", result.report)
	assert(result.note == nil, "no workspace")
	local s = acp.sessions()[#acp.sessions()]
	assert(s.name == result.session and s.status == "idle", s.status)
	local sent = s.entries[1].text or ""
	assert(string.find(sent, "^hello\n\n%(You're a helper"), sent)
end)

test("subagents are limited, so they can't start an endless chain", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a\n" })
	greed.open(`{dir}/a.txt`)
	local limit = acp.subagent.LIMIT
	for _ = 1, limit do
		greed.spawn(function()
			subagent({ task = "wait", agent = "fake", here = true })
		end)
	end
	t:wait(100)
	local ok, err = subagent({ task = "hello", agent = "fake", here = true })
	assert(not ok and string.find(tostring(err), "working already", 1, true), tostring(err))
	for _, s in acp.sessions() do
		acp.stop(s)
	end
	t:wait(100)
end)

test("asking for an agent that isn't installed says so", function(t)
	local ok, err = subagent({ task = "hello", agent = "nobody" })
	assert(not ok and string.find(tostring(err), "nobody isn't installed", 1, true), tostring(err))
end)

test("a subagent that exits as it starts says so, without waiting on", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a\n" })
	greed.open(`{dir}/a.txt`)
	acp.register({ name = "quitter", commands = { { "sh", "-c", "exit 1" } } })
	local ok, err = subagent({ task = "hello", agent = "quitter", here = true })
	assert(not ok and string.find(tostring(err), "didn't start", 1, true), tostring(err))
	for _, s in acp.sessions() do
		acp.close(s)
	end
end)

-- The question `s` waits on, if any.
local function question(s: any): any
	for _, entry in s.entries do
		if entry.kind == "permission" and entry.chosen == nil then
			return entry.permission
		end
	end
	return nil
end

-- Waits for `s` to ask something, and returns the question.
local function asked(t: test.TestContext, s: any): any
	t:wait_for(function()
		return question(s) ~= nil
	end)
	return question(s)
end

test("a risky call through an agent's greed mcp is asked in its session, in full", function(t)
	local agent = require("@agent")
	agent.tool({
		name = "post_risky",
		description = "Posts",
		kind = "execute",
		danger = function()
			return "posts it as you"
		end,
		preview = function(args)
			return `To ops:\n\n> {args.text}`
		end,
		run = function()
			return "posted"
		end,
	})
	local s = start(t, t:tempdir({}))
	assert(s.asks_key, "its greed mcp gets a key")
	local servers = acp.servers("work", "/bin/greed", s.asks_key)
	assert(
		servers[1].env[2].name == "GREED_AGENT_SESSION" and servers[1].env[2].value == s.asks_key
	)
	local caller: any = { kind = "socket", groups = {}, agent_session = s.asks_key }
	for _, answer in { "no", "once" } do
		local result: any = nil
		greed.spawn(function()
			result = agent.call("post_risky", { text = "the whole message" }, caller)
		end)
		local q = asked(t, s)
		assert(string.find(q.title, "posts it as you", 1, true), q.title)
		assert(q.preview == "To ops:\n\n> the whole message", q.preview)
		assert(#t:floats() == 0, "no popup")
		q.answer:send(answer)
		t:wait_for(function()
			return result ~= nil
		end)
		assert(result.isError == (answer == "no"), agent.as_text(result))
	end
	-- When its call is taken back, or its greed mcp goes, its question stops
	-- waiting.
	local dropped: any = nil
	local taken = agent.new_call(nil, s.asks_key)
	greed.spawn(function()
		dropped = agent.within_call(taken, function()
			return agent.call("post_risky", { text = "left behind" }, caller)
		end)
	end)
	asked(t, s)
	agent.cancel_call(taken)
	t:wait_for(function()
		return dropped ~= nil
	end)
	assert(dropped.isError and s.status ~= "waiting", "nothing waits")
	-- One that isn't a session here asks in a popup.
	local result: any = nil
	greed.spawn(function()
		local stranger: any = { kind = "socket", groups = {}, agent_session = "gone" }
		result = agent.call("post_risky", { text = "x" }, stranger)
	end)
	t:wait_for(function()
		return string.find(table.concat(t:floats(), "\n"), "To ops", 1, true) ~= nil
	end)
	t:keys("esc")
	t:wait_for(function()
		return result ~= nil
	end)
	assert(result.isError, "esc refuses")
	acp.close(s)
end)

test("an agent in a worktree of its own is let edit only there", function(t)
	local root = t:tempdir({ ["repo/a.txt"] = "a\n", ["lib/b.txt"] = "b\n" })
	local dir = root .. "/repo"
	local git = t:vcs("git", dir)
	git("init", "-q")
	git("add", ".")
	git("commit", "-q", "-m", "first")
	-- Not in a folder added to the project either.
	assert(require("@core").project.add_folder(`{root}/lib`, dir))
	local s = start(t, dir, true)
	local ws = assert(s.workspace)
	local _, deep = string.gsub(ws.path, "/", "")
	send(t, s, `edit {string.rep("../", deep)}{string.sub(root, 2)}/lib/b.txt`)
	asked(t, s).answer:send("yes")
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(greed.fs.read(`{root}/lib/b.txt`) == "b\n", "the added folder stays as it was")
	local outside = `../{string.match(ws.path, "[^/]+$")}-escape.txt`
	send(t, s, `edit {outside}`)
	local q = asked(t, s)
	local escaped = require("@core").project.clean(`{ws.path}/{outside}`)
	assert(q.locations and q.locations[1] == escaped, "it asks, saying where")
	q.answer:send("yes")
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(greed.fs.read(escaped) == nil, "and even allowed, the editor won't write there")
	acp.close(s)
end)

test("an agent in the project asks again before writing outside it", function(t)
	local root = t:tempdir({ ["repo/a.txt"] = "a\n" })
	local dir = root .. "/repo"
	local s = start(t, dir)
	send(t, s, "edit ../out.txt")
	asked(t, s).answer:send("yes")
	local again = asked(t, s)
	assert(string.find(again.title, "outside the project", 1, true), again.title)
	again.answer:send("no")
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(greed.fs.read(root .. "/out.txt") == nil, "not written")
	send(t, s, "edit ../out.txt")
	asked(t, s).answer:send("yes")
	asked(t, s).answer:send("once")
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(greed.fs.read(root .. "/out.txt") == "edited\n", "written once you let it")
	acp.close(s)
end)

test(
	"an agent that isn't installed says how to install it, before asking where it works",
	function(t)
		acp.register({
			name = "missing",
			title = "Missing",
			commands = { { "greed-test-no-such-agent" } },
			install = "npm install -g greed-test-no-such-agent",
		})
		t:buffer("|x")
		t:run("agent-new")
		t:keys("M i s s i n g enter")
		t:wait(10)
		local messages = t:messages()
		assert(
			messages[#messages]
				== "Missing isn't installed; install it with: npm install -g greed-test-no-such-agent",
			messages[#messages]
		)
		assert(#t:floats() == 0, "nothing more is asked")
	end
)

test("an agent's write letting a plugin do more asks you first", function(t)
	local dir = t:tempdir({})
	local s = start(t, dir)
	send(t, s, "widen")
	local text = greed.view():buffer():text()
	assert(string.find(text, "which widens what tiny may do: + proc", 1, true), text)
	t:keys("n")
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	assert(greed.fs.read(`{dir}/plugin.toml`) == nil, "not written")
	assert(string.find(greed.view():buffer():text(), "Not written.", 1, true), "the agent heard")
end)

test("an MCP tool's title reads as the tool's name", function(t)
	local s = start(t, t:tempdir({}))
	send(t, s, "mcp")
	local text = shown()
	assert(string.find(text, "✓ describe\n", 1, true), text)
	assert(string.find(text, "✓ github: list_issues\n", 1, true), text)
	assert(not string.find(text, "mcp__", 1, true), text)
end)

test(
	"a session is an object: listed, inspected, its transcript related, shown by default",
	function(t)
		local core = require("@core")
		local s = start(t, t:tempdir({}))
		local found: any = nil
		for _, object in core.objects.list("agent-session") do
			if object.value == s then
				found = object
			end
		end
		assert(found and found.id == `agent-session:{s.id}`, "listed")
		assert(core.objects.get(found.id) ~= nil, "found again by id")
		local state = core.objects.inspect(found)
		assert(state.agent == "fake" and state.status == "idle", greed.json.encode(state))
		local transcript = core.objects.related(found).transcript
		assert(transcript and #transcript == 1, "its transcript")
		local first = core.objects.actions(found)[1]
		assert(first.name == "show", first.name)
		acp.close(s)
		assert(core.objects.get(found.id) == nil, "gone once closed")
	end
)

-- The completion menu's text, once tab opened it.
local function menu(t: test.TestContext): string
	t:wait(30)
	for _, view in greed.floats() do
		if view:buffer():kind() == "completion" then
			return view:buffer():text()
		end
	end
	return ""
end

test("tab after / completes Greed's chat commands and the agent's own", function(t)
	local s = start(t, t:tempdir({}))
	t:wait_for(function()
		return s.commands ~= nil
	end)
	local view = greed.view()
	local pos = view:buffer():len()
	view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	t:keys("i / tab")
	local listed = menu(t)
	assert(string.find(listed, "/model", 1, true), listed)
	-- Greed's /effort and /compact are its own agent's; Claude Code has its own /compact.
	assert(not string.find(listed, "/effort", 1, true), listed)
	t:keys("esc")
	pos = view:buffer():len()
	view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	t:keys("i r e v tab")
	listed = menu(t)
	assert(string.find(listed, "/review", 1, true), "the agent's own: " .. listed)
	assert(string.find(listed, "Review the changes", 1, true), "with what it does: " .. listed)
	t:keys("esc")
	-- A tab that isn't after a slash is typed.
	pos = view:buffer():len()
	view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	t:keys("i backspace backspace backspace backspace h tab")
	local typed = require("../transcript").prompt(greed.view():buffer())
	assert(string.match(typed, "^h%s+$"), typed)
end)

test(
	"an agent's own /command goes to it as typed, and so does one Greed's agent alone has",
	function(t)
		local s = start(t, t:tempdir({}))
		send(t, s, "/review the pager")
		assert(string.find(shown(), "  /review the pager\n", 1, true), shown())
		assert(string.find(shown(), "  reviewing\n", 1, true), shown())
		send(t, s, "/compact")
		assert(string.find(shown(), "  compacted by the agent\n", 1, true), shown())
	end
)

test("/mode with a name switches to it, and /model without one opens the picker", function(t)
	local s = start(t, t:tempdir({}))
	send(t, s, "/mode plan")
	t:wait_for(function()
		return s.mode == "plan"
	end)
	assert(not string.find(shown(), "/mode plan", 1, true), "not sent: " .. shown())
	send(t, s, "/model")
	local picker = t:floats()[1] or ""
	assert(string.find(picker, "Big", 1, true), picker)
	t:keys("B i g enter")
	t:wait_for(function()
		return s.model == "berget/big"
	end)
end)

test("a session's name is kept with it and back when it's taken up again", function(t)
	local dir = t:tempdir({})
	local s = start(t, dir)
	send(t, s, "hello")
	acp.rename(s, "greetings")
	acp.stop(s)
	local saved = acp.saved(dir)
	assert(#saved == 1 and saved[1].title == "greetings", saved[1] and saved[1].title)
	local again = assert(acp.resume(saved[1]))
	assert(again.named == "greetings" and acp.title(again) == "greetings")
	acp.close(again)
end)

test("a message sent while an agent that takes them mid-turn works goes to it at once", function(t)
	local agent: acp.Agent = table.clone(FAKE)
	agent.name = "fake-mid"
	agent.mid_turn = true
	acp.register(agent)
	local s = assert(acp.start(agent, t:tempdir({})))
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(acp.send(s, "hold on") == nil)
	t:wait_for(function()
		return s.status == "working"
	end)
	assert(acp.send(s, "faster please") == nil)
	assert(s.queued == nil, "not held back")
	t:wait_for(function()
		return s.status == "idle"
	end)
	local kinds: { string } = {}
	local heard = false
	for _, entry in s.entries do
		table.insert(kinds, entry.kind)
		heard = heard or (entry.kind == "agent" and entry.text == "Also heard: faster please")
	end
	assert(heard, "it heard it in the turn")
	assert(table.concat(kinds, " ") == "user user agent turn", table.concat(kinds, " "))
	acp.close(s)
end)

test(
	"an agent going on after its prompt was answered shows working until it falls quiet",
	function(t)
		local session = require("../session")
		local before = session.QUIET_DONE
		session.QUIET_DONE = 300
		local s = assert(acp.start(FAKE, t:tempdir({})))
		t:wait_for(function()
			return s.status == "idle"
		end)
		assert(acp.send(s, "after") == nil)
		t:wait_for(function()
			return s.entries[#s.entries].kind == "agent"
		end)
		local status: string = s.status
		assert(status == "working", `{status} while it still says something`)
		t:wait_for(function()
			return s.status == "idle"
		end)
		local kinds: { string } = {}
		for _, entry in s.entries do
			table.insert(kinds, entry.kind)
		end
		assert(table.concat(kinds, " ") == "user turn agent turn", table.concat(kinds, " "))
		session.QUIET_DONE = before
		acp.close(s)
	end
)

-- The text of the line under the box of `s`, `cells` wide.
local function bottom_text(s: acp.Session, cells: number): string
	local transcript = require("../transcript")
	local out = {}
	for _, piece in transcript.bottom(s, cells) do
		table.insert(out, piece.text)
	end
	return table.concat(out)
end

test(
	"what an agent leaves running in the background shows until it ends, and it goes on by itself then",
	function(t)
		local s = assert(acp.start(FAKE, t:tempdir({})))
		t:wait_for(function()
			return s.status == "idle"
		end)
		assert(acp.send(s, "background") == nil)
		t:wait_for(function()
			return s.status == "idle" and #acp.running_tasks(s) == 1
		end)
		local task = acp.running_tasks(s)[1]
		assert(task.description == "cargo test --workspace" and task.output_file == "/tmp/b1.out")
		local line = bottom_text(s, 100)
		assert(string.find(line, "1 in background · cargo test --workspace", 1, true), line)
		assert(not string.find(line, "ready", 1, true), line)
		-- When the tests pass it works on, without a prompt, then rests.
		t:wait_for(function()
			return s.status == "working"
		end)
		t:wait_for(function()
			return s.status == "idle" and s.unprompted == nil
		end)
		assert(#acp.running_tasks(s) == 0 and task.state == "completed")
		local rows: { string } = {}
		for _, entry in s.entries do
			local tool = entry.tool
			table.insert(rows, if tool then `{tool.status}:{tool.title}` else entry.kind)
		end
		assert(
			table.concat(rows, " ")
				== "user completed:cargo test completed:cargo test --workspace agent turn completed:cargo test --workspace agent turn",
			table.concat(rows, " ")
		)
		assert(string.find(bottom_text(s, 100), "ready", 1, true) ~= nil)
		acp.close(s)
	end
)

test("a task left in the background is stopped from its object", function(t)
	local core = require("@core")
	local s = assert(acp.start(FAKE, t:tempdir({})))
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(acp.send(s, "lingers") == nil)
	t:wait_for(function()
		return #acp.running_tasks(s) == 1
	end)
	local task = acp.running_tasks(s)[1]
	-- While it works on something else, it still shows as its own.
	s.status = "working"
	local line = bottom_text(s, 120)
	s.status = "idle"
	assert(string.find(line, "◌ 1 in background", 1, true), line)
	assert(string.find(line, "alt-b lists", 1, true), line)
	greed.run("agent-background")
	local listed = greed.view():buffer():text()
	assert(string.find(listed, "tail -f the log", 1, true), listed)
	t:keys("esc")
	local object = assert(core.objects.get(`agent-task:{s.id}/{task.id}`))
	assert(core.objects.inspect(object).description == "tail -f the log")
	local of_session = core.objects.related(assert(core.objects.get(`agent-session:{s.id}`)))
	assert(#of_session.background == 1 and of_session.background[1].id == object.id)
	local names: { string } = {}
	for _, action in core.objects.actions(object) do
		table.insert(names, action.name)
	end
	assert(
		table.find(names, "stop") and not table.find(names, "show output"),
		table.concat(names, " ")
	)
	-- Stopping asks you first; what it runs is this.
	greed.spawn(function()
		assert(acp.stop_task(s, task))
	end)
	t:wait_for(function()
		return #acp.running_tasks(s) == 0
	end)
	assert(task.state == "stopped", task.state)
	acp.close(s)
end)

test("an agent that doesn't take messages mid-turn gets them once its turn ends", function(t)
	local s = assert(acp.start(FAKE, t:tempdir({})))
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(acp.send(s, "slow") == nil)
	t:wait_for(function()
		return s.status == "working"
	end)
	assert(acp.send(s, "hello") == nil)
	assert(s.queued and s.queued[1] == "hello", "held until the turn ends")
	t:wait_for(function()
		local last = s.entries[#s.entries]
		return s.status == "idle"
			and last
			and last.kind == "turn"
			and s.queued == nil
			and #s.entries > 4
	end)
	acp.close(s)
end)

test("a turn the agent went on with by itself ends when it falls quiet, said or not", function(t)
	local session = require("../session")
	local quiet = session.QUIET_TURN
	session.QUIET_TURN = 200
	local s = assert(acp.start(FAKE, t:tempdir({})))
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(acp.send(s, "unended") == nil)
	t:wait_for(function()
		for _, entry in s.entries do
			if entry.kind == "agent" and entry.text == "Checked." then
				return true
			end
		end
		return false
	end)
	t:wait_for(function()
		return s.status == "idle" and s.unprompted == nil
	end)
	session.QUIET_TURN = quiet
	acp.close(s)
end)

test("a memory an agent proposes through its greed mcp is asked in its session", function(t)
	local agent = require("@agent")
	local s = start(t, t:tempdir({}))
	local caller: any = { kind = "socket", groups = {}, agent_session = s.asks_key }
	local path = agent.memory.personal_path()
	for _, answer in { "no", "once" } do
		local result: any = nil
		greed.spawn(function()
			local args = { text = "Use jj, not git", where = "personal" }
			result = agent.call("memory_propose", args, caller)
		end)
		local q = asked(t, s)
		assert(q.title == "Remember for every project: Use jj, not git", q.title)
		assert(agent.pending() == 0, "nothing to find in another file")
		q.answer:send(answer)
		t:wait_for(function()
			return result ~= nil
		end)
		assert((greed.fs.stat(path) ~= nil) == (answer == "once"), agent.as_text(result))
	end
	greed.fs.remove(path)
	acp.close(s)
end)

test("code an agent's greed mcp wants to run is asked in its session", function(t)
	local agent = require("@agent")
	local s = start(t, t:tempdir({}))
	-- Its connection is what a run may be allowed for.
	local caller: any =
		{ kind = "socket", groups = {}, agent_session = s.asks_key, connection = 4242 }
	local mode = greed.option.get("agent-eval")
	greed.option.set("agent-eval", "ask")
	for _, answer in { "no", "once", "always", "skipped" } do
		local result: any = nil
		greed.spawn(function()
			result = agent.call("eval", { code = "return 1 + 1" }, caller)
		end)
		if answer ~= "skipped" then
			local q = asked(t, s)
			assert(string.find(q.title, "this code to run", 1, true), q.title)
			assert(string.find(q.preview, "return 1 + 1", 1, true), q.preview)
			assert(#q.options == 3 and q.options[2].id == "always", "it may hold for the session")
			assert(#t:floats() == 0, "no popup")
			q.answer:send(answer)
		end
		t:wait_for(function()
			return result ~= nil
		end)
		-- After "always", it runs without asking.
		assert(result.isError == (answer == "no"), agent.as_text(result))
	end
	greed.option.set("agent-eval", mode)
	acp.close(s)
end)

test("changes an agent proposes are asked in its session too, and either side decides", function(t)
	local agent = require("@agent")
	local s = start(t, t:tempdir({}))
	local path = t:tempdir({ ["a.txt"] = "one two three\n" }) .. "/a.txt"
	greed.open(path)
	local buffer = greed.view():buffer()
	local function propose(old: string, new: string): () -> string?
		local answer: string? = nil
		greed.spawn(function()
			answer = agent.within_call(agent.new_call(nil, s.asks_key), function()
				return agent.propose(path, { { old_text = old, new_text = new } }, "numbers")
			end)
		end)
		return function()
			return answer
		end
	end
	-- Accepted in the chat, as the phone page does.
	local answer = propose("one", "1")
	local q = asked(t, s)
	assert(string.find(q.title, "^Accept the changes to .*a%.txt%?$"), q.title)
	assert(string.find(q.preview, "a%.txt\n%- one\n%+ 1$"), q.preview)
	assert(q.options[1].name == "Accept all" and q.options[2].name == "Reject all")
	q.answer:send("once")
	t:wait_for(function()
		return answer() ~= nil
	end)
	assert(buffer:text() == "1 two three\n", buffer:text())
	-- Rejected in the chat.
	answer = propose("two", "2")
	asked(t, s).answer:send("no")
	t:wait_for(function()
		return answer() ~= nil
	end)
	assert(buffer:text() == "1 two three\n", buffer:text())
	-- Decided in the editor, the question goes.
	answer = propose("three", "3")
	asked(t, s)
	t:run("proposal-accept-all")
	t:wait_for(function()
		return answer() ~= nil
	end)
	assert(buffer:text() == "1 two 3\n", buffer:text())
	t:wait_for(function()
		return question(s) == nil
	end)
	local last = s.entries[#s.entries]
	assert(last.kind == "permission" and last.chosen == "answered in the editor", last.chosen)
	acp.close(s)
end)

test(
	"a plugin an agent wants installed can be rejected in its session, and installed in the editor",
	function(t)
		local agent = require("@agent")
		local s = start(t, t:tempdir({}))
		local dir = t:tempdir()
		local dirs = table.clone(agent.dirs)
		agent.dirs.staging = dir .. "/staging"
		agent.dirs.plugins = dir .. "/plugins"
		agent.dirs.fallback = dir .. "/data/plugins"
		local function in_call(f: () -> string): () -> string?
			local said: string? = nil
			greed.spawn(function()
				said = agent.within_call(agent.new_call(nil, s.asks_key), f)
			end)
			return function()
				return said
			end
		end
		local tried = in_call(function()
			return (
				agent.try("hello", {
					["init.luau"] = 'require("@greed").command({ name = "hello", run = function() end })\nreturn {}\n',
				})
			)
		end)
		t:wait_for(function()
			return tried() ~= nil
		end)
		-- Rejected in the chat, as on the phone page: the review goes too.
		local said = in_call(function()
			return agent.install("hello")
		end)
		local q = asked(t, s)
		assert(string.find(q.title, "Install the plugin hello?", 1, true), q.title)
		assert(string.find(q.preview, 'plugin "hello"', 1, true), q.preview)
		assert(#q.options == 1 and q.options[1].name == "Reject", "only rejecting is offered")
		q.answer:send("no")
		t:wait_for(function()
			return said() ~= nil
		end)
		assert(said() == "the user rejected hello", said())
		t:wait_for(function()
			return #t:floats() == 0
		end)
		-- Installed in the editor, the question goes.
		said = in_call(function()
			return agent.install("hello")
		end)
		asked(t, s)
		t:wait_for(function()
			return #t:floats() > 0
		end)
		t:keys("a")
		t:wait_for(function()
			return said() ~= nil
		end)
		assert(string.find(said() :: string, "installed hello", 1, true), said())
		t:wait_for(function()
			return question(s) == nil
		end)
		agent.dirs.staging, agent.dirs.plugins, agent.dirs.fallback =
			dirs.staging, dirs.plugins, dirs.fallback
		acp.close(s)
	end
)

test("an agent whose greed mcp call waits on a page waits for you; stopping closes it", function(t)
	local agent = require("@agent")
	local s = start(t, t:tempdir({}))
	assert(acp.send(s, "wait") == nil)
	t:wait_for(function()
		return s.status == "working"
	end)
	local caller: any = { kind = "socket", groups = {}, agent_session = s.asks_key }
	local answers: any = nil
	greed.spawn(function()
		answers = agent.call("ask", { questions = { { id = "q", question = "Which?" } } }, caller)
	end)
	t:wait_for(function()
		return #t:floats() > 0
	end)
	local status = s.status
	assert(status == "waiting", status)
	local object = assert(core.objects.get(`agent-session:{s.id}`))
	local state = core.objects.inspect(object)
	assert(state.question == "a question to answer", tostring(state.question))
	assert(string.find(state.asked_by, "^question:"), tostring(state.asked_by))
	acp.cancel(s)
	t:wait_for(function()
		return answers ~= nil and s.status == "idle"
	end)
	assert(#t:floats() == 0, "the page went")
	acp.close(s)
end)

test("ctrl-c puts messages still queued back in the box, before what's typed", function(t)
	local s = start(t, t:tempdir({}))
	local view = greed.view()
	view:set_cursor(view:buffer():len())
	t:keys("i w a i t esc alt-enter")
	t:keys("i h e l l o alt-enter")
	assert(s.queued and s.queued[1] == "hello", "queued")
	session.queue(s, "Greed's word", true)
	t:keys("m o r e ctrl-c")
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(30)
	local box = transcript.prompt(greed.view():buffer())
	assert(box == "hello\n\nmore", box)
	assert(s.queued and #s.queued == 1 and s.queued[1] == "Greed's word", "not yours")
	acp.close(s)
end)

test("up in the box takes back what's still queued, then walks what was sent", function(t)
	local s = start(t, t:tempdir({}))
	local view = greed.view()
	view:set_cursor(view:buffer():len())
	t:keys("i w a i t esc alt-enter")
	t:keys("i h e l l o alt-enter")
	session.queue(s, "Greed's word", true)
	t:wait(30)
	assert(string.find(shown(), "  queued · up takes it back\n", 1, true), shown())
	t:keys("m o r e up")
	local box = transcript.prompt(greed.view():buffer())
	assert(box == "hello\n\nmore", box)
	assert(s.queued and #s.queued == 1 and s.queued[1] == "Greed's word", "not yours")
	t:wait(30)
	assert(string.find(shown(), "  queued\n", 1, true), "Greed's can't be taken back")
	-- Nothing of yours queued, up walks back through what you sent.
	transcript.set_prompt(greed.view():buffer(), "", greed.view())
	t:keys("up")
	local walked = transcript.prompt(greed.view():buffer())
	assert(walked == "wait", walked)
	acp.cancel(s)
	acp.close(s)
end)

test("a page a stopped agent's call asks for late never shows", function(t)
	local agent = require("@agent")
	local s = start(t, t:tempdir({}))
	assert(acp.send(s, "wait") == nil)
	t:wait_for(function()
		return s.status == "working"
	end)
	acp.cancel(s)
	t:wait_for(function()
		return s.status == "idle"
	end)
	local caller: any = { kind = "socket", groups = {}, agent_session = s.asks_key }
	local answers: any = nil
	greed.spawn(function()
		answers = agent.call("ask", { questions = { { id = "q", question = "Which?" } } }, caller)
	end)
	t:wait_for(function()
		return answers ~= nil
	end)
	assert(#t:floats() == 0 and s.status == "idle", s.status)
	acp.close(s)
end)

test("space i q goes to a question an agent asks in its chat", function(t)
	local s = start(t, t:tempdir({}))
	local chat = greed.view():buffer()
	greed.spawn(function()
		session.ask(s, "Run cargo test", "execute", session.ONCE, nil, true)
	end)
	t:wait_for(function()
		return s.status == "waiting"
	end)
	t:wait(50)
	t:buffer("|elsewhere")
	assert(greed.view():buffer() ~= chat)
	t:keys("space i q")
	assert(greed.view():buffer() == chat, "in its chat")
	acp.choose(s, "no")
	acp.close(s)
end)

test("an agent that went on by itself still rests in the end after waiting for you", function(t)
	local agent = require("@agent")
	local before = session.QUIET_DONE
	session.QUIET_DONE = 300
	local s = start(t, t:tempdir({}))
	assert(acp.send(s, "after") == nil)
	t:wait_for(function()
		return s.entries[#s.entries].kind == "agent"
	end)
	local wait: agent.Wait = { what = "code to approve" }
	session.wait(s, wait, agent.new_call())
	t:wait(700)
	local while_asked: string = s.status
	session.waited(s, wait)
	local after: string = s.status
	assert(while_asked == "waiting" and after == "working", `{while_asked}, then {after}`)
	t:wait_for(function()
		return s.status == "idle"
	end)
	session.QUIET_DONE = before
	acp.close(s)
end)

test(
	"a message sent while a resting agent waits for you leaves it working once answered",
	function(t)
		local agent = require("@agent")
		local mid: acp.Agent = table.clone(FAKE)
		mid.name = "fake-mid"
		mid.mid_turn = true
		acp.register(mid)
		local s = assert(acp.start(mid, t:tempdir({})))
		t:wait_for(function()
			return s.status == "idle"
		end)
		local wait: agent.Wait = { what = "code to approve" }
		session.wait(s, wait, agent.new_call())
		assert(acp.send(s, "wait") == nil)
		t:wait_for(function()
			return s.prompting == 1
		end)
		session.waited(s, wait)
		assert(s.status == "working", s.status)
		acp.close(s)
	end
)

test("an agent works in the folders you added as in the project", function(t)
	local root =
		t:tempdir({ ["repo/a.txt"] = "a\n", ["lib/b.txt"] = "b\n", ["lib/.git/x"] = "x\n" })
	local dir, lib = `{root}/repo`, greed.fs.real(`{root}/lib`)
	local core = require("@core")
	assert(core.project.add_folder(lib, dir))
	acp.register({
		name = "taking",
		title = "Taking",
		commands = { { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh`, "folders" } },
	})
	-- One that takes folders gets them, and another isn't sent any.
	local given: { [string]: string } = { taking = lib, fake = "none" }
	for name, gets in given do
		local s: any = assert(acp.start(assert(acp.installed(name)), dir))
		acp.show(s)
		t:wait_for(function()
			return s.status == "idle"
		end)
		send(t, s, "folders")
		local said = false
		for _, entry in s.entries do
			said = said or entry.text == `folders: {gets}`
		end
		assert(said, `{name} gets {gets}`)
		acp.close(s)
	end
	local s = start(t, dir)
	send(t, s, "edit ../lib/b.txt")
	asked(t, s).answer:send("yes")
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(greed.fs.read(`{lib}/b.txt`) == "edited\n", "asked once, as in the project")
	-- The repository's own files there aren't its to use.
	send(t, s, "edit ../lib/.git/x")
	asked(t, s).answer:send("yes")
	local again = asked(t, s)
	assert(string.find(again.title, "the repository's own files", 1, true), again.title)
	again.answer:send("no")
	t:wait_for(function()
		return s.status == "idle"
	end)
	-- Taken out, it asks again.
	assert(core.project.remove_folder(lib, dir))
	send(t, s, "edit ../lib/b.txt")
	asked(t, s).answer:send("yes")
	again = asked(t, s)
	assert(string.find(again.title, "outside the project", 1, true), again.title)
	again.answer:send("no")
	t:wait_for(function()
		return s.status == "idle"
	end)
	acp.close(s)
end)

test("an agent that isn't signed in says how to sign in", function()
	local agents = require("../agents")
	local why = agents.why_failed("claude", "Authentication required")
	assert(
		why
			== "Claude Code isn't signed in: run claude in a terminal and type /login, then send again",
		why
	)
	assert(agents.why_failed("claude", "rate limited") == "rate limited")
	local other = agents.why_failed("nobody", "Authentication required")
	assert(other == "nobody isn't signed in: sign in to it, then send again", other)
end)
