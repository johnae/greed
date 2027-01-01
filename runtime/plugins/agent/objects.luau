-- The objects of the running editor for agents (core.objects): `objects`
-- finds them, `inspect` gives one's state, the objects it relates to and its
-- actions, and `act` runs one of those actions. They're always offered:
-- with them an agent reaches anything a plugin makes an object, with no
-- tool of its own. `act` does more than read, so agents in Greed ask first,
-- and what an action guards (proposals are yours to decide, a delete asks
-- you) it guards here too.

local greed = require("@greed")
local core = require("@core")
local agent = require("./registry")
local context = require("./context")
local untrusted = require("./untrusted").wrap

local M = {}

local object = agent.schema.object
local objects = core.objects

-- How many objects a list gives by default, and at most.
local LIST = 100
local MOST = 500
-- How many related objects `inspect` gives under each name.
local RELATED = 20

local function brief(found: core.Object): { [string]: any }
	return { id = found.id, kind = found.kind, label = found.label }
end

local function find(id: any): core.Object
	if type(id) ~= "string" then
		error("give the object's id, like buffer:12; objects lists them", 0)
	end
	return objects.get(id) or error(`there's no object {id} now; objects lists them`, 0)
end

-- `list` cut to `limit`, keeping those whose label or id has `filter`, with
-- the total kept.
local function chosen(list: { core.Object }, filter: string?, limit: number): { [string]: any }
	local out = {}
	local total = 0
	for _, found in list do
		local text = string.lower(found.label .. " " .. found.id)
		if filter == nil or string.find(text, string.lower(filter), 1, true) then
			total += 1
			if #out < limit then
				table.insert(out, brief(found))
			end
		end
	end
	return { objects = greed.json.array(out), total = total }
end

-- The objects `found` relates to, by relation, each chosen as above; all
-- of them are put in `shown`.
local function related(
	found: core.Object,
	filter: string?,
	limit: number,
	shown: { core.Object }
): { [string]: any }
	local out = {}
	for name, list in objects.related(found) do
		out[name] = chosen(list, filter, limit)
		table.move(list, 1, #list, #shown + 1, shown)
	end
	return out
end

-- `out`, which says something of each of `shown`: marked as from outside
-- where others wrote what those say, like chat messages.
local function marked(out: { [string]: any }, shown: { core.Object }): any
	local source = objects.outside(shown)
	return if source then untrusted(source, greed.json.encode(out)) else out
end

agent.tool({
	name = "objects",
	description = "The objects of the running editor: buffers, views, tabs, terminals, shell "
		.. "blocks, language servers, proposals, plugins and whatever plugins add. With no "
		.. "arguments, the kinds there are and how many of each. With `kind`, its objects "
		.. "(id, kind, label); with `related_to` (an id), the objects it relates to, by "
		.. "relation (a buffer's views, a tab's panes). `filter` keeps those whose label or "
		.. "id holds it. inspect gives one object's state and actions",
	input = object({
		kind = { type = "string", description = "e.g. buffer, terminal, shell-block" },
		related_to = { type = "string", description = "An object's id, e.g. tab:3" },
		filter = { type = "string", description = "Text the label or id holds" },
		limit = { type = "number", description = `How many at most (default {LIST})` },
	}),
	run = function(args)
		local limit = math.clamp(tonumber(args.limit) or LIST, 1, MOST)
		local filter = if type(args.filter) == "string" then args.filter else nil
		if args.related_to ~= nil then
			local shown: { core.Object } = {}
			local out = related(find(args.related_to), filter, limit, shown)
			return marked(out, shown)
		elseif type(args.kind) == "string" then
			local list = objects.list(args.kind)
			return marked(chosen(list, filter, limit), list)
		end
		local kinds = {}
		for _, kind in objects.kinds() do
			table.insert(kinds, {
				kind = kind.name,
				doc = kind.doc,
				count = if kind.list then #objects.list(kind.name) else nil,
			})
		end
		return {
			kinds = greed.json.array(kinds),
			note = "editor: relates to every kind that can be listed; things under the "
				.. "cursor, like a file path, are objects too",
		}
	end,
})

-- An action as agents see it, with what it asks for.
local function described(action: core.Action): { [string]: any }
	local asks: { [string]: string } = {}
	local fields: { core.Field } = action.asks or {}
	for _, field in fields do
		asks[field.name] = if field.optional then `{field.doc} (optional)` else field.doc
	end
	return {
		name = action.name,
		doc = action.doc,
		with = if next(asks) ~= nil then asks else nil,
	}
end

--- All there is to know of `found`, as `inspect` gives it: its state, what
--- it relates to, its actions and what was done to it, marked as from
--- outside where others wrote it.
function M.about(found: core.Object): any
	local actions = {}
	for _, action in objects.actions(found) do
		table.insert(actions, described(action))
	end
	local done = {}
	for i, entry in core.actions.history(found.id) do
		if i > RELATED then
			break
		end
		table.insert(done, {
			action = entry.action,
			by = entry.by,
			seconds_ago = (greed.now() - entry.at) // 1000,
			made = entry.made,
		})
	end
	local shown = { found }
	return marked({
		id = found.id,
		kind = found.kind,
		label = found.label,
		state = objects.plain(objects.inspect(found)),
		related = related(found, nil, RELATED, shown),
		actions = greed.json.array(actions),
		done = greed.json.array(done),
	}, shown)
end

agent.tool({
	name = "inspect",
	description = "One object of the running editor, by id (from objects, or like buffer:12): "
		.. "its state, the objects it relates to (by relation, a few of each with the total), "
		.. "the actions it has, which act runs, and what was done to it (the last few: which "
		.. "action, by the user or an agent, when, and what it made, like a shell block)",
	input = object({
		id = { type = "string", description = "e.g. buffer:12, shell-block:7.2, editor:" },
	}, { "id" }),
	run = function(args)
		return M.about(find(args.id))
	end,
})

local ACTION = { type = "string", description = "The action's name, as inspect gives it" }
local WITH = {
	type = "object",
	additionalProperties = { type = "string" },
	description = "What the action asks for, by name, as inspect gives it under `with`",
}

-- What `args` give the action they name, each a string; an error when they
-- name none or give something else.
local function given_of(args: { [string]: any }): core.Given
	if type(args.action) ~= "string" then
		error("give the action's name; inspect lists them", 0)
	end
	local given: core.Given = {}
	if args.with ~= nil then
		if type(args.with) ~= "table" then
			error("with is an object, of what the action asks for by name", 0)
		end
		for name, value in args.with do
			if type(value) ~= "string" then
				error(`{name} is text`, 0)
			end
			given[name] = value
		end
	end
	return given
end

-- Says that `found` has no action `name`, and which it has.
local function no_action(found: core.Object, name: string): never
	local names = {}
	for _, action in objects.actions(found) do
		table.insert(names, action.name)
	end
	local have = if #names > 0 then table.concat(names, ", ") else "none"
	error(`{found.id} has no action {name}; it has {have}`, 0)
end

agent.tool({
	name = "act",
	kind = "execute",
	description = "Run one of an object's actions (inspect lists them), on that object, as "
		.. "the user would from the inspector: show a buffer, run a shell block again, "
		.. "stop a terminal's program, close a view (view:12). It acts in the user's view, "
		.. "never your chat. Give `ids` to run it on several at once. Actions "
		.. "that destroy or stop something (delete, kill) ask the user first, "
		.. "about one after another, and they may run some and not others; deciding on "
		.. "proposed changes and answering agents' questions is only theirs. Run from "
		.. "`greed ctl`, it acts for the user. Gives back the ids it ran on, what each was "
		.. "(targets), those the user turned down, the views there are after when they "
		.. "changed, and with one id the object's state afterwards",
	input = object({
		id = { type = "string", description = "The object's id" },
		ids = {
			type = "array",
			items = { type = "string" },
			description = "Several objects' ids, to run the action on each",
		},
		action = ACTION,
		with = WITH,
	}, { "action" }),
	run = function(args, caller)
		local given = given_of(args)
		-- Whoever runs `greed ctl` can do anything already: it's the user, who
		-- chose the action where it was shown, so it isn't asked about again.
		local by = if agent.from_shell(caller) then "you" else "agent"
		local ids: { any } = if type(args.ids) == "table" then args.ids :: { any } else { args.id }
		if #ids == 0 then
			error("give the object's id, or ids for several", 0)
		end
		local list = {}
		local targets: { string } = {}
		for _, id in ids do
			local found = find(id)
			table.insert(list, found)
			table.insert(targets, `{found.id} {found.label}`)
		end
		-- What an action does to "the focused view" it does to the user's.
		local ran: { string }, declined: { string }, missing: { string } = {}, {}, {}
		local views_before = context.views()
		context.within(function()
			ran, declined, missing = objects.act_all(list, args.action, by, by == "you", given)
		end)
		local views_after = context.views()
		if #missing > 0 then
			no_action(assert(objects.get(missing[1])), args.action)
		end
		local out: { [string]: any } = {
			ran = args.action,
			on = greed.json.array(ran),
			targets = greed.json.array(targets),
			declined = greed.json.array(declined),
			views_now = if views_after ~= views_before then views_after else nil,
		}
		if #list == 1 then
			local after = objects.get(list[1].id)
			out.state = if after then objects.plain(objects.inspect(after)) else nil
			out.gone = after == nil
		end
		return marked(out, list)
	end,
})

agent.group(
	"suggesting",
	"Suggesting an action on an object to the user, who runs it or turns it down"
)

agent.tool({
	name = "suggest_action",
	group = "suggesting",
	kind = "execute",
	-- The user decides on each, where it says all it does.
	reviews = true,
	description = "Suggest running one of an object's actions to the user: they see what it does, what "
		.. "you give it and why, and run it or turn it down. For anything that changes or sends "
		.. "something when you only look yourself: a reply drafted for them is the message's "
		.. "reply action with its text. Says whether it ran",
	input = object({
		id = { type = "string", description = "The object's id" },
		action = ACTION,
		with = WITH,
		why = { type = "string", description = "Why, in a sentence, for the user" },
	}, { "id", "action", "why" }),
	run = function(args)
		local given = given_of(args)
		local found = find(args.id)
		local ran: boolean? = nil
		context.within(function()
			ran = objects.suggest(found, args.action, given, tostring(args.why))
		end)
		if ran == nil then
			no_action(found, args.action)
		end
		return if ran
			then `the user said yes: {args.action} ran on {found.id}`
			else "the user turned it down"
	end,
})

return M
