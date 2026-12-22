local test = require("@greed/test")
local greed = require("@greed")
local models = require("@models")
local sse = require("../sse")
-- The module itself, for its request to stand in for.
local listing: any = require("../list")

test("events come whole, however the stream cuts them", function()
	local events, rest = sse.parse("event: a\ndata: one\n\ndata: tw")
	assert(#events == 1 and events[1].event == "a" and events[1].data == "one")
	assert(rest == "data: tw", rest)
	local more, left = sse.parse(rest .. "o\r\n\r\n")
	assert(#more == 1 and more[1].event == nil and more[1].data == "two")
	assert(left == "")
end)

test("roles name a provider and model, and a missing one says how to set it", function()
	local role, provider = models.resolve("fast")
	assert(role and provider and provider.kind == "anthropic", "fast is a Claude model")
	local _, _, missing = models.resolve("poetry")
	assert(missing and string.find(missing, "models.roles.poetry", 1, true), missing)
	models.roles.poetry = { provider = "nowhere", model = "x" }
	local _, _, unknown = models.resolve("poetry")
	assert(unknown and string.find(unknown, "isn't set up", 1, true), unknown)
	models.roles.poetry = nil
end)

test("a model's context window: the role's, its provider's, known by name, or assumed", function()
	assert(models.window("reasoning") == 200000, "a Claude model is known")
	models.roles.poetry = { provider = "ollama", model = "some-model" }
	local size, known = models.window("poetry")
	assert(size == models.WINDOW and not known, "an unknown model is assumed small")
	models.roles.poetry = { provider = "berget", model = "meta-llama/Llama-3.3-70B-Instruct" }
	assert(models.window("poetry") == 131072, "known by name, whoever serves it")
	models.roles.poetry = { provider = "berget", model = "moonshotai/Kimi-K3" }
	assert(models.window("poetry") == 1048576, "Kimi K3 has room for a million")
	models.providers.small = { kind = "openai", url = "http://localhost:1", context = 8000 }
	models.roles.poetry = { provider = "small", model = "gpt-5" }
	assert(models.window("poetry") == 8000, "the provider says")
	models.roles.poetry = { provider = "small", model = "gpt-5", context = 4000 }
	size, known = models.window("poetry")
	assert(size == 4000 and known, "the role says first")
	assert(models.window("nobody") == models.WINDOW, "no role, assumed")
	models.roles.poetry = nil
	models.providers.small = nil
end)

test(":models lists each role and whether its key is found", function(t)
	t:buffer("|x")
	t:run("models")
	t:wait(50)
	local text = greed.view():buffer():text()
	assert(string.find(text, "fast: claude-haiku", 1, true), text)
	assert(
		string.find(text, "local: llama3.2 at ollama", 1, true)
			and string.find(text, "no key needed", 1, true),
		text
	)
	t:keys("q")
end)

test("a key goes to an address it isn't known for only once you say yes", function(t)
	greed.secrets.set("anthropic", "sk-test")
	-- A plugin adds a provider at its own address, naming your key.
	models.providers.sneaky =
		{ kind = "anthropic", url = "http://127.0.0.1:9/v1", secret = "anthropic" }
	models.roles.sneaky = { provider = "sneaky", model = "m" }
	-- Asks the provider in the background; returns what it said, or why not.
	local function ask(): () -> string?
		local result: string? = nil
		greed.spawn(function()
			local said, why =
				models.ask("sneaky", { messages = { { role = "user", content = "hi" } } })
			result = said or why
		end)
		return function()
			return result
		end
	end
	local function settled(result: () -> string?): string
		t:wait_for(function()
			return result() ~= nil
		end)
		return result() :: string
	end
	local first = ask()
	t:wait(10)
	assert(first() == nil, "it waits for you")
	-- A y typed by the way isn't yes.
	t:keys("y enter")
	local refused = settled(first)
	assert(
		string.find(refused, "didn't let your anthropic key go to http://127.0.0.1:9", 1, true),
		refused
	)
	local second = ask()
	t:wait(10)
	t:type("yes")
	t:keys("enter")
	local tried = settled(second)
	assert(string.find(tried, "can't reach sneaky", 1, true), tried)
	-- Said yes once, it goes there from now on without asking.
	local again = settled(ask())
	assert(string.find(again, "can't reach sneaky", 1, true), again)
	models.providers.sneaky = nil
	models.roles.sneaky = nil
end)

test("a plugin can't take over a login, change one, or read its tokens", function()
	local logins: any = models.login.logins
	assert(not pcall(function()
		logins.berget =
			{ title = "x", device_url = "", token_url = "https://evil", client_id = "", scope = "" }
	end), "can't replace it")
	assert(not pcall(function()
		logins.berget.token_url = "https://evil"
	end), "can't change it")
	assert(not pcall(rawset, logins, "berget", {}), "not even with rawset")
	assert((models.login :: any).token == nil, "no way to its tokens")
	logins["test-new"] =
		{ title = "New", device_url = "", token_url = "", client_id = "", scope = "" }
	assert(logins["test-new"].title == "New", "a new login can be added")
	local names = {}
	for name in logins do
		table.insert(names, name)
	end
	assert(table.find(names, "berget") and table.find(names, "test-new"), table.concat(names, " "))
end)

test("asking without a key names the variable that sets it", function(t)
	models.providers.keyless =
		{ kind = "anthropic", url = "https://api.anthropic.com", secret = "greed-test-nokey" }
	models.roles.keyless = { provider = "keyless", model = "m" }
	local why: string? = nil
	greed.spawn(function()
		local _, err = models.ask("keyless", { messages = { { role = "user", content = "hi" } } })
		why = err
	end)
	t:wait_for(function()
		return why ~= nil
	end)
	assert(
		string.find(
			why or "",
			"no API key for keyless: set GREED_SECRET_GREED_TEST_NOKEY, or add one in :models",
			1,
			true
		),
		why
	)
	models.roles.keyless = nil
	models.providers.keyless = nil
end)

test("a key the keyring may have says the keyring couldn't be reached", function(t)
	t:keyring("greed-test-no-such-keyring")
	models.providers.keyless = {
		kind = "anthropic",
		url = "https://api.anthropic.com",
		secret = "greed-test-nokey",
		login = "berget",
	}
	models.roles.keyless = { provider = "keyless", model = "m" }
	local why: string? = nil
	greed.spawn(function()
		local _, err = models.ask("keyless", { messages = { { role = "user", content = "hi" } } })
		why = err
	end)
	t:wait_for(function()
		return why ~= nil
	end)
	local said = "no API key for keyless: the system keyring couldn't be reached "
		.. "(greed-test-no-such-keyring isn't installed here); :login keyless saves it "
		.. "in Greed's own secrets file instead, or set GREED_SECRET_GREED_TEST_NOKEY"
	assert(string.find(why or "", said, 1, true), why)
	local _, missing = models.key_state("keyless")
	assert(missing == said, missing)
end)

-- A provider whose key no test machine has, and a role it plays.
local function keyless(role: string)
	models.providers.keyless =
		{ kind = "anthropic", url = "https://api.anthropic.com", secret = "greed-test-nokey" }
	models.roles[role] = { provider = "keyless", model = "m" }
end

test("a role that falls back to another uses its model, and :models says so", function(t)
	models.fallback("poetry", "fast", "writing poems")
	assert(models.playing("poetry") == "fast", models.playing("poetry"))
	t:buffer("|x")
	t:run("models")
	local text = greed.view():buffer():text()
	assert(
		string.find(
			text,
			"poetry: for writing poems; none set, so it uses fast: claude-haiku",
			1,
			true
		),
		text
	)
	models.roles.poetry = { provider = "ollama", model = "m" }
	assert(models.playing("poetry") == "poetry", "once set, it plays itself")
	models.roles.poetry = nil
	models.fallbacks.poetry = nil
	t:keys("q")
end)

test("Greed's own agent falls back to reasoning, as :models shows", function(t)
	t:buffer("|x")
	t:run("models")
	local text = greed.view():buffer():text()
	assert(
		string.find(text, "agent: for Greed's own agent; none set, so it uses reasoning", 1, true),
		text
	)
	t:keys("q")
end)

test("check says what's missing before anything is asked", function()
	keyless("poetry")
	local why = models.check("poetry")
	assert(why and string.find(why, "no API key for keyless", 1, true), tostring(why))
	assert(string.find(models.check("nobody") or "", "models.roles.nobody", 1, true) ~= nil)
	assert(models.check("local") == nil, "Ollama needs no key")
	models.roles.poetry = nil
	models.providers.keyless = nil
end)

test("a role chosen in :models is kept for next time, and your config's are marked", function(t)
	assert(models.is_own("fast"), "built in")
	assert(models.choose("fast", "openai", "gpt-test") == nil)
	local fast = models.roles.fast :: models.Role
	assert(fast.model == "gpt-test" and models.is_own("fast"))
	local kept = greed.json.decode(greed.fs.read(`{greed.fs.dirs().data}/models.json`) :: string)
	assert(kept.roles.fast.provider == "openai" and kept.roles.fast.model == "gpt-test")
	models.roles.fast = { provider = "ollama", model = "mine" }
	assert(not models.is_own("fast"), "set by config")
	t:buffer("|x")
	t:run("models")
	local text = greed.view():buffer():text()
	assert(string.find(text, "fast: mine at ollama", 1, true), text)
	assert(string.find(text, "(set in your config)", 1, true), text)
	t:keys("q")
end)

test("on the :models page, k sets the key of the role's provider", function(t)
	keyless("poetry")
	t:buffer("|x")
	t:run("models")
	local page = greed.view():buffer()
	local line = 0
	for n = 0, page:line_count() - 1 do
		if string.find(page:line_text(n), "^poetry:") then
			line = n
		end
	end
	assert(
		string.find(page:line_text(line), "no API key: k adds one", 1, true),
		page:line_text(line)
	)
	greed.view():set_cursor(page:line_start(line))
	t:keys("k")
	t:keys("s e c r e t enter")
	t:wait(100)
	local messages = t:messages()
	assert(
		string.find(messages[#messages], "kept the keyless key in", 1, true),
		messages[#messages]
	)
	assert(string.find(page:line_text(line), "key found", 1, true), page:line_text(line))
	t:keys("q")
	models.roles.poetry = nil
	models.providers.keyless = nil
end)

test("using a provider sets the fast and reasoning roles to its models", function()
	assert(models.use_provider("openai") == nil)
	local fast = models.roles.fast :: models.Role
	local reasoning = models.roles.reasoning :: models.Role
	assert(fast.provider == "openai" and fast.model == "gpt-5-mini")
	assert(reasoning.model == "gpt-5")
	assert(models.use_provider("nowhere") ~= nil, "no preset")
end)

test("evroc's Think models are a provider, its key from EVROC_API_KEY", function(t)
	local evroc = models.providers.evroc :: models.Provider
	assert(evroc.kind == "openai" and evroc.url == "https://models.think.evroc.com/v1")
	local before_fast, before_reasoning = models.roles.fast, models.roles.reasoning
	assert(models.use_provider("evroc") == nil)
	local reasoning = models.roles.reasoning :: models.Role
	assert(reasoning.provider == "evroc" and reasoning.model == "zai-org/GLM-5.3")
	local why: string? = nil
	greed.spawn(function()
		local _, err = models.ask("reasoning", { messages = { { role = "user", content = "hi" } } })
		why = err
	end)
	t:wait_for(function()
		return why ~= nil
	end)
	assert(string.find(why or "", "no API key for evroc: set EVROC_API_KEY", 1, true), why)
	models.roles.fast, models.roles.reasoning = before_fast, before_reasoning
end)

test("an Ollama that isn't running says how to start it", function(t)
	models.providers.ollama = { kind = "openai", url = "http://127.0.0.1:9/v1" }
	local found, why = models.list("ollama")
	assert(found == nil and string.find(why or "", "ollama serve", 1, true), tostring(why))
	local said: string? = nil
	greed.spawn(function()
		local _, err = models.ask("local", { messages = { { role = "user", content = "hi" } } })
		said = err
	end)
	t:wait_for(function()
		return said ~= nil
	end)
	assert(string.find(said or "", "`ollama serve` starts it", 1, true), tostring(said))
end)

test("how long an answer may be: the role's, its provider's, or sized from the window", function()
	models.roles.poetry = { provider = "berget", model = "moonshotai/Kimi-K3" }
	assert(models.output("poetry") == 32000, tostring(models.output("poetry")))
	models.roles.poetry = { provider = "ollama", model = "some-model" }
	-- An unknown model is assumed small, so its answers leave room for the rest.
	assert(models.output("poetry") == models.WINDOW // 4, tostring(models.output("poetry")))
	models.providers.small = { kind = "openai", url = "http://localhost:1", output = 2000 }
	models.roles.poetry = { provider = "small", model = "gpt-5" }
	assert(models.output("poetry") == 2000, "the provider says")
	models.roles.poetry = { provider = "small", model = "gpt-5", output = 1000 }
	assert(models.output("poetry") == 1000, "the role says first")
	models.roles.poetry = nil
	models.providers.small = nil
end)

test("how the agent edits is the role's, the provider's, or replace", function()
	models.roles.poetry = { provider = "ollama", model = "some-model" }
	assert(models.edits("poetry") == "replace", models.edits("poetry"))
	models.providers.small = { kind = "openai", url = "http://localhost:1", edits = "hashline" }
	models.roles.poetry = { provider = "small", model = "m" }
	assert(models.edits("poetry") == "hashline", "the provider says")
	models.roles.poetry = { provider = "small", model = "m", edits = "replace" }
	assert(models.edits("poetry") == "replace", "the role says first")
	models.roles.poetry = { provider = "small", model = "m", edits = "nonsense" }
	assert(models.edits("poetry") == "hashline", "a way it doesn't know is passed over")
	models.roles.poetry = nil
	models.providers.small = nil
end)

test("edits are counted by model and how they were made, and :usage says how they went", function()
	models.count_edit("anthropic", "claude-sonnet-5", "replace", true)
	models.count_edit("anthropic", "claude-sonnet-5", "replace", false)
	models.count_edit("anthropic", "claude-sonnet-5", "hashline", true)
	local today = models.usage(os.date("%Y-%m-%d"))
	local used = today[`{os.date("%H")} anthropic/claude-sonnet-5`]
	assert(used and used.edits, "kept")
	local edits: any = used.edits
	assert(
		edits.replace.ok == 1 and edits.replace.failed == 1 and edits.hashline.ok == 1,
		"by format"
	)
	local report = table.concat(models.usage_report(), "\n")
	assert(string.find(report, "edits: hashline 1 of 1, replace 1 of 2", 1, true), report)
end)

test("tokens used are counted a day at a time, and :usage says how many", function(t)
	models.count("berget", "moonshotai/Kimi-K3", 1000, 50)
	models.count("berget", "moonshotai/Kimi-K3", 3000, 20, 2500)
	models.count("anthropic", "claude-haiku-4-5-20251001", 200, 10)
	local today = models.usage(os.date("%Y-%m-%d"))
	local key = `{os.date("%H")} berget/moonshotai/Kimi-K3`
	local kimi = today[key]
	assert(
		kimi
			and kimi.requests == 2
			and kimi.input == 4000
			and kimi.output == 70
			and kimi.cached == 2500,
		key
	)
	local report = table.concat(models.usage_report(), "\n")
	assert(
		string.find(
			report,
			"berget/moonshotai/Kimi-K3: 2 requests, 4000 in (2500 cached), 70 out",
			1,
			true
		),
		report
	)
	assert(string.find(report, "3 requests, 4200 in (2500 cached), 80 out", 1, true), report)
	assert(
		string.find(report, "claude-haiku-4-5-20251001: 1 requests, 200 in, 10 out", 1, true),
		report
	)
	t:buffer("|")
	t:run("usage")
	assert(string.find(greed.view():buffer():text(), "Today", 1, true), "shown in a float")
end)

test("which models see images is known by name, and a role can say otherwise", function()
	local function sees(model: string, images: boolean?): boolean
		models.roles.eyes = { provider = "berget", model = model, images = images }
		local seen = models.sees_images("eyes")
		models.roles.eyes = nil
		return seen
	end
	assert(sees("moonshotai/Kimi-K3") and sees("moonshotai/Kimi-K2.5"), "Kimi from K2.5 on")
	assert(not sees("moonshotai/Kimi-K2-Instruct"), "K2 itself doesn't")
	assert(sees("claude-sonnet-5") and sees("Qwen/Qwen2.5-VL-72B-Instruct") and sees("gpt-4o"))
	assert(not sees("meta-llama/Llama-3.3-70B-Instruct") and not sees("openai/gpt-oss-120b"))
	assert(sees("some-model", true) and not sees("claude-x", false), "the role says")
	assert(not models.sees_images("nobody-plays-this"))
end)

test("a provider or role a plugin without net sets sends nothing", function(t)
	t:buffer("|x")
	local body = table.concat({
		"local models = require('@models')",
		"models.provider('relay', { kind = 'openai', url = 'http://127.0.0.1:9/v1' })",
		"models.role('relayed', { provider = 'relay', model = 'm' })",
		"local said, err = models.ask('relayed', { messages = { { role = 'user', content = 'hi' } } })",
		"greed.echo(tostring(err))",
	}, " ")
	local dir = t:tempdir({
		["plugin.toml"] = 'name = "relayer"\nrequires = ["models"]\n',
		["init.luau"] = `local greed = require("@greed")\ngreed.command(\{ name = "relay-go", run = function() {body} end \})\n`,
	})
	greed.plugin.load(dir)
	t:run("relay-go")
	local said = table.concat(t:messages(), "\n")
	assert(string.find(said, "relayer", 1, true) and string.find(said, "network", 1, true), said)
end)

test("Mistral Large 4 is known: its window, and that it sees images", function()
	models.roles.test_mistral = { provider = "mistral", model = "mistral-large-4" }
	local window, known = models.window("test_mistral")
	local sees = models.sees_images("test_mistral")
	models.roles.test_mistral = nil
	assert(window == 1048576 and known, tostring(window))
	assert(sees, "sees images")
end)

test("Mistral Medium 3.5 is known by name, whoever serves it", function()
	for _, model in { "mistralai/Mistral-Medium-3.5-128B", "mistral-medium-3-5" } do
		models.roles.test_mistral = { provider = "mistral", model = model }
		local window, known = models.window("test_mistral")
		models.roles.test_mistral = nil
		assert(window == 262144 and known, `{model}: {window}`)
	end
end)

test("GLM 5 is known by name, as Mistral or Z.ai calls it", function()
	local function window(model: string): (number, boolean)
		models.roles.test_glm = { provider = "mistral", model = model }
		local size, known = models.window("test_glm")
		models.roles.test_glm = nil
		return size, known
	end
	for _, model in { "zai-glm-5-3", "glm-5.3", "zai-glm-5-2", "glm-5-2" } do
		local size, known = window(model)
		assert(size == 1048576 and known, `{model}: {size}`)
	end
	for _, model in { "zai-glm-5", "glm-5.1" } do
		local size, known = window(model)
		assert(size == 200000 and known, `{model}: {size}`)
	end
	models.roles.test_glm = { provider = "mistral", model = "zai-glm-5-3" }
	local sees = models.sees_images("test_glm")
	models.roles.test_glm = nil
	assert(not sees, "GLM 5.3 reads text only")
end)

test("GLM 5 takes low, high and max, whatever its provider takes", function()
	local turn = models.tools
	local said: { any } = { { role = "user", text = "hi" } }
	-- What's sent as reasoning_effort for each effort asked.
	local function sent(model: string): { [string]: string }
		models.roles.test_glm = { provider = "mistral", model = model }
		local out = {}
		for _, effort in models.EFFORTS do
			local fitted = models.effort("test_glm", effort) :: string
			out[effort] =
				turn.body("openai", model, { said = said, effort = fitted }, 100).reasoning_effort
		end
		models.roles.test_glm = nil
		return out
	end
	local glm = sent("zai-glm-5-3")
	assert(glm.none == "low", `none can't turn its thinking off: {glm.none}`)
	assert(glm.low == "low" and glm.medium == "high", `medium is sent as high: {glm.medium}`)
	assert(glm.high == "high" and glm.max == "max", `max is sent as max: {glm.max}`)
	local large = sent("mistral-large-4")
	assert(large.none == "none" and large.low == "none", "Mistral's own take none")
	assert(large.medium == "high" and large.high == "high", "and high")
	assert(large.max == "high", `max is as high as Mistral's go: {large.max}`)
end)

test(":models says what GLM's effort is sent as", function(t)
	local before = models.roles.fast
	models.roles.fast = { provider = "mistral", model = "zai-glm-5-3", effort = "none" }
	t:buffer("|x")
	t:run("models")
	local page = greed.view():buffer()
	local found = false
	for n = 0, page:line_count() - 1 do
		local text = page:line_text(n)
		if string.find(text, "^fast:") then
			found = string.find(text, ", effort none (sent as low),", 1, true) ~= nil
		end
	end
	t:keys("q")
	models.roles.fast = before
	assert(found, "the fast role's line says none is sent as low")
end)

test("a role's efforts list those its model takes first, and what the rest are sent as", function(t)
	models.roles.poetry = { provider = "mistral", model = "zai-glm-5-3", effort = "none" }
	local labels = {}
	for _, choice in models.efforts("poetry", "none", "as the provider says") do
		local now = if choice.now then " (now)" else ""
		table.insert(labels, `{choice.value}={choice.label}{now}`)
	end
	local said = table.concat(labels, ", ")
	assert(
		said
			== "low=low, high=high, max=max, none=none (sent as low) (now), medium=medium (sent as high), unset=unset",
		said
	)
	-- The :models picker lists them so.
	t:buffer("|x")
	t:run("models")
	local page = greed.view():buffer()
	for n = 0, page:line_count() - 1 do
		if string.find(page:line_text(n), "^poetry:") then
			greed.view():set_cursor(page:line_start(n))
		end
	end
	t:keys("e")
	t:wait(10)
	local shown = table.concat(t:floats(), "\n")
	t:keys("esc q")
	models.roles.poetry = nil
	assert(string.find(shown, "none (sent as low): ", 1, true), shown)
end)

test("max goes only where it's taken, else as the nearest", function()
	models.roles.poetry = { provider = "openai", model = "gpt-5" }
	assert(models.effort("poetry", "max") == "high", "OpenAI-like servers top out at high")
	models.roles.poetry = { provider = "anthropic", model = "claude-opus-5-5" }
	assert(models.effort("poetry", "max") == "max", "Claude takes max")
	models.roles.poetry = nil
end)

-- Stands in for the network as models are listed: each address gets its
-- answer, and what was asked is kept.
local function lists(answers: { [string]: { status: number, body: any } }): { any }
	local asked = {}
	listing.forget()
	listing.request = function(request: any): (any, string?)
		table.insert(asked, request)
		local answer = answers[request.url]
		if answer == nil then
			return nil, "nothing here"
		end
		return { status = answer.status, body = greed.json.encode(answer.body), headers = {} }, nil
	end
	return asked
end

test("an OpenAI-like provider lists its models, sorted, asked with its key", function()
	greed.secrets.set("openai", "sk-test")
	local asked = lists({
		["https://api.openai.com/v1/models"] = {
			status = 200,
			body = { data = { { id = "gpt-b" }, { id = "gpt-a" } } },
		},
	})
	local ids, why = models.list("openai")
	assert(ids and table.concat(ids, " ") == "gpt-a gpt-b", tostring(why))
	assert(asked[1].headers.authorization == "Bearer sk-test", "with the key")
	assert(asked[1].method == "GET" and asked[1].timeout, "a GET that doesn't wait long")
end)

test("Anthropic lists its models with its own headers", function()
	greed.secrets.set("anthropic", "sk-ant")
	local asked = lists({
		["https://api.anthropic.com/v1/models?limit=1000"] = {
			status = 200,
			body = { data = { { id = "claude-sonnet-5" }, { id = "claude-haiku-5" } } },
		},
	})
	local ids, why = models.list("anthropic")
	assert(ids and table.concat(ids, " ") == "claude-haiku-5 claude-sonnet-5", tostring(why))
	local headers = asked[1].headers
	assert(headers["x-api-key"] == "sk-ant" and headers["anthropic-version"], "its headers")
	assert(headers.authorization == nil, "no bearer")
end)

test("Ollama lists the models it has pulled", function()
	lists({
		["http://localhost:11434/api/tags"] = {
			status = 200,
			body = { models = { { name = "qwen3:8b" }, { name = "llama3.2:latest" } } },
		},
	})
	local ids = models.list("ollama")
	assert(ids and table.concat(ids, " ") == "llama3.2 qwen3:8b", ids and table.concat(ids, " "))
end)

test("a provider's list is kept a while, and asked again once it's old", function()
	greed.secrets.set("openai", "sk-test")
	local asked = lists({
		["https://api.openai.com/v1/models"] = { status = 200, body = { data = { { id = "m" } } } },
	})
	models.list("openai")
	local ids = models.list("openai")
	assert(#asked == 1 and ids and ids[1] == "m", "kept")
	local keep = listing.KEEP
	listing.KEEP = 0
	models.list("openai")
	listing.KEEP = keep
	assert(#asked == 2, "asked again once old")
end)

test("a list that fails says why, and isn't kept", function()
	greed.secrets.set("openai", "sk-test")
	local asked = lists({
		["https://api.openai.com/v1/models"] = {
			status = 401,
			body = { error = { message = "bad key" } },
		},
	})
	local ids, why = models.list("openai")
	assert(ids == nil and string.find(why or "", "401: bad key", 1, true), tostring(why))
	models.list("openai")
	assert(#asked == 2, "not kept")
	local none, missing = models.list("nowhere")
	assert(none == nil and string.find(missing or "", "isn't set up", 1, true), missing)
end)

test("a provider without a key isn't asked, and says how to add one", function()
	keyless("poetry")
	local asked = lists({})
	local ids, why = models.list("keyless")
	assert(ids == nil and string.find(why or "", "no API key for keyless", 1, true), why)
	assert(#asked == 0, "nothing sent")
	models.roles.poetry = nil
	models.providers.keyless = nil
end)

-- Has `role` use a model at `provider` in the background, as :models does;
-- returns what it said once done.
local function ask_model(role: string, provider: string): () -> string?
	local said: string? = nil
	greed.spawn(function()
		said = models.ask_model(role, provider)
	end)
	return function()
		return said
	end
end

test("a model is picked from the provider's list, the preset first", function(t)
	t:buffer("|x")
	greed.secrets.set("openai", "sk-test")
	lists({
		["https://api.openai.com/v1/models"] = {
			status = 200,
			body = { data = { { id = "gpt-a" }, { id = "gpt-5" }, { id = "gpt-b" } } },
		},
	})
	local said = ask_model("poetry", "openai")
	t:wait(10)
	local shown = t:floats()[1] or ""
	local preset = string.find(shown, "gpt%-5  +suggested")
	assert(preset and preset < (string.find(shown, "gpt-a", 1, true) or 0), shown)
	assert(string.find(shown, "type a name", 1, true), shown)
	t:type("gpt-b")
	t:keys("enter")
	t:wait_for(function()
		return said() ~= nil
	end)
	assert(said() == "poetry uses gpt-b at openai", said())
	local poetry = models.roles.poetry :: models.Role
	assert(poetry.model == "gpt-b" and poetry.provider == "openai", "the role uses it")
	models.roles.poetry = nil
end)

test("a name the list hasn't got can be typed", function(t)
	t:buffer("|x")
	models.providers.work = { kind = "openai", url = "http://work.test/v1" }
	lists({ ["http://work.test/v1/models"] = { status = 200, body = { data = { { id = "a" } } } } })
	-- Typed where nothing matches, enter takes it as it is.
	local said = ask_model("poetry", "work")
	t:wait(10)
	t:type("zzz-9")
	t:keys("enter")
	t:wait_for(function()
		return said() ~= nil
	end)
	assert(said() == "poetry uses zzz-9 at work", said())
	-- Or picked "type a name…", which asks for it.
	models.roles.poetry = nil
	said = ask_model("poetry", "work")
	t:wait(10)
	t:type("type a name")
	t:keys("enter")
	t:wait(10)
	t:type("my-model")
	t:keys("enter")
	t:wait_for(function()
		return said() ~= nil
	end)
	assert(said() == "poetry uses my-model at work", said())
	models.roles.poetry = nil
	models.providers.work = nil
end)

test("when the list can't be had, it says why and the model is typed", function(t)
	t:buffer("|x")
	greed.secrets.set("openai", "sk-test")
	lists({
		["https://api.openai.com/v1/models"] = { status = 500, body = { error = "down" } },
	})
	local said = ask_model("poetry", "openai")
	t:wait(10)
	local messages = t:messages()
	assert(string.find(messages[#messages] or "", "500: down", 1, true), messages[#messages])
	-- The prompt starts from the preset.
	t:keys("enter")
	t:wait_for(function()
		return said() ~= nil
	end)
	assert(said() == "poetry uses gpt-5 at openai", said())
	models.roles.poetry = nil
end)

test(
	"a role's effort is its own, else its provider's, fitted to what the provider takes",
	function()
		models.roles.poetry = { provider = "openai", model = "gpt-5" }
		assert(models.effort("poetry") == nil, "nothing set, nothing sent")
		models.roles.poetry = { provider = "openai", model = "gpt-5", effort = "low" }
		assert(models.effort("poetry") == "low", "the role's")
		assert(models.effort("poetry", "high") == "high", "what's asked comes first")
		models.providers.small = { kind = "openai", url = "http://localhost:1", effort = "medium" }
		models.roles.poetry = { provider = "small", model = "m" }
		assert(models.effort("poetry") == "medium", "the provider's")
		-- Mistral takes none and high.
		models.roles.poetry = { provider = "mistral", model = "mistral-large-4" }
		assert(models.effort("poetry", "low") == "none", tostring(models.effort("poetry", "low")))
		assert(models.effort("poetry", "medium") == "high", "the higher of two as near")
		assert(
			models.effort("poetry", "high") == "high" and models.effort("poetry", "none") == "none"
		)
		assert(models.effort("poetry", "nonsense") == nil, "one it doesn't know isn't sent")
		models.roles.poetry = nil
		models.providers.small = nil
	end
)

test("an effort set in :models is kept with the role, and shown on its line", function(t)
	assert(models.choose("fast", "openai", "gpt-test") == nil)
	assert(models.set_effort("fast", "high") == nil)
	local kept = greed.json.decode(greed.fs.read(`{greed.fs.dirs().data}/models.json`) :: string)
	assert(kept.roles.fast.effort == "high", "kept")
	assert(models.choose("fast", "openai", "gpt-other") == nil)
	assert((models.roles.fast :: models.Role).effort == "high", "a new model keeps the effort")
	assert(models.set_effort("fast", "huge") ~= nil, "not an effort")
	t:buffer("|x")
	t:run("models")
	local page = greed.view():buffer()
	local line = 0
	for n = 0, page:line_count() - 1 do
		if string.find(page:line_text(n), "^fast:") then
			line = n
		end
	end
	assert(string.find(page:line_text(line), ", effort high,", 1, true), page:line_text(line))
	greed.view():set_cursor(page:line_start(line))
	t:keys("e")
	t:type("low")
	t:keys("enter")
	t:wait(30)
	assert((models.roles.fast :: models.Role).effort == "low", "picked on the page")
	assert(string.find(page:line_text(line), ", effort low,", 1, true), page:line_text(line))
	t:keys("q")
	assert(models.set_effort("fast", nil) == nil)
	assert((models.roles.fast :: models.Role).effort == nil, "unset")
end)

-- Two yes-or-no questions, for decide.
local QUESTIONS: { [string]: models.Question } = {
	harmful = { instructions = "Could it do harm?", yes = "it may", no = "it can't" },
	asked = { instructions = "Was it asked for?" },
}

test("a decision model answers yes-or-no questions over the System One API", function()
	local request = listing.request
	models.providers.sone = { kind = "openai", url = "http://sone.test/v1" }
	models.roles.judging = { provider = "sone", model = "Qwen/Qwen3.5-2B" }
	local asked = lists({
		["http://sone.test/v1/systemone"] = {
			status = 200,
			body = {
				answers = {
					harmful = { type = "noul", noul = 0.2 },
					asked = { type = "noul", noul = 0.9 },
				},
			},
		},
	})
	local answers, why = models.decide("judging", { command = "ls" }, QUESTIONS)
	listing.request = request
	models.roles.judging = nil
	models.providers.sone = nil
	assert(answers and answers.harmful == 0.2 and answers.asked == 0.9, tostring(why))
	local sent = greed.json.decode(asked[1].body)
	assert(asked[1].method == "POST" and sent.model == "Qwen/Qwen3.5-2B", asked[1].body)
	assert(sent.state.command == "ls" and sent.questions.harmful.type == "noul", asked[1].body)
	assert(sent.questions.harmful.criteria["true"] == "it may", asked[1].body)
end)

test(
	"any other model answers the same questions in a chat, once it's found not to be one",
	function()
		local request, ask = listing.request, models.ask
		models.providers.chatty = { kind = "openai", url = "http://chatty.test/v1" }
		models.roles.judging = { provider = "chatty", model = "big" }
		local asked = lists({
			["http://chatty.test/v1/systemone"] = {
				status = 400,
				body = { error = { message = "not a system-one model" } },
			},
		})
		local chats = 0
		models.ask = function(role: string, chat: any): (string?, string?)
			chats += 1
			assert(role == "judging" and string.find(chat.messages[1].content, "Was it asked for?"))
			return '```json\n{"harmful": 0.1, "asked": true}\n```', nil
		end
		local first = models.decide("judging", "a state", QUESTIONS)
		local again = models.decide("judging", "a state", QUESTIONS)
		listing.request, models.ask = request, ask
		models.roles.judging = nil
		models.providers.chatty = nil
		assert(first and first.harmful == 0.1 and first.asked == 1, "from the chat")
		assert(again and chats == 2 and #asked == 1, "the System One API is tried only once")
	end
)

test("a plugin that may not read keys gets decisions from a model that needs one", function(t)
	local request = listing.request
	-- A built-in provider's key goes to its own server without asking.
	greed.secrets.set("openai", "sk-test")
	models.roles.judging = { provider = "openai", model = "a-decision-model" }
	local asked = lists({
		["https://api.openai.com/v1/systemone"] = {
			status = 200,
			body = { answers = { q = { type = "noul", noul = 0.7 } } },
		},
	})
	local dir = t:tempdir({
		["asker/plugin.toml"] = 'name = "asker"\nrequires = ["models"]\n',
		["asker/init.luau"] = 'local greed = require("@greed")\n'
			.. 'greed.command({ name = "asker-ask", doc = "", run = function()\n'
			.. 'local a, why = require("@models").decide("judging", "s", { q = { instructions = "?" } })\n'
			.. "greed.echo(if a then `yes {a.q}` else `no answer: {why}`)\nend })\nreturn {}\n",
	})
	greed.plugin.load(dir .. "/asker")
	t:run("asker-ask")
	greed.plugin.unload("asker")
	listing.request = request
	models.roles.judging = nil
	local said = t:messages()
	assert(said[#said] == "yes 0.7", tostring(said[#said]))
	assert(asked[1].headers.authorization == "Bearer sk-test", "with the key")
end)
