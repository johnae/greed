-- A job as it's written: a Markdown file, the instructions in plain words
-- under a few lines Greed reads itself:
--
--     ---
--     every: 5m
--     until: friday 17:00
--     watch:
--       - in:chat "@onduty"
--       - in:mail is:unread from:alerts
--     may:
--       - chat-message.react
--       - run kubectl describe
--     ---
--     Look at the cluster before you tell me anything.
--
-- There's no code in one: what it watches are searches Greed runs, and
-- what it may do alone are actions by name, and commands by how they start.

local greed = require("@greed")
local core = require("@core")

local dates = core.dates

local M = {}

--- The shortest time between two looks, in seconds.
M.SHORTEST = 60

--- How often one without `every` looks.
M.EVERY = "15m"

--- A job: how often it looks (`seconds` apart, or `at` times on the days
--- it `repeats`), until when, the searches it watches, the actions it may do
--- alone (`kind.action`, or `run` and how a command starts, which `commands`
--- has without the `run`), the agent that does it and its model, when not
--- the assistant's usual ones, and its instructions.
export type Job = {
	name: string,
	every: string,
	seconds: number?,
	repeats: any?,
	at: { string },
	["until"]: string?,
	watch: { string },
	may: { string },
	commands: { string },
	agent: string?,
	model: string?,
	text: string,
}

local LISTS = { watch = true, may = true }
local LINES = { every = true, ["until"] = true, name = true, agent = true, model = true }

-- `text` without the quotes around all of it. A search keeps the ones in it.
local function plain(text: string): string
	local trimmed = core.text.trim(text)
	return string.match(trimmed, "^'(.*)'$") or trimmed
end

-- Programs that run what they're given, or do too many things to allow by
-- their name alone.
local TOO_WIDE: { [string]: boolean } = {}
for _, name in
	{
		"docker",
		"podman",
		"find",
		"awk",
		"ssh",
		"curl",
		"git",
		"jj",
		"kubectl",
		"helm",
		"gh",
		"glab",
		"aws",
		"az",
		"gcloud",
		"npm",
		"cargo",
		"psql",
		"systemctl",
		"terraform",
		"tofu",
	}
do
	TOO_WIDE[name] = true
end

-- Why a job can't be allowed the commands that start with `start`, or nil.
local function not_to_allow(start: string): string?
	local words = string.split(start, " ")
	for _, word in words do
		if not string.match(word, "^[%w%._%-/=:]+$") then
			return `"{word}" can't be in how a command starts`
		end
	end
	local name = words[1]
	if core.risk.runs_anything(name) then
		return `{name} runs anything it's given`
	elseif #words == 1 and TOO_WIDE[core.risk.program(words)] then
		return `say which commands of {name}, like "run {name} version"`
	end
	local risky = core.risk.of(start)
	return if risky then `it {risky}, which always needs the user's yes` else nil
end

--- Whether `name` can be a job's: letters, digits, - and _.
function M.is_name(name: any): boolean
	return type(name) == "string" and #name <= 60 and string.match(name, "^[%w%-_]+$") ~= nil
end

--- When `text` ("friday 17:00", "2026-11-03") is, in seconds since 1970: the
--- end of the day when it has no time. Nil when it can't be read.
function M.ends(text: string): number?
	local said = dates.read_words(text)
	local date = said.date
	if date == nil or core.text.trim(said.text) ~= "" then
		return nil
	end
	return dates.moment(date, said.time or "23:59")
end

--- The job `name` as `text` writes it; nil and why it can't be read.
function M.parse(name: string, text: string): (Job?, string?)
	if not M.is_name(name) then
		return nil, "a job's name is letters, digits, - and _"
	end
	local front, body = string.match(text, "^%-%-%-[ \t]*\n(.-)\n%-%-%-[ \t]*\n?(.*)$")
	if front == nil or body == nil then
		return nil, "a job starts with its settings between two lines of ---"
	end
	local said: { [string]: string } = {}
	local lists: { [string]: { string } } = { watch = {}, may = {} }
	local list: { string }? = nil
	for line in string.gmatch(front .. "\n", "([^\n]*)\n") do
		local item = string.match(line, "^%s*%-%s+(.+)$")
		local key, value = string.match(line, "^(%a+):%s*(.-)%s*$")
		if string.match(line, "^%s*$") or string.match(line, "^%s*#") then
			continue
		elseif item and list then
			table.insert(list, plain(item))
		elseif key and value and LISTS[key] then
			list = lists[key]
			if value ~= "" and value ~= "[]" then
				table.insert(lists[key], plain(value))
			end
		elseif key and value and LINES[key] then
			list = nil
			if value ~= "" then
				said[key] = plain(value)
			end
		else
			return nil,
				`"{core.text.trim(line)}": a job has every, until, watch, may, agent and model`
		end
	end
	local job: Job = {
		name = name,
		every = said.every or M.EVERY,
		at = {},
		["until"] = said["until"],
		watch = lists.watch,
		may = lists.may,
		commands = {},
		agent = said.agent,
		model = said.model,
		text = core.text.trim(body),
	}
	if job.text == "" then
		return nil, "it has no instructions under its settings"
	end
	local seconds = core.time.seconds(job.every)
	if seconds then
		if seconds < M.SHORTEST then
			return nil, `every: {job.every} is too often, a minute is the least`
		end
		job.seconds = seconds
	else
		local when = dates.read_words(`every {job.every}`)
		if when.every == nil or #when.times == 0 or core.text.trim(when.text) ~= "" then
			return nil,
				`every: "{job.every}" isn't like "10m", "2h", "day at 08:00" or "weekday at 9 and 16:00"`
		elseif dates.counted(when.every) then
			return nil, `every: "{job.every}" has to name days, like "day" or "monday"`
		end
		job.repeats, job.at = when.every, when.times
	end
	local until_text = job["until"]
	if until_text and M.ends(until_text) == nil then
		return nil, `until: "{until_text}" isn't a day or a time, like "friday 17:00"`
	end
	for _, action in job.may do
		local start = string.match(action, "^run%s+(.+)$")
		if start then
			start = string.gsub(core.text.trim(start), "%s+", " ")
			local why = not_to_allow(start)
			if why then
				return nil, `may: "{action}": {why}`
			end
			table.insert(job.commands, start)
			continue
		end
		if action == "editor.run" then
			return nil, `may: "{action}": say how the commands start, like "run kubectl describe"`
		elseif not string.match(action, "^[%w%-]+%.[%w%- ]+$") then
			return nil,
				`may: "{action}" isn't an action, like "mail.archive", or a command, like "run kubectl describe"`
		end
	end
	return job, nil
end

--- What `job` may do without asking: the actions, and how the commands start.
function M.alone(job: Job): ({ string }, { string })
	local actions: { string } = {}
	for _, one in job.may do
		if not string.match(one, "^run%s") then
			table.insert(actions, one)
		end
	end
	return actions, job.commands
end

--- What tells `text` from another version of it.
function M.sign(text: string): string
	return greed.hash.sha256(text)
end

--- When `job` looks, in words: "every 5m until friday 17:00".
function M.when(job: Job): string
	return `every {job.every}{if job["until"] then ` until {job["until"]}` else ""}`
end

--- The latest of `job`'s times that has come by `now`, as "2026-11-03 08:00",
--- for one that looks at times of the day; nil when none came today.
function M.slot(job: Job, now: number): string?
	local today = os.date("%Y-%m-%d", now) :: string
	local clock = os.date("%H:%M", now) :: string
	if job.repeats == nil or not dates.falls_on(today, job.repeats) then
		return nil
	end
	local latest: string? = nil
	for _, time in job.at do
		if time <= clock and (latest == nil or time > latest) then
			latest = time
		end
	end
	return if latest then `{today} {latest}` else nil
end

-- How many days ahead the next time of a job is looked for.
local AHEAD = 400

--- The next time of `job` after `now`, both in seconds since 1970. Nil for one
--- that looks at an interval.
function M.next_time(job: Job, now: number): number?
	local date = os.date("%Y-%m-%d", now) :: string
	local after = os.date("%H:%M", now) :: string
	if job.repeats == nil then
		return nil
	end
	for _ = 1, AHEAD do
		local first: string? = nil
		if dates.falls_on(date, job.repeats) then
			for _, time in job.at do
				if time > after and (first == nil or time < first) then
					first = time
				end
			end
		end
		if first then
			return dates.moment(date, first)
		end
		date, after = dates.add_days(date, 1), ""
	end
	return nil
end

return M
