-- What a room shows of an agent session, worked out from its transcript
-- alone: each turn starts with your message, has a line that says how it
-- goes, its tool calls and what the agent said on the way in a thread
-- under your message, and ends with the agent's answer. Questions go in
-- the room itself, to answer with a reaction. init.luau posts these and
-- changes them as they change.

local greed = require("@greed")
local core = require("@core")
local acp = require("@acp")

type Session = acp.Session

local M = {}

--- A message the room should have. `key` names it across syncs (an entry
--- of the transcript, or a turn's status line); `turn` is the key of the
--- message its thread hangs off, nil for one in the room itself; `notice`
--- marks it a program's, which doesn't notify you.
export type Post = { key: any, turn: any?, text: string, notice: boolean }

--- How much of a tool's output a failed call shows, in lines.
M.OUTPUT = 12

--- How much of what the agent writes the status line shows as it comes.
M.TAIL = 400

--- How often the status line's time goes up while a turn runs, in
--- milliseconds.
M.STEP = 30000

-- The longest a message gets, in bytes.
local LONGEST = 12000

--- The most of a question's preview its message shows, in bytes.
M.PREVIEW = 8000

local function clip(text: string): string
	if #text <= LONGEST then
		return text
	end
	return string.sub(text, 1, LONGEST) .. "\n\n…"
end

local fenced = core.text.fenced

-- `text` on one line of at most `most` characters, with Markdown's marks
-- escaped, so a command's `~/a ~/b` doesn't come out struck through.
local function literal(text: string, most: number): string
	return core.text.literal(core.text.clip(string.match(text, "^[^\n]*") or text, most))
end

local ICONS = { completed = "✓", failed = "✗" }

--- A tool call as a message.
function M.tool(tool: acp.Tool): string
	local lines = { `{ICONS[tool.status or ""] or "⏳"} **{literal(tool.title, 200)}**` }
	if tool.command and tool.command ~= tool.title then
		table.insert(lines, fenced(tool.command))
	end
	for _, line in tool.detail do
		table.insert(lines, line)
	end
	if tool.status == "failed" and #tool.output > 0 then
		local from = math.max(1, #tool.output - M.OUTPUT + 1)
		table.insert(lines, fenced(table.concat(tool.output, "\n", from)))
	end
	return clip(table.concat(lines, "\n"))
end

--- The reactions that answer a question, by option kind.
M.REACTIONS = { allow_once = "👍", allow_always = "🚀", reject_once = "👎" }

--- A question the agent asks, as a message: what it is, and how to answer;
--- once answered, what you chose.
function M.question(entry: any): string
	local permission = entry.permission
	if entry.chosen then
		local name, no = entry.chosen, entry.chosen == "cancelled"
		for _, option in permission.options do
			if option.id == entry.chosen or option.name == entry.chosen then
				name = option.name
				no = string.sub(option.kind or "", 1, 6) == "reject"
			end
		end
		return `{if no then "✗" else "✓"} **{literal(permission.title, 200)}** - {name}`
	end
	-- Room for the whole of a memory to keep.
	local visible = core.text.visible
	local lines = { `❓ **{literal(visible(permission.title), 400)}**` }
	if permission.flagged then
		table.insert(lines, `⚠️ {literal(visible(permission.flagged), 200)}`)
	end
	if permission.command then
		table.insert(lines, fenced(visible(permission.command)))
	end
	if permission.url then
		table.insert(lines, visible(permission.url))
	end
	local preview = permission.preview
	if preview then
		preview = visible(preview)
		-- Cut so how to answer always shows, at a line's end.
		local more = #preview > M.PREVIEW
		if more then
			local cut = string.sub(preview, 1, M.PREVIEW)
			preview = string.match(cut, "^(.*)\n") or cut
		end
		-- As it's written, so a link in it can't hide where it goes.
		table.insert(lines, "")
		table.insert(lines, fenced(preview))
		if more then
			table.insert(lines, "\n… the rest is in Greed")
		end
	end
	for _, path in permission.locations or {} do
		table.insert(lines, `\`{visible(path)}\``)
	end
	local answers = {}
	for _, option in permission.options do
		local reaction = M.REACTIONS[option.kind]
		if reaction then
			table.insert(answers, `{reaction} {visible(option.name)}`)
		end
	end
	table.insert(answers, "or reply with what to do instead")
	table.insert(lines, "")
	table.insert(lines, table.concat(answers, " · "))
	return clip(table.concat(lines, "\n"))
end

local function plan(items: { { text: string, status: string } }): string
	local lines = { "**Plan**" }
	for _, item in items do
		local mark = if item.status == "completed"
			then "☑"
			elseif item.status == "in_progress" then "▸"
			else "☐"
		table.insert(lines, `{mark} {item.text}`)
	end
	return table.concat(lines, "\n")
end

-- Each turn's status line's key, the same every time, by the turn's key.
local status_keys: { [any]: { status: any } } = setmetatable({}, { __mode = "k" }) :: any
local function status_key(turn: any): { status: any }
	local key = status_keys[turn]
	if key == nil then
		key = { status = turn }
		status_keys[turn] = key
	end
	return key
end

-- How turn `turn` stands, for its status line; only the `last` says what
-- runs in the background now.
local function status(s: Session, turn: any, last: boolean): string
	if turn.joined then
		return "↪ went on with your next message"
	elseif turn.ended then
		local took = if turn.took then ` in {core.time.duration(turn.took)}` else ""
		local steps = if turn.steps > 0
			then ` · {turn.steps} {if turn.steps == 1 then "step" else "steps"}`
			else ""
		-- Done, but not all it started: it may go on when that ends.
		local background = if last then acp.running_tasks(s) else {}
		local newest = background[#background]
		local left = if newest
			then `\n\n◌ {#background} still running in the background: {literal(
				newest.description,
				200
			)}`
			else ""
		return `✓ done{took}{steps}{left}`
	elseif s.status == "exited" or s.failed then
		return `✗ {s.failed or "it stopped"}`
	elseif s.status == "waiting" then
		local elsewhere = acp.waits_on(s)
		return if elsewhere
			then `❓ waiting for you in Greed: {literal(elsewhere.what, 200)}`
			else "❓ waiting for your answer"
	end
	-- How long the turn has gone, in `STEP`s so the line changes only as
	-- often as it's worth editing.
	local gone = if s.since then greed.now() - s.since else 0
	local took = if gone >= M.STEP
		then ` · {core.time.duration(gone // M.STEP * M.STEP, true)}`
		else ""
	if turn.streaming then
		local text = turn.streaming
		if #text > M.TAIL then
			text = "…" .. string.sub(text, #text - M.TAIL + 1)
		end
		return `⏳ writing{took}\n\n{text}`
	end
	local doing = literal(s.tool or s.doing or "working", 120)
	local background = #acp.running_tasks(s)
	local left = if background > 0 then ` · {background} in background` else ""
	return `⏳ {doing}{took}{left}`
end

--- The messages session `s` should have in its room, in order, leaving out
--- the entries in `skip` (what came before it was followed). `from_room`
--- says whether a user entry came from the room, so isn't posted again.
function M.posts(s: Session, skip: { [any]: boolean }, from_room: (entry: any) -> boolean): { Post }
	local out: { Post } = {}
	-- The turns, each from your message (or where following started) to
	-- its "turn" entry.
	local turns = {}
	local current: any = nil
	for _, entry in s.entries do
		if skip[entry] then
			continue
		end
		if entry.kind == "user" or current == nil then
			current = {
				key = if entry.kind == "user" then entry else "start",
				user = if entry.kind == "user" then entry else nil,
				entries = {},
				ended = false,
				steps = 0,
			}
			table.insert(turns, current)
			if entry.kind == "user" then
				continue
			end
		end
		if entry.kind == "turn" then
			current.ended = true
			current.ended_once = true
			current.took = entry.took
		else
			-- Something in the background woke it for a turn of its own,
			-- rather than telling it while it worked on yours.
			if entry.wake and (current.ended_once or current.user == nil) then
				current.woken = true
			end
			-- The agent went on after its turn's end, as when its prompt was
			-- answered before its work was done, or it started on its own.
			current.ended = false
			table.insert(current.entries, entry)
		end
	end
	local last_turn = turns[#turns]
	for _, turn in turns do
		local entries = turn.entries
		-- The agent's answer: what it said last, once the turn is over (or
		-- the session went quiet without saying so).
		local quiet = turn == last_turn and s.status ~= "working" and s.status ~= "waiting"
		-- A message you sent while it worked took the turn on from here:
		-- what it said stays in the thread, the answer comes after yours.
		turn.joined = not turn.ended and turn ~= last_turn
		local over = turn.ended or quiet
		local answer: any = nil
		for i = #entries, 1, -1 do
			local kind = entries[i].kind
			if kind == "agent" then
				answer = if over then entries[i] else nil
				break
			elseif kind == "tool" or kind == "permission" then
				break
			end
		end
		local streaming: any = nil
		if not over and turn == last_turn then
			local tail = entries[#entries]
			if tail and tail.kind == "agent" then
				streaming = tail
				turn.streaming = tail.text
			end
		end
		turn.ended = over
		if turn.user and not from_room(turn.user) then
			table.insert(out, {
				key = turn.user,
				text = `💬 **You, in Greed:** {turn.user.text or ""}`,
				notice = true,
			})
		end
		local status_at = #out + 1
		for _, entry in entries do
			if entry == answer or entry == streaming then
				continue
			elseif entry.kind == "agent" and entry.text and string.match(entry.text, "%S") then
				-- What it says on the way goes in the room, quietly, as Claude's
				-- own apps show it; only the steps go in the thread.
				table.insert(out, { key = entry, text = clip(entry.text), notice = true })
			elseif entry.kind == "tool" and entry.tool and entry.tool.background then
				-- Work it left running: started in the thread, ended in the room.
				table.insert(out, {
					key = entry,
					turn = if entry.tool.ended_row then nil else turn.key,
					text = M.tool(entry.tool),
					notice = true,
				})
			elseif entry.kind == "tool" and entry.tool then
				turn.steps += 1
				table.insert(
					out,
					{ key = entry, turn = turn.key, text = M.tool(entry.tool), notice = true }
				)
			elseif entry.kind == "permission" and entry.permission then
				table.insert(out, { key = entry, text = M.question(entry), notice = false })
			elseif entry.kind == "plan" and entry.items then
				table.insert(
					out,
					{ key = entry, turn = turn.key, text = plan(entry.items), notice = true }
				)
			elseif entry.kind == "note" and entry.notify and entry.text then
				table.insert(out, { key = entry, text = entry.text, notice = false })
			elseif entry.kind == "note" and entry.text then
				-- What woke the agent goes in the room, where its answer follows.
				table.insert(out, {
					key = entry,
					turn = if entry.wake then nil else turn.key,
					text = `_{entry.text}_`,
					notice = true,
				})
			end
		end
		table.insert(
			out,
			status_at,
			{ key = status_key(turn.key), text = status(s, turn, turn == last_turn), notice = true }
		)
		if answer then
			-- A turn something in the background woke it for: its answer comes
			-- quietly, and only what it tells you (`notify`) notifies you.
			table.insert(
				out,
				{ key = answer, text = clip(answer.text or ""), notice = turn.woken == true }
			)
		end
	end
	return out
end

return M
