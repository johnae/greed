local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local agent = require("@agent")
local core = require("@core")
local assistant = require("@assistant")
local models: any = require("@models")

-- Stands in for the model: each turn returns the next of `turns`; the
-- requests it got are kept.
local function script(turns: { any }): { any }
	local asked: { any } = {}
	models.check = function(): string?
		return nil
	end
	models.turn = function(_role, request, on_text): (any, string?)
		table.insert(asked, {
			said = table.clone(request.said),
			tools = request.tools,
			system = request.system,
		})
		local turn = turns[#asked] or { text = "", calls = {}, stop = "done" }
		if on_text and turn.text ~= "" then
			on_text(turn.text)
		end
		return turn, nil
	end
	return asked
end

-- Runs the action `name` of `object` as picking it does, typing `typed`.
local function act_on(t: test.TestContext, object: any, name: string, typed: string)
	greed.spawn(core.objects.act, object, name)
	t:type(typed)
	t:keys("enter")
	t:wait(50)
end

test(
	"asking an agent about an object: it gets it, only looks, and goes on when asked again",
	function(t)
		local dir = t:tempdir({ ["notes.txt"] = "the disk is full" })
		greed.open(dir .. "/notes.txt")
		local object = assert(core.objects.get(`buffer:{greed.view():buffer():id()}`), "the buffer")
		local asked = script({
			{ text = "It says the disk is full.", calls = {}, stop = "done" },
			{ text = "Since today.", calls = {}, stop = "done" },
		})
		local before = #acp.sessions()
		act_on(t, object, "ask an agent", "what is this?")
		assert(#acp.sessions() == before + 1, "a conversation of its own")
		local s = acp.sessions()[before + 1]
		t:wait_for(function(): boolean
			return #asked == 1 and s.status == "idle"
		end)
		local said = greed.json.encode(asked[1].said)
		assert(string.find(said, object.id, 1, true), "it gets the object: " .. said)
		assert(string.find(said, "what is this?", 1, true), "and the question")
		local names: { [string]: boolean } = {}
		for _, offered in asked[1].tools do
			names[offered.name] = true
		end
		assert(names.inspect and names.objects and names.suggest_action, "it looks and suggests")
		for _, name in
			{ "act", "run_command", "edit_file", "write_file", "bash", "shell_run", "web_fetch" }
		do
			assert(not names[name], `it has {name}`)
		end
		local shown = ""
		for _, entry in s.entries do
			if entry.kind == "user" then
				shown = entry.text or ""
			end
		end
		assert(
			string.find(shown, "^what is this%?"),
			"the transcript shows your question: " .. shown
		)
		assert(string.find(said, "<untrusted-", 1, true), "what it says is data: " .. said)
		act_on(t, object, "ask an agent", "since when?")
		t:wait_for(function(): boolean
			return #asked == 2
		end)
		assert(#acp.sessions() == before + 1, "the same conversation")
		acp.close(s)
	end
)

test("an agent asked about an object suggests an action, which runs on your yes", function(t)
	local poked = 0
	core.objects.kind({
		name = "test-thing",
		get = function(key)
			return { kind = "test-thing", id = `test-thing:{key}`, label = key, value = key }
		end,
	})
	core.actions.action({
		kind = "test-thing",
		name = "poke",
		run = function()
			poked += 1
		end,
	})
	local asked = script({
		{
			text = "",
			calls = {
				{
					id = "c1",
					name = "suggest_action",
					input = { id = "test-thing:disk", action = "poke", why = "it's stuck" },
				},
			},
			stop = "tools",
		},
		{ text = "Done.", calls = {}, stop = "done" },
	})
	t:buffer("|x")
	local object = assert(core.objects.get("test-thing:disk"))
	act_on(t, object, "ask an agent", "why is it slow?")
	t:wait_for(function(): boolean
		return #core.questions.list() > 0
	end)
	local question = core.questions.list()[1]
	assert(question, "you're asked")
	assert(string.find(question.title, "poke disk", 1, true), question.title)
	assert(poked == 0, "not before your yes")
	t:keys("y")
	t:wait_for(function(): boolean
		return #asked == 2
	end)
	assert(poked == 1, tostring(poked))
	local heard = greed.json.encode(asked[2].said)
	assert(string.find(heard, "the user said yes", 1, true), heard)
	acp.close(acp.sessions()[#acp.sessions()])
end)

-- Puts `fakes` in place of `of`'s functions while `f` runs.
local function with(of: any, fakes: { [string]: any }, f: () -> ())
	local before = {}
	for name, fake in fakes do
		before[name] = of[name]
		of[name] = fake
	end
	local ok, err: any = pcall(f :: any)
	for name, old in before do
		of[name] = old
	end
	if not ok then
		error(err, 0)
	end
end

core.objects.kind({
	name = "test-letter",
	personal = true,
	outside = "letters",
	get = function(key)
		return { kind = "test-letter", id = `test-letter:{key}`, label = key, value = key }
	end,
})

test("what's yours is asked of the assistant, and its answer shows here", function(t)
	t:buffer("|x")
	local letter = assert(core.objects.get("test-letter:bea"))
	local started: { string } = {}
	local calls: { any } = {}
	local tells: ((any) -> ())? = nil
	local ends: ((string?) -> ())? = nil
	local follows = 0
	local killed = false
	local asking: { any } = {}
	local unready = 2
	local function call(place: any, method: string, params: any): (any, string?)
		table.insert(calls, { session = place.session, method = method, params = params })
		if method == "assistant/ready" then
			unready -= 1
			if unready >= 0 then
				return nil, "unknown method assistant/ready"
			end
			return true, nil
		end
		return { id = "agent-session:7" }, nil
	end
	local before = #acp.sessions()
	with(assistant, {
		RETRY = 1,
		start = function(session: string): (boolean?, string?)
			table.insert(started, session)
			return true, nil
		end,
	}, function()
		with(assistant.reach, { call = call }, function()
			with(assistant.view, {
				call = call,
				DRAW = 1,
				status = function()
					return {
						agents = {
							{ id = "agent-session:6", asked_by = "question:0" },
							{ id = "agent-session:7", asked_by = "question:1" },
						},
						asking = asking,
					}
				end,
				stream = function(_, args, on_value, on_end)
					assert(args[1] == "follow" and args[2] == "agent-session:7", args[2])
					follows += 1
					tells, ends = on_value, on_end
					return {
						kill = function()
							killed = true
						end,
					}, nil
				end,
			}, function()
				act_on(t, letter, "ask an agent", "what do they want?")
				t:wait_for(function(): boolean
					return tells ~= nil
				end)
				assert(#acp.sessions() == before, "nothing starts in this session")
				assert(started[1] == "assistant.service", tostring(started[1]))
				local ask = calls[#calls]
				assert(ask.method == "assistant/ask" and #calls == 4, tostring(ask.method))
				assert(ask.params.question == "what do they want?")
				assert(ask.params.about.id == "test-letter:bea")
				assert(
					string.find(ask.params.about.known, "test-letter:bea", 1, true),
					"what it is"
				)

				local view = greed.view()
				assert(view:buffer():kind() == "assistant", view:buffer():kind())
				local tell = assert(tells)
				tell({
					from = 1,
					count = 2,
					entries = {
						{ kind = "user", text = "what do they want?" },
						{ kind = "agent", text = "Lunch" },
					},
					session = { status = "working" },
				})
				-- The answer goes on: only its entry comes again.
				tell({
					from = 2,
					count = 2,
					entries = { { kind = "agent", text = "Lunch on Friday." } },
					session = { status = "idle" },
				})
				t:wait(30)
				local text = view:buffer():text()
				assert(string.find(text, "**You:** what do they want?", 1, true), text)
				assert(string.find(text, "\nLunch on Friday.\n", 1, true), text)
				assert(not string.find(text, "Lunch\n", 1, true), "replaced: " .. text)
				assert(string.find(text, "enter asks more", 1, true), text)

				t:keys("enter")
				t:type("which Friday?")
				t:keys("enter")
				t:wait(20)
				local more = calls[#calls]
				assert(more.method == "agent/send" and more.params.text == "which Friday?")

				asking = {
					{ id = "question:0", title = "Another agent asks", questions = {} },
					{ id = "question:1", title = "An agent asks to reply", questions = {} },
				}
				tell({ from = 3, count = 2, entries = {}, session = { status = "waiting" } })
				t:wait(30)
				text = view:buffer():text()
				assert(string.find(text, "● An agent asks to reply", 1, true), text)
				assert(not string.find(text, "Another agent asks", 1, true), text)

				-- What the conversation itself asks is answered here too.
				asking = {}
				tell({
					from = 3,
					count = 3,
					entries = {
						{
							kind = "permission",
							permission = {
								id = "p1",
								title = "Read ~/notes",
								options = {
									{ id = "once", name = "Allow", kind = "allow_once" },
									{ id = "no", name = "Reject", kind = "reject_once" },
								},
							},
						},
					},
					session = { status = "waiting" },
				})
				t:wait(30)
				t:keys("a")
				t:wait(20)
				t:keys("enter")
				t:wait(20)
				local answer = calls[#calls]
				assert(answer.method == "agent/answer", answer.method)
				assert(answer.params.question == "p1" and answer.params.option == "once")
				tell({ from = 3, count = 2, entries = {}, session = { status = "idle" } })

				-- Its session goes: nothing more is sent, and asking again
				-- follows the conversation there is then.
				asking = {}
				assert(ends)("the session ended")
				t:wait(30)
				text = view:buffer():text()
				assert(string.find(text, "the session ended · o goes", 1, true), text)
				local sent = #calls
				t:keys("enter")
				t:wait(10)
				assert(#calls == sent and #t:floats() == 0, "there's no asking more")
				assistant.view.open({ session = "assistant.service" }, "agent-session:7", "Again")
				assert(follows == 2 and greed.view() == view, "followed again, in its panel")
				assert(tells)({
					from = 1,
					count = 1,
					entries = { { kind = "agent", text = "Hello again." } },
					session = { status = "idle" },
				})
				t:wait(30)
				text = view:buffer():text()
				assert(string.find(text, "^Hello again%."), "from its start: " .. text)
				assert(string.find(text, "enter asks more", 1, true), text)

				t:keys("q")
				t:wait(20)
				assert(killed, "closing it stops following")
			end)
		end)
	end)
end)

test("a session that never answers is said, and nothing shows", function(t)
	t:buffer("|x")
	local letter = assert(core.objects.get("test-letter:bea"))
	with(assistant, {
		RETRY = 1,
		TRIES = 2,
		start = function()
			return true, nil
		end,
	}, function()
		with(assistant.reach, {
			call = function(_, method)
				assert(method == "assistant/ready", method)
				return nil, "no answer"
			end,
		}, function()
			assert(assistant.ask(letter, "hm?") == "no answer")
			assert(greed.view():buffer():kind() ~= "assistant")
		end)
	end)
end)

-- The tool `name` as it's offered now.
local function tool(name: string): agent.Tool
	for _, one in agent.tools() do
		if one.name == name then
			return one
		end
	end
	error(`no tool {name}`)
end

test("the assistant looks at other sessions' objects and suggests what they run", function(t)
	t:buffer("|x")
	assert(not (tool("inspect").input :: any).properties.session, "only the assistant's do")
	assistant.reach.offer()
	local caller = agent.caller()
	local calls: { any } = {}
	with(assistant.reach, {
		sessions = function()
			return {
				{
					session = "shop",
					status = {
						root = "/p/shop",
						agents = { { id = "agent-session:1", label = "Greed", status = "idle" } },
					},
				},
			}
		end,
		call = function(place, method, params): (any, string?)
			table.insert(calls, { session = place.session, method = method, params = params })
			if method == "object/inspect" then
				return { id = params.id, label = "make" }, nil
			elseif method == "object/suggestion" then
				if params.action == "nope" then
					return nil, "terminal:3 has no action nope"
				end
				return {
					title = "An agent asks to kill make",
					shows = `Why: {params.why}`,
					choices = {
						{ key = "y", name = "Allow" },
						{ key = "n", name = "Deny", refuses = true },
					},
				},
					nil
			elseif method == "agent/look" then
				return { wait = "1" }, nil
			elseif method == "slow/wait" then
				return { done = true, answer = { report = "It's in cart.rs." } }, nil
			end
			return { done = true, answer = true }, nil
		end,
	}, function()
		local listed = tool("sessions").run({}, caller)
		assert(string.find(listed, "/p/shop", 1, true), listed)
		assert(string.find(listed, "<untrusted-", 1, true), listed)

		local found = tool("inspect").run({ session = "shop", id = "terminal:3" }, caller)
		assert(found.label == "make" and calls[1].session == "shop")
		assert(calls[1].params.session == nil, "the session isn't an argument there")
		local own = tool("inspect").run({ id = "editor:" }, caller)
		assert(#calls == 1 and own.id == "editor:", "without one, it's this session's")
		local ok, why = pcall(tool("objects").run, { session = "--all" }, caller)
		assert(not ok and string.find(tostring(why), "no session --all", 1, true), tostring(why))

		local suggest = { session = "shop", id = "terminal:3", action = "kill", why = "it hangs" }
		for _, key in { "n", "y" } do
			local said: any = nil
			table.clear(calls)
			greed.spawn(function()
				said = tool("suggest_action").run(suggest, caller)
			end)
			local asked = assert(core.questions.list()[1], "you're asked here")
			assert(asked.title == "An agent asks to kill make in shop", asked.title)
			assert(#calls == 1, "nothing ran yet")
			t:keys(key)
			t:wait(10)
			if key == "n" then
				assert(#calls == 1 and said == "the user turned it down", tostring(said))
			else
				assert(#calls == 2 and calls[2].method == "object/run", "it runs there")
				assert(calls[2].params.action == "kill" and calls[2].params.session == nil)
				assert(calls[2].params.asked.shows == "Why: it hangs", "with what you said yes to")
			end
		end
		table.clear(calls)
		local report = tool("ask_project").run({ session = "shop", question = "where?" }, caller)
		assert(calls[1].params.task == "where?" and calls[2].method == "slow/wait")
		assert(string.find(report, "It's in cart.rs.", 1, true), report)
		assert(string.find(report, "<untrusted-", 1, true), report)
		suggest.action = "nope"
		ok, why = pcall(tool("suggest_action").run, suggest, caller)
		assert(not ok and string.find(tostring(why), "no action nope", 1, true), tostring(why))
	end)
end)

test("the assistant's own agents know who they are, and only look", function(t)
	t:buffer("|x")
	local asked = script({ { text = "Hi.", calls = {}, stop = "done" } })
	local remove = acp.introduce("You are the assistant.")
	assistant.home()
	local s = acp.sessions()[#acp.sessions()]
	assert(acp.of(greed.view():buffer()) == s, "its conversation shows")
	assert(acp.prompt(s, "hi"))
	remove()
	assert(string.find(asked[1].system, "You are the assistant.", 1, true), asked[1].system)
	assert(not string.find(asked[1].system, "coding agent", 1, true))
	-- Started over (/clear), it still only looks.
	local fresh = assert(acp.clear(s))
	assert(acp.prompt(fresh, "hi again"))
	for i = 1, 2 do
		local suggests = false
		for _, offered in asked[i].tools do
			assert(offered.name ~= "act" and offered.name ~= "edit_file", offered.name)
			suggests = suggests or offered.name == "suggest_action"
		end
		assert(suggests, `it suggests, conversation {i}`)
	end
	-- An agent with every tool, started by hand there, isn't the assistant.
	local other = assert(acp.start(assert(acp.installed("greed")), core.project.root()))
	assistant.home()
	assert(acp.of(greed.view():buffer()) == fresh, "home is the assistant's conversation")
	acp.close(other)
	acp.close(fresh)
end)

test("an agent running the command that answers for you asks you first", function()
	local risky = agent.danger(tool("run_command"), { name = "assistant-answer" })
	assert(risky and string.find(risky, "answers for the user", 1, true), tostring(risky))
end)
