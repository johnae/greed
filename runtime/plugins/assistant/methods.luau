-- What other sessions, and the page, get of the assistant: what it has for
-- you, and doing something about it. Session methods, for you alone:
--
--   assistant/overview                 its name, jobs and reports, as its
--                                      session's status has them too
--   assistant/report {id}              a report, whole; `changes` says that
--                                      `run` takes `with`
--   assistant/run {id, rev, step?, with?}
--                                      runs a step of its plan, or all of it;
--                                      `with` is what you changed in the one,
--                                      like its text. May take long (the agent
--                                      plugin's slow.luau)
--   assistant/done {id, rev, useless?} puts a report away; a useless one the
--                                      job's agent hears of
--   assistant/job {name}               a job: its text, log and notes
--   assistant/job-do {name, what, sign?}
--                                      starts (the text you saw, by its
--                                      `sign`), pauses, resumes, stops, runs
--                                      or removes one

local greed = require("@greed")
local agent = require("@agent")
local job_file = require("./job_file")
local jobs = require("./jobs")
local reports = require("./reports")

local M = {}

-- How many lines of a job's log go along, and reports you're done with.
local LOG = 30
local DONE = 10

--- A job in a list.
export type JobLine = {
	name: string,
	state: string,
	when: string?,
	looked: number?,
	next: number?,
	failing: boolean?,
	last: string?,
	problem: string?,
}

--- A report in a list: `open` is how many steps of its plan wait for you.
export type ReportLine = {
	id: string,
	title: string,
	job: string,
	at: number,
	open: number,
	done: boolean?,
}

export type Overview = { name: string, jobs: { JobLine }, reports: { ReportLine } }

local function job_line(name: string): JobLine
	local _, job, why = jobs.read(name)
	local kept = jobs.kept(name)
	local last: string? = nil
	for i = #kept.log, 1, -1 do
		local entry = kept.log[i]
		if entry.what == "done" and entry.text ~= "" then
			last = entry.text
			break
		end
	end
	return {
		name = name,
		state = jobs.state(name),
		when = if job then job_file.when(job) else nil,
		-- One that runs at set times says when it runs next instead.
		looked = if job and job.seconds then kept.looked else nil,
		next = jobs.next_look(name),
		failing = if jobs.failing(name) then true else nil,
		last = last,
		problem = why,
	}
end

--- What the assistant, called `name`, has now.
function M.overview(name: string): Overview
	local lines: { JobLine } = {}
	for _, job in jobs.names() do
		table.insert(lines, job_line(job))
	end
	local shown: { ReportLine } = {}
	local done = 0
	for _, report in reports.list() do
		if report.done then
			done += 1
			if done > DONE then
				continue
			end
		end
		local open = 0
		for _, step in report.plan do
			open += if step.state == nil then 1 else 0
		end
		table.insert(shown, {
			id = report.id,
			title = report.title,
			job = report.job,
			at = report.changed,
			open = open,
			done = report.done,
		})
	end
	return { name = name, jobs = greed.json.array(lines), reports = greed.json.array(shown) }
end

local function job_whole(name: string): { [string]: any }
	local text, _, why = jobs.read(name)
	if text == nil then
		error(`there's no job {name}`, 0)
	end
	local kept = jobs.kept(name)
	local from = math.max(#kept.log - LOG + 1, 1)
	local line: { [string]: any } = job_line(name) :: any
	line.text = text
	line.path = jobs.path(name)
	line.sign = job_file.sign(text)
	line.problem = why
	line.notes = greed.json.array(kept.notes)
	line.log = greed.json.array(table.move(kept.log, from, #kept.log, 1, {}))
	local last = jobs.last_run(name)
	line.run = if last then require("@acp").remote.id(last) else nil
	return line
end

local DO: { [string]: (name: string, sign: string) -> string? } = {
	start = jobs.start,
	pause = jobs.pause,
	resume = jobs.resume,
	stop = jobs.stop,
	run = jobs.run_now,
	remove = jobs.remove,
}

--- What answers each method, by its name after `assistant/`.
M.answers = {} :: { [string]: (params: { [string]: any }) -> any }

--- Adds the methods; `check` fails for who may not call them, and `name`
--- gives what the assistant is called.
function M.offer(check: (request: greed.ControlRequest) -> (), name: () -> string)
	local function method(called: string, answer: (params: { [string]: any }) -> any)
		M.answers[called] = answer
		agent.method(`assistant/{called}`, function(request: greed.ControlRequest): any
			check(request)
			return answer(request.params or {})
		end)
	end
	method("overview", function()
		return M.overview(name())
	end)
	method("report", function(params)
		local report = reports.get(tostring(params.id))
		if report == nil then
			error("that report isn't there any more", 0)
		end
		-- An older one would run a step as its agent wrote it, whatever you
		-- made of it.
		local out: any = table.clone(report)
		out.changes = true
		return out
	end)
	method("run", function(params)
		local step = tonumber(params.step)
		if params.step ~= nil and step == nil then
			-- Without one, it's all of them.
			error("step is a number", 0)
		elseif params.with ~= nil and type(params.with) ~= "table" then
			error("with is what you changed, by name", 0)
		end
		return agent.slow.run(function(): any
			reports.run(tostring(params.id), tonumber(params.rev) or 0, step, params.with)
			return reports.get(tostring(params.id))
		end)
	end)
	method("done", function(params)
		local report = reports.get(tostring(params.id))
		reports.done(tostring(params.id), tonumber(params.rev) or 0)
		if report and params.useless == true and jobs.read(report.job) then
			jobs.note(report.job, `The user had no use for the report "{report.title}".`)
		end
		return true
	end)
	method("job", function(params)
		return job_whole(tostring(params.name))
	end)
	method("job-do", function(params)
		local act = DO[tostring(params.what)]
		if act == nil then
			error(`a job can't {tostring(params.what)}`, 0)
		end
		local name, sign = tostring(params.name), tostring(params.sign)
		local text = jobs.read(name)
		if params.what == "remove" and text and job_file.sign(text) ~= sign then
			error("the job changed since you opened it: read it again", 0)
		end
		local why = act(name, sign)
		if why then
			error(why, 0)
		end
		return true
	end)
end

return M
