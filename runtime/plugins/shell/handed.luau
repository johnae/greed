-- Code handed to the project's shell from elsewhere, like a block in an
-- agent's message or a Markdown file: run as a block of its own there,
-- showing in a float as it comes, or put at its prompt in a float, to look
-- over and change first. Whoever handed it can hear when it's done.

local greed = require("@greed")
local core = require("@core")
local run = require("./run")
local state = require("./state")

type Shell = state.Shell
type Block = state.Block

--- How to hand code over: the folder to run it in (the shell's own by
--- default), what to call with its block once it's done, and for one put
--- at the prompt, the float's footer.
export type HandOptions = {
	cwd: string?,
	done: ((block: Block) -> ())?,
	footer: string?,
}

-- Who to tell when a block finishes: by its uid for one run, and by shell
-- for the command put at its prompt, until a block of it finishes.
local by_block: { [number]: (block: Block) -> () } = {}
local by_prompt: { [Shell]: { command: string, done: (block: Block) -> () } } = {}

run.on_finish(function(shell: Shell, block: Block)
	local done = by_block[block.uid]
	by_block[block.uid] = nil
	local waiting = by_prompt[shell]
	if done == nil and waiting and core.text.trim(block.command) == waiting.command then
		by_prompt[shell] = nil
		done = waiting.done
	end
	if done then
		done(block)
	end
end)

-- The languages whose code blocks are commands for a shell.
local SHELLS: { [string]: boolean } = {
	sh = true,
	shell = true,
	bash = true,
	zsh = true,
	fish = true,
	nu = true,
	console = true,
	["shell-session"] = true,
}

return function(api: any)
	local M = {}

	--- The commands in a code block in language `lang`, or nil when it isn't
	--- a shell's: its text, or of a console session (`$ make`, then what
	--- make printed), the lines after its prompts.
	function M.commands(lang: string, text: string): string?
		lang = string.lower(lang)
		if not SHELLS[lang] then
			return nil
		elseif lang ~= "console" and lang ~= "shell-session" then
			return text
		end
		local lines: { string } = {}
		for line in string.gmatch(text, "[^\n]+") do
			local command = string.match(line, "^%s*[%$#]%s(.*)$")
			if command then
				table.insert(lines, command)
			end
		end
		return if #lines > 0 then table.concat(lines, "\n") else text
	end

	--- Runs `text` in the project's shell, asking first when it looks like
	--- it destroys something (`core.risk`), and shows it running in a float.
	--- Its block, or nil when it didn't run.
	function M.run_code(text: string, options: HandOptions?): Block?
		local o: HandOptions = options or {}
		local why = core.risk.of(text)
		if why then
			local first = string.match(text, "^[^\n]*") or text
			local more = if string.find(text, "\n") then " …" else ""
			greed.echo(`run {first}{more} in the shell? It {why}. y/n`)
			local yes = greed.next_key() == "y"
			greed.echo("")
			if not yes then
				return nil
			end
		end
		local shell = api.project()
		local block = api.run(shell, text, { cwd = o.cwd })
		if block == nil then
			return nil
		end
		local done = if o.done then greed.plugin.handler(o.done) else nil
		if block.status == "running" then
			if done then
				by_block[block.uid] = done
			end
			api.peek(shell, block, { tail = true })
		elseif done then
			done(block)
		end
		return block
	end

	--- Puts `text` at the prompt of the project's shell, shown in a float,
	--- typing. Once it's run from there, `done` gets its block.
	function M.prompt_code(text: string, options: HandOptions?)
		local o: HandOptions = options or {}
		local shell = api.project()
		api.set_prompt(shell, text)
		if o.done then
			by_prompt[shell] =
				{ command = core.text.trim(text), done = greed.plugin.handler(o.done) }
		end
		local view = greed.float(shell.buffer, {
			title = shell.name,
			width = "80%",
			height = "60%",
			tab = true,
			footer = o.footer or "enter runs it",
		})
		api.show(shell, view)
	end

	return M
end
