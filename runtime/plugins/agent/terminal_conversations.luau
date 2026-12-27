-- Agents running in Greed's terminals, like Claude Code from `space i C`, as
-- conversations followed and talked to from elsewhere (conversations.luau):
--
-- - its transcript, read from the session file Claude Code writes (its
--   hooks name it, hooks.luau), and read on as it grows;
-- - the question Greed holds for you (hooks.luau), as a question to answer;
-- - a message typed at its prompt, pasted and entered as you would, only
--   while it waits there (idle): never into a question or the middle of
--   its work.

local greed = require("@greed")
local core = require("@core")
local terminal = require("@terminal")
local conversations = require("./conversations")
local hooks = require("./hooks")

local M = {}

type Entry = { [string]: any }

--- What's been read of one session file: how far, the entries so far, the
--- tool calls by their id (for their results to find them), and the part
--- of a line not written yet.
export type Read = { at: number, entries: { Entry }, tools: { [string]: Entry }, partial: string }

--- Nothing read yet.
function M.fresh(): Read
	return { at = 0, entries = {}, tools = {}, partial = "" }
end

-- What Claude Code writes as a user message that you didn't type: its
-- commands' output and reminders it adds.
local function machine_said(text: string): boolean
	return string.match(text, "^%s*<command%-") ~= nil
		or string.match(text, "^%s*<local%-command") ~= nil
		or string.match(text, "^%s*<system%-reminder>") ~= nil
end

-- The text of a tool result's content: a string, or text blocks.
local function result_text(content: any): string
	if type(content) == "string" then
		return content
	end
	local parts = {}
	if type(content) == "table" then
		for _, block in content do
			if type(block) == "table" and block.type == "text" and type(block.text) == "string" then
				table.insert(parts, block.text)
			end
		end
	end
	return table.concat(parts, "\n")
end

--- Adds what one line of a Claude Code session file says to `read`.
function M.line(read: Read, line: string)
	local record = greed.json.decode(line)
	-- A helper agent's own conversation, and what Claude Code adds for its
	-- own use, aren't the conversation you had.
	if type(record) ~= "table" or record.isSidechain or record.isMeta then
		return
	end
	local message = type(record.message) == "table" and record.message or nil
	if message == nil then
		return
	end
	local content = message.content
	if record.type == "user" then
		if type(content) == "string" then
			if not machine_said(content) then
				table.insert(read.entries, { kind = "user", text = content } :: Entry)
			end
			return
		end
		if type(content) ~= "table" then
			return
		end
		for _, block in content do
			if type(block) ~= "table" then
				continue
			end
			if
				block.type == "text"
				and type(block.text) == "string"
				and not machine_said(block.text)
			then
				table.insert(read.entries, { kind = "user", text = block.text } :: Entry)
			elseif block.type == "tool_result" then
				local tool = read.tools[tostring(block.tool_use_id)]
				if tool then
					local output, cut = conversations.output(result_text(block.content))
					tool.tool.status = if block.is_error then "failed" else "completed"
					tool.tool.output = output
					tool.tool.cut = cut
				end
			end
		end
	elseif record.type == "assistant" and type(content) == "table" then
		for _, block in content do
			if type(block) ~= "table" then
				continue
			end
			if block.type == "text" and type(block.text) == "string" then
				table.insert(read.entries, { kind = "agent", text = block.text } :: Entry)
			elseif
				block.type == "thinking"
				and type(block.thinking) == "string"
				and block.thinking ~= ""
			then
				table.insert(read.entries, { kind = "thought", text = block.thinking } :: Entry)
			elseif block.type == "tool_use" then
				local input = if type(block.input) == "table" then block.input else {}
				local runs = type(input.command) == "string"
				local entry: Entry = {
					kind = "tool",
					tool = {
						title = hooks.describe(block.name, block.input),
						kind = tostring(block.name),
						command = if runs then input.command else nil,
						description = if runs and type(input.description) == "string"
							then input.description
							else nil,
						status = "in_progress",
						detail = greed.json.array({}),
						output = "",
						cut = false,
					},
				}
				table.insert(read.entries, entry)
				read.tools[tostring(block.id)] = entry
			end
		end
	end
end

--- Reads on in the session file at `path` from where `read` got to, and
--- adds what the new whole lines say. A file that got shorter is read
--- again from its start.
function M.read_on(read: Read, path: string): Read
	local info = greed.fs.stat(path)
	if info == nil then
		return read
	end
	if info.size < read.at then
		read = M.fresh()
	end
	if info.size == read.at then
		return read
	end
	local text = greed.fs.read(path, nil, read.at)
	if text == nil then
		return read
	end
	read.at += #text
	local lines, partial = core.text.whole_lines(read.partial .. text)
	for _, line in lines do
		M.line(read, line)
	end
	read.partial = partial
	return read
end

-- What's been read of each session file, by its path.
local reads: { [string]: Read } = {}

-- The terminal `id` names (`terminal:12`) when an agent runs in it.
local function term_of(id: string): terminal.Term?
	local found = core.objects.get(id)
	local term: terminal.Term? = found and found.value
	return if term and term.agent then term else nil
end

-- The options of the question `held`, as hooks.luau answers them.
local function options_of(held: hooks.Held): { { id: string, name: string, kind: string } }
	local options = { { id = "allow", name = "Allow once", kind = "allow_once" } }
	if held.suggestions ~= nil then
		table.insert(options, { id = "allow-always", name = "Allow always", kind = "allow_always" })
	end
	table.insert(options, { id = "reject", name = "Reject", kind = "reject_once" })
	return options
end

--- The terminal `id` names as a conversation, when an agent runs in it.
function M.conversation(id: string): conversations.Conversation?
	local term = term_of(id)
	if term == nil then
		return nil
	end
	local buffer = term.buffer:id()
	-- Every entry it has now.
	local function all(): { Entry }
		local out: { Entry } = {}
		local path = hooks.transcript(buffer)
		if path then
			local read = M.read_on(reads[path] or M.fresh(), path)
			reads[path] = read
			table.move(read.entries, 1, #read.entries, 1, out)
		else
			table.insert(
				out,
				{
					kind = "note",
					text = "Its transcript shows once its hooks say where it keeps it, after its next step.",
				} :: Entry
			)
		end
		local held = hooks.held(buffer)
		if held then
			table.insert(
				out,
				{
					kind = "permission",
					permission = {
						id = held.id,
						title = if held.command
							then `{held.tool} runs a command`
							else string.match(held.title, "^[^\n]*"),
						command = held.command,
						preview = held.preview,
						always = held.always,
						kind = "execute",
						options = greed.json.array(options_of(held)),
					},
				} :: Entry
			)
		elseif term.agent and term.agent.state == "waiting" then
			table.insert(
				out,
				{ kind = "note", text = "It asks something in its terminal." } :: Entry
			)
		end
		return out
	end
	return {
		count = function()
			return #all()
		end,
		entries = function(from: number?, to: number?)
			local entries = all()
			return table.move(entries, from or 1, to or #entries, 1, {})
		end,
		about = function()
			local agent = term.agent
			return {
				id = id,
				name = term.command,
				agent = if agent then agent.name else nil,
				status = if agent then agent.state else "idle",
			}
		end,
		send = function(text: string)
			local agent = term.agent
			if agent == nil or agent.state ~= "idle" then
				return "it isn't waiting at its prompt; send it once it is"
			end
			if term.terminal:exit_code() ~= nil then
				return "it ended"
			end
			term.terminal:paste(text)
			term.terminal:key("enter")
			return nil
		end,
		answer = function(given: conversations.Answer)
			local held = hooks.held(buffer)
			if held == nil or held.id ~= given.question then
				return "that question isn't open any more"
			end
			return if hooks.answer(buffer, given.option, given.note)
				then nil
				else "it doesn't offer that answer"
		end,
	}
end

conversations.provide("terminal", M.conversation)

-- A session file that grew: whoever follows its terminal looks again.
greed.on("file.changed", function(event: greed.FileChanged)
	for _, term in terminal.agents() do
		local buffer = term.buffer:id()
		if hooks.transcript(buffer) == event.path then
			conversations.changed(`terminal:{buffer}`)
		end
	end
end)

return M
