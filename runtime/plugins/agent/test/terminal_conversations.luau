local test = require("@greed/test")
local greed = require("@greed")
local agent = require("@agent")
local terminal = require("@terminal")
local hooks = require("../hooks")
local claude = require("../terminal_conversations")

local function tool_named(name: string): agent.Tool
	for _, found in agent.tools() do
		if found.name == name then
			return found
		end
	end
	error(`no tool {name}`)
end

local function line(t: { [string]: any }): string
	return greed.json.encode(t) .. "\n"
end

local SESSION = "0b1c2d3e-0000-4000-8000-123456789abc"

test("a Claude Code session file reads as a transcript, read on as it grows", function(t)
	local dir = t:tempdir({})
	local path = `{dir}/s.jsonl`
	assert(
		greed.fs.write(
			path,
			line({ type = "user", message = { role = "user", content = "fix the test" } })
				.. line({ type = "user", isMeta = true, message = { content = "meta" } })
				.. line({
					type = "user",
					message = { content = "<command-name>/clear</command-name>" },
				})
				.. line({
					type = "assistant",
					message = {
						content = {
							{ type = "thinking", thinking = "Look at the test first." } :: any,
							{ type = "text", text = "Running it." },
							{
								type = "tool_use",
								id = "t1",
								name = "Bash",
								input = { command = "cargo test", description = "Run the tests" },
							},
						},
					},
				})
				.. line({
					type = "assistant",
					isSidechain = true,
					message = { content = { { type = "text", text = "helper" } } },
				})
				.. '{"type":"user","message":{"content":[{"type":"tool_res'
		)
	)
	local read = claude.read_on(claude.fresh(), path)
	local kinds = {}
	for _, entry in read.entries do
		table.insert(kinds, `{entry.kind}:{entry.text or entry.tool.title}`)
	end
	assert(
		table.concat(kinds, "|")
			== "user:fix the test|thought:Look at the test first.|agent:Running it.|tool:Bash: cargo test",
		table.concat(kinds, "|")
	)
	assert(read.entries[4].tool.status == "in_progress", "running until its result comes")
	assert(read.entries[4].tool.command == "cargo test")
	assert(read.entries[4].tool.description == "Run the tests")

	-- The rest of that line, and the tool's result, come later.
	local rest = 'ult","tool_use_id":"t1","content":"2 passed","is_error":false}]}}\n'
		.. line({
			type = "assistant",
			message = { content = { { type = "text", text = "Fixed." } } },
		})
	assert(greed.fs.write(path, assert(greed.fs.read(path)) .. rest))
	read = claude.read_on(read, path)
	assert(read.entries[4].tool.status == "completed" and read.entries[4].tool.output == "2 passed")
	assert(read.entries[#read.entries].text == "Fixed.", "read on, not again")
	assert(#read.entries == 5, tostring(#read.entries))
end)

test("only Claude Code's own session file, by its session id, is read", function()
	local ok = function(path: string, session: string?): boolean
		return hooks.session_file({ transcript_path = path, session_id = session or SESSION })
	end
	assert(ok(`/home/me/.claude/projects/-home-me-src/{SESSION}.jsonl`))
	assert(not ok("/home/me/.ssh/id_ed25519"), "another file")
	assert(not ok(`/home/me/.claude/projects/x/other.jsonl`), "another session's name")
	assert(not ok(`/home/me/.claude/projects/x/../../.ssh/{SESSION}.jsonl`), "climbs out")
	assert(
		not ok(`/home/me/.claude/projects/x/{SESSION}.jsonl`, "not.a-session"),
		"a session id that isn't one"
	)
	assert(not ok(`relative/projects/x/{SESSION}.jsonl`), "a relative path")
end)

test(
	"Claude Code in a terminal is a conversation: its transcript, its question, a message at its prompt",
	function(t)
		t:buffer("|")
		local dir = t:tempdir({
			[`projects/-p/{SESSION}.jsonl`] = line({
				type = "user",
				message = { content = "hello" },
			}),
		})
		local path = `{dir}/projects/-p/{SESSION}.jsonl`
		local term = terminal.open({ "sh", "-c", "cat > /dev/null" })
		local id = term.buffer:id()
		-- Looking elsewhere, as from a phone.
		greed.view():split("right", greed.create_buffer("text", "elsewhere")):focus()
		tool_named("agent_hook").run({
			terminal = id,
			hook = { hook_event_name = "Stop", transcript_path = path, session_id = SESSION },
		}, agent.caller())
		local conversation = assert(claude.conversation(`terminal:{id}`))
		local entries = conversation.entries()
		assert(entries[1].kind == "user" and entries[1].text == "hello", entries[1].kind)
		assert(conversation.about().status == "idle")

		-- At its prompt, a message is typed there.
		assert(conversation.send("go on") == nil)

		-- A question held for you shows as one, and is answered through it.
		tool_named("agent_hook").run(
			{ terminal = id, hook = { hook_event_name = "UserPromptSubmit" } },
			agent.caller()
		)
		assert(conversation.send("more") ~= nil, "not while it works")
		local decided: string? = nil
		greed.spawn(function()
			decided = tool_named("agent_permission").run({
				terminal = id,
				hook = {
					hook_event_name = "PermissionRequest",
					tool_name = "Bash",
					tool_input = {
						command = "# tidy\nrm -rf build",
						description = "Tidies up",
						sandbox = "off",
					},
				},
			}, agent.caller())
		end)
		t:wait_for(function()
			return hooks.held(id) ~= nil
		end)
		local asked = conversation.entries()
		local question: any = asked[#asked]
		assert(
			question.kind == "permission"
				and question.permission.title == "Bash runs a command"
				and question.permission.command == "# tidy\nrm -rf build",
			"the whole command, its lines kept"
		)
		assert(
			string.find(question.permission.preview, "sandbox", 1, true)
				and not string.find(question.permission.preview, "Tidies", 1, true),
			question.permission.preview
		)
		local held = question.permission.id
		assert(
			conversation.answer({ question = held, option = "allow-always" }) ~= nil,
			"allowing for good isn't offered without rules"
		)
		assert(
			conversation.answer({ question = "one before", option = "allow" }) ~= nil,
			"an answer meant for another question"
		)
		assert(
			conversation.answer({ question = held, option = "reject", note = "keep the build" })
				== nil
		)
		t:wait_for(function()
			return decided ~= nil
		end)
		assert(string.find(tostring(decided), "keep the build", 1, true), decided)
		terminal.close(term)
	end
)
