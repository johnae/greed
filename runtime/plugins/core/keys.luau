-- Helpers for commands bound to keys, and for questions an agent puts in
-- front of you: keys you were typing when one came don't answer it.

local greed = require("@greed")
local risk = require("./risk")

local M = {}

greed.option.define({
	name = "answer-pause",
	doc = "How long you have to pause, in milliseconds, before keys answer a question an agent just put in front of you, so what you were typing doesn't; 0 for no pause",
	default = 500,
})
risk.option("answer-pause", "changes how soon what you type answers an agent's question")

--- The `answer-pause` option, never below 0.
function M.pause(): number
	return math.max(0, greed.option.get("answer-pause") :: number)
end

--- Waits until you've pressed no key for as long as `answer-pause` says,
--- counted from now. Waits like greed.sleep.
function M.wait_for_pause()
	local from = greed.now()
	while true do
		local left = M.pause() - math.min(greed.now() - from, greed.keys.idle())
		if left <= 0 then
			return
		end
		greed.sleep(left)
	end
end

--- Waits while you're typing, before something takes the focus unasked:
--- until no key was pressed for twice `answer-pause`. At once when none
--- was. Waits like greed.sleep.
function M.wait_while_typing()
	while true do
		local left = M.pause() * 2 - greed.keys.idle()
		if left <= 0 then
			return
		end
		greed.sleep(left)
	end
end

-- The keys typing goes by.
local TYPED = { "space", "enter", "backspace", "tab" }
for char in string.gmatch("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789:/.,", ".") do
	table.insert(TYPED, char)
end

greed.command({
	name = "key-held",
	doc = "Nothing: a question an agent asks takes keys once you've paused",
	run = function() end,
})

--- Binds `keys` for `buffer`, a page an agent just put in front of you,
--- once you've paused (`wait_for_pause`). Until then what you type does
--- nothing there, but esc does what `keys` says.
function M.hold(buffer: greed.Buffer, keys: { [string]: string })
	if M.pause() <= 0 then
		buffer:set_keys(keys)
		return
	end
	local held: { [string]: string } = {}
	for _, key in TYPED do
		held[key] = "key-held"
	end
	for key in keys do
		held[key] = "key-held"
	end
	held.esc = keys.esc
	buffer:set_keys(held)
	greed.spawn(function()
		M.wait_for_pause()
		if buffer:valid() then
			buffer:set_keys(keys)
		end
	end)
end

--- Whether the plugin `name` may type keys as you: your config, or a plugin
--- with "commands".
function M.types_as_you(name: string): boolean
	if string.sub(name, 1, 5) == "user/" then
		return true
	end
	local dir = greed.plugin.dirs()[name]
	local ok, about = pcall(greed.plugin.describe, dir or "")
	if not ok then
		return false
	end
	for _, capability in (about :: greed.PluginInfo).capabilities do
		if capability.name == "commands" then
			return true
		end
	end
	return false
end

--- Runs what `keys` would run if `command` weren't bound to them: the
--- binding in the first layer under the one that binds `command`. For a
--- command that does its thing only somewhere (a float, a level) and
--- leaves the key to do what it always does elsewhere. Returns whether
--- something ran.
function M.otherwise(keys: string, command: string): boolean
	local ours: string? = nil
	for _, bound in greed.keymap.describe(keys) do
		if bound.command == command then
			ours = ours or bound.layer
		elseif ours and bound.layer ~= ours then
			greed.run(bound.command)
			return true
		end
	end
	return false
end

return M
