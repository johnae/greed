local test = require("@greed/test")
local greed = require("@greed")
local core = require("@core")
local actions = core.actions

local function kinds(): string
	local out = {}
	for _, target in actions.at(greed.view()) do
		table.insert(out, `{target.kind}:{target.label}`)
	end
	return table.concat(out, " ")
end

-- The actions of `kind` itself, without those for every kind.
local function own(kind: string): { any }
	local out = {}
	for _, action in actions.for_kind(kind) do
		if action.kind == kind then
			table.insert(out, action)
		end
	end
	return out
end

test("a path under the cursor that exists is a file to act on", function(t)
	local dir = t:tempdir({ ["notes.txt"] = "hi" })
	t:buffer(`see {dir}/no|tes.txt and more`)
	assert(kinds() == `file:{dir}/notes.txt`, kinds())
	t:buffer("see |nothing.txt here")
	assert(kinds() == "", kinds())
end)

test("a selection is text to act on, and a button under the cursor is one too", function(t)
	t:buffer("^some text| here")
	assert(string.find(kinds(), "text:some text", 1, true), kinds())
	t:buffer("|[x]")
	greed
		.view()
		:buffer()
		:decorate("test", { { from = 0, to = 3, style = "ui.text", action = "goto-end" } })
	assert(string.find(kinds(), "button:[x]", 1, true), kinds())
end)

test("plugins add finders and actions, and they go with the plugin", function(t)
	t:buffer("|ABC-12")
	local dir = t:tempdir({
		["jira/plugin.toml"] = 'name = "jira"\nrequires = ["core"]\n',
		["jira/init.luau"] = [[
local core = require("@core")
core.actions.finder({ name = "ticket", find = function(view, range)
	return { { kind = "ticket", label = "ABC-12", value = "ABC-12" } }
end })
core.actions.action({ kind = "ticket", name = "open", run = function() end })
core.features.add("tickets", function() return true end)
core.style.typing_kind("tickets")
return {}
]],
	})
	greed.plugin.load(dir .. "/jira")
	-- Loading it again replaces what it added.
	greed.plugin.load(dir .. "/jira")
	t:wait(0)
	assert(string.find(kinds(), "ticket:ABC-12", 1, true), kinds())
	assert(#own("ticket") == 1)
	local features = table.concat(core.features.of(greed.view():buffer()), " ")
	assert(features == "tickets", features)
	assert(core.style.typing_kinds.tickets)
	greed.plugin.unload("jira")
	t:wait(0)
	assert(not string.find(kinds(), "ticket", 1, true), kinds())
	assert(#own("ticket") == 0)
	assert(#core.features.of(greed.view():buffer()) == 0)
	assert(core.style.typing_kinds.tickets == nil)
end)

-- Runs the action `name` of `kind` on `value`, as space . would.
local function run(kind: string, name: string, value: any)
	for _, action in actions.for_kind(kind) do
		if action.name == name then
			greed.spawn(function()
				actions.run(action, { kind = kind, label = tostring(value), value = value })
			end)
			return
		end
	end
	error(`no action {name} for a {kind}`)
end

test("a file renames in its folder or to a path, and deletes after y", function(t)
	local dir = t:tempdir({ ["a.txt"] = "aaa", ["keep.txt"] = "keep" })
	greed.open(dir .. "/a.txt")
	local buffer = greed.view():buffer()
	run("file", "rename", dir .. "/a.txt")
	t:keys("ctrl-u b . t x t enter")
	assert(greed.fs.stat(dir .. "/b.txt") and not greed.fs.stat(dir .. "/a.txt"), "renamed")
	assert(buffer:path() == dir .. "/b.txt", "the open file went along")
	run("file", "delete", dir .. "/keep.txt")
	t:keys("n")
	assert(greed.fs.stat(dir .. "/keep.txt"), "n keeps it")
	run("folder", "delete", dir)
	t:keys("esc")
	run("file", "delete", dir .. "/keep.txt")
	t:keys("y")
	assert(greed.fs.stat(dir .. "/keep.txt") == nil, "y deletes it")
end)

test("actions run through actions.run are kept as what was done, newest first", function(t)
	actions.action({ kind = "test-done", name = "poke", run = function() end })
	actions.action({
		kind = "test-done",
		name = "make",
		run = function()
			return "buffer:1"
		end,
	})
	local function named(name: string): any
		for _, action in actions.for_kind("test-done") do
			if action.name == name then
				return action
			end
		end
		error(name)
	end
	local target = { kind = "test-done", label = "it", value = "it" }
	actions.run(named("poke"), target)
	actions.run(named("make"), target, "agent")
	local done = actions.history("test-done:it")
	assert(#done == 2, tostring(#done))
	assert(done[1].action == "make" and done[1].by == "agent" and done[1].made == "buffer:1")
	assert(done[2].action == "poke" and done[2].by == "you" and done[2].made == nil)
	assert(#actions.history("test-done:other") == 0)
	-- One that only looks isn't kept.
	actions.run({ kind = "test-done", name = "look", quiet = true, run = function() end }, target)
	assert(#actions.history("test-done:it") == 2, "quiet")
end)

test("an action that destroys several, or an agent's, is reviewed together first", function(t)
	local ran: { string } = {}
	actions.action({
		kind = "test-risky",
		name = "wipe",
		danger = true,
		says = function(target)
			return `wipe --hard {target.value}`
		end,
		warns = function(target)
			return if target.value == "prod" then "in PRODUCTION (prod)" else nil
		end,
		run = function(target)
			table.insert(ran, target.value)
		end,
	})
	local wipe = actions.for_kind("test-risky")[1]
	local function targets(...: string): { any }
		local out = {}
		for _, value in { ... } do
			table.insert(out, { kind = "test-risky", label = value, value = value })
		end
		return out
	end
	t:buffer("|x")
	local chosen: { any }? = nil
	greed.spawn(function()
		chosen = actions.run_all(wipe, targets("dev", "prod"))
	end)
	local review = table.concat(t:floats(), "\n")
	assert(string.find(review, "[x] wipe  dev   wipe --hard dev", 1, true), review)
	assert(string.find(review, "(in PRODUCTION (prod))", 1, true), review)
	-- Untick prod, then run what's ticked.
	t:keys("j space enter")
	t:wait_for(function()
		return chosen ~= nil
	end)
	assert(#ran == 1 and ran[1] == "dev", table.concat(ran, ","))
	-- An agent's, even of one, is a question; esc runs none.
	chosen = nil
	greed.spawn(function()
		chosen = actions.run_all(wipe, targets("stage"), "agent")
	end)
	local asked = core.questions.list()[1]
	assert(asked.title == "An agent asks to wipe stage", asked.title)
	assert(asked.why == "wipe --hard stage" and asked.warning == nil, tostring(asked.why))
	t:keys("esc")
	t:wait_for(function()
		return chosen ~= nil
	end)
	assert(#ran == 1 and #assert(chosen) == 0, "none ran")
	-- Several are asked about one after another.
	local function answers(keys: string): string
		table.clear(ran)
		chosen = nil
		greed.spawn(function()
			chosen = actions.run_all(wipe, targets("dev", "stage", "prod"), "agent")
		end)
		t:keys(keys)
		t:wait_for(function()
			return chosen ~= nil
		end)
		return table.concat(ran, " ")
	end
	assert(answers("n y y") == "stage prod", table.concat(ran, " "))
	assert(answers("n a") == "stage prod", table.concat(ran, " "))
	assert(answers("a") == "dev stage prod", table.concat(ran, " "))
	assert(answers("y esc") == "dev", table.concat(ran, " "))
	assert(answers("y y n") == "dev stage", table.concat(ran, " "))
	greed.spawn(function()
		actions.run_all(wipe, targets("dev", "prod"), "agent")
	end)
	local first = core.questions.list()[1]
	assert(first.title == "An agent asks to wipe dev (1 of 2)", first.title)
	assert(first.warning == "prod: in PRODUCTION (prod)", tostring(first.warning))
	assert(first.shows == "After this:\nwipe prod   wipe --hard prod", tostring(first.shows))
	t:keys("esc")
end)

test("an action that suits only some things of its kind is offered for those", function()
	actions.action({
		kind = "test-offered",
		name = "only big",
		offers = function(target)
			return target.value > 10
		end,
		run = function() end,
	})
	actions.action({ kind = "test-offered", name = "always", run = function() end })
	local function names(value: number): string
		local out = {}
		for _, action in
			actions.for_kind("test-offered", { kind = "test-offered", label = "n", value = value })
		do
			if action.kind == "test-offered" then
				table.insert(out, action.name)
			end
		end
		return table.concat(out, ",")
	end
	assert(names(20) == "only big,always", names(20))
	assert(names(1) == "always", names(1))
	assert(#own("test-offered") == 2, "without a target, all of them")
end)

test("a kind's default action is what enter does, and only where it's offered", function()
	local ran: { string } = {}
	actions.action({
		kind = "ticket",
		name = "open",
		offers = function(target)
			return target.label ~= "closed"
		end,
		run = function(target)
			table.insert(ran, target.label)
		end,
	})
	local ticket: any = { kind = "ticket", label = "ABC-1", value = "ABC-1" }
	assert(actions.default_for(ticket) == nil, "no default until one is set")
	assert(not actions.run_default(ticket))
	actions.set_default("ticket", "open")
	assert(actions.run_default(ticket))
	assert(not actions.run_default({ kind = "ticket", label = "closed", value = "x" }))
	assert(table.concat(ran, ",") == "ABC-1", table.concat(ran, ","))
end)

test("a kind's default action comes first in its list", function()
	for _, name in { "a", "b", "c" } do
		actions.action({ kind = "thing", name = name, run = function() end })
	end
	actions.set_default("thing", "b")
	local names = {}
	for _, action in actions.for_kind("thing") do
		table.insert(names, action.name)
	end
	assert(string.sub(table.concat(names, ","), 1, 5) == "b,a,c", table.concat(names, ","))
end)

test("a command taking one thing of a kind is one of its actions", function()
	local got: string? = nil
	greed.command({
		name = "test-poke-gizmo",
		doc = "Pokes a gizmo",
		args = { { name = "gizmo", type = "object", kind = "gizmo" } },
		run = function(ctx)
			got = ctx.values.gizmo.id
		end,
	})
	core.objects.kind({
		name = "gizmo",
		get = function(key)
			return { kind = "gizmo", id = `gizmo:{key}`, label = key, value = key }
		end,
	})
	local action: any = nil
	for _, found in actions.for_kind("gizmo") do
		if found.name == "test-poke-gizmo" then
			action = found
		end
	end
	assert(action and action.doc == "Pokes a gizmo", "listed")
	actions.run(action, { kind = "gizmo", label = "g1", value = "g1", id = "gizmo:g1" })
	assert(got == "gizmo:g1", tostring(got))
end)

test(
	"an action that shows more than a line is reviewed with all of it, even one of yours",
	function(t)
		local ran = 0
		actions.action({
			kind = "test-shown",
			name = "post",
			danger = true,
			shows = function(target)
				return `To {target.value}\n\n> line one\n> line two`
			end,
			run = function()
				ran += 1
			end,
		})
		local post = actions.for_kind("test-shown")[1]
		t:buffer("|x")
		local chosen: { any }? = nil
		greed.spawn(function()
			chosen = actions.run_all(
				post,
				{ { kind = "test-shown", label = "general", value = "general" } }
			)
		end)
		local review = table.concat(t:floats(), "\n")
		assert(string.find(review, "[x] post  general", 1, true), review)
		assert(string.find(review, "  To general\n  \n  > line one\n  > line two", 1, true), review)
		t:keys("enter")
		t:wait_for(function()
			return chosen ~= nil
		end)
		assert(ran == 1, "it ran")
	end
)

test("an action asks you for what it needs; an agent gives it, or hears what's missing", function(t)
	local got: { string } = {}
	local label: core.Action = {
		kind = "test-asks",
		name = "label",
		asks = {
			{ name = "text", doc = "The label" },
			{ name = "colour", doc = "Its colour", optional = true },
		},
		run = function(_target, given)
			table.insert(got, `{given.text} {given.colour or "-"}`)
		end,
	}
	local target = { kind = "test-asks", label = "it", value = "it" }
	t:buffer("|x")
	greed.spawn(actions.run, label, target)
	t:type("urgent")
	t:keys("enter")
	t:wait(10)
	assert(got[1] == "urgent -", tostring(got[1]))
	-- Giving up runs nothing.
	greed.spawn(actions.run, label, target)
	t:keys("esc")
	t:keys("esc")
	t:wait(10)
	assert(#got == 1, "esc gives up")
	assert(actions.run(label, target, "agent", { text = "bug", colour = "red" }))
	assert(got[2] == "bug red", tostring(got[2]))
	local ok, why = pcall(actions.run, label, target, "agent")
	assert(
		not ok and string.find(tostring(why), "label needs text: The label", 1, true),
		tostring(why)
	)
	ok, why = pcall(actions.run, label, target, "agent", { text = "a", size = "b" })
	assert(not ok and string.find(tostring(why), "label takes no size", 1, true), tostring(why))
end)

test("what an agent sends as you asks first, showing what it gave; yours doesn't", function(t)
	local sent: { string } = {}
	local say: core.Action = {
		kind = "test-sends",
		name = "say",
		asks = { { name = "text", doc = "What to say", optional = true } },
		sends = function(_target, given)
			return given.text ~= nil
		end,
		run = function(_target, given)
			table.insert(sent, given.text or "nothing")
		end,
	}
	local target = { kind = "test-sends", label = "it", value = "it" }
	t:buffer("|x")
	actions.run(say, target, "you", { text = "mine" })
	actions.run(say, target, "agent")
	assert(table.concat(sent, ",") == "mine,nothing", table.concat(sent, ","))
	greed.spawn(actions.run, say, target, "agent", { text = "hello\nthere" })
	local asked = core.questions.list()[1]
	assert(asked and asked.shows == "text:\nhello\nthere", tostring(asked and asked.shows))
	t:keys("n")
	t:wait(10)
	assert(#sent == 2, "n sends nothing")
	greed.spawn(actions.run, say, target, "agent", { text = "hello" })
	t:keys("y")
	t:wait(10)
	assert(sent[3] == "hello", tostring(sent[3]))
end)

test("a suggested action always asks, saying why; what's yours can't be suggested", function(t)
	local ran = 0
	local poke: core.Action = {
		kind = "test-suggest",
		name = "poke",
		run = function()
			ran += 1
		end,
	}
	local target = { kind = "test-suggest", label = "it", value = "it" }
	t:buffer("|x")
	local yes: boolean? = nil
	greed.spawn(function()
		yes = actions.agreed(actions.suggestion(poke, target, nil, "it's stuck"))
		if yes then
			actions.run_agreed(poke, target)
		end
	end)
	local asked = core.questions.list()[1]
	assert(asked and asked.shows == "Why: it's stuck", tostring(asked and asked.shows))
	assert(ran == 0, "nothing runs before you say so")
	t:keys("y")
	t:wait(10)
	assert(yes == true and ran == 1)
	poke.yours = true
	assert(not pcall(actions.suggestion, poke, target, nil, "please"))
	assert(not pcall(actions.run_agreed, poke, target))
	assert(ran == 1)
end)

test("what an action asks for starts with what it is now, and an agent gives it", function(t)
	local dir = t:tempdir({ ["a.txt"] = "x" })
	local target = { kind = "file", label = "a.txt", value = dir .. "/a.txt" }
	local rename: any = nil
	for _, action in core.actions.for_kind("file") do
		rename = if action.name == "rename" then action else rename
	end
	greed.spawn(core.actions.run, rename, target)
	assert(greed.view():buffer():text() == "a.txt", "the prompt has its name")
	t:keys("esc esc")
	local ok, why = pcall(core.actions.suggestion, rename, target, {}, "")
	assert(not ok and string.find(tostring(why), "needs name", 1, true), tostring(why))
	core.actions.run_agreed(rename, target, { name = "b.txt" })
	assert(greed.fs.stat(dir .. "/b.txt"), "renamed")
end)
