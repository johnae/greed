-- A scripted model for the demos, so they record the same every time
-- without a key or the network. Asked why the worker crashes, it reads the
-- project, proposes a fix and says what it did; asked for a command, it
-- writes a plugin, checks it and asks to install it. Each answer streams
-- in small pieces, as a model's does.
local greed = require("@greed")
local models = require("@models")

local function streamed(text: string, to: ((piece: string) -> ())?)
	if to == nil then
		return
	end
	for piece in string.gmatch(text, "%S+%s*") do
		to(piece)
		greed.sleep(35)
	end
end

local function call(id: string, name: string, input: any): any
	return { id = id, name = name, input = input }
end

local CRASH: { any } = {
	{
		thinking = "The pod's logs end with it giving up on postgres after a few tries. "
			.. "I'll find where the worker connects.",
		calls = { call("c1", "grep", { pattern = "postgres" }) },
	},
	{
		thinking = "src/worker.rs connects. Reading it.",
		calls = { call("c2", "read", { path = "src/worker.rs" }) },
	},
	{
		text = "It tries 3 times, 2 s apart, then exits; Postgres takes longer than that after a node restarts. ",
		calls = {
			call("c3", "edit_file", {
				path = "src/worker.rs",
				old_text = "const ATTEMPTS: u32 = 3;\nconst WAIT: Duration = Duration::from_secs(2);",
				new_text = "// Postgres can take a minute to come back after a node restarts.\n"
					.. "const ATTEMPTS: u32 = 10;\nconst WAIT: Duration = Duration::from_secs(6);",
			}),
		},
	},
	{
		text = "The worker crashed because it gave up on Postgres after 6 s. It now waits up to "
			.. "a minute, 10 tries 6 s apart, which covers a restarted node. "
			.. "Checked: `src/worker.rs`, the pod's logs.",
	},
}

local UPCASE_INIT = [[local greed = require("@greed")

greed.command({
	name = "upcase-line",
	doc = "Upper-case the line the cursor is on",
	run = function(ctx)
		local buffer = ctx.buffer
		local line = buffer:line_of(ctx.view:cursor())
		local from, to = buffer:line_start(line), buffer:line_end(line)
		buffer:edit(function(e)
			e:replace(from, to, string.upper(buffer:slice(from, to)))
		end)
	end,
})

greed.keymap.bind({ role = "typing" }, { ["alt-u"] = "upcase-line" })
]]

local UPCASE_TEST = [[local test = require("@greed/test")

test("upper-cases the cursor's line", function(t)
	t:buffer("let name = |\"api\";\nnext")
	t:run("upcase-line")
	t:expect("LET NAME = \"API\";|\nnext")
end)
]]

local UPCASE: { any } = {
	{
		thinking = "A command and a key for it: a plugin. Switching on the plugin tools.",
		calls = { call("u1", "tools", { group = "plugins" }) },
	},
	{
		thinking = "A command that upper-cases the cursor's line, alt-u while typing, and a test.",
		calls = {
			call("u2", "plugin_try", {
				name = "upcase",
				files = {
					["plugin.toml"] = 'name = "upcase"\n',
					["init.luau"] = UPCASE_INIT,
					["test/upcase.luau"] = UPCASE_TEST,
				},
			}),
		},
	},
	{
		text = "Its types and test pass. ",
		calls = { call("u3", "plugin_install", { name = "upcase" }) },
	},
	{
		text = "Installed and loaded: `alt-u` upper-cases the line you're on while typing.",
	},
}

-- Asked from Hoard's box when the plumber comes: it searches the notes,
-- reads the day it was written down, and answers with links to both.
local PLUMBER: { any } = {
	{
		thinking = "Searching the notes for the plumber.",
		calls = { call("p1", "notes_search", { pattern = "plumber" }) },
	},
	{
		thinking = "Tuesday's note has what he said.",
		calls = { call("p2", "notes_read", { name = "daily/2026-10-20" }) },
	},
	{
		text = "Erik, the plumber, comes **Thursday afternoon, after 14:00**, and brings a new "
			.. "trap himself ([[daily/2026-10-20]]). His number is in [[Kitchen#Leak under the sink]], "
			.. "and the cupboard under the sink needs clearing before then.",
	},
}

-- Asked in the mail session what needs an answer: it searches the unread
-- mail and names the three that do, and what can wait.
local ANSWER: { any } = {
	{
		thinking = "Looking at what's unread in the inbox.",
		calls = { call("m1", "mail_search", { query = "in:inbox is:unread" }) },
	},
	{
		text = "Three need an answer from you this week:\n\n"
			.. "- **Jonas Ek**, *Deploy plan for Friday*: he wants you to look over the plan "
			.. "before Thursday; the workers now go at 08:00.\n"
			.. "- **Maria Svensson**, *Parents' evening*: say by Friday whether you can come "
			.. "on 3 November.\n"
			.. "- **Kim Larsson**, *Lunch Thursday?*: 12:00 at the Thai place by the station.\n\n"
			.. "Erik's mail confirms Thursday at 14:00 and needs nothing back. The October "
			.. "invoice (642 kr) is due on the 31st: something to pay, not to answer.",
	},
}

-- The front page's story: an alert in Ops says the worker is crash
-- looping. Asked about it, the agent finds the alert, reads the pod's logs
-- and the code, and fixes it once you allow the edit; the answer to the
-- room is yours.
local ALERT: { any } = {
	{
		thinking = "Finding the alert in Ops.",
		calls = {
			call("h1", "tools", { group = "chat" }),
			call("h2", "chat_search", { query = "KubePodCrashLooping" }),
		},
	},
	{
		thinking = "The worker pod keeps restarting. Reading its logs.",
		calls = { call("h3", "run", { command = "kubectl logs worker-5c6b7d8f9-abcde --tail 20" }) },
	},
	{
		thinking = "It gives up on postgres after a few tries. Reading where it connects.",
		calls = { call("h4", "read", { path = "src/worker.rs" }) },
	},
	{
		text = "It gives up on Postgres after 3 tries, 2 s apart, and Postgres takes about 10 s "
			.. "to come back after a restart. ",
		calls = {
			call("h5", "edit_file", {
				path = "src/worker.rs",
				old_text = "const ATTEMPTS: u32 = 3;",
				new_text = "const ATTEMPTS: u32 = 10;",
			}),
		},
	},
	{
		text = "The alert is the worker crash looping: it gave up on Postgres before Postgres "
			.. "was back. It now tries **10 times, 2 s apart**, which covers a restart. "
			.. "Checked: the alert, the pod's logs, `src/worker.rs`.",
	},
}

-- The phone's story: the worker's tests run while you leave the laptop, and
-- the command that changes staging waits for you, wherever you are.
local STAGING: { any } = {
	{
		thinking = "The worker's tests first.",
		calls = { call("s1", "run", { command = "cargo test worker" }) },
	},
	{
		text = "The worker's tests pass. ",
		calls = {
			call("s2", "run", {
				command = "kubectl -n staging set image deployment/worker worker=shop/worker:1.8.2",
			}),
		},
	},
	{
		thinking = "Is the new one up?",
		calls = {
			call("s3", "run", { command = "kubectl -n staging get deployment worker -o wide" }),
		},
	},
	{
		text = "Staging runs worker **1.8.2** now, and it's up.\n\n"
			.. "Checked: the worker's 3 tests, the deployment.",
	},
}

-- How far along each script is; a conversation follows one by what was asked.
local steps: { [any]: number } = {}
-- Named so the status reads "waiting for the model".
models.provider("the model", { kind = "openai", url = "http://localhost:9" })
models.role("reasoning", { provider = "the model", model = "scripted" })
models.check = function(): string?
	return nil
end
models.turn = function(_role, request, on_text, _on_open, on_thinking)
	if string.find(request.system or "", "You summarise", 1, true) then
		return { text = "", calls = {}, stop = "done" }, nil
	end
	local asked = ""
	for _, said in request.said do
		if said.role == "user" and said.text then
			asked ..= said.text
		end
	end
	local script = if string.find(asked, "upper", 1, true)
		then UPCASE
		elseif string.find(asked, "plumber", 1, true) then PLUMBER
		elseif string.find(asked, "answer from me", 1, true) then ANSWER
		elseif string.find(asked, "alert", 1, true) then ALERT
		elseif string.find(asked, "staging", 1, true) then STAGING
		else CRASH
	steps[script] = (steps[script] or 0) + 1
	local turn = script[steps[script]] or { text = "Done." }
	greed.sleep(400)
	if turn.thinking then
		streamed(turn.thinking, on_thinking)
	end
	if turn.text then
		streamed(turn.text, on_text)
	end
	local calls = turn.calls or {}
	return {
		text = turn.text or "",
		thinking = turn.thinking,
		calls = calls,
		stop = if #calls > 0 then "tools" else "done",
	},
		nil
end

-- No spelling or grammar notes from a Markdown language server on the
-- recording machine.
greed.lsp.remove("markdown")

-- The sample projects are the demo's own; nothing to ask about.
greed.option.set("project-trust", "off")

return {}
