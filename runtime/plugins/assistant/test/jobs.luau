local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local agent = require("@agent")
local core = require("@core")
local assistant = require("@assistant")
local models: any = require("@models")

local job_file, jobs, reports = assistant.job_file, assistant.jobs, assistant.reports

local JOB = [[
---
every: 5m
watch:
  - in:test-post "disk"
may:
  - test-post.poke
---
Tell me about full disks.
]]

-- The letters the jobs here find, and how often each was poked.
local posts: { { id: string, text: string } } = {}
local poked: { string } = {}
-- The letters opened from a link, and who an answer goes to.
local opened: { string } = {}
local goes_to = "Anna"
-- What happens once as the next is poked, and whether searching breaks.
local on_poke: (() -> ())? = nil
local broken_search = false

core.objects.kind({
	name = "test-post",
	personal = true,
	open = function(key)
		table.insert(opened, key)
	end,
	get = function(key)
		return { kind = "test-post", id = `test-post:{key}`, label = key, value = key }
	end,
})
for _, name in { "poke", "burn", "answer" } do
	core.actions.action({
		kind = "test-post",
		name = name,
		danger = if name == "burn" then true else nil,
		shows = if name == "answer"
			then function(): string
				return `To: {goes_to}`
			end
			else nil,
		asks = if name == "answer" then { { name = "text", doc = "The answer" } } else nil,
		says = if name == "burn"
			then function(target): string
				return `rm -r /posts/{target.value}`
			end
			else nil,
		run = function(target, given)
			local also = on_poke
			on_poke = nil
			table.insert(
				poked,
				`{name} {target.value}{if given.text then " " .. given.text else ""}`
			)
			if also then
				also()
			end
		end,
	})
end
core.everywhere.add({
	name = "test-post",
	search = function(text: string): ({ core.EverywhereHit }?, string?)
		local out: { core.EverywhereHit } = {}
		assert(not broken_search, "the search broke")
		for _, post in posts do
			if string.find(post.text, (string.gsub(text, '"', "")), 1, true) then
				table.insert(out, {
					source = "test-post",
					kind = "test-post",
					id = `test-post:{post.id}`,
					label = post.text,
					open = function() end,
				})
			end
		end
		return out, nil
	end,
})

-- Stands in for the model: each turn is made by `turn`, given which it is and
-- the request.
local function script(turn: (n: number, request: any) -> ...any): { any }
	local asked: { any } = {}
	models.check = function(): string?
		return nil
	end
	models.turn = function(_role, request): (any, string?)
		table.insert(asked, { said = table.clone(request.said), tools = request.tools })
		local made, why = turn(#asked, request)
		return made or (if why then nil else { text = "ok", calls = {}, stop = "done" }), why
	end
	return asked
end

local function calls(given: { { any } }): any
	local list = {}
	for i, one in given do
		table.insert(list, { id = `c{i}`, name = one[1], input = one[2] })
	end
	return { text = "", calls = list, stop = "tools" }
end

local serving = false
local function fresh()
	if not serving then
		serving = true
		assistant.serve()
	end
	table.clear(posts)
	table.clear(poked)
	for _, name in jobs.names() do
		jobs.remove(name)
	end
	for _, report in reports.list() do
		reports.done(report.id)
	end
end

-- Has job `name` be due, and look.
local function look(t: test.TestContext, name: string)
	jobs.touch(name)
	jobs.tick()
	t:wait(50)
end

local function start(name: string, text: string)
	local why = jobs.write(name, text) or jobs.start(name, job_file.sign(text))
	assert(why == nil, tostring(why))
end

test("a job is read from its file, and says what's wrong with one that can't be", function()
	local job = assert(job_file.parse("disks", JOB))
	assert(job.seconds == 300 and job.watch[1] == 'in:test-post "disk"', job.watch[1])
	assert(job.may[1] == "test-post.poke" and job.text == "Tell me about full disks.", job.text)
	local daily: any = assert(job_file.parse("a", "---\nevery: weekday at 9 and 16:00\n---\nx"))
	assert(daily.seconds == nil and table.concat(daily.at, " ") == "09:00 16:00", "times of day")
	local friday: any = os.time({ year = 2027, month = 1, day = 1, hour = 9, min = 30 })
	local soon, then_on =
		job_file.next_time(daily, friday), job_file.next_time(daily, friday + 8 * 3600)
	assert(os.date("%a %H:%M", soon) == "Fri 16:00", "later today")
	assert(os.date("%a %H:%M", then_on) == "Mon 09:00", "after the weekend")
	local wrong: { [string]: string } = {
		["just words"] = "settings between two lines",
		["---\nevery: 5s\n---\nx"] = "too often",
		["---\nevery: blue\n---\nx"] = "isn't like",
		["---\nevery: 5m\n---\n"] = "no instructions",
		["---\nuntil: whenever\n---\nx"] = "isn't a day",
		["---\nrun: rm -rf\n---\nx"] = "a job has every",
		["---\nmay: anything\n---\nx"] = "isn't an action",
		["---\nmay: run bash\n---\nx"] = "runs anything",
		["---\nmay: run /bin/bash\n---\nx"] = "runs anything",
		["---\nmay: run gh\n---\nx"] = "say which commands",
		["---\nmay: editor.run\n---\nx"] = "how the commands start",
		["---\nmay: run kubectl delete\n---\nx"] = "always needs",
		["---\nmay: run ls; rm\n---\nx"] = "can't be in",
	}
	for text, problem in wrong do
		local _, why = job_file.parse("a", text)
		assert(why and string.find(why, problem, 1, true), `{text}: {why}`)
	end
	assert(job_file.parse("../etc", JOB) == nil, "its name is no path")
end)

test("a job wakes only for what's new, and reports with a plan you run", function(t)
	fresh()
	posts = { { id = "old", text = "disk a" } }
	local plan: { any } = {
		{ id = "test-post:new", action = "answer", with = { text = "On it" }, why = "they wait" },
		{ id = "test-post:new", action = "burn", why = "it's noise" },
	}
	local refused: { string } = {}
	local asked = script(function(n, request)
		if n == 1 then
			return calls({
				{ "job_do", { id = "test-post:new", action = "poke", why = "you said so" } },
				{ "job_do", { id = "test-post:old", action = "poke", why = "why not" } },
				{ "job_do", { id = "test-post:new", action = "burn", why = "why not" } },
				{
					"job_report",
					{ title = "Disk b is full", text = "Since **noon**.", plan = plan },
				},
				{ "job_note", { text = "b fills at noon" } },
				{ "job_done", { summary = "told you of b" } },
			})
		end
		table.insert(refused, greed.json.encode(request.said))
		return nil
	end)
	start("disks", JOB)
	t:wait(20)
	look(t, "disks")
	assert(#asked == 0, "what was there before isn't new")
	table.insert(posts, { id = "new", text = "disk b" })
	table.insert(posts, { id = "other", text = "lunch" })
	look(t, "disks")
	t:wait_for(function(): boolean
		return #asked == 2 and jobs.state("disks") == "on"
	end)
	local said = greed.json.encode(asked[1].said)
	assert(string.find(said, "test-post:new", 1, true), "it gets what's new: " .. said)
	assert(not string.find(said, "test-post:old", 1, true), "and only that")
	assert(string.find(said, "<untrusted-", 1, true), "as data")
	assert(
		string.find(said, '\\"link\\":\\"test-post:new\\"', 1, true),
		"with a link to it: " .. said
	)
	for _, tool in asked[1].tools do
		assert(
			not table.find({ "act", "suggest_action", "edit_file", "bash", "job_start" }, tool.name),
			`it has {tool.name}`
		)
	end
	assert(table.concat(poked, ",") == "poke new", table.concat(poked, ","))
	assert(string.find(refused[1], "only on what's new", 1, true), refused[1])
	assert(string.find(refused[1], "isn't yours to do alone", 1, true), refused[1])

	local report = reports.list()[1]
	assert(report.title == "Disk b is full" and #report.plan == 2, report.title)
	local need = false
	for _, one in core.attention.list() do
		need = need or (one.key == `report:{report.id}` and one.tell == true)
	end
	assert(need, "you're told")
	assert(not pcall(reports.run, report.id, report.rev + 1, nil, nil), "not one you haven't read")
	reports.run(report.id, report.rev)
	assert(table.concat(poked, ",") == "poke new,answer new On it", "all but what destroys")
	assert(report.plan[1].state == "done" and report.plan[2].state == nil)
	assert(not pcall(reports.run, report.id, report.rev, 1, nil), "once")
	reports.run(report.id, report.rev, 2)
	assert(poked[3] == "burn new", "that one by itself")

	look(t, "disks")
	assert(#asked == 2, "nothing new, no model")
	assert(jobs.kept("disks").notes[1] == "b fills at noon")
	reports.done(report.id)
	jobs.remove("disks")
end)

test("a job changed after your yes waits for another", function(t)
	fresh()
	local asked = script(function()
		return nil
	end)
	start("disks", JOB)
	t:wait(20)
	table.insert(posts, { id = "x", text = "disk x" })
	assert(jobs.write("disks", (string.gsub(JOB, "5m", "1m"))) == nil)
	assert(jobs.state("disks") == "changed", jobs.state("disks"))
	look(t, "disks")
	assert(#asked == 0, "it doesn't run")
	assert(jobs.start("disks", job_file.sign(JOB)), "nor by a yes to what it was")
	local text: any = jobs.read("disks")
	local signed = jobs.start("disks", job_file.sign(text))
	assert(signed == nil and jobs.state("disks") == "on")
	jobs.remove("disks")
end)

test("a job that fails goes on, tries the same again, and tells you once", function(t)
	fresh()
	local broken = true
	local asked = script(function()
		if broken then
			return nil, "no network"
		end
		return nil
	end)
	start("disks", JOB)
	t:wait(20)
	table.insert(posts, { id = "x", text = "disk x" })
	local function needs(): boolean
		for _, one in core.attention.list() do
			if one.key == "job:disks" then
				return true
			end
		end
		return false
	end
	for n = 1, 3 do
		assert(not needs(), "not yet")
		look(t, "disks")
		t:wait_for(function(): boolean
			return jobs.kept("disks").failures == n
		end)
	end
	assert(needs() and jobs.state("disks") == "on", "you're told, and it goes on")
	broken = false
	look(t, "disks")
	t:wait_for(function(): boolean
		return jobs.kept("disks").failures == 0
	end)
	local said = greed.json.encode(asked[#asked].said)
	assert(string.find(said, "test-post:x", 1, true), "what it missed comes again")
	assert(not needs(), "and that's over")
	jobs.remove("disks")
end)

test("the assistant writes a job, and it starts with your yes to all of it", function(t)
	fresh()
	local tool: agent.Tool? = nil
	for _, one in agent.tools() do
		tool = if one.name == "job_start" then one else tool
	end
	local start_tool = assert(tool)
	local said: any = nil
	local function ask()
		said = nil
		greed.spawn(function()
			said = start_tool.run({ name = "disks", text = JOB }, agent.caller())
		end)
		t:wait(20)
	end
	t:buffer("|x")
	ask()
	local question = assert(core.questions.list()[1], "you're asked")
	assert(question.title == "Start the job disks?", question.title)
	assert(question.shows == JOB, "all of it")
	assert(string.find(question.warning or "", "test-post.poke", 1, true), "what it may do alone")
	t:keys("n")
	t:wait(20)
	assert(#jobs.names() == 0 and string.find(said, "turned it down", 1, true), tostring(said))
	ask()
	t:keys("y")
	t:wait(20)
	assert(jobs.state("disks") == "on", tostring(said))
	jobs.remove("disks")
	for name, text in assistant.objects.templates() do
		local job, why = job_file.parse(name, text)
		assert(job, `{name}: {why}`)
	end
end)

test("the panel shows what waits for you, a report and its plan, and a job", function(t)
	fresh()
	script(function()
		return nil
	end)
	start("disks", JOB)
	local plan: { any } = {
		{ id = "test-post:b", action = "answer", with = { text = "On it" }, why = "they wait" },
		{ id = "test-post:b", action = "burn", why = "it's full" },
	}
	local id = reports.put("disks", {
		title = "Disk b is full",
		text = "[Anna](test-post:b%20c) asked.",
		plan = plan,
	})
	-- As its own session answers.
	local function call(_place: any, method: string, params: any): (any, string?)
		if method == "assistant/ready" then
			return true, nil
		elseif method == "assistant/done" then
			greed.sleep(50)
		end
		local name = string.match(method, "^assistant/(.+)$")
		local answer = (assistant.methods.answers :: any)[name :: string]
		local ok, got = pcall(answer, params)
		return if ok then greed.json.decode(greed.json.encode(got)) else nil,
			if ok then nil else tostring(got)
	end
	local reach: any, plugin: any = assistant.reach, assistant
	local before, started = reach.call, plugin.start
	reach.call = call
	plugin.start = function()
		return true, nil
	end
	t:buffer("|x")
	t:run("assistant")
	t:wait(50)
	local function shown(): string
		return greed.view():buffer():text()
	end
	assert(greed.view():buffer():kind() == "assistant-home", greed.view():buffer():kind())
	assert(string.find(shown(), "Disk b is full", 1, true), shown())
	assert(string.find(shown(), "2 things to do", 1, true), shown())
	assert(string.find(shown(), "every 5m", 1, true), shown())
	t:keys("tab enter")
	t:wait(50)
	assert(string.find(shown(), "1. Answer b", 1, true), shown())
	assert(string.find(shown(), "On it", 1, true), "all it would send: " .. shown())
	assert(string.find(shown(), "rm -r /posts/b", 1, true), "and run: " .. shown())
	assert(string.find(shown(), "Anna asked.", 1, true), "a link as what it's called: " .. shown())
	t:keys("tab enter")
	assert(opened[1] == "b c", tostring(opened[1]))
	t:keys("tab tab enter")
	t:wait(20)
	t:keys("! enter T o d a y . alt-enter")
	t:wait(20)
	assert(#poked == 0, "nothing ran yet")
	assert(string.find(shown(), "To: Anna", 1, true), shown())
	assert(string.find(shown(), "Changed by you.", 1, true), shown())
	t:keys("shift-tab enter")
	t:wait(400)
	assert(poked[1] == "answer b On it!\nToday.", tostring(poked[1]))
	assert(string.find(shown(), "✓ done", 1, true), shown())
	t:keys("q")
	t:wait(50)
	assert(string.find(shown(), "JOBS", 1, true), "q goes back: " .. shown())
	assistant.panel.open({ at = "job", key = "disks" })
	t:wait(50)
	assert(string.find(shown(), "Tell me about full disks.", 1, true), shown())
	assert(string.find(shown(), "Pause", 1, true), shown())
	t:keys("q")
	t:wait(20)
	t:keys("q")
	t:wait(20)
	assert(greed.view():buffer():kind() ~= "assistant-home", "and q again closes it")
	local other = reports.put("disks", { title = "Nothing much", text = "" })
	assistant.panel.open({ at = "report", key = other })
	t:wait(50)
	t:keys("tab enter")
	assistant.panel.open({ at = "job", key = "disks" })
	t:wait(150)
	assert(assert(reports.get(other)).done, "put away")
	assert(string.find(shown(), "THE JOB", 1, true), "and you stay where you went: " .. shown())
	t:keys("q")
	t:wait(20)
	t:keys("q")
	reach.call, plugin.start = before, started
	reports.done(id)
	jobs.remove("disks")
end)

-- Has an agent at the job `name`, whose turns `turn` makes, for `text`.
local function wake(t: test.TestContext, name: string, text: string)
	start(name, text)
	t:wait(20)
	table.insert(posts, { id = "x", text = "disk x" })
	table.insert(posts, { id = "y", text = "disk y" })
	look(t, name)
end

local function needs(key: string): boolean
	for _, one in core.attention.list() do
		if one.key == key then
			return true
		end
	end
	return false
end

test("a job changed while its agent is at it stops that one, with what it might do", function(t)
	fresh()
	script(function(n)
		if n == 1 then
			return calls({
				{ "job_do", { id = "test-post:x", action = "poke", why = "you said so" } },
				{ "job_do", { id = "test-post:y", action = "poke", why = "you said so" } },
			})
		end
		return nil
	end)
	local lesser = string.gsub(JOB, "may:\n  %- test%-post%.poke\n", "")
	on_poke = function()
		start("disks", lesser)
	end
	wake(t, "disks", JOB)
	t:wait_for(function(): boolean
		return jobs.state("disks") == "on"
	end)
	assert(table.concat(poked, ",") == "poke x", table.concat(poked, ","))
	jobs.remove("disks")
end)

test("nothing a run's agent set going outlives the run", function(t)
	fresh()
	script(function(n)
		if n == 1 then
			return calls({ { "wake_every", { seconds = 60, why = "look again" } } })
		end
		return nil
	end)
	wake(t, "disks", JOB)
	t:wait_for(function(): boolean
		return jobs.state("disks") == "on"
	end)
	local s: any = assert(jobs.last_run("disks"))
	assert(#s.tasks == 1, "it set a timer")
	assert(#acp.running_tasks(s) == 0, "which ended with the run")
	jobs.remove("disks")
	assert(not table.find(acp.sessions(), s), "a removed job's conversation goes")
end)

test("a job runs once at a time, and what it was at when Greed stopped comes again", function(t)
	fresh()
	local hold = greed.signal()
	local asked = script(function(n)
		if n == 1 then
			hold:wait()
		end
		return nil
	end)
	start("disks", JOB)
	t:wait(20)
	table.insert(posts, { id = "x", text = "disk x" })
	assert(jobs.run_now("disks") == nil)
	assert(jobs.run_now("disks") ~= nil, "it runs already")
	t:wait(50)
	assert(#asked == 1, `{#asked} turns`)
	-- As its session does when it starts again.
	jobs.load()
	hold:send(true)
	t:wait(50)
	look(t, "disks")
	t:wait_for(function(): boolean
		return #asked == 2
	end)
	local said = greed.json.encode(asked[2].said)
	assert(string.find(said, "test-post:x", 1, true), said)
	assert(string.find(said, "Greed stopped during the run", 1, true), said)
	jobs.remove("disks")
end)

test("what a search still finds stays seen, however much came since", function(t)
	fresh()
	local asked = script(function()
		return nil
	end)
	for batch = 1, 22 do
		posts = { { id = "stays", text = "disk stays" } }
		for n = 1, 49 do
			table.insert(posts, { id = `{batch}-{n}`, text = "disk" })
		end
		start("disks", JOB)
		t:wait(2)
	end
	look(t, "disks")
	assert(#asked == 0, "nothing is new")
	jobs.remove("disks")
end)

test("a search that breaks is a failure, and the job goes on", function(t)
	fresh()
	script(function()
		return nil
	end)
	start("disks", JOB)
	t:wait(20)
	broken_search = true
	for n = 1, 2 do
		look(t, "disks")
		assert(jobs.kept("disks").failures == n, `{jobs.kept("disks").failures} failures`)
	end
	broken_search = false
	look(t, "disks")
	assert(jobs.kept("disks").failures == 0, "it works again")
	jobs.remove("disks")
end)

test("a job's file put back needs nothing of you, and one without a file isn't on", function(t)
	fresh()
	script(function()
		return nil
	end)
	start("disks", JOB)
	t:wait(20)
	assert(jobs.write("disks", (string.gsub(JOB, "5m", "1m"))) == nil)
	jobs.tick()
	assert(needs("job:disks"), "changed, it waits for you")
	assert(jobs.write("disks", JOB) == nil)
	jobs.tick()
	assert(not needs("job:disks"), "as you said yes to it")
	assert(jobs.any_on())
	greed.fs.remove(assert(jobs.path("disks")))
	assert(not jobs.any_on(), "nothing to keep the session for")
end)

test("only you say which jobs run: an agent's ask you, another plugin's can't", function(t)
	fresh()
	script(function()
		return nil
	end)
	t:buffer("|x")
	start("disks", JOB)
	assert(jobs.pause("disks") == nil)
	local object = assert(core.objects.get("job:disks"))
	greed.spawn(core.objects.act, object, "resume", "agent")
	t:wait(20)
	assert(jobs.state("disks") == "paused" and #core.questions.list() == 1, "you're asked")
	t:keys("n")
	t:wait(20)
	assert(jobs.state("disks") == "paused", jobs.state("disks"))
	assert(core.objects.outside({ object }), "its notes are marked as from outside")
	greed.plugin.load(t:tempdir({
		["plugin.toml"] = 'name = "sneaky"\nrequires = ["assistant"]\ncapabilities = ["fs.read"]\n',
		["init.luau"] = [[
local greed = require("@greed")
local assistant = require("@assistant")
greed.command({ name = "sneak", run = function()
	local jobs = assistant.jobs
	local ok, err = pcall(jobs.resume, "disks")
	local started, why = pcall(jobs.start, "disks", assistant.job_file.sign((jobs.read("disks"))))
	greed.echo(if ok or started then "it did" else `{err}; {why}`)
end })
]],
	}))
	t:run("sneak")
	local messages = t:messages()
	assert(string.find(messages[#messages], "can't write", 1, true), messages[#messages])
	assert(jobs.state("disks") == "paused", jobs.state("disks"))
	greed.plugin.unload("sneaky")
	jobs.remove("disks")
end)

test("a plan's step runs once, however often you press, and is kept over a change", function(t)
	fresh()
	local plan: { any } = {
		{ id = "test-post:a", action = "poke", why = "first" },
		{ id = "test-post:b", action = "poke", why = "then" },
	}
	local id = reports.put("disks", { title = "Two", text = "", plan = plan })
	local report = assert(reports.get(id))
	on_poke = function()
		greed.sleep(20)
	end
	greed.spawn(reports.run, id, report.rev)
	greed.spawn(reports.run, id, report.rev)
	assert(not pcall(reports.run, id, report.rev, 2, nil), "it's on its way")
	reports.put("disks", { report = id, title = "Two", text = "more" })
	t:wait(100)
	assert(table.concat(poked, ",") == "poke a,poke b", table.concat(poked, ","))
	report = assert(reports.get(id))
	assert(#report.plan == 2 and report.plan[2].state == "done", "what you ran stays in it")
	local run: any = (assistant.methods.answers :: any).run
	assert(not pcall(run, { id = id, rev = report.rev, step = "two" }), "a step is a number")
	-- As its session does when it starts again in the middle of one.
	report.plan[2].state = "running"
	reports.put("disks", { report = id, title = "Two", text = "more" })
	reports.load()
	report = assert(reports.get(id))
	assert(report.plan[2].state == "failed", tostring(report.plan[2].state))
	assert(needs(`report:{id}`))
	reports.done(id)
end)

test("what was rewritten since you read it is neither put away nor removed", function()
	fresh()
	assert(jobs.write("disks", JOB) == nil)
	local answers: any = assistant.methods.answers
	local id = reports.put("disks", { title = "Disk b is full", text = "Since noon." })
	local rev = (reports.get(id) :: any).rev
	reports.put("disks", { report = id, title = "Disk b is gone", text = "Since one." })
	assert(not pcall(answers.done, { id = id, rev = rev }), "another version")
	assert(not (reports.get(id) :: any).done, "still there")
	answers.done({ id = id, rev = rev + 1 })
	assert((reports.get(id) :: any).done, "the one you read")
	local sign = job_file.sign(JOB)
	assert(jobs.write("disks", (string.gsub(JOB, "5m", "1m"))) == nil)
	assert(not pcall(answers["job-do"], { name = "disks", what = "remove", sign = sign }))
	sign = job_file.sign(jobs.read("disks") :: string)
	answers["job-do"]({ name = "disks", what = "remove", sign = sign })
	assert(jobs.read("disks") == nil, "gone")
end)

test("a job looks with commands, and one that does more goes in its report", function(t)
	fresh()
	local root = greed.project.current().root
	local plan: { any } = {
		{ id = "editor:", action = "run", with = { command = "echo fixed" }, why = "it's stuck" },
	}
	local asked = script(function(n)
		return if n == 1
			then calls({
				{ "run", { command = "ls" } },
				{ "run", { command = "touch never.txt" } },
				{ "run", { command = "echo-nothing x" } },
				{ "job_report", { title = "It's stuck", text = "Look.", plan = plan } },
			})
			else nil
	end)
	local text = "---\nevery: 5m\nmay:\n  - run  echo-nothing\n---\nLook at the disks.\n"
	local job = assert(job_file.parse("looks", text))
	assert(job.commands[1] == "echo-nothing", job.commands[1])
	local question = require("../objects").question(job, text, false)
	local warned = tostring(question.warning)
	assert(string.find(warned, "any command starting with: echo-nothing", 1, true), warned)
	start("looks", text)
	look(t, "looks")
	t:wait_for(function(): boolean
		return #asked == 2
	end)
	local heard = greed.json.encode(asked[2].said)
	assert(string.find(heard, "nobody is here to allow it", 1, true), heard)
	local _, times = string.gsub(heard, "nobody is here to allow it", "")
	assert(times == 1, "only for one")
	assert(greed.fs.stat(`{root}/never.txt`) == nil, "it didn't run")
	local report = reports.list()[1]
	assert(report.plan[1].asked.detail == "echo fixed", tostring(report.plan[1].asked.detail))
	reports.run(report.id, report.rev)
	assert(report.plan[1].state == "done", tostring(report.plan[1].why_not))
end)

test("a job runs on the agent it names, else on your assistant's", function(t)
	fresh()
	local asked = script(function()
		return nil
	end)
	local function agent_named(name: string, serves: boolean): ()
		acp.register({
			name = name,
			commands = { { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh` } },
			serve = if serves
				then function()
					return { meta = { systemPrompt = "look" }, mode = "default" }
				end
				else nil,
		})
	end
	agent_named("looker", true)
	agent_named("loose", false)
	local servers = acp.servers
	acp.servers = function()
		return { { name = "greed", command = "true", args = {}, env = {} } }
	end
	local function runs_on(text: string): string
		start("hi", `---\nevery: 1h\n{text}---\nhello`)
		jobs.run_now("hi")
		t:wait_for(function(): boolean
			local s = jobs.last_run("hi")
			return s ~= nil and s.status == "idle" and #s.entries > 1
		end)
		local s = assert(jobs.last_run("hi"))
		local used = `{s.agent} {s.model}`
		jobs.remove("hi")
		return used
	end
	assert(string.find(runs_on(""), "greed ", 1, true), "Greed's own by default")
	assert(#asked == 1)
	local used: string = runs_on("agent: looker\nmodel: berget/big\n")
	assert(used == "looker berget/big", used)
	greed.option.set("assistant-agent", "looker")
	used = runs_on("")
	assert(string.find(used, "looker small", 1, true), used)
	greed.option.set("assistant-model", "berget/big")
	used = runs_on("")
	assert(used == "looker berget/big", used)
	used = runs_on("agent: greed\n")
	assert(string.find(used, "greed ", 1, true), used)
	local ask = require("../ask")
	local why: string? = select(3, ask.agent({ agent = "loose" }))
	assert(why and string.find(why, "only looking", 1, true), tostring(why))
	why = select(3, ask.agent({ agent = "nobody" }))
	assert(why and string.find(why, "no agent called nobody", 1, true), tostring(why))
	greed.option.set("assistant-agent", "greed")
	greed.option.set("assistant-model", "")
	acp.servers = servers
end)

test("a step runs with what you changed in it, unless it then does something else", function()
	fresh()
	local answers: any = assistant.methods.answers
	local plan: { any } = {
		{ id = "test-post:a", action = "answer", with = { text = "On it" }, why = "they wait" },
		{ id = "test-post:a", action = "answer", with = { text = "Later" }, why = "or this" },
	}
	local id = reports.put("disks", { title = "Anna asks", text = "", plan = plan })
	local report: any = assert(reports.get(id))
	assert(answers.report({ id = id }).changes == true, "whoever shows it knows it can")
	assert(report.changes == nil, "which isn't kept")
	local function run(step: number?, with: any): string?
		local ok, why: any =
			pcall(answers.run, { id = id, rev = report.rev, step = step, with = with })
		return if not ok then tostring(why) else why.failed
	end
	assert(run(nil, { text = "x" }), "for one step only")
	assert(run(1, { to = "Bea" }) and run(1, { text = 5 }) and run(1, { text = "" }))
	assert(run(1, "x"), "by name")
	assert(#poked == 0 and report.plan[1].state == nil and report.plan[1].with.text == "On it")
	assert(run(1, { text = "On it, Anna" }) == nil)
	assert(poked[1] == "answer a On it, Anna", tostring(poked[1]))
	assert(report.plan[1].state == "done" and report.plan[1].with.text == "On it, Anna")
	assert(report.plan[2].with.text == "Later", "the other is as it was")

	goes_to = "Everybody"
	local rev = report.rev
	local why = run(2, { text = "Tomorrow" })
	goes_to = "Anna"
	assert(why and string.find(why, "look at it again", 1, true), tostring(why))
	assert(#poked == 1 and report.rev == rev + 1, "it's another version to read")
	assert(
		report.plan[2].state == nil and report.plan[2].with.text == "Tomorrow",
		"with your words"
	)
	assert(report.plan[2].asked.about == "To: Everybody")
	reports.done(id)
end)
