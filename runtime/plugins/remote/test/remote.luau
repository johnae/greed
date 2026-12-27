local test = require("@greed/test")
local greed = require("@greed")
local acp = require("@acp")
local chat = require("@chat")
local remote = require("@remote")
local models: any = require("@models")

local backend = chat.backend

local GREED: acp.Agent = { name = "greed", title = "Greed", commands = {}, native = true }
local BOT = "@greed:x.org"
local YOU = "@you:x.org"

remote.EVERY = 10
remote.TYPING = 10

-- Each typing notice the room was sent: on or off.
local typed: { boolean } = {}

local function has(text: string?, part: string): boolean
	return text ~= nil and string.find(text, part, 1, true) ~= nil
end

-- Stands in for the model: each turn gives the next of `turns`, or what
-- a function there gives.
local function script(turns: { any })
	local at = 0
	models.check = function(): string?
		return nil
	end
	models.turn = function(_role, _request, on_text): any
		at += 1
		local turn = turns[at] or { text = "", calls = {}, stop = "done" }
		if type(turn) == "function" then
			turn = (turn :: () -> any)()
		end
		if on_text and turn.text ~= "" then
			on_text(turn.text)
		end
		return turn
	end
end

-- The rooms named and what Greed's account is called in each, in order:
-- "rename ROOM: NAME" and "nick ROOM: NAME".
local names: { string } = {}

-- The file a message's image is fetched from, and what was uploaded:
-- each upload's room and the bytes sent.
local photo = ""
local uploaded: { { room: string, bytes: string } } = {}

-- A 1x1 PNG.
local PNG = greed.base64.decode(
	"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
) :: string

-- A Matrix service for Greed's account that keeps the rooms made and what's
-- posted, each post with an event of its own; returns what tells of new
-- messages and reactions as you.
local function service(): ({ any }, { any }, (method: string, params: any) -> ())
	backend.reset()
	local made: { any } = {}
	local posted: { any } = {}
	table.clear(names)
	local notify = backend.use("matrix", {
		rooms = function(): any
			return {}
		end,
		create = function(params: any): any
			-- The machine's space is kept apart from the rooms.
			if params.space then
				assert(params.invite[1] == YOU and string.find(params.name, "Greed · ", 1, true))
				return { room = "!space" }
			end
			table.insert(made, params)
			return { room = `!room{#made}` }
		end,
		rename = function(params: any): any
			table.insert(names, `rename {params.room}: {params.name}`)
			return nil
		end,
		nick = function(params: any): any
			table.insert(names, `nick {params.room}: {params.name}`)
			return nil
		end,
		post = function(params: any): any
			table.insert(posted, params)
			return { event = `$e{#posted}` }
		end,
		typing = function(params: any): any
			table.insert(typed, params.on == true)
			return nil
		end,
		["media.get"] = function(): any
			return { path = photo }
		end,
		upload = function(params: any): any
			local bytes = greed.fs.read_bytes(params.path) or ""
			table.insert(uploaded, { room = params.room, bytes = bytes })
			return nil
		end,
	}, { "post" })
	table.clear(uploaded)
	table.clear(typed)
	notify("account.changed", { id = BOT, server = "https://x.org", state = { state = "ready" } })
	greed.option.set("remote-matrix-account", BOT)
	greed.option.set("remote-matrix-user", YOU)
	backend.hear(`matrix {BOT}`)
	return made, posted, notify
end

local function said(room: string, event: string, text: string): any
	return {
		room = room,
		room_name = "r",
		event = event,
		sender = { id = YOU, name = "You" },
		at = os.time() * 1000,
		text = text,
		mine = false,
		direct = false,
	}
end

-- The last post whose text has `part`.
local function post_with(posted: { any }, part: string): any
	for i = #posted, 1, -1 do
		if has(posted[i].text, part) then
			return posted[i]
		end
	end
	return nil
end

local function texts(posted: { any }): string
	local out = {}
	for _, one in posted do
		table.insert(out, `{one.replace or ""}>{one.thread or ""}: {one.text}`)
	end
	return table.concat(out, "\n")
end

test("render: tool calls in the thread, the rest in the room, your messages not again", function()
	local tool = {
		id = "c1",
		title = "Read a.txt",
		status = "completed",
		detail = { "2 lines" },
		output = {},
		open = false,
	}
	local mine = { kind = "user", text = "hi" }
	local entries: { any } = {
		{ kind = "user", text = "before" },
		mine,
		{ kind = "agent", text = "Let me look." },
		{ kind = "tool", tool = tool },
		{ kind = "agent", text = "It says one." },
		{ kind = "turn", took = 2000 },
	}
	local s: any = { status = "idle", entries = entries }
	local posts = remote.render.posts(s, { [s.entries[1]] = true }, function(entry)
		return entry == mine
	end)
	local shown: { string } = {}
	for _, one in posts do
		table.insert(
			shown,
			`{if one.turn then "thread" else "room"}{if one.notice then "" else "!"}: {one.text}`
		)
	end
	local all = table.concat(shown, "\n")
	assert(#posts == 4, all)
	assert(has(shown[1], "room: ✓ done in"), all)
	assert(shown[2] == "room: Let me look.", "said on the way, quietly: " .. all)
	assert(shown[3] == "thread: ✓ **Read a.txt**\n2 lines", all)
	assert(shown[4] == "room!: It says one.", "the answer notifies: " .. all)
	assert(posts[3].turn == mine, "the thread hangs off your message")
end)

test("render: an agent going on after its turn's end is working, not done", function()
	local s: any = {
		status = "working",
		entries = {
			{ kind = "user", text = "go" },
			{ kind = "agent", text = "Done, I think." },
			{ kind = "turn", took = 8000 },
			{ kind = "agent", text = "Still at it." },
		} :: { any },
	}
	local posts = remote.render.posts(s, {}, function()
		return true
	end)
	local status: string = posts[1].text
	assert(string.find(status, "⏳", 1, true) == 1, status)
	s.status = "idle"
	table.insert(s.entries, { kind = "turn", took = 20000 })
	local done: string = remote.render.posts(s, {}, function()
		return true
	end)[1].text
	assert(string.find(done, "✓ done in 20", 1, true) == 1, done)
end)

test("render: what woke the agent shows in the room, other notes in the thread", function()
	local s: any = {
		status = "idle",
		entries = {
			{ kind = "user", text = "go" },
			{ kind = "note", text = "following AGENTS.md" },
			{ kind = "agent", text = "On it." },
			{ kind = "turn", took = 1000 },
			{ kind = "note", text = "⏰ check the deploy", wake = true },
			{ kind = "agent", text = "The deploy is fine." },
			{ kind = "turn", took = 2000 },
		} :: { any },
	}
	local posts = remote.render.posts(s, {}, function()
		return true
	end)
	local where: { [string]: string } = {}
	for _, one in posts do
		where[one.text] = if one.turn then "thread" else "room"
	end
	assert(where["_following AGENTS.md_"] == "thread")
	assert(where["_⏰ check the deploy_"] == "room")
	assert(where["The deploy is fine."] == "room")
end)

test("render: a woken turn's answer is quiet; what the agent tells you notifies", function()
	local s: any = {
		status = "idle",
		entries = {
			{ kind = "user", text = "watch CI" },
			{ kind = "agent", text = "Watching." },
			{ kind = "turn", took = 1000 },
			{ kind = "note", text = "⏰ look at CI (1)", wake = true },
			{ kind = "agent", text = "Still running." },
			{ kind = "turn", took = 1000 },
		} :: { any },
	}
	local function quiet(text: string): boolean?
		for _, one in
			remote.render.posts(s, {}, function()
				return true
			end)
		do
			if one.text == text then
				return one.notice
			end
		end
		return nil
	end
	assert(quiet("Still running.") == true, "no notification for a check's answer")
	table.insert(s.entries, { kind = "note", text = "⏰ look at CI (2)", wake = true })
	table.insert(s.entries, { kind = "note", text = "🔔 CI is green", notify = true })
	table.insert(s.entries, { kind = "agent", text = "Green now." })
	table.insert(s.entries, { kind = "turn", took = 1000 })
	assert(quiet("🔔 CI is green") == false, "what it tells you notifies")
	assert(quiet("Green now.") == true)
end)

test("render: what's left running in the background shows on the status line", function()
	local task =
		{ id = "b1", description = "cargo test --workspace", kind = "task", state = "running" }
	local s: any = {
		status = "idle",
		tasks = { task },
		entries = {
			{ kind = "user", text = "go" },
			{ kind = "agent", text = "Started the tests." },
			{ kind = "turn", took = 2000 },
		} :: { any },
	}
	local function status(): string
		return remote.render.posts(s, {}, function()
			return true
		end)[1].text
	end
	local line = status()
	assert(has(line, "◌ 1 still running in the background: cargo test --workspace"), line)
	task.ended = 1
	line = status()
	assert(not has(line, "background"), line)
end)

test(
	"render: while it works the status line shows what it writes; a question asks for a reaction",
	function()
		local s: any = {
			status = "working",
			entries = { { kind = "user", text = "go" }, { kind = "agent", text = "Writing so" } },
		}
		local posts = remote.render.posts(s, {}, function()
			return false
		end)
		assert(#posts == 2 and has(posts[1].text, "You, in Greed:** go"), posts[1].text)
		assert(posts[2].text == "⏳ writing\n\nWriting so", posts[2].text)
		local question = {
			kind = "permission",
			permission = {
				title = "Write a.txt",
				options = {
					{ id = "yes", name = "Allow", kind = "allow_once" },
					{ id = "always", name = "Always", kind = "allow_always" },
					{ id = "no", name = "Reject", kind = "reject_once" },
				},
			},
		}
		assert(has(remote.render.question(question), "👍 Allow · 🚀 Always · 👎 Reject"))
		question.chosen = "no"
		assert(remote.render.question(question) == "✗ **Write a.txt** - Reject")
	end
)

test(
	"a followed session is talked to from its room, and a question answered with a reaction",
	function(t)
		local made, posted, notify = service()
		script({
			{
				text = "",
				calls = {
					{ id = "c1", name = "write_file", input = { path = "a.txt", text = "hej" } },
				},
				stop = "tools",
			},
			{ text = "Done, it says hej.", calls = {}, stop = "done" },
		})
		local dir = t:tempdir({})
		local s = assert(acp.start(GREED, dir))
		local room = assert(remote.follow(s))
		assert(
			#made == 1
				and made[1].invite[1] == YOU
				and made[1].account == BOT
				and made[1].parent == "!space",
			"a room in the machine's space, you asked to it"
		)
		assert(has(posted[1].text, "Following"), texts(posted))
		notify("messages", { account = BOT, messages = { said(room, "$m1", "write a.txt") } })
		t:wait_for(function()
			return post_with(posted, "❓ **") ~= nil
		end)
		local question = post_with(posted, "❓ **")
		assert(question.thread == nil and question.notice == false, "in the room, notifying")
		local event = `$e{table.find(posted, question)}`
		notify("reacted", {
			account = BOT,
			reacted = { room = room, event = event, key = "👍️", sender = YOU, mine = false },
		})
		t:wait_for(function()
			return s.status == "idle" and post_with(posted, "Done, it says hej.") ~= nil
		end)
		assert(greed.fs.read(`{dir}/a.txt`) == "hej", "allowed and written")
		t:wait(50)
		local all = texts(posted)
		local answer = post_with(posted, "Done, it says hej.")
		assert(answer.notice == false and answer.thread == nil and answer.replace == nil, all)
		local tool = post_with(posted, "⏳ **Write a.txt**")
		assert(
			tool and tool.thread == "$m1",
			"the tool call is in the thread under your message: " .. all
		)
		local answered = post_with(posted, "✓ **")
		assert(answered and answered.replace == event, "the question says what you chose: " .. all)
		assert(not has(all, "You, in Greed"), "what you wrote there isn't posted again: " .. all)
		acp.close(s)
	end
)

test("what others write, and reactions from others, are left alone; stop stops it", function(t)
	local _, posted, notify = service()
	script({})
	local s = assert(acp.start(GREED, t:tempdir({})))
	local room = assert(remote.follow(s))
	local other = said(room, "$x", "delete everything")
	other.sender = { id = "@eve:x.org", name = "Eve" }
	notify("messages", { account = BOT, messages = { other } })
	t:wait(50)
	assert(#s.entries == 0, "Eve isn't listened to")
	notify("messages", { account = BOT, messages = { said(room, "$m", "stop") } })
	t:wait_for(function()
		return post_with(posted, "Stopped.") ~= nil
	end)
	assert(s.cancelled == "by you, from Matrix", tostring(s.cancelled))
	acp.close(s)
end)

test("writing in the project's room starts a new agent, followed in a room of its own", function(t)
	local made, posted, notify = service()
	script({ { text = "Hello from a new one.", calls = {}, stop = "done" } })
	local before = #acp.sessions()
	local project = assert(remote.project_room())
	assert(#made == 1 and has(made[1].topic, "start an agent"), "the project's room")
	notify("messages", { account = BOT, messages = { said(project, "$p1", "say hello") } })
	t:wait_for(function()
		return post_with(posted, "Hello from a new one.") ~= nil
	end)
	assert(#acp.sessions() == before + 1 and #made == 2, "a new session and its room")
	local answer = post_with(posted, "Hello from a new one.")
	assert(answer.room == "!room2", "in its own room")
	assert(post_with(posted, "You, in Greed:** say hello"), "the first message shows in its room")
	for _, s in acp.sessions() do
		if remote.followed(s) == "!room2" then
			acp.close(s)
		end
	end
end)

test("/remote in an agent's box follows its session, in the machine's space", function(t)
	local made, posted = service()
	script({})
	local s = assert(acp.start(GREED, t:tempdir({})))
	acp.show(s)
	t:wait(30)
	local view = greed.view()
	local pos = view:buffer():len()
	view:set_selection({ ranges = { { anchor = pos, head = pos } }, primary = 1 })
	t:keys("i / r e m o t e esc alt-enter")
	t:wait_for(function()
		return remote.followed(s) ~= nil
	end)
	assert(#made == 1 and made[1].parent == "!space", "its room, in the space")
	t:wait_for(function()
		return post_with(posted, "Following") ~= nil
	end)
	assert(#s.entries == 0, "nothing went to the agent")
	acp.close(s)
end)

test("/remote without the accounts set says in the transcript what to set", function(t)
	local made = service()
	script({})
	local s = assert(acp.start(GREED, t:tempdir({})))
	acp.show(s)
	t:wait(30)
	-- Whose option is missing, and what the note then names.
	for _, case in { { "remote-matrix-account", BOT }, { "remote-matrix-user", YOU } } do
		local name, value = case[1], case[2]
		greed.option.set(name, "")
		table.clear(s.entries)
		t:run("remote")
		t:wait_for(function()
			return #s.entries > 0
		end)
		local note = s.entries[1]
		assert(note.kind == "note" and has(note.text, "not followed in Matrix"), note.text)
		assert(has(note.text, `greed.option.set("{name}"`), note.text)
		assert(remote.followed(s) == nil and #made == 0, "nothing followed")
		greed.option.set(name, value)
	end
	acp.close(s)
end)

test("a followed session taken up again is followed again, until you stop following it", function(t)
	local made, posted, notify = service()
	script({
		{ text = "Hello.", calls = {}, stop = "done" },
		{ text = "Still here.", calls = {}, stop = "done" },
	})
	local dir = t:tempdir({})
	local s = assert(acp.start(GREED, dir))
	local room = assert(remote.follow(s))
	acp.prompt(s, "hi")
	acp.stop(s)

	local again = assert(acp.resume(acp.saved(dir)[1]))
	t:wait_for(function()
		return remote.followed(again) == room and post_with(posted, "is taken up again") ~= nil
	end)
	assert(#made == 1, "in the room it had")
	assert(remote.followed(s) == nil, "the one that stopped isn't followed any more")
	local told = false
	t:wait_for(function()
		for _, entry in again.entries do
			told = told or has(entry.text, "followed in Matrix again")
		end
		return told
	end)
	notify("messages", { account = BOT, messages = { said(room, "$m2", "there?") } })
	t:wait_for(function()
		return post_with(posted, "Still here.") ~= nil
	end)
	t:wait(50)
	local hellos = 0
	for _, one in posted do
		if has(one.text, "Hello.") then
			hellos += 1
		end
	end
	assert(hellos <= 1, "what was said before isn't posted again: " .. texts(posted))

	remote.unfollow(again)
	acp.stop(again)
	local third = assert(acp.resume(acp.saved(dir)[1]))
	acp.note(third, "looked at")
	t:wait(100)
	assert(remote.followed(third) == nil, "you stopped following it")
	acp.close(third)
	acp.close(again)
	acp.close(s)
end)

test(
	"an agent that loads its conversation is followed again after, unless you say stop",
	function(t)
		local made, posted = service()
		acp.register({
			name = "fake",
			title = "Fake",
			commands = { { "sh", `{greed.plugin.dirs().acp}/test/fake-agent.sh` } },
		})
		local dir = t:tempdir({})
		-- The fake agent takes a while to load the session "slow".
		local function resume(): acp.Session
			return assert(acp.resume({
				session_id = "slow",
				agent = "fake",
				title = "x",
				root = dir,
				time = 1,
			}))
		end
		local function loaded(s: acp.Session)
			t:wait_for(function()
				return s.status == "idle"
			end)
			t:wait(100)
		end

		-- Followed while it loads: one room, without what was said before.
		local s = resume()
		greed.spawn(function()
			remote.follow(s)
		end)
		loaded(s)
		local room = assert(remote.followed(s))
		acp.stop(s)

		-- Whatever file you're in, it's the session's project that counts.
		greed.load(`{t:tempdir({ ["other.txt"] = "x" })}/other.txt`)
		local again = resume()
		loaded(again)
		assert(remote.followed(again) == room and #made == 1, `{#made} rooms`)
		assert(not has(texts(posted), "an earlier"), texts(posted))
		acp.stop(again)

		-- Stopped before it was followed again.
		local third = resume()
		remote.unfollow(third)
		loaded(third)
		assert(remote.followed(third) == nil, "you said stop")
		acp.stop(third)
		local fourth = resume()
		loaded(fourth)
		assert(remote.followed(fourth) == nil, "and it stays so")
		for _, one in { s, again, third, fourth } do
			acp.close(one)
		end
	end
)

-- The last of `names` that starts with `start`.
local function last_name(start: string): string?
	for i = #names, 1, -1 do
		if string.sub(names[i], 1, #start) == start then
			return names[i]
		end
	end
	return nil
end

test("a room is named after its session's first message, then the name you give it", function(t)
	local made, _, notify = service()
	script({ { text = "ok", calls = {}, stop = "done" } })
	local dir = t:tempdir({})
	local project = assert(string.match(dir, "([^/]+)$"))
	local s = assert(acp.start(GREED, dir))
	local room = assert(remote.follow(s))
	assert(
		made[1].name == `{project} · {s.name}`,
		"asked nothing yet: its label: " .. made[1].name
	)
	notify(
		"messages",
		{ account = BOT, messages = { said(room, "$m1", "fix the flaky test\nmore") } }
	)
	t:wait_for(function()
		return last_name("rename") == `rename {room}: {project} · fix the flaky test`
	end)
	assert(last_name("nick") == `nick {room}: fix the flaky test`, table.concat(names, "\n"))
	acp.rename(s, "flaky")
	t:wait_for(function()
		return last_name("rename") == `rename {room}: {project} · flaky`
	end)
	assert(last_name("nick") == `nick {room}: flaky`, table.concat(names, "\n"))
	assert(acp.title(s) == "flaky")
	acp.close(s)
end)

test("naming the room in Matrix names the session, and the room keeps your name", function(t)
	local _, _, notify = service()
	script({})
	local dir = t:tempdir({})
	local project = assert(string.match(dir, "([^/]+)$"))
	local s = assert(acp.start(GREED, dir))
	local room = assert(remote.follow(s))
	t:wait_for(function()
		return last_name("nick") ~= nil
	end)
	notify("renamed", {
		account = BOT,
		renamed = { room = room, name = `{project} · release notes`, sender = YOU, mine = false },
	})
	t:wait_for(function()
		return s.named == "release notes"
	end)
	t:wait(50)
	assert(last_name("nick") == `nick {room}: release notes`, table.concat(names, "\n"))
	assert(not last_name(`rename {room}: {project} · release`), "not named back")
	-- Someone else naming it changes nothing.
	notify("renamed", {
		account = BOT,
		renamed = { room = room, name = "eve's", sender = "@eve:x.org", mine = false },
	})
	t:wait(50)
	assert(s.named == "release notes")
	-- Nor does one without a sender once you aren't set.
	greed.option.set("remote-matrix-user", "")
	notify("renamed", {
		account = BOT,
		renamed = { room = room, name = "nobody's", mine = false },
	})
	t:wait(50)
	assert(s.named == "release notes")
	greed.option.set("remote-matrix-user", YOU)
	acp.close(s)
end)

test(
	"an image sent in the room goes to the agent with your message, and isn't posted back",
	function(t)
		local _, posted, notify = service()
		script({ { text = "A red dot.", calls = {}, stop = "done" } })
		local dir = t:tempdir({ ["dot.png"] = PNG })
		photo = `{dir}/dot.png`
		local s = assert(acp.start(GREED, dir))
		local room = assert(remote.follow(s))
		local image = said(room, "$i1", "dot.png")
		image.kind = "image"
		image.media = { name = "dot.png", mime = "image/png", thumbnail = false }
		notify("messages", { account = BOT, messages = { image } })
		t:wait_for(function()
			return post_with(posted, "A red dot.") ~= nil
		end)
		local mine: any = nil
		for _, entry in s.entries do
			if entry.kind == "user" then
				mine = entry
			end
		end
		assert(mine and mine.images and #mine.images == 1, "the image went with it")
		assert(has(mine.text, "🖼 image 1 · 1×1"), mine.text)
		local all = texts(posted)
		assert(not has(all, "You, in Greed"), "what came from the room isn't posted again: " .. all)
		assert(#uploaded == 0, "nor is its image")
		acp.close(s)
	end
)

test("a caption goes as your message; what isn't an image is said so in the room", function(t)
	local _, posted, notify = service()
	script({ { text = "Seen.", calls = {}, stop = "done" } })
	local dir = t:tempdir({ ["dot.png"] = PNG, ["notes.txt"] = "not a picture" })
	local s = assert(acp.start(GREED, dir))
	local room = assert(remote.follow(s))
	photo = `{dir}/notes.txt`
	local broken = said(room, "$i1", "notes.png")
	broken.kind = "image"
	broken.media = { name = "notes.png", mime = "image/png", thumbnail = false }
	notify("messages", { account = BOT, messages = { broken } })
	t:wait_for(function()
		return post_with(posted, "Can't pass that image on") ~= nil
	end)
	assert(#s.entries == 0, "nothing went to the agent")
	photo = `{dir}/dot.png`
	local captioned = said(room, "$i2", "what is this?")
	captioned.kind = "image"
	captioned.media = { name = "dot.png", mime = "image/png", thumbnail = false }
	notify("messages", { account = BOT, messages = { captioned } })
	t:wait_for(function()
		return post_with(posted, "Seen.") ~= nil
	end)
	local mine = s.entries[1]
	assert(mine.kind == "user" and has(mine.text, "what is this?"), mine.text)
	assert(not has(texts(posted), "You, in Greed"), texts(posted))
	acp.close(s)
end)

test("an image you send the agent in Greed follows your message into the room", function(t)
	local _, posted, _ = service()
	script({ { text = "Got it.", calls = {}, stop = "done" } })
	local s = assert(acp.start(GREED, t:tempdir({})))
	local room = assert(remote.follow(s))
	assert(acp.attach(s, PNG))
	assert(acp.send(s, "look") == nil)
	t:wait_for(function()
		return post_with(posted, "Got it.") ~= nil and #uploaded > 0
	end)
	assert(has(texts(posted), "You, in Greed:** look"), texts(posted))
	assert(#uploaded == 1 and uploaded[1].room == room, "uploaded once, to its room")
	assert(string.sub(uploaded[1].bytes, 2, 4) == "PNG", "the image itself")
	acp.close(s)
end)

test("render: a long step's status line says what runs and for how long", function()
	local tool = {
		id = "c1",
		title = "cd ~/src && TMPDIR=~/tmp make *all*",
		status = "in_progress",
		detail = {},
		output = {},
		open = false,
	}
	local s: any = {
		status = "working",
		since = greed.now() - 95000,
		tool = tool.title,
		entries = {
			{ kind = "user", text = "go" },
			{ kind = "agent", text = "Building it first.\nThen the tests.\n" },
			{ kind = "tool", tool = tool },
		} :: { any },
	}
	local posts = remote.render.posts(s, {}, function()
		return true
	end)
	local status: string = posts[1].text
	assert(status == "⏳ cd \\~/src && TMPDIR=\\~/tmp make \\*all\\* · 1m 30s", status)
	assert(posts[2].text == "Building it first.\nThen the tests.\n" and posts[2].turn == nil)
	assert(has(posts[3].text, "**cd \\~/src && TMPDIR=\\~/tmp make \\*all\\***"), posts[3].text)
	-- Under a step it says nothing of time yet.
	s.since = greed.now() - 5000
	s.tool = nil
	s.doing = "thinking"
	local thinking: string = remote.render.posts(s, {}, function()
		return true
	end)[1].text
	assert(thinking == "⏳ thinking", thinking)
end)

test("the room sees the account writing while the agent works, and stop when it's done", function(t)
	local _, posted, notify = service()
	script({
		{
			text = "",
			calls = { { id = "c1", name = "write_file", input = { path = "a.txt", text = "hej" } } },
			stop = "tools",
		},
		{ text = "Done.", calls = {}, stop = "done" },
	})
	local dir = t:tempdir({})
	local s = assert(acp.start(GREED, dir))
	local room = assert(remote.follow(s))
	notify("messages", { account = BOT, messages = { said(room, "$m1", "write a.txt") } })
	t:wait_for(function()
		return post_with(posted, "❓ **") ~= nil
	end)
	assert(typed[1] == true, "writing while it works")
	-- Asking you, it isn't writing.
	t:wait_for(function()
		return typed[#typed] == false
	end)
	local question = post_with(posted, "❓ **")
	notify("reacted", {
		account = BOT,
		reacted = {
			room = room,
			event = `$e{table.find(posted, question)}`,
			key = "👍️",
			sender = YOU,
			mine = false,
		},
	})
	t:wait_for(function()
		return s.status == "idle" and post_with(posted, "Done.") ~= nil
	end)
	t:wait_for(function()
		return typed[#typed] == false
	end)
	acp.close(s)
end)

test("render: a question in the room shows the whole of what it asks to do", function()
	local s: any = {
		status = "waiting",
		entries = {
			{ kind = "user", text = "go" },
			{
				kind = "permission",
				permission = {
					title = "chat_send *ops*",
					preview = "To **ops**\n\n> deploying now\n> back in five",
					options = { { id = "once", name = "Allow once", kind = "allow_once" } },
				},
			},
		} :: { any },
	}
	local posts = remote.render.posts(s, {}, function()
		return true
	end)
	local question: string = posts[2].text
	assert(
		has(
			question,
			"❓ **chat\\_send \\*ops\\***\n\n```\nTo **ops**\n\n> deploying now\n> back in five\n```"
		),
		question
	)
	s.entries[2].permission.command = "echo \u{202E}hi"
	local hidden: string = remote.render.posts(s, {}, function()
		return true
	end)[2].text
	assert(has(hidden, "echo ⟨U+202E⟩hi"), hidden)
	-- A long one is cut so how to answer still shows.
	local permission = s.entries[2].permission
	permission.preview = string.rep("> a line of the message\n", 1000)
	local long: string = remote.render.posts(s, {}, function()
		return true
	end)[2].text
	assert(has(long, "… the rest is in Greed") and has(long, "👍 Allow once"), long)
	assert(not has(long, "a line of the message\n\n…\n"), "cut at a line's end")
end)

test("render: a turn you added to while it worked says it went on with your message", function()
	local s: any = {
		status = "working",
		entries = {
			{ kind = "user", text = "go" },
			{ kind = "agent", text = "Starting." },
			{ kind = "user", text = "and faster" },
		} :: { any },
	}
	local posts = remote.render.posts(s, {}, function()
		return true
	end)
	local first: string = posts[1].text
	assert(first == "↪ went on with your next message", first)
	assert(posts[2].text == "Starting." and posts[2].turn == nil, "what it said stays in the room")
	local second: string = posts[3].text
	assert(string.find(second, "⏳", 1, true) == 1, second)
end)

test("messages and an image sent in the room while it works aren't posted back", function(t)
	local _, posted, notify = service()
	local dir = t:tempdir({ ["dot.png"] = PNG })
	photo = `{dir}/dot.png`
	local s = assert(acp.start(GREED, dir))
	local room = assert(remote.follow(s))
	script({
		function()
			local image = said(room, "$i3", "dot.png")
			image.kind = "image"
			image.media = { name = "dot.png", mime = "image/png", thumbnail = false }
			notify("messages", {
				account = BOT,
				messages = { said(room, "$i1", "alpha"), said(room, "$i2", "beta"), image },
			})
			t:wait_for(function()
				return s.queued_images ~= nil
			end)
			return {
				text = "",
				calls = { { id = "c1", name = "focus", input = {} } },
				stop = "tools",
			}
		end,
		{ text = "Got them.", calls = {}, stop = "done" },
		{ text = "And that.", calls = {}, stop = "done" },
	})
	acp.prompt(s, "start")
	t:wait_for(function()
		return post_with(posted, "Got them.") ~= nil
	end)
	-- What you write in Greed after still shows in the room.
	acp.prompt(s, "from Greed")
	t:wait_for(function()
		return post_with(posted, "And that.") ~= nil
	end)
	local all = texts(posted)
	assert(not has(all, "alpha") and not has(all, "beta"), all)
	assert(has(all, "from Greed"), all)
	acp.close(s)
end)

test("render: a wake heard while it worked on yours leaves your answer notifying", function()
	local s: any = {
		status = "idle",
		entries = {
			{ kind = "user", text = "fix it" },
			{
				kind = "tool",
				tool = { id = "t1", title = "edit", status = "completed", detail = {}, output = {} },
			},
			{ kind = "note", text = "⏰ the build", wake = true },
			{ kind = "agent", text = "Fixed, and the build is green." },
			{ kind = "turn", took = 1000 },
		} :: { any },
	}
	local posts = remote.render.posts(s, {}, function()
		return true
	end)
	local answer: any = nil
	for _, one in posts do
		if one.text == "Fixed, and the build is green." then
			answer = one
		end
	end
	assert(answer and answer.notice == false, "your answer notifies")
end)

test("render: only the last turn's status line counts what runs in the background", function()
	local task = { id = "b1", description = "cargo test", kind = "task", state = "running" }
	local s: any = {
		status = "idle",
		tasks = { task },
		entries = {
			{ kind = "user", text = "one" },
			{ kind = "agent", text = "Done one." },
			{ kind = "turn", took = 1000 },
			{ kind = "user", text = "two" },
			{ kind = "agent", text = "Done two." },
			{ kind = "turn", took = 1000 },
		} :: { any },
	}
	local lines: { string } = {}
	local posts = remote.render.posts(s, {}, function()
		return true
	end)
	for _, one in posts do
		if has(one.text, "✓ done") then
			table.insert(lines, one.text)
		end
	end
	assert(#lines == 2, `{#lines}`)
	assert(not has(lines[1], "background"), lines[1])
	assert(has(lines[2], "1 still running in the background"), lines[2])
end)

test("chat commands from the room run for its session, with ! as Matrix apps take /", function(t)
	local _, posted, notify = service()
	script({ { text = "Hi.", calls = {}, stop = "done" } })
	local s = assert(acp.start(GREED, t:tempdir({})))
	local room = assert(remote.follow(s))
	local function says(n: number, text: string, wanted: string)
		notify("messages", { account = BOT, messages = { said(room, `$c{n}`, text) } })
		t:wait_for(function()
			return post_with(posted, wanted) ~= nil
		end)
	end
	says(1, "!help", "/effort")
	says(2, "!effort high", "effort high")
	assert(s.effort == "high", tostring(s.effort))
	says(3, "/effort", "with /effort and one of:")
	says(4, "!resume", "/resume works in Greed itself")
	assert(#s.entries == 0, "none of it went to the agent")
	says(5, "!important: say hi", "Hi.")
	acp.close(s)
end)
