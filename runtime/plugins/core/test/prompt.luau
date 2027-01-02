local test = require("@greed/test")
local core = require("@core")
local greed = require("@greed")

test("a prompt can start from some text, with the cursor after it", function(t)
	t:buffer("|text")
	local got
	core.prompt.open({
		title = "Name",
		text = "old",
		on_submit = function(text)
			got = text
		end,
	})
	t:keys("e r enter")
	assert(got == "older", got)
end)

test("ask waits for the text, and gives nil when cancelled", function(t)
	t:buffer("|x")
	local done, got = false, nil
	greed.command({
		name = "test-ask",
		run = function()
			got = core.prompt.ask("Name", "a")
			done = true
		end,
	})
	t:run("test-ask")
	assert(not done)
	t:keys("b enter")
	assert(done and got == "ab", tostring(got))
	done = false
	t:run("test-ask")
	t:keys("esc")
	assert(done and got == nil, tostring(got))
end)

test("a prompt whose view closes some other way is cancelled", function(t)
	t:buffer("|x")
	local cancelled = 0
	core.prompt.open({
		title = "Name",
		on_submit = function() end,
		on_cancel = function()
			cancelled += 1
		end,
	})
	t:expect_mode("helix-insert")
	greed.view():close()
	t:wait(0)
	t:expect_mode("helix")
	assert(cancelled == 1, `cancelled {cancelled} times`)
	t:run("prompt-cancel")
	assert(cancelled == 1, "nothing left to cancel")
end)

test("each client answers its own prompt", function(t)
	t:buffer("|x")
	local second = t:client()
	local answers: { [number]: string } = {}
	greed.command({
		name = "test-ask",
		run = function(ctx)
			local client = ctx.client
			answers[client] = core.prompt.ask("Name") or "nil"
		end,
	})
	second:run("test-ask")
	t:run("test-ask")
	second:keys("b o b enter")
	t:keys("a n n enter")
	assert(answers[second:id()] == "bob", `the second's: {answers[second:id()]}`)
	assert(answers[1] == "ann", `the first's: {answers[1]}`)
end)

test(
	"a prompt for several lines takes enter, and alt-enter or a command's enter accepts",
	function(t)
		t:buffer("|x")
		local answers: { any } = {}
		greed.command({
			name = "test-write",
			run = function()
				local typed = core.prompt.ask("Reply", "one", { lines = true })
				table.insert(answers, typed or false)
			end,
		})
		t:run("test-write")
		t:keys("enter t w o alt-enter")
		assert(answers[1] == "one\ntwo", tostring(answers[1]))
		t:run("test-write")
		t:keys("! esc")
		assert(#answers == 1, "esc only leaves typing")
		t:keys("enter")
		assert(answers[2] == "one!", tostring(answers[2]))
		t:run("test-write")
		t:keys("esc q")
		assert(answers[3] == false, tostring(answers[3]))
	end
)
