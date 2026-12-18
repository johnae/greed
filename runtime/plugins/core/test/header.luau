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

test("with pane-header on, a pane shows its file's path; off by default", function(t)
	local dir = t:tempdir({ ["a.txt"] = "alpha" })
	greed.open(dir .. "/a.txt")
	local rows = t:draw(60, 6)
	assert(string.find(rows[1], "alpha", 1, true), "no header by default: " .. rows[1])
	greed.option.set("pane-header", "path")
	rows = t:draw(60, 6)
	assert(string.find(rows[1], "a.txt", 1, true), rows[1])
	assert(string.find(rows[2], "alpha", 1, true), rows[2])
end)

test("the header follows the buffer the pane shows", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a", ["b.txt"] = "b" })
	greed.option.set("pane-header", "path")
	greed.open(dir .. "/a.txt")
	greed.open(dir .. "/b.txt")
	local top = t:draw(60, 6)[1]
	assert(string.find(top, "b.txt", 1, true) and not string.find(top, "a.txt", 1, true), top)
end)

test("a plugin's field after a | shows on the right", function(t)
	require("@core").header.field("test-thing", function()
		return { text = "[ok]" }
	end)
	t:buffer("|text")
	greed.option.set("pane-header", '"left" | test-thing')
	local top = t:draw(40, 6)[1]
	assert(string.find(top, "^ left +%[ok%] $"), top)
end)

test("a buffer kind's own header shows over its panes, whatever pane-header says", function(t)
	require("@core").header.kind("test-header-kind", function(view)
		return { left = { " own " .. view:buffer():kind() } }
	end)
	greed.option.set("pane-header", '"named"')
	greed.view():show(greed.create_buffer("test-header-kind", "text"))
	local rows = t:draw(40, 6)
	assert(string.find(rows[1], "^ own test%-header%-kind"), rows[1])
	t:buffer("|plain")
	rows = t:draw(40, 6)
	assert(string.find(rows[1], "^ named"), rows[1])
end)

test("a kind's margin goes on the views showing it, and off when they show another", function(t)
	local core = require("@core")
	core.margin.set("test-page", { left = 3 })
	local page = greed.create_buffer("test-page", "paged")
	page:set_line_numbers(false)
	page:set_kept(true)
	greed.view():show(page)
	local rows = t:draw(30, 4)
	assert(string.find(rows[1], "^   paged"), rows[1])
	t:buffer("|plain")
	greed.view():buffer():set_line_numbers(false)
	rows = t:draw(30, 4)
	assert(string.find(rows[1], "^plain"), rows[1])
	-- A pane new from a split gets it too, the first time it's drawn.
	local split = greed.view():split("down", page)
	split:focus()
	t:draw(30, 8)
	rows = t:draw(30, 8)
	local shown = table.concat(rows, "\n")
	assert(string.find(shown, "\n   paged"), shown)
end)

test("a plugin's margin and header go with it, and the views lose them", function(t)
	local dir = t:tempdir({
		["plugin.toml"] = 'name = "pager"\n',
		["init.luau"] = [[
local core = require("@core")
core.margin.set("test-paged", { left = 3 })
core.header.kind("test-paged", function()
	return { left = { { text = "PAGER" } } }
end)
]],
	})
	greed.plugin.load(dir)
	local page = greed.create_buffer("test-paged", "paged")
	page:set_line_numbers(false)
	page:set_kept(true)
	greed.view():show(page)
	t:draw(30, 4)
	local shown = table.concat(t:draw(30, 4), "\n")
	assert(string.find(shown, "PAGER", 1, true), shown)
	assert(string.find(shown, "\n   paged"), shown)
	greed.plugin.unload("pager")
	t:draw(30, 4)
	shown = table.concat(t:draw(30, 4), "\n")
	assert(not string.find(shown, "PAGER", 1, true), "its header goes: " .. shown)
	assert(not string.find(shown, "   paged", 1, true), "and its margin: " .. shown)
end)

test("each client's header shows what's at its own cursor", function(t)
	require("@core").header.field("test-at", function(view)
		return { text = `at {view:cursor()}` }
	end)
	t:buffer("|hello world")
	greed.option.set("pane-header", "test-at")
	local second = t:client()
	second:keys("w")
	t:keys("l")
	local mine = t:draw(40, 6)[1]
	local theirs = second:draw(40, 6)[1]
	greed.option.set("pane-header", "")
	assert(string.find(mine, "at 1", 1, true), mine)
	assert(string.find(theirs, "at 6", 1, true), theirs)
end)
