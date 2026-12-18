-- Margins by buffer kind: a view showing a buffer of such a kind (a chat
-- room) reads as a page, with room around its text, and loses it when it
-- shows something else.

local greed = require("@greed")
local registry = require("./registry")

export type Margin = { top: number?, left: number?, right: number? }

local M = {}

local kinds: { [string]: Margin } = {}

-- The views given a kind's margin, to take it away when they show
-- something without one.
local given: { [number]: boolean? } = {}

local function fit(view: greed.View)
	if not view:valid() then
		return
	end
	local margin = kinds[view:buffer():kind()]
	local id = view:id()
	if margin == nil and not given[id] then
		return
	end
	view:set_padding(margin)
	given[id] = if margin then true else nil
end

-- Fits the views showing a buffer of `kind`.
local function fit_kind(kind: string)
	for _, buffer in greed.buffers() do
		if buffer:kind() == kind then
			for _, view in buffer:views() do
				fit(view)
			end
		end
	end
end

--- Gives views showing a buffer of `kind` `margin`, empty rows above its
--- text and cells either side. It goes when the plugin adding it does.
function M.set(kind: string, margin: Margin)
	local remove = registry.set(kinds, kind, margin)
	greed.plugin.cleanup(function()
		remove()
		fit_kind(kind)
	end)
	fit_kind(kind)
end

-- Showing another buffer moves the cursor, which says so here. A view
-- that's new says nothing of that, but is sized as it's first drawn.
greed.on("selection.changed", function(event: greed.SelectionChanged)
	fit(event.view)
end)
greed.on("view.resized", function(event: greed.ViewResized)
	fit(event.view)
end)
greed.on("view.closed", function(event: greed.ViewClosed)
	given[event.view] = nil
end)

return M
