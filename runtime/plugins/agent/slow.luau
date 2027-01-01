-- Session methods that may take long, like running a shell action or asking
-- an agent: whoever calls one of another session gives up after a while
-- (the hub's `call`), so these answer in time either with what came of it
-- or with where to ask again, as often as it takes.
--
-- A method made with `method` answers `{ done = true, answer }`,
-- `{ done = true, failed }`, or `{ wait = id }`, and then `slow/wait {id}`
-- answers the same way; `call` does all of it for the asking side.

local greed = require("@greed")
local conversations = require("./conversations")
local registry = require("./registry")

local M = {}

--- How long one call waits for it to be done, in milliseconds: less than
--- the hub's `call` does; how many times `call` asks again before it gives
--- up, which makes it ten minutes (what runs there goes on); and how long
--- what came of it is kept for whoever asks again, in milliseconds. Tests
--- change them.
M.timing = { wait = 20000, tries = 30, keep = 300000 }

type Answer = { done: boolean?, answer: any, failed: string?, wait: string? }
type Running = { came: Answer?, waiting: { greed.Signal } }

local running: { [string]: Running } = {}

-- What came of `r`, waiting `timing.wait` at most; nil when it isn't done yet.
local function came_of(r: Running): Answer?
	if r.came == nil then
		local signal = greed.signal()
		table.insert(r.waiting, signal)
		greed.spawn(function()
			greed.sleep(M.timing.wait)
			signal:send(false)
		end)
		signal:wait()
	end
	return r.came
end

-- Answers for the one called `id`: what came of it, which is then
-- forgotten, or that it goes on.
local function answer_for(id: string, r: Running): Answer
	local came = came_of(r)
	if came == nil then
		return { wait = id }
	end
	running[id] = nil
	return came
end

--- Runs `f` to the end, whoever asked for it waiting or not, and answers as
--- a method may: see the top of this file.
function M.run(f: () -> any): Answer
	-- Not to be guessed: after a restart an id must name nothing.
	local id = greed.hash.random(8)
	local r: Running = { waiting = {} }
	running[id] = r
	greed.spawn(function()
		local ok, came = pcall(f)
		r.came = if ok
			then { done = true, answer = came }
			else { done = true, failed = tostring(came) }
		for _, signal in r.waiting do
			signal:send(true)
		end
		greed.sleep(M.timing.keep)
		running[id] = nil
	end)
	return answer_for(id, r)
end

--- Answers for the one `params.id` names, as `slow/wait` does.
function M.wait(params: any): Answer
	local id = tostring((params or {}).id)
	local r = running[id]
	if r == nil then
		error("that isn't running here any more: its session may have restarted", 0)
	end
	return answer_for(id, r)
end

registry.method("slow/wait", function(request: greed.ControlRequest): any
	conversations.yours(request)
	return M.wait(request.params)
end)

--- Calls a method made with `run`, through `call`, which calls a method
--- and gives its answer or raises why it couldn't. Waits until it's done,
--- and gives what came of it or raises why it failed.
function M.call(call: (method: string, params: any) -> any, method: string, params: any): any
	local got: Answer = call(method, params)
	local tries = 0
	while got.wait do
		tries += 1
		if tries > M.timing.tries then
			error("it still runs there: look at how it goes before you try again", 0)
		end
		got = call("slow/wait", { id = got.wait })
	end
	if got.failed then
		error(got.failed, 0)
	end
	return got.answer
end

return M
