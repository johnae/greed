-- Text pasted into the client from the system clipboard (a terminal's paste,
-- or ctrl-shift-v in the window) goes in at the cursors in one edit, in any
-- mode: in normal mode it would otherwise run as keys. Without modes it
-- replaces what's selected, as typing does there. Terminal panes take their
-- pastes themselves.

local greed = require("@greed")
local modeless = require("./modeless")
local motions = require("./motions")
local registry = require("./registry")
local span = require("./text").span
local writable = require("./writable")

local M = {}

--- Puts `text` at each cursor of `view`.
function M.paste(view: greed.View, text: string)
	local buffer = view:buffer()
	if buffer:readonly() then
		return
	end
	writable.cursor(view)
	text = string.gsub(text, "\r\n?", "\n")
	local replace = modeless.is(greed.mode.get())
	-- Each cursor ends up after its text.
	motions.replace_each(view, function(_, range)
		local from, to = span(range)
		return { text = text, place = "end", from = from, to = if replace then to else from }
	end)
end

-- Modes whose pastes go elsewhere, like a program's, by mode name.
local diverted: { [string]: (text: string) -> () } = {}

--- Sends what's pasted while in `mode` to `take` instead of the buffer,
--- as for a mode typing into a program. It goes with the plugin that asked.
function M.divert(mode: string, take: (text: string) -> ())
	greed.plugin.cleanup(registry.set(diverted, mode, take))
end

-- What takes a file dropped on a buffer, by the buffer's kind.
local file_takers: { [string]: (path: string, buffer: greed.Buffer) -> () } = {}

--- Hands a file dropped on a buffer of `kind` to `take` rather than pasting
--- its path there. It goes with the plugin that asked.
function M.files(kind: string, take: (path: string, buffer: greed.Buffer) -> ())
	greed.plugin.cleanup(registry.set(file_takers, kind, take))
end

-- The file `text` is the path of, as one dropped is pasted: in full, its
-- spaces escaped and a space after it.
local function dropped(text: string): string?
	local path = string.match(text, "^(/[^\n]*[^\\\n]) $")
	path = if path then string.gsub(path, "\\ ", " ") else nil
	local info = if path then greed.fs.stat(path) else nil
	return if info and info.kind == "file" then path else nil
end

--- Puts `text`, pasted into the client you're at, where it belongs.
function M.arrived(text: string)
	local take = diverted[greed.mode.get()]
	if take then
		take(text)
		return
	end
	local view = greed.view()
	local kind = view:buffer():kind()
	local take_file = file_takers[kind]
	local path = if take_file then dropped(text) else nil
	if path then
		take_file(path, view:buffer())
	elseif kind ~= "terminal" then
		M.paste(view, text)
	end
end

greed.on("client.paste", function(event: greed.ClientPaste)
	M.arrived(event.text)
end)

return M
