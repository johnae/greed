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

greed.on("client.paste", function(event: greed.ClientPaste)
	local take = diverted[greed.mode.get()]
	if take then
		take(event.text)
		return
	end
	local view = greed.view()
	if view:buffer():kind() ~= "terminal" then
		M.paste(view, event.text)
	end
end)

return M
