-- Reports: what a job found, for you to read when it suits you, with what
-- it would do about it as a plan. Each step is an action on an object, as you
-- could have run it yourself, asked about when the report was made; it runs
-- with your yes, if what it would do is still the same. What a step gives
-- its action, like a reply's text, you may change before it runs. A report
-- stays until you're done with it, in the assistant's session, which keeps it
-- over a restart.

local greed = require("@greed")
local agent = require("@agent")
local core = require("@core")
local reach = require("./reach")
local store = require("./store")

local M = {}

--- A step of a plan: an action on an object, in another `session` maybe,
--- what you're asked about it (`asked`), and how it went: nil until you
--- decide, then "running", "done" or "failed" with `why_not`.
export type Step = {
	id: string,
	action: string,
	with: { [string]: string }?,
	why: string,
	session: string?,
	asked: any,
	state: string?,
	why_not: string?,
}

--- A report: the job it's from, what it says, when it was made and last
--- changed, which version of it this is (`rev`), its plan, and "done" once
--- you put it away.
export type Report = {
	id: string,
	job: string,
	title: string,
	text: string,
	at: number,
	changed: number,
	rev: number,
	plan: { Step },
	done: boolean?,
}

-- How many reports are kept, those you're done with going first, and how
-- many steps a plan has at most.
local KEPT = 100
local STEPS = 20

local reports: { Report } = {}

-- One not put away needs you.
local function need(report: Report)
	core.attention.set(
		`report:{report.id}`,
		if report.done
			then nil
			else { label = report.title, reason = `{report.job} has a report`, tell = true }
	)
end

--- Takes up the reports kept, as the assistant's session does when it starts:
--- in another they'd need you there too, also once you put them away.
function M.load()
	reports = store.load("reports") or {}
	for _, report in reports do
		for _, step in report.plan do
			if step.state == "running" then
				step.state, step.why_not =
					"failed", "Greed stopped while it ran: look before you run it again"
			end
		end
		need(report)
	end
end

local function changed(report: Report)
	store.save("reports", reports)
	need(report)
	core.objects.changed(`report:{report.id}`)
	agent.status_changed()
end

--- The report with `id`, or nil.
function M.get(id: string): Report?
	for _, report in reports do
		if report.id == id then
			return report
		end
	end
	return nil
end

--- Every report kept, the newest first.
function M.list(): { Report }
	local out = table.clone(reports)
	table.sort(out, function(a: Report, b: Report): boolean
		return a.changed > b.changed
	end)
	return out
end

--- What the agent of `job` is told of its reports you still have.
function M.brief(job: string): { any }
	local out = {}
	for _, report in M.list() do
		if report.job == job and not report.done then
			local steps = {}
			for _, step in report.plan do
				table.insert(
					steps,
					{ action = step.action, id = step.id, state = step.state or "open" }
				)
			end
			table.insert(out, {
				report = report.id,
				title = report.title,
				text = core.text.clip(report.text, 1000),
				plan = greed.json.array(steps),
			})
		end
	end
	return out
end

-- What you're asked about `step`, by the session it runs in.
local function asked_about(step: Step): any
	return agent.suggestion(step, if step.session then reach.in_session(step.session) else nil)
end

-- The step `said` describes, with what you're asked about it; an error when
-- it can't be.
local function step_of(said: any): Step
	local with: { [string]: string } = {}
	for name, value in (if type(said.with) == "table" then said.with else {}) :: any do
		with[tostring(name)] = tostring(value)
	end
	local step: Step = {
		id = tostring(said.id),
		action = tostring(said.action),
		with = if next(with) ~= nil then with else nil,
		why = tostring(said.why),
		session = if said.session ~= greed.session.current() then said.session else nil,
		asked = nil,
	}
	step.asked = asked_about(step)
	return step
end

--- Makes a report of `job` from what its agent `said` ({ report?, title,
--- text, plan? }), or changes the one it names: its id, and whether there
--- was one. An error says what's wrong with the plan.
function M.put(job: string, said: any): (string, boolean)
	local plan: { Step } = {}
	local given: { any } = if type(said.plan) == "table" then said.plan else {}
	if #given > STEPS then
		error(`a plan has {STEPS} steps at most`, 0)
	end
	for i, one in given do
		local ok, step: any = pcall(step_of, one)
		if not ok then
			error(`step {i} of the plan: {step}`, 0)
		end
		table.insert(plan, step)
	end
	local was: Report? = nil
	if said.report ~= nil then
		was = M.get(tostring(said.report))
		if was == nil or was.job ~= job then
			error(`{said.report} isn't a report of yours`, 0)
		end
		-- What you ran of it stays as it went.
		for i = #was.plan, 1, -1 do
			if was.plan[i].state then
				table.insert(plan, 1, was.plan[i])
			end
		end
	end
	local now = os.time()
	local report: Report = was
		or {
			id = greed.hash.random(4),
			job = job,
			title = "",
			text = "",
			at = now,
			changed = now,
			rev = 0,
			plan = {},
		}
	report.title = core.text.clip(tostring(said.title), 120)
	report.text = tostring(said.text)
	report.changed, report.rev = now, report.rev + 1
	report.plan, report.done = plan, nil
	if was == nil then
		table.insert(reports, report)
		while #reports > KEPT do
			local oldest = 1
			for i, one in reports do
				if one.done then
					oldest = i
					break
				end
			end
			core.attention.set(`report:{reports[oldest].id}`, nil)
			table.remove(reports, oldest)
		end
	end
	changed(report)
	return report.id, was ~= nil
end

-- Puts your words in `step` of `report`: `with`, by what its action calls
-- them, in place of what its agent gave it. An error when it then does more
-- than you read, which is for you to look at first.
local function change(report: Report, step: Step, with: { [string]: any })
	local given = table.clone(step.with or {})
	local differs = false
	for name, value in with do
		if given[name] == nil or type(value) ~= "string" then
			error(`there's no {name} to change in that step`, 0)
		end
		differs = differs or given[name] ~= value
		given[name] = value
	end
	if not differs then
		return
	end
	local now = table.clone(step)
	now.with = given
	local asked = asked_about(now)
	local was = step.asked
	step.with, step.asked = given, asked
	for _, part in { "does", "says", "about", "warning", "danger", "started" } do
		if asked[part] ~= was[part] then
			report.rev += 1
			error("with your change it does something else than you read: look at it again", 0)
		end
	end
end

-- Runs step `step` of `report`, which you said yes to.
local function run_step(report: Report, step: Step)
	local ok, why = pcall(function(): any
		local there = if step.session then reach.in_session(step.session) else nil
		agent.run_suggested(step, step.asked, there)
		return nil
	end)
	step.state = if ok then "done" else "failed"
	step.why_not = if ok then nil else tostring(why)
	changed(report)
end

-- The report `id`, or an error.
local function find(id: string): Report
	return M.get(id) or error("that report isn't there any more", 0)
end

--- Runs step `n` of the report `id`, or with no `n` each one not run yet but
--- those that destroy something, which you run one by one. `rev` is the
--- version you read: another one by now isn't what you said yes to. `with` is
--- what you changed in step `n`, like its text. Waits until they're done.
function M.run(id: string, rev: number, n: number?, with: { [string]: any }?)
	store.may_write()
	if with and n == nil then
		error("say which step your change is for", 0)
	end
	local report = find(id)
	if report.rev ~= rev then
		error("the report changed since you opened it: read it again", 0)
	end
	local steps: { Step } = {}
	local before: string?, why_before: string? = nil, nil
	if n then
		local step = report.plan[n]
		if step == nil or step.state == "done" or step.state == "running" then
			error("that step ran already", 0)
		end
		before, why_before = step.state, step.why_not
		table.insert(steps, step)
	else
		for _, step in report.plan do
			if step.state == nil and not step.asked.danger then
				table.insert(steps, step)
			end
		end
	end
	-- All of them at once, so none runs twice when you press again, and the
	-- report keeps them when its job changes it meanwhile.
	for _, step in steps do
		step.state, step.why_not = "running", nil
	end
	changed(report)
	if with then
		-- It may ask another session, and the step mustn't run meanwhile.
		local step = steps[1]
		local ok, why = pcall(function(): any
			change(report, step, with)
			return nil
		end)
		if not ok then
			step.state, step.why_not = before, why_before
			changed(report)
			error(why, 0)
		end
	end
	for _, step in steps do
		run_step(report, step)
	end
end

--- Puts the report `id` away: you're done with it. With `rev`, only that
--- version of it, as one written again since is news.
function M.done(id: string, rev: number?)
	local report = find(id)
	if rev and report.rev ~= rev then
		error("the report changed since you opened it: read it again", 0)
	end
	report.done = true
	changed(report)
end

return M
