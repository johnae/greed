-- Runnable blocks in Markdown: a fenced block whose language has a runner
-- (```` ```sh ````, ```` ```python ````, ```` ```luau ````, ```` ```http ````)
-- runs when you ask, and its output is saved in a `result` block right
-- under it, so the file shows it anywhere and a diff shows what changed.
-- Running it again replaces the result.
--
--   space m r   run the block under the cursor (enter on its fence too)
--   space m R   run every block in the file, in order, asking before
--               each one not marked safe=true
--   space m c   clear the block's result; :blocks-results-clear for all
--   space m s   stop the block running under the cursor
--   space m k   run the blocks marked safe=true again, to see what changed
--
-- A result that comes out different from the run before shows how: the
-- new lines marked, the old ones struck out under them, until the block
-- runs again or its result is edited. `drift-ignore=REGEX` leaves out what
-- differs every run, like a timestamp.
--
-- Nothing runs when a file opens. The first time you run a block in a file
-- Greed asks whether to: y for now, a to always trust that file. Files you
-- trust, and those whose front matter says `greed: run`, show a run button
-- on each block. Agents run blocks only in files you trust, and only as
-- they were when you last ran them or trusted the file, so a block an
-- agent rewrote waits for you to run it first. So do blocks that run by
-- themselves (choices as a file opens, a pick's `when=`): a block changed
-- from outside waits, and what you change yourself and save runs.
--
-- Options go in the info string: `id=NAME` names a block's result, and
-- `input=NAME` gives another block that result (on stdin, or as `input` in
-- Luau), running the named block first if it has no result yet, or every
-- time with `rerun=true`. `dir=PATH` runs a program elsewhere than the
-- file's folder, and `timeout=SECONDS` stops it after that long.
-- `safe=true` says running a block changes nothing: only those run without
-- asking when you didn't press them, as an input or in run all. Add a
-- language from Luau:
--
--     require("@blocks").runner("lua", require("@blocks").program({ "lua", "-e" }))

local greed = require("@greed")
local core = require("@core")
local parse = require("@self/parse")
local runners = require("@self/runners")
local links = require("@self/links")
local terminals = require("@self/terminals")
local markdown = require("@markdown")
local scene = require("@scene")
local shell = require("@shell")

type Block = parse.Block
export type Run = runners.Run
export type Outcome = runners.Outcome

local M = {}

--- Makes blocks in a language run, e.g.
--- `runner("lua", program({ "lua", "-e" }))`; see runners.luau.
M.runner = runners.add
--- A runner for a program taking code as its last argument.
M.program = runners.program
M.runners = runners
M.parse = parse

greed.option.define({
	name = "blocks-max-lines",
	doc = "The most lines of output a block's result keeps; the rest is cut",
	default = 1000,
})

greed.option.define({
	name = "blocks-stream",
	doc = "Show a block's output under it as it comes, not only once it's done; a block's stream=false turns it off for that one",
	default = true,
})

-- Trust: the files whose blocks may run, kept one path a line in the data
-- folder, and those allowed until the editor quits.
local data = greed.fs.dirs().data
local trust_file = data and `{data}/blocks-trusted`
local trusted: { [string]: boolean } = {}
local allowed_now: { [string]: boolean } = {}

local function load_trusted()
	local text = trust_file and greed.fs.read(trust_file)
	for path in string.gmatch(text or "", "[^\n]+") do
		trusted[path] = true
	end
end
load_trusted()

local function save_trusted()
	if trust_file == nil then
		return
	end
	local paths = {}
	for path in trusted do
		table.insert(paths, path)
	end
	table.sort(paths)
	-- This plugin's own record, whichever plugin asked to trust a file.
	local file = trust_file :: string
	greed.vouch(function()
		greed.fs.write(file, table.concat(paths, "\n") .. "\n")
	end)
end

-- The buffer's file, if it has one and is still open.
local function path_of(buffer: greed.Buffer): string?
	return if buffer:valid() then buffer:path() else nil
end

--- Whether blocks in `buffer` may run without asking: its file is trusted
--- or allowed for now, or it has no file (you wrote it here).
function M.trusted(buffer: greed.Buffer): boolean
	local path = path_of(buffer)
	return path == nil or trusted[path] == true or allowed_now[path] == true
end

-- What you let run, block by block: for each file, the blocks (their info
-- string and code) as they were when you ran one yourself or trusted the
-- file. Agents run only those, so one that rewrote a block, in the buffer
-- or on disk, can't run it. Kept in the data folder as JSON.
local approved_file = data and `{data}/blocks-approved.json`
local approved: { [string]: { [string]: boolean } } = {}

local function load_approved()
	local text = approved_file and greed.fs.read(approved_file)
	local ok, saved = pcall(greed.json.decode, text or "{}")
	for path, texts in (if ok and type(saved) == "table" then saved else {}) :: { [string]: any } do
		approved[path] = {}
		for _, block in texts do
			approved[path][block] = true
		end
	end
end
load_approved()

local function save_approved()
	if approved_file == nil then
		return
	end
	local out: { [string]: { string } } = {}
	for path, texts in approved do
		local list = {}
		for text in texts do
			table.insert(list, text)
		end
		out[path] = list
	end
	local file = approved_file :: string
	greed.vouch(function()
		greed.fs.write(file, greed.json.encode(out))
	end)
end

--- Whether `text`, something the file `key` runs (a block, a board's card),
--- is as you last let it run. Keys are files' paths, or a plugin's own
--- name for what it runs from one (`board:PATH`).
function M.approved(key: string, text: string): boolean
	local known = approved[key]
	return known ~= nil and known[text] == true
end

--- Whether anything from `key` was ever let run.
function M.known(key: string): boolean
	return approved[key] ~= nil
end

--- Lets `texts` from `key` run as they are now. With `current`, what's
--- there now, what was let run before and isn't there any more goes.
function M.approve(key: string, texts: { string }, current: { string }?)
	local now: { [string]: boolean }? = nil
	if current then
		local set: { [string]: boolean } = {}
		for _, text in current do
			set[text] = true
		end
		now = set
	end
	local kept: { [string]: boolean } = {}
	for text in approved[key] or {} :: { [string]: boolean } do
		if now == nil or now[text] then
			kept[text] = true
		end
	end
	for _, text in texts do
		kept[text] = true
	end
	approved[key] = kept
	save_approved()
end

--- Asks whether to run `shown`, unless `text` from `key` is as you last
--- let it run: `y` runs it now, `a` always (`approve`). With `confirm`, a
--- question of its own, it asks that every time, `y` running it. Only a
--- key pressed answers, never one a plugin feeds. Whether it may run.
function M.ask(key: string, text: string, shown: string, confirm: string?): boolean
	local approved = M.approved(key, text)
	if approved and not confirm then
		return true
	end
	greed.echo(
		if confirm
			then `{confirm} y yes{if approved then "" else ", a always"}, n no`
			else `run \`{shown}\`? y yes, a always, n no`
	)
	local answer = greed.next_key()
	greed.echo("")
	if answer == "a" and not approved then
		M.approve(key, { text })
	elseif answer ~= "y" then
		greed.echo("nothing ran")
		return false
	end
	return true
end

--- Whether the edits to `buffer` since it was read are all yours: none an
--- agent made, and it wasn't read again after its file changed outside.
--- What you wrote yourself is let run as it is when you save it.
function M.yours(buffer: greed.Buffer): boolean
	return #buffer:history({ author = "agent", limit = 1 }) == 0
		and #buffer:history({ author = "external", limit = 1 }) == 0
end

--- A block as it's approved (`approved`, `approve`): what it runs as and
--- its code.
local function block_text(
	buffer: greed.Buffer,
	block: { info: string, code_from: number, code_to: number }
): string
	return block.info .. "\n" .. buffer:slice(block.code_from, block.code_to)
end
M.text = block_text

-- The block named `id` in `buffer`.
local function named(buffer: greed.Buffer, id: string): Block?
	for _, block in parse.blocks(buffer) do
		if block.opts.id == id then
			return block
		end
	end
	return nil
end

-- `block` and the blocks it takes input from, and theirs, in `buffer`.
local function with_inputs(buffer: greed.Buffer, block: Block): { Block }
	local list: { Block } = { block }
	local seen: { [string]: boolean } = {}
	local i = 1
	while list[i] do
		local id = list[i].opts.input
		if id and not seen[id] then
			seen[id] = true
			local source = named(buffer, id)
			if source then
				table.insert(list, source)
			end
		end
		i += 1
	end
	return list
end

-- Approves `blocks` of `buffer`'s file as they are now, forgetting what
-- was approved there that's no longer in it.
local function approve(buffer: greed.Buffer, blocks: { Block })
	local path = path_of(buffer)
	if path == nil then
		return
	end
	local current: { string } = {}
	for _, block in parse.blocks(buffer) do
		table.insert(current, block_text(buffer, block))
	end
	local texts: { string } = {}
	for _, block in blocks do
		table.insert(texts, block_text(buffer, block))
	end
	M.approve(path, texts, current)
end

--- Why an agent may not run `block` in `buffer`: the file isn't trusted,
--- or the block (or one it takes input from) isn't as you last ran it or
--- trusted the file. Nil when it may.
function M.refused(buffer: greed.Buffer, block: Block): string?
	if not M.trusted(buffer) then
		return "the user hasn't let blocks in this file run; they can with :blocks-trust"
	end
	local path = path_of(buffer)
	if path == nil then
		return nil
	end
	local known: { [string]: boolean } = approved[path] or {}
	for _, needed in with_inputs(buffer, block) do
		if not known[block_text(buffer, needed)] then
			return `the block on line {needed.open + 1} changed since the user last ran it or `
				.. "trusted the file; they can run it themselves (space m r) or :blocks-trust again"
		end
	end
	return nil
end

--- Whether `buffer` shows its blocks as runnable: Markdown whose front
--- matter says `greed: run`, or a file you trusted.
function M.on(buffer: greed.Buffer): boolean
	if not buffer:valid() or buffer:language() ~= "markdown" then
		return false
	end
	local wants = parse.front_matter(buffer)
	if wants and string.find(wants, "%f[%w]run%f[^%w]") then
		return true
	end
	local path = path_of(buffer)
	return path ~= nil and (trusted[path] or allowed_now[path]) == true
end

core.features.add("blocks", M.on)

-- Runs in progress, each tracking its block's fence as it moves with edits,
-- so the result goes under the block wherever it is by the time it's done.
-- `status` shows after the fence. A live run stays until `stop` ends it.
type Running = {
	buffer: greed.Buffer,
	fence: greed.Tracked,
	status: string,
	child: greed.Child?,
	stopped: boolean,
	stop: (() -> ())?,
}
local running: { Running } = {}

-- Something kept for a block, by its fence, until it runs again.
type Fenced = { buffer: greed.Buffer, fence: greed.Tracked }

-- What runs drew over their results, by the fence of their block.
type Drawn = Fenced & { drawing: runners.Drawing }
local drawn: { Drawn } = {}

local OUT_OF_UNDO: { undo: boolean? } = { undo = false }

-- Where a run's block starts now, unless its fence went.
local function where(run: Running): number?
	return (run.fence:range())
end

local draw: (buffer: greed.Buffer) -> ()

-- Shows `text` after the fence of the block `run` is running.
local function show(run: Running, text: string)
	run.status = text
	draw(run.buffer)
end

-- Takes `run` off the running list, along with what it shows.
local function finish(run: Running)
	run.fence:forget()
	table.remove(running, table.find(running, run) :: number)
	draw(run.buffer)
end

-- Ends `run`, a live one.
local function stop_live(run: Running)
	local stop = run.stop
	if stop and not run.stopped then
		run.stopped = true
		stop()
		finish(run)
	end
end

-- The block at `pos` in `buffer`: the one whose fences or code it's in, or
-- whose result.
local function block_at(buffer: greed.Buffer, pos: number): Block?
	for _, block in parse.blocks(buffer) do
		local last = if block.result then block.result.to else block.to
		if pos >= block.from and pos <= last then
			return block
		end
	end
	return nil
end

-- What a result block holds for `outcome`: the output, or what went wrong,
-- cut to the `blocks-max-lines` option.
local function result_body(outcome: runners.Outcome): string
	local body = if outcome.error then `error: {outcome.error}` else outcome.output
	body = string.gsub(string.gsub(body, "\r\n", "\n"), "\n+$", "")
	-- A line a program drew again over itself, like a progress bar, as
	-- it ended up.
	body = string.gsub(body, "[^\n]*\r", "")
	local max = greed.option.get("blocks-max-lines") :: number
	local lines = string.split(body, "\n")
	if #lines > max then
		body = table.concat(lines, "\n", 1, max) .. `\n… {#lines - max} more lines`
	end
	return body
end

-- The result block's text for `outcome`: its body in a fence longer than
-- any it holds.
local function result_text(outcome: runners.Outcome): string
	local body = result_body(outcome)
	local longest = 0
	for ticks in string.gmatch(body, "`+") do
		longest = math.max(longest, #ticks)
	end
	local fence = string.rep("`", math.max(3, longest + 1))
	local info = "result"
	if outcome.running then
		info ..= " running"
	elseif outcome.exit and outcome.exit ~= 0 then
		info ..= ` exit={outcome.exit}`
	elseif outcome.error then
		info ..= " error"
	end
	return `\n\n{fence}{info}\n{body}{if body == "" then "" else "\n"}{fence}`
end

-- Forgets what `list` kept for `block` in `buffer`, and what it kept for
-- blocks whose fence went.
local function forget_fenced<T>(list: { T & Fenced }, buffer: greed.Buffer, block: Block)
	for i = #list, 1, -1 do
		local d = list[i]
		local at = d.fence:range()
		if d.buffer == buffer and (at == nil or at == block.from) then
			d.fence:forget()
			table.remove(list, i)
		end
	end
end

-- Keeps what `outcome` drew to show over the result of `block`, in place
-- of what a run of it drew before.
local function keep_drawing(buffer: greed.Buffer, block: Block, outcome: runners.Outcome)
	forget_fenced(drawn, buffer, block)
	local drawing = outcome.drawing
	if drawing then
		local fence = buffer:track_range(block.from, buffer:line_end(block.open))
		table.insert(drawn, { buffer = buffer, fence = fence, drawing = drawing })
	end
end

-- Results that came out different from the run before, by the fence of
-- their block: the result before (`old`) and now (`new`), shown as a diff
-- until the block runs again or its result is edited.
type Drift = Fenced & { old: string, new: string, ignore: string? }
local drifts: { Drift } = {}
-- How many results came out different, ever, so a check can count its own.
local drifted = 0

-- `text` with what the regex `ignore` matches in each line made the same,
-- so timestamps and ids that differ every run don't count as a change.
local function ignoring(text: string, ignore: string?): string
	if ignore == nil then
		return text
	end
	local lines = string.split(text, "\n")
	for i, line in lines do
		local found = greed.text.matches(line, ignore)
		local kept, at = {}, 1
		for _, match in found or {} :: { greed.TextMatch } do
			table.insert(kept, string.sub(line, at, match.from - 1))
			at = match.to + 1
		end
		table.insert(kept, string.sub(line, at))
		lines[i] = table.concat(kept, "…")
	end
	return table.concat(lines, "\n")
end

-- How many lines of `text` end before byte `at`.
local function lines_before(text: string, at: number): number
	local _, count = string.gsub(string.sub(text, 1, at), "\n", "")
	return count
end

-- The lines that differ between `old` and `new`, apart from what `ignore`
-- matches: in each, the 0-based lines `old_from` up to `old_to` of `old`
-- became `new_from` up to `new_to` of `new`.
local function changed_lines(
	old: string,
	new: string,
	ignore: string?
): { { old_from: number, old_to: number, new_from: number, new_to: number } }
	local a, b = ignoring(old, ignore) .. "\n", ignoring(new, ignore) .. "\n"
	local out = {}
	local shift = 0
	for _, change in greed.diff(a, b) do
		local new_from = lines_before(b, change.from + shift)
		local _, added = string.gsub(change.text, "\n", "")
		table.insert(out, {
			old_from = lines_before(a, change.from),
			old_to = lines_before(a, change.to),
			new_from = new_from,
			new_to = new_from + added,
		})
		shift += #change.text - (change.to - change.from)
	end
	return out
end

-- Notes whether `block`'s result, `old` before this run, came out
-- different as `new`, so it shows; a result the same as before shows none.
local function note_drift(buffer: greed.Buffer, block: Block, old: string?, new: string)
	forget_fenced(drifts, buffer, block)
	local ignore: string? = block.opts["drift-ignore"]
	if ignore then
		local _, bad = greed.text.matches("", ignore)
		if bad then
			greed.echo(`drift-ignore: {bad}`)
			ignore = nil
		end
	end
	if old == nil or #changed_lines(old, new, ignore) == 0 then
		return
	end
	drifted += 1
	local fence = buffer:track_range(block.from, buffer:line_end(block.open))
	table.insert(drifts, { buffer = buffer, fence = fence, old = old, new = new, ignore = ignore })
end

-- Saves `outcome` as the result of `block`, replacing the one it had,
-- kept to undo unless `opts` says. A live block's updates aren't compared
-- with the one before, since they change all the time.
local function save(
	buffer: greed.Buffer,
	block: Block,
	outcome: runners.Outcome,
	opts: { undo: boolean? }?
)
	keep_drawing(buffer, block, outcome)
	if opts ~= OUT_OF_UNDO then
		note_drift(buffer, block, block.result and block.result.text, result_body(outcome))
	end
	local text = result_text(outcome)
	-- After the closing fence's line break when there is one, so a cursor
	-- at the fence's end stays there rather than going after the result.
	local from = block.to
	if buffer:slice(block.to, math.min(block.to + 1, buffer:len())) == "\n" then
		from += 1
		text = string.sub(text, 2) .. if block.result then "" else "\n"
	end
	buffer:edit(function(e)
		local result = block.result
		if result then
			e:replace(from, result.to, text)
		else
			e:insert(from, text)
		end
	end, opts)
end

-- A run's output shown under its block as it comes: what was there
-- before, to put back so the result goes in as one change from it, and
-- the hold keeping the file from being auto-saved meanwhile.
type Stream = { before: string, release: () -> () }

-- Whether `block`'s output shows under it as it comes: one that keeps a
-- result, unless the option or its own stream=false says not.
local function streams(block: Block): boolean
	local o = block.opts
	return greed.option.get("blocks-stream") == true
		and o.stream ~= "false"
		and o.output ~= "choices"
		and not o.button
		and not o.when
		and not o.every
end

-- The end of `output`, as much as a result keeps, so a long one shows
-- where it has got to.
local function tail(output: string): string
	-- One line goes to saying how many came before.
	local keep = math.max(1, (greed.option.get("blocks-max-lines") :: number) - 1)
	local lines = string.split(string.gsub(output, "\n+$", ""), "\n")
	if #lines <= keep + 1 then
		return output
	end
	return `… {#lines - keep} lines before\n` .. table.concat(lines, "\n", #lines - keep + 1)
end

-- Writes `output` so far under `block`, out of undo, noting the first
-- time what was there.
local function stream(buffer: greed.Buffer, block: Block, output: string, streamed: Stream?): Stream
	local s: Stream = streamed
		or {
			before = if block.result then buffer:slice(block.result.from, block.result.to) else "",
			release = core.autosave.hold(buffer),
		}
	save(buffer, block, { output = tail(output), running = true }, OUT_OF_UNDO)
	return s
end

-- Puts back what was under `block` before `streamed` wrote there, out of
-- undo, and lets the file be auto-saved again.
local function unstream(buffer: greed.Buffer, block: Block, streamed: Stream)
	streamed.release()
	local to = if block.result then block.result.to else block.to
	buffer:edit(function(e)
		e:replace(block.to, to, streamed.before)
	end, OUT_OF_UNDO)
end

-- The choices an `output=choices` block's output makes: a JSON list of
-- strings, or its lines. One starting `(x) ` is picked to begin with.
local function choices_of(output: string): { string }
	local ok, list = pcall(greed.json.decode, output)
	local items: { string } = {}
	if ok and type(list) == "table" then
		for _, item in list :: { any } do
			table.insert(items, tostring(item))
		end
	else
		for line in string.gmatch(output, "[^\n]+") do
			if not string.match(line, "^%s*$") then
				table.insert(items, line)
			end
		end
	end
	return items
end

-- Writes `output` as the choices under `block`, in place of the ones it
-- made before, keeping the pick when that option is still there.
local function save_choices(buffer: greed.Buffer, block: Block, output: string)
	-- Its list: on the line after it, or after one blank line.
	local old: markdown.Group? = nil
	for _, line in { block.close + 1, block.close + 2 } do
		old = old or markdown.choices.at(buffer, line)
	end
	local picked: string? = nil
	for _, option in (if old then old.options else {}) :: { markdown.Option } do
		if option.picked then
			picked = option.value
		end
	end
	local lines = {}
	for _, item in choices_of(output) do
		local text = string.match(item, "^%(x%) (.*)$") or item
		local chosen = if picked then markdown.choices.value_of(text) == picked else text ~= item
		table.insert(lines, `- ({if chosen then "x" else " "}) {text}`)
	end
	local list = table.concat(lines, "\n")
	buffer:edit(function(e)
		if old then
			local last = old.options[#old.options].line
			e:replace(buffer:line_start(old.options[1].line), buffer:line_end(last), list)
		else
			e:insert(buffer:line_end(block.close), "\n\n" .. list)
		end
	end)
end

-- Puts what a run gave where it goes: a block making choices writes them,
-- a button or a block a pick runs says what it printed or what went wrong,
-- and any other saves its result under it.
local function deliver(buffer: greed.Buffer, block: Block, outcome: runners.Outcome)
	if block.opts.output == "choices" and not outcome.error then
		save_choices(buffer, block, outcome.output)
	elseif block.opts.output == "choices" or block.opts.button or block.opts.when then
		local said = if outcome.error
			then `error: {outcome.error}`
			else string.match(outcome.output, "^%s*(.-)%s*$") or ""
		if said ~= "" then
			greed.echo(said)
		end
	else
		save(buffer, block, outcome)
	end
end

-- The folder a block runs in: its `dir` option (from the file's folder),
-- or the file's folder, or the project's root.
local function dir_for(buffer: greed.Buffer, block: Block): string
	local path = path_of(buffer)
	local base = if path then string.match(path, "^(.*)/[^/]*$") or "/" else nil
	return core.project.resolve(block.opts.dir or ".", base)
end

-- Says why a block may not run, when it may not; agents' runs have one.
type Check = (block: Block) -> string?

-- What happens to an input not marked `safe=true`: "ask" asks, "run" runs
-- it (you said so for all of them), and without either it doesn't run.
type Unsafe = "ask" | "run"

-- How a run goes beyond the usual: `answer` is the answer whose pick ran it.
type How = { answer: string?, unsafe: Unsafe? }

--- Whether `block` says running it changes nothing (`safe=true`), so it may
--- run without you pressing it: as another block's input, or in run all.
function M.safe(block: Block): boolean
	return block.opts.safe == "true"
end

-- Asks whether to run `block`, which isn't marked safe, saying `what` it
-- is and the `keys` to answer with, and returns the key pressed.
local function ask(buffer: greed.Buffer, block: Block, what: string, keys: string): string
	local code = buffer:slice(block.code_from, block.code_to)
	local first = string.match(code, "^%s*([^\n]*)") or ""
	greed.echo(`{what}, \`{first}\`: {keys}`)
	local key = greed.next_key()
	greed.echo("")
	return key
end

local run_block: (
	buffer: greed.Buffer,
	block: Block,
	chain: { [string]: boolean },
	check: Check?,
	how: How?
) -> boolean

-- The input for `block`: the result of the block its `input` option
-- names, running that first if it has none. Nil and why when it can't.
local function input_for(
	buffer: greed.Buffer,
	block: Block,
	chain: { [string]: boolean },
	check: Check?,
	unsafe: Unsafe?
): (string?, string?)
	local id = block.opts.input
	if id == nil then
		return nil, nil
	end
	if chain[id] then
		return nil, `blocks {id} and its inputs feed each other`
	end
	local source = named(buffer, id)
	if source == nil then
		return nil, `there's no block with id={id}`
	end
	-- With `rerun=true`, the input runs every time, not only without a result.
	local result = if block.opts.rerun == "true" then nil else source.result
	-- One not marked safe runs only when you say so, or else its last
	-- result does.
	if result == nil and not M.safe(source) and unsafe ~= "run" then
		local key = "n"
		if unsafe == "ask" then
			key = if source.result
				then ask(buffer, source, `run block {id} again`, "y yes, n use its last result")
				else ask(buffer, source, `run block {id} first`, "y yes, n no")
		end
		if key ~= "y" then
			result = source.result
			if result == nil then
				return nil,
					`block {id} isn't marked safe=true, so it runs only when it's run itself`
			end
		end
	end
	if result == nil then
		chain[id] = true
		if not run_block(buffer, source, chain, check, { unsafe = unsafe }) then
			return nil, `block {id} didn't run`
		end
		local ran = named(buffer, id)
		result = ran and ran.result
	end
	if result == nil then
		return nil, `block {id} has no result`
	end
	return result.text, nil
end

--- Runs `block` in `buffer` and saves its result under it, waiting until
--- it's done. Returns whether it ran.
function run_block(
	buffer: greed.Buffer,
	block: Block,
	chain: { [string]: boolean },
	check: Check?,
	how: How?
): boolean
	-- A terminal block is a terminal under it, typed into a line at a time
	-- (terminals.luau), and `terminal=NAME` types into the one with that id.
	if terminals.is(block) and check == nil then
		return terminals.press(greed.view(), block)
	end
	-- run=terminal: typed into a terminal and run there, live, as you'd
	-- show a command to people; not for checks and agents, which read the
	-- result.
	if block.opts.run == "terminal" and check == nil then
		if not table.find(greed.plugin.list(), "terminal") then
			greed.echo("run=terminal needs the terminal plugin")
			return false
		end
		local code = string.gsub(buffer:slice(block.code_from, block.code_to), "\r?\n$", "")
		if block.opts.terminal then
			return terminals.send(buffer, block.opts.terminal, code)
		end
		return require("@terminal").send(code, { open = true })
	end
	local runner = runners.get(block.lang)
	if runner == nil then
		greed.echo(
			`blocks in {block.lang} don't run (these do: {table.concat(runners.names(), ", ")})`
		)
		return false
	end
	if block.opts.id then
		chain[block.opts.id] = true
	end
	local run: Running = {
		buffer = buffer,
		fence = buffer:track_range(block.from, buffer:line_end(block.open)),
		status = "■ running",
		stopped = false,
	}
	table.insert(running, run)
	draw(buffer)
	-- Running the block its input comes from moves this one, which the
	-- run's tracked fence follows.
	local input, failed = input_for(buffer, block, chain, check, how and how.unsafe)
	local now = block_at(buffer, where(run) or block.from) or block
	-- Checked on the block as it is now, after any wait for its input.
	failed = failed or (check and check(now))
	if failed then
		finish(run)
		deliver(buffer, now, { output = "", error = failed })
		draw(buffer)
		return false
	end
	local timeout = tonumber(now.opts.timeout)
	if timeout then
		greed.spawn(function()
			greed.sleep(timeout * 1000)
			local child = run.child
			if child and table.find(running, run) then
				run.stopped = true
				child:kill()
			end
		end)
	end
	-- The page's answers, and the one this run is about: the pick that ran
	-- it, or the question it listens to.
	local answers = markdown.questions.answers(buffer)
	local answer = (how and how.answer) or (now.opts.when and answers[now.opts.when])
	local last = 0
	local streamed: Stream? = nil
	local ok, outcome = pcall(
		runner,
		{
			code = buffer:slice(now.code_from, now.code_to),
			input = input,
			opts = now.opts,
			dir = dir_for(buffer, now),
			progress = function(output: string)
				local at = where(run)
				if at and greed.now() - last > 150 then
					last = greed.now()
					local live = if streams(now) then block_at(buffer, at) else nil
					if live then
						streamed = stream(buffer, live, output, streamed)
					end
					local _, lines = string.gsub(output, "\n", "")
					show(run, `■ running, {lines} line{if lines == 1 then "" else "s"} so far`)
				end
			end,
			answers = answers,
			values = markdown.values.all(buffer),
			answer = answer,
			started = function(child: greed.Child)
				run.child = child
			end,
			live = function(stop: () -> ()): (outcome: runners.Outcome) -> ()
				run.stop = stop
				return function(outcome: runners.Outcome)
					if run.stopped then
						return
					end
					local at = where(run)
					local live = if at and buffer:valid() then block_at(buffer, at) else nil
					if not live then
						stop_live(run)
						return
					end
					save(buffer, live, outcome, OUT_OF_UNDO)
					draw(buffer)
				end
			end,
		} :: runners.Run
	)
	local at = where(run)
	if ok and run.stop and not run.stopped then
		show(run, "● live")
	elseif run.stop then
		stop_live(run)
	else
		finish(run)
	end
	local result: runners.Outcome = if ok
		then outcome
		else { output = "", error = tostring(outcome) }
	if run.stopped then
		result.output ..= "\n(stopped)"
	end
	local done = at and block_at(buffer, at)
	-- What it showed as it ran goes, so its result is one change from
	-- what was there before.
	if streamed then
		if done then
			unstream(buffer, done, streamed)
			done = block_at(buffer, at :: number)
		else
			streamed.release()
		end
	end
	if done == nil then
		greed.echo("the block went away before it finished; its result is dropped")
		draw(buffer)
		return false
	end
	deliver(buffer, done, result)
	draw(buffer)
	return true
end

--- Runs `block` in `buffer`, without asking whether its file may, and
--- saves its result under it. Waits until it's done; returns whether it ran.
function M.run(buffer: greed.Buffer, block: Block): boolean
	return run_block(buffer, block, {})
end

--- Runs `block` for an agent: as `M.run`, but only blocks as you let them
--- run (`M.refused`), checked again on each as it starts.
function M.run_for_agent(buffer: greed.Buffer, block: Block): boolean
	return run_block(buffer, block, {}, function(now: Block): string?
		return M.refused(buffer, now)
	end)
end

--- The blocks in `buffer` that have a runner, in order.
function M.runnable(buffer: greed.Buffer): { Block }
	local list = {}
	for _, block in parse.blocks(buffer) do
		if runners.get(block.lang) then
			table.insert(list, block)
		end
	end
	return list
end

--- The blocks in `buffer` that run once they're let, in order: those with
--- a runner, and those reading a data source that runs a program or
--- reaches a service (see `core.data`), which a file shows as it's drawn.
function M.approvable(buffer: greed.Buffer): { Block }
	local list = {}
	for _, block in parse.blocks(buffer) do
		local source = core.data.get(block.lang)
		if runners.get(block.lang) or (source and source.runs) then
			table.insert(list, block)
		end
	end
	return list
end

--- Asks whether what the file at `path` holds may run (`what`, "code
--- blocks" unless said), unless it may already: `y` for now, `a` always.
--- Boards share this, so a file trusted for one is trusted for the other.
--- The second result says whether you were asked and said yes: what the
--- file holds now is what you let run.
function M.allow_file(path: string, what: string?): (boolean, boolean)
	if trusted[path] or allowed_now[path] then
		return true, false
	end
	local name = core.project.basename(path) or path
	greed.echo(`run {what or "code blocks"} from {name}? y yes, a always for this file, n no`)
	local key = greed.next_key()
	if key == "y" then
		allowed_now[path] = true
	elseif key == "a" then
		trusted[path] = true
		save_trusted()
	else
		greed.echo("nothing ran")
		return false, false
	end
	greed.echo("")
	return true, true
end

--- Trusts the file at `path` to run what it holds, as `a` does: for a file
--- you made yourself.
function M.trust(path: string)
	if not trusted[path] then
		trusted[path] = true
		save_trusted()
	end
end

-- Asks whether blocks in `buffer`'s file may run, unless they may already.
local function allow(buffer: greed.Buffer): boolean
	if M.trusted(buffer) then
		return true
	end
	local path = path_of(buffer) :: string
	if not M.allow_file(path) then
		return false
	end
	if trusted[path] then
		approve(buffer, M.approvable(buffer))
	end
	draw(buffer)
	return true
end

terminals.setup({
	on = M.on,
	allow = allow,
	dir = dir_for,
	keep = function(buffer: greed.Buffer, block: Block, text: string)
		save(buffer, block, { output = text })
	end,
})

greed.command({
	name = "block-run",
	doc = "Run the code block under the cursor and save its output in a result block under it",
	run = function(ctx)
		local block = block_at(ctx.buffer, ctx.view:cursor())
		if block == nil then
			greed.echo("there's no code block here")
		elseif allow(ctx.buffer) then
			approve(ctx.buffer, with_inputs(ctx.buffer, block))
			run_block(ctx.buffer, block, {}, nil, { unsafe = "ask" })
		end
	end,
})

-- Whether `block` can go to the shell's prompt: a shell's or an
-- interpreter's code, and not one that runs in a terminal anyway.
local function to_shell(block: Block): boolean
	return block.opts.run ~= "terminal"
		and (shell.commands(block.lang, "") ~= nil or runners.script(block.lang) ~= nil)
end

-- What to put at the shell's prompt for `block` of `buffer`: a shell's
-- commands as they are, or an interpreter's code written to a temporary
-- file and the line that runs it.
local function shell_line(buffer: greed.Buffer, block: Block): string?
	local code = string.gsub(buffer:slice(block.code_from, block.code_to), "\r?\n$", "")
	local commands = shell.commands(block.lang, code)
	if commands then
		return commands
	end
	local script = runners.script(block.lang)
	local temp = greed.fs.dirs().temp
	if script == nil or temp == nil then
		return nil
	end
	local path = `{temp}/greed-blocks/{buffer:id()}-{block.open}.{script.ext}`
	greed.fs.write(path, code)
	return `{script.program} {shell.quote(path)}`
end

greed.command({
	name = "block-shell",
	doc = "Put the code block under the cursor at the project shell's prompt, in a float, to run from there; python, node and ruby blocks go as a file the line runs",
	run = function(ctx)
		local block = block_at(ctx.buffer, ctx.view:cursor())
		local line = if block and to_shell(block) then shell_line(ctx.buffer, block) else nil
		if line == nil then
			greed.echo("there's no shell or script block here")
		elseif allow(ctx.buffer) then
			shell.prompt_code(line :: string)
		end
	end,
})

greed.command({
	name = "blocks-run-all",
	doc = "Run every code block in the file, in order, saving each one's result; asks before those not marked safe=true",
	run = function(ctx)
		local buffer = ctx.buffer
		if #M.runnable(buffer) == 0 then
			greed.echo("there are no blocks to run here")
			return
		end
		if not allow(buffer) then
			return
		end
		approve(buffer, M.runnable(buffer))
		-- Blocks not marked safe=true run once you say so, each, or all of
		-- them with a.
		local all = false
		-- Each result moves the blocks after it, so they're found again.
		local i = 1
		while true do
			local block = M.runnable(buffer)[i]
			if block == nil then
				break
			end
			i += 1
			if not M.safe(block) and not all then
				local key = ask(
					buffer,
					block,
					`run line {block.open + 1}`,
					"y yes, n skip it, a this and the rest, esc stop"
				)
				if key == "n" then
					continue
				elseif key == "a" then
					all = true
				elseif key ~= "y" then
					greed.echo(`stopped at line {block.open + 1}`)
					return
				end
			end
			run_block(buffer, block, {}, nil, { unsafe = if all then "run" else "ask" })
		end
	end,
})

-- Whether `block` keeps its output in a result: not one making choices,
-- a button, one a pick runs, a live one or one run in a terminal.
local function keeps_result(block: Block): boolean
	local o = block.opts
	return o.output ~= "choices"
		and not o.button
		and not o.when
		and not o.every
		and o.run ~= "terminal"
end

-- Whether `block` would need an input run that isn't marked safe and has
-- no result, which a check doesn't do.
local function needs_unsafe_input(buffer: greed.Buffer, block: Block): boolean
	for _, needed in with_inputs(buffer, block) do
		local source = needed.opts.input and named(buffer, needed.opts.input)
		if source and not M.safe(source) and source.result == nil then
			return true
		end
	end
	return false
end

greed.command({
	name = "blocks-check",
	doc = "Run this file's blocks marked safe=true again and mark those whose output changed since the last run",
	run = function(ctx)
		local buffer = ctx.buffer
		if not allow(buffer) then
			return
		end
		local checked, left, before = 0, 0, drifted
		-- Each result moves the blocks after it, so they're found again.
		local i = 1
		while true do
			local block = M.runnable(buffer)[i]
			if block == nil then
				break
			end
			i += 1
			if keeps_result(block) then
				if M.safe(block) and not needs_unsafe_input(buffer, block) then
					run_block(buffer, block, {})
					checked += 1
				else
					left += 1
				end
			end
		end
		local changed = drifted - before
		local said = `checked {checked}, {changed} changed`
		if left > 0 then
			said ..= `; {left} not marked safe=true, so not run`
		end
		greed.echo(said)
	end,
})

greed.command({
	name = "block-result-clear",
	doc = "Remove the result under the code block at the cursor",
	run = function(ctx)
		local block = block_at(ctx.buffer, ctx.view:cursor())
		local result = block and block.result
		if result then
			ctx.buffer:edit(function(e)
				e:delete(result.from, result.to)
			end)
		end
	end,
})

greed.command({
	name = "blocks-results-clear",
	doc = "Remove every code block's result in the file",
	run = function(ctx)
		local blocks = parse.blocks(ctx.buffer)
		ctx.buffer:edit(function(e)
			for _, block in blocks do
				local result = block.result
				if result then
					e:delete(result.from, result.to)
				end
			end
		end)
	end,
})

greed.command({
	name = "block-stop",
	doc = "Stop the code block running under the cursor",
	run = function(ctx)
		local block = block_at(ctx.buffer, ctx.view:cursor())
		if block and terminals.is(block) and terminals.stop(ctx.buffer, block) then
			return
		end
		for _, run in running do
			local at = where(run)
			if run.buffer == ctx.buffer and block and at == block.from then
				if run.stop then
					stop_live(run)
					return
				end
				run.stopped = true
				local child = run.child
				if child then
					child:kill()
				end
				return
			end
		end
		greed.echo("nothing is running here")
	end,
})

greed.command({
	name = "blocks-trust",
	doc = "Always let this file's code blocks run, without asking",
	run = function(ctx)
		local path = path_of(ctx.buffer)
		if path then
			trusted[path] = true
			save_trusted()
			approve(ctx.buffer, M.runnable(ctx.buffer))
			draw(ctx.buffer)
		end
	end,
})

greed.command({
	name = "blocks-untrust",
	doc = "Ask again before this file's code blocks run",
	run = function(ctx)
		local path = path_of(ctx.buffer)
		if path then
			trusted[path], allowed_now[path], approved[path] = nil, nil, nil
			save_trusted()
			save_approved()
			draw(ctx.buffer)
		end
	end,
})

-- Whether `block` may run by itself, as its file opens or on a pick: in a
-- file you let run for now, or as you last let it run. One that changed
-- since (a pull, an agent's edit) waits for you to run it.
local function runs_by_itself(buffer: greed.Buffer, block: Block): boolean
	local path = path_of(buffer)
	return path == nil or allowed_now[path] == true or M.refused(buffer, block) == nil
end

--- Runs every `output=choices` block in `buffer`, in order, so the choices
--- they make are as they'd be now. Waits until they're done, or until the
--- buffer is closed meanwhile. `by_itself` (as a file opens) runs only those
--- as you last let them run.
function M.refresh_choices(buffer: greed.Buffer, by_itself: boolean?)
	local i = 1
	while buffer:valid() do
		local list: { Block } = {}
		for _, block in M.runnable(buffer) do
			if
				block.opts.output == "choices"
				and (not by_itself or runs_by_itself(buffer, block))
			then
				table.insert(list, block)
			end
		end
		local block = list[i]
		if block == nil then
			break
		end
		run_block(buffer, block, {})
		i += 1
	end
end

-- Blocks you wrote or changed yourself in a trusted file are let run as
-- they are once you save it; with an agent's edits or a change from
-- outside among them, those wait for you to run them.
greed.on("buffer.saved", function(event: greed.BufferChanged)
	local buffer = event.buffer
	local path = path_of(buffer)
	if path and trusted[path] and M.on(buffer) and M.yours(buffer) then
		approve(buffer, M.approvable(buffer))
	end
end)

-- A trusted file's choices are made afresh as it opens: they're what's
-- there now, like the themes there are.
greed.on("buffer.opened", function(event: greed.BufferChanged)
	local buffer = event.buffer
	if M.on(buffer) and M.trusted(buffer) then
		-- A file trusted before blocks were let run one by one keeps
		-- running what it holds now.
		local path = path_of(buffer)
		if path and trusted[path] and not M.known(path) then
			approve(buffer, M.approvable(buffer))
		end
		greed.spawn(function()
			M.refresh_choices(buffer, true)
		end)
	end
end)

-- A pick runs the blocks listening to its question (`when=ID`), with what
-- was picked, once you let the file's blocks run.
-- Running them is this plugin's own doing, as when you run a block, rather
-- than the markdown plugin's that tells of the pick; a plugin that picked
-- for you limits it to what that plugin may.
local function heard(buffer: greed.Buffer, group: markdown.Group)
	local id = group.id
	if id == nil then
		return
	end
	local answer: string? = nil
	for _, option in group.options do
		if option.picked then
			answer = option.value
		end
	end
	local asked = false
	for _, block in M.runnable(buffer) do
		if block.opts.when == id then
			if not asked and not allow(buffer) then
				return
			end
			asked = true
			if runs_by_itself(buffer, block) then
				approve(buffer, { block })
				run_block(buffer, block, {}, nil, { answer = answer })
			else
				greed.echo(
					`the block on line {block.open + 1} changed since you last ran it; space m r runs it`
				)
			end
		end
	end
end

markdown.choices.on_pick(function(buffer, group, by)
	greed.vouch(greed.plugin.within, by, heard, buffer, group)
end)

-- The line `result`'s text starts on: the one after its opening fence.
local function first_line(buffer: greed.Buffer, result: { from: number, to: number }): number
	local first = buffer:line_of(result.from) + 1
	while first < buffer:line_count() and string.sub(buffer:line_text(first), 1, 3) ~= "```" do
		first += 1
	end
	return first + 1
end

-- The marks showing how `drift`'s result changed since the run before: a
-- note after the block's fence, the lines that are new, and those that
-- went shown under the line before them, struck out.
local function drift_marks(buffer: greed.Buffer, block: Block, drift: Drift): { greed.Mark }
	local first = first_line(buffer, assert(block.result))
	local fence_end = buffer:line_end(block.open)
	local out: { greed.Mark } = {
		{
			from = fence_end,
			to = fence_end,
			style = "diff.delta",
			text = "≠ changed since the last run",
			eol = true,
		},
	}
	local old_lines = string.split(drift.old, "\n")
	for _, change in changed_lines(drift.old, drift.new, drift.ignore) do
		-- A sign by each new line, as the text may already be green.
		for line = first + change.new_from, first + change.new_to - 1 do
			table.insert(out, {
				from = buffer:line_start(line),
				to = buffer:line_end(line),
				style = "diff.plus",
				sign = "+",
			})
		end
		if change.old_to > change.old_from then
			local gone: { greed.MarkLine } = {}
			for n = change.old_from + 1, change.old_to do
				table.insert(gone, old_lines[n])
			end
			-- Under the line before the change: the result's fence for the first.
			local above = buffer:line_start(first + change.new_from - 1)
			table.insert(out, { from = above, to = above, style = "diff.minus", lines = gone })
		end
	end
	return out
end

-- The marks showing `drawing` over `result`'s text: its lines' styles,
-- and its scene over them, for the clients that draw one better. None when
-- the result's text isn't the drawing's, as after an edit.
local function drawing_marks(
	buffer: greed.Buffer,
	result: { from: number, to: number },
	drawing: runners.Drawing
): { greed.Mark }
	local first = first_line(buffer, result)
	local count = #drawing.lines
	if first + count > buffer:line_of(result.to) then
		return {}
	end
	local out: { greed.Mark } = {}
	for k, line in drawing.lines do
		local start = buffer:line_start(first + k - 1)
		local here = buffer:line_text(first + k - 1)
		if string.gsub(here, "%s+$", "") ~= string.gsub(line.text, "%s+$", "") then
			return {}
		end
		for _, mark in line.marks do
			table.insert(
				out,
				{ from = start + mark.from, to = start + mark.to, style = mark.style }
			)
		end
	end
	if scene.drawn() then
		table.insert(out, {
			from = buffer:line_start(first),
			to = buffer:line_end(first + count - 1),
			style = "",
			scene = { id = drawing.scene, cols = drawing.cols, rows = count },
		})
	end
	return out
end

-- A run button after each runnable block's fence, which enter on the fence
-- presses too, in files where blocks show as runnable, and how each running
-- block is doing, which a click stops.
function draw(buffer: greed.Buffer)
	if not buffer:valid() then
		return
	end
	local busy: { [number]: boolean } = {}
	local marks: { greed.Mark } = {}
	for _, run in running do
		local at = where(run)
		if at and run.buffer == buffer then
			busy[at] = true
			table.insert(marks, {
				from = at,
				to = buffer:line_end(buffer:line_of(at)),
				style = "blocks.running",
				text = run.status,
				eol = true,
				action = "block-stop",
			})
		end
	end
	-- A button block shows as its button, and blocks working behind a page
	-- of questions (making choices, hearing picks) as nothing; their code is
	-- folded under the fence, and shows once the cursor goes there.
	local behind: { [number]: boolean } = {}
	if buffer:valid() and buffer:language() == "markdown" then
		for _, block in M.runnable(buffer) do
			local label = block.opts.button
			if label or block.opts.when or block.opts.output == "choices" then
				behind[block.from] = true
				table.insert(marks, {
					from = block.from,
					to = buffer:line_end(block.open),
					style = if label then "ui.button" else "markdown.marker",
					text = if label then `[ {label} ]` else nil,
					conceal = true,
					-- On a page nobody edits, like setup's, a button stays one
					-- under the cursor too.
					reveal = if buffer:readonly() then "never" :: "never" else nil,
					action = if label then "block-run" else nil,
				})
				table.insert(marks, {
					from = block.from,
					to = block.to,
					style = "markdown.marker",
					fold = true,
				})
			end
		end
	end
	for _, d in drawn do
		local at = d.fence:range()
		local block = if at and d.buffer == buffer then block_at(buffer, at) else nil
		local result = block and block.result
		if result then
			for _, mark in drawing_marks(buffer, result, d.drawing) do
				table.insert(marks, mark)
			end
		end
	end
	-- A result edited since, or gone, shows no change any more.
	for i = #drifts, 1, -1 do
		local d = drifts[i]
		if d.buffer == buffer then
			local at = d.fence:range()
			local block = if at then block_at(buffer, at) else nil
			if block and block.result and block.result.text == d.new then
				for _, mark in drift_marks(buffer, block, d) do
					table.insert(marks, mark)
				end
			else
				d.fence:forget()
				table.remove(drifts, i)
			end
		end
	end
	if M.on(buffer) then
		for _, block in M.runnable(buffer) do
			if not busy[block.from] and not behind[block.from] then
				-- Over the whole fence, so enter anywhere on it presses it, and
				-- the button after it: only the button looks like one, so the
				-- fence reads as it does elsewhere.
				local fence_end = buffer:line_end(block.open)
				table.insert(marks, {
					from = block.from,
					to = fence_end,
					style = "",
					action = "block-run",
				})
				table.insert(marks, {
					from = fence_end,
					to = fence_end,
					style = "blocks.run",
					text = if block.opts.run == "terminal"
						then "▶ run in terminal"
						else "▶ run",
					eol = true,
					action = "block-run",
				})
				if to_shell(block) then
					table.insert(marks, {
						from = fence_end,
						to = fence_end,
						style = "blocks.run",
						text = "↳ shell",
						eol = true,
						action = "block-shell",
					})
				end
			end
		end
	end
	buffer:decorate("blocks", marks)
	terminals.draw(buffer)
end

local function on_buffer(event: greed.BufferChanged)
	draw(event.buffer)
end

greed.on("buffer.opened", on_buffer)
greed.on("buffer.changed", on_buffer)
-- A page a plugin made with its text already in it never opens or changes:
-- its buttons are drawn when a view first shows it, as views report their
-- size then.
greed.on("view.resized", function(event: greed.ViewResized)
	draw(event.view:buffer())
end)

require("@self/tools")(M)

greed.keymap.bind({ layer = "leader" }, {
	["m r"] = "block-run",
	["m R"] = "blocks-run-all",
	["m c"] = "block-result-clear",
	["m s"] = "block-stop",
	["m k"] = "blocks-check",
})

--- Command buttons in Markdown, `[label](run:command)`; see links.luau.
--- What they're let run is kept with the blocks'.
M.links = links
links.use({ ask = M.ask })

return M
