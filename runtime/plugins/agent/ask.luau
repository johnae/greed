-- Questions from agents: the `ask` tool shows them as a Markdown page in a
-- float, you answer (pick a choice, type after "Answer:"), and Send gives
-- the answers back to the agent.
--
-- Agents send questions as data, never as Markdown: Greed writes the page,
-- each of the agent's words on a line of its own with anything that could
-- start Markdown's syntax escaped, so a question can't bring a button, a
-- code block or a choice of its own. Only you can send the answers.

local greed = require("@greed")
local core = require("@core")
local markdown = require("@markdown")
local registry = require("./registry")

local M = {}

--- A question: its `id` (the key of its answer), the question, and
--- `choices` to pick one of, if any; an answer can be typed in too.
export type Question = core.QuestionPart

-- Questions that are open, the page they're on once it has shown, and what
-- waits for the answers.
type Asking = { questions: { Question }, buffer: greed.Buffer?, asked: core.AskedPage? }

local asking: { Asking } = {}

-- `text` on one line, with what could start Markdown's syntax at its
-- beginning escaped, so it reads as the words it is.
local function plain(text: string): string
	local line = string.gsub(string.gsub(text, "[\r\n]+", " "), "^%s+", "")
	if
		string.match(line, "^[-*+#>`~|]")
		or string.match(line, "^%d+[.)]")
		or string.match(line, "^Answer:")
	then
		line = "\\" .. line
	end
	return line
end

-- How to answer, under the title.
local HINT = "up and down go between choices, enter picks one and goes on; type your answer "
	.. "after Answer:; ctrl-s sends, or enter at the end"

-- The page for `questions`.
local function page(title: string, questions: { Question }): string
	local lines = { `# {plain(title)}`, "", HINT, "" }
	for n, q in questions do
		table.insert(lines, `### {n}. {plain(q.question)}`)
		table.insert(lines, "")
		if q.choices and #q.choices > 0 then
			for _, choice in q.choices do
				table.insert(lines, `- ( ) {plain(choice)}`)
			end
		end
		-- Words of your own, for a question without choices or none that fits.
		table.insert(lines, "Answer: ")
		table.insert(lines, "")
	end
	table.insert(lines, "When you're done:")
	return table.concat(lines, "\n")
end

-- The answers on `buffer`'s page, by question id: the choice picked, the
-- words after "Answer:", or both as "choice: words"; nil for none.
local function answers(buffer: greed.Buffer, questions: { Question }): { [string]: string }
	local picked: { [number]: string } = {}
	for _, group in markdown.choices.list(buffer) do
		for _, option in group.options do
			if option.picked then
				picked[group.line] = option.text
			end
		end
	end
	local out: { [string]: string } = {}
	local n = 0
	for line = 0, buffer:line_count() - 1 do
		local text = buffer:line_text(line)
		local number = string.match(text, "^### (%d+)%. ")
		if number then
			n = tonumber(number) :: number
		end
		local q = questions[n]
		if q then
			local typed = string.match(text, "^Answer:%s*(.-)%s*$")
			if typed and typed ~= "" then
				-- After the question's choices, so with the one picked if any.
				out[q.id] = if out[q.id] then `{out[q.id]}: {typed}` else typed
			elseif picked[line] then
				out[q.id] = picked[line]
			end
		end
	end
	return out
end

-- The question being asked in `buffer`, if any.
local function asked_in(buffer: greed.Buffer): Asking?
	for _, a in asking do
		if a.buffer == buffer then
			return a
		end
	end
	return nil
end

-- The line after `line` where the next question is answered: its first
-- choice or its Answer: line, or the last line, where Send is.
local function next_answer(buffer: greed.Buffer, line: number): number
	local last = buffer:line_count() - 1
	local past_question = false
	for n = line + 1, last do
		local text = buffer:line_text(n)
		if string.match(text, "^### %d+%. ") then
			past_question = true
		elseif
			past_question and (string.match(text, "^Answer:") or markdown.choices.at(buffer, n))
		then
			return n
		end
	end
	return last
end

-- The mode to answer in on `line`: typing after Answer:, else the style's own.
local function mode_at(buffer: greed.Buffer, line: number): string
	return if string.match(buffer:line_text(line), "^Answer:")
		then core.style.typing_mode()
		else core.style.home()
end

-- The page's buffer for `questions`, with Send and Cancel after its last
-- line, which only you can press.
local function made(title: string, questions: { Question }): greed.Buffer
	local buffer = greed.create_buffer("file", page(title, questions), { language = "markdown" })
	local last = buffer:line_start(buffer:line_count() - 1)
	local function button(text: string, action: string): greed.Mark
		return {
			from = last,
			to = last,
			style = "ui.button",
			text = text,
			eol = true,
			action = action,
		}
	end
	buffer:decorate("ask", { button("Send", "ask-send"), button("Cancel", "ask-cancel") })
	core.keys.hold(buffer, { enter = "ask-enter", ["ctrl-s"] = "ask-send" })
	return buffer
end

-- Shows a page in a float.
local function float(buffer: greed.Buffer): greed.View
	-- As big as the questions, with room for the buttons and to type an
	-- answer; a float bigger than the screen is drawn to fit it.
	local widest = 0
	for line = 0, buffer:line_count() - 1 do
		widest = math.max(widest, core.text.width(buffer:line_text(line)))
	end
	-- On the first question's answer, so enter or typing answers it.
	local start = next_answer(buffer, 0)
	local view = core.keys.float_in(mode_at(buffer, start), function()
		return greed.float(buffer, {
			title = "Questions",
			width = math.max(widest + 24, 50),
			height = buffer:line_count() + 3,
		})
	end)
	view:set_cursor(buffer:line_end(start))
	return view
end

--- Asks `questions` on a page and waits until you send or cancel it, there
--- or from anywhere (core.questions). Returns the answers by id and whether
--- you cancelled. With `until_gone`, the page also goes, as if cancelled,
--- once that says so: the questions are being asked somewhere else instead.
function M.ask(
	title: string,
	questions: { Question },
	until_gone: (() -> boolean)?
): ({ [string]: string }, boolean)
	if registry.taken_back() or (until_gone and until_gone()) then
		return {}, true
	end
	-- Known before it's opened, as it may show at once.
	local open: Asking = { questions = questions }
	table.insert(asking, open)
	local asked = core.questions.open_page({
		title = title,
		parts = questions,
		show = function(): greed.View
			-- The same page in every window, with what's on it so far.
			local had = open.buffer
			local buffer = if had and had:valid() then had else made(title, questions)
			open.buffer = buffer
			return float(buffer)
		end,
	})
	open.asked = asked
	if until_gone then
		greed.spawn(function()
			while table.find(asking, open) do
				if until_gone() then
					asked.withdraw()
					return
				end
				greed.sleep(500)
			end
		end)
	end
	local given = core.questions.wait_for_agent(
		asked,
		if #questions == 1 then "a question to answer" else "questions to answer"
	)
	table.remove(asking, table.find(asking, open))
	return given or {}, given == nil
end

greed.command({
	name = "ask-enter",
	doc = "On a page of questions: pick the choice under the cursor and go on to the next question, start typing an answer, or go on; on the last line, send",
	run = function(ctx)
		local buffer, view = ctx.buffer, ctx.view
		if asked_in(buffer) == nil then
			return
		end
		local line = buffer:line_of(view:cursor())
		if line == buffer:line_count() - 1 then
			-- Where Send is; Cancel is a click, or closing the page.
			greed.run("ask-send")
			return
		end
		if string.match(buffer:line_text(line), "^Answer:") and not core.style.is_typing() then
			-- Typing after what's there.
			view:set_cursor(buffer:line_end(line))
			greed.mode.set(core.style.typing_mode())
			return
		end
		if markdown.choices.at(buffer, line) then
			markdown.choices.pick(buffer, line)
		end
		local after = next_answer(buffer, line)
		view:set_cursor(buffer:line_end(after))
		greed.mode.set(mode_at(buffer, after))
	end,
})

greed.command({
	name = "ask-send",
	doc = "Send your answers to the agent that asked these questions",
	run = function(ctx)
		local a = asked_in(ctx.buffer)
		if a == nil then
			greed.echo("there are no questions here")
			return
		end
		if a.asked then
			a.asked.answer(answers(ctx.buffer, a.questions))
		end
	end,
})

greed.command({
	name = "ask-cancel",
	doc = "Answer none of these questions, telling the agent you didn't",
	run = function(ctx)
		local a = asked_in(ctx.buffer)
		if a and a.asked then
			a.asked.withdraw()
		end
	end,
})

registry.tool({
	name = "ask",
	description = "Ask the user questions and wait for their answers. Each question has an id "
		.. "(the key of its answer), the question, and choices to pick one of if it has any; the "
		.. 'user can type words of their own too, which come back alone or as "choice: words". '
		.. "Greed shows them as a page; the user answers and sends it, or "
		.. "cancels. Returns the answers by id and whether they cancelled. Ask only what you "
		.. "can't settle yourself: pick names and sensible defaults on your own and say what "
		.. "you picked.",
	input = registry.schema.object({
		title = { type = "string" },
		questions = {
			type = "array",
			items = registry.schema.object({
				id = { type = "string" },
				question = { type = "string" },
				choices = { type = "array", items = { type = "string" } },
			}, { "id", "question" }),
		},
	}, { "questions" }),
	run = function(args)
		local questions: { Question } = {}
		for _, q in args.questions or {} do
			if type(q) == "table" and type(q.id) == "string" and type(q.question) == "string" then
				table.insert(questions, { id = q.id, question = q.question, choices = q.choices })
			end
		end
		if #questions == 0 then
			error("ask needs at least one question with an id and the question", 0)
		end
		local answered, cancelled = M.ask(args.title or "Questions from the agent", questions)
		return { answers = answered, cancelled = cancelled }
	end,
})

registry.tool({
	name = "ask_answer",
	shell_only = true,
	description = "Answer a question that waits for you, as the status lists it, from another "
		.. "session or machine: `answers` by question id. For you only: `greed ctl --session NAME "
		.. 'ask_answer id=question:3f9a answers=\'{"name": "rope"}\'`',
	input = registry.schema.object({
		id = { type = "string", description = "The question's id, like question:3f9a" },
		answers = { type = "object", description = "The answers, by question id" },
	}, { "id", "answers" }),
	run = function(args, caller)
		-- An answer can let a program use your keys: no agent gives one, not
		-- even when you let it run this.
		if not registry.from_shell(caller) then
			error("only you answer this question", 0)
		end
		local given: { [string]: any } = if type(args.answers) == "table"
			then args.answers :: any
			else {}
		if not core.questions.answer(tostring(args.id), given) then
			error(`no question {args.id} waits now`, 0)
		end
		return "sent"
	end,
})

-- What `greed ctl` does as you; `call` answers agents and runs actions too
-- (`agent/answer`, `object/run`).
local AS_YOU = { "act", "ask_answer", "agent_permission", "call" }

-- `greed ctl` acts as you, so an agent running it in a shell to answer
-- another agent, or to run an action for you, asks you every time.
for _, program in { "greed", "$GREED_BIN" } do
	core.risk.rule(program, function(words: { string }): string?
		local ctl = table.find(words, "ctl")
		if ctl == nil then
			return nil
		end
		for i = ctl + 1, #words do
			if table.find(AS_YOU, words[i]) then
				return "acts as you in Greed: answers an agent or runs an action"
			end
		end
		return nil
	end)
end

return M
