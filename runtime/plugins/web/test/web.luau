local test = require("@greed/test")
local greed = require("@greed")
local core = require("@core")
local hub = require("@hub")
local web = require("@web")
local chat = require("@chat")
local mail = require("@mail")

-- What the page was sent, by connection, and which connections were
-- closed, while `run` goes.
local function captured(run: (sent: { [number]: { any } }, closed: { [number]: boolean }) -> ())
	local sent: { [number]: { any } } = {}
	local closed: { [number]: boolean } = {}
	local before = web.transport
	web.transport = {
		send = function(connection: number, text: string)
			sent[connection] = sent[connection] or {}
			table.insert(sent[connection], (greed.json.decode(text)))
		end,
		close = function(connection: number)
			closed[connection] = true
		end,
	}
	local ok, err = pcall(function()
		run(sent, closed)
	end)
	web.transport = before
	web.closed(1)
	web.closed(2)
	web.closed(3)
	assert(ok, tostring(err))
end

local function message(t: { [string]: any }): string
	return greed.json.encode(t)
end

test("a pairing code pairs one device once, and its token signs it in", function(t)
	web.devices.dirs.data = t:tempdir()
	local code = web.devices.code()
	local device, token = web.devices.pair(code, "Chrome on Android")
	assert(device and token and device.name == "Chrome on Android", "paired")
	local again, _, why = web.devices.pair(code, "another")
	assert(again == nil and string.find(tostring(why), "used already", 1, true), why)
	local found = web.devices.find(token :: string)
	assert(found and found.id == (device :: any).id, "signs in")
	assert(web.devices.find("not-a-token") == nil, "a wrong token doesn't")
	local kept = assert(greed.fs.read(`{web.devices.dirs.data}/web-devices.json`))
	assert(not string.find(kept, token :: string, 1, true), "only the token's hash is kept")
	assert(not string.find(kept, code, 1, true), "and the code's")
	assert(web.devices.revoke((device :: any).id), "let go")
	assert(web.devices.find(token :: string) == nil, "and then it doesn't sign in")
end)

test("a pairing code too old doesn't pair", function(t)
	web.devices.dirs.data = t:tempdir()
	local code = web.devices.code()
	-- As if it was made long ago.
	local file = `{web.devices.dirs.data}/web-devices.json`
	local kept = greed.json.decode((assert(greed.fs.read(file))))
	kept.codes[1].expires = os.time() - 1
	assert(greed.fs.write(file, greed.json.encode(kept)))
	local device, _, why = web.devices.pair(code, "late")
	assert(device == nil and string.find(tostring(why), "too old", 1, true), why)
end)

test("a connection hears nothing until it signs in, then what the page shows", function(t)
	web.devices.dirs.data = t:tempdir()
	captured(function(sent, closed)
		web.receive(1, message({ type = "todos" }))
		assert(
			closed[1] and sent[1][1].type == "error" and sent[1][1].kind == "unpaired",
			"refused"
		)

		web.receive(2, "not json")
		assert(closed[2], "not a message")

		local code = web.devices.code()
		web.receive(3, message({ type = "pair", code = code, name = "Firefox on Linux" }))
		local paired = sent[3][1]
		assert(paired.type == "paired" and type(paired.token) == "string", paired.type)
		local status = sent[3][2]
		assert(status and status.type == "status" and #status.machines >= 1, "then the status")
		assert(status.machines[1].here, "this machine first")
		assert(status.machines[1].id == require("@agent").host().id, "by its id")
		assert(not closed[3], "and stays open")

		-- Signing in again later with the token.
		assert(paired.relays == nil, "no relays, unless it may come from anywhere")
		greed.option.set("web-anywhere", true)
		greed.option.set("web-relay", "https://a.example.com https://b.example.com")
		web.closed(1)
		web.closed(2)
		web.receive(1, message({ type = "hello", token = paired.token }))
		assert(sent[1][2].type == "welcome", "welcome")
		assert(sent[1][2].relays[2] == "https://b.example.com", "where to find the machine")
		web.receive(2, message({ type = "hello", token = "wrong" }))
		assert(sent[2][2].kind == "unpaired" and closed[2], "a wrong token is refused")

		-- Let go, its connections close.
		closed[1], closed[3] = nil, nil
		assert(web.revoke(paired.device.id))
		assert(closed[1] and closed[3], "its connections close")
	end)
end)

test("the pairing code is drawn as lines of half blocks, two rows a line", function()
	local lines = web.qr_lines("https://eris.tail1234.ts.net/#pair=00ff")
	local rows = greed.text.qr("https://eris.tail1234.ts.net/#pair=00ff")
	local size = #rows + 4
	assert(#lines == math.ceil(size / 2), `{#lines} lines for {size} rows`)
	for _, line in lines do
		assert(utf8.len(line) == size, "square")
		assert(not string.find(line, "[^ ▀▄█]"), line)
	end
	assert(lines[1] == string.rep("█", size), "a light border on top")
end)

test(":web-pair shows a code to scan and the link it holds", function(t)
	web.devices.dirs.data = t:tempdir()
	t:buffer("|x")
	t:run("web-pair")
	local shown = t:floats()[1]
	assert(string.find(shown, "/#pair=%x+"), shown)
	assert(string.find(shown, "█", 1, true), "the code")
	assert(string.find(shown, "web-serve", 1, true), "how to serve it, since nothing does here")
	t:keys("q")
	assert(#t:floats() == 0, "q closes it")
	assert(#web.devices.list() == 0, "nothing is paired until a device uses it")
end)

test(":web-pair's link is whole however long, y copies it and o opens it", function(t)
	web.devices.dirs.data = t:tempdir()
	local url = web.url
	web.url = function(): string
		return `https://{string.rep("long", 60)}.example.com`
	end
	local opened: string? = nil
	local open_web = core.file.open_web
	core.file.open_web = function(uri: string): (boolean, string?)
		opened = uri
		return true, nil
	end
	local ok, err = pcall(function()
		t:buffer("|x")
		t:run("web-pair")
		local link = assert(string.match(t:floats()[1], "https://%S+/#pair=%x+"), t:floats()[1])
		t:keys("y")
		local copied = greed.clipboard.get()
		assert(copied and copied[1] == link, "the whole link")
		t:keys("o")
		assert(opened == link, tostring(opened))
		t:keys("q")
	end)
	web.url, core.file.open_web = url, open_web
	assert(ok, tostring(err))
end)

test(":web-pair closes by itself once a device paired", function(t)
	web.devices.dirs.data = t:tempdir()
	web.PAIR_LOOK = 10
	t:buffer("|x")
	t:run("web-pair")
	local code = assert(string.match(t:floats()[1], "/#pair=(%x+)"))
	greed.sleep(50)
	assert(#t:floats() == 1, "open while nothing paired")
	local life = web.devices.CODE_LIFE
	web.devices.CODE_LIFE = 0
	t:wait_for(function()
		return string.match(t:floats()[1], "/#pair=(%x+)") ~= code
	end)
	web.devices.CODE_LIFE = life
	assert((web.devices.pair(web.devices.code(), "Safari on iPhone")))
	t:wait_for(function()
		return #t:floats() == 0
	end)
	web.PAIR_LOOK = 1000
end)

test("a pairing code pairs nothing once another one paired a device", function(t)
	web.devices.dirs.data = t:tempdir()
	web.PAIR_LOOK = 10
	t:buffer("|x")
	t:run("web-pair")
	assert((web.devices.pair(web.devices.code(), "phone")))
	local file = `{web.devices.dirs.data}/web-devices.json`
	t:wait_for(function()
		return #greed.json.decode((assert(greed.fs.read(file)))).codes == 0
	end)
	assert(#t:floats() == 0, "its window closed")
	web.PAIR_LOOK = 1000
end)

test(":web-pair shows a code only once the hub expects it, and why it doesn't", function(t)
	web.devices.dirs.data = t:tempdir()
	web.PAIR_LOOK = 10
	local answering, reachable = false, false
	local expected: { [string]: boolean } = {}
	local dropped: { string } = {}
	local writer, call = web.writer, hub.call
	web.writer = function(): string?
		return "work"
	end
	hub.call = function(_, _, params): (any, string?)
		while not answering do
			greed.sleep(5)
		end
		if params.drop then
			table.insert(dropped, params.hash)
		elseif reachable then
			expected[params.hash] = true
		end
		return nil, if reachable then nil else "work doesn't answer"
	end
	local ok, err = pcall(function()
		t:buffer("|x")
		t:run("web-pair")
		assert(not string.find(t:floats()[1], "#pair=", 1, true), "no code yet")
		answering = true
		t:wait_for(function()
			return string.find(t:floats()[1], "work doesn't answer", 1, true) ~= nil
		end)
		assert(not string.find(t:floats()[1], "#pair=", 1, true), "no code that wouldn't work")
		reachable = true
		t:wait_for(function()
			return string.find(t:floats()[1], "#pair=", 1, true) ~= nil
		end)
		local code = assert(string.match(t:floats()[1], "/#pair=(%x+)"))
		local hash = greed.hash.sha256(code)
		assert(expected[hash], "the hub expects the one shown")
		t:keys("q")
		t:wait_for(function()
			return #dropped > 0
		end)
		assert(#dropped == 1 and dropped[1] == hash, "and no more once it's closed")
	end)
	web.writer, hub.call = writer, call
	web.PAIR_LOOK = 1000
	assert(ok, tostring(err))
end)

test("a change that can't be written says why", function()
	local data = web.devices.dirs.data
	web.devices.dirs.data = nil
	local why = web.change("web/code", { hash = "00" })
	web.devices.dirs.data = data
	assert(why and string.find(why, "no data folder", 1, true), why)
end)

test("a device let go while a session starts gets no agent in it", function(t)
	web.devices.dirs.data = t:tempdir()
	local called: { string } = {}
	local call = hub.call
	hub.call = function(_, method): (any, string?)
		table.insert(called, method)
		assert(web.revoke(web.devices.list()[1].id))
		return { session = "wrath" }
	end
	web.projects["eris:/src/wrath"] = { place = { session = "greed" }, root = "/src/wrath" }
	local ok, err = pcall(function()
		captured(function(_, closed)
			web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			web.receive(1, message({ type = "new", place = "eris:/src/wrath", agent = "claude" }))
			assert(closed[1], "refused")
		end)
	end)
	hub.call = call
	web.projects["eris:/src/wrath"] = nil
	assert(ok, tostring(err))
	assert(#called == 1 and called[1] == "web/session", table.concat(called, ", "))
end)

test(":web-pair waits for the first connection from anywhere to show a code", function(t)
	web.devices.dirs.data = t:tempdir()
	web.PAIR_LOOK = 10
	greed.option.set("web-serve", true)
	greed.option.set("web-anywhere", true)
	t:buffer("|x")
	t:run("web-pair")
	assert(string.find(t:floats()[1], "still starting", 1, true), t:floats()[1])
	assert(not string.find(t:floats()[1], "█", 1, true), "no code that wouldn't work")
	local kept = { secret = string.rep("0f", 32), machine = string.rep("ab", 32) }
	assert(greed.fs.write(`{web.devices.dirs.data}/web-iroh-key.json`, greed.json.encode(kept)))
	t:wait_for(function()
		return string.find(t:floats()[1], "#machine=ab", 1, true) ~= nil
	end)
	t:keys("q")
	web.PAIR_LOOK = 1000
end)

test("a pairing code pairs nothing once its window closed", function(t)
	web.devices.dirs.data = t:tempdir()
	web.PAIR_LOOK = 10
	t:buffer("|x")
	t:run("web-pair")
	local code = assert(string.match(t:floats()[1], "/#pair=(%x+)"))
	t:keys("q")
	local file = `{web.devices.dirs.data}/web-devices.json`
	t:wait_for(function()
		return #greed.json.decode((assert(greed.fs.read(file)))).codes == 0
	end)
	assert(web.devices.pair(code, "late") == nil, "it's gone")
	web.PAIR_LOOK = 1000
end)

test("a device let go elsewhere is heard no more, and doesn't come back", function(t)
	web.devices.dirs.data = t:tempdir()
	local device, token = web.devices.pair(web.devices.code(), "phone")
	assert(device and token)
	captured(function(sent, closed)
		web.receive(1, message({ type = "hello", token = token }))
		assert(sent[1][1].type == "welcome")
		-- As another session's edit of the file.
		assert(web.devices.revoke(device.id))
		web.receive(1, message({ type = "todo-add", text = "no" }))
		local last = sent[1][#sent[1]]
		assert(last.kind == "unpaired" and closed[1], greed.json.encode(last))
		web.receive(2, message({ type = "hello", token = token }))
		assert(sent[2][1].kind == "unpaired" and closed[2], "nor signed in again")
	end)
	assert(#web.devices.list() == 0)
end)

test("a device sees the agents only, until you say otherwise", function(t)
	web.devices.dirs.data = t:tempdir()
	local device, token = web.devices.pair(web.devices.code(), "phone")
	assert(device and token)
	local id = device.id
	assert(web.devices.sees(device, "agents") and not web.devices.sees(device, "chat"))
	assert(not web.devices.sees(device, "nonsense"), "nothing it doesn't know")
	assert(not web.devices.let_see(id, "nonsense", true), "nor lets it")
	captured(function(sent, closed)
		web.receive(1, message({ type = "hello", token = token }))
		local sees = sent[1][1].sees
		assert(sees.agents == true and sees.chat == false, greed.json.encode(sees))
		web.receive(1, message({ type = "visible", visible = true }))
		assert(not closed[1], "nothing changed")

		-- Changed, it connects again and hears what it may see now.
		assert(web.change("web/see", { id = id, area = "chat", on = true }) == nil)
		assert(closed[1] and sent[1][#sent[1]].kind == "changed", "its connection ends")
		web.receive(2, message({ type = "hello", token = token }))
		assert(sent[2][1].sees.agents and sent[2][1].sees.chat, "both")
	end)
	local why = web.change("web/see", { id = "gone", area = "chat", on = true })
	assert(why and string.find(why, "isn't paired", 1, true), why)
end)

test("a device that may not see the agents hears nothing of them", function(t)
	web.devices.dirs.data = t:tempdir()
	local device, token = web.devices.pair(web.devices.code(), "phone")
	assert(device and token)
	assert(web.let_see(device.id, "agents", false))
	local called = false
	local snapshot, call = web.snapshot, hub.call
	hub.call = function(): (any, string?)
		called = true
		return {}
	end
	web.snapshot = function(): any
		local session = {
			name = "greed",
			service = false,
			agents = { { label = "secret work" } },
			asking = {},
		}
		return {
			type = "status",
			machines = {
				{ name = "eris", here = true, sessions = { session }, assistant = { jobs = {} } },
				{ name = "far", here = false, sessions = { session }, assistant = { jobs = {} } },
			},
			colors = { bg = "#000000" },
		}
	end
	web.places["eris/greed/agent-session:1"] =
		{ place = { session = "greed" }, id = "agent-session:1" }
	local ok, err = pcall(function()
		captured(function(sent, closed)
			web.receive(1, message({ type = "hello", token = token }))
			local status = sent[1][2]
			assert(#status.machines == 1 and status.machines[1].name == "eris", "where it is")
			assert(#status.machines[1].sessions == 0 and status.machines[1].assistant == nil)
			assert(status.colors.bg == "#000000", "and its colours")
			for _, asked in
				{
					{ type = "open", agent = "eris/greed/agent-session:1" },
					{ type = "send", agent = "eris/greed/agent-session:1", text = "hi" },
					{ type = "new", place = "eris/greed", agent = "claude" },
					{ type = "assistant", what = "ask", params = { question = "what's new?" } },
					{ type = "todos" },
					{ type = "made-up" },
				} :: { { [string]: any } }
			do
				web.receive(1, message(asked))
				local last = sent[1][#sent[1]]
				assert(last.kind == "not-allowed" and last.of == asked.type, asked.type)
			end
			web.receive(1, message({ type = "themes" }))
			assert(sent[1][#sent[1]].type == "themes", "what it looks like is its own")
			assert(not called and not closed[1])
		end)
	end)
	web.snapshot, hub.call = snapshot, call
	web.places["eris/greed/agent-session:1"] = nil
	assert(ok, tostring(err))
end)

test("a device that loses the agents while a session starts gets none in it", function(t)
	web.devices.dirs.data = t:tempdir()
	local called: { string } = {}
	local call = hub.call
	hub.call = function(_, method): (any, string?)
		table.insert(called, method)
		assert(web.let_see(web.devices.list()[1].id, "agents", false))
		return { session = "wrath" }
	end
	web.projects["eris:/src/wrath"] = { place = { session = "greed" }, root = "/src/wrath" }
	local ok, err = pcall(function()
		captured(function(_, closed)
			web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			web.receive(1, message({ type = "new", place = "eris:/src/wrath", agent = "claude" }))
			assert(closed[1], "ended")
		end)
	end)
	hub.call = call
	web.projects["eris:/src/wrath"] = nil
	assert(ok, tostring(err))
	assert(#called == 1 and called[1] == "web/session", table.concat(called, ", "))
end)

test(":web-devices changes what a device may see, and lets it go", function(t)
	web.devices.dirs.data = t:tempdir()
	assert((web.devices.pair(web.devices.code(), "phone")))
	local function shows(text: string)
		local screen = table.concat(t:screen(110, 24), "\n")
		assert(string.find(screen, text, 1, true), screen)
	end
	t:buffer("|x")
	t:run("web-devices")
	shows("phone  sees agents,")
	t:keys("enter")
	shows("Stop it from seeing your agents")
	shows("Let it see your chat")
	t:keys("down enter")
	t:wait_for(function()
		return web.devices.sees(web.devices.list()[1], "chat")
	end)
	assert(web.devices.sees(web.devices.list()[1], "agents"), "the rest stays")
	t:run("web-devices")
	shows("phone  sees agents and chat,")
	t:keys("enter")
	shows("Let it see your mail")
	t:keys("down down down enter")
	t:keys("y")
	t:wait_for(function()
		return #web.devices.list() == 0
	end)
end)

test("a list of devices that can't be read lets none go", function(t)
	web.devices.dirs.data = t:tempdir()
	local device, token = web.devices.pair(web.devices.code(), "phone")
	assert(device and token)
	local file = `{web.devices.dirs.data}/web-devices.json`
	local kept = assert(greed.fs.read(file))
	captured(function(sent, closed)
		web.receive(1, message({ type = "hello", token = token }))
		assert(greed.fs.write(file, "{ half"))
		web.receive(1, message({ type = "visible", visible = true }))
		assert(not closed[1], "it stays")
		assert(not pcall(web.devices.code), "and nothing is written over it")
		assert(greed.fs.read(file) == "{ half")
		assert(greed.fs.write(file, kept))
		assert(sent[1][1].type == "welcome")
	end)
end)

test("one refused is heard no more, and one not signed in says little", function(t)
	web.devices.dirs.data = t:tempdir()
	local _, token = web.devices.pair(web.devices.code(), "phone")
	captured(function(sent, closed)
		web.receive(1, message({ type = "hello", token = "wrong" }))
		assert(closed[1] and #sent[1] == 1)
		web.receive(1, message({ type = "hello", token = token }))
		assert(#sent[1] == 1, "not even with the right token")
		web.receive(2, message({ type = "hello", token = token, x = string.rep("x", 5000) }))
		assert(closed[2] and sent[2][1].type == "error")
		web.receive(3, message({ type = "hello", token = token }))
		web.receive(3, message({ type = "visible", visible = true, x = string.rep("x", 5000) }))
		assert(not closed[3], "signed in, it may say more")
	end)
end)

test("a connection signs in once", function(t)
	web.devices.dirs.data = t:tempdir()
	local device, token = web.devices.pair(web.devices.code(), "phone")
	assert(device and token)
	captured(function(sent, closed)
		web.receive(1, message({ type = "hello", token = token }))
		web.receive(1, message({ type = "hello", token = token }))
		local last = sent[1][#sent[1]]
		assert(last.type == "error" and last.kind == nil and closed[1], "but stays paired")
	end)
end)

test("being seen is noted now and then, not at each sign-in", function(t)
	web.devices.dirs.data = t:tempdir()
	local _, token = web.devices.pair(web.devices.code(), "phone")
	local file = `{web.devices.dirs.data}/web-devices.json`
	local kept = greed.json.decode((assert(greed.fs.read(file))))
	local recent = os.time() - 60
	kept.devices[1].seen = recent
	assert(greed.fs.write(file, greed.json.encode(kept)))
	assert(web.devices.find(token :: string))
	assert(web.devices.list()[1].seen == recent, "a minute ago is close enough")
	kept.devices[1].seen = os.time() - 3600
	assert(greed.fs.write(file, greed.json.encode(kept)))
	assert(web.devices.find(token :: string))
	assert((web.devices.list()[1].seen :: number) > recent, "an hour ago isn't")
end)

test("only the hub writes the paired devices; others ask it", function(t)
	web.devices.dirs.data = t:tempdir()
	local device = assert((web.devices.pair(web.devices.code(), "phone")))
	local asked: { any } = {}
	local answer: string? = nil
	local writer, call = web.writer, hub.call
	web.writer = function(): string?
		return "work"
	end
	hub.call = function(place, method, params)
		table.insert(asked, { session = place.session, method = method, params = params })
		return nil, answer
	end
	local ok, err = pcall(function()
		assert(web.change("web/revoke", { id = device.id }) == nil)
		answer = "it's gone"
		assert(web.change("web/revoke", { id = device.id }) == "it's gone", "and says why not")
	end)
	web.writer, hub.call = writer, call
	assert(ok, tostring(err))
	assert(asked[1].session == "work" and asked[1].method == "web/revoke")
	assert(#web.devices.list() == 1, "untouched here")
	assert(web.change("web/revoke", { id = device.id }) == nil)
	assert(#web.devices.list() == 0, "done here when this is the hub")
end)

test("the page is served from the plugin's folder", function()
	local folder = assert(greed.plugin.dirs().web)
	local server = greed.web.serve({ root = `{folder}/page` })
	local got = greed.http.request({ url = `http://127.0.0.1:{server.port}/`, method = "GET" })
	server:stop()
	assert(got and got.status == 200, tostring(got and got.status))
	assert(string.find(got.body, "<title>Greed</title>", 1, true), got.body)
end)

test(
	"an opened agent's transcript reaches the page, and messages and answers reach the agent",
	function(t)
		web.devices.dirs.data = t:tempdir()
		local hub = require("@hub")
		local stream, call = hub.stream, hub.call
		local started: { any } = {}
		local called: { any } = {}
		local on_change: ((any) -> ())? = nil
		hub.stream = function(place: any, args: any, on_value: any, _on_end: any): any
			table.insert(started, { place = place, args = args })
			on_change = on_value
			-- What it says at once goes along, even before it's returned.
			on_value({ from = 1, count = 1, entries = { { kind = "agent", text = "hi" } } })
			return { kill = function() end }
		end
		hub.call = function(place: any, method: string, params: any): (any, string?)
			table.insert(called, { place = place, method = method, params = params })
			if method == "agent/unqueue" then
				return { text = "hello" }, nil
			end
			return {}, if params.text == "fail" then "it isn't running" else nil
		end
		local ok, err = pcall(function()
			captured(function(sent, _)
				web.receive(
					1,
					message({ type = "pair", code = web.devices.code(), name = "phone" })
				)
				web.places["eris/greed/agent-session:1"] =
					{ place = { session = "greed" }, id = "agent-session:1" }

				web.receive(1, message({ type = "open", agent = "nowhere" }))
				assert(sent[1][#sent[1]].type == "error", "an agent that isn't there")

				web.receive(1, message({ type = "open", agent = "eris/greed/agent-session:1" }))
				assert(
					started[1].place.session == "greed" and started[1].args[2] == "agent-session:1"
				)
				local first = sent[1][#sent[1]]
				assert(
					first.type == "transcript" and first.change.entries[1].text == "hi",
					first.type
				)
				web.receive(
					1,
					message({ type = "open", agent = "eris/greed/agent-session:1", tail = true })
				)
				assert(started[2].args[3] == tostring(web.TAIL), "only its end, when asked so")
				assert(on_change)({
					from = 2,
					count = 2,
					entries = { { kind = "user", text = "more" } },
				})
				assert(sent[1][#sent[1]].change.from == 2, "and what changes")

				web.receive(
					1,
					message({ type = "send", agent = "eris/greed/agent-session:1", text = "go on" })
				)
				assert(called[1].method == "agent/send" and called[1].params.text == "go on")
				assert(sent[1][#sent[1]].type == "done", "sent")
				web.receive(
					1,
					message({ type = "send", agent = "eris/greed/agent-session:1", text = "fail" })
				)
				assert(sent[1][#sent[1]].message == "it isn't running", "why it couldn't")

				web.receive(
					1,
					message({
						type = "answer",
						agent = "eris/greed/agent-session:1",
						question = "q1",
						option = "no",
						note = "not that",
					})
				)
				local answered = called[#called]
				assert(
					answered.method == "agent/answer"
						and answered.params.question == "q1"
						and answered.params.option == "no"
						and answered.params.confirmed == false
						and answered.params.note == "not that"
				)

				-- What's queued comes back, to go in the page's box.
				web.receive(1, message({ type = "unqueue", agent = "eris/greed/agent-session:1" }))
				local taken = sent[1][#sent[1]]
				assert(called[#called].method == "agent/unqueue", called[#called].method)
				assert(taken.type == "done" and taken.of == "unqueue" and taken.text == "hello")
			end)
		end)
		hub.stream, hub.call = stream, call
		assert(ok, tostring(err))
	end
)

test("what a slash command takes is listed and picked at the agent", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local call = hub.call
	local called: { any } = {}
	hub.call = function(_place: any, method: string, params: any): (any, string?)
		table.insert(called, { method = method, params = params })
		if params.name == "gone" then
			return nil, "there's nothing to pick from"
		elseif params.name == "resume" then
			return { chosen = true, id = "agent-session:7" }, nil
		end
		return { choices = { { value = "big", label = "Big", now = false } } }, nil
	end
	local ok: boolean, err: any = pcall(captured, function(sent, _)
		web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
		assert(sent[1][1].choices == true, "the page hears that it can")
		local key = "eris/greed/agent-session:1"
		web.places[key] = { place = { session = "greed" }, id = "agent-session:1" }

		web.receive(1, message({ type = "choices", agent = key, name = "model", path = { "a" } }))
		local got: any = sent[1][#sent[1]]
		assert(got.type == "choices" and got.name == "model" and got.path[1] == "a", got.type)
		assert(got.step.choices[1].value == "big" and called[1].method == "agent/choices")
		assert(called[1].params.id == "agent-session:1" and called[1].params.path[1] == "a")
		web.receive(1, message({ type = "choices", agent = key, name = "gone", path = {} }))
		local refused: any = sent[1][#sent[1]]
		assert(refused.step == nil and string.find(refused.why, "nothing", 1, true), refused.why)

		web.receive(1, message({ type = "choose", agent = key, name = "model", path = { "big" } }))
		local done: any = sent[1][#sent[1]]
		assert(done.type == "done" and done.of == "choose", done.type)
		assert(called[3].method == "agent/choose" and called[3].params.path[1] == "big")
		assert(done.opens == nil, "nothing else to open")
		web.receive(
			1,
			message({ type = "choose", agent = key, name = "resume", path = { "saved:a" } })
		)
		local resumed: any = sent[1][#sent[1]]
		local opens = web.places[resumed.opens]
		assert(opens and opens.id == "agent-session:7", tostring(resumed.opens))
		web.receive(1, message({ type = "choose", agent = key, name = "gone", path = { "x" } }))
		local failed: any = sent[1][#sent[1]]
		assert(failed.type == "error" and failed.of == "choose", failed.type)
		for _, kind in { "choices", "choose" } do
			web.receive(1, message({ type = kind, agent = "left", name = "model", path = {} }))
			local gone: any = sent[1][#sent[1]]
			assert(gone.type == "error" and gone.of == kind, "the sheet hears the agent has left")
		end
	end)
	hub.call = call
	assert(ok, tostring(err))
end)

test("a file goes on a piece at a time, and its name with the message", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local call = hub.call
	local called: { any } = {}
	hub.call = function(_place: any, method: string, params: any): (any, string?)
		table.insert(called, { method = method, params = params })
		if params.data == "bad" then
			return nil, "a file may be 50 MB at most"
		end
		return { file = "f1", size = 3 }, nil
	end
	local ok: boolean, err: any = pcall(captured, function(sent, _)
		web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
		assert(sent[1][1].files == true, "the page hears that it can")
		local key = "eris/greed/agent-session:1"
		web.places[key] = { place = { session = "greed" }, id = "agent-session:1" }
		web.receive(
			1,
			message({ type = "file", agent = key, ref = 4, name = "a.zip", data = "QUJD" })
		)
		local got = sent[1][#sent[1]]
		assert(got.type == "file" and got.ref == 4 and got.file == "f1" and got.size == 3)
		assert(called[1].method == "agent/file" and called[1].params.name == "a.zip")
		web.receive(1, message({ type = "file", agent = key, ref = 5, name = "b", data = "bad" }))
		got = sent[1][#sent[1]]
		assert(got.ref == 5 and got.file == nil and string.find(got.why, "50 MB", 1, true))
		web.receive(1, message({ type = "send", agent = key, text = "x", files = { "f1" } }))
		assert(called[3].params.files[1] == "f1")
	end)
	hub.call = call
	assert(ok, tostring(err))
end)

test("photos go with the next message, and a transcript's images come when asked for", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local call = hub.call
	local called: { any } = {}
	hub.call = function(_place: any, method: string, params: any): (any, string?)
		table.insert(called, { method = method, params = params })
		if method == "agent/image" and params.image == "gone" then
			return nil, "that image isn't in the conversation any more"
		end
		return { data = "QUJD", type = "image/png" }, nil
	end
	local ok: boolean, err: any = pcall(captured, function(sent, _)
		web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
		assert(sent[1][1].images == true, "the page hears that it can")
		local key = "eris/greed/agent-session:1"
		web.places[key] = { place = { session = "greed" }, id = "agent-session:1" }

		web.receive(1, message({ type = "photo", data = "one" }))
		web.receive(1, message({ type = "photo", data = "two" }))
		web.receive(1, message({ type = "send", agent = key, text = "look" }))
		assert(table.concat(called[1].params.images, " ") == "one two", "both, in order")
		web.receive(1, message({ type = "send", agent = key, text = "again" }))
		assert(called[2].params.images == nil, "and only once")
		for _ = 1, web.PHOTOS + 1 do
			web.receive(1, message({ type = "photo", data = "x" }))
		end
		web.receive(1, message({ type = "send", agent = key, text = "many" }))
		assert(#called == 2 and sent[1][#sent[1]].type == "error", "too many are refused")

		web.receive(1, message({ type = "image", agent = key, image = "abc" }))
		local got = sent[1][#sent[1]]
		assert(got.type == "image" and got.image == "abc" and got.data == "QUJD", got.type)
		assert(got.kind == "image/png" and called[3].params.id == "agent-session:1", got.kind)
		web.receive(1, message({ type = "image", agent = key, image = "gone" }))
		got = sent[1][#sent[1]]
		assert(got.data == nil and string.find(got.why, "any more", 1, true), got.why)
	end)
	hub.call = call
	assert(ok, tostring(err))
end)

test("an agent is started from the page, in a session or a project without one", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local call = hub.call
	local called: { any } = {}
	local serves = true
	hub.call = function(place: any, method: string, params: any): (any, string?)
		table.insert(called, { place = place, method = method, params = params })
		if method == "agent/kinds" then
			return { agents = { { name = "claude", title = "Claude Code" } } }
		elseif method == "web/projects" then
			return if serves then { projects = { "/src/wrath" } } else nil
		elseif method == "web/session" then
			if params.root == "/src/wrath" then
				return { session = "wrath" }
			end
			return nil, "there's no folder there"
		elseif params.agent == "claude" then
			return { id = "agent-session:4" }
		end
		return nil, "no agent called that"
	end
	local ok, err = pcall(function()
		captured(function(sent, _)
			web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			local here = web.snapshot().machines[1]
			-- Tests run in no session; this machine's hub, as a page finds it.
			web.sessions["eris/greed"] = { session = "greed" }
			web.projects["eris:/src/wrath"] = {
				place = { session = "greed", via = "eris", machine = "eris" },
				root = "/src/wrath",
			}
			web.projects["eris:/gone"] = { place = { session = "greed" }, root = "/gone" }
			local function start(place: string, name: string): any
				web.receive(1, message({ type = "new", place = place, agent = name, own = true }))
				return sent[1][#sent[1]]
			end
			local started = start("eris/greed", "claude")
			assert(started.type == "started" and started.place == "eris/greed", started.message)
			assert(started.agent == `{here.name}/greed/agent-session:4`, started.agent)
			assert(start("eris/greed", "x").message == "no agent called that")
			assert(called[1].params.own == true and called[1].place.session == "greed")
			web.snapshot()
			assert(web.places[started.agent], "known until its session says so")

			called = {}
			started = start("eris:/src/wrath", "claude")
			assert(started.agent == "eris/wrath/agent-session:4", started.message)
			assert(called[1].method == "web/session" and called[1].place.session == "greed")
			local there = called[2].place
			assert(there.session == "wrath" and there.via == "eris", "in the project's session")

			assert(start("eris:/gone", "claude").message == "there's no folder there")
			assert(start("nowhere", "claude").type == "error")
		end)
	end)
	hub.call = call
	assert(ok, tostring(err))
end)

test("folders open from a page only in your home folder", function()
	assert(web.folder("~", "/home/me") == "/home/me")
	assert(web.folder("~/src/", "/home/me") == "/home/me/src")
	assert(web.folder("/home/me/src//", "/home/me") == "/home/me/src")
	assert(web.folder("/home/mean", "/home/me") == nil, "a neighbour that starts the same")
	assert(web.folder("/etc", "/home/me") == nil)
	assert(web.folder("~/../other", "/home/me") == nil)
	assert(web.folder("~/./src", "/home/me") == nil)
	assert(web.folder("~user/src", "/home/me") == nil)
	assert(web.folder("src", "/home/me") == nil)
	assert(web.folder("~/a//b", "/home/me/") == "/home/me/a/b")
	assert(web.folder("/etc", "") == nil, "no home, no folders")
	assert(web.folder("/", "") == nil)
	assert(web.folder("/etc", "/") == "/etc", "home being / is everything")
end)

test("a folder's folders are listed for a page, and an agent starts there", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local call = hub.call
	local called: { any } = {}
	hub.call = function(place: any, method: string, params: any): (any, string?)
		table.insert(called, { place = place, method = method, params = params })
		if method == "web/folders" then
			if params.path == "~/src/" then
				return { path = "/home/me/src", folders = { "greed", "wrath" } }
			end
			return nil, "only folders in your home folder"
		elseif method == "web/session" then
			return { session = "src" }
		end
		return { id = "agent-session:7" }
	end
	local ok, err = pcall(function()
		captured(function(sent, _)
			web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			web.asked["eris"] = { session = "greed", via = "eris", machine = "eris" }
			local function folders(machine: string, path: string): any
				web.receive(1, message({ type = "folders", machine = machine, path = path }))
				t:wait_for(function()
					local last = sent[1][#sent[1]]
					return last.type == "folders" and last.asked == path
				end)
				return sent[1][#sent[1]]
			end
			local listed = folders("eris", "~/src/")
			assert(listed.path == "/home/me/src" and listed.key == "eris:/home/me/src", listed.key)
			assert(#listed.folders == 2 and listed.folders[2] == "wrath")
			assert(folders("eris", "/etc/").why == "only folders in your home folder")
			assert(folders("attic", "~/").why == "that machine isn't known here")

			web.receive(1, message({ type = "new", place = listed.key, agent = "claude" }))
			local started = sent[1][#sent[1]]
			assert(
				started.type == "started" and started.agent == "eris/src/agent-session:7",
				started.message
			)
			assert(called[3].method == "web/session" and called[3].params.root == "/home/me/src")
		end)
	end)
	hub.call = call
	assert(ok, tostring(err))
end)

test("the page hears which projects each machine has and what can start there", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local call, sessions = hub.call, hub.sessions
	local asked: { string } = {}
	hub.sessions = function(): any
		return {
			{ session = "chat.service", machine = "eris", via = "eris", status = {} },
			{
				session = "greed",
				machine = "eris",
				machine_id = "e715",
				via = "eris",
				status = { root = "/src/greed" },
			},
			{ session = "old", machine = "attic", via = "attic", status = {} },
		}
	end
	hub.call = function(place: any, method: string): (any, string?)
		table.insert(asked, `{place.session} {method}`)
		if place.session == "old" then
			return nil, "unknown method"
		elseif method == "agent/kinds" then
			return { agents = { { name = "claude", title = "Claude Code" } } }
		end
		return { projects = { "/src/greed", "/src/wrath" } }
	end
	local ok, err = pcall(function()
		captured(function(sent, _)
			web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			for _, machine in web.snapshot().machines do
				if machine.name == "eris" then
					assert(machine.id == "e715", "known by its own id")
				elseif machine.name == "attic" then
					assert(machine.id == nil, "an older one says none, which isn't this one's")
				end
				for _, session in machine.sessions do
					assert(session.service == (session.name == "chat.service"), session.name)
				end
			end
			web.receive(1, message({ type = "projects" }))
			local heard: { any } = {}
			for _, said in sent[1] do
				if said.type == "projects" then
					table.insert(heard, said)
				end
			end
			assert(#heard == 1 and heard[1].machine == "eris", "the one that can say")
			assert(heard[1].agents[1].name == "claude" and #heard[1].projects == 2)
			assert(heard[1].projects[2].root == "/src/wrath")
			assert(web.projects[heard[1].projects[2].key].place.session == "greed")
			assert(not table.find(asked, "chat.service agent/kinds"), "asks a project's session")
		end)
	end)
	hub.call, hub.sessions = call, sessions
	assert(ok, tostring(err))
end)

test("an agent whose turn failed shows as failed, with why, until the next", function()
	local hub = require("@hub")
	local sessions = hub.sessions
	local function with(status: string): any
		hub.sessions = function(): any
			local said = {
				id = "agent-session:1",
				agent = "claude",
				status = status,
				failed = "the turn failed: not signed in",
			}
			return {
				{
					session = "calc",
					machine = "eris",
					via = "eris",
					status = { root = "/src/calc", agents = { said } },
				},
			}
		end
		for _, machine in web.snapshot().machines do
			for _, session in machine.sessions do
				if session.name == "calc" then
					return session.agents[1]
				end
			end
		end
		return nil
	end
	local ok, err = pcall(function()
		local agent = assert(with("idle"))
		assert(agent.status == "failed", tostring(agent.status))
		assert(agent.failed == "the turn failed: not signed in", tostring(agent.failed))
		local again = assert(with("working"))
		assert(again.status == "working", "working again: " .. tostring(again.status))
	end)
	hub.sessions = sessions
	assert(ok, tostring(err))
end)

test("the page gets the theme's colours, unless they're the terminal's", function()
	local theme = require("@theme")
	local before = theme.current()
	theme.use("nord")
	local colors = web.colors()
	theme.use("default")
	local none = web.colors()
	theme.use(before)
	assert(colors and string.match(colors.bg, "^#%x+$") and colors.waiting, "nord's")
	assert(none == nil, "the terminal's own aren't known")
end)

test("the page picks from the machine's themes, in the colours the editor has them in", function(t)
	web.devices.dirs.data = t:tempdir()
	local theme = require("@theme")
	local before = theme.current()
	local styles: any = { ["ui.text"] = { bg = "#010203" } }
	theme.define("web-test", { inherits = "nord", styles = styles })
	local said: any = nil
	captured(function(sent, _)
		web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
		assert(sent[1][1].themes, "it says it has them")
		web.receive(1, message({ type = "themes" }))
		said = sent[1][#sent[1]]
	end)
	assert(said.type == "themes", said.type)
	local by: { [string]: any } = {}
	for _, one in said.themes do
		by[one.name] = one.colors
	end
	assert(theme.current() == before, "the editor keeps its own")
	assert(by.default == nil, "the terminal's own aren't known")
	assert(by["web-test"] and by["web-test"].bg == "#010203", "one a plugin added")
	for name, colors in by do
		theme.use(name)
		local worn = assert(web.colors(), name)
		for color, value in worn do
			assert(colors[color] == value, `{name}'s {color}: {colors[color]}, in use {value}`)
		end
	end
	theme.use(before)
end)

test("questions asked on a page are answered from the page", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local answer = hub.answer
	local answered: { any } = {}
	hub.answer = function(place: any, asked: any, answers: any): string?
		table.insert(answered, { place = place, asked = asked, answers = answers })
		return if answers.q == "fail" then "it stopped asking" else nil
	end
	local ok, err = pcall(function()
		captured(function(sent, _)
			web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			web.asks["eris/greed/1"] = { place = { session = "greed" } :: any, asked = { id = 1 } }

			web.receive(
				1,
				message({ type = "reply", ask = "eris/greed/1", answers = { q = "yes" } })
			)
			assert(answered[1].place.session == "greed" and answered[1].answers.q == "yes")
			local done = sent[1][#sent[1]]
			assert(
				done.type == "done" and done.of == "reply" and done.ask == "eris/greed/1",
				done.type
			)

			web.receive(
				1,
				message({ type = "reply", ask = "eris/greed/1", answers = { q = "fail" } })
			)
			local failed = sent[1][#sent[1]]
			assert(failed.type == "error" and failed.message == "it stopped asking", failed.type)

			web.receive(1, message({ type = "reply", ask = "gone", answers = {} }))
			assert(sent[1][#sent[1]].ask == "gone", "questions no longer asked")
			assert(#answered == 2)
		end)
	end)
	hub.answer = answer
	assert(ok, tostring(err))
end)

test("pushes go only to the browsers' push services", function()
	local push = web.push
	assert(push.refused("https://fcm.googleapis.com/fcm/send/abc:APA91b-x_y") == nil)
	assert(push.refused("https://updates.push.services.mozilla.com/wpush/v2/gAAAA") == nil)
	assert(push.refused("https://web.push.apple.com/QHfS2v") == nil)
	for _, wrong in
		{
			"http://fcm.googleapis.com/fcm/send/x",
			"https://fcm.googleapis.com.example.com/x",
			"https://user@fcm.googleapis.com/x",
			"https://fcm.googleapis.com:8443/x",
			"https://127.0.0.1/x",
			"https://example.com/?https://fcm.googleapis.com/x",
			"https://fcm.googleapis.com/x?to=elsewhere",
			string.rep("a", 2000),
		}
	do
		assert(push.refused(wrong), wrong)
	end
	assert(push.refused(42 :: any), "not text")
end)

test("a push is signed for its push service, and says nothing", function(t)
	web.devices.dirs.data = t:tempdir()
	local push = web.push
	local key = push.key()
	assert(push.key().public == key.public, "kept")
	local token = push.token("https://fcm.googleapis.com/fcm/send/x", 1000, "mailto:me@example.com")
	local header, claims, signature = string.match(token, "^([%w_%-]+)%.([%w_%-]+)%.([%w_%-]+)$")
	assert(header and claims and signature, token)
	local function decoded(part: string): any
		local padded = string.gsub(string.gsub(part, "%-", "+"), "_", "/")
		padded ..= string.rep("=", (4 - #padded % 4) % 4)
		return greed.json.decode(assert(greed.base64.decode(padded)))
	end
	assert(decoded(header).alg == "ES256")
	local said = decoded(claims)
	assert(said.aud == "https://fcm.googleapis.com" and said.exp == 1000 + 12 * 3600, said.aud)

	local http = push.http
	local sent: any = nil
	push.http = function(request: any): (any, string?)
		sent = request
		return { status = 201, headers = {}, body = "" }, nil
	end
	local result = push.send("https://fcm.googleapis.com/fcm/send/x", "mailto:me@example.com")
	push.http = http
	assert(result == "sent", result)
	assert(sent.method == "POST" and sent.body == "", "no payload")
	assert(string.find(sent.headers.authorization, `k={key.public}`, 1, true) ~= nil)
end)

test(
	"a device that asked for pushes gets one when something new waits, unless it shows the page",
	function(t)
		web.devices.dirs.data = t:tempdir()
		local push = web.push
		local http = push.http
		local pushed: { string } = {}
		local answer = 201
		push.http = function(request: any): (any, string?)
			table.insert(pushed, request.url)
			return { status = answer, headers = {}, body = "" }, nil
		end
		local function status(questions: { string }): any
			local agents = {}
			for _, question in questions do
				table.insert(agents, { label = "claude", status = "waiting", question = question })
			end
			return {
				machines = {
					{
						name = "eris",
						here = true,
						sessions = { { name = "greed", agents = agents, asking = {} } },
					},
				},
			}
		end
		local endpoint = "https://fcm.googleapis.com/fcm/send/phone"
		local ok, err = pcall(function()
			captured(function(sent, _)
				web.receive(
					1,
					message({ type = "pair", code = web.devices.code(), name = "phone" })
				)
				assert(
					sent[1][1].device.push == false and sent[1][1].device.push_key,
					"the key to subscribe with"
				)
				web.receive(1, message({ type = "subscribe", endpoint = "https://example.com/x" }))
				assert(sent[1][#sent[1]].of == "push", "refused")
				web.receive(1, message({ type = "subscribe", endpoint = endpoint }))
				assert(sent[1][#sent[1]].type == "push" and sent[1][#sent[1]].on == true)
				assert(web.devices.list()[1].push == endpoint, "kept")

				web.watch(status({ "first" }), {})
				web.watch(status({ "first" }), {})
				web.receive(1, message({ type = "visible", visible = true }))
				web.watch(status({ "first", "second" }), {})
				t:wait(50)
				assert(#pushed == 0, "nothing at the first look, nor while it shows the page")

				web.receive(1, message({ type = "visible", visible = false }))
				web.watch(status({ "first", "second", "third" }), {})
				t:wait_for(function()
					return #pushed == 1
				end)
				assert(pushed[1] == endpoint)
				web.watch(status({ "third" }), {})
				t:wait(50)
				assert(#pushed == 1, "nothing new")

				answer = 410
				web.watch(status({ "fourth" }), {})
				t:wait_for(function()
					return web.devices.list()[1].push == nil
				end)

				web.receive(1, message({ type = "unsubscribe" }))
				assert(sent[1][#sent[1]].on == false)
			end)
		end)
		push.http = http
		assert(ok, tostring(err))
	end
)

-- A chat service with an account, a space and three rooms; what it's asked
-- goes in `asked`. Gives the way to send what it says by itself.
local function fake_chat(asked: { any }): (method: string, params: any) -> ()
	chat.backend.reset()
	local function room(id: string, name: string, more: { [string]: any }): any
		local one: { [string]: any } = {
			id = id,
			account = "@anna:x",
			name = name,
			kind = "room",
			unread = 0,
			mentions = 0,
			favourite = false,
			muted = false,
			encrypted = false,
		}
		for key, value in more do
			one[key] = value
		end
		return one
	end
	local function answers(method: string, got: any): (any) -> any
		return function(params: any): any
			table.insert(asked, { method = method, params = params })
			return got
		end
	end
	local notify = chat.backend.use("matrix", {
		rooms = function(): any
			return {
				room("!crew:x", "Crew", { kind = "space" }),
				room("!quiet:x", "Quiet", { active = 1 }),
				room("!plans:x", "Plans", { parent = "!crew:x", unread = 3, mentions = 1 }),
				room("!new:x", "Join us", { kind = "invite" }),
			}
		end,
		timeline = answers("timeline", { items = { { id = "1", event = "$1", text = "lunch?" } } }),
		["timeline.back"] = answers("timeline.back", { more = false }),
		["timeline.close"] = answers("timeline.close", nil),
		send = answers("send", nil),
		read = answers("read", nil),
		react = answers("react", nil),
	})
	notify("account.changed", {
		id = "@anna:x",
		server = "x",
		state = { state = "ready" },
	})
	return notify
end

test("the chat shows on a device that may see it, a room at a time", function(t)
	web.devices.dirs.data = t:tempdir()
	local asked: { any } = {}
	local notify = fake_chat(asked)
	local KEY = "matrix @anna:x"
	local function device(name: string, sees: boolean): string
		local paired, token = web.devices.pair(web.devices.code(), name)
		assert(paired and token)
		if sees then
			assert(web.devices.let_see(paired.id, "chat", true))
		end
		return token
	end
	local yes, no = device("phone", true), device("other", false)
	captured(function(sent)
		-- The last of `type` connection `n` was sent.
		local function last(n: number, type: string): any
			for i = #(sent[n] or {}), 1, -1 do
				if sent[n][i].type == type then
					return sent[n][i]
				end
			end
			return nil
		end
		local function ask(n: number, what: string, more: { [string]: any }?): any
			local one: { [string]: any } =
				{ type = "chat", n = 7, what = what, account = KEY, room = "!plans:x" }
			for key, value in more or {} :: { [string]: any } do
				one[key] = value
			end
			web.receive(n, message(one))
			return last(n, "chat")
		end
		web.receive(1, message({ type = "hello", token = yes }))
		web.receive(2, message({ type = "hello", token = no }))
		t:wait_for(function()
			local now = last(1, "rooms")
			return now ~= nil and #now.rooms > 0
		end)
		local listed = last(1, "rooms")
		assert(listed.accounts[1].key == KEY and listed.accounts[1].state == "ready")
		assert(#listed.rooms == 2, "those you're in")
		assert(listed.rooms[1].name == "Plans" and listed.rooms[1].space == "Crew")
		assert(listed.rooms[1].mentions == 1 and listed.rooms[2].name == "Quiet")
		assert(last(2, "rooms") == nil, "the other hears nothing of it")
		assert(last(2, "welcome").chat == true and last(2, "welcome").sees.chat == false)

		web.receive(
			2,
			message({ type = "chat", n = 1, what = "open", account = KEY, room = "!plans:x" })
		)
		assert(last(2, "error").kind == "not-allowed" and last(2, "chat") == nil)
		assert(#asked == 0, "nor is the service asked")

		local found = ask(1, "find", { event = "$1" })
		assert(found.got and found.got.name == "Plans", greed.json.encode(found))
		assert(ask(1, "find", { room = "!gone:x" }).why == "that room isn't among yours any more")
		assert(ask(1, "send", { text = "hi" }).why == "that room isn't open any more")
		local opened = ask(1, "open")
		assert(opened.n == 7 and opened.got.items[1].text == "lunch?", greed.json.encode(opened))
		notify("timeline.changed", {
			account = "@anna:x",
			room = "!plans:x",
			changes = { { op = "remove", at = 0 } },
		})
		assert(last(1, "room-changed").changes[1].op == "remove")
		notify("typing.changed", { account = "@anna:x", room = "!plans:x", who = { "Bea" } })
		assert(last(1, "room-typing").who[1] == "Bea")
		notify("typing.changed", { account = "@anna:x", room = "!quiet:x", who = { "Cleo" } })
		assert(last(1, "room-typing").who[1] == "Bea", "only what's open")

		-- A thread comes with what started it, whatever of it is fetched.
		notify("messages", {
			account = "@anna:x",
			messages = {
				{
					room = "!plans:x",
					room_name = "Plans",
					event = "$t1",
					sender = { id = "@bea:x", name = "Bea" },
					at = 1792660000000,
					text = "who brings the tent?",
					mine = false,
					direct = false,
				},
			},
		})
		t:wait(50)
		ask(1, "open", { thread = "$t1" })
		t:wait_for(function()
			local first = last(1, "chat").got.first
			return first ~= nil and first.text == "who brings the tent?"
		end)
		assert(ask(1, "open").got.first == nil)

		table.clear(asked)
		assert(ask(1, "send", { text = " \n" }).why == "there's nothing to send")
		assert(ask(1, "send", { text = "noon", reply_to = "$1" }).got == true)
		assert(asked[1].method == "send" and asked[1].params.text == "noon")
		assert(asked[1].params.reply_to == "$1" and asked[1].params.room == "!plans:x")
		assert(ask(1, "send", { text = "no", room = "!quiet:x" }).why, "not in another room")
		assert(ask(1, "react", { event = "$1", key = "👍" }).got == true)
		assert(ask(1, "read").got == true)
		assert(ask(1, "back").got.more == false)
		assert(ask(1, "logout").why == "Greed doesn't know that")
		assert(#asked == 4, tostring(#asked))

		-- A thread of it takes its place, and hears only its own.
		assert(ask(1, "open", { thread = "$1" }).got)
		local heard = #sent[1]
		notify("timeline.changed", { account = "@anna:x", room = "!plans:x", changes = {} })
		assert(#sent[1] == heard, "the room's aren't the thread's")

		-- What it may see is taken back: it hears no more, and nothing stays open.
		table.clear(asked)
		assert(web.let_see(web.devices.list()[1].id, "chat", false))
		t:wait_for(function()
			return asked[1] ~= nil and asked[1].method == "timeline.close"
		end)
		heard = #sent[1]
		notify(
			"timeline.changed",
			{ account = "@anna:x", room = "!plans:x", thread = "$1", changes = {} }
		)
		assert(#sent[1] == heard)
	end)
	chat.backend.reset()
end)

test("a picture in a room comes small, and larger when it's opened", function(t)
	web.devices.dirs.data = t:tempdir()
	fake_chat({})
	local wanted: { boolean? } = {}
	local media, jpeg = chat.backend.media, greed.image.jpeg
	chat.backend.media = function(_, params): (string?, string?)
		table.insert(wanted, params.thumbnail)
		return if params.thumbnail then "a thumbnail" else "a picture", nil
	end
	local longest: { number } = {}
	local unread = false
	web.rooms.jpeg = function(bytes, most): (string?, string?)
		if unread and bytes == "a picture" then
			return nil, "not an image"
		end
		table.insert(longest, most)
		return `{bytes}, small`, nil
	end
	local ok, err = pcall(function()
		captured(function(sent)
			local device, token = web.devices.pair(web.devices.code(), "phone")
			assert(device and token and web.devices.let_see(device.id, "chat", true))
			web.receive(1, message({ type = "hello", token = token }))
			local at = { type = "chat", account = "matrix @anna:x", room = "!plans:x" }
			local function ask(what: string, large: boolean?): any
				at.what, at.event, at.large = what, "$1", large
				web.receive(1, message(at))
				return sent[1][#sent[1]]
			end
			assert(ask("open").got)
			assert(ask("picture").got.jpeg == greed.base64.encode("a picture, small"))
			assert(ask("picture", true).got.jpeg)
			assert(#wanted == 2 and not wanted[1] and not wanted[2], "never its thumbnail")
			unread = true
			assert(ask("picture").got.jpeg == greed.base64.encode("a thumbnail, small"))
		end)
	end)
	chat.backend.media, web.rooms.jpeg = media, jpeg
	chat.backend.reset()
	assert(ok, tostring(err))
	assert(longest[1] == web.rooms.SMALL and longest[2] == web.rooms.LARGE)
end)

test("a video in a room comes in pieces, and links say where they lead", function(t)
	web.devices.dirs.data = t:tempdir()
	fake_chat({})
	chat.backend.use("matrix", {
		timeline = function(): any
			return { items = {} }
		end,
		["timeline.close"] = function()
			return nil
		end,
		preview = function(params: any): any
			return { url = params.url, title = "Plots of land" }
		end,
	}, { "previews" })
	local media, most, size = chat.backend.media, web.pieces.MOST, web.pieces.PIECE
	local fetched = 0
	chat.backend.media = function(_, params): (string?, string?)
		fetched += 1
		return if params.event == "$big" then string.rep("x", 30) else "a whole video", nil
	end
	web.pieces.MOST, web.pieces.PIECE = 20, 8
	local ok, err = pcall(function()
		captured(function(sent)
			local device, token = web.devices.pair(web.devices.code(), "phone")
			assert(device and token and web.devices.let_see(device.id, "chat", true))
			web.receive(1, message({ type = "hello", token = token }))
			local function ask(what: string, more: { [string]: any }): any
				more.type, more.what = "chat", what
				more.account, more.room = "matrix @anna:x", "!plans:x"
				web.receive(1, message(more))
				return sent[1][#sent[1]]
			end
			local opened = ask("open", {}).got
			assert(opened.plays and opened.previews)
			local first = ask("file", { event = "$1", from = 0 }).got
			assert(greed.base64.decode(first.data) == "a whole " and first.size == 13)
			local rest = ask("file", { event = "$1", from = 8 }).got
			assert(greed.base64.decode(rest.data) == "video" and fetched == 1, "fetched once")
			ask("file", { event = "$1", from = 0 })
			assert(fetched == 2, "and not kept once it's there")
			assert(ask("file", { event = "$big", from = 0 }).why, "one too big")
			local led = ask("preview", { url = "https://x.org/plots" }).got
			assert(led.preview.title == "Plots of land", greed.json.encode(led))
			assert(ask("preview", { url = "file:///etc/passwd" }).got.preview == nil)
			greed.option.set("chat-previews", false)
			assert(ask("preview", { url = "https://x.org/plots" }).got.preview == nil)
			assert(ask("open", {}).got.previews == false, "turned off")
		end)
	end)
	greed.option.set("chat-previews", true)
	chat.backend.media, web.pieces.MOST, web.pieces.PIECE = media, most, size
	chat.backend.reset()
	assert(ok, tostring(err))
end)

test("todos are listed, added, ticked and reminded from the page", function(t)
	web.devices.dirs.data = t:tempdir()
	local dir =
		t:tempdir({ ["inbox.md"] = "- [ ] call the bank due:2026-10-20\n- [x] done already\n" })
	greed.option.set("notes-folder", dir)
	greed.option.set("notes-project-folder", `{dir}/.no-project-notes`)
	captured(function(sent, _)
		web.receive(2, message({ type = "todos" }))
		assert(sent[2][1].kind == "unpaired", "not before signing in")
		web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
		web.receive(1, message({ type = "todos" }))
		local listed = sent[1][#sent[1]]
		assert(
			listed.type == "todos" and #listed.todos == 1 and listed.inbox == "inbox",
			listed.type
		)
		local bank = listed.todos[1]
		assert(
			bank.plain == "call the bank" and bank.due == "2026-10-20" and bank.line == 0,
			bank.plain
		)
		-- The inbox goes without saying.
		assert(bank.where == nil and listed.adds_to == nil, tostring(bank.where))

		web.receive(
			1,
			message({
				type = "todo-add",
				text = "buy milk",
				due = "2026-10-21",
				remind = "2026-10-21 09:30",
			})
		)
		assert(sent[1][#sent[1] - 1].of == "todo-add", "added")
		local text = assert(greed.fs.read(`{dir}/inbox.md`))
		assert(
			string.find(text, "- [ ] buy milk due:2026-10-21 remind:2026-10-21 09:30", 1, true),
			text
		)
		-- Without a date from the form, the words say when, as in the editor.
		web.receive(1, message({ type = "todo-add", text = "call mum tomorrow 18:00" }))
		local tomorrow = os.date("%Y-%m-%d", os.time() + 86400) :: string
		text = assert(greed.fs.read(`{dir}/inbox.md`))
		assert(
			string.find(text, `- [ ] call mum due:{tomorrow} remind:{tomorrow} 18:00`, 1, true),
			text
		)
		web.receive(1, message({ type = "todo-add", text = "x", due = "tomorrow" }))
		assert(sent[1][#sent[1] - 1].type == "error", "a date that isn't one")
		web.receive(1, message({ type = "todo-add", text = "  " }))
		assert(sent[1][#sent[1] - 1].type == "error", "no text")

		web.receive(
			1,
			message({
				type = "todo-change",
				note = "inbox",
				line = 0,
				text = bank.text,
				remind = "2026-10-19",
			})
		)
		web.receive(
			1,
			message({
				type = "todo-change",
				note = "inbox",
				line = 0,
				text = bank.text,
				done = true,
			})
		)
		assert(sent[1][#sent[1] - 1].type == "error", "changed since it was listed")
		web.receive(
			1,
			message({
				type = "todo-change",
				note = "inbox",
				line = 0,
				text = `{bank.text} remind:2026-10-19`,
				done = true,
			})
		)
		assert(sent[1][#sent[1] - 1].of == "todo-change", "ticked")
		text = assert(greed.fs.read(`{dir}/inbox.md`))
		assert(
			string.find(text, "- [x] call the bank due:2026-10-20 remind:2026-10-19 done:", 1, true),
			text
		)
	end)
end)

test("a reminder that went off counts as something new waiting", function(t)
	local function at(offset: number): string
		return os.date("%Y-%m-%d %H:%M", os.time() + offset) :: string
	end
	local dir = t:tempdir({
		["inbox.md"] = `- [ ] went remind:{at(-120)}\n- [ ] later remind:{at(7200)}\n- [x] ticked remind:{at(
			-120
		)}\n`,
	})
	greed.option.set("notes-folder", dir)
	greed.option.set("notes-project-folder", `{dir}/.no-project-notes`)
	local went = web.todos.reminded(os.time() - 3600, os.time())
	local keys = {}
	for key in went do
		table.insert(keys, key)
	end
	assert(#keys == 1 and string.find(keys[1], "went", 1, true), table.concat(keys, ","))
end)

test("only pages from this machine's own addresses connect", function()
	greed.option.set("web-url", "https://eris.tail1234.ts.net")
	local ok, err = pcall(function()
		assert(web.admits("http://127.0.0.1:7676", "127.0.0.1:7676"))
		assert(web.admits("http://localhost:7676", "localhost:7676"))
		assert(web.admits("http://[::1]:7676", "[::1]:7676"))
		assert(web.admits("https://eris.tail1234.ts.net", "eris.tail1234.ts.net"))
		assert(
			web.admits("https://eris.tail1234.ts.net", "127.0.0.1:7676"),
			"through tailscale serve"
		)
		assert(web.admits(nil, "127.0.0.1:7676"), "not a browser")
		assert(not web.admits("https://evil.example", "127.0.0.1:7676"), "another site's page")
		assert(
			not web.admits("http://evil.example:7676", "evil.example:7676"),
			"a name pointed here"
		)
		assert(not web.admits(nil, nil), "no host")
	end)
	greed.option.set("web-url", "")
	assert(ok, tostring(err))
end)

test(
	"a connection refused as it opens is heard no more; one that doesn't sign in is closed",
	function(t)
		web.devices.dirs.data = t:tempdir()
		local within = web.SIGN_IN_WITHIN
		web.SIGN_IN_WITHIN = 50
		captured(function(sent, closed)
			greed.spawn(function()
				web.opened({
					connection = 1,
					query = "",
					origin = "https://evil.example",
					host = "127.0.0.1:7676",
				})
			end)
			assert(sent[1][1].kind == "refused" and closed[1], "refused")
			web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			assert(#sent[1] == 1 and #web.devices.list() == 0, "heard no more")

			greed.spawn(function()
				web.opened({ connection = 2, query = "", host = "127.0.0.1:7676" })
			end)
			greed.spawn(function()
				web.opened({ connection = 3, query = "", host = "127.0.0.1:7676" })
			end)
			web.receive(3, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			t:wait_for(function()
				return closed[2] == true
			end)
			t:wait(100)
			assert(not closed[3], "only the one that didn't sign in")
		end)
		web.SIGN_IN_WITHIN = within
	end
)

test("a device unseen for long has to pair again", function(t)
	web.devices.dirs.data = t:tempdir()
	local device, token = web.devices.pair(web.devices.code(), "phone")
	assert(device and token)
	assert(web.devices.find(token), "seen now")
	local idle = web.devices.IDLE
	web.devices.IDLE = -1
	local found = web.devices.find(token)
	web.devices.IDLE = idle
	assert(found == nil and #web.devices.list() == 0, "let go")
end)

test("from anywhere, a program connects devices to the page through relays", function(t)
	local anywhere = web.anywhere
	web.devices.dirs.data = t:tempdir()
	local machine = string.rep("ab", 32)
	local started: { { address: string, relays: { string } } } = {}
	-- It says its key as greed-iroh does and that it's at the relay `at`,
	-- then runs until its input ends.
	local at = "https://relay.example.com"
	anywhere.launch = function(address: string, relays: { string })
		table.insert(started, { address = address, relays = relays })
		local says =
			`read key; echo '\{"machine":"{machine}"}'; echo '\{"relay":"{at}","online":true}'; cat`
		return greed.process.spawn({ "sh", "-c", says })
	end
	greed.option.set("web-page", "https://greed.example.com/")
	greed.option.set("web-relay", "https://relay.example.com")

	anywhere.reconcile("127.0.0.1:7676")
	assert(#started == 0, "only with web-anywhere")
	greed.option.set("web-anywhere", true)
	anywhere.reconcile("127.0.0.1:7676")
	anywhere.reconcile("127.0.0.1:7676")
	assert(#started == 1, `started once: {#started}`)
	assert(started[1].relays[1] == at and started[1].address == "127.0.0.1:7676")
	t:wait_for(function()
		return anywhere.trouble() == nil
	end)
	local link =
		`https://greed.example.com/#machine={machine}&relay=https%3A%2F%2Frelay.example.com&pair=00ff`
	assert(anywhere.link("00ff") == link, anywhere.link("00ff"))
	local path = `{web.devices.dirs.data}/web-iroh-key.json`
	local key = assert(greed.fs.read(path))
	assert(#greed.json.decode(key).secret == 64, "a key of 32 bytes")

	greed.option.set("web-relay", "https://first.example.com  https://relay.example.com")
	anywhere.reconcile("127.0.0.1:7676")
	assert(#started == 2 and #started[2].relays == 2, "started again for other relays")
	assert(greed.fs.read(path) == key, "with the same key")
	assert(
		string.find(anywhere.link("00ff") or "", "first.example.com", 1, true),
		"the preferred one while none is reached"
	)
	t:wait_for(function()
		return anywhere.link("00ff") == link
	end)

	greed.option.set("web-relay", " ")
	anywhere.reconcile("127.0.0.1:7676")
	assert(
		anywhere.link("00ff") == nil
			and string.find(anywhere.trouble() or "", "web-relay is empty", 1, true)
	)

	anywhere.launch = function()
		return greed.process.spawn({ "sh", "-c", "echo 'greed-iroh: no luck' >&2; exit 1" })
	end
	greed.option.set("web-relay", "https://relay.example.com")
	anywhere.reconcile("127.0.0.1:7676")
	t:wait_for(function()
		return string.find(tostring(anywhere.trouble()), "no luck", 1, true) ~= nil
	end)
	anywhere.reconcile("127.0.0.1:7676")
	assert(string.find(tostring(anywhere.trouble()), "no luck", 1, true), "said while it's retried")

	anywhere.reconcile(nil)
	assert(greed.fs.write(path, "not a key"))
	anywhere.reconcile("127.0.0.1:7676")
	assert(string.find(tostring(anywhere.trouble()), "can't read", 1, true), anywhere.trouble())
	assert(greed.fs.read(path) == "not a key", "a key it can't read isn't replaced")
	anywhere.reconcile(nil)
	anywhere.launch = nil
end)

test("an agent shows on the page by the name you gave it", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local sessions = hub.sessions
	hub.sessions = function(): any
		return {
			{
				session = "greed",
				machine = "eris",
				status = {
					agents = {
						{ id = "agent-session:1", label = "Claude Code 2", title = "greed" } :: any,
						{ id = "agent-session:2", label = "Claude Code 3" },
						{ id = "terminal:4", agent = "opencode" },
					},
				},
			},
		}
	end
	local ok, err = pcall(function()
		local names = {}
		for _, machine in web.snapshot().machines do
			for _, session in machine.sessions do
				for _, found in session.agents do
					table.insert(names, found.label)
				end
			end
		end
		assert(table.concat(names, ",") == "greed,Claude Code 3,opencode", table.concat(names, ","))
	end)
	hub.sessions = sessions
	assert(ok, tostring(err))
end)

test("the page reads the docs agents write", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local call = hub.call
	hub.call = function(_place: any, method: string, params: any): (any, string?)
		if method == "doc/list" then
			return { docs = { { name = "ways", title = "Ways", modified = 1 } } }, nil
		elseif params.name == "ways" then
			if method == "doc/file" then
				return { data = "QUJD", kind = "video/mp4", size = params.from + 3, version = "1" },
					nil
			end
			return { name = "ways", title = "Ways", text = "# Ways" }, nil
		end
		return nil, "no doc called gone"
	end
	local ok: boolean, err: any = pcall(captured, function(sent, _)
		web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
		assert(sent[1][1].docs and sent[1][1].doc_files, "the page hears that it can")
		local key = "eris/greed/agent-session:1"
		web.places[key] = { place = { session = "greed" }, id = "agent-session:1" }
		local function asked(what: { [string]: any }): any
			web.receive(1, message(what))
			return sent[1][#sent[1]]
		end
		local listed = asked({ type = "docs", agent = key })
		assert(listed.type == "docs" and listed.docs[1].name == "ways", listed.type)
		local doc = asked({ type = "doc", agent = key, name = "ways" })
		assert(doc.name == "ways" and doc.doc.text == "# Ways", doc.type)
		local gone = asked({ type = "doc", agent = key, name = "gone" })
		assert(gone.doc == nil and gone.why == "no doc called gone", tostring(gone.why))
		local piece =
			asked({ type = "doc-file", agent = key, name = "ways", path = "a.mp4", from = 6 })
		assert(piece.path == "a.mp4" and piece.from == 6 and piece.file.size == 9, piece.type)
		piece = asked({ type = "doc-file", agent = key, name = "gone", path = "a.mp4", from = 0 })
		assert(piece.file == nil and piece.why == "no doc called gone", tostring(piece.why))
		local left = asked({ type = "doc", agent = "left", name = "ways" })
		assert(left.type == "error" and left.of == "doc", left.type)
	end)
	hub.call = call
	assert(ok, tostring(err))
end)

test("a question that only its choices answer keeps them, and why it's asked", function(t)
	web.devices.dirs.data = t:tempdir()
	local hub = require("@hub")
	local sessions, answer = hub.sessions, hub.answer
	local asked: any = {
		id = "question:1",
		title = "A program on eris asks to sign",
		why = "Allowing it goes for this once.",
		pick = true,
		refuses = "Refuse",
		questions = {
			{ id = "answer", question = "A program on eris asks", choices = { "Allow", "Refuse" } },
		},
	}
	hub.sessions = function(): any
		return {
			{ session = "greed", machine = "eris", via = "eris", status = { asking = { asked } } },
		}
	end
	local got: any = nil
	hub.answer = function(_: any, question: any, answers: any): string?
		got = { id = question.id, answer = answers.answer }
		return nil
	end
	local ok, err = pcall(function()
		captured(function(_, _)
			web.receive(1, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			local shown: any = nil
			for _, machine in web.snapshot().machines do
				for _, session in machine.sessions do
					shown = session.asking[1] or shown
				end
			end
			assert(shown.pick and shown.refuses == "Refuse" and shown.why == asked.why)
			web.receive(
				1,
				message({ type = "reply", ask = shown.key, answers = { answer = "Allow" } })
			)
			assert(got.id == "question:1" and got.answer == "Allow")
		end)
	end)
	hub.sessions, hub.answer = sessions, answer
	assert(ok, tostring(err))
end)

test("the page gets what the assistant has, and has it do only what it offers", function(t)
	web.devices.dirs.data = t:tempdir()
	local assistant: any = require("@assistant")
	local sessions, call = hub.sessions, assistant.call
	local has = {
		name = "Assistant",
		jobs = {},
		reports = { { id = "r1", title = "Disk b is full", job = "disks", at = 5, open = 1 } },
	}
	local faked: any = hub
	faked.sessions = function(): any
		return {
			{ session = assistant.SESSION, status = { assistant = has } },
			{
				session = assistant.SESSION,
				machine = "eris",
				via = "eris",
				status = { assistant = has },
			},
			{
				session = assistant.SESSION,
				machine = require("@agent").host().name,
				via = "namesake",
				status = { assistant = { name = "Another", jobs = {}, reports = {} } },
			},
		}
	end
	local called: { any } = {}
	local let_go: string? = nil
	assistant.call = function(method: string, params: any): (any, string?)
		if method == "assistant/ready" then
			if let_go then
				web.devices.revoke(let_go)
			end
			return true, nil
		end
		table.insert(called, { method = method, params = params })
		if method == "assistant/ask" then
			return { id = "agent-session:7" }, nil
		elseif method == "assistant/run" then
			return nil, "the report changed since you opened it: read it again"
		end
		return { id = params.id }, nil
	end
	local ok, err = pcall(function()
		captured(function(sent)
			local function asked(what: string, params: any): any
				web.receive(1, message({ type = "assistant", n = 3, what = what, params = params }))
				return sent[1][#sent[1]]
			end
			assert(asked("report", { id = "r1" }).type == "error" and #called == 0, "not signed in")
			web.closed(1)
			web.receive(2, message({ type = "pair", code = web.devices.code(), name = "phone" }))
			assert(sent[2][1].assistant == "Assistant", "what it's called")
			sent[1], sent[2] = sent[2], nil
			web.receive(1, message({ type = "hello", token = sent[1][1].token }))

			local shown = web.snapshot()
			assert(shown.machines[1].assistant == has, "this machine's")
			assert(shown.machines[2].assistant == nil, "and only this machine's")
			assert(web.waiting(shown)["report:r1\n5"], "a report waits for you")
			has.reports[1].done = true
			assert(not web.waiting(shown)["report:r1\n5"], "until you put it away")

			local got = asked("ask", { question = "what broke?", about = { id = "x" } })
			assert(got.n == 3 and string.find(got.opens, "agent-session:7", 1, true), got.why)
			assert(called[1].params.about == nil, "only the question goes along")
			assert(web.places[got.opens].place.session == assistant.SESSION, "to open at once")
			got = asked("report", { id = "r1" })
			assert(got.got.id == "r1" and got.opens == nil, got.why)
			got = asked("run", { id = "r1", rev = 1 })
			assert(got.got == nil and string.find(got.why, "read it again", 1, true), got.why)
			local before = #called
			assert(asked("ready", {}).why and asked("../object/run", {}).why, "nothing else")
			assert(asked("report", "r1").why and #called == before, "nor anything odd")

			let_go = sent[1][1].device.id
			asked("run", { id = "r1", rev = 1 })
			assert(#called == before, "nor for a device let go while its session starts")
		end)
	end)
	faked.sessions, assistant.call = sessions, call
	assert(ok, tostring(err))
end)

-- Mail of one thread of two messages and one of its own; what's asked of it
-- goes in `asked`. Gives the way to say the mail changed.
local function fake_mail(asked: { any }, file: string?): () -> ()
	local function one(key: string, thread: string, more: { [string]: any }): any
		local made: { [string]: any } = {
			key = key,
			thread = thread,
			from = "Bea Berg <bea@example.com>",
			to = "me@example.com",
			cc = "",
			subject = "Plots",
			date = "2026-12-29T22:36:00+01:00",
			unread = false,
			flagged = false,
			tags = { "INBOX" },
			attachments = {},
			complete = true,
			html = false,
			text = "",
		}
		for name, value in more do
			made[name] = value
		end
		return made
	end
	local quote = "> a\n> b\n> c\n> d\n"
	local all = {
		one("m:1", "t:1", { unread = true, text = `yes\n\nOn Tuesday, I wrote:\n{quote}bye` }),
		one("m:2", "t:1", { from = "me@example.com", text = "plots?" }),
		one("m:3", "t:3", {
			subject = "News",
			html = true,
			attachments = { { name = "a.pdf", mime = "application/pdf", size = 12 } },
		}),
	}
	return mail.backend.use({
		search = function(parsed: any): ({ string }?, string?)
			table.insert(asked, { method = "search", limit = parsed.view.limit })
			local keys = { "m:1", "m:2", "m:3" }
			return table.move(keys, 1, math.min(#keys, parsed.view.limit), 1, {}), nil
		end,
		summaries = function(keys: { string }): any
			local out = {}
			for _, m in all do
				if table.find(keys, m.key) then
					table.insert(out, m)
				end
			end
			return out
		end,
		thread = function(key: string): any
			local messages = {}
			for i = #all, 1, -1 do
				if all[i].key == key or all[i].thread == key or (key == "m:1" and i == 2) then
					table.insert(messages, all[i])
				end
			end
			local first = messages[1]
			return if first
				then { key = first.thread, subject = first.subject, messages = messages }
				else nil
		end,
		find = function(id: string): string?
			return if id == "abc@example.com" then "m:3" else nil
		end,
		render = function(_: string, _: number): any
			return {
				lines = {
					{ { text = "Read " }, { text = "on", style = "link", link = 0 } },
					{ { text = `a{string.rep(" ", 300)}b` } },
					{ { text = "far", style = "link", link = 1 } },
				},
				links = { "https://example.com/x", `https://example.com/{string.rep("x", 5000)}` },
			}
		end,
		act = function(keys: { string }, action: string): (number?, string?, number?, number?)
			table.insert(asked, { method = action, keys = keys })
			return #keys, nil, nil, 41
		end,
		undo = function(number: number?): string?
			return if number == 41 then "changes" else nil
		end,
		sync = function() end,
		attachment = function(_: string, _: number): (string?, string?)
			return file, if file then nil else "it didn't come"
		end,
	} :: any)
end

test("the mail shows on a device that may see it: a list, a thread, and what it does", function(t)
	web.devices.dirs.data = t:tempdir()
	local there = mail.backend.configured
	local asked: { any } = {}
	local file = `{t:tempdir()}/a.pdf`
	assert(greed.fs.write(file, "hello, \xffages"))
	local changed = fake_mail(asked, file)
	mail.backend.configured = function(): boolean
		return true
	end
	local most, size = web.pieces.MOST, web.pieces.PIECE
	local ok, err = pcall(function()
		captured(function(sent)
			local function last(n: number, type: string): any
				for i = #(sent[n] or {}), 1, -1 do
					if sent[n][i].type == type then
						return sent[n][i]
					end
				end
				return nil
			end
			local function ask(n: number, what: string, more: { [string]: any }?): any
				local one: { [string]: any } = { type = "mail", n = 7, what = what }
				for key, value in more or {} :: { [string]: any } do
					one[key] = value
				end
				web.receive(n, message(one))
				return last(n, "mail")
			end
			for n, sees in { true, false } do
				local device, token = web.devices.pair(web.devices.code(), `phone {n}`)
				assert(device and token)
				if sees then
					assert(web.devices.let_see(device.id, "mail", true))
				end
				web.receive(n, message({ type = "hello", token = token }))
			end
			t:wait_for(function()
				return last(1, "mails") ~= nil
			end)
			assert(last(1, "mails").searches[1].name == "Inbox")
			assert(last(2, "welcome").mail == true and last(2, "welcome").sees.mail == false)
			assert(ask(2, "list") == nil and last(2, "error").kind == "not-allowed")
			assert(last(2, "mails") == nil, "the other hears nothing of it")

			local listed = ask(1, "list", { query = "in:inbox", most = 2 }).got
			assert(#listed.rows == 1 and listed.more == true, greed.json.encode(listed))
			local row = listed.rows[1]
			assert(row.from == "Bea Berg" and row.unread and #row.found == 2, "a row a thread")
			assert(#ask(1, "list", { query = "in:inbox" }).got.rows == 2)
			assert(ask(1, "list", { query = "date:nonsense" }).why, "says why a search won't read")

			table.clear(asked)
			local thread = ask(1, "read", { key = "t:1" }).got
			assert(#thread.messages == 2 and thread.messages[1].key == "m:2", "oldest first")
			local parts = thread.messages[2].parts
			assert(#parts == 3 and parts[2].quoted and not parts[3].quoted, "quotes come apart")
			assert(parts[1].lines[1] == "yes" and parts[3].lines[1] == "bye")
			assert(asked[1].method == "read" and asked[1].keys[1] == "t:1", "read is read")

			-- By its Message-ID, as notes have it, and HTML as it reads.
			local news = ask(1, "read", { key = "abc@example.com" }).got
			local line = news.messages[1].parts[1].lines[1]
			assert(line[2].link == "https://example.com/x" and line[2].text == "on")
			assert(news.messages[1].parts[1].lines[2] == "a   b", "columns come closer")
			assert(news.messages[1].parts[1].lines[3][1].link == nil, "no endless links")
			assert(ask(1, "read", { key = "gone" }).why)
			local longest = web.mails.LONGEST
			web.mails.LONGEST = 5
			assert(ask(1, "read", { key = "m:1" }).got.messages[2].cut == true)
			-- What a link leads to counts too.
			web.mails.LONGEST = 20
			assert(ask(1, "read", { key = "m:3" }).got.messages[1].cut == true)
			web.mails.LONGEST = longest

			table.clear(asked)
			local archived = ask(1, "act", { keys = { "m:1" }, action = "archive" }).got
			assert(archived.changed == 1)
			assert(asked[1].method == "archive" and asked[1].keys[1] == "m:1")
			assert(ask(1, "undo", { undo = archived.undo }).got == "changes")
			assert(ask(1, "undo").why, "only a change it made")
			assert(ask(1, "act", { keys = { "m:1" }, action = "tag" }).why)
			assert(ask(1, "act", { keys = {}, action = "archive" }).why)
			assert(ask(1, "send", { to = "x" }).why == "Greed doesn't know that")
			assert(#asked == 1, "nothing else is done")

			web.pieces.PIECE = 8
			local piece = ask(1, "file", { key = "m:3", index = 0, from = 0 }).got
			assert(piece.size == 12 and greed.base64.decode(piece.data) == "hello, \xff")
			piece = ask(1, "file", { key = "m:3", index = 0, from = 8 }).got
			assert(greed.base64.decode(piece.data) == "ages")
			web.pieces.MOST = 4
			assert(ask(1, "file", { key = "m:3", index = 0, from = 0 }).why)

			-- New mail is told once for a burst of changes.
			local heard = #sent[1]
			changed()
			changed()
			t:wait(500)
			assert(#sent[1] == heard + 1 and sent[1][#sent[1]].type == "mails")
		end)
	end)
	web.pieces.MOST, web.pieces.PIECE = most, size
	mail.backend.configured = there
	mail.backend.use(nil)
	assert(ok, tostring(err))
end)
