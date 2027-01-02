-- What your assistant has for you, in a panel in whichever session you are:
-- the reports that wait, its jobs and how they're doing, and a way to ask it
-- something. `enter` opens what's under the cursor here in the panel; a
-- report shows its plan, each step to run with a press. Everything is told by
-- the assistant's session and done there (methods.luau).

local greed = require("@greed")
local core = require("@core")
local methods = require("./methods")

local ui = core.ui

local M = {}

local KIND = "assistant-home"

--- How often an open panel looks again, in milliseconds.
M.EVERY = 15000

type Page = { at: "home" | "report" | "job", key: string? }

-- What the panel needs of the plugin (init.luau): how to reach the
-- assistant's session, and asking it something.
export type Ways = {
	name: () -> string,
	call: (method: string, params: any) -> (any, string?),
	ask: (question: string) -> string?,
	follow: (id: string, title: string) -> (),
}

type Home = {
	buffer: greed.Buffer,
	window: greed.View,
	view: core.UiView,
	page: Page,
	overview: methods.Overview?,
	-- The report or the job shown, whole.
	shown: { [string]: any }?,
	trouble: string?,
	-- What you wrote in place of what a report's steps say, by `edit_key`.
	edits: { [string]: { [string]: string } },
	-- Which fetch is the latest: an older one that comes later is dropped.
	asked: number,
}

local ways: Ways? = nil
-- The panel, one for each client.
local homes: { [number]: Home } = {}

local function the_ways(): Ways
	return ways or error("the assistant isn't set up yet", 0)
end

-- How a job's state shows: its mark, its style and its words.
local STATES: { [string]: { string } } = {
	on = { "●", "ui.state.ok", "on" },
	running = { "●", "ui.state.busy", "looking into something" },
	paused = { "○", "ui.meta", "paused" },
	stopped = { "○", "ui.meta", "stopped" },
	over = { "○", "ui.meta", "over" },
	new = { "○", "ui.meta", "not started" },
	changed = { "◆", "ui.state.busy", "changed: waits for your yes" },
}

local function ago(seconds: number?): string
	return if seconds then core.time.ago(math.max(os.time() - seconds, 0)) else ""
end

-- How a job is doing, in words.
local function doing(job: methods.JobLine): string
	local state = STATES[job.state] or STATES.stopped
	if job.problem then
		return job.problem
	elseif job.failing then
		return "keeps failing"
	elseif job.state == "on" then
		if job.looked then
			return `looked {ago(job.looked)}`
		end
		return if job.next then `next {os.date("%a %H:%M", job.next)}` else "on"
	end
	return state[3]
end

local fetch: (h: Home) -> () = function() end

-- Has `h` show `page`.
local function go(h: Home, page: Page)
	h.page, h.shown, h.trouble = page, nil, nil
	if page.at == "home" then
		-- It has the overview already: no blank in between.
		h.view:redraw()
	end
	fetch(h)
	if h.window:valid() then
		h.window:set_cursor(0)
	end
end

-- Calls `method` for `h`, says why when it fails, then shows how it is now,
-- or with `leaves` the first page, unless you went to another meanwhile.
local function act(h: Home, method: string, params: any, leaves: boolean?)
	local page = h.page
	greed.spawn(function()
		local _, why = the_ways().call(method, params)
		if why then
			greed.echo(why)
		elseif leaves and h.page == page then
			go(h, { at = "home" })
			return
		end
		fetch(h)
	end)
end

-- Asks it something you type, and shows in `h`, if given, what came of it.
local function ask(h: Home?)
	local question = core.prompt.ask(`Ask {the_ways().name()}`)
	if question and core.text.trim(question) ~= "" then
		local why = the_ways().ask(question)
		if why then
			greed.echo(why)
		end
	end
	if h and h.buffer:valid() then
		fetch(h)
	end
end

local function home_node(h: Home): core.UiNode
	local parts: { core.UiNode } = {}
	local overview = h.overview
	if overview == nil then
		return ui.text(h.trouble or `asking {the_ways().name()}…`, "ui.meta")
	end
	table.insert(
		parts,
		ui.button(`Ask {overview.name}`, function()
			greed.spawn(ask, h)
		end)
	)
	table.insert(parts, ui.gap())
	local waiting: { methods.ReportLine }, away: { methods.ReportLine } = {}, {}
	for _, report in overview.reports do
		table.insert(if report.done then away else waiting, report)
	end
	local function report_rows(list: { methods.ReportLine })
		for _, report in list do
			local function open()
				go(h, { at = "report", key = report.id })
			end
			table.insert(
				parts,
				ui.spread({
					{
						text = if report.done then "  " else "◆ ",
						style = "ui.state.busy",
						value = { report = report.id },
						press = open,
					},
					{
						text = core.text.visible(report.title),
						style = if report.done then "ui.meta" else "ui.text",
						press = open,
					},
				}, { ui.span(ago(report.at), "ui.meta") })
			)
			local open_steps = if report.done or report.open == 0
				then ""
				elseif report.open == 1 then " · 1 thing to do"
				else ` · {report.open} things to do`
			table.insert(parts, ui.line({ ui.span(`  {report.job}{open_steps}`, "ui.meta") }))
		end
	end
	table.insert(parts, ui.text("FOR YOU", "ui.panel.title"))
	if #waiting == 0 then
		table.insert(parts, ui.text("Nothing waits for you.", "ui.meta"))
	end
	report_rows(waiting)
	table.insert(parts, ui.gap())
	table.insert(parts, ui.text("JOBS", "ui.panel.title"))
	if #overview.jobs == 0 then
		table.insert(
			parts,
			ui.text(
				"None yet. Ask for one, like: every weekday at 8, tell me what needs an answer in my mail.",
				"ui.meta"
			)
		)
	end
	for _, job in overview.jobs do
		local state = STATES[job.state] or STATES.stopped
		local function open()
			go(h, { at = "job", key = job.name })
		end
		table.insert(
			parts,
			ui.spread({
				{
					text = state[1] .. " ",
					style = if job.failing then "ui.state.trouble" else state[2],
					value = { job = job.name },
					press = open,
				},
				{ text = job.name, style = "ui.text", press = open },
			}, { ui.span(doing(job), "ui.meta") })
		)
		if job.when then
			table.insert(parts, ui.line({ ui.span(`  {job.when}`, "ui.meta") }))
		end
	end
	if #away > 0 then
		table.insert(parts, ui.gap())
		table.insert(parts, ui.text("PUT AWAY", "ui.panel.title"))
		report_rows(away)
	end
	return ui.column(parts)
end

-- The way back to the first page, above what a page shows.
local function back(h: Home): core.UiNode
	return ui.line({
		{
			text = "← Back",
			style = "ui.meta",
			press = function()
				go(h, { at = "home" })
			end,
		},
	})
end

-- How a step of a plan went, in words.
local function went(step: any): core.UiSpan?
	if step.state == "done" then
		return ui.span("✓ done", "ui.state.ok")
	elseif step.state == "running" then
		return ui.span("running…", "ui.state.busy")
	elseif step.state == "failed" then
		return ui.span(`✗ {core.text.visible(tostring(step.why_not))}`, "ui.state.trouble")
	end
	return nil
end

-- What you can change in `step`, by name, sorted.
local function fields_of(step: any): { string }
	local names: { string } = {}
	local with: { [string]: string } = step.with or {}
	for name in with do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

-- What `h` keeps your change of `step` under: a report written again keeps
-- it on the step that stayed the same.
local function edit_key(h: Home, step: any): string
	local parts: { string } = { h.page.key or "", step.session or "", step.id, step.action }
	for _, name in fields_of(step) do
		table.insert(parts, name)
		table.insert(parts, tostring(step.with[name]))
	end
	return greed.json.encode(parts)
end

-- Has you write over what `step` calls `name`.
local function rewrite(h: Home, step: any, name: string)
	local key = edit_key(h, step)
	local was = h.edits[key]
	local given: string = step.with[name]
	local typed = core.prompt.ask(
		`Change the {name}: alt-enter keeps it, ctrl-c doesn't`,
		if was then was[name] or given else given,
		{ lines = true }
	)
	if typed == nil or core.text.trim(typed) == "" then
		return
	end
	local edit: { [string]: string } = if was then table.clone(was) else {}
	if typed ~= given then
		edit[name] = typed
	else
		edit[name] = nil
	end
	h.edits[key] = edit
	if next(edit) == nil then
		h.edits[key] = nil
	end
	h.view:redraw()
end

-- All that `step` would do, with what you `edited` of it.
local function detail(step: any, edited: { [string]: string }?): string?
	local asked = step.asked or {}
	if edited == nil then
		return asked.detail
	end
	local parts: { string } = {}
	if asked.about then
		table.insert(parts, asked.about)
	end
	local names = fields_of(step)
	for _, name in names do
		local text = edited[name] or step.with[name]
		table.insert(parts, if #names > 1 then `{name}:\n{text}` else text)
	end
	return table.concat(parts, "\n\n")
end

-- Runs step `n` of the report shown, or all that's left with nil. One that
-- can't be undone asks once more.
local function run(h: Home, n: number?)
	local report = h.shown
	if report then
		local asked = if n then report.plan[n].asked else nil
		if asked and asked.danger then
			greed.echo(`{core.text.visible(tostring(asked.does))}? It can't be undone. y/n`)
			local yes = greed.next_key() == "y"
			greed.echo("")
			if not yes then
				return
			end
		end
		local with = if n then h.edits[edit_key(h, report.plan[n])] else nil
		act(h, "assistant/run", { id = report.id, rev = report.rev, step = n, with = with })
		greed.spawn(function()
			greed.sleep(300)
			fetch(h)
		end)
	end
end

local function put_away(h: Home, useless: boolean)
	local report = h.shown
	if report then
		act(h, "assistant/done", { id = report.id, rev = report.rev, useless = useless }, true)
	end
end

local function report_node(h: Home): core.UiNode
	local report = h.shown
	if report == nil then
		return ui.text(h.trouble or "…", "ui.meta")
	end
	local parts: { core.UiNode } = {
		back(h),
		ui.gap(),
		ui.text(core.text.visible(report.title), "markdown.heading.2"),
		ui.text(`{report.job} · {ago(report.changed)}`, "ui.meta"),
		ui.gap(),
		ui.markdown(core.text.visible(report.text), core.file.open_link),
	}
	local left: { string } = {}
	local edits = false
	local plan: { any } = report.plan or {}
	if #plan > 0 then
		table.insert(parts, ui.gap())
		table.insert(parts, ui.text("WHAT IT WOULD DO", "ui.panel.title"))
	end
	for n, step in plan do
		local asked = step.asked or {}
		local where = if step.session then ` in {step.session}` else ""
		table.insert(parts, ui.gap())
		local does = core.text.visible(tostring(asked.does or step.action))
		does = string.upper(string.sub(does, 1, 1)) .. string.sub(does, 2)
		table.insert(parts, ui.text(`{n}. {does}{where}`))
		table.insert(parts, ui.text(core.text.visible(tostring(step.why)), "ui.meta"))
		if asked.says then
			table.insert(parts, ui.whole(core.text.visible(asked.says), "ui.text"))
		end
		if asked.warning then
			table.insert(parts, ui.text(core.text.visible(asked.warning), "ui.state.trouble"))
		end
		local open = step.state == nil or step.state == "failed"
		local edited = if open then h.edits[edit_key(h, step)] else nil
		edits = edits or edited ~= nil
		local all = detail(step, edited)
		if all then
			table.insert(parts, ui.whole(core.text.visible(all), "markdown.code"))
		end
		if edited then
			table.insert(parts, ui.text("Changed by you.", "ui.meta"))
		end
		local said = went(step)
		if said then
			table.insert(parts, ui.line({ said }))
		end
		if open then
			if asked.danger then
				table.insert(parts, ui.text("This can't be undone.", "ui.state.trouble"))
			elseif step.state == nil then
				table.insert(left, tostring(n))
			end
			local buttons: { core.UiNode } = {
				ui.button(if step.state then "Try again" else "Do it", function()
					greed.spawn(run, h, n)
				end),
			}
			-- An older assistant's session would run it as it was.
			local names: { string } = if report.changes then fields_of(step) else {}
			for _, name in names do
				table.insert(
					buttons,
					ui.button(if #names > 1 then `Change {name}` else "Change it", function()
						greed.spawn(rewrite, h, step, name)
					end)
				)
			end
			table.insert(parts, ui.row(buttons, { fit = true, gap = 1 }))
		end
	end
	table.insert(parts, ui.gap())
	local buttons: { core.UiNode } = {}
	-- With your change in one, each is run by itself.
	if #left > 1 and not edits then
		table.insert(
			buttons,
			ui.button(
				if #left == #plan then `Do all {#left}` else `Do {table.concat(left, ", ")}`,
				function()
					run(h, nil)
				end
			)
		)
	end
	if not report.done then
		table.insert(
			buttons,
			ui.button("Done with it", function()
				put_away(h, false)
			end)
		)
		table.insert(
			buttons,
			ui.button("Not useful", function()
				put_away(h, true)
			end)
		)
	end
	if #buttons > 0 then
		table.insert(parts, ui.row(buttons, { fit = true, gap = 1 }))
	end
	return ui.column(parts)
end

-- How many lines of a job's log its page shows.
local SHOWN = 12

-- What can be done to a job in each state: the words and what it's called.
local CAN: { [string]: { { string } } } = {
	on = { { "Look now", "run" }, { "Pause", "pause" }, { "Stop", "stop" } },
	running = { { "Pause", "pause" }, { "Stop", "stop" } },
	paused = { { "Go on", "resume" }, { "Stop", "stop" } },
	stopped = { { "Start", "start" }, { "Remove", "remove" } },
	over = { { "Start", "start" }, { "Remove", "remove" } },
	new = { { "Start", "start" }, { "Remove", "remove" } },
	changed = { { "Start as it is now", "start" }, { "Stop", "stop" } },
}

local function job_do(h: Home, what: string)
	local job = h.shown
	if job == nil then
		return
	end
	if what == "remove" then
		greed.echo(`remove {job.name}, with its notes and log? y/n`)
		local yes = greed.next_key() == "y"
		greed.echo("")
		if not yes then
			return
		end
	end
	local params = { name = job.name, what = what, sign = job.sign }
	act(h, "assistant/job-do", params, what == "remove")
end

local function job_node(h: Home): core.UiNode
	local job = h.shown
	if job == nil then
		return ui.text(h.trouble or "…", "ui.meta")
	end
	local state = STATES[job.state] or STATES.stopped
	local parts: { core.UiNode } = {
		back(h),
		ui.gap(),
		ui.text(job.name, "markdown.heading.2"),
		ui.line({
			ui.span(state[1] .. " ", if job.failing then "ui.state.trouble" else state[2]),
			ui.span(`{doing(job :: any)}{if job.when then ` · {job.when}` else ""}`, "ui.meta"),
		}),
		ui.gap(),
	}
	local buttons: { core.UiNode } = {}
	local can_do: { { string } } = CAN[job.state] or {}
	for _, can in can_do do
		table.insert(
			buttons,
			ui.button(can[1], function()
				greed.spawn(job_do, h, can[2])
			end)
		)
	end
	local last: string? = job.run
	if last then
		table.insert(
			buttons,
			ui.button("Last run", function()
				the_ways().follow(last, `{job.name}: last run`)
			end)
		)
	end
	local path: string? = job.path
	if path then
		table.insert(
			buttons,
			ui.button("Edit", function()
				-- Changed, it waits for your yes here to go on.
				core.file.open(path)
			end)
		)
	end
	table.insert(parts, ui.row(buttons, { fit = true, gap = 1 }))
	table.insert(parts, ui.gap())
	table.insert(parts, ui.text("WHAT IT DID", "ui.panel.title"))
	local log: { any } = job.log or {}
	for i = #log, math.max(#log - SHOWN + 1, 1), -1 do
		local entry = log[i]
		local text = if entry.text ~= "" then `: {core.text.visible(entry.text)}` else ""
		table.insert(
			parts,
			ui.text(`{os.date("%a %H:%M", tonumber(entry.at))}  {entry.what}{text}`, "ui.meta")
		)
	end
	local notes: { string } = job.notes or {}
	if #notes > 0 then
		table.insert(parts, ui.gap())
		table.insert(parts, ui.text("ITS NOTES", "ui.panel.title"))
		for _, note in notes do
			table.insert(parts, ui.text(`- {core.text.visible(note)}`, "ui.meta"))
		end
	end
	table.insert(parts, ui.gap())
	table.insert(parts, ui.text("THE JOB", "ui.panel.title"))
	table.insert(parts, ui.whole(core.text.visible(job.text), nil))
	return ui.column(parts)
end

-- Gets what the page `h` is at shows, and draws it.
fetch = function(h: Home)
	h.asked += 1
	local asked = h.asked
	local page = h.page
	greed.spawn(function()
		local overview, why = the_ways().call("assistant/overview", {})
		local shown: any = nil
		if overview and page.at == "report" then
			shown, why = the_ways().call("assistant/report", { id = page.key })
		elseif overview and page.at == "job" then
			shown, why = the_ways().call("assistant/job", { name = page.key })
		end
		if h.asked ~= asked or not h.buffer:valid() then
			return
		end
		h.overview, h.trouble = overview or h.overview, why
		h.shown = shown or h.shown
		h.view:redraw()
	end)
end

--- Shows what the assistant has, at `page` if given, in a panel, or goes to
--- the one that's open.
function M.open(page: Page?)
	local client = greed.client.id()
	local had = homes[client]
	if had and had.window:valid() and had.buffer:valid() then
		had.window:focus()
		go(had, page or had.page)
		return
	end
	local buffer = greed.create_buffer(KIND, "", { readonly = true })
	buffer:set_line_numbers(false)
	buffer:set_name(the_ways().name())
	local window = greed.panel(buffer, { side = "right", width = "45%", title = the_ways().name() })
	local h: Home = {
		buffer = buffer,
		window = window,
		view = nil :: any,
		page = page or { at = "home" },
		edits = {},
		asked = 0,
	}
	h.view = ui.mount(
		buffer,
		function(): core.UiNode
			return if h.page.at == "report"
				then report_node(h)
				elseif h.page.at == "job" then job_node(h)
				else home_node(h)
		end,
		nil,
		{
			-- The cursor stays on its report or job as others come and go.
			key = function(value: any): string
				return if value.report then `report:{value.report}` else `job:{value.job}`
			end,
		}
	)
	homes[client] = h
	window:focus()
	fetch(h)
	-- How long ago things were moves on by itself, and a change the hub
	-- hasn't told of yet shows.
	greed.spawn(function()
		while true do
			greed.sleep(M.EVERY)
			if homes[client] ~= h or not buffer:valid() or not window:valid() then
				return
			end
			fetch(h)
		end
	end)
end

--- Draws the open panels again with what's there now: something changed.
function M.refresh()
	for client, h in homes do
		if h.buffer:valid() and h.window:valid() then
			fetch(h)
		else
			homes[client] = nil
		end
	end
end

-- The panel in the focused view.
local function here(): Home?
	local buffer = greed.view():buffer()
	for _, h in homes do
		if h.buffer == buffer then
			return h
		end
	end
	return nil
end

greed.command({
	name = "assistant-ask",
	doc = "Ask your assistant something, from wherever you are",
	run = function()
		ask(here())
	end,
})

greed.command({
	name = "assistant-back",
	doc = "Go back to what your assistant has, or close its panel",
	run = function()
		local h = here()
		if h and h.page.at ~= "home" then
			go(h, { at = "home" })
		elseif h then
			h.window:close()
		end
	end,
})

greed.keymap.bind({ kind = KIND }, {
	a = "assistant-ask",
	q = "assistant-back",
})
core.back.provide(KIND, "assistant-back")

core.about.kind(KIND, function(): string
	return "what the user's assistant has for them: its reports and jobs"
end)
core.outside.kind(KIND, "an agent's reports, which quote what it read")

--- Sets up how the panel reaches the assistant.
function M.setup(given: Ways)
	ways = given
end

return M
