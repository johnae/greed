-- Editing by syntax, for languages with a tree-sitter grammar:
--
--   m i f / m a f   inside or around the function; t for a type (struct,
--                   class, impl), a for an argument or parameter, c for a
--                   comment
--   ] f / [ f       the next or previous function (and t, a, c)
--   alt-o / alt-i   grow the selection to the enclosing syntax node, or
--                   shrink it back
--   alt-shift-right / alt-shift-left  move the selected node past the
--                   next or previous one beside it (arguments, items)
--
-- What counts as a function or a type comes from each language's
-- "textobjects" query (`greed.syntax.query`), which the languages plugin
-- reads from `queries/<language>/textobjects.scm` files. A query captures
-- nodes as `@function.around` and `@function.inside` (and type,
-- parameter, comment); a match without an inside capture uses what's
-- between the around node's brackets.

local greed = require("@greed")
local motions = require("./motions")
local span = require("./text").span

type Buffer = greed.Buffer
type Node = greed.Node
type Range = greed.Range

local M = {}

--- The query of `kind` for the buffer's language, if there is one.
function M.query(buffer: Buffer, kind: string): string?
	local language = buffer:language()
	return if language then greed.syntax.query(language, kind) else nil
end

-- What `symbols` found lately, and for what, newest first: the status line
-- asks for every frame, several to a key, and the query is the slow part.
-- A few, so panes and clients showing different places don't push each
-- other out.
type Seen = { buffer: Buffer, version: number, at: number, source: string?, text: string? }
local symbols_seen: { Seen } = {}
local SYMBOLS_KEPT = 4

--- The functions and types around `at`, outermost first, as the
--- language's textobjects query finds them: `Server › listen`; nil in none.
--- It never waits for a parse, so right after an edit it may tell what
--- was there before.
function M.symbols(buffer: Buffer, at: number): string?
	local version, source = buffer:version(), M.query(buffer, "textobjects")
	for _, seen in symbols_seen do
		if
			seen.buffer == buffer
			and seen.version == version
			and seen.at == at
			and seen.source == source
		then
			return seen.text
		end
	end
	local around: { Node } = {}
	if source then
		for _, captures in buffer:query(source, { from = at, to = at + 1, parse = false }) do
			local node = captures["function.around"] or captures["type.around"]
			if node and node.from <= at and at < node.to then
				table.insert(around, node)
			end
		end
	end
	table.sort(around, function(a: Node, b: Node): boolean
		return a.from < b.from
	end)
	local names: { string } = {}
	for _, node in around do
		-- An impl block is named by its type; a closure has no name.
		local name = node:child("name") or node:child("type")
		if name then
			table.insert(names, name:text())
		end
	end
	local text = if #names > 0 then table.concat(names, " › ") else nil
	table.insert(
		symbols_seen,
		1,
		{ buffer = buffer, version = version, at = at, source = source, text = text }
	)
	symbols_seen[SYMBOLS_KEPT + 1] = nil
	return text
end

--- The syntax objects Greed knows, with the key that stands for each.
M.OBJECTS = {
	f = "function",
	t = "type",
	a = "parameter",
	c = "comment",
	T = "test",
	e = "entry",
} :: { [string]: string }

export type Object = { object: string, around: Node, inside: Node? }

--- Every `object` ("function", "type", ... or several, read in one go) in
--- the buffer, or those overlapping `from`..`to`, in order.
function M.objects(
	buffer: Buffer,
	object: string | { string },
	from: number?,
	to: number?
): { Object }
	local source = M.query(buffer, "textobjects")
	if source == nil then
		return {}
	end
	local range: { from: number?, to: number?, parse: boolean? }? = if from
		then { from = from, to = to }
		else nil
	local names: { { object: string, around: string, inside: string } } = {}
	local objects: { string } = if type(object) == "table" then object else { object }
	for _, name in objects do
		table.insert(names, { object = name, around = `{name}.around`, inside = `{name}.inside` })
	end
	local found: { Object } = {}
	for _, captures in buffer:query(source, range) do
		for _, name in names do
			local around = captures[name.around]
			if around then
				table.insert(
					found,
					{ object = name.object, around = around, inside = captures[name.inside] }
				)
			end
		end
	end
	return found
end

-- What's inside `node`: between its first and last children when those are
-- brackets or keywords, like a block's braces or `do ... end`.
local function within(node: Node): (number, number)
	local children = node:children()
	local first, last = children[1], children[#children]
	if #children >= 2 and not first.named and not last.named then
		return first.to, last.from
	end
	return node.from, node.to
end

-- A parameter with the comma and space after it, or before it when it's the
-- last one.
local function with_separator(node: Node): (number, number)
	local after = node:next()
	if after then
		return node.from, after.from
	end
	local before = node:prev()
	if before then
		return before.to, node.to
	end
	return node.from, node.to
end

--- The range `object` would select: around the node, or inside it.
function M.range_of(object: string, found: Object, outer: boolean): (number, number)
	if outer then
		if object == "parameter" then
			return with_separator(found.around)
		end
		return found.around.from, found.around.to
	end
	local inside = found.inside
	if inside then
		if inside.from == found.around.from and inside.to == found.around.to then
			return inside.from, inside.to
		end
		return within(inside)
	end
	return within(found.around)
end

-- The smallest named node covering `lo`..`hi`, or the one under a cursor.
local function node_in(buffer: Buffer, lo: number, hi: number): Node?
	return buffer:node_at(lo, math.max(lo, hi - 1))
end

--- The innermost `object` holding `range`, as the range to select, or nil.
function M.select(buffer: Buffer, range: Range, object: string, outer: boolean): Range?
	local lo, hi = span(range)
	local best: Object? = nil
	for _, found in M.objects(buffer, object, lo, hi) do
		local around = found.around
		if around.from <= lo and hi <= around.to then
			if best == nil or around.to - around.from < best.around.to - best.around.from then
				best = found
			end
		end
	end
	if best == nil then
		return nil
	end
	local from, to = M.range_of(object, best, outer)
	-- Selecting the same again (inside an empty body, say) grows to around.
	if not outer and from == lo and to == hi then
		from, to = M.range_of(object, best, true)
	end
	return { anchor = from, head = to }
end

--- The next (or with `backward` the previous) `object` starting after (or
--- ending before) `range`, as the range around it, or nil.
function M.next(buffer: Buffer, range: Range, object: string, backward: boolean): Range?
	local lo, hi = span(range)
	local pick: Object? = nil
	for _, found in M.objects(buffer, object) do
		local around = found.around
		if backward then
			if around.from < lo then
				pick = found
			end
		elseif around.from > lo or (around.from == lo and around.to > hi) then
			pick = found
			break
		end
	end
	if pick == nil then
		return nil
	end
	local from, to = M.range_of(object, pick, true)
	return { anchor = from, head = to }
end

--- The smallest named node strictly larger than `range` (or, for a cursor,
--- the one under it), or nil at the root.
function M.enclosing(buffer: Buffer, range: Range): Node?
	local lo, hi = span(range)
	local node = node_in(buffer, lo, hi)
	while node and node.from >= lo and node.to <= hi and hi > lo do
		node = node:parent()
	end
	return node
end

-- Each growth a view went through, newest last, so shrinking goes back the
-- way it came: what the selection was, and what it grew to.
type Growth = { buffer: number, from: number, to: number, grown_from: number, grown_to: number }
local grown: { [number]: { Growth } } = {}

local function select_node(ctx: greed.Context, step: (Buffer, Range, number) -> Range?)
	local view = ctx.view:id()
	motions.each_range(ctx, function(buffer, range)
		return step(buffer, range, view) or range
	end)
end

greed.command({
	name = "expand-selection",
	doc = "Grow each selection to the syntax node around it",
	run = function(ctx)
		select_node(ctx, function(buffer, range, view)
			local node = M.enclosing(buffer, range)
			if node == nil then
				return nil
			end
			local lo, hi = span(range)
			grown[view] = grown[view] or {}
			table.insert(grown[view], {
				buffer = buffer:id(),
				from = lo,
				to = hi,
				grown_from = node.from,
				grown_to = node.to,
			})
			return { anchor = node.from, head = node.to }
		end)
	end,
})

greed.command({
	name = "shrink-selection",
	doc = "Shrink each selection back, or to the first syntax node inside it",
	run = function(ctx)
		select_node(ctx, function(buffer, range, view)
			local lo, hi = span(range)
			local stack = grown[view] or {}
			local last = stack[#stack]
			if
				last
				and last.buffer == buffer:id()
				and last.grown_from == lo
				and last.grown_to == hi
			then
				table.remove(stack)
				return { anchor = last.from, head = last.to }
			end
			-- The selection moved on since; that history no longer applies.
			grown[view] = nil
			local node = node_in(buffer, lo, hi)
			while node and not (node.from == lo and node.to == hi) do
				node = node:parent()
			end
			local child = node and node:named_children()[1]
			return if child then { anchor = child.from, head = child.to } else nil
		end)
	end,
})

for _, backward in { false, true } do
	greed.command({
		name = `select-{if backward then "prev" else "next"}-sibling`,
		doc = `Select the {if backward then "previous" else "next"} syntax node beside each selection`,
		run = function(ctx)
			motions.each_range(ctx, function(buffer, range)
				local lo, hi = span(range)
				local node = node_in(buffer, lo, hi)
				local sibling = node and (if backward then node:prev() else node:next())
				return if sibling then { anchor = sibling.from, head = sibling.to } else range
			end)
		end,
	})
end

-- swap-node-next and swap-node-prev: the node the primary selection covers
-- trades places with the named node after (or before) it, and stays
-- selected, so pressing again carries it further: arguments, list items,
-- statements.
for _, backward in { false, true } do
	greed.command({
		name = `swap-node-{if backward then "prev" else "next"}`,
		doc = `Move the syntax node selected past the one {if backward then "before" else "after"} it`,
		run = function(ctx)
			local buffer = ctx.buffer
			local selection = ctx.view:selection()
			local lo, hi = span(selection.ranges[selection.primary])
			local node = node_in(buffer, lo, hi)
			local other = node and (if backward then node:prev() else node:next())
			if node == nil or other == nil then
				greed.echo("nothing beside it to swap with")
				return
			end
			local first, second = node, other
			if backward then
				first, second = other, node
			end
			local first_text, second_text = first:text(), second:text()
			buffer:edit(function(e)
				e:replace(first.from, first.to, second_text)
				e:replace(second.from, second.to, first_text)
			end)
			-- Where the moved node's text ended up.
			local from = if backward then first.from else second.from + #second_text - #first_text
			local to = from + (if backward then #second_text else #first_text)
			ctx.view:set_selection({ ranges = { { anchor = from, head = to } }, primary = 1 })
		end,
	})
end

-- Replaces each selection with `pick(node)`'s nodes, for the node the
-- selection covers; a selection with nothing to pick stays.
local function select_nodes(ctx: greed.Context, pick: (greed.Node) -> { greed.Node })
	local buffer = ctx.buffer
	local ranges: { greed.Range } = {}
	for _, range in ctx.view:selection().ranges do
		local lo, hi = span(range)
		local node = node_in(buffer, lo, hi)
		local picked: { Node } = if node then pick(node) else {}
		if #picked == 0 then
			table.insert(ranges, range)
		end
		for _, found in picked do
			table.insert(ranges, { anchor = found.from, head = found.to })
		end
	end
	ctx.view:set_selection({ ranges = ranges, primary = 1 })
end

greed.command({
	name = "select-all-siblings",
	doc = "Select every syntax node beside each selection's, its own included",
	run = function(ctx)
		select_nodes(ctx, function(node)
			local parent = node:parent()
			return if parent then parent:named_children() else {}
		end)
	end,
})

greed.command({
	name = "select-all-children",
	doc = "Select every syntax node inside each selection's",
	run = function(ctx)
		select_nodes(ctx, function(node)
			return node:named_children()
		end)
	end,
})

for _, at_end in { false, true } do
	greed.command({
		name = if at_end then "goto-parent-end" else "goto-parent-start",
		doc = if at_end
			then "Move to the end of the syntax node around each selection's"
			else "Move to the start of the syntax node around each selection's",
		run = function(ctx)
			motions.each_range(ctx, function(buffer, range)
				local lo, hi = span(range)
				local node = node_in(buffer, lo, hi)
				local parent = node and node:parent()
				if parent == nil then
					return range
				end
				return motions.point(if at_end then buffer:prev_char(parent.to) else parent.from)
			end)
		end,
	})
end

-- Bindings for every syntax object, filled in below. Helix has the sibling
-- moves on alt-n and alt-p, which are the pane keys here.
M.keys = {
	["alt-o"] = "expand-selection",
	["alt-i"] = "shrink-selection",
	["] n"] = "select-next-sibling",
	["[ n"] = "select-prev-sibling",
	["alt-a"] = "select-all-siblings",
	["alt-I"] = "select-all-children",
	["alt-shift-right"] = "swap-node-next",
	["alt-shift-left"] = "swap-node-prev",
	["alt-e"] = "goto-parent-end",
	["alt-b"] = "goto-parent-start",
} :: { [string]: string }

for key, object in M.OBJECTS do
	for _, outer in { false, true } do
		local side = if outer then "around" else "inside"
		local name = `select-{side}-{object}`
		greed.command({
			name = name,
			doc = `Select {side} the {object} at each selection`,
			run = function(ctx)
				motions.each_range(ctx, function(buffer, range)
					return M.select(buffer, range, object, outer) or range
				end)
			end,
		})
		M.keys[`m {if outer then "a" else "i"} {key}`] = name
	end
	for _, backward in { false, true } do
		local direction = if backward then "prev" else "next"
		local name = `{direction}-{object}`
		greed.command({
			name = name,
			doc = `Select the {if backward then "previous" else "next"} {object}`,
			run = function(ctx)
				motions.each_range(ctx, function(buffer, range)
					return M.next(buffer, range, object, backward) or range
				end)
			end,
		})
		M.keys[`{if backward then "[" else "]"} {key}`] = name
	end
end

return M
