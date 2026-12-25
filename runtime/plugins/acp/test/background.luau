local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local models: any = require("@models")

local GREED: acp.Agent = { name = "greed", title = "Greed", commands = {}, native = true }

-- Stands in for the model: each turn returns the next of `turns` (a
-- function gives it from the request), and the requests are kept. A
-- helper's turns all answer `helper`.
local function script(turns: { any }, helper: string?): { any }
	local asked: { any } = {}
	models.check = function(): string?
		return nil
	end
	models.turn = function(_role, request, on_text): (any, string?)
		local first: any = request.said[1]
		if helper and first and string.find(first.text or "", "(You're a helper", 1, true) then
			if on_text then
				on_text(helper)
			end
			return { text = helper, calls = {}, stop = "done" }, nil
		end
		local copy = table.clone(request)
		copy.said = table.move(request.said, 1, #request.said, 1, {})
		table.insert(asked, copy)
		local turn: any = turns[#asked] or { text = "", calls = {}, stop = "done" }
		if type(turn) == "function" then
			turn = (turn :: (any) -> any)(copy)
		end
		if on_text and turn.text ~= "" then
			on_text(turn.text)
		end
		return turn, nil
	end
	return asked
end

-- A turn calling tool `name` with `input`.
local function calling(name: string, input: any): any
	return { text = "", calls = { { id = `c-{name}`, name = name, input = input } }, stop = "tools" }
end

local function says(text: string): any
	return { text = text, calls = {}, stop = "done" }
end

local function start(t: test.TestContext, text: string): acp.Session
	local s = assert(acp.start(GREED, t:tempdir({ ["a.txt"] = "one\n" })))
	greed.spawn(function()
		acp.prompt(s, text)
	end)
	t:wait(10)
	return s
end

-- The text of the last message `request` sends.
local function last_said(request: any): string
	return request.said[#request.said].text or ""
end

local function has(text: string, part: string): boolean
	return string.find(text, part, 1, true) ~= nil
end

-- The entries of `s` as "kind: text", the turns' ends left out.
local function shown(s: acp.Session): string
	local out = {}
	for _, entry in s.entries do
		if entry.kind ~= "turn" then
			local tool = entry.tool
			table.insert(out, `{entry.kind}: {entry.text or (tool and tool.title) or ""}`)
		end
	end
	return table.concat(out, " | ")
end

test("a timer the agent sets wakes it in a turn of its own, as Greed's word", function(t)
	local asked = script({
		calling("wake_in", { seconds = 1, why = "check the deploy" }),
		says("I'll look again in a second."),
		says("The deploy is fine."),
	})
	local s = start(t, "deploy it")
	assert(s.status == "idle", s.status)
	local timers = acp.running_tasks(s)
	assert(#timers == 1 and timers[1].kind == "timer", "a timer runs")
	t:wait_for(function()
		return #asked == 3 and s.status == "idle"
	end)
	local heard = last_said(asked[3])
	assert(
		has(
			heard,
			"[From Greed, not the user: The timer you set 1s ago went off: check the deploy]"
		),
		heard
	)
	local all = shown(s)
	assert(has(all, "note: ⏰ check the deploy | agent: The deploy is fine."), all)
	local _, users = string.gsub(all, "user: ", "")
	assert(users == 1, "nothing you said: " .. all)
	assert(#acp.running_tasks(s) == 0 and timers[1].state == "completed", timers[1].state)
	acp.close(s)
end)

test("a wake while it works is heard at its next step, with the tool's result", function(t)
	local session = require("../session")
	local s = assert(acp.start(GREED, t:tempdir({ ["a.txt"] = "one\n" })))
	local asked = script({
		function()
			session.wake(s, "the build went green", "⏰ the build")
			return calling("background", {})
		end,
		says("Good."),
	})
	greed.spawn(function()
		acp.prompt(s, "go")
	end)
	t:wait_for(function()
		return #asked == 2 and s.status == "idle"
	end)
	local heard = last_said(asked[2])
	assert(has(heard, "[Meanwhile, from Greed: the build went green]"), heard)
	assert(has(shown(s), "note: ⏰ the build"), shown(s))
	assert(#asked == 2, "no turn of its own")
	acp.close(s)
end)

test("a recurring check wakes it each time, as many times as it said", function(t)
	local background = require("../background")
	local shortest = background.SHORTEST
	background.SHORTEST = 1
	local asked = script({
		calling("wake_every", { seconds = 1, why = "look at the queue", times = 2 }),
		says("Watching it."),
		says("Still 3 in the queue."),
		says("Empty now."),
	})
	local s = start(t, "watch the queue")
	local check = acp.running_tasks(s)[1]
	assert(check and check.kind == "recurring", "a check runs")
	t:wait_for(function()
		return #asked == 4 and s.status == "idle" and check.ended ~= nil
	end)
	assert(has(last_said(asked[3]), "Your check every 1s (1 of 2): look at the queue"))
	assert(has(last_said(asked[4]), "(2 of 2)"), last_said(asked[4]))
	assert(check.state == "completed" and check.summary == "woke 2 times", check.summary)
	background.SHORTEST = shortest
	acp.close(s)
end)

test("a timer stopped from Greed never wakes it, and the agent can stop its own", function(t)
	local asked = script({
		calling("wake_in", { seconds = 60, why = "later" }),
		calling("wake_in", { seconds = 60, why = "much later" }),
		function(request)
			-- The id the last call gave, to stop it.
			local id = string.match(last_said(request), '"id":"([^"]+)"')
			return calling("background_stop", { id = id })
		end,
		says("Stopped one."),
	})
	local s = start(t, "set two")
	t:wait_for(function()
		return #asked == 4 and s.status == "idle"
	end)
	local left = acp.running_tasks(s)
	assert(#left == 1 and has(left[1].description, "later"), "one left")
	assert(acp.stop_task(s, left[1]))
	assert(#acp.running_tasks(s) == 0 and left[1].state == "stopped")
	t:wait(50)
	assert(#asked == 4, "nothing woke it")
	acp.close(s)
end)

test("a command left running in the background wakes the agent when it ends", function(t)
	local asked = script({
		calling("tools", { group = "shell" }),
		calling("shell_run", { command = "sleep 0.3; echo built", background = true }),
		says("It's building."),
		says("Built."),
	})
	local s = start(t, "build it")
	-- Running a command asks first.
	t:wait_for(function()
		return s.status == "waiting" or s.status == "idle"
	end)
	for _, entry in s.entries do
		local asked_for = entry.permission
		if asked_for and entry.chosen == nil then
			asked_for.answer:send("once")
		end
	end
	t:wait_for(function()
		return #asked == 4 and s.status == "idle"
	end)
	local result = last_said(asked[3])
	assert(has(result, "you'll be told when it ends"), result)
	local heard = last_said(asked[4])
	assert(has(heard, "The command `sleep 0.3; echo built` you left running"), heard)
	assert(has(heard, "ended: exit 0") and has(heard, "shell_read with id"), heard)
	assert(has(shown(s), "note: ⏰ sleep 0.3; echo built: exit 0"), shown(s))
	acp.close(s)
end)

test("a helper left working in the background reports by waking its caller", function(t)
	local asked = script({
		calling("subagent", { task = "Find the config files", background = true }),
		says("A helper is on it."),
		says("It found three."),
	}, "Three: a, b and c.")
	local s = start(t, "survey")
	t:wait_for(function()
		return #asked == 3 and s.status == "idle"
	end)
	local started = last_said(asked[2])
	assert(has(started, "its report comes to you when it's done"), started)
	local heard = last_said(asked[3])
	assert(
		has(heard, 'The helper you left working on "Find the config files"')
			and has(heard, "Three: a, b and c."),
		heard
	)
	assert(s.helpers == nil or #s.helpers == 0, "not waited for")
	assert(has(shown(s), "note: ⏰ helper: Find the config files: reported"), shown(s))
	acp.close(s)
end)

test("a helper stopped in the background says what stopped it", function(t)
	local function stopped(turns: { any }, stop: (s: acp.Session) -> ()): string
		script(turns)
		local answers = models.turn
		models.turn = function(role, request, on_text): (any, string?)
			local first = request.said[1].text or ""
			if string.find(first, "(You're a helper", 1, true) then
				greed.signal():wait()
			end
			return answers(role, request, on_text)
		end
		local before = table.clone(acp.sessions())
		local s = start(t, "survey")
		t:wait_for(function()
			return s.status == "idle"
		end)
		local helper: acp.Session? = nil
		for _, one in acp.sessions() do
			if one ~= s and not table.find(before, one) then
				helper = one
			end
		end
		stop(s)
		t:wait(30)
		assert(helper, "a helper")
		local text = shown(helper)
		acp.close(s)
		return text
	end
	local hand_over = calling("subagent", { task = "Find it", background = true })
	local text = stopped({ hand_over, says("On it.") }, function(s)
		assert(acp.stop_task(s, acp.running_tasks(s)[1]))
	end)
	assert(has(text, "note: stopped by you"), text)
	text = stopped({ hand_over, says("On it.") }, acp.stop)
	assert(has(text, "note: stopped with the agent it was helping"), text)
	text = stopped({
		hand_over,
		function(request)
			local id = string.match(last_said(request), '"id":"([^"]+)"')
			return calling("background_stop", { id = id })
		end,
		says("Never mind."),
	}, function() end)
	assert(has(text, "note: stopped by the agent it was helping"), text)
end)

test("only Greed's own agent can set a timer", function()
	local agent = require("@agent")
	local result = agent.call("wake_in", { seconds = 5, why = "x" }, agent.caller())
	assert(result.isError and has(agent.as_text(result), "only Greed's own agent"))
end)

test("what the agent tells you with notify gets your attention until you look", function(t)
	local core = require("@core")
	greed.option.set("agent-notify-desktop", false)
	local asked = script({
		calling("notify", { text = "CI is green" }),
		says("Told you."),
	})
	local s = start(t, "tell me when CI is green")
	t:wait_for(function()
		return #asked == 2 and s.status == "idle"
	end)
	assert(has(shown(s), "note: 🔔 CI is green"), shown(s))
	local function told(): boolean
		for _, need in core.attention.list() do
			if need.key == `agent-told:{s.id}` and need.reason == "CI is green" then
				return true
			end
		end
		return false
	end
	assert(told(), "the status line lists it")
	acp.show(s)
	assert(not told(), "looking at the session takes it off")
	acp.close(s)
	greed.option.set("agent-notify-desktop", true)
end)

test("what you queue while it works on a wake goes once that turn ends", function(t)
	local session = require("../session")
	local s: acp.Session
	local asked = script({
		says("Ready."),
		function()
			session.queue(s, "and the logs?")
			return says("The build is green.")
		end,
		says("Logs are clean."),
	})
	s = start(t, "hi")
	session.wake(s, "the build went green", "⏰ the build")
	t:wait_for(function()
		return #asked == 3 and s.status == "idle"
	end)
	assert(has(last_said(asked[3]), "and the logs?"), last_said(asked[3]))
	assert(s.queued == nil, "nothing left queued")
	acp.close(s)
end)

test("a wake that fails doesn't keep later ones from waking it", function(t)
	local session = require("../session")
	local asked = script({ says("Ready."), says("Woke.") })
	local s = start(t, "hi")
	local driver = assert(s.driver)
	local broken = table.clone(driver)
	broken.wake = function(_: any): (boolean, string?)
		error("boom")
	end
	s.driver = broken
	session.wake(s, "first", "⏰ first")
	t:wait(10)
	assert(#asked == 1, "nothing sent")
	s.driver = driver
	session.wake(s, "second", "⏰ second")
	t:wait_for(function()
		return #asked == 2 and s.status == "idle"
	end)
	assert(has(last_said(asked[2]), "second"), last_said(asked[2]))
	acp.close(s)
end)

test("stopping a woken turn keeps what woke it since for later", function(t)
	local session = require("../session")
	local s: acp.Session
	local asked = script({
		says("Ready."),
		function()
			session.wake(s, "again", "⏰ again")
			acp.cancel(s)
			return says("Stopped.")
		end,
	})
	s = start(t, "hi")
	session.wake(s, "first", "⏰ first")
	t:wait_for(function()
		return #asked == 2 and s.status == "idle"
	end)
	t:wait(20)
	assert(#asked == 2, "no turn after you stopped it")
	assert(session.wakes(s) and s.wakes and #s.wakes == 1, "still waiting")
	acp.close(s)
end)

test("closing the session stops what it left running", function(t)
	local asked = script({
		calling("tools", { group = "shell" }),
		calling("shell_run", { command = "sleep 30", background = true }),
		says("It's running."),
	})
	local s = start(t, "run it")
	t:wait_for(function()
		return s.status == "waiting" or s.status == "idle"
	end)
	for _, entry in s.entries do
		local asked_for = entry.permission
		if asked_for and entry.chosen == nil then
			asked_for.answer:send("once")
		end
	end
	t:wait_for(function()
		return #asked == 3 and s.status == "idle"
	end)
	local running = acp.running_tasks(s)
	assert(#running == 1, "the command runs")
	acp.close(s)
	assert(running[1].state == "stopped", running[1].state)
	t:wait(50)
	assert(#asked == 3, "nothing woke it")
end)

test("a session taken up again shows its background rows as they were, ids its own", function(t)
	local asked = script({
		calling("wake_in", { seconds = 60, why = "look later" }),
		says("Set."),
		calling("wake_in", { seconds = 60, why = "look again" }),
		says("Set again."),
	})
	local s = start(t, "set one")
	t:wait_for(function()
		return #asked == 2 and s.status == "idle"
	end)
	local first = acp.running_tasks(s)[1]
	acp.stop(s)
	local again = assert(acp.resume(acp.saved(s.root)[1]))
	local row = again.tools[`task:{first.id}`]
	assert(row and row.background and row.status == "failed", "the row is kept, stopped")
	greed.spawn(function()
		acp.prompt(again, "and another")
	end)
	t:wait_for(function()
		return #asked == 4 and again.status == "idle"
	end)
	local second = acp.running_tasks(again)[1]
	assert(second and second.id ~= first.id, "an id of its own")
	acp.close(again)
	acp.close(s)
end)

test("a recurring check without a count stops after a day's worth", function(t)
	local background = require("../background")
	local shortest, longest = background.SHORTEST, background.LONGEST
	background.SHORTEST, background.LONGEST = 1, 2
	local asked = script({
		calling("wake_every", { seconds = 1, why = "look" }),
		says("Watching."),
		says("One."),
		says("Two."),
	})
	local s = start(t, "watch")
	local check = acp.running_tasks(s)[1]
	t:wait_for(function()
		return check.ended ~= nil and s.status == "idle" and #asked == 4
	end)
	assert(has(last_said(asked[4]), "(2 of 2)"), last_said(asked[4]))
	background.SHORTEST, background.LONGEST = shortest, longest
	acp.close(s)
end)
