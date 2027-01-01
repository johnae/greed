-- When Greed would show a session that another Greed runs, it runs a Greed
-- of its own for this page, in the terminal or the window you started, which
-- says so and asks what to do. Greed does what's picked once the page closes.
--
-- One of another version may speak another protocol, so this one can't show
-- it: end it and start one of this version, open it with the version it runs,
-- to save your work first, or start one beside it. One of another build shows
-- fine, but goes on with the Greed it was started with: start it and the
-- others that are behind again with this one, or not now.
--
--   1 2 3 ...   pick that choice
--   enter       press the button under the cursor; tab goes to the next
--   esc, q      cancel, or for a session that can be shown, not now

local greed = require("@greed")

local M = {}

--- A session that runs another build than this Greed: whether it said
--- what's open in it, its unsaved files, and what's running in it that
--- stops when it starts again (`busy`) and that goes on (`keeps`).
export type Behind = {
	name: string,
	version: string?,
	build: string?,
	answers: boolean,
	unsaved: { string },
	busy: { string },
	keeps: { string }?,
}

--- What Greed found: the session you're opening (nil for `greed restart`)
--- and where it runs (`host`, nil for this machine), whether this Greed can
--- show it (`shows`), this Greed's version and build, the sessions of
--- another build there, and the file the answer goes to. For a session it
--- can't show, also the version it runs if it said, its unsaved files and
--- what's running in it, and whether that version's greed is here to open
--- it with.
export type Info = {
	session: string?,
	host: string?,
	shows: boolean?,
	theirs: string?,
	ours: string,
	build: string?,
	unsaved: { string }?,
	busy: { string }?,
	old: boolean?,
	behind: { Behind }?,
	answer: string,
}

-- The choices, in order: what's written for each, and its button's words.
type Choice = { answer: string, label: string }

-- The page's info, while it shows.
local asked: Info? = nil

-- `list` in words: "a", "a and b", "a, b and c".
local function listed(list: { string }): string
	if #list <= 1 then
		return list[1] or ""
	end
	return table.concat(list, ", ", 1, #list - 1) .. " and " .. list[#list]
end

-- `list` in words, each quoted as code.
local function quoted(list: { string }): string
	local out: { string } = {}
	for _, word in list do
		table.insert(out, `\`{word}\``)
	end
	return listed(out)
end

-- The sessions in `info` that can start again, those with nothing unsaved,
-- and the ones of them where that stops nothing.
local function movable(info: Info): ({ string }, { string })
	local all: { string }, idle: { string } = {}, {}
	for _, one in info.behind or {} :: { Behind } do
		if #one.unsaved == 0 then
			table.insert(all, one.name)
			if one.answers and #one.busy == 0 then
				table.insert(idle, one.name)
			end
		end
	end
	return all, idle
end

-- What starting the sessions `all` again stops, in a few words.
local function stopping(info: Info, all: { string }): string
	local count, silent = 0, false
	for _, one in info.behind or {} :: { Behind } do
		if table.find(all, one.name) then
			count += #one.busy
			silent = silent or not one.answers
		end
	end
	if count == 0 then
		return if silent then ", stopping whatever runs in the one that doesn't answer" else ""
	end
	return if count == 1 then ", stopping one thing" else `, stopping {count} things`
end

-- Whether the session being opened is itself one that's behind.
local function opens_behind(info: Info): boolean
	for _, one in info.behind or {} :: { Behind } do
		if one.name == info.session then
			return true
		end
	end
	return false
end

-- What to start again when this Greed can show the session, or shows none.
local function behind_choices(info: Info): { Choice }
	local out: { Choice } = {}
	local all, idle = movable(info)
	if #all > 0 then
		-- By name, unless that's a long list of simply all of them.
		local few = #all <= 3 or #all < #(info.behind or {})
		local which = if few then listed(all) else `all {#all}`
		table.insert(
			out,
			{ answer = "all", label = `Restart {which} with this Greed{stopping(info, all)}` }
		)
	end
	if #all > 1 then
		if #idle > 0 and #idle < #all then
			table.insert(
				out,
				{ answer = "idle", label = `Only those where nothing stops: {listed(idle)}` }
			)
		end
		local session = info.session
		local alone = #idle == 1 and idle[1] == session
		if session and table.find(all, session) and not alone then
			table.insert(out, { answer = "end", label = `Only {session}` })
		end
	end
	if info.session then
		local open = if #all > 0 then "Not now, open" else "Open"
		local as = if opens_behind(info) then " as it is" else ""
		table.insert(out, { answer = "leave", label = `{open} {info.session}{as}` })
	end
	return out
end

--- The choices `info` gives, in the order they show.
function M.choices(info: Info): { Choice }
	if info.shows then
		return behind_choices(info)
	end
	local theirs = if info.theirs then `Greed {info.theirs}` else "the other version"
	local out: { Choice } = {}
	local unsaved: { string } = info.unsaved or {}
	local losing = if #unsaved > 0 then ", losing those changes," else ""
	table.insert(out, { answer = "end", label = `End it{losing} and start Greed {info.ours}` })
	local all = movable(info)
	if #unsaved == 0 and #all > 1 then
		table.insert(
			out,
			{ answer = "all", label = `The same for {listed(all)}{stopping(info, all)}` }
		)
	end
	if info.old then
		table.insert(
			out,
			{ answer = "old", label = `Open it with {theirs}, to save your work first` }
		)
	end
	table.insert(
		out,
		{ answer = "beside", label = `Start Greed {info.ours} beside it, leaving it running` }
	)
	return out
end

-- One line on a session that's behind.
local function line(one: Behind): string
	local runs = if one.version
		then `Greed {one.version} (build {one.build or "?"})`
		else `build {one.build or "?"}`
	local said = { `- **{one.name}** runs {runs}` }
	if not one.answers then
		table.insert(said, "it doesn't answer, so it may be stuck")
	end
	if #one.busy > 0 then
		table.insert(said, `stops: {quoted(one.busy)}`)
	end
	if one.keeps and #one.keeps > 0 then
		table.insert(said, `goes on: {quoted(one.keeps)}`)
	end
	if #one.unsaved > 0 then
		table.insert(said, `stays as it is until you save {quoted(one.unsaved)}`)
	end
	return table.concat(said, "; ")
end

-- The page's text when it's about starting sessions again.
local function behind_text(info: Info): { string }
	local where = if info.host then ` on {info.host}` else ""
	local ours = if info.build then `{info.ours} (build {info.build})` else info.ours
	local stuck = #movable(info) == 0
	local lines = {
		if stuck then "# Save to restart with this Greed" else "# Restart with this Greed?",
		"",
		`This is Greed {ours}. A session goes on with the Greed it was started with, and`
			.. ` these run another{where}:`,
		"",
	}
	for _, one in info.behind or {} :: { Behind } do
		table.insert(lines, line(one))
	end
	table.insert(lines, "")
	if stuck then
		table.insert(lines, "Save there, and Greed asks to restart it the next time you open it.")
		return lines
	end
	table.insert(
		lines,
		"One started again opens the files, tabs and terminals it had. Services, like chat, follow."
	)
	return lines
end

-- The page's text when this Greed can't show the session.
local function other_text(info: Info): { string }
	local where = if info.host then ` on {info.host}` else ""
	local theirs = if info.theirs then `Greed {info.theirs}` else "another version of Greed"
	local unsaved: { string }, busy: { string } = info.unsaved or {}, info.busy or {}
	local lines = {
		"# Another Greed is running",
		"",
		`The session **{info.session}**{where} runs {theirs}, and this is Greed {info.ours}.`
			.. " They can't work together, so this one can't show it.",
		"",
	}
	if #unsaved > 0 then
		table.insert(lines, `It has unsaved changes in {quoted(unsaved)}.`)
	end
	if #busy > 0 then
		table.insert(lines, `Still running in it: {quoted(busy)}.`)
	end
	return lines
end

-- What esc and q answer.
local function dismissed(info: Info): string
	return if info.shows and info.session then "leave" else "cancel"
end

--- The page's text for `info`.
function M.text(info: Info): string
	local lines = if info.shows then behind_text(info) else other_text(info)
	if lines[#lines] ~= "" then
		table.insert(lines, "")
	end
	local leaves = dismissed(info) == "leave"
	local esc = if leaves then "`esc` is not now" else "`esc` cancels"
	table.insert(lines, `What should happen? A number picks, {esc}.`)
	table.insert(lines, "")
	for i, choice in M.choices(info) do
		table.insert(lines, `\`\`\`luau button="{i}  {choice.label}"`)
		table.insert(lines, `require("@versions").choose("{choice.answer}")`)
		table.insert(lines, "```")
		table.insert(lines, "")
	end
	if not leaves then
		table.insert(lines, '```luau button="Cancel"')
		table.insert(lines, 'require("@versions").choose("cancel")')
		table.insert(lines, "```")
	end
	return table.concat(lines, "\n") .. "\n"
end

--- Writes `answer` for Greed to act on, and ends this Greed.
function M.choose(answer: string)
	local info = asked
	if info == nil then
		return
	end
	asked = nil
	greed.fs.write(info.answer, answer)
	greed.quit()
end

-- Shows the page `text` in the focused view, with `keys`, at its first button.
local function show(text: string, keys: { [string]: string })
	local buffer = greed.create_buffer("versions", text, { readonly = true, language = "markdown" })
	buffer:set_line_numbers(false)
	buffer:set_keys(keys)
	greed.view():show(buffer)
	greed.run("versions-next")
end

--- Shows `message`, why Greed can't go on, on a page of its own, for the
--- window, which has no terminal to say it in; closing it ends this Greed.
function M.tell(message: string)
	local text = table.concat({
		"# Greed can't go on",
		"",
		"```text",
		message,
		"```",
		"",
		'```luau button="Close"',
		'require("@greed").quit()',
		"```",
		"",
	}, "\n")
	show(text, { enter = "press-button", esc = "quit-all", q = "quit-all" })
end

--- Shows the page for `info` in the focused view.
function M.ask(info: Info)
	asked = info
	local keys: { [string]: string } = {
		enter = "press-button",
		space = "press-button",
		tab = "versions-next",
		esc = "versions-cancel",
		q = "versions-cancel",
	}
	for i in M.choices(info) do
		keys[tostring(i)] = `versions-{i}`
	end
	show(M.text(info), keys)
end

greed.command({
	name = "versions-next",
	doc = "Go to the next button on the page about sessions another Greed runs",
	run = function(ctx)
		local text = ctx.buffer:text()
		local from = ctx.view:cursor() + 1
		local at = string.find(text, "```luau button=", from + 1, true)
			or string.find(text, "```luau button=", 1, true)
		if at then
			ctx.view:set_cursor(at - 1)
		end
	end,
})

greed.command({
	name = "versions-cancel",
	doc = "Leave the sessions another Greed runs as they are",
	run = function()
		if asked then
			M.choose(dismissed(asked))
		end
	end,
})

for i = 1, 4 do
	greed.command({
		name = `versions-{i}`,
		doc = `Pick choice {i} on the page about sessions another Greed runs`,
		run = function()
			local info = asked
			local choice = info and M.choices(info)[i]
			if choice then
				M.choose(choice.answer)
			end
		end,
	})
end

return M
