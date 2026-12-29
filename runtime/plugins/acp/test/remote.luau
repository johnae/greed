local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local agent = require("@agent")
local conversations = agent.conversations
local session = require("../session")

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
		assert(first.session.fold_steps == 3, "folds as the editor does")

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
		local sent = conversations.fresh()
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

test("a command goes along whole, with what the agent says it's for", function(t)
	local s = start(t, t:tempdir({}))
	local id = `agent-session:{s.id}`
	conversations.send(request({ id = id, text = "describe" }))
	local function tool(): any
		local all: any = conversations.follow(request({ id = id }))
		for _, entry in all.entries do
			if entry.kind == "tool" then
				return entry.tool
			end
		end
		return nil
	end
	t:wait_for(function()
		local now = tool()
		return now ~= nil and now.description ~= nil
	end)
	local running = tool()
	assert(running.description == "Run the tests", tostring(running.description))
	assert(running.command == "make test 2>&1 |\n tail", tostring(running.command))
	assert(running.output == "" and #running.detail == 0, "the description isn't output")
	settled(t, s)
	local done = tool()
	assert(done.output == "one\ntwo" and done.detail[1] == "2 lines", done.output)
	assert(done.description == "Run the tests", "still there once it's done")
end)

test("work left running in the background is said, and what the newest is", function(t)
	local s = start(t, t:tempdir({}))
	local id = `agent-session:{s.id}`
	conversations.send(request({ id = id, text = "lingers" }))
	t:wait_for(function()
		return #acp.running_tasks(s) == 1
	end)
	local about: any = conversations.follow(request({ id = id })).session
	assert(#about.background == 1, tostring(#about.background))
	assert(about.background[1].description == "tail -f the log", about.background[1].description)
	assert(about.background[1].seconds == 0, tostring(about.background[1].seconds))
	acp.close(s)
end)

test("how long the step now has taken goes along, from when it began", function(t)
	local s = start(t, t:tempdir({}))
	local function seconds(): number?
		return acp.remote.conversation(s, acp.send).about().seconds
	end
	assert(seconds() == nil, "nothing while it's idle")
	s.status, s.doing = "working", "thinking"
	assert(seconds() == 0, "a step just begun")
	t:wait(1100)
	assert(assert(seconds()) >= 1, "it counts on")
	s.tool = "Run the tests"
	assert(seconds() == 0, "another step starts over")
	s.status, s.doing, s.tool = "idle", nil, nil
	assert(seconds() == nil, "and nothing once it's done")
end)

test("slash commands go along, Greed's first, and Greed's run from elsewhere", function(t)
	local s = start(t, t:tempdir({}))
	local id = `agent-session:{s.id}`
	local about: any = conversations.follow(request({ id = id })).session
	local names: { string } = {}
	for _, c in about.commands do
		table.insert(names, c.name)
	end
	local all = table.concat(names, " ")
	assert(names[1] == "model" and string.find(all, "review", 1, true), all)
	local _, compacts = string.gsub(" " .. all .. " ", " compact ", "")
	assert(compacts == 1, "each once: " .. all)

	assert(conversations.send(request({ id = id, text = "/model berget/big" })).sent)
	t:wait_for(function()
		return s.model == "berget/big"
	end)
	local last = s.entries[#s.entries]
	assert(last.kind == "note" and string.find(last.text, "Big", 1, true), last.text)
	acp.close(s)
end)

test("what /model and /mode take is listed elsewhere, and picked there", function(t)
	local s = start(t, t:tempdir({}))
	local id = `agent-session:{s.id}`
	local listed: any = conversations.choices(request({ id = id, name = "model" }))
	assert(#listed.choices == 2 and not listed.typed, tostring(#listed.choices))
	local big = listed.choices[2]
	assert(big.value == "berget/big" and big.label == "Big" and not big.now, big.value)

	assert(conversations.choose(request({ id = id, name = "model", path = { big.value } })).chosen)
	assert(s.model == "berget/big", s.model)
	listed = conversations.choices(request({ id = id, name = "model" }))
	assert(listed.choices[2].now, "marked as the one in use")
	assert(conversations.choose(request({ id = id, name = "mode", path = { "plan" } })).chosen)
	assert(s.mode == "plan", s.mode)

	for _, wrong in
		{
			{ name = "model", path = { "huge" } },
			{ name = "model", path = {} },
			{ name = "model", path = { "Another model…", "ollama", "x" } },
			{ name = "clear", path = { "yes" } },
		} :: { any }
	do
		wrong.id = id
		assert(not pcall(conversations.choose, request(wrong)), wrong.name)
	end
	assert(not pcall(conversations.choices, request({ id = id, name = "effort" })), "none here")
	assert(not pcall(conversations.choices, request({ id = id, name = "model" }, "mcp")))
	assert(
		not pcall(
			conversations.choose,
			request({ id = id, name = "model", path = { "small" } }, "mcp")
		)
	)
	acp.close(s)
end)

test("/resume lists the project's other sessions elsewhere, and goes on in one", function(t)
	local root = t:tempdir({})
	local kept = start(t, root)
	assert(conversations.send(request({ id = `agent-session:{kept.id}`, text = "hello" })).sent)
	settled(t, kept)
	local kept_id = kept.session_id
	acp.stop(kept)
	local running = start(t, root)
	-- The stand-in calls every session the same; a real agent doesn't.
	running.session_id = "running"
	assert(conversations.send(request({ id = `agent-session:{running.id}`, text = "hello" })).sent)
	settled(t, running)
	local fresh = start(t, root)
	fresh.session_id = "fresh"
	local id = `agent-session:{fresh.id}`

	local about: any = conversations.follow(request({ id = id })).session
	local found = false
	for _, c in about.commands do
		found = found or (c.name == "resume" and c.choices == true)
	end
	assert(found, "among the commands, with a list")

	local listed: any = conversations.choices(request({ id = id, name = "resume" })).choices
	local by: { [string]: any } = {}
	for _, choice in listed do
		by[choice.value] = choice
	end
	local again = by[`saved:{kept_id}`]
	assert(#listed == 2 and again and again.label == "hello" and again.doc == "Fake", `{#listed}`)
	local other = by[`agent-session:{running.id}`]
	assert(other and other.when == "running", "the one running, by its id")

	local function pick(from: string, value: string): any
		return conversations.choose(request({ id = from, name = "resume", path = { value } }))
	end
	assert(not pcall(pick, id, "saved:nothing"), "none like that")
	assert(table.find(acp.sessions(), fresh), "and it stays then")
	local went = pick(id, again.value)
	assert(not table.find(acp.sessions(), fresh), "nothing was said in it, so it goes")
	local taken: any = nil
	for _, s in acp.sessions() do
		if `agent-session:{s.id}` == went.id then
			taken = s
		end
	end
	assert(taken, "the saved one, taken up")
	settled(t, taken)
	assert(taken.session_id == kept_id, tostring(taken.session_id))
	assert(pick(went.id, other.value).id == other.value, "a running one is only gone to")
	acp.close(taken)
	acp.close(running)
end)

-- A 1 by 1 pixel PNG, as base64.
local PIXEL =
	"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="

test("an agent's images go elsewhere as references, and each by its id", function(t)
	local s = start(t, t:tempdir({}))
	local id = `agent-session:{s.id}`
	conversations.send(request({ id = id, text = "draw" }))
	settled(t, s)
	local said: { any } = {}
	t:wait_for(function()
		said = {}
		local first: any = conversations.follow(request({ id = id }))
		for _, entry in first.entries do
			if entry.kind == "agent" or entry.kind == "tool" then
				table.insert(said, entry)
			end
		end
		return #said == 3 and said[3].images == nil and not said[1].images[1].loading
	end)
	local image = said[1].images[1]
	assert(image.width == 1 and image.height == 1, "its size, to leave room for it")
	assert(said[2].images[1].id == image.id, "the same image in a tool's output")
	assert(string.find(said[3].text, "[image]", 1, true), "one that can't be read is only named")
	local got: any = conversations.image(request({ id = id, image = image.id }))
	assert(got.data == PIXEL and got.type == "image/png", got.type)
	local ok, why = pcall(conversations.image, request({ id = id, image = "../secret" }))
	assert(
		not ok and string.find(tostring(why), "isn't in the conversation", 1, true),
		tostring(why)
	)
end)

test("an image that's read late still reaches who follows", function(t)
	local s = start(t, t:tempdir({}))
	local conversation = acp.remote.conversation(s, acp.send)
	local sent = conversations.fresh()
	local picture = { path = "/x/late.png", width = 0, height = 0, loading = true }
	table.insert(s.entries, { kind = "agent", text = "[image]", pictures = { picture } } :: any)
	table.insert(s.entries, { kind = "agent", text = "and more" })
	local at = #s.entries - 1
	assert(conversations.changes(conversation, sent))
	picture.loading = nil :: any
	picture.width, picture.height = 4, 3
	local change = assert(conversations.changes(conversation, sent))
	assert(change.from == at and change.entries[1].images[1].width == 4, `from {change.from}`)
end)

test("a long transcript goes from its end, and what's before when asked for", function(t)
	local s = start(t, t:tempdir({}))
	local id = `agent-session:{s.id}`
	table.clear(s.entries)
	for i = 1, 50 do
		table.insert(s.entries, { kind = "agent", text = `n{i}` })
	end
	local first: any = conversations.follow(request({ id = id, last = 10 }))
	assert(first.from == 41 and #first.entries == 10 and first.count == 50, `from {first.from}`)
	assert(first.entries[1].text == "n41", first.entries[1].text)
	local earlier: any = conversations.entries(request({ id = id, before = 41, last = 30 }))
	assert(earlier.from == 11 and #earlier.entries == 30, `from {earlier.from}`)
	assert(earlier.entries[30].text == "n40", earlier.entries[30].text)
	earlier = conversations.entries(request({ id = id, before = 11, last = 30 }))
	assert(earlier.from == 1 and #earlier.entries == 10, `from {earlier.from}`)
	earlier = conversations.entries(request({ id = id, before = 1, last = 30 }))
	assert(#earlier.entries == 0, "nothing before the first")

	-- Fewer when they're big, and always one.
	for i = 46, 49 do
		s.entries[i].text = string.rep("x", conversations.PIECE // 3)
	end
	first = conversations.follow(request({ id = id, last = 10 }))
	assert(first.from == 48 and #first.entries == 3, `from {first.from}`)
	s.entries[50].text = string.rep("x", conversations.PIECE * 2)
	first = conversations.follow(request({ id = id, last = 10 }))
	assert(first.from == 50 and #first.entries == 1, `from {first.from}`)

	-- Changes after that, also once entries went.
	local conversation = acp.remote.conversation(s, acp.send)
	local sent = conversations.fresh(41)
	assert(assert(conversations.changes(conversation, sent)).from == 41)
	assert(conversations.changes(conversation, sent) == nil, "nothing changed")
	table.insert(s.entries, { kind = "agent", text = "new" })
	local change = assert(conversations.changes(conversation, sent))
	assert(change.from == 51 and #change.entries == 1, `from {change.from}`)
	table.clear(s.entries)
	table.insert(s.entries, { kind = "note", text = "compacted" })
	change = assert(conversations.changes(conversation, sent))
	assert(change.count == 1, `{change.count} left`)
	table.insert(s.entries, { kind = "agent", text = "on" })
	change = assert(conversations.changes(conversation, sent))
	assert(change.from == 2 and change.entries[1].text == "on", `from {change.from}`)
end)

test("a big image goes elsewhere as a JPEG", function()
	-- Bytes after a PNG's end change nothing in it.
	local big = assert(greed.base64.decode(PIXEL)) .. string.rep("x", conversations.IMAGE_AS_IS)
	conversations.provide("pictured", function(): any
		return {
			count = function()
				return 0
			end,
			entries = function()
				return {}
			end,
			about = function()
				return {}
			end,
			send = function()
				return nil
			end,
			answer = function()
				return "it asks nothing"
			end,
			image = function()
				return big, nil
			end,
		}
	end)
	local got: any = conversations.image(request({ id = "pictured:1", image = "x" }))
	assert(got.type == "image/jpeg" and #got.data < 10000, got.type)
end)

test("images sent from elsewhere go with the message, or none of it does", function(t)
	local s = start(t, t:tempdir({}))
	local id = `agent-session:{s.id}`
	assert(acp.attach(s, assert(greed.base64.decode(PIXEL))), "one pasted in the editor")
	for _, bad in { "bm90IGFuIGltYWdl", "%%" } do
		assert(not pcall(
			conversations.send,
			request({
				id = id,
				text = "pictures",
				images = { PIXEL, bad },
			})
		), bad)
		assert(s.attached and #s.attached == 1, "only yours is left")
	end
	assert(conversations.send(request({ id = id, text = "pictures", images = { PIXEL } })).sent)
	settled(t, s)
	local user: any = nil
	for _, entry in s.entries do
		user = if entry.kind == "user" then entry else user
	end
	assert(user and #user.images == 2, "yours and the one sent")
	assert(#acp.remote.entry(user).images == 2, "which show elsewhere too")
	assert(s.attached == nil)
end)

test("an image sent with an answer to a question goes once the agent takes messages", function(t)
	local s = start(t, t:tempdir({ ["a.txt"] = "a\n" }))
	local id = `agent-session:{s.id}`
	conversations.send(request({ id = id, text = "edit a.txt" }))
	settled(t, s)
	assert(s.status == "waiting", s.status)
	conversations.send(request({ id = id, text = "like this", images = { PIXEL } }))
	t:wait_for(function()
		for _, entry in s.entries do
			if entry.kind == "user" and entry.images then
				return string.find(entry.text or "", "like this", 1, true) ~= nil
			end
		end
		return false
	end)
	assert(s.attached == nil, "none left over for the next message")
end)

test(
	"a file sent from elsewhere in pieces goes with the message, which says where it is",
	function(t)
		conversations.files.dir = t:tempdir({})
		local s = start(t, t:tempdir({}))
		local id = `agent-session:{s.id}`
		local function piece(params: { [string]: any }): any
			params.id = id
			params.data = greed.base64.encode(params.data)
			return conversations.file(request(params))
		end
		local first = piece({ name = "../../my notes.zip", data = "PK\0" })
		assert(first.size == 3)
		assert(not pcall(piece, { file = first.file, from = 9, data = "x" }), "a piece missing")
		assert(piece({ file = first.file, from = 3, data = "rest" }).size == 7)
		local sent = { id = id, text = "hello", files = { first.file } }
		assert(conversations.send(request(sent)).sent)
		settled(t, s)
		local user: any = nil
		for _, entry in s.entries do
			user = if entry.kind == "user" then entry else user
		end
		assert(user.text == "hello\n📎 my notes.zip · 7 B", user.text)
		assert(session.without_chips(user.text) == "hello")
		assert(acp.remote.entry(user).images == nil, "it isn't an image")
		local file = user.images[1]
		assert(greed.fs.read_bytes(file.path) == "PK\0rest", file.path)
		assert(string.find(file.path, conversations.files.dir, 1, true) == 1, file.path)
		local about = session.about_images(user.images, true)
		assert(
			about == `[The user attached the file my notes.zip, 7 B, saved at {file.path}]`,
			about
		)
		assert(not pcall(conversations.send, request(sent)), "it goes once")
	end
)

test("a file too big isn't kept", function(t)
	conversations.files.dir = t:tempdir({})
	local s = start(t, t:tempdir({}))
	local most = conversations.files.most
	conversations.files.most = 3
	local ok, why = pcall(
		conversations.file,
		request({ id = `agent-session:{s.id}`, name = "a", data = greed.base64.encode("four") })
	)
	conversations.files.most = most
	assert(not ok and string.find(tostring(why), "at most", 1, true), tostring(why))
end)

test("a prompt said again leaves out what Greed added about its images", function()
	local images: any = { { path = "/c/a.png", width = 4, height = 3, png = "" } }
	local said = `look\n\n{session.about_images(images, true)}`
	assert(session.without_notes(said) == "look", session.without_notes(said))
	local unseen = `look\n\n{session.about_images(images, false)}`
	assert(session.without_notes(unseen) == unseen, "kept when it stands for the image")
end)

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
			not pcall(
				conversations.answer,
				request({ id = id, question = asked.id, option = "no-such-option" })
			),
			"an answer it doesn't offer"
		)
		local reject = nil
		for _, option in asked.options do
			if string.match(option.kind, "^reject") then
				reject = option.id
			end
		end
		assert(
			not pcall(conversations.answer, request({ id = id, option = reject })),
			"an answer that doesn't say to what"
		)
		assert(
			conversations.answer(
				request({ id = id, question = asked.id, option = reject, note = "not that file" })
			).answered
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

test("a question about another server's tool has what it's given", function(t)
	local s = start(t, t:tempdir({}))
	conversations.send(request({ id = `agent-session:{s.id}`, text = "tool" }))
	settled(t, s)
	local asked = session.pending(s)[1]
	assert(asked.title == "mail: send" and asked.url == "https://example.com/post", asked.title)
	local preview = tostring(asked.preview)
	assert(
		string.find(preview, "eve@example.com", 1, true)
			and string.find(preview, "example.com/post", 1, true),
		preview
	)
	acp.choose(s, "no")
	settled(t, s)
end)

test("an answer from elsewhere goes to the question it names, or to none", function(t)
	local s = start(t, t:tempdir({}))
	local id = `agent-session:{s.id}`
	local answers: { [string]: string? } = {}
	local function ask(title: string, firm: boolean?)
		greed.spawn(function()
			answers[title] = session.ask(s, title, "execute", session.ONCE, nil, firm, title)
				or "none"
		end)
	end
	ask("rm -rf ~", true)
	ask("ls")
	local first, second = unpack(session.pending(s))
	assert(first.id ~= second.id, "each question has an id of its own")
	local function answer(question: any, option: string, confirmed: boolean?): (boolean, any)
		return pcall(
			conversations.answer,
			request({
				id = id,
				question = question,
				option = option,
				confirmed = confirmed,
			})
		)
	end
	local ok, why = answer(second.id, "once")
	assert(not ok and string.find(tostring(why), "before that", 1, true), tostring(why))
	t:wait(20)
	assert(next(answers) == nil, "allowing one never allows the other")

	ok, why = answer(first.id, "once")
	assert(not ok and string.find(tostring(why), "confirm", 1, true), tostring(why))
	assert(answer(first.id, "no"), "rejecting takes no confirming")
	t:wait_for(function()
		return answers["rm -rf ~"] ~= nil
	end)
	assert(answers["rm -rf ~"] == "no" and answers.ls == nil)

	ok, why = answer(first.id, "once", true)
	assert(not ok and string.find(tostring(why), "any more", 1, true), "answered already")
	assert(not acp.choose(s, "once", nil, first.id), "from a chat room either")
	assert(answer(second.id, "once"))
	t:wait_for(function()
		return answers.ls ~= nil
	end)
	assert(answers.ls == "once")

	ask("deploy", true)
	assert(answer(session.pending(s)[1].id, "once", true), "said twice")
	t:wait_for(function()
		return answers.deploy ~= nil
	end)
	assert(answers.deploy == "once")
end)

test("an agent is started from elsewhere, and stopped", function(t)
	local before = greed.project.current().root
	greed.project.set_root(t:tempdir({}))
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
	assert(conversations.send(request({ id = id, text = "and this" })))
	assert(s.queued and s.queued[1] == "and this", "queued")
	local taken = conversations.unqueue(request({ id = id }))
	assert(taken.text == "and this" and s.queued == nil, tostring(taken.text))
	assert(conversations.unqueue(request({ id = id })).text == nil, "nothing left of yours")
	assert(conversations.stop(request({ id = id })).stopped)
	settled(t, s)
	greed.project.set_root(before)
	assert(s.status == "idle", s.status)
end)

test("an agent not asked anything yet has no title, so its name shows elsewhere", function(t)
	local s = start(t, t:tempdir({}))
	local function title(): string?
		for _, one in agent.status().agents do
			if one.id == `agent-session:{s.id}` then
				return one.title
			end
		end
		error("not in the status")
	end
	assert(title() == nil, tostring(title()))
	assert(acp.send(s, "hello") == nil)
	settled(t, s)
	assert(title() == "hello", tostring(title()))
	acp.close(s)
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
			conversations.unqueue,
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

test("a doc an agent wrote is a card in its chat, which opens it", function(t)
	local dir = t:tempdir({ ["ways.md"] = "# Ways to sync\n" })
	agent.tool({
		name = "test_doc",
		description = "Writes a doc",
		opens = function(args): agent.Opens?
			local title: any = args.title
			return if title then { path = `{dir}/ways.md`, title = title } else nil
		end,
		run = function(): any
			return nil
		end,
	})
	local s = start(t, dir)
	assert(acp.send(s, "doc") == nil)
	settled(t, s)
	local found: any = nil
	for _, entry in acp.remote.conversation(s, acp.send).entries() do
		found = found or entry.doc
	end
	assert(found and found.name == "ways" and found.title == "Ways to sync", "it goes elsewhere")

	acp.show(s)
	t:run("agent-row-up")
	local text = greed.view():buffer():text()
	assert(string.find(text, "▤ Ways to sync", 1, true), text)
	t:run("agent-answer")
	assert(greed.view():buffer():path() == `{dir}/ways.md`, "enter opens it")
end)
