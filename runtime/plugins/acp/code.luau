-- Shell code in a transcript: a block of sh, bash, console and the like
-- gets buttons on its opening fence. ▶ run runs it in this project's shell,
-- as a block of its own there, with the folder's environment, showing its
-- output in a float as it comes, ctrl-c stopping it; ↳ prompt puts it at
-- that shell's prompt, in a float, to look over and change first. What
-- comes of either goes to the agent with your next message. ◆ agent runs
-- it asks the agent to run it itself; ⧉ copy copies it. Pressing one is
-- the go-ahead, by a click, enter on the fence or `space .` on it; a
-- command that looks like it destroys something still asks first.

local greed = require("@greed")
local core = require("@core")
local markdown = require("@markdown")
local agent = require("@agent")

local M = {}

--- A shell block in a transcript: the line its opening fence is on, the
--- line its closing one is, and its commands.
export type Code = { open: number, close: number, text: string }

--- The shell blocks in `buffer` before byte `stop` (the box you write in),
--- in order, leaving out those opening on a `plain` line (a tool's output,
--- which nobody wrote to run). None without the shell plugin, which runs
--- them.
function M.blocks(buffer: greed.Buffer, stop: number?, plain: { [number]: boolean }?): { Code }
	local out: { Code } = {}
	if not table.find(greed.plugin.list(), "shell") then
		return out
	end
	local shell = require("@shell")
	for _, code in markdown.structure(buffer).code do
		-- Most code is no shell's, which its language says at once.
		local wanted = code.closed
			and shell.commands(code.lang, "") ~= nil
			and (stop == nil or code.to <= stop)
			and not (plain and plain[code.open])
		local text = if wanted
			then shell.commands(code.lang, buffer:slice(code.code_from, code.code_to))
			else nil
		if text then
			table.insert(out, { open = code.open, close = code.close, text = text })
		end
	end
	return out
end

--- The shell block whose lines `pos` is on, of those `M.blocks` finds.
function M.at(
	buffer: greed.Buffer,
	pos: number,
	stop: number?,
	plain: { [number]: boolean }?
): Code?
	local line = buffer:line_of(pos)
	for _, code in M.blocks(buffer, stop, plain) do
		if line >= code.open and line <= code.close then
			return code
		end
	end
	return nil
end

-- What each button says and runs, in the order they show.
local BUTTONS = {
	{ text = " ▶ run ", action = "agent-code-run" },
	{ text = " ↳ prompt ", action = "agent-code-prompt" },
	{ text = " ◆ agent runs it ", action = "agent-code-ask" },
	{ text = " ⧉ copy ", action = "agent-code-copy" },
}

--- Draws the buttons on the opening fence of each shell block in `buffer`
--- that `M.blocks` finds, and gives back those blocks.
function M.draw(buffer: greed.Buffer, stop: number?, plain: { [number]: boolean }?): { Code }
	local marks: { greed.Mark } = {}
	local blocks = M.blocks(buffer, stop, plain)
	for _, code in blocks do
		local from, to = buffer:line_start(code.open), buffer:line_end(code.open)
		for _, button in BUTTONS do
			table.insert(marks, {
				from = from,
				to = to,
				style = "ui.button",
				text = button.text,
				eol = true,
				action = button.action,
			})
		end
	end
	buffer:decorate("acp-code", marks)
	return blocks
end

--- Why `text` is risky to run, as `core.risk` says: a command in it
--- destroys or stops something, like `rm`, `kill` or `kubectl delete`; nil
--- when none does.
function M.risky(text: string): string?
	return core.risk.of(text)
end

-- The shell plugin's API, or nil having said it isn't loaded.
local function shell_api(): any?
	if not table.find(greed.plugin.list(), "shell") then
		greed.echo("running code needs the shell plugin")
		return nil
	end
	return require("@shell")
end

-- The most lines, and bytes, of what a block printed that the agent is
-- told; the rest it can read with the shell tools.
local TAIL_LINES = 30
local TAIL_BYTES = 3000

-- The end of what `block` printed, at most `TAIL_LINES` whole lines.
local function tail(block: any): string
	local output: string = if block.output ~= "" then block.output else block.stdout .. block.stderr
	local text = core.text.trim(string.sub(output, -TAIL_BYTES))
	local lines = string.split(text, "\n")
	if #lines > TAIL_LINES then
		return table.concat(lines, "\n", #lines - TAIL_LINES + 1)
	end
	return text
end

-- What came of `block`, run from an agent's message, as a block to send
-- with the next message to it (agent.context.ran).
local function report(block: any): string
	local ended = if block.signal
		then `was stopped by {block.signal}`
		elseif block.code == 0 then "succeeded"
		else `failed with exit code {block.code or "?"}`
	return agent.context.ran({
		command = block.command,
		cwd = block.cwd,
		ended = ended,
		output = tail(block),
		id = block.uid,
	})
end

--- Runs `code` in this project's shell, in the folder `cwd` (where the
--- agent works), asking first when it looks risky, and shows it running
--- in a float; `tell` gets what came of it once it's done. Its block
--- there, or nil when it didn't run.
function M.run(code: Code, cwd: string, tell: (report: string) -> ()): any?
	local api = shell_api()
	if api == nil then
		return nil
	end
	local block = api.run_code(code.text, {
		cwd = cwd,
		done = function(block: any)
			tell(report(block))
		end,
	})
	if block then
		greed.echo("what comes of it goes with your next message")
	end
	return block
end

--- Puts `code` at the prompt of this project's shell, shown in a float
--- over the transcript, typing; once it's run from there, `tell` gets
--- what came of it.
function M.to_prompt(code: Code, tell: (report: string) -> ())
	local api = shell_api()
	if api == nil then
		return
	end
	api.prompt_code(code.text, {
		footer = "enter runs it · what comes of it goes with your next message",
		done = function(block: any)
			tell(report(block))
		end,
	})
end

--- What to send the agent to have it run `code` itself.
function M.ask(code: Code): string
	return `Run this for me and tell me what came of it:\n\n\`\`\`sh\n{code.text}\n\`\`\``
end

--- Copies `code`'s commands.
function M.copy(code: Code)
	greed.clipboard.set(code.text)
	local _, breaks = string.gsub(code.text, "\n", "")
	greed.echo(if breaks > 0 then `copied {breaks + 1} lines` else `copied {code.text}`)
end

return M
