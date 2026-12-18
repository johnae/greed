local test = require("@greed/test")
local greed = require("@greed")
local theme = require("@theme")

local function fg(name: string): string?
	local entry = greed.theme.get(name)
	return entry and entry.fg
end

test("every theme Greed comes with styles the editor's own names", function()
	local names = theme.list()
	for _, wanted in
		{
			"greed",
			"greed-light",
			"nord",
			"nord-light",
			"dracula",
			"catppuccin-mocha",
			"gruvbox",
			"tokyonight",
		}
	do
		assert(table.find(names, wanted), wanted .. " is missing")
	end
	for _, name in names do
		theme.use(name)
		for _, style in { "ui.selection", "ui.statusline", "ui.float.border", "keyword", "comment" } do
			assert(greed.theme.get(style), `{name} has no {style}`)
		end
	end
	theme.use("nord")
	assert(fg("keyword") == "#81a1c1", "Nord's keywords are its frost blue")
	assert((greed.theme.get("ui.text") :: greed.ThemeEntry).bg == "#2e3440")
	theme.use("greed-light")
	assert(fg("keyword") == "#8a3a1a", "Greed's light keywords are terracotta")
	assert((greed.theme.get("ui.text") :: greed.ThemeEntry).bg == "#fbf7f0", "on cream")
	theme.use("default")
end)

test("every theme styles messages, their authors and where you stopped reading", function()
	for _, name in theme.list() do
		theme.use(name)
		for _, style in
			{ "message", "message.author", "message.author.you", "message.author.1", "message.new" }
		do
			assert(greed.theme.get(style), `{name} has no {style}`)
		end
	end
	theme.use("default")
end)

test("a picker's current line and selections stand out from floats, even raised ones", function()
	for _, name in theme.list() do
		theme.use(name)
		local selected = (greed.theme.get("ui.menu.selected") :: greed.ThemeEntry).bg
		local float = greed.theme.get("ui.float") :: greed.ThemeEntry
		assert(selected, `{name} has no background for the current line`)
		assert(selected ~= float.bg and selected ~= (float.gui and float.gui.bg), name)
		local selection = (greed.theme.get("ui.selection") :: greed.ThemeEntry).bg
		assert(selection ~= float.bg, `{name}'s selection disappears in a float`)
		-- Configs often raise floats to the palette's raised colour.
		if name ~= "default" then
			assert(selected ~= (greed.theme.get("ui.button") :: greed.ThemeEntry).bg, name)
		end
	end
	theme.use("default")
end)

test(":theme switches and remembers the theme for next time", function(t)
	t:run("theme", { "dracula" })
	assert(theme.current() == "dracula")
	assert(fg("keyword") == "#ff79c6")
	local cache = greed.fs.dirs().cache :: string
	assert(greed.fs.read(cache .. "/theme") == "dracula\n", "remembered")
	assert(not pcall(t.run, t, "theme", { "no-such-theme" }), "an unknown theme fails")
	theme.use("default")
end)

test("the picker tries each theme as you move, and esc goes back", function(t)
	theme.use("nord")
	t:buffer("|x")
	t:run("theme")
	assert(theme.current() == "nord", "opening it changes nothing")
	t:keys("ctrl-n")
	assert(theme.current() ~= "nord", "moving tries the next one")
	t:keys("esc")
	assert(theme.current() == "nord", "esc goes back")
	t:run("theme")
	t:keys("d r a c u l a enter")
	assert(theme.current() == "dracula", "enter keeps it")
	theme.use("default")
end)

test("entries set from a config stay on top whichever theme is in use", function()
	greed.theme.set({ comment = { fg = "#123456" } })
	theme.use("gruvbox")
	assert(fg("comment") == "#123456")
	theme.use("nord")
	assert(fg("comment") == "#123456")
	assert(fg("keyword") == "#81a1c1", "the rest is the theme's")
	theme.use("default")
end)

test("your own themes start from a palette or another theme", function()
	local bolder: theme.Styles = { keyword = { fg = "#ffffff", bold = true } }
	theme.define("bolder", { inherits = "nord", styles = bolder })
	theme.use("bolder")
	assert(fg("keyword") == "#ffffff" and fg("string") == "#a3be8c", "nord underneath")
	theme.define("loop", { inherits = "loop" })
	assert(not pcall(theme.use, "loop"), "a theme can't inherit from itself")
	theme.use("default")
end)

test("a theme's styles and your own entries change only the fields they give", function()
	local plain: theme.Styles = { comment = { italic = false } }
	theme.define("plain-comments", { inherits = "nord", styles = plain })
	theme.use("plain-comments")
	local comment = greed.theme.get("comment") :: greed.ThemeEntry
	assert(comment.fg == "#616e88" and comment.italic == false, "nord's color stays")
	greed.theme.set({ keyword = { bold = true } })
	local keyword = greed.theme.get("keyword") :: greed.ThemeEntry
	assert(keyword.fg == "#81a1c1" and keyword.bold == true, "the theme's color stays")
	theme.use("default")
end)

test("effects-dim dims the panes you're not in, whichever theme is in use", function()
	local function dimmed(): boolean
		local entry = greed.theme.get("ui.pane.inactive")
		return entry ~= nil and entry.dim == true
	end
	assert(not dimmed(), "off by default")
	greed.option.set("effects-dim", true)
	assert(dimmed(), "on")
	theme.use("nord")
	assert(dimmed(), "still, after switching themes")
	greed.option.set("effects-dim", false)
	assert(not dimmed(), "and off again")
end)

test("the highlights that fade are faint in every theme, light or dark", function()
	local effects = require("@core").effects
	for _, name in theme.list() do
		theme.use(name)
		local text = greed.theme.get("ui.text")
		local back = effects.rgb(text and text.bg)
		for _, style in { "ui.changed", "ui.jumped" } do
			local entry = greed.theme.get(style)
			local lit = effects.rgb(entry and entry.bg)
			if back then
				assert(lit, `{name}: {style} has a "#rrggbb" background to fade from`)
				local apart = effects.distance(back, lit)
				assert(apart > 15 and apart < 110, `{name}: {style} is faint, but shows: {apart}`)
			else
				assert(entry ~= nil, `{name}: {style} has an entry`)
			end
		end
	end
end)

test("a theme asked for before a plugin adds it is used once it does", function(t)
	theme.use("nord")
	theme.use("later-theme")
	assert(theme.current() == "nord", "the one in use stays meanwhile")
	local later: theme.Styles = { keyword = { fg = "#123456" } }
	theme.define("later-theme", { inherits = "nord", styles = later })
	assert(theme.current() == "later-theme")
	assert(fg("keyword") == "#123456", tostring(fg("keyword")))
	local ok, err = pcall(function()
		t:run("theme", { "no-such-theme" })
	end)
	assert(not ok and string.find(tostring(err), "no theme called", 1, true), tostring(err))
	assert(theme.current() == "later-theme", "a misspelled name changes nothing")
	theme.use("default")
end)

test("each heading level has a color of its own, the same written and read", function()
	-- Greed's own themes: the default and those made from a palette.
	local names = { "default" }
	for name in require("../themes") do
		table.insert(names, name)
	end
	for _, name in names do
		theme.use(name)
		local seen: { [string]: number } = {}
		for level = 1, 6 do
			local read = fg(`markdown.heading.{level}`)
			assert(read, `{name}: no color for level {level}`)
			assert(fg(`markup.heading.{level}`) == read, `{name}: level {level} differs written`)
			assert(seen[read] == nil, `{name}: levels {seen[read]} and {level} look the same`)
			seen[read] = level
		end
	end
	theme.use("default")
end)

test("a palette of named colors keeps its quieter text readable", function()
	theme.define("named-colors", {
		palette = {
			bg = "black",
			bg_alt = "black",
			bg_high = "bright-black",
			selection = "blue",
			fg = "white",
			comment = "bright-black",
			gutter = "bright-black",
			red = "red",
			orange = "yellow",
			yellow = "yellow",
			green = "green",
			cyan = "cyan",
			blue = "blue",
			purple = "magenta",
		},
	})
	theme.use("named-colors")
	assert(fg("ui.meta") == "white", fg("ui.meta"))
	assert(fg("ui.faint") == "bright-black", fg("ui.faint"))
	assert(
		fg("ui.rule") == "bright-black",
		"a hairline in a text color: " .. tostring(fg("ui.rule"))
	)
	theme.use("nord")
end)
