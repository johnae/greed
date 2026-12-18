local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local models: any = require("@models")
local titles = require("../titles")

local FAKE: acp.Agent = {
	name = "fake",
	title = "Fake",
	commands = { { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh` } },
}

acp.register(FAKE)

-- What the title model was asked while `f` ran; it answers `answer`.
local function titling(answer: string?, f: () -> ()): { any }
	local asked: { any } = {}
	local before = models.ask
	models.ask = function(role: string, request: any): (string?, string?)
		assert(role == titles.ROLE, role)
		table.insert(asked, request)
		return answer, if answer then nil else "no model"
	end
	local ok, err: any = pcall(f)
	models.ask = before
	greed.option.set("agent-titles", true)
	for _, s in acp.sessions() do
		acp.close(s)
	end
	assert(ok, err)
	return asked
end

-- A session of the fake agent that was asked `text`, its turn ended.
local function asked(t: test.TestContext, text: string): any
	local s = assert(acp.start(FAKE, t:tempdir({})))
	t:wait_for(function()
		return s.status == "idle"
	end)
	acp.prompt(s, text)
	t:wait_for(function()
		return s.status == "idle"
	end)
	t:wait(50)
	return s
end

test("once a turn ends, a model names the session after what it's about, once", function(t)
	local requests = titling('"Saying hello to the agent."', function()
		local s = asked(t, "hello")
		assert(acp.title(s) == "Saying hello to the agent", acp.title(s))
		acp.prompt(s, "hello")
		t:wait(50)
		assert(acp.title(s) == "Saying hello to the agent", "kept")
	end)
	assert(#requests == 1, `{#requests} asks`)
	local said = requests[1].messages[1].content
	assert(string.find(said, "Person: hello", 1, true), said)
	assert(string.find(said, "Agent: Hello there", 1, true), said)
end)

test("a name you give wins over the model's, before and after it", function(t)
	local requests = titling("About greetings", function()
		local s = assert(acp.start(FAKE, t:tempdir({})))
		acp.rename(s, "mine")
		t:wait_for(function()
			return s.status == "idle"
		end)
		acp.prompt(s, "hello")
		t:wait(50)
		assert(acp.title(s) == "mine", acp.title(s))
		local other = asked(t, "hello")
		assert(acp.title(other) == "About greetings")
		acp.rename(other, "yours")
		assert(acp.title(other) == "yours")
		acp.rename(other, "")
		assert(acp.title(other) == "About greetings", "back to the model's")
	end)
	assert(#requests == 1, "only the unnamed session was titled")
end)

test("without a model or with agent-titles off, the first thing asked is the title", function(t)
	local requests = titling(nil, function()
		local s = asked(t, "hello")
		assert(acp.title(s) == "hello", acp.title(s))
	end)
	assert(#requests == 1)
	requests = titling("Never", function()
		greed.option.set("agent-titles", false)
		local s = asked(t, "hello")
		assert(acp.title(s) == "hello", acp.title(s))
	end)
	assert(#requests == 0, "not asked")
end)
