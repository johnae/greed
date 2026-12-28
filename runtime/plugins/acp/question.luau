-- The question an agent waits on, as a row of choices at the top of the
-- transcript's box, answered from there in any mode:
--
--   ╭─ Claude · Plan ───────────────── alt-enter sends · ctrl-c stops ─╮
--   │ Allow Run cargo test?  [y] Allow once  [a] Allow always  [n] Reject │
--   │ now add a test                                                   │
--
-- Enter picks the highlighted choice, tab and the arrows move it, and a
-- choice's letter picks it, but "allow always" by key takes a second press
-- of it or enter, so one stray key never grants that. Esc rejects, and
-- what you wrote in the box since the question came goes with the
-- rejection as what to do instead (alt-enter does the same); what was
-- there before stays for later. While you're typing with something in the
-- box already, letters, enter and the arrows go to your message and no
-- choice is highlighted, so it never answers by accident; tab highlights
-- one for enter to pick, until you type on. Answers other than a rejection leave what's in the box as it
-- was. No key answers until you've paused (`answer-pause`), counted from
-- when the question came or the box last changed.
--
-- The keys are bound for the transcript buffer alone (`buffer:set_keys`)
-- and only while the row shows, so every style's keys work as always
-- otherwise.

local greed = require("@greed")
local core = require("@core")
local agent = require("@agent")
local session = require("./session")

type Session = session.Session
type Permission = session.Permission
type Option = { id: string, name: string, kind: string }

local M = {}

-- The keys for each kind of answer.
local KEYS: { [string]: string } =
	{ allow_once = "y", allow_always = "a", reject_once = "n", reject_always = "N" }

--- The key that picks each of `permission`'s options: its kind's letter,
--- or its number when the letter is taken or it has none.
local function keys_of(permission: Permission): { string }
	local keys: { string } = {}
	local used: { [string]: boolean } = {}
	for i, option in permission.options do
		local key = KEYS[option.kind] or tostring(i)
		if used[key] then
			key = tostring(i)
		end
		used[key] = true
		keys[i] = key
	end
	return keys
end

-- Per session: the question shown, its highlighted option, whether you
-- answered it, which hides the row before the agent hears, whether keys
-- answer it yet, what the box held when last looked at, whether you've
-- highlighted a choice (tab) since it changed, whether the row was last
-- drawn with a highlight, what the box held when the question came, and
-- the "allow always" choice pressed once, waiting for a second press.
type State = {
	permission: Permission,
	index: number,
	answered: boolean,
	ready: boolean,
	draft: string?,
	chosen: boolean,
	lit: boolean,
	before: string?,
	arming: number?,
}
local states: { [number]: State } = {}

-- Each transcript buffer's session, as last drawn.
local sessions: { [number]: Session } = {}

-- Redraws a transcript; transcript.luau sets it.
local redraw: (buffer: greed.Buffer, s: Session) -> () = function() end

--- Sets what redraws a transcript when the row changes.
function M.on_redraw(call: (buffer: greed.Buffer, s: Session) -> ())
	redraw = call
end

-- What's written in a transcript's box, and what empties it; transcript.luau
-- sets them.
local box = {
	text = function(_: greed.Buffer): string
		return ""
	end,
	clear = function(_: greed.Buffer) end,
}

--- Sets what reads and empties a transcript's box, for a rejection to take
--- what you wrote along.
function M.on_box(text: (buffer: greed.Buffer) -> string, clear: (buffer: greed.Buffer) -> ())
	box.text, box.clear = text, clear
end

-- The transcript buffers showing `s`.
local function buffers_of(s: Session): { greed.Buffer }
	local found = {}
	for id, shown in sessions do
		local buffer = greed.buffer(id)
		if shown == s and buffer and buffer:valid() then
			table.insert(found, buffer)
		end
	end
	return found
end

-- Has keys answer `state`, the question of `s`, once you've paused.
local function settle(s: Session, state: State)
	state.ready = core.keys.pause() <= 0
	if state.ready then
		return
	end
	greed.spawn(function()
		core.keys.wait_for_pause()
		state.ready = true
		if states[s.id] ~= state or state.answered then
			return
		end
		for _, buffer in buffers_of(s) do
			redraw(buffer, s)
		end
	end)
end

-- The state for `s`'s first pending question, fresh when that question is
-- new; nil when there's none.
local function state_of(s: Session): State?
	local permission = session.pending(s)[1]
	if permission == nil then
		states[s.id] = nil
		return nil
	end
	local state = states[s.id]
	if state == nil or state.permission ~= permission then
		local new: State = {
			permission = permission,
			index = 1,
			answered = false,
			ready = false,
			chosen = false,
			lit = false,
		}
		state = new
		states[s.id] = new
		for _, buffer in buffers_of(s) do
			new.before = box.text(buffer)
		end
		settle(s, new)
	end
	return state
end

-- Whether `draft` in the box was written since `state`'s question came, so
-- it's about that question rather than left over from before.
local function fresh(state: State, draft: string): boolean
	return string.match(draft, "%S") ~= nil and draft ~= state.before
end

-- The state for the row shown in `buffer`, if one is.
local function shown_in(buffer: greed.Buffer): (Session?, State?)
	local s = sessions[buffer:id()]
	local state = if s then state_of(s) else nil
	if s and state and not state.answered then
		return s, state
	end
	return nil, nil
end

-- Whether letters answer now: not while you're typing with something in
-- the box.
local function letters_answer(draft: string): boolean
	return not core.style.is_typing() or string.match(draft, "^%s*$") ~= nil
end

-- Whether a choice is highlighted, for enter to pick, with `draft` in the
-- box.
local function is_lit(state: State, draft: string): boolean
	return state.ready and (state.chosen or letters_answer(draft))
end

--- The row for `s` in `buffer`, at most `cells` wide where the title can
--- give way, and its marks from the row's start: each choice a button
--- drawn over its own text, the highlighted one picked out. Nil when no
--- question shows.
function M.row(buffer: greed.Buffer, s: Session, cells: number): (string?, { greed.Mark })
	sessions[buffer:id()] = s
	local state = state_of(s)
	if state == nil or state.answered then
		return nil, {}
	end
	local draft = box.text(buffer)
	if state.before == nil then
		state.before = draft
	end
	state.lit = is_lit(state, draft)
	local permission = state.permission
	local keys = keys_of(permission)
	local choices = ""
	for i, option in permission.options do
		choices ..= `  [{keys[i]}] {option.name}`
	end
	local text = session.wording(permission, cells - 4 - core.text.width(choices))
	local marks: { greed.Mark } = { { from = 0, to = #text, style = "agent.working" } }
	for i, option in permission.options do
		local choice = `[{keys[i]}] {option.name}`
		if state.arming == i then
			choice ..= `: {keys[i]} or enter again`
		end
		text ..= "  "
		local button: greed.Mark = {
			from = #text,
			to = #text + #choice,
			style = if state.lit and i == state.index then "ui.menu.selected" else "agent.hint",
			text = choice,
			conceal = true,
			reveal = "never",
			action = "agent-choice-click",
			data = i,
		}
		table.insert(marks, button)
		text ..= choice
	end
	return text, marks
end

--- The row's keys for `buffer`, whose box holds `draft`, while it shows,
--- for the transcript to bind (`buffer:set_keys`); nil when it doesn't.
function M.keys(buffer: greed.Buffer, draft: string): { [string]: string }?
	local s, state = shown_in(buffer)
	if s == nil or state == nil then
		return nil
	end
	-- Typing starts the pause again, and drops the highlight.
	if state.draft ~= nil and state.draft ~= draft then
		state.chosen = false
		state.arming = nil
		if state.ready then
			settle(s, state)
		end
	end
	state.draft = draft
	local lit = is_lit(state, draft)
	if state.lit ~= lit then
		state.lit = lit
		-- After the draw this may be part of.
		greed.spawn(function()
			if buffer:valid() then
				redraw(buffer, s)
			end
		end)
	end
	if not state.ready and core.style.is_typing() then
		return {}
	end
	local keys: { [string]: string } = {
		tab = "agent-choice-next",
		["shift-tab"] = "agent-choice-prev",
		esc = "agent-choice-reject",
	}
	if lit or not state.ready then
		keys.enter = "agent-choice-pick"
		keys.right = "agent-choice-next"
		keys.left = "agent-choice-prev"
	end
	if letters_answer(draft) then
		for _, key in keys_of(state.permission) do
			keys[key] = "agent-choice-key"
		end
	end
	if not state.ready then
		for key in keys do
			keys[key] = "key-held"
		end
	end
	return keys
end

--- What the box's bottom line says works for the question `s` waits on.
function M.hint(s: Session, draft: string): string
	local state = state_of(s)
	if state == nil or state.answered then
		-- What it waits for is somewhere else, like code on a page.
		local elsewhere = session.waits_on(s)
		return if elsewhere then core.text.clip(elsewhere.what, 50) else ""
	end
	if not state.ready then
		return "pause to answer"
	elseif state.arming then
		local key = keys_of(state.permission)[state.arming]
		return `{key} or enter again allows always · esc takes it back`
	end
	local keys = `{table.concat(keys_of(state.permission), "/")} or enter answers`
	-- In insert mode the first esc leaves it.
	local style = core.style
	local esc = if style.is_typing() and style.typing_mode() ~= style.home()
		then "esc esc"
		else "esc"
	if not fresh(state, draft) then
		local answers = if letters_answer(draft) then keys else "tab to answer"
		return `{answers} · {esc} rejects`
	end
	-- Short, so the narrow box has room for what esc does with your message.
	local answers = if letters_answer(draft)
		then keys
		elseif state.chosen then "enter answers"
		else "tab to answer"
	return `{answers} · {esc} rejects with your message`
end

-- The option of `permission` that rejects: "reject once" if it has one.
local function reject_of(permission: Permission): Option?
	local found: Option? = nil
	for _, option in permission.options do
		if option.kind == "reject_once" then
			return option
		elseif found == nil and string.match(option.kind or "", "^reject") then
			found = option
		end
	end
	return found
end

-- Answers the question `state` holds with `option`, or as cancelled
-- without one, in `buffer`.
local function answer(buffer: greed.Buffer, state: State, option: Option?)
	-- A cursor on the row (a click puts it there) goes to the end of the
	-- box, so typing after the row goes doesn't land in the transcript.
	local first = buffer:decorations("acp-choices")[1]
	if first then
		local line = buffer:line_of(first.from)
		local from, to = buffer:line_start(line), buffer:line_end(line)
		for _, view in buffer:views() do
			local cursor = view:cursor()
			if cursor >= from and cursor <= to then
				view:set_cursor(buffer:len())
			end
		end
	end
	-- At once, so a key pressed before the agent hears doesn't answer again.
	state.answered = true
	buffer:set_keys(nil)
	state.permission.answer:send(option and option.id)
end

-- Answers with option `index` of the row in `buffer`. "Allow always" picked
-- by key only highlights itself the first time, unless `confirmed`.
local function pick(buffer: greed.Buffer, index: number, confirmed: boolean?)
	-- Only you answer: not an agent's tool call or a plugin's code running
	-- the command, which can't type as you (`commands`).
	if not greed.plugin.started_within("commands") then
		error("only you answer an agent's question", 0)
	end
	local s, state = shown_in(buffer)
	local option: Option? = state and state.permission.options[index]
	if s == nil or state == nil or option == nil then
		return
	elseif option.kind == "allow_always" and not confirmed and state.arming ~= index then
		state.arming, state.index, state.chosen = index, index, true
		redraw(buffer, s)
		return
	end
	answer(buffer, state, option)
end

--- Rejects the question `s` waits on, from its transcript `buffer`, with
--- `note`, what you wrote, as what to do instead (`session.ask` passes it
--- on), when you wrote it since the question came. Returns whether there
--- was a question.
function M.reject(buffer: greed.Buffer, s: Session, note: string?): boolean
	local state = state_of(s)
	if state == nil or state.answered then
		return false
	end
	if note and fresh(state, note) then
		state.permission.note = core.text.trim(note)
	end
	answer(buffer, state, reject_of(state.permission))
	return true
end

--- Answers the question `s` waits on with its option `id`, from elsewhere
--- (a chat room on your phone), as picking it in the row does; a rejection
--- takes `note` along as what to do instead. `question` is the id of the
--- one you saw. False when it waits on no question with that option, or on
--- another one.
function M.choose(s: Session, id: string, note: string?, question: string?): boolean
	local state = state_of(s)
	if state == nil or state.answered then
		return false
	elseif question and state.permission.id ~= question then
		return false
	end
	local chosen: Option? = nil
	for _, option in state.permission.options do
		if option.id == id then
			chosen = option
			break
		end
	end
	if chosen == nil then
		return false
	end
	if note and string.match(note, "%S") and string.match(chosen.kind or "", "^reject") then
		state.permission.note = core.text.trim(note)
	end
	state.answered = true
	for buffer_id, shown in sessions do
		local buffer = greed.buffer(buffer_id)
		if shown == s and buffer and buffer:valid() then
			buffer:set_keys(nil)
			redraw(buffer, s)
		end
	end
	state.permission.answer:send(id)
	return true
end

--- Rejects the question `s` waits on, from elsewhere, with `note` as what
--- to do instead. Returns whether there was a question.
function M.refuse(s: Session, note: string?): boolean
	local state = state_of(s)
	local option = if state and not state.answered then reject_of(state.permission) else nil
	return option ~= nil and M.choose(s, option.id, note)
end

--- Answers a question of `s` as a phone or a script says to (`agent/answer`).
--- Returns why it can't: only the first question open is answered, as in the
--- editor, and only you allow a `firm` one, saying so twice.
function M.answer_from(s: Session, given: agent.Answer): string?
	local gone = "that question isn't open any more"
	local state = state_of(s)
	if state == nil or state.answered then
		return gone
	end
	if state.permission.id ~= given.question then
		for _, permission in session.pending(s) do
			if permission.id == given.question then
				return "it asked something else before that: answer that first"
			end
		end
		return gone
	end
	if state.permission.firm and not given.confirmed then
		for _, option in state.permission.options do
			if option.id == given.option and not string.match(option.kind or "", "^reject") then
				return "only you can allow this: confirm it"
			end
		end
	end
	return if M.choose(s, given.option, given.note) then nil else "it doesn't offer that answer"
end

--- Whether `draft`, in a transcript's box, was written since the question
--- `s` waits on came: sending it then rejects the question with it, while
--- a message written before waits its turn.
function M.written_since(s: Session, draft: string): boolean
	local state = state_of(s)
	return state ~= nil and not state.answered and fresh(state, draft)
end

--- Whether `s` waits on a question that isn't answered yet.
function M.waits(s: Session): boolean
	local state = state_of(s)
	return state ~= nil and not state.answered
end

-- The state for the row shown in `buffer` when its keys answer. Checked as
-- a key's command runs too: the question may have changed since the keys
-- were bound.
local function answerable(buffer: greed.Buffer): State?
	local _, state = shown_in(buffer)
	return if state and state.ready then state else nil
end

-- Moves the highlight of the row in `buffer` by `by`, or shows it where it
-- was when there's none, and redraws the row.
local function move(buffer: greed.Buffer, by: number)
	local s, state = shown_in(buffer)
	if s and state and state.ready then
		state.arming = nil
		if is_lit(state, box.text(buffer)) then
			local count = #state.permission.options
			state.index = (state.index - 1 + by) % count + 1
		else
			state.chosen = true
		end
		redraw(buffer, s)
	end
end

greed.command({
	name = "agent-choice-pick",
	doc = "Answer the agent's question with the highlighted choice",
	run = function(ctx)
		local state = answerable(ctx.buffer)
		if state and is_lit(state, box.text(ctx.buffer)) then
			pick(ctx.buffer, state.index)
		end
	end,
})

greed.command({
	name = "agent-choice-key",
	doc = "Answer the agent's question with the choice of the key pressed",
	run = function(ctx)
		local state = answerable(ctx.buffer)
		local index = state and table.find(keys_of(state.permission), ctx.char or ctx.keys or "")
		if index then
			pick(ctx.buffer, index)
		end
	end,
})

greed.command({
	name = "agent-choice-next",
	doc = "Highlight the next choice of the agent's question",
	run = function(ctx)
		move(ctx.buffer, 1)
	end,
})

greed.command({
	name = "agent-choice-prev",
	doc = "Highlight the previous choice of the agent's question",
	run = function(ctx)
		move(ctx.buffer, -1)
	end,
})

greed.command({
	name = "agent-choice-reject",
	doc = "Reject the agent's question; what you wrote since it came goes with it, as what to do instead",
	run = function(ctx)
		local s, state = shown_in(ctx.buffer)
		-- Typing in a style with modes, esc leaves insert mode as always;
		-- the next esc rejects.
		local style = core.style
		if s and state and state.arming then
			state.arming = nil
			redraw(ctx.buffer, s)
		elseif s and style.is_typing() and style.typing_mode() ~= style.home() then
			greed.mode.set(style.home())
		elseif s and state then
			local draft = box.text(ctx.buffer)
			local with = fresh(state, draft)
			M.reject(ctx.buffer, s, draft)
			if with then
				box.clear(ctx.buffer)
			end
		end
	end,
})

-- The row's choices are buttons: clicking one puts the cursor on it and
-- runs this.
greed.command({
	name = "agent-choice-click",
	doc = "Answer the agent's question with the choice under the cursor",
	run = function(ctx)
		local cursor = ctx.view:cursor()
		for _, mark in ctx.buffer:decorations("acp-choices") do
			if mark.from <= cursor and cursor < mark.to and mark.data then
				pick(ctx.buffer, mark.data :: number, true)
				return
			end
		end
	end,
})

greed.on("buffer.closed", function(event: greed.BufferClosed)
	sessions[event.id] = nil
end)

return M
