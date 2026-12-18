local test = require("@greed/test")
local greed = require("@greed")

test("a pane's header takes its top row and the text starts under it", function(t)
	t:buffer("|first\nsecond")
	greed.view():set_header({ left = { "src › a.txt" }, right = { "right side" } })
	local rows = t:draw(40, 6)
	assert(string.find(rows[1], "^src › a.txt +right side$"), rows[1])
	assert(string.find(rows[2], "first", 1, true), rows[2])
	greed.view():set_header(nil)
	rows = t:draw(40, 6)
	assert(string.find(rows[1], "first", 1, true), rows[1])
end)

test("clicking a header segment runs its action", function(t)
	local ran = 0
	greed.command({
		name = "test-header-click",
		run = function()
			ran += 1
		end,
	})
	t:buffer("|text")
	local view = greed.view()
	view:set_header({
		left = { "name " },
		right = { { text = "[go]", action = "test-header-click" } },
	})
	t:draw(40, 6)
	t:mouse("press", 37, 0)
	assert(ran == 1, `ran {ran} times`)
end)

test("under a header, a click on the text lands on the line drawn there", function(t)
	t:buffer("|first\nsecond")
	greed.view():buffer():set_line_numbers(false)
	greed.view():set_header({ left = { "header" } })
	t:draw(40, 6)
	t:mouse("press", 2, 2)
	t:mouse("release", 2, 2)
	t:expect("first\nse|cond")
end)
