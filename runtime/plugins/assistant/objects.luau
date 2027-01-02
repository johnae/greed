-- Jobs and reports as objects, in the assistant's session: to inspect, act
-- on from anywhere, and ask an agent about.

local greed = require("@greed")
local acp = require("@acp")
local agent = require("@agent")
local core = require("@core")
local ask = require("./ask")
local job_file = require("./job_file")
local jobs = require("./jobs")
local methods = require("./methods")
local reports = require("./reports")

local M = {}

local function job_object(name: string): core.Object
	return { kind = "job", id = `job:{name}`, label = name, value = name }
end

local function report_object(report: reports.Report): core.Object
	return { kind = "report", id = `report:{report.id}`, label = report.title, value = report.id }
end

local function say(why: string?, done: string)
	greed.echo(why or done)
end

--- Adds the kinds and their actions. `show` shows a job or a report.
function M.offer(show: (kind: "job" | "report", key: string) -> ())
	core.objects.kind({
		name = "job",
		doc = "What your assistant keeps an eye on by itself, each a file you said yes to",
		personal = true,
		-- Its notes and log can quote anything its agent read.
		outside = "a job's file, and what its agent noted",
		list = function(): { core.Object }
			local out = {}
			for _, name in jobs.names() do
				table.insert(out, job_object(name))
			end
			return out
		end,
		open = function(key: string)
			show("job", key)
		end,
		get = function(key: string): core.Object?
			return if jobs.read(key) then job_object(key) else nil
		end,
		inspect = function(name: string): { [string]: any }
			local text, _, problem = jobs.read(name)
			local kept = jobs.kept(name)
			return {
				state = jobs.state(name),
				text = text,
				problem = problem,
				looked = if kept.looked then core.time.iso_text(kept.looked) else nil,
				notes = kept.notes,
				log = table.move(kept.log, math.max(#kept.log - 20, 1), #kept.log, 1, {}),
			}
		end,
		relations = function(name: string): { [string]: { core.Object } }
			local out = {}
			for _, report in reports.list() do
				if report.job == name then
					table.insert(out, report_object(report))
				end
			end
			return { reports = out }
		end,
	})

	core.objects.kind({
		name = "report",
		doc = "What your assistant's jobs found, each with what it would do about it",
		personal = true,
		outside = "what an agent found",
		list = function(): { core.Object }
			local out = {}
			for _, report in reports.list() do
				table.insert(out, report_object(report))
			end
			return out
		end,
		open = function(key: string)
			show("report", key)
		end,
		get = function(key: string): core.Object?
			local report = reports.get(key)
			return if report then report_object(report) else nil
		end,
		inspect = function(id: string): { [string]: any }
			local report = reports.get(id) or error("that report is gone", 0)
			local plan = {}
			for _, step in report.plan do
				table.insert(plan, {
					action = step.action,
					id = step.id,
					session = step.session,
					with = step.with,
					why = step.why,
					state = step.state or "waits for the user",
					failed = step.why_not,
				})
			end
			return {
				title = report.title,
				job = report.job,
				text = report.text,
				at = core.time.iso_text(report.changed),
				done = report.done == true,
				plan = plan,
			}
		end,
		relations = function(id: string): { [string]: { core.Object } }
			local report = reports.get(id)
			local about: { core.Object } = {}
			if report then
				for _, step in report.plan do
					local found = if step.session then nil else core.objects.get(step.id)
					if found then
						table.insert(about, found)
					end
				end
			end
			return {
				job = if report then { job_object(report.job) } else {},
				about = about,
			}
		end,
	})

	for _, kind in { "job", "report" } do
		core.actions.action({
			kind = kind,
			name = "open",
			doc = "Show it",
			run = function(target: core.Target)
				show(kind :: any, target.value)
			end,
		})
		core.actions.set_default(kind, "open")
	end

	core.actions.action({
		kind = "report",
		name = "put away",
		doc = "You're done with it",
		offers = function(target: core.Target): boolean
			local report = reports.get(target.value)
			return report ~= nil and not report.done
		end,
		yours = true,
		run = function(target: core.Target)
			reports.done(target.value)
		end,
	})

	-- What can be done to a job, in the states it suits.
	local function act(
		name: string,
		doc: string,
		states: { string },
		run: (name: string) -> string?,
		done: string
	)
		core.actions.action({
			kind = "job",
			name = name,
			doc = doc,
			danger = if name == "remove" then true else nil,
			-- Which jobs run is yours to say: an agent's asks you every time.
			sends = function()
				return true
			end,
			offers = function(target: core.Target): boolean
				return table.find(states, jobs.state(target.value)) ~= nil
			end,
			run = function(target: core.Target)
				say(run(target.value), `{target.value} {done}`)
			end,
		})
	end
	act("pause", "Pause it", { "on", "running" }, jobs.pause, "is paused")
	act("resume", "Go on with it", { "paused" }, jobs.resume, "goes on")
	act("run now", "Have it look now", { "on" }, jobs.run_now, "looks now")
	act("stop", "Stop it; you can start it again", {
		"on",
		"running",
		"paused",
		"changed",
	}, jobs.stop, "is stopped")
	act("remove", "Remove it, with its notes and log", {
		"new",
		"stopped",
		"over",
		"changed",
		"paused",
		"on",
	}, jobs.remove, "is gone")
	core.actions.action({
		kind = "job",
		name = "edit",
		doc = "Open its file; once changed, it waits for your yes",
		run = function(target: core.Target)
			greed.open(jobs.path(target.value) :: string)
		end,
	})
	core.actions.action({
		kind = "job",
		name = "last run",
		doc = "Show what its agent did the last time",
		offers = function(target: core.Target): boolean
			return jobs.last_run(target.value) ~= nil
		end,
		run = function(target: core.Target)
			local s = jobs.last_run(target.value)
			if s then
				acp.show(s)
			end
		end,
	})
end

-- The templates in `dir`, by name.
local function templates_in(dir: string, out: { [string]: string })
	local entries: { greed.DirEntry } = greed.fs.list(dir) or {}
	for _, entry in entries do
		local name = string.match(entry.name, "^(.+)%.md$")
		local text = if name then greed.fs.read(`{dir}/{entry.name}`) else nil
		if name and text then
			out[name] = text
		end
	end
end

--- The templates to start a job from: the ones Greed has, and yours in your
--- config's `jobs` folder, which come before its own of the same name.
function M.templates(): { [string]: string }
	local out: { [string]: string } = {}
	local own = greed.plugin.dirs().assistant
	if own then
		templates_in(`{own}/templates`, out)
	end
	local config = greed.fs.dirs().config
	if config then
		templates_in(`{config}/jobs`, out)
	end
	return out
end

-- How a job is written, for the agent that writes one.
local FORMAT = [=[
A job is Markdown: settings between two lines of ---, then the instructions in plain words, written to
the agent that does it, which starts each time with nothing else.
- every: how often Greed looks, "5m", "2h", or at times: "day at 08:00", "weekday at 9 and 16:00".
- until: when it's over, like "friday 17:00"; leave it out for one that goes on.
- watch: a list of searches (search_everywhere takes the same: in:chat, in:mail, in:notes, words, from:,
  is:unread...). An agent wakes only when one finds something new. Without watch it runs each time.
- may: a list of actions it may do without asking, on what woke it, as KIND.ACTION (mail.archive,
  chat-message.react), or commands by how they start ("run kubectl describe"). Commands that only look
  run anyway (git log, kubectl get and logs, gh and glab's lists and views, journalctl); what Greed doesn't
  know does is turned down, as nobody is there to ask. How things are set up (kubectl describe, or get
  with -o yaml) needs allowing, as passwords can be in it. Leave it out unless the user asks for it, or the job
  can't look without a command: everything else it can suggest.
- agent, model: which agent does it, greed or claude, and its model. Leave them out unless the user asks.]=]

--- Adds the tools the assistant sets jobs up with.
function M.offer_tools()
	local object = agent.schema.object
	agent.tool({
		name = "jobs",
		description = "The user's jobs: what you keep an eye on for them by yourself and report on, how "
			.. "each is doing, templates to start from, and how one is written. For when they want "
			.. "something watched, checked regularly, or done on its own",
		input = object({}),
		run = function(): any
			local out = {}
			for _, name in jobs.names() do
				local text = jobs.read(name)
				table.insert(out, { name = name, state = jobs.state(name), text = text })
			end
			return {
				format = FORMAT,
				jobs = greed.json.array(out),
				templates = M.templates(),
				note = "job_start writes and starts one; pause, stop and the like are its object's "
					.. "actions (job:NAME), with suggest_action",
			}
		end,
	})
	agent.tool({
		name = "job_start",
		group = "suggesting",
		kind = "execute",
		-- The user reads the whole job and decides.
		reviews = true,
		description = "Write a job (see jobs for how) and ask the user to start it, or change one: they "
			.. "see all of it and say yes or no. Try its watch searches first, and ask the user what "
			.. "you can't know, like which room or until when, before this",
		input = object({
			name = { type = "string", description = "Short, letters, digits and -, like on-duty" },
			text = { type = "string", description = "The whole file" },
		}, { "name", "text" }),
		run = function(args): any
			local name, text = tostring(args.name), tostring(args.text)
			local job, why = job_file.parse(name, text)
			if job == nil then
				error(why or "it can't be read", 0)
			end
			local _, _, missing = ask.agent(job)
			if missing then
				error(`agent: {missing}`, 0)
			end
			for _, query in job.watch do
				local _, troubles = core.everywhere.search(query, 1)
				if #troubles > 0 then
					error(`watch: {query}: {table.concat(troubles, "; ")}`, 0)
				end
			end
			local old = jobs.read(name)
			if not core.actions.agreed(M.question(job, text, old ~= nil)) then
				return "the user turned it down: nothing was kept"
			end
			why = jobs.write(name, text) or jobs.start(name, job_file.sign(text))
			if why then
				error(why, 0)
			end
			return `{name} runs now. The user gets its reports with "assistant" in Greed or on the page`
		end,
	})
end

--- What asks you whether `job`, written as `text`, may start.
function M.question(job: job_file.Job, text: string, changes: boolean): core.Question
	local actions, commands = job_file.alone(job)
	local without: { string } = {}
	if #actions > 0 then
		table.insert(without, `on what it finds new: {table.concat(actions, ", ")}`)
	end
	if #commands > 0 then
		table.insert(without, `any command starting with: {table.concat(commands, ", ")}`)
	end
	local alone = if #without > 0 then `Without asking you, {table.concat(without, "; ")}` else nil
	return {
		title = `{if changes then "Change" else "Start"} the job {job.name}?`,
		why = `It looks {job_file.when(job)}, and reports to you`,
		warning = alone,
		shows = text,
		language = "markdown",
		notice = "Your assistant has a job to start",
		choices = {
			{ key = "y", name = if changes then "Change it" else "Start it" },
			{ key = "n", name = "Not now", refuses = true },
		},
	}
end

--- What the assistant has, for its session's status.
M.overview = methods.overview

return M
