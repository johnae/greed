-- Agent programs kept to only looking: with none of their own tools, and the
-- ones Greed's own agent has then.
local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local agent = require("@agent")

local function fake(name: string, arg: string?): acp.Agent
	local command = { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh` }
	if arg then
		table.insert(command, arg)
	end
	local made: acp.Agent = {
		name = name,
		commands = { command },
		serve = function()
			return { meta = { systemPrompt = "you only look" }, mode = "default" }
		end,
	}
	acp.register(made)
	return made
end

local FAKE = fake("fake-looker")

-- Tests run in no session, which `greed mcp` would be for.
acp.servers = function()
	return { { name = "greed", command = "true", args = {}, env = {} } }
end

agent.group("test-peeking", "Peeking, in tests")
agent.tool({
	name = "test_peek",
	group = "test-peeking",
	description = "Peeks",
	input = agent.schema.object({}),
	run = function()
		return "peeked"
	end,
})

local function last_said(s: any): string
	for i = #s.entries, 1, -1 do
		if s.entries[i].kind == "agent" then
			return s.entries[i].text
		end
	end
	return ""
end

local function offered(s: any): { [string]: string }
	local names: { [string]: string } = {}
	for _, tool in assert(assert(acp.caller_of(s)).serves).offered() do
		names[tool.name] = tool.kind or "read"
	end
	return names
end

test("an agent program only looks with Greed's tools, by the rules of Greed's own", function(t)
	local dir = t:tempdir({ ["a.txt"] = "one\n" })
	local alone = { commands = { "echo-nothing" } }
	local s = assert(acp.start_looking(FAKE, dir, { suggest_action = true }, alone, "berget/big"))
	assert(acp.prompt(s, "started"))
	assert(last_said(s) == "told: you only look, mode: default", last_said(s))
	assert(s.model == "berget/big" and #s.modes == 0, "its model, and no mode to pick")
	assert(acp.looks_only(s))

	local has = offered(s)
	assert(has.inspect and has.suggest_action and has.run == "execute", "it looks and suggests")
	assert(has.ask == nil, "nobody is there to ask")
	for _, name in { "act", "edit_file", "write_file", "eval", "subagent", "wake_in" } do
		assert(has[name] == nil, `no {name}`)
	end
	local serves = assert(assert(acp.caller_of(s)).serves)
	local said, failed = serves.call("run", { command = "ls" })
	assert(not failed and string.find(said, "a.txt", 1, true), said)
	said, failed = serves.call("run", { command = "touch never.txt" })
	assert(failed and string.find(said, "nobody is here to allow it", 1, true), said)
	assert(greed.fs.stat(`{dir}/never.txt`) == nil, "it didn't run")
	said, failed = serves.call("write_file", { path = "b.txt", text = "x" })
	assert(failed and string.find(said, "no tool called", 1, true), said)
	-- One of a group it switches on is offered from then on.
	assert(offered(s).test_peek == nil)
	serves.call("tools", { group = "test-peeking" })
	assert(offered(s).test_peek == "read", "it has the group's tool")

	-- What its program asks of its own it's told no to, unasked.
	assert(acp.prompt(s, "edit a.txt"))
	assert(last_said(s) == "Left it alone.", last_said(s))
	assert(greed.fs.read(`{dir}/a.txt`) == "one\n")

	-- Stopped, its tools are gone; closed, so is what it called as.
	acp.stop(s)
	said, failed = serves.call("run", { command = "ls" })
	assert(failed and string.find(said, "its session is over", 1, true), said)
	acp.close(s)
	assert(acp.caller_of(s) == nil)
end)

test("with you there, one that only looks asks you before a command that does more", function(t)
	local dir = t:tempdir({ ["a.txt"] = "one\n" })
	local s = assert(acp.start_looking(FAKE, dir))
	assert(acp.prompt(s, "hello"))
	assert(offered(s).ask, "it can ask")
	local serves = assert(assert(acp.caller_of(s)).serves)
	local said: string, failed: boolean? = "", nil
	local function touch()
		failed = nil
		greed.spawn(function()
			said, failed = serves.call("run", { command = "touch made.txt" })
		end)
		t:wait_for(function()
			return s.status == "waiting"
		end)
	end
	local function question(): any
		return s.entries[#s.entries].permission
	end
	touch()
	question().note = "not now"
	question().answer:send("no")
	t:wait_for(function()
		return failed ~= nil
	end)
	assert(failed and string.find(said, "not now", 1, true), said)
	assert(s.queued == nil, "it has heard what you wrote")
	touch()
	question().answer:send("once")
	t:wait_for(function()
		return failed ~= nil
	end)
	assert(not failed and greed.fs.stat(`{dir}/made.txt`), said)
	acp.close(s)
end)

test("one that only looks still does when started over, forked or taken up again", function(t)
	local dir = t:tempdir({ ["a.txt"] = "one\n" })
	local s = assert(acp.start_looking(FAKE, dir, { suggest_action = true }))
	local function looks(one: any, how: string)
		assert(acp.prompt(one, "started"))
		local said = last_said(one)
		assert(string.find(said, "told: you only look", 1, true), `{how}: {said}`)
		local has = offered(one)
		assert(acp.looks_only(one) and has.suggest_action and not has.edit_file, how)
	end
	looks(s, "new")
	local fork = assert(acp.fork(s))
	looks(fork, "forked")
	acp.close(fork)
	local fresh = assert(acp.clear(s))
	looks(fresh, "started over")
	acp.stop(fresh)
	t:wait(50)
	local kept = acp.saved(dir)[1]
	assert(kept and kept.looks_only and kept.looks_only[1] == "suggest_action", "it's kept so")
	local again = assert(acp.resume(kept))
	looks(again, "taken up again")
	acp.close(again)
end)

test("a call of Greed's tools shows as one of Greed's own agent's does", function(t)
	local s = assert(acp.start_looking(FAKE, t:tempdir({})))
	assert(acp.prompt(s, "served"))
	local row = assert(s.tools.r1)
	assert(row.title == "Run ls -l" and row.command == "ls -l", row.title)
	assert(row.kind == "execute" and row.status == "completed", row.kind)
	acp.close(s)
end)

test("an agent that can't be kept to looking doesn't start", function(t)
	local dir = t:tempdir({})
	local loose: acp.Agent = { name = "loose", commands = { { "sh" } } }
	local s, why = acp.start_looking(loose, dir)
	assert(s == nil and why and string.find(why, "can't be kept to only looking", 1, true), why)
	-- Nor one that won't leave the mode it starts in, or has no such model.
	local stubborn = assert(acp.start_looking(fake("stubborn", "stubborn"), dir))
	local ok, err = acp.prompt(stubborn, "hello")
	assert(not ok and err and string.find(err, "no such mode", 1, true), err)
	assert(stubborn.status == "exited", stubborn.status)
	acp.close(stubborn)
	local servers = acp.servers
	acp.servers = function(): { any }
		return {}
	end
	s, why = acp.start_looking(FAKE, dir)
	acp.servers = servers
	assert(s == nil and why and string.find(why, "agent-greed-tools", 1, true), why)
	local own = assert(acp.installed("greed"))
	s, why = acp.start_looking(own, dir, nil, nil, "no-such-role")
	assert(s == nil and why and string.find(why, "no-such-role", 1, true), why)
end)
