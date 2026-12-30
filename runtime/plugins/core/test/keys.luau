local test = require("@greed/test")
local greed = require("@greed")
local core = require("@core")

local ran: { string } = {}
for _, name in { "keys-base", "keys-hidden" } do
	greed.command({
		name = name,
		run = function()
			table.insert(ran, name)
		end,
	})
end
greed.command({
	name = "keys-ours",
	run = function(ctx)
		table.insert(ran, "keys-ours")
		core.keys.otherwise(ctx.keys or "", "keys-ours")
	end,
})

greed.keymap.bind({}, { ["ctrl-alt-k"] = "keys-base" })
greed.keymap.bind({ kind = "test-keys" }, { ["ctrl-alt-k"] = "keys-hidden" })
greed.keymap.bind({ kind = "test-keys" }, { ["ctrl-alt-k"] = "keys-ours" })

test("otherwise runs what the key does in the layers under the command's own", function(t)
	t:buffer("|")
	greed.view():show(greed.create_buffer("test-keys", ""))
	table.clear(ran)
	t:keys("ctrl-alt-k")
	-- keys-hidden is in the command's own layer, so it's skipped.
	assert(table.concat(ran, ",") == "keys-ours,keys-base", table.concat(ran, ","))
end)

test("otherwise runs nothing when nothing is under the command", function(t)
	t:buffer("|")
	table.clear(ran)
	assert(not core.keys.otherwise("ctrl-alt-k", "keys-ours"), "not bound here")
	assert(not core.keys.otherwise("ctrl-alt-j", "keys-ours"), "nothing bound")
	assert(#ran == 0, table.concat(ran, ","))
end)

test("a page an agent shows takes keys only once you've paused", function(t)
	greed.option.set("answer-pause", 500)
	t:buffer("|")
	local buffer = greed.create_buffer("test-held", "a page", { readonly = true })
	greed.view():show(buffer)
	table.clear(ran)
	core.keys.hold(buffer, { r = "keys-base", ["ctrl-s"] = "keys-base", esc = "keys-hidden" })
	t:keys("r")
	t:wait(300)
	-- Another key, and the pause starts again.
	t:keys("h r ctrl-s")
	t:wait(300)
	t:keys("r")
	assert(#ran == 0, "typing: " .. table.concat(ran, ","))
	t:keys("esc")
	assert(table.concat(ran, ",") == "keys-hidden", "esc works at once")
	t:wait(600)
	t:keys("r")
	assert(table.concat(ran, ",") == "keys-hidden,keys-base", table.concat(ran, ","))
end)

test("waiting while you're typing ends once you stop", function(t)
	greed.option.set("answer-pause", 500)
	t:buffer("|")
	t:keys("i a")
	local done = false
	greed.spawn(function()
		core.keys.wait_while_typing()
		done = true
	end)
	t:wait(800)
	t:keys("b")
	t:wait(800)
	assert(not done, "typed 800 ms ago")
	t:wait(300)
	assert(done, "stopped")
	assert(greed.keys.idle() >= 1000, tostring(greed.keys.idle()))
end)

test("a question keeps the focus unless you go elsewhere yourself", function(t)
	t:buffer("|")
	local file = greed.view()
	local buffer = greed.create_buffer("asks", "?")
	core.keys.hold(buffer, { r = "keys-base" })
	local float = greed.float(buffer)
	t:wait(0)
	-- As when an agent opens a file.
	file:focus()
	t:wait(0)
	assert(greed.view() == float, "back at the question")
	greed.command({
		name = "keys-leave",
		run = function()
			file:focus()
		end,
	})
	greed.keymap.bind({}, { ["ctrl-alt-l"] = "keys-leave" })
	t:keys("ctrl-alt-l")
	t:wait(0)
	assert(greed.view() == file, "your own key leaves it")
	assert(core.keys.asking() == float)
	float:close()
	assert(core.keys.asking() == nil)
end)

test("the mode you were in comes back with a float that changed it closed", function(t)
	t:buffer("|")
	local typing = core.style.typing_mode()
	greed.mode.set(typing)
	local float = core.keys.float_in(core.style.home(), function()
		return greed.float(greed.create_buffer("asks", "?"))
	end)
	assert(greed.mode.get() == core.style.home(), greed.mode.get())
	float:close()
	t:wait(0)
	assert(greed.mode.get() == typing, greed.mode.get())
	greed.mode.set(core.style.home())
end)
