local test = require("@greed/test")
local greed = require("@greed")
local core = require("@core")
local agent = require("@agent")

local function tool(name: string): agent.Tool
	for _, found in agent.tools() do
		if found.name == name then
			return found
		end
	end
	error(`no tool {name}`)
end

local function run(name: string, args: { [string]: any }?): any
	return tool(name).run(args or {}, agent.caller())
end

-- A kind of ticket for the tests, with an action that records it ran.
local closed: string? = nil
local function tickets()
	local function ticket(key: string): core.Object
		return { kind = "ticket", id = `ticket:{key}`, label = `ticket {key}`, value = key }
	end
	core.objects.kind({
		name = "ticket",
		doc = "A ticket",
		list = function()
			return { ticket("A-1"), ticket("A-2"), ticket("B-1") }
		end,
		get = function(key)
			return if key == "A-1" or key == "A-2" or key == "B-1" then ticket(key) else nil
		end,
		inspect = function(key)
			return { status = if closed == key then "closed" else "open", view = greed.view() }
		end,
		relations = function(key)
			return { blocks = if key == "A-1" then { ticket("A-2") } else {} }
		end,
	})
	core.actions.action({
		kind = "ticket",
		name = "close",
		doc = "Close it",
		run = function(target)
			closed = target.value
		end,
	})
end

test("the object tools are always offered, and act asks first", function()
	for _, name in { "objects", "inspect", "act" } do
		assert(tool(name).group == nil, `{name} is in no group`)
	end
	assert(not agent.asks(tool("objects")) and not agent.asks(tool("inspect")))
	assert(agent.asks(tool("act")), "act does more than read")
end)

test(
	"objects lists the kinds, a kind's objects with a filter, and an object's relations",
	function()
		tickets()
		local kinds = run("objects")
		local counts = {}
		for _, kind in kinds.kinds do
			counts[kind.kind] = kind.count
		end
		assert(counts.ticket == 3 and counts.buffer ~= nil, greed.json.encode(counts))
		local some = run("objects", { kind = "ticket", filter = "a-", limit = 1 })
		assert(#some.objects == 1 and some.total == 2, greed.json.encode(some))
		assert(some.objects[1].id == "ticket:A-1")
		local related = run("objects", { related_to = "ticket:A-1" })
		assert(related.blocks.objects[1].id == "ticket:A-2", greed.json.encode(related))
	end
)

test("inspect gives an object's state as plain data, its relations and actions", function()
	tickets()
	local seen = run("inspect", { id = "ticket:A-1" })
	assert(seen.state.status == "open" and type(seen.state.view) == "string", "handles as text")
	assert(seen.related.blocks.total == 1)
	assert(seen.actions[1].name == "close" and seen.actions[1].doc == "Close it")
	local ok, err = pcall(run, "inspect", { id = "ticket:Z-9" })
	assert(not ok and string.find(tostring(err), "no object ticket:Z-9", 1, true), tostring(err))
end)

test(
	"act runs an action on the object and gives back its state; it names the actions there are",
	function()
		tickets()
		local done = run("act", { id = "ticket:B-1", action = "close" })
		assert(closed == "B-1" and done.state.status == "closed", greed.json.encode(done.state))
		local ok, err = pcall(run, "act", { id = "ticket:B-1", action = "fly" })
		assert(not ok and string.find(tostring(err), "it has close", 1, true), tostring(err))
	end
)

test("act on several ids asks about a destroying one each, and says which the user ran", function(t)
	tickets()
	local deleted: { string } = {}
	core.actions.action({
		kind = "ticket",
		name = "delete",
		danger = true,
		run = function(target)
			table.insert(deleted, target.value)
		end,
	})
	t:buffer("|x")
	local result: any = nil
	greed.spawn(function()
		result = run("act", { ids = { "ticket:A-1", "ticket:A-2" }, action = "delete" })
	end)
	-- On a busy machine the call may give the editor a turn before the
	-- question shows.
	t:wait_for(function()
		return string.find(table.concat(t:floats(), "\n"), "delete ticket A-1", 1, true) ~= nil
	end)
	-- The user keeps A-1 and deletes A-2.
	t:keys("n y")
	t:wait_for(function()
		return result ~= nil
	end)
	assert(#deleted == 1 and deleted[1] == "A-2", table.concat(deleted, ","))
	assert(result.on[1] == "ticket:A-2" and result.declined[1] == "ticket:A-1")
end)

test("a risky tool call waits for the user's yes, and says so when it doesn't get it", function(t)
	local ran: { string } = {}
	agent.tool({
		name = "frob",
		description = "Frobs",
		kind = "execute",
		danger = function(args)
			return if args.hard then "frobs hard" else nil
		end,
		run = function(args)
			table.insert(ran, if args.hard then "hard" else "soft")
			return "frobbed"
		end,
	})
	t:buffer("|x")
	local soft = agent.call("frob", { hard = false }, agent.caller())
	assert(not soft.isError and ran[1] == "soft", "a safe call runs")
	local result: any = nil
	greed.spawn(function()
		result = agent.call("frob", { hard = true }, agent.caller())
	end)
	t:wait_for(function()
		return string.find(table.concat(t:floats(), "\n"), "frobs hard", 1, true) ~= nil
	end)
	t:keys("esc")
	t:wait_for(function()
		return result ~= nil
	end)
	assert(result.isError and #ran == 1, agent.as_text(result))
	greed.spawn(function()
		result = agent.call("frob", { hard = true }, agent.caller())
	end)
	t:keys("enter")
	t:wait_for(function()
		return #ran == 2
	end)
	assert(ran[2] == "hard")
end)

test("greed ctl an agent runs gets a shell's tools, and any change it makes asks", function(t)
	local ran = 0
	agent.tool({
		name = "tweak",
		description = "Tweaks",
		kind = "edit",
		run = function()
			ran += 1
			return "tweaked"
		end,
	})
	agent.tool({
		name = "peek",
		description = "Peeks",
		shell_only = true,
		run = function()
			return "peeked"
		end,
	})
	t:buffer("|x")
	-- What `greed ctl` gets when an agent runs it: a shell's caller, but not
	-- yours.
	local agents: agent.Caller = { kind = "shell", groups = {} }
	assert(not agent.from_shell(agents))
	local peeked = agent.call("peek", {}, agents)
	assert(not peeked.isError, "a shell's tools are there, like its hooks'")
	local result: any = nil
	greed.spawn(function()
		result = agent.call("tweak", {}, agents)
	end)
	t:wait_for(function()
		return string.find(table.concat(t:floats(), "\n"), "greed ctl", 1, true) ~= nil
	end)
	t:keys("esc")
	t:wait_for(function()
		return result ~= nil
	end)
	assert(result.isError and ran == 0, agent.as_text(result))
	greed.spawn(function()
		result = agent.call("tweak", {}, agents)
	end)
	t:keys("enter")
	t:wait_for(function()
		return ran == 1
	end)
end)

test("agents find commands by what they do and run one, its arguments checked", function(t)
	local greeted: string? = nil
	greed.command({
		name = "test-greet",
		doc = "Greets someone by name",
		args = {
			{ name = "who", type = "string" },
			{ name = "times", type = "number", optional = true },
		},
		run = function(ctx)
			greeted = `{ctx.values.who} x{ctx.values.times or 1}`
		end,
	})
	local found = run("commands", { query = "greets someone" })
	assert(type(found) == "table" and found[1].name == "test-greet", greed.json.encode(found))
	assert(
		found[1].usage == "test-greet WHO [TIMES]" or string.find(found[1].usage, "WHO", 1, true),
		found[1].usage
	)
	assert(found[1].args[2] == "times number optional", greed.json.encode(found[1].args))
	run("run_command", { name = "test-greet", args = { "you", "2" } })
	assert(greeted == "you x2", tostring(greeted))
	local ok, err = pcall(run, "run_command", { name = "test-greet", args = { "you", "lots" } })
	assert(not ok and string.find(tostring(err), "isn't a number", 1, true), tostring(err))
	local danger = assert(tool("run_command").danger)
	assert(danger({ name = "quit-session" }) ~= nil, "quitting asks")
	assert(danger({ name = "web-pair" }) ~= nil, "pairing a phone asks")
	assert(danger({ name = "project-trust" }) ~= nil, "trusting a project asks")
	for _, name in
		{ "proposal-accept", "proposal-accept-all", "plugin-review-accept", "agent-choice-pick" }
	do
		assert(danger({ name = name }), `{name} answers for you`)
	end
	assert(danger({ name = "test-greet" }) == nil)
	core.risk.editor_command("test-greet", "greets everyone you know")
	assert(
		danger({ name = "test-greet" }) == "test-greet greets everyone you know",
		"a plugin says so"
	)
end)

test("an agent setting an option a plugin calls risky asks, however it's written", function()
	local danger = assert(tool("run_command").danger)
	assert(danger({ name = "set", args = { "text-width", "90" } }) == nil)
	core.risk.option("text-width", "changes the width")
	for _, typed in { "text-width 90", "text-width=90", "wrap text-width=90", "notext-width" } do
		local why = danger({ name = "set", args = string.split(typed, " ") })
		assert(why == "set changes the width", `{typed}: {why}`)
	end
	assert(danger({ name = "toggle-option", args = { "text-width" } }), "toggling too")
	assert(danger({ name = "set", args = { "wrap" } }) == nil, "others don't")
	-- What code needs a capability to set, an agent asks about.
	for _, typed in
		{ "terminal-shell /tmp/x", "web-serve", "noweb-serve", "web-page=https://x.example" }
	do
		local why = danger({ name = "set", args = string.split(typed, " ") })
		assert(why and string.find(why, "capability", 1, true), `{typed}: {why}`)
	end
	-- And what decides who's asked, or who agents listen to.
	for _, option in { "hub-session", "agent-auto", "agent-auto-rules", "remote-matrix-user" } do
		assert(danger({ name = "set", args = { option, "x" } }), option)
	end
	assert(danger({ name = "agent-auto" }) and danger({ name = "agent-mode" }), "by command too")
	assert(danger({ name = "set" }) == nil)
end)

-- A file pane, and beside it an agent's chat pane that has focus.
local function chat_beside_file(t: any): (greed.View, greed.View)
	local dir = t:tempdir({ ["a.txt"] = "a\n", ["b.txt"] = "b\n" })
	greed.open(dir .. "/a.txt")
	local file = greed.view():split("down", greed.load(dir .. "/b.txt"))
	file:focus()
	t:wait(0)
	local chat = file:split("right", greed.create_buffer("agent-transcript", ""))
	chat:focus()
	t:wait(0)
	return file, chat
end

test("run_command acts on the file pane you were in, not the agent's chat", function(t)
	local file, chat = chat_beside_file(t)
	run("run_command", { name = "pane-close" })
	assert(not file:valid(), "the file pane closed")
	assert(chat:valid() and greed.view() == chat, "the chat stays, and keeps focus")
end)

test("run_command runs in the view given by id", function(t)
	local file, chat = chat_beside_file(t)
	local other = greed.tab.current().panes[1]
	assert(other ~= file and other ~= chat)
	run("run_command", { name = "pane-close", view = `view:{other:id()}` })
	assert(not other:valid() and file:valid() and chat:valid())
	local ok, err = pcall(run, "run_command", { name = "pane-close", view = "buffer:1" })
	assert(not ok and string.find(tostring(err), "view", 1, true), tostring(err))
end)

test("act closes a view by its id, and a buffer, refusing over unsaved changes", function(t)
	local file, chat = chat_beside_file(t)
	local float = greed.float(greed.create_buffer("scratch", "output"))
	chat:focus()
	run("act", { id = `view:{float:id()}`, action = "close" })
	assert(not float:valid() and chat:valid(), "the float closed")
	run("act", { id = `view:{file:id()}`, action = "close" })
	assert(not file:valid() and chat:valid(), "the pane closed")
	local buffer = greed.view():buffer()
	local edited = greed.tab.current().panes[1]:buffer()
	edited:edit(function(e)
		e:insert(0, "x")
	end)
	local ok, err = pcall(run, "act", { id = `buffer:{edited:id()}`, action = "close" })
	assert(not ok and string.find(tostring(err), "unsaved changes", 1, true), tostring(err))
	assert(edited:valid() and buffer:valid())
end)

test("commands matches each word of the query, those matching most first", function()
	greed.command({ name = "test-zork-frob", doc = "Zorks the frob", run = function() end })
	greed.command({ name = "test-zork", doc = "Zorks it", run = function() end })
	local found = run("commands", { query = "frob zork" })
	assert(type(found) == "table", tostring(found))
	assert(
		found[1].name == "test-zork-frob" and found[2].name == "test-zork",
		greed.json.encode(found)
	)
	assert(type(run("commands", { query = "zzqx wwqy" })) == "string", "nothing found")
end)

test("run_command says the view it ran in and, when they changed, the views now", function(t)
	local file, chat = chat_beside_file(t)
	local said = run("run_command", { name = "pane-close" })
	assert(string.find(said, `ran pane-close in view:{file:id()} b.txt (pane)`, 1, true), said)
	assert(string.find(said, "views now: ", 1, true), said)
	assert(string.find(said, `view:{chat:id()} agent-transcript (pane)`, 1, true), said)
	local views = assert(string.match(said, "views now: (.*)$"))
	assert(not string.find(views, `view:{file:id()} `, 1, true), said)
	greed.command({ name = "test-quiet", doc = "Does nothing", run = function() end })
	said = run("run_command", { name = "test-quiet" })
	assert(not string.find(said, "views now", 1, true), said)
end)

test("run_command's question names the view a closing command would run in", function(t)
	local file = chat_beside_file(t)
	local danger = assert(tool("run_command").danger)
	local why = assert(danger({ name = "pane-close" }))
	assert(string.find(why, `view:{file:id()} b.txt (pane)`, 1, true), why)
end)

test("objects lists panels too, and act names what it ran on and the views now", function(t)
	t:buffer("|x")
	local panel = greed.panel(greed.create_buffer("agent-transcript", ""), { side = "right" })
	local listed = run("objects", { kind = "view", filter = "panel" })
	assert(listed.objects[1].id == `view:{panel:id()}`, greed.json.encode(listed))
	assert(listed.objects[1].label == "agent-transcript (panel)", listed.objects[1].label)
	local done = run("act", { id = `view:{panel:id()}`, action = "close" })
	assert(not panel:valid() and done.gone, greed.json.encode(done))
	assert(done.targets[1] == `view:{panel:id()} agent-transcript (panel)`, greed.json.encode(done))
	assert(type(done.views_now) == "string", greed.json.encode(done))
	assert(not string.find(done.views_now, "panel", 1, true), done.views_now)
end)

test("the popup for a risky call shows all it would do: its preview, or every argument", function(t)
	local note = "line one\nline two, which goes on well past where any title is clipped"
	agent.tool({
		name = "post_note",
		description = "Posts a note",
		kind = "execute",
		danger = function()
			return "posts it"
		end,
		preview = function(args)
			return `To {args.to}:\n\n> {string.gsub(args.text, "\n", "\n> ")}`
		end,
		run = function()
			return "posted"
		end,
	})
	agent.tool({
		name = "post_plain",
		description = "Posts plainly",
		kind = "execute",
		danger = function()
			return "posts it"
		end,
		run = function()
			return "posted"
		end,
	})
	t:buffer("|x")
	local result: any = nil
	greed.spawn(function()
		result = agent.call("post_note", { to = "ops", text = note }, agent.caller())
	end)
	local shown = ""
	t:wait_for(function()
		shown = table.concat(t:floats(), "\n")
		return string.find(shown, "To ops", 1, true) ~= nil
	end)
	assert(
		string.find(
			shown,
			"> line two, which goes on well past where any title is clipped",
			1,
			true
		),
		shown
	)
	t:keys("esc")
	t:wait_for(function()
		return result ~= nil
	end)
	result = nil
	greed.spawn(function()
		result = agent.call("post_plain", { to = "ops", text = note }, agent.caller())
	end)
	t:wait_for(function()
		shown = table.concat(t:floats(), "\n")
		return string.find(shown, "text:", 1, true) ~= nil
	end)
	assert(
		string.find(shown, "line two, which goes on well past where any title is clipped", 1, true),
		shown
	)
	assert(string.find(shown, "to:\n```\nops", 1, true), shown)
	t:keys("esc")
	t:wait_for(function()
		return result ~= nil
	end)
end)

test(
	"the question about an agent's action goes when its call is taken back, running nothing",
	function(t)
		local registry = require("../registry")
		local actions = require("@core").actions
		local ran = 0
		actions.action({
			kind = "test-taken-back",
			name = "wipe",
			danger = true,
			run = function()
				ran += 1
			end,
		})
		local wipe = actions.for_kind("test-taken-back")[1]
		t:buffer("|x")
		local heard: { string } = {}
		registry.on_wait(function(_, wait, over)
			table.insert(heard, `{wait.what}: {over}`)
		end)
		local call = registry.new_call()
		local chosen: { any }? = nil
		greed.spawn(function()
			chosen = registry.within_call(call, function()
				local target = { kind = "test-taken-back", label = "dev", value = "dev" }
				return actions.run_all(wipe, { target }, "agent")
			end)
		end)
		assert(greed.view():float_spec(), "asked")
		registry.cancel_call(call)
		t:wait_for(function()
			return chosen ~= nil
		end)
		assert(#t:floats() == 0 and ran == 0 and #assert(chosen) == 0, "gone, none ran")
		local told = table.concat(heard, ", ")
		assert(told == "wipe dev: false, wipe dev: true", told)
		-- With the first of several allowed already, it doesn't run either.
		call = registry.new_call()
		chosen = nil
		greed.spawn(function()
			chosen = registry.within_call(call, function()
				local first = { kind = "test-taken-back", label = "dev", value = "dev" }
				local second = { kind = "test-taken-back", label = "prod", value = "prod" }
				return actions.run_all(wipe, { first, second }, "agent")
			end)
		end)
		t:keys("y")
		assert(#t:floats() == 1 and chosen == nil, "asks about the second")
		registry.cancel_call(call)
		t:wait_for(function()
			return chosen ~= nil
		end)
		assert(ran == 0, "none ran")
	end
)

test("a suggested action runs with the cursor on its object, wherever it was", function(t)
	t:buffer("|one\ntwo\n")
	local line: number? = nil
	core.objects.kind({
		name = "test-line",
		get = function(key)
			return {
				kind = "test-line",
				id = `test-line:{key}`,
				label = key,
				value = key,
				buffer = greed.view():buffer(),
				from = 4,
			}
		end,
	})
	core.actions.action({
		kind = "test-line",
		name = "mark",
		doc = "Mark the line under the cursor",
		run = function()
			line = greed.view():buffer():line_of(greed.view():cursor())
		end,
	})
	local said: any = nil
	greed.spawn(function()
		said = run("suggest_action", { id = "test-line:two", action = "mark", why = "it matters" })
	end)
	local asked = assert(core.questions.list()[1], "you're asked")
	assert(asked.why == "Mark the line under the cursor", tostring(asked.why))
	t:keys("y")
	t:wait(10)
	assert(line == 1, tostring(line))
	assert(said == "the user said yes: mark ran on test-line:two", tostring(said))
	local ok, why =
		pcall(run, "suggest_action", { id = "test-line:two", action = "nope", why = "x" })
	assert(not ok and string.find(tostring(why), "has no action nope", 1, true), tostring(why))
end)

test("another session suggests an action here with methods only you may call", function(t)
	t:buffer("|x")
	local got: string? = nil
	core.objects.kind({
		name = "test-note",
		get = function(key)
			return { kind = "test-note", id = `test-note:{key}`, label = key, value = key }
		end,
	})
	core.actions.action({
		kind = "test-note",
		name = "write",
		asks = { { name = "text", doc = "What to write" } },
		run = function(_target, given)
			got = given.text
		end,
	})
	local function call(method: string, params: any, client: string?): (boolean, any)
		return pcall(
			require("../objects").methods[method],
			{
				id = 0,
				method = method,
				params = params,
				client = client or "shell",
			} :: any
		)
	end
	local args = { id = "test-note:a", action = "write", with = { text = "hi" }, why = "asked" }
	for _, method in { "object/list", "object/inspect", "object/suggestion", "object/run" } do
		for _, client in { "socket", "agent_shell", "ide" } do
			assert(not call(method, args, client), `{method} from {client}`)
		end
	end
	assert(got == nil, "nothing ran")
	local ok, found = call("object/inspect", args)
	assert(ok and found.label == "a", tostring(found))
	local asked, question = call("object/suggestion", args)
	assert(asked and question.title == "An agent asks to write a", tostring(question))
	assert(string.find(question.shows, "text:\nhi\n\nWhy: asked", 1, true), question.shows)
	assert(got == nil and #core.questions.list() == 0, "only the question is given")
	-- It runs as it was asked about, or not at all: not without a question,
	-- not with another text, and not once the session started again.
	local function run_as(changed: { [string]: any }, started: string?): (boolean, any)
		local given: { [string]: any } = table.clone(args) :: any
		for key, value in changed do
			given[key] = value
		end
		given.asked = table.clone(question)
		given.asked.started = started or question.started
		return call("object/run", given)
	end
	assert(not call("object/run", args))
	local _, other = run_as({ with = { text = "bye" } })
	assert(other.failed)
	local _, changed = run_as({}, "before")
	assert(string.find(tostring(changed.failed), "changed since", 1, true), tostring(changed))
	assert(got == nil, "nothing ran")
	local _, ran = run_as({})
	assert(ran.done and ran.answer == true, tostring(ran.failed))
	assert(got == "hi", tostring(got))
	assert(core.actions.history("test-note:a")[1].by == "agent", "it's the agent's")
	local fine, why = call("object/suggestion", { id = "test-note:a", action = "write", why = "x" })
	assert(not fine and string.find(tostring(why), "needs text", 1, true), tostring(why))
end)
