-- Questions that wait for you: what's asked, why, and the choices there
-- are, in one list. Whoever needs an answer opens one and waits; it shows
-- in a float where it came up, and the session's status lists it, so your
-- phone and your other sessions can show it and answer too. The first
-- answer counts, and the question goes everywhere. A question that takes
-- more than choices, like a few to answer in words, brings a page of its
-- own to show.
--
-- Only you answer: a key you press or a choice you click, or `ask_answer`
-- from your own shell, never an agent or a plugin's code.

local greed = require("@greed")
local actions = require("./actions")
local attention = require("./attention")
local keys = require("./keys")
local objects = require("./objects")
local risk = require("./risk")
local style = require("./style")
local text = require("./text")

local M = {}

--- A choice: what it's called, the key that picks it, and whether it says
--- no, as esc and closing the question do.
export type Choice = { name: string, key: string, refuses: boolean? }

--- What's asked: the question in one line, `why` or what a yes means, and
--- the choices, one of which refuses. `notice` heads the notification that
--- tells you of it. `warning` stands out (it's about production, say), and
--- `shows` is the whole of what a yes lets happen, as it's written, over as
--- many lines as it takes: code to run, a message to send, highlighted as
--- `language` if it's given. With `only_here`, it's answered in this
--- session's own windows alone: other sessions and your phone don't get it.
export type Question = {
	title: string,
	why: string?,
	warning: string?,
	shows: string?,
	language: string?,
	notice: string?,
	choices: { Choice },
	only_here: boolean?,
}

--- One of the questions on a page: its `id` (the key of its answer), the
--- question, and `choices` to pick one of, if any.
export type Part = { id: string, question: string, choices: { string }? }

--- A question on a page of its own: `show` puts the page in a float, again
--- when another window shows it, and gives the view. Elsewhere its `parts`
--- are what's asked, answered in words, or, for what you say yes to only on
--- the page, all you can answer is `refuse`, the name of the no.
export type Page = {
	title: string,
	why: string?,
	shows: string?,
	notice: string?,
	only_here: boolean?,
	show: () -> greed.View,
	parts: { Part }?,
	refuse: string?,
}

-- One that's open: since when (seconds, like `os.time()`). Its answer comes
-- through `done`, a choice's place or false for none, `over` tells the queue
-- it's in to go on, and `shown` are the floats it shows in, each with the
-- place of the choice highlighted there, which enter picks. `first` is the
-- line (0-based) of the first choice. One with a `page` shows that, and has
-- the way to say no, if there's one, as its only choice.
type Shown = { view: greed.View, client: number, at: number, first: number, index: number }
type Open = {
	id: string,
	since: number,
	question: Question,
	page: Page?,
	done: greed.Signal,
	over: greed.Signal,
	shown: { Shown },
}

--- A question that was opened: its object's `id`; `wait` gives the place of
--- the choice you picked, or nil once it was taken back; `withdraw` takes
--- it back.
export type Asked = { id: string, wait: () -> number?, withdraw: () -> () }

--- A page that was opened: as `Asked`, but `wait` gives what `answer` was
--- called with, or the answers from elsewhere by its parts' ids, and nil
--- when you said no too. Only something you do may call `answer`.
export type AskedPage = {
	id: string,
	wait: () -> any,
	answer: (answer: any) -> (),
	withdraw: () -> (),
}

local opened: { Open } = {}

-- What each client has yet to be shown, oldest first, while a question
-- shows there: one at a time.
local queued: { [number]: { Open } } = {}

local function is_open(o: Open): boolean
	return table.find(opened, o) ~= nil
end

-- Takes `o` off the list and the screen, with `answer`.
local function finish(o: Open, answer: any)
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

-- The most lines a question's float takes, its border left out.
local HEIGHT = 40

-- Draws the `count` choices in `buffer`, from line `first`, the one at
-- `index` highlighted.
local function draw_choices(buffer: greed.Buffer, first: number, count: number, index: number)
	local marks: { greed.Mark } = {}
	for i = 1, count do
		local line = first + i - 1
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
	if o.page then
		table.insert(o.shown, {
			view = o.page.show(),
			client = greed.client.id(),
			at = greed.now(),
			first = 0,
			index = 0,
		})
		return
	end
	local q = o.question
	local lines: { string } = {}
	local function add(said: string)
		for _, line in string.split(said, "\n") do
			table.insert(lines, line)
		end
	end
	add(text.reflow(q.title, WIDTH))
	if q.why then
		table.insert(lines, "")
		add(text.reflow(q.why, WIDTH))
	end
	local warned: { from: number, to: number }? = nil
	if q.warning then
		table.insert(lines, "")
		local from = #lines
		add(text.reflow(q.warning, WIDTH))
		warned = { from = from, to = #lines - 1 }
	end
	table.insert(lines, "")
	local first = #lines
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
	-- What it shows comes last, so however long it is the choices are in
	-- sight, and nothing in it can pass for one.
	local asked = #lines
	if q.shows then
		table.insert(lines, "")
		add(q.shows)
	end
	local buffer = greed.create_buffer("question", table.concat(lines, "\n"), { readonly = true })
	buffer:set_line_numbers(false)
	local marks: { greed.Mark } = {}
	if q.shows and q.language then
		table.insert(marks, {
			from = buffer:line_start(asked + 1),
			to = buffer:len(),
			style = "",
			language = q.language,
		})
	end
	if warned then
		table.insert(marks, {
			from = buffer:line_start(warned.from),
			to = buffer:line_end(warned.to),
			style = "diagnostic.message.error",
		})
	end
	buffer:decorate("question-asked", marks)
	draw_choices(buffer, first, #q.choices, 1)
	keys.hold(buffer, bound)
	-- Out of typing, so what's shown scrolls as anything you read does.
	local view = keys.float_in(style.home(), function()
		return greed.float(buffer, {
			title = "Asks you",
			width = if q.shows then "80%" else widest + 4,
			height = math.min(#lines, HEIGHT) + 2,
			anchor = "center",
		})
	end)
	view:set_cursor(buffer:line_start(first))
	table.insert(o.shown, {
		view = view,
		client = greed.client.id(),
		at = greed.now(),
		first = first,
		index = 1,
	})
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

-- Opens `question`, shown as `page` if it has one.
local function open(question: Question, page: Page?): Open
	local asked = table.clone(question)
	asked.title = one_line(question.title)
	asked.why = if question.why then one_line(question.why) else nil
	asked.warning = if question.warning then one_line(question.warning) else nil
	asked.shows = if question.shows then text.visible(question.shows) else nil
	local o: Open = {
		-- Never one from before the session started again, which your phone
		-- may still show.
		id = `question:{greed.hash.random(8)}`,
		since = os.time(),
		question = asked,
		page = page,
		done = greed.signal(),
		over = greed.signal(),
		shown = {},
	}
	table.insert(opened, o)
	objects.changed(o.id)
	queue_for(greed.client.id(), o)
	return o
end

--- Opens `question`: it shows to the acting client once you've stopped
--- typing, and can be answered elsewhere at once.
function M.open(question: Question): Asked
	refusal(question)
	local o = open(question)
	return {
		id = o.id,
		wait = function(): number?
			return o.done:wait() or nil
		end,
		withdraw = function()
			finish(o, false)
		end,
	}
end

--- Opens `page`, as `open` does a question. Closing it says no.
function M.open_page(page: Page): AskedPage
	if not (page.parts or page.refuse or page.only_here) then
		error("a page needs parts or a way to refuse, for answering it elsewhere", 0)
	end
	local o = open({
		title = page.title,
		why = page.why,
		shows = page.shows,
		notice = page.notice,
		only_here = page.only_here,
		choices = if page.refuse then { { key = "", name = page.refuse, refuses = true } } else {},
	}, page)
	return {
		id = o.id,
		wait = function(): any
			return o.done:wait() or nil
		end,
		answer = function(answer: any)
			only_you()
			finish(o, answer)
		end,
		withdraw = function()
			finish(o, false)
		end,
	}
end

-- Either kind that was opened.
type Waiting = { id: string, wait: () -> any, withdraw: () -> () }
type Wrap = (asked: Waiting, what: string) -> any

-- What waits for the answers to agents' questions (`around`).
local around: Wrap? = nil

--- Has `wrap` wait for the answer to each question asked for an agent
--- (`wait_for_agent`), e.g. to show that it waits on you and to take the
--- question back when it stops. It gets the question and what's waited for,
--- in words. Returns what takes `wrap` out again.
function M.around(wrap: Wrap): () -> ()
	around = wrap
	return function()
		if around == wrap then
			around = nil
		end
	end
end

--- Waits for the answer to `asked`, opened for an agent. `what` says in a
--- few words what the agent waits on you for, like "code to approve".
function M.wait_for_agent(asked: Waiting, what: string): any
	local wrap = around
	return if wrap then wrap(asked, what) else asked.wait()
end

--- Asks you `question` for an agent and waits (`wait_for_agent`): the place
--- of the choice you picked, or nil once it was taken back.
function M.ask(question: Question, what: string): number?
	return M.wait_for_agent(M.open(question), what)
end

--- Asks you `question` for an agent, as `ask` does, with yes or no as the
--- answers: whether you allowed it.
function M.allow(
	question: {
		title: string,
		why: string?,
		warning: string?,
		shows: string?,
	},
	what: string
): boolean
	return M.ask({
		title = question.title,
		why = question.why,
		warning = question.warning,
		shows = question.shows,
		choices = {
			{ key = "y", name = "Allow" },
			{ key = "n", name = "Deny", refuses = true },
		},
	}, what) == 1
end
actions.asks_with(M.ask)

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
--- choices answer it, `refuses` being the one that says no.
export type Listed = {
	id: string,
	title: string,
	why: string?,
	warning: string?,
	shows: string?,
	notice: string?,
	since: number,
	pick: boolean?,
	refuses: string?,
	questions: { Part },
}

-- The most bytes of what a question shows that go elsewhere: the status,
-- sent whenever it changes, carries them.
local MOST = 64 * 1024

-- `shows` as it goes elsewhere, saying so where it's cut.
local function sent(shows: string?): string?
	if shows == nil or #shows <= MOST then
		return shows
	end
	local cut = MOST
	-- At a whole character: past any bytes that go on with one.
	while cut > 0 and string.find(string.sub(shows, cut + 1, cut + 1), "[\128-\191]") do
		cut -= 1
	end
	return `{string.sub(shows, 1, cut)}\n\n(Cut here: {#shows - cut} bytes more. Read the rest in its session before you allow it.)`
end

--- The questions waiting that may be answered from elsewhere, oldest first.
function M.list(): { Listed }
	local out: { Listed } = {}
	for _, o in opened do
		local q = o.question
		if not q.only_here then
			local parts = if o.page then o.page.parts else nil
			table.insert(out, {
				id = o.id,
				title = q.title,
				why = q.why,
				warning = q.warning,
				shows = sent(q.shows),
				notice = q.notice,
				since = o.since,
				pick = if parts then nil else true,
				refuses = if parts then nil else q.choices[refusal(q)].name,
				questions = parts
					or { { id = "answer", question = q.title, choices = names_of(q) } },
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

--- Answers the question `id` from elsewhere, as you: with the name of a
--- choice, or for a page's parts the answers by their ids. False when no
--- such question waits. An error when it has no such choice, or may only be
--- answered here.
function M.answer(id: string, answer: string | { [string]: any }): boolean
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
	local parts = if o.page then o.page.parts else nil
	if parts then
		local given: { [string]: string } = {}
		for _, part in parts do
			local said = if type(answer) == "table" then answer[part.id] else nil
			if said ~= nil then
				given[part.id] = tostring(said)
			end
		end
		finish(o, given)
		return true
	end
	local names = names_of(o.question)
	local picked = table.find(names, if type(answer) == "table" then answer.answer else answer)
	if picked == nil then
		error(`it takes one of: {table.concat(names, ", ")}`, 0)
	end
	finish(o, if o.page then false else picked)
	return true
end

-- The question the float `buffer` shows, and how it does; a page has keys
-- of its own.
local function shown_in(buffer: greed.Buffer): (Open?, Shown?)
	for _, o in opened do
		for _, one in o.shown do
			if o.page == nil and one.view:valid() and one.view:buffer() == buffer then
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
		draw_choices(buffer, one.first, count, one.index)
		one.view:set_cursor(buffer:line_start(one.first + one.index - 1))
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
		if o == nil or one == nil then
			return
		end
		-- From further down, in what it shows, back to the choices first: the
		-- one highlighted may be out of sight.
		if ctx.buffer:line_of(ctx.view:cursor()) == one.first + one.index - 1 then
			finish(o, one.index)
		else
			move(ctx.buffer, 0)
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
			return
		elseif opened[1] then
			show(opened[1])
			return
		end
		-- One asked in a place of its own, like an agent's chat.
		for _, need in attention.list() do
			local found = if need.asks then objects.get(need.key) else nil
			if found then
				actions.run_default(objects.target(found))
				return
			end
		end
		greed.echo("nothing waits for an answer here")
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
			local i = line - one.first + 1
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

-- Closing the last float it shows in says no, which for a page is no answer.
greed.on("view.closed", function(event: greed.ViewClosed)
	for _, o in opened do
		for i, one in o.shown do
			if one.view:id() == event.view then
				table.remove(o.shown, i)
				if #o.shown == 0 then
					finish(o, if o.page then false else refusal(o.question))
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
		if o == nil then
			return {}
		end
		local q = o.question
		return {
			title = q.title,
			why = q.why,
			warning = q.warning,
			shows = q.shows,
			questions = if o.page then o.page.parts else nil,
		}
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
