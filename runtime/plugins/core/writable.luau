-- Typing in a buffer whose start is read-only (`buffer:set_readonly_before`),
-- like an agent's transcript above the box you write in, goes where it can:
-- a cursor in the read-only part moves to the end of the buffer first.
-- Typing and pasting commands call `M.cursor` before they edit, and going
-- into a style's typing mode does it too. Edits that only delete or replace
-- up there are refused, as in a read-only buffer.
--
-- So typing goes into such a buffer whenever a view of it has your keys
-- in a typing mode; `typing_into` says whether it does now, and boxes you
-- write in (core.ui's `input_card`) show it.

local greed = require("@greed")
local registry = require("./registry")
local style = require("./style")

local M = {}

--- Puts the cursor of `view` at the end of its buffer when a cursor or
--- selection of it is in the buffer's read-only start, so what's typed
--- next goes where it can be. Returns whether it moved.
function M.cursor(view: greed.View): boolean
	local buffer = view:buffer()
	local before = buffer:readonly_before()
	if before == nil or buffer:readonly() then
		return false
	end
	for _, range in view:selection().ranges do
		if math.min(range.anchor, range.head) < before then
			view:set_cursor(buffer:len())
			return true
		end
	end
	return false
end

--- Where deleting back from `head` to `from` in `buffer` can start: at
--- most back to the read-only start, so backspace or ctrl-w at the start
--- of what you write deletes nothing. A `head` inside the read-only part
--- keeps `from`, and the edit is refused.
function M.back_to(buffer: greed.Buffer, from: number, head: number): number
	local before = buffer:readonly_before()
	if before and head >= before then
		return math.max(from, before)
	end
	return from
end

--- Whether what you type now goes into `buffer`: the view with your keys
--- shows it, in a typing mode, and it has a read-only start, like an
--- agent's transcript, so typing goes into its box at the end.
function M.typing_into(buffer: greed.Buffer): boolean
	local view = greed.view()
	return view:valid()
		and view:buffer():id() == buffer:id()
		and buffer:readonly_before() ~= nil
		and style.is_typing()
end

-- The buffer typing went into when last looked, by client.
local into: { [number]: greed.Buffer? } = {}
local listeners: { (buffer: greed.Buffer) -> () } = {}

--- Calls `changed` with a buffer each time typing starts or stops going
--- into it (see `typing_into`), as your keys move or the mode changes, to
--- draw its box again. Returns what stops it.
function M.on_typing_into(changed: (buffer: greed.Buffer) -> ()): () -> ()
	return registry.put(listeners, changed)
end

-- Tells the listeners about the buffers typing stopped and started going
-- into, for the acting client.
local function look()
	local client = greed.client.id()
	local view = greed.view()
	local now = if view:valid() and M.typing_into(view:buffer()) then view:buffer() else nil
	local before = into[client]
	if (now and now:id()) == (before and before:id()) then
		return
	end
	into[client] = now
	local function tell(buffer: greed.Buffer?)
		if buffer and buffer:valid() then
			for _, changed in listeners do
				changed(buffer)
			end
		end
	end
	tell(before)
	tell(now)
end

greed.on("mode.changed", function()
	local view = greed.view()
	if view:valid() and style.is_typing() then
		M.cursor(view)
	end
	look()
end)
greed.on("view.focused", look)
greed.on("client.detached", function(event: greed.ClientDetached)
	into[event.client] = nil
end)

return M
