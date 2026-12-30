-- Questions that wait for you: what's asked, why, and the choices there
-- are, in one list. Whoever needs an answer opens one and waits; it shows
-- in a float where it came up, and the session's status lists it, so your
-- phone and your other sessions can show it and answer too. The first
-- answer counts, and the question goes everywhere.
--
-- Only you answer: a key you press or a choice you click, or `ask_answer`
-- from your own shell, never an agent or a plugin's code.

local greed = require("@greed")
local actions = require("./actions")
local keys = require("./keys")
local objects = require("./objects")
local risk = require("./risk")
local text = require("./text")

local M = {}

--- A choice: what it's called, the key that picks it, and whether it says
--- no, as esc and closing the question do.
export type Choice = { name: string, key: string, refuses: boolean? }

--- What's asked: the question in one line, `why` or what a yes means, and
--- the choices, one of which refuses. `notice` heads the notification that
--- tells you of it. With `only_here`, it's answered in this session's own
--- windows alone: other sessions and your phone don't get it.
export type Question = {
	title: string,
	why: string?,
	notice: string?,
	choices: { Choice },
	only_here: boolean?,
}

-- One that's open: since when (seconds, like `os.time()`). Its answer comes
-- through `done`, a choice's place or false for none, `over` tells the queue
-- it's in to go on, and `shown` are the floats it shows in, each with the
-- place of the choice highlighted there, which enter picks.
type Shown = { view: greed.View, client: number, at: number, index: number }
type Open = {
	id: string,
	since: number,
	question: Question,
	done: greed.Signal,
	over: greed.Signal,
	shown: { Shown },
}

--- A question that was opened: `wait` gives the place of the choice you
--- picked, or nil once it was taken back; `withdraw` takes it back.
export type Asked = { wait: () -> number?, withdraw: () -> () }

local opened: { Open } = {}

-- What each client has yet to be shown, oldest first, while a question
-- shows there: one at a time.
local queued: { [number]: { Open } } = {}

local function is_open(o: Open): boolean
	return table.find(opened, o) ~= nil
end

-- Takes `o` off the list and the screen, with `answer`.
local function finish(o: Open, answer: number | false)
	local at = table.find(opened, o)
	if at == nil then
		return
	end
	table.remove(opened, at)
	local shown = o.shown
	o.shown = {}
	for _, one in shown do
		if one.view:valid() then
			one.view:close()
		end
	end
	objects.changed(o.id)
	o.over:send(true)
	-- Last, as who waits goes on in here, and may fail.
	o.done:send(answer)
end

local function refusal(question: Question): number
	for i, choice in question.choices do
		if choice.refuses then
			return i
		end
	end
	error("a question needs a choice that refuses", 0)
end

local function names_of(question: Question): { string }
	local names: { string } = {}
	for _, choice in question.choices do
		table.insert(names, choice.name)
	end
	return names
end

-- Fails unless you're the one answering: what an agent's tool call or a
-- plugin's code starts can't type as you (`commands`).
local function only_you()
	if not greed.plugin.started_within("commands") then
		error("only you answer a question", 0)
	end
end

-- `said` on one line, with nothing in it that would hide or move the rest:
-- it can hold names from elsewhere.
local function one_line(said: string): string
	return (string.gsub(text.visible(said), "%s+", " "))
end

-- The most cells a question's lines take.
local WIDTH = 64

-- The line (0-based) of the first choice in the float `buffer`, of `count`.
local function first_choice(buffer: greed.Buffer, count: number): number
	return buffer:line_count() - count
end

-- Draws the `count` choices in `buffer`, the one at `index` highlighted.
local function draw_choices(buffer: greed.Buffer, count: number, index: number)
	local marks: { greed.Mark } = {}
	for i = 1, count do
		local line = first_choice(buffer, count) + i - 1
		table.insert(marks, {
			from = buffer:line_start(line),
			to = buffer:line_end(line),
			style = if i == index then "ui.menu.selected" else "text",
			action = "question-click",
		})
	end
	buffer:decorate("question", marks)
end

-- The keys that move the highlight and pick it, where no choice has them.
local MOVES = {
	up = "question-previous",
	down = "question-next",
	k = "question-previous",
	j = "question-next",
	["shift-tab"] = "question-previous",
	tab = "question-next",
	enter = "question-enter",
}

-- Shows `o` in a float to the acting client, or goes to the one it has.
local function show(o: Open)
	for _, one in o.shown do
		if one.client == greed.client.id() and one.view:valid() then
			one.view:focus()
			return
		end
	end
	local q = o.question
	local function lines_of(said: string): { string }
		return string.split(text.reflow(said, WIDTH), "\n")
	end
	local lines = lines_of(q.title)
	if q.why then
		table.insert(lines, "")
		for _, line in lines_of(q.why) do
			table.insert(lines, line)
		end
	end
	table.insert(lines, "")
	local bound: { [string]: string } = table.clone(MOVES)
	bound.esc = "question-refuse"
	for _, choice in q.choices do
		table.insert(lines, `{choice.key}  {choice.name}`)
		bound[choice.key] = "question-pick"
	end
	local widest = 0
	for _, line in lines do
		widest = math.max(widest, text.width(line))
	end
	local buffer = greed.create_buffer("question", table.concat(lines, "\n"), { readonly = true })
	buffer:set_line_numbers(false)
	draw_choices(buffer, #q.choices, 1)
	keys.hold(buffer, bound)
	local view = greed.float(buffer, {
		title = "Asks you",
		width = widest + 4,
		height = #lines + 2,
		anchor = "center",
	})
	view:set_cursor(buffer:line_start(first_choice(buffer, #q.choices)))
	table.insert(o.shown, { view = view, client = greed.client.id(), at = greed.now(), index = 1 })
end

-- Shows `client` the questions queued for it, each once the one before is
-- over and you've stopped typing.
local function show_queued(client: number)
	local mine = queued[client]
	while mine[1] and queued[client] == mine do
		local o = table.remove(mine, 1) :: Open
		keys.wait_while_typing()
		if is_open(o) and queued[client] == mine then
			local ok, err: any = pcall(function(): any
				show(o)
				return nil
			end)
			if ok then
				o.over:wait()
			else
				-- Nothing to answer here, so the next one's turn.
				greed.echo(`a question couldn't be shown: {err}`)
			end
		end
	end
	if queued[client] == mine then
		queued[client] = nil
	end
end

-- Has `client` shown `o` when its turn comes.
local function queue_for(client: number, o: Open)
	local queue = queued[client]
	if queue then
		table.insert(queue, o)
		return
	end
	queued[client] = { o }
	greed.client.as(client, function()
		greed.spawn(show_queued, client)
	end)
end

-- Has a client shown the questions that no client shows or will.
local function show_strays()
	local client: number? = nil
	for _, one in greed.client.list() do
		if one.kind ~= "headless" then
			client = one.id
			break
		end
	end
	if client == nil then
		return
	end
	for _, o in opened do
		local waits = #o.shown > 0
		for _, queue in queued do
			waits = waits or table.find(queue, o) ~= nil
		end
		if not waits then
			queue_for(client, o)
		end
	end
end

--- Opens `question`: it shows to the acting client once you've stopped
--- typing, and can be answered elsewhere at once.
function M.open(question: Question): Asked
	refusal(question)
	local asked = table.clone(question)
	asked.title = one_line(question.title)
	asked.why = if question.why then one_line(question.why) else nil
	local o: Open = {
		-- Never one from before the session started again, which your phone
		-- may still show.
		id = `question:{greed.hash.random(8)}`,
		since = os.time(),
		question = asked,
		done = greed.signal(),
		over = greed.signal(),
		shown = {},
	}
	table.insert(opened, o)
	objects.changed(o.id)
	queue_for(greed.client.id(), o)
	return {
		wait = function(): number?
			return o.done:wait() or nil
		end,
		withdraw = function()
			finish(o, false)
		end,
	}
end

-- A question goes on without the client that showed it: another shows it,
-- or the next to come. This comes before the client's floats close.
greed.on("client.detached", function(event: greed.ClientDetached)
	queued[event.client] = nil
	for _, o in opened do
		for i = #o.shown, 1, -1 do
			if o.shown[i].client == event.client then
				table.remove(o.shown, i)
			end
		end
	end
	greed.spawn(show_strays)
end)

greed.on("client.attached", show_strays)

--- What other sessions and your phone show of a question, in the shape an
--- agent's questions on a page have there: `pick` says that only its
--- choices answer it.
export type Listed = {
	id: string,
	title: string,
	why: string?,
	notice: string?,
	since: number,
	pick: boolean,
	refuses: string,
	questions: { { id: string, question: string, choices: { string } } },
}

--- The questions waiting that may be answered from elsewhere, oldest first.
function M.list(): { Listed }
	local out: { Listed } = {}
	for _, o in opened do
		local q = o.question
		if not q.only_here then
			local names = names_of(q)
			table.insert(out, {
				id = o.id,
				title = q.title,
				why = q.why,
				notice = q.notice,
				since = o.since,
				pick = true,
				refuses = names[refusal(q)],
				questions = { { id = "answer", question = q.title, choices = names } },
			})
		end
	end
	return out
end

local function open_as(id: string): Open?
	for _, o in opened do
		if o.id == id then
			return o
		end
	end
	return nil
end

--- Answers the question `id` from elsewhere with the choice named `name`,
--- as you: false when no such question waits. An error when it has no such
--- choice, or may only be answered here.
function M.answer(id: string, name: string): boolean
	only_you()
	local by = greed.plugin.caller()
	if by and not keys.types_as_you(by) then
		error(`only you answer a question, and {by} can't type as you`, 0)
	end
	local o = open_as(id)
	if o == nil then
		return false
	elseif o.question.only_here then
		error("this question is answered in its own session only", 0)
	end
	local names = names_of(o.question)
	local picked = table.find(names, name)
	if picked == nil then
		error(`it takes one of: {table.concat(names, ", ")}`, 0)
	end
	finish(o, picked)
	return true
end

-- The question the float `buffer` shows, and how it does.
local function shown_in(buffer: greed.Buffer): (Open?, Shown?)
	for _, o in opened do
		for _, one in o.shown do
			if one.view:valid() and one.view:buffer() == buffer then
				return o, one
			end
		end
	end
	return nil, nil
end

-- Moves the highlight in the float `buffer` by `step`, around the ends.
local function move(buffer: greed.Buffer, step: number)
	local o, one = shown_in(buffer)
	if o and one then
		local count = #o.question.choices
		one.index = (one.index - 1 + step) % count + 1
		draw_choices(buffer, count, one.index)
		one.view:set_cursor(buffer:line_start(first_choice(buffer, count) + one.index - 1))
	end
end

greed.command({
	name = "question-next",
	doc = "Highlight the next choice of the question shown",
	run = function(ctx)
		move(ctx.buffer, 1)
	end,
})

greed.command({
	name = "question-previous",
	doc = "Highlight the choice before of the question shown",
	run = function(ctx)
		move(ctx.buffer, -1)
	end,
})

greed.command({
	name = "question-enter",
	doc = "Answer the question shown with the choice highlighted",
	run = function(ctx)
		only_you()
		local o, one = shown_in(ctx.buffer)
		if o and one then
			finish(o, one.index)
		end
	end,
})

greed.command({
	name = "question-go",
	doc = "Go to the question that waits for you, to answer it",
	run = function()
		local asking = keys.asking()
		if asking then
			asking:focus()
		elseif opened[1] then
			show(opened[1])
		else
			greed.echo("nothing waits for an answer here")
		end
	end,
})
greed.keymap.bind({ layer = "leader" }, { ["i q"] = "question-go" })

greed.command({
	name = "question-pick",
	doc = "Answer the question shown with the choice of the key pressed",
	run = function(ctx)
		only_you()
		local o = shown_in(ctx.buffer)
		if o then
			for i, choice in o.question.choices do
				if choice.key == (ctx.char or ctx.keys) then
					finish(o, i)
					return
				end
			end
		end
	end,
})

greed.command({
	name = "question-click",
	doc = "Answer the question shown with the choice clicked",
	run = function(ctx)
		only_you()
		local o, one = shown_in(ctx.buffer)
		-- Not a click meant for what was there before.
		if o and one and greed.now() - one.at >= keys.pause() then
			local line = ctx.buffer:line_of(ctx.view:cursor())
			local i = line - first_choice(ctx.buffer, #o.question.choices) + 1
			if o.question.choices[i] then
				finish(o, i)
			end
		end
	end,
})

greed.command({
	name = "question-refuse",
	doc = "Say no to the question shown",
	run = function(ctx)
		only_you()
		local o = shown_in(ctx.buffer)
		if o then
			finish(o, refusal(o.question))
		end
	end,
})

for _, name in { "question-pick", "question-enter", "question-click", "question-refuse" } do
	risk.editor_command(name, "answers for the user what they're asked")
end

-- Closing the last float it shows in says no.
greed.on("view.closed", function(event: greed.ViewClosed)
	for _, o in opened do
		for i, one in o.shown do
			if one.view:id() == event.view then
				table.remove(o.shown, i)
				if #o.shown == 0 then
					finish(o, refusal(o.question))
				end
				return
			end
		end
	end
end)

-- The object has only the question's id: with the rest, any plugin that
-- lists objects could answer it.
local function object(o: Open): objects.Object
	return { kind = "question", id = o.id, label = o.question.title, value = o.id }
end

objects.kind({
	name = "question",
	doc = "A question that waits for you, like whether a program may use your ssh key",
	list = function()
		local out = {}
		for _, o in opened do
			table.insert(out, object(o))
		end
		return out
	end,
	get = function(key)
		local o = open_as(`question:{key}`)
		return if o then object(o) else nil
	end,
	inspect = function(id: string)
		local o = open_as(id)
		return if o then { title = o.question.title, why = o.question.why } else {}
	end,
})

actions.action({
	kind = "question",
	name = "show",
	doc = "Show it, to answer it here",
	run = function(target)
		local o = open_as(target.value)
		if o then
			show(o)
		else
			greed.echo("it's answered already")
		end
	end,
})
actions.set_default("question", "show")

return M
