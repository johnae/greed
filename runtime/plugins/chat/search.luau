-- Searching messages: the ones the chat service keeps (`index.luau`), in
-- Greed's query language as mail and notes are: words, `from:bea`,
-- `in:plans`, `before:2026-10-01`, `is:mine`, `is:direct`, `is:thread`. What
-- it finds comes newest first; found.luau shows it.

local greed = require("@greed")
local core = require("@core")
local backend = require("./backend")
local room = require("./room")

local M = {}

--- A message found: the account ("service id") and room it's in.
export type Found = { account: string, room: string, room_name: string, item: backend.Item }

--- One room of an account, to search only that.
export type Only = { account: string, room: string }

--- `text` read as the search box reads it; nil and why when it won't.
function M.query(text: string): (core.Query?, string?)
	local parsed = core.search_box.read(text, { source = backend.source })
	if not parsed.ok then
		local problem = parsed.problems[1]
		return nil, `{text}: {if problem then problem.message else "it won't read"}`
	end
	return parsed, nil
end

--- What `text` finds, newest first, everywhere or in `only`, at most `limit`
--- (the service's own, if not given); nil and why.
function M.search(text: string, only: Only?, limit: number?): ({ Found }?, string?)
	local asked = text
	if only then
		asked = `{text} account:"{only.account}" room_id:"{only.room}"`
	end
	local parsed, why = M.query(asked)
	if parsed == nil then
		return nil, why
	end
	if limit then
		parsed.view.limit = parsed.view.limit or limit
	end
	return backend.search(parsed)
end

--- A message found, as an object.
function M.object(found: Found): core.Object
	local place: room.Place = { account = found.account, room = found.room, name = found.room_name }
	return room.message(place, found.item)
end

-- The chat, when everything that's yours is searched at once.
core.everywhere.add({
	name = "chat",
	doc = "Your chat messages, every account, as the chat service keeps them",
	search = function(text: string, limit: number): ({ core.EverywhereHit }?, string?)
		-- Without chat here there's nothing to find, which is no trouble.
		if not backend.has_accounts() then
			return {}, nil
		end
		local found, why = M.search(text)
		if found == nil then
			return nil, why
		end
		local hits: { core.EverywhereHit } = {}
		for i = 1, math.min(#found, limit) do
			local one = found[i]
			local item = one.item
			local said = string.match(item.text, "^[^\n]*") or ""
			table.insert(hits, {
				source = "chat",
				kind = "chat-message",
				id = M.object(one).id,
				label = `{one.room_name} · {item.sender.name}: {said}`,
				snippet = item.text,
				at = item.at,
				open = function()
					room.open(
						one.account,
						one.room,
						one.room_name,
						item.thread,
						greed.view(),
						item.event
					)
				end,
			})
		end
		return hits, nil
	end,
})

return M
