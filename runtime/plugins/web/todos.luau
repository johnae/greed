-- Todos and reminders on the page: the open todos in your notes, as the
-- hub session sees them (yours, and its project's), added, ticked and
-- reminded from the phone through the notes plugin.

local greed = require("@greed")
local notes = require("@notes")

local M = {}

--- A todo as the page shows it. `note`, `line` (0-based) and `text` name it
--- when the page changes it, so a line that changed since isn't touched.
export type Todo = {
	note: string,
	line: number,
	text: string,
	plain: string,
	due: string?,
	reminds: { string },
}

--- The open todos, soonest due first.
function M.list(): { Todo }
	local out: { Todo } = {}
	for _, todo in notes.todos.list() do
		table.insert(out, {
			note = todo.note,
			line = todo.line,
			text = todo.text,
			plain = notes.todos.plain(todo.text),
			due = todo.due,
			reminds = greed.json.array(todo.reminds),
		})
	end
	return out
end

--- What the page is sent about todos: the open ones, and the note new ones
--- go to.
function M.message(): { [string]: any }
	return { type = "todos", todos = greed.json.array(M.list()), inbox = notes.todos.inbox() }
end

-- `value` as text, if it's text that says something.
local function said(value: any): string?
	return if type(value) == "string" and string.match(value, "%S") then value else nil
end

--- Adds a todo as `message` says: its `text`, and maybe `due`
--- ("2026-10-20") and `remind` ("2026-10-20 18:00"). Nil once added, else
--- why not.
function M.add(message: { [string]: any }): string?
	local text = said(message.text)
	if text == nil then
		return "a todo needs some text"
	end
	-- One line, as a todo is.
	text = string.gsub(text, "%s*\n%s*", " ")
	local ok, err = pcall(function()
		local due = notes.todos.checked_date(said(message.due))
		local remind = said(message.remind)
		notes.todos.add(text, nil, due, if remind then notes.todos.checked_reminds(remind) else nil)
	end)
	return if ok then nil else tostring(err)
end

--- Changes the todo `message` names (its `note`, `line` and `text`, as
--- `M.list` gave them): ticks it with `done`, sets `due` or adds `remind`.
--- Nil once changed, else why not.
function M.change(message: { [string]: any }): string?
	local note, line, text = said(message.note), message.line, message.text
	if note == nil or type(line) ~= "number" or type(text) ~= "string" then
		return "that isn't a todo"
	end
	local ok, err = pcall(function()
		local _, now = notes.todos.parse(notes.todos.line(note, line))
		if now ~= text then
			error("that todo changed since; look again", 0)
		end
		local change: { [string]: any } = {}
		if message.done == true then
			change.done = true
		end
		if type(message.due) == "string" then
			change.due = message.due
		end
		local remind = said(message.remind)
		if remind then
			local reminds = notes.todos.reminds(text)
			table.insert(reminds, remind)
			change.remind = reminds
		end
		notes.todos.update(note, line, change)
	end)
	return if ok then nil else tostring(err)
end

--- The reminders that went off between `since` and `now` (seconds), by
--- their keys.
function M.reminded(since: number, now: number): { [string]: boolean }
	local out: { [string]: boolean } = {}
	for _, reminder in notes.reminders.scan() do
		if reminder.at > since and reminder.at <= now then
			out[`remind\n{reminder.key}`] = true
		end
	end
	return out
end

return M
