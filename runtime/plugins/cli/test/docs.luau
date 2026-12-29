local test = require("@greed/test")
local greed = require("@greed")
local cli = require("@cli")

test("docs writes the plugins, options and API pages from the running editor", function(t)
	local dir = t:tempdir({})
	local written = cli.docs.write(dir)
	assert(
		table.concat(written, " ") == "api.md events.md options.md plugins.md themes.css",
		table.concat(written, " ")
	)
	local plugins = greed.fs.read(dir .. "/plugins.md") :: string
	-- Each plugin's top comment, and its commands with their keys.
	assert(string.find(plugins, "\n## core\n", 1, true), "core has a section")
	assert(
		string.find(plugins, "`g g` (helix)", 1, true)
			and string.find(plugins, "| Move to the start of the buffer", 1, true),
		"commands come with their keys"
	)
	-- Keys bound by role, after the leader, or for one style's role.
	assert(string.find(plugins, "`g d` (every style's command mode)", 1, true), "a role")
	assert(string.find(plugins, "`k` (after the leader)", 1, true), "the leader")
	greed.keymap.bind({ style = "vim", role = "command" }, { ["z z z"] = "goto-definition" })
	plugins = greed.fs.read(dir .. "/" .. cli.docs.write(dir)[4]) :: string
	assert(string.find(plugins, "`z z z` (vim's command mode)", 1, true), "one style's role")
	local options = greed.fs.read(dir .. "/options.md") :: string
	assert(string.find(options, "| `motion-hints` | `false` | core |", 1, true), options)
	local api = greed.fs.read(dir .. "/api.md") :: string
	-- The module first, its fields linking to the types they are.
	assert(string.find(api, "# Luau API", 1, true) == 1, "a title")
	local module, buffer =
		string.find(api, "## `Greed`", 1, true), string.find(api, "## `Buffer`", 1, true)
	assert(module and buffer and module < buffer, "the module comes first")
	assert(
		string.find(api, "lsp: Lsp\n```\n\nLanguage servers", 1, true)
			or string.find(api, "[`Lsp`](#lsp)", 1, true),
		"lsp links to its type"
	)
	assert(
		string.find(
			api,
			"### `line_of`\n\n```luau\nline_of: (self: Buffer, pos: number) -> number\n```\n\nThe line `pos` is on.",
			1,
			true
		),
		"a method with its doc"
	)
end)

test("the themes come along as CSS, each by its name", function(t)
	local dir = t:tempdir({})
	cli.docs.write(dir)
	local css = greed.fs.read(dir .. "/themes.css") :: string
	local light = string.match(css, '%[data%-theme="greed%-light"%] (%b{})')
	local dark = string.match(css, '%[data%-theme="greed"%] (%b{})')
	assert(light and dark, css)
	assert(string.find(light, "--g-bg: #fbf7f0;", 1, true), light)
	assert(string.find(dark, "--g-bg: #221c18;", 1, true), dark)
	assert(string.find(light, "color-scheme: light;", 1, true), light)
	assert(string.find(dark, "color-scheme: dark;", 1, true), dark)
	local names = string.match(css, '%-%-g%-themes: "([^"]+)"') or ""
	assert(
		string.find(names, "^greed%-light greed ") and string.find(names, "nord", 1, true),
		names
	)
	assert(not string.find(names, "default", 1, true), "not the terminal's own colours")
	for name in string.gmatch(names, "%S+") do
		assert(string.find(css, `[data-theme="{name}"]`, 1, true), name)
	end
	for name, color in string.gmatch(css, "(%-%-g%-%w+): (#%S+)") do
		assert(color and string.match(color, "^#%x%x%x%x%x%x;$"), `{name} is {color}`)
	end
end)

test("a plugin's top comment keeps its key lists and code as code", function()
	local page = cli.docs.plugins()
	assert(string.find(page, "```luau\n    greed.cli({", 1, true), "code examples stay code")
end)

test("the events page says what each event's handler gets, field by field", function(t)
	local dir = t:tempdir({})
	cli.docs.write(dir)
	local page = greed.fs.read(dir .. "/events.md") :: string
	assert(string.find(page, "# Events", 1, true) == 1, "a title")
	assert(
		string.find(
			page,
			"## `buffer.changed`\n\nIts handler gets a `greed.BufferChanged`",
			1,
			true
		),
		page
	)
	assert(
		string.find(page, '```luau\n{\n\tbuffer: Buffer,\n\t--- On "buffer.changed"', 1, true),
		"fields with their comments"
	)
	assert(string.find(page, "## `mouse`", 1, true), "every event")
	assert(string.find(page, "## `editor.started`\n\nIts handler gets nothing", 1, true), page)
end)
