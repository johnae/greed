-- The agents of your other sessions, here and on other machines, for a list
-- to show with this session's own. Whoever knows of them provides them (the
-- hub plugin); whoever lists agents asks here, so neither needs the other.

local greed = require("@greed")
local core = require("@core")

local M = {}

export type Agent = {
	--- Tells it apart from the others, wherever they are.
	key: string,
	--- What it's called where it runs, like "Greed 2".
	label: string,
	--- What it's about, when its session says.
	title: string?,
	status: string,
	--- What it waits on you for, or why it failed.
	reason: string?,
	--- When it last did something, in seconds since 1970.
	since: number?,
	--- What its agent calls the conversation, as one kept is known by.
	conversation: string?,
	--- Where it runs, like "greed-2 on eris".
	place: string,
	--- Takes you there.
	go: () -> (),
	--- What can be done to it from here, like "allow" and "stop".
	actions: { { name: string, run: () -> () } },
}

-- Who provides agents, by name.
local providers: { [string]: () -> { Agent } } = {}
local listeners: { () -> () } = {}

--- Adds what `list` gives to the agents elsewhere, as `name`. It goes when
--- the plugin that added it does.
function M.provide(name: string, list: () -> { Agent })
	greed.plugin.cleanup(core.registry.set(providers, name, list))
end

--- Every agent elsewhere; a provider that fails adds nothing.
function M.list(): { Agent }
	local out: { Agent } = {}
	for _, list in providers do
		local ok, found = pcall(list)
		if ok then
			table.move(found, 1, #found, #out + 1, out)
		end
	end
	return out
end

--- Says the agents elsewhere may have changed, as who provides them does.
function M.changed()
	core.registry.tell(listeners)
end

--- Calls `listener` when they may have. It goes when the plugin that added
--- it does.
function M.on_changed(listener: () -> ())
	greed.plugin.cleanup(core.registry.put(listeners, listener))
end

return M
