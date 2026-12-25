-- Timers and recurring checks Greed's own agent sets itself: after a
-- while, or every so often, it's woken with what it said to do, in a turn
-- of its own or at its next step while it works. Each shows in its
-- session as work running in the background until it's done or stopped,
-- and none of them outlives the editor.
--
-- What else runs in the background for it, commands it left running and
-- helpers it didn't wait for, comes from their own tools (`shell_run`,
-- `subagent`); `background` lists it all and `background_stop` stops it.

local greed = require("@greed")
local core = require("@core")
local agent = require("@agent")
local session = require("./session")
local native = require("./native")

type Session = session.Session
type Task = session.Task

local M = {}

--- The shortest a recurring check may wait between wakes, in seconds.
M.SHORTEST = 60

--- The longest a timer or a check may wait, in seconds: a day.
M.LONGEST = 24 * 60 * 60

greed.option.define({
	name = "agent-notify-desktop",
	doc = "Whether what an agent tells you with its notify tool shows on the desktop too, besides the status line and a followed Matrix room",
	default = true,
})

agent.group(
	"background",
	"Work that goes on while you do something else: timers and recurring checks that wake you, "
		.. "and listing and stopping what runs in the background"
)

-- The session of Greed's agent calling, or an error for anyone else.
local function caller(): Session
	local s = native.calling()
	if s == nil or not session.wakes(s) then
		error("only Greed's own agent can be woken; other agents have their own timers", 0)
	end
	return s
end

-- The `seconds` argument as a number in range, or an error.
local function seconds(value: any, shortest: number): number
	local n = tonumber(value)
	if n == nil or n < shortest or n > M.LONGEST then
		error(`seconds is in seconds, from {shortest} to {M.LONGEST}`, 0)
	end
	return n
end

-- Waits `ms` unless `task` is stopped first; whether it's still going.
local function wait(task: Task, s: Session, ms: number): boolean
	local left = ms
	-- In steps, so a stopped task or a closed session ends it soon.
	while left > 0 and task.ended == nil and s.status ~= "exited" do
		local step = math.min(left, 1000)
		greed.sleep(step)
		left -= step
	end
	return task.ended == nil and s.status ~= "exited"
end

local function duration(s: number): string
	return core.time.duration(s * 1000, true)
end

--- Wakes `s` after `after` seconds with `why`, as a task of its; the task.
function M.wake_in(s: Session, after: number, why: string): Task
	local task = session.start_task(s, {
		kind = "timer",
		description = `wake in {duration(after)}: {why}`,
		-- Stopping ends the task, which `wait` sees.
		stop = function() end,
	})
	greed.spawn(function()
		if wait(task, s, after * 1000) then
			session.end_task(s, task, "completed")
			session.wake(s, `The timer you set {duration(after)} ago went off: {why}`, `⏰ {why}`)
		elseif task.ended == nil then
			session.end_task(s, task, "stopped", "its session ended")
		end
	end)
	return task
end

--- Wakes `s` every `every` seconds with `why`, `times` times or for a day
--- (`LONGEST`), unless stopped, as a task of its; the task.
function M.wake_every(s: Session, every: number, why: string, times: number?): Task
	local task = session.start_task(s, {
		kind = "recurring",
		description = `every {duration(every)}: {why}`,
		stop = function() end,
	})
	-- Each wake is a turn the model is paid for: none goes on forever.
	local most = times or math.max(1, M.LONGEST // every)
	greed.spawn(function()
		local n = 0
		while n < most and wait(task, s, every * 1000) do
			n += 1
			local of = ` ({n} of {most})`
			task.summary = `woke {n} {if n == 1 then "time" else "times"}`
			session.wake(s, `Your check every {duration(every)}{of}: {why}`, `⏰ {why}{of}`)
		end
		if task.ended == nil then
			session.end_task(
				s,
				task,
				if s.status == "exited" then "stopped" else "completed",
				task.summary
			)
		end
	end)
	return task
end

-- `task` as the background tools give it back.
local function described(task: Task): { [string]: any }
	return {
		id = task.id,
		kind = task.kind,
		description = task.description,
		state = task.state,
		summary = task.summary,
		running_for = duration(((task.ended or greed.now()) - task.started) // 1000),
	}
end

agent.tool({
	name = "wake_in",
	group = "background",
	description = "Be woken after `seconds` with `why`: in a turn of your own, or at your next step if "
		.. "you're working then. For checking back on something later (a deploy, a slow job) "
		.. "instead of waiting for it. Gives the timer's id, for background_stop",
	input = agent.schema.object({
		seconds = { type = "number", description = `How long to wait, up to {M.LONGEST}` },
		why = {
			type = "string",
			description = "What to do when it goes off, as you'd tell yourself",
		},
	}, { "seconds", "why" }),
	run = function(args)
		local s = caller()
		local after = seconds(args.seconds, 1)
		local task = M.wake_in(s, after, tostring(args.why))
		return { id = task.id, note = `You'll be woken in {duration(after)}` }
	end,
})

agent.tool({
	name = "wake_every",
	group = "background",
	description = "Be woken every `seconds` with `why`, `times` times or for a day, unless stopped "
		.. "(background_stop): for keeping an eye on something, like a pipeline or a queue. "
		.. `At least {M.SHORTEST} seconds apart. Gives its id`,
	input = agent.schema.object({
		seconds = { type = "number", description = `How long between wakes, at least {M.SHORTEST}` },
		why = {
			type = "string",
			description = "What to do each time, as you'd tell yourself; say when to stop",
		},
		times = {
			type = "number",
			description = "How many times at most; without it, as many as fit in a day",
		},
	}, { "seconds", "why" }),
	run = function(args)
		local s = caller()
		local every = seconds(args.seconds, M.SHORTEST)
		local times = tonumber(args.times)
		if times and times < 1 then
			error("times is at least 1", 0)
		end
		local task = M.wake_every(s, every, tostring(args.why), times)
		return { id = task.id, note = `You'll be woken every {duration(every)}` }
	end,
})

agent.tool({
	name = "background",
	group = "background",
	description = "What you have running in the background: timers, recurring checks, commands you "
		.. "left running and helpers you didn't wait for, with what each is and how long it's run",
	input = agent.schema.object({}),
	run = function()
		local s = caller()
		local out = {}
		for _, task in session.running_tasks(s) do
			table.insert(out, described(task))
		end
		return { running = greed.json.array(out) }
	end,
})

agent.tool({
	name = "background_stop",
	group = "background",
	description = "Stop something you have running in the background, by the id background gives",
	input = agent.schema.object({ id = { type = "string" } }, { "id" }),
	run = function(args)
		local s = caller()
		for _, task in session.running_tasks(s) do
			if task.id == args.id then
				local ok, why = session.stop_task(s, task, "by the agent it was helping")
				if not ok then
					error(`couldn't stop it: {why}`, 0)
				end
				return described(task)
			end
		end
		error(`nothing with id {args.id} runs in the background; background lists what does`, 0)
	end,
})

-- The key of what an agent told you in `s`, for core.attention.
local function told_key(s: Session): string
	return `agent-told:{s.id}`
end

--- Tells you `text` from agent session `s` (or an agent elsewhere, with
--- nil) so it gets your attention: the status line and the hub list it, it
--- shows on the desktop, and the transcript and a followed Matrix room say
--- it, the room with a notification. It stays listed until you look at the
--- session or write to it (`seen`).
function M.notify(s: Session?, text: string)
	local label = if s then s.name else "An agent"
	local key = if s then told_key(s) else `agent-told:{os.time()}`
	if s then
		table.insert(s.entries, { kind = "note", text = `🔔 {text}`, notify = true })
		s.changed()
	end
	core.attention.set(key, { label = label, reason = text, tell = true })
	local body = core.text.clip(text, 200)
	greed.client.notify(label, body)
	if greed.option.get("agent-notify-desktop") ~= false then
		core.desktop.notify(label, body)
	end
end

--- You've seen what the agent in `s` told you: it's no longer listed.
function M.seen(s: Session)
	core.attention.set(told_key(s), nil)
end

agent.tool({
	name = "notify",
	group = "background",
	description = "Get the user's attention with a short message: their status line, a desktop "
		.. "notification and, when they follow you in Matrix, a notification on their phone. Your "
		.. "answers don't notify them, so use this when something they asked to hear about happens "
		.. "(a check finds what it watched for, a long job fails), not for progress",
	input = agent.schema.object({
		text = { type = "string", description = "What happened, in a sentence" },
	}, { "text" }),
	run = function(args)
		local text = core.text.trim(tostring(args.text or ""))
		if text == "" then
			error("notify needs text, what happened", 0)
		end
		M.notify(native.calling(), text)
		return "the user was told"
	end,
})

return M
