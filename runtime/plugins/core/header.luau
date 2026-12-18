-- Pane headers: with the `pane-header` option, a row over each pane's text
-- showing the fields it names, those after a `|` on the right. `path` is
-- the file's place in its project and `symbol` the functions and types the
-- cursor is in; plugins add fields of their own with `field`, like the
-- agent's proposals with their accept and reject buttons.

local greed = require("@greed")
local project = require("./project")
local registry = require("./registry")
local syntax = require("./syntax")
local text = require("./text")

greed.option.define({
	name = "pane-header",
	doc = "What the row over each pane shows, in its order: path, symbol, fields plugins add and "
		.. '"text in quotes"; those after a | go on the right. Empty for no row',
	default = "",
})

--- What a field shows in a view: a segment, several, or nil for nothing.
export type Field = (view: greed.View) -> (greed.StatusSegment | { greed.StatusSegment })?

local M = {}

local added: { [string]: Field } = {}

-- Redraws every pane's header (set below).
local refresh_all: () -> ()

-- Keeps what `remove` takes out until the plugin adding it goes, the
-- headers redrawn both times.
local function owned(remove: () -> ())
	greed.plugin.cleanup(function()
		remove()
		refresh_all()
	end)
	refresh_all()
end

--- Adds a field `pane-header` can show as `name`. It goes when the plugin
--- adding it does.
function M.field(name: string, build: Field)
	assert(string.match(name, "^[%w%-]+$"), "a field's name is letters, digits and -")
	owned(registry.set(added, name, build))
end

local kinds: { [string]: (view: greed.View) -> greed.StatusParts? } = {}

--- Gives panes showing a buffer of `kind` the header `build` makes, in
--- place of what `pane-header` names, as a chat room has its name and
--- topic. It goes when the plugin adding it does.
function M.kind(kind: string, build: (view: greed.View) -> greed.StatusParts?)
	owned(registry.set(kinds, kind, build))
end

local builtin: { [string]: Field } = {
	path = function(view)
		local buffer = view:buffer()
		local path = buffer:path()
		if path == nil then
			return { text = buffer:title(), style = "ui.pane.header.file" }
		end
		local parts = string.split(project.short(path), "/")
		local out: { greed.StatusSegment } = {}
		for i, part in parts do
			if i > 1 then
				table.insert(out, " › ")
			end
			table.insert(
				out,
				if i == #parts then { text = part, style = "ui.pane.header.file" } else part
			)
		end
		return out
	end,
	symbol = function(view)
		return syntax.symbols(view:buffer(), view:cursor())
	end,
}

-- What `name` shows in `view`, as a list of segments; empty for nothing,
-- or when a plugin's field fails.
local function segments(view: greed.View, name: string): { greed.StatusSegment }
	local quoted = string.match(name, '^"(.*)"$')
	if quoted then
		return if quoted ~= "" then { quoted } else {}
	end
	local build = builtin[name] or added[name]
	if build == nil then
		return {}
	end
	local ok, said = pcall(build, view)
	if not ok or said == nil then
		return {}
	end
	-- One segment is a string or has text; a list of them doesn't.
	local one = type(said) == "string" or (said :: any).text ~= nil
	return if one then { said :: any } else said :: { greed.StatusSegment }
end

--- The header `view` gets: its buffer kind's, else what `pane-header`
--- names; nil for none.
function M.build(view: greed.View): greed.StatusParts?
	local own = kinds[view:buffer():kind()]
	if own then
		local ok, parts = pcall(own, view)
		return if ok then parts else nil
	end
	local fields = text.fields(tostring(greed.option.get("pane-header") or ""))
	if #fields == 0 then
		return nil
	end
	local sides: { { greed.StatusSegment } } = { {}, {} }
	local side = 1
	for _, name in fields do
		if name == "|" then
			side = 2
			continue
		end
		local found = segments(view, name)
		if #found > 0 then
			table.insert(sides[side], if #sides[side] == 0 and side == 1 then " " else "  ")
			table.move(found, 1, #found, #sides[side] + 1, sides[side])
		end
	end
	if #sides[2] > 0 then
		table.insert(sides[2], " ")
	end
	return { left = sides[1], right = sides[2] }
end

-- What each pane's header was last set to for each client, by view and
-- client, so it's set again only when it changes.
local shown: { [number]: { [number]: string } } = {}

-- Sets `view`'s header for the client acting now, its cursor being that
-- client's.
local function refresh_for(view: greed.View, client: number)
	local parts = M.build(view)
	local key = if parts then greed.json.encode(parts) else ""
	local by_client = shown[view:id()]
	if by_client == nil then
		by_client = {}
		shown[view:id()] = by_client
	end
	if (by_client[client] or "") == key then
		return
	end
	by_client[client] = key
	view:set_header(parts, client)
end

-- Sets `view`'s header for `client`, or for each client, as each has its
-- own cursor in it.
local function refresh(view: greed.View, client: number?)
	if not view:valid() or not view:is_pane() then
		return
	end
	if client then
		refresh_for(view, client)
		return
	end
	for _, info in greed.client.list() do
		greed.client.as(info.id, function()
			if view:valid() then
				refresh_for(view, info.id)
			end
		end)
	end
end

--- Sets the headers of the panes showing `buffer` again, for a field whose
--- text changes without an edit, like the agent's proposals.
function M.refresh(buffer: greed.Buffer)
	for _, view in buffer:views() do
		refresh(view)
	end
end

refresh_all = function()
	for _, buffer in greed.buffers() do
		for _, view in buffer:views() do
			refresh(view)
		end
	end
end

-- A cursor moving changes the symbol, and showing another buffer the path.
greed.on("selection.changed", function(event: greed.SelectionChanged)
	refresh(event.view, event.client)
end)
greed.on("buffer.changed", function(event: greed.BufferChanged)
	M.refresh(event.buffer)
end)
greed.on("pane.opened", function(event: greed.PaneOpened)
	refresh(event.view)
end)
greed.on("view.closed", function(event: greed.ViewClosed)
	shown[event.view] = nil
end)
greed.on("client.detached", function(event: greed.ClientDetached)
	for _, by_client in shown do
		by_client[event.client] = nil
	end
end)
greed.on("option.changed", function(event: greed.OptionChanged)
	if event.name == "pane-header" then
		refresh_all()
	end
end)

return M
