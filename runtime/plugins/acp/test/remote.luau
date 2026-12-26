local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local conversations = require("@agent").conversations

local FAKE: acp.Agent = {
	name = "fake",
	title = "Fake",
	commands = { { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh` } },
}

acp.register(FAKE)

local function start(t: test.TestContext, root: string): any
	local s, err = acp.start(FAKE, root)
	assert(s, err)
	t:wait_for(function()
		return s.status == "idle" or s.status == "exited"
	end)
	return s
end

-- A request as `greed ctl` from your shell sends it, or as `client` does.
local function request(params: { [string]: any }, client: string?): any
	return { client = client or "shell", params = params }
end

local function settled(t: test.TestContext, s: any)
	t:wait_for(function()
		return s.status == "idle" or s.status == "waiting" or s.status == "exited"
	end)
	t:wait(30)
end

test(
	"a transcript is followed from elsewhere, and a message sent from there goes to the agent",
	function(t)
		local s = start(t, t:tempdir({}))
		local id = `agent-session:{s.id}`
		local first: any = conversations.follow(request({ id = id }))
		assert(
			first.from == 1 and first.session.id == id and first.session.agent == "fake",
			first.session.id
		)

		assert(conversations.send(request({ id = id, text = "hello" })).sent)
		settled(t, s)
		local texts = {}
		for _, entry in s.entries do
			table.insert(texts, `{entry.kind}:{entry.text or ""}`)
		end
		local all = table.concat(texts, "|")
		assert(string.find(all, "user:hello", 1, true), all)
		assert(string.find(all, "agent:Hello there", 1, true), all)
	end
)

test(
	"following sends the entries from the first that changed, and nothing when none did",
	function(t)
		local s = start(t, t:tempdir({}))
		local sent: any = { encoded = {}, live_from = 1 }
		local first = assert(conversations.changes(acp.remote.conversation(s, acp.send), sent))
		assert(first.from == 1 and first.count == #s.entries, "everything at first")
		assert(
			conversations.changes(acp.remote.conversation(s, acp.send), sent) == nil,
			"then nothing, while nothing changes"
		)

		table.insert(s.entries, { kind = "agent", text = "one" })
		local added = assert(conversations.changes(acp.remote.conversation(s, acp.send), sent))
		assert(added.from == #s.entries and #added.entries == 1, `from {added.from}`)
		assert(added.entries[1].text == "one")

		-- A streamed answer grows its own entry, and only that goes.
		s.entries[#s.entries].text = "one two"
		local grown = assert(conversations.changes(acp.remote.conversation(s, acp.send), sent))
		assert(
			grown.from == #s.entries and grown.entries[1].text == "one two",
			"the entry that grew"
		)

		-- The session's own state going counts too.
		s.doing = "thinking"
		local state = assert(conversations.changes(acp.remote.conversation(s, acp.send), sent))
		assert(#state.entries == 0 and state.session.doing == "thinking", "its state")
		s.doing = nil
	end
)

test(
	"a question is answered from elsewhere with one of its options, a rejection with a note",
	function(t)
		local dir = t:tempdir({ ["a.txt"] = "a\n" })
		local s = start(t, dir)
		local id = `agent-session:{s.id}`
		conversations.send(request({ id = id, text = "edit a.txt" }))
		settled(t, s)
		assert(s.status == "waiting", s.status)
		local first: any = conversations.follow(request({ id = id }))
		local asked: any = nil
		for _, entry in first.entries do
			if entry.permission and entry.chosen == nil then
				asked = entry.permission
			end
		end
		assert(asked and #asked.options >= 2, "the question and its options go along")
		assert(
			not pcall(conversations.answer, request({ id = id, option = "no-such-option" })),
			"an answer it doesn't offer"
		)
		local reject = nil
		for _, option in asked.options do
			if string.match(option.kind, "^reject") then
				reject = option.id
			end
		end
		assert(
			conversations.answer(request({ id = id, option = reject, note = "not that file" })).answered
		)
		-- The note goes to the agent as your next message once its turn ends.
		t:wait_for(function()
			local last = s.entries[#s.entries]
			return last.kind == "user" and last.text == "not that file"
		end)
		assert(greed.fs.read(dir .. "/a.txt") == "a\n", "left alone")
		local chosen = ""
		for _, entry in s.entries do
			chosen ..= entry.chosen or ""
		end
		assert(string.find(chosen, "Reject", 1, true), chosen)
	end
)

test("an agent is started from elsewhere, and stopped", function(t)
	local before = greed.project.current().id
	greed.project.switch(greed.project.open(t:tempdir({})))
	local remote = acp.remote
	local names = {}
	for _, kind in remote.kinds(request({})).agents do
		table.insert(names, kind.name)
	end
	assert(table.find(names, "fake"), table.concat(names, " "))
	assert(not pcall(remote.new, acp, request({ agent = "nobody" })), "an agent there isn't")
	local id = remote.new(acp, request({ agent = "fake" })).id
	local s: any = nil
	for _, one in acp.sessions() do
		if `agent-session:{one.id}` == id then
			s = one
		end
	end
	assert(s, id)
	t:wait_for(function()
		return s.status == "idle"
	end)
	assert(conversations.send(request({ id = id, text = "wait" })))
	t:wait_for(function()
		local last = s.entries[#s.entries]
		return s.status == "working" and last ~= nil and last.text == "wait"
	end)
	assert(conversations.stop(request({ id = id })).stopped)
	settled(t, s)
	greed.project.switch(before)
	assert(s.status == "idle", s.status)
end)

test("only greed ctl from your shell may follow, talk to or start agents", function(t)
	local s = start(t, t:tempdir({}))
	local id = `agent-session:{s.id}`
	for _, call in
		{
			conversations.follow,
			conversations.send,
			conversations.answer,
			conversations.stop,
			acp.remote.kinds,
		}
	do
		local ok, err = pcall(call, request({ id = id, text = "hi", option = "x" }, "socket"))
		assert(not ok and string.find(tostring(err), "only greed ctl", 1, true), tostring(err))
	end
	assert(
		not pcall(conversations.follow, request({ id = "agent-session:9999" })),
		"no such session"
	)
end)
