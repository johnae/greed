-- Terminal blocks: a ```` ```terminal ```` block in Markdown is a terminal
-- of its own, showing right under the block while it runs. Its lines are
-- commands to type into it, one each time it's pressed, so a talk can go
-- through them a step at a time:
--
--   enter on the fence   start it; then type its next line and run it;
--                        once they're all typed, type into it yourself
--   ctrl-\               stop typing into it
--
-- Its buttons say what enter does next, and also type into it, keep what
-- it shows as the block's result (what the file then keeps), and stop it.
-- `rows=N` sets how tall it is (12 by default). A block elsewhere can type
-- into it too: `run=terminal terminal=NAME` on a ```` ```bash ```` block
-- sends its code to the terminal block with `id=NAME`.
--
-- The terminal lives as long as the file is open; only what you keep is
-- saved with it.

local greed = require("@greed")
local core = require("@core")
local parse = require("./parse")

type Block = parse.Block

local MODE = "terminal-block"

-- How tall a terminal block is without `rows=`.
local ROWS = 12

-- How long output waits to be drawn, so a busy program doesn't redraw the
-- file for every piece.
local REDRAW_MS = 50

--- What the blocks plugin lends: whether its blocks show as runnable in a
--- buffer, asking whether they may run, the folder a block runs in, and
--- keeping text as a block's result.
export type Hooks = {
	on: (buffer: greed.Buffer) -> boolean,
	allow: (buffer: greed.Buffer) -> boolean,
	dir: (buffer: greed.Buffer, block: Block) -> string,
	keep: (buffer: greed.Buffer, block: Block, text: string) -> (),
}

-- A terminal block's terminal: the buffer and fence it's under, the next
-- of the block's lines to type, and whether a redraw is waiting.
type Live = {
	terminal: greed.Terminal,
	buffer: greed.Buffer,
	fence: greed.Tracked,
	next: number,
	waiting: boolean,
	-- Its size, and the columns `cols=` asked for, which may not fit.
	rows: number,
	cols: number,
	asked: number?,
}

local lives: { Live } = {}

-- The one being typed into, and the view it's typed from.
local typing: { live: Live, view: greed.View }? = nil

local function typed_into(live: Live): boolean
	local now = typing
	return now ~= nil and now.live == live
end

local hooks: Hooks

local M = {}

--- Whether `block` is a terminal block.
function M.is(block: Block): boolean
	return block.lang == "terminal"
end

-- The commands in `block`: its lines that aren't blank.
local function lines_of(buffer: greed.Buffer, block: Block): { string }
	local out = {}
	for line in string.gmatch(buffer:slice(block.code_from, block.code_to), "[^\n]+") do
		if string.find(line, "%S") then
			table.insert(out, line)
		end
	end
	return out
end

local function live_of(buffer: greed.Buffer, block: Block): Live?
	for _, live in lives do
		if live.buffer == buffer and live.fence:range() == block.from then
			return live
		end
	end
	return nil
end

local function running(live: Live): boolean
	return live.terminal:valid() and live.terminal:exit_code() == nil
end

local function running_live(buffer: greed.Buffer, block: Block): Live?
	local live = live_of(buffer, block)
	return if live and running(live) then live else nil
end

-- The block `live` is under now, if it's still there.
local function block_of(live: Live): Block?
	local at = live.fence:range()
	if at == nil or not live.buffer:valid() then
		return nil
	end
	for _, block in parse.blocks(live.buffer) do
		if block.from == at and M.is(block) then
			return block
		end
	end
	return nil
end

-- A terminal row as pieces of a line under the block, with the cursor's
-- cell shown at `cursor` (a byte in it) while it's typed into.
local function pieces(
	row: greed.TerminalRow,
	cursor: number?
): { { text: string, style: string?, action: string? } }
	local out: { { text: string, style: string?, action: string? } } =
		{ { text = "│ ", style = "markdown.marker" } }
	-- A tab the program printed takes one cell there, the room after it
	-- being spaces already.
	local text = string.gsub(row.text, "\t", " ")
	if cursor and cursor >= #text then
		text ..= string.rep(" ", cursor - #text + 1)
	end
	-- Each byte's style: the row's spans, then the cursor over them.
	local cuts: { number } = { 0, #text }
	for _, span in row.spans do
		table.insert(cuts, span.from)
		table.insert(cuts, span.to)
	end
	if cursor then
		local width = utf8.offset(text, 2, cursor + 1)
		table.insert(cuts, cursor)
		table.insert(cuts, if width then width - 1 else cursor + 1)
	end
	table.sort(cuts)
	for i = 1, #cuts - 1 do
		local from, to = cuts[i], cuts[i + 1]
		if to > from then
			local style: string? = nil
			for _, span in row.spans do
				if span.from <= from and span.to >= to then
					style = span.style
				end
			end
			if cursor and from == cursor then
				style = if style then style .. " reverse" else "=reverse"
			end
			table.insert(out, { text = string.sub(text, from + 1, to), style = style })
		end
	end
	return out
end

-- The shell `block` asks for with `shell=`, as a command line; nil for the
-- one terminals run.
local function shell_of(block: Block): { string }?
	local words = {}
	for word in string.gmatch(block.opts.shell or "", "%S+") do
		table.insert(words, word)
	end
	return if #words > 0 then words else nil
end

-- What to highlight `block`'s lines as, by its shell.
local function language_of(block: Block): string
	local shell = shell_of(block)
	local name = if shell then string.match(shell[1], "[^/]+$") else nil
	return if name == "fish" or name == "nu" then name else "bash"
end

-- The buttons on `block`'s fence, and what enter on it does.
local function buttons(buffer: greed.Buffer, block: Block, live: Live?): { greed.Mark }
	local fence_end = buffer:line_end(block.open)
	local marks: { greed.Mark } = {
		{ from = block.from, to = fence_end, style = "", action = "block-run" },
	}
	local function button(text: string, action: string)
		table.insert(marks, {
			from = fence_end,
			to = fence_end,
			style = "blocks.run",
			text = text,
			eol = true,
			action = action,
		})
	end
	if live == nil or not running(live) then
		button(if live then "▶ start again" else "▶ start", "block-run")
	else
		local next = lines_of(buffer, block)[live.next]
		if next then
			local shown = if #next > 32 then string.sub(next, 1, 31) .. "…" else next
			button(`▶ {shown}`, "block-run")
		end
		button("⌨ type", "block-terminal-type")
		button("■ stop", "block-stop")
	end
	if live then
		button("⤓ keep", "block-terminal-keep")
		if not running(live) then
			button("✕ close", "block-stop")
		end
	end
	return marks
end

-- What `live` shows, as lines under its block.
local function screen_lines(live: Live): { greed.MarkLine }
	local screen = live.terminal:screen()
	local here = typed_into(live) and running(live)
	local cursor = screen.cursor
	local lines: { greed.MarkLine } = {}
	for i, row in screen.rows do
		local at = if here and cursor and cursor.row == i - 1 then cursor.col else nil
		table.insert(lines, pieces(row, at))
	end
	local code = live.terminal:exit_code()
	local said = if code
		then `╰ exited with {code}`
		elseif here then "╰ typing into it · ctrl-\\ stops"
		else "╰ enter on the fence types its next line, or into it"
	local asked = live.asked
	if asked and asked > live.cols then
		said ..= ` · {live.cols} of its {asked} columns fit here`
	end
	table.insert(lines, { { text = said, style = "comment" } })
	return lines
end

--- Draws `buffer`'s terminal blocks: their buttons, their code as shell,
--- and what each running one shows under it.
function M.draw(buffer: greed.Buffer)
	if not buffer:valid() then
		return
	end
	local marks: { greed.Mark } = {}
	if buffer:language() == "markdown" and hooks.on(buffer) then
		for _, block in parse.blocks(buffer) do
			if M.is(block) then
				local live = live_of(buffer, block)
				for _, mark in buttons(buffer, block, live) do
					table.insert(marks, mark)
				end
				if block.code_to > block.code_from then
					table.insert(marks, {
						from = block.code_from,
						to = block.code_to,
						style = "",
						language = language_of(block),
					})
				end
				if live and live.terminal:valid() then
					local after = buffer:line_end(block.close)
					table.insert(marks, {
						from = after,
						to = after,
						style = "",
						lines = screen_lines(live),
					})
				end
			end
		end
	end
	buffer:decorate("blocks.terminals", marks)
end

-- Redraws `live`'s buffer soon, once for all the output meanwhile.
local function redraw(live: Live)
	if live.waiting then
		return
	end
	live.waiting = true
	greed.spawn(function()
		greed.sleep(REDRAW_MS)
		live.waiting = false
		M.draw(live.buffer)
	end)
end

-- The rows and columns a terminal block gets in `buffer`: `rows=` or 12,
-- and `cols=` or the room in its narrowest view (less the bar at the start
-- of each line), whichever is less, so it fits every view showing it.
local function size_for(buffer: greed.Buffer, block: Block): (number, number)
	local room: number? = nil
	for _, view in buffer:views() do
		local _, cols = view:size()
		if cols then
			room = math.min(room or cols, cols)
		end
	end
	local fits = math.max(if room then room - 2 else 80, 20)
	local asked = tonumber(block.opts.cols)
	local cols = if asked then math.min(math.clamp(asked, 20, 2048), fits) else fits
	return math.clamp(tonumber(block.opts.rows) or ROWS, 1, 100), cols
end

local function close(live: Live)
	live.fence:forget()
	if live.terminal:valid() then
		live.terminal:close()
	end
end

local function start(buffer: greed.Buffer, block: Block): Live
	local old = live_of(buffer, block)
	if old then
		close(old)
		table.remove(lives, table.find(lives, old) :: number)
	end
	local rows, cols = size_for(buffer, block)
	local terminal = require("@terminal").spawn(shell_of(block), {
		cwd = hooks.dir(buffer, block),
		rows = rows,
		cols = cols,
	})
	local live: Live = {
		terminal = terminal,
		buffer = buffer,
		fence = buffer:track_range(block.from, buffer:line_end(block.open)),
		next = 1,
		waiting = false,
		rows = rows,
		cols = cols,
		asked = tonumber(block.opts.cols),
	}
	table.insert(lives, live)
	M.draw(buffer)
	return live
end

--- Types into `block`'s terminal from `view`, starting it first if it
--- isn't running.
function M.type_into(view: greed.View, block: Block)
	local buffer = view:buffer()
	local live = running_live(buffer, block)
	if live == nil and not hooks.allow(buffer) then
		return
	end
	typing = { live = live or start(buffer, block), view = view }
	greed.mode.set(MODE)
	M.draw(buffer)
end

--- Presses `block` of `view`'s buffer: starts its terminal, or types its
--- next line, or once they're all typed, types into it. Returns whether
--- it went.
function M.press(view: greed.View, block: Block): boolean
	local buffer = view:buffer()
	local live = running_live(buffer, block)
	if live == nil then
		if not hooks.allow(buffer) then
			return false
		end
		start(buffer, block)
		if #lines_of(buffer, block) == 0 then
			M.type_into(view, block)
		end
		return true
	end
	local line = lines_of(buffer, block)[live.next]
	if line == nil then
		M.type_into(view, block)
		return true
	end
	live.next += 1
	live.terminal:paste(line)
	live.terminal:key("enter")
	M.draw(buffer)
	return true
end

--- Sends `code` to the terminal block with `id=` `id` in `buffer`, starting
--- it if it isn't running. False, having said why, when there's none.
function M.send(buffer: greed.Buffer, id: string, code: string): boolean
	for _, block in parse.blocks(buffer) do
		if M.is(block) and block.opts.id == id then
			local live = running_live(buffer, block) or start(buffer, block)
			live.terminal:paste(code)
			live.terminal:key("enter")
			return true
		end
	end
	greed.echo(`there's no terminal block with id={id} here`)
	return false
end

--- Stops `block`'s terminal, leaving what it showed last under it; once it
--- has stopped, takes that away. False when the block has no terminal.
function M.stop(buffer: greed.Buffer, block: Block): boolean
	local live = live_of(buffer, block)
	if live == nil then
		return false
	end
	if running(live) then
		live.terminal:kill()
	else
		close(live)
		table.remove(lives, table.find(lives, live) :: number)
		M.draw(buffer)
	end
	return true
end

--- What `block`'s terminal holds, the lines that scrolled off and then its
--- screen, without the blank lines at the end; nil without one.
function M.text(buffer: greed.Buffer, block: Block): string?
	local live = live_of(buffer, block)
	if live == nil or not live.terminal:valid() then
		return nil
	end
	local lines = {}
	for _, row in live.terminal:scrollback().rows do
		table.insert(lines, row.text)
	end
	for _, row in live.terminal:screen().rows do
		table.insert(lines, row.text)
	end
	return (string.gsub(core.text.trim(table.concat(lines, "\n")), "[ \t]+\n", "\n"))
end

local function leave()
	typing = nil
	greed.mode.set(core.style.home())
end

greed.on("terminal.output", function(event: greed.TerminalOutput)
	for _, live in lives do
		if live.terminal == event.terminal then
			redraw(live)
		end
	end
end)

-- Sizes `live` for the views showing its file and its block's `rows=` and
-- `cols=` as they are now; a shell redraws its prompt at the new size.
local function fit(live: Live)
	local block = block_of(live)
	if block == nil or not running(live) then
		return
	end
	local rows, cols = size_for(live.buffer, block)
	live.asked = tonumber(block.opts.cols)
	if rows ~= live.rows or cols ~= live.cols then
		live.rows, live.cols = rows, cols
		live.terminal:resize(rows, cols)
		redraw(live)
	end
end

greed.on("view.resized", function(event: greed.ViewResized)
	local buffer = event.view:buffer()
	for _, live in lives do
		if live.buffer == buffer then
			fit(live)
		end
	end
end)

greed.on("terminal.exited", function(event: greed.TerminalExited)
	for _, live in lives do
		if live.terminal == event.terminal then
			if typed_into(live) then
				leave()
			end
			M.draw(live.buffer)
		end
	end
end)

-- A terminal block's terminal ends with its file, or its block.
local function forget(keep: (live: Live) -> boolean)
	for i = #lives, 1, -1 do
		local live = lives[i]
		if not keep(live) then
			if typed_into(live) then
				leave()
			end
			close(live)
			table.remove(lives, i)
		end
	end
end

greed.on("buffer.closed", function(event: greed.BufferClosed)
	forget(function(live)
		return live.buffer:valid() and live.buffer:id() ~= event.id
	end)
end)

greed.on("buffer.changed", function(event: greed.BufferChanged)
	forget(function(live)
		return live.buffer ~= event.buffer or block_of(live) ~= nil
	end)
	-- An edited `rows=` or `cols=` takes effect at once.
	for _, live in lives do
		if live.buffer == event.buffer then
			fit(live)
		end
	end
end)

greed.plugin.cleanup(function()
	forget(function()
		return false
	end)
end)

-- Typing into it: every key goes to its program, but ctrl-\.
greed.command({
	name = "block-terminal-key",
	doc = "Send the key to the program in the terminal block being typed into",
	run = function(ctx)
		local now = typing
		if now == nil or now.view ~= ctx.view or not running(now.live) then
			leave()
			return
		end
		now.live.terminal:key(ctx.keys or "")
	end,
})

greed.command({
	name = "block-terminal-leave",
	doc = "Stop typing into the terminal block",
	run = function()
		local now = typing
		leave()
		if now then
			M.draw(now.live.buffer)
		end
	end,
})

-- The terminal block the cursor of `ctx` is in, having said so when none.
local function here(ctx: greed.Context): Block?
	local line = ctx.buffer:line_of(ctx.view:cursor())
	for _, block in parse.blocks(ctx.buffer) do
		if M.is(block) and line >= block.open and line <= block.close then
			return block
		end
	end
	greed.echo("there's no terminal block here")
	return nil
end

greed.command({
	name = "block-terminal-type",
	doc = "Type into the terminal block under the cursor, starting it if it isn't running; ctrl-\\ stops",
	run = function(ctx)
		local block = here(ctx)
		if block then
			M.type_into(ctx.view, block)
		end
	end,
})

greed.command({
	name = "block-terminal-keep",
	doc = "Keep what the terminal block under the cursor shows as its result, saved with the file",
	run = function(ctx)
		local block = here(ctx)
		local text = if block then M.text(ctx.buffer, block) else nil
		if block and text then
			hooks.keep(ctx.buffer, block, text)
		elseif block then
			greed.echo("start it first: there's nothing to keep")
		end
	end,
})

core.paste.divert(MODE, function(text: string)
	if typing and running(typing.live) then
		typing.live.terminal:paste(text)
	end
end)

greed.keymap.isolate(MODE)
greed.keymap.fallback(MODE, "block-terminal-key")
greed.keymap.bind(MODE, { ["ctrl-\\"] = "block-terminal-leave" })
greed.mode.set_cursor(MODE, "underline")

--- Lends the module what it needs of the blocks plugin.
function M.setup(given: Hooks)
	hooks = given
end

return M
