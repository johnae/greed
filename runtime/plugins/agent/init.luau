-- Lets agents and scripts use the editor: `greed ctl` from a shell, and MCP
-- clients like Claude Code through `greed mcp`.
--
-- Requests come in on the session socket. registry.luau answers MCP's
-- methods (initialize, tools/list, tools/call), so the tools are the same
-- for an agent and for `greed ctl TOOL`. Add your own with
-- `require("@agent").tool { ... }`; tools.luau has the built-in ones, and
-- proposals.luau the review of edits agents propose.

local registry = require("@self/registry")
local proposals = require("@self/proposals")
local problems = require("@self/problems")
require("@self/tools")
local objects = require("@self/objects")
local status = require("@self/status")
local conversations = require("@self/conversations")
local slow = require("@self/slow")
require("@self/hooks")
require("@self/terminal_conversations")
require("@self/commands")
require("@self/ide")
local claude = require("@self/claude")
require("@self/compare")
require("@self/refactor")
local web = require("@self/web")
local map = require("@self/map")
local working = require("@self/working")
local ask = require("@self/ask")
local eval = require("@self/eval")
local extend = require("@self/extend")
local context = require("@self/context")
local private = require("@self/private")
local elsewhere = require("@self/elsewhere")
local untrusted = require("@self/untrusted")
local memory = require("@self/memory")
local manifest = require("@self/manifest")

registry.group(
	"refactor",
	"Renaming and the language server's fixes and refactors, proposed for review"
)
registry.group(
	"map",
	"Where things are: the repo map ranked toward what the user works on, and their working set"
)
registry.group("syntax", "Tree-sitter queries over a file's syntax tree")
registry.group(
	"history",
	"How code came to be: what changed lately and who changed it, and every change behind some lines"
)
registry.group(
	"plugins",
	"Writing plugins for Greed, and what Greed and its plugins log as they run"
)

export type Tool = registry.Tool
export type Kind = registry.Kind
export type Caller = registry.Caller
export type Later = registry.Later
export type Refusal = registry.Refusal
export type Call = registry.Call
export type Serves = registry.Serves
export type Served = registry.Served
export type Wait = registry.Wait
export type Content = registry.Content
export type Question = registry.Question
export type Opens = registry.Opens
export type Edit = proposals.Edit
export type FileEdits = proposals.FileEdits
export type FileChanges = proposals.FileChanges
export type WorkingEntry = working.Entry
export type EvalEntry = eval.Entry
export type Conversation = conversations.Conversation
export type Answer = conversations.Answer
export type File = conversations.File
export type Elsewhere = elsewhere.Agent

-- Frozen, so no plugin can put its own function in place of one of these,
-- like a `propose` that says the user accepted.
return table.freeze({
	tool = registry.tool,
	--- How many agents work and wait for you, in a few words (status.luau).
	status_summary = status.summary,
	--- This session's status, as `greed ctl status` gives it (status.luau).
	status = status.status,
	--- Adding to the status, and saying it changed (status.luau).
	status_part = status.part,
	status_changed = status.changed,
	--- The machine this runs on, its id and name (status.luau).
	host = status.host,
	--- Answering a session method beside MCP's, like `status/watch`
	--- (registry.luau).
	method = registry.method,
	--- Conversations with agents followed and talked to from elsewhere, like
	--- a phone, each kind of agent providing its own (conversations.luau).
	conversations = table.freeze(conversations),
	--- The agents of your other sessions, provided by the hub and listed
	--- with this session's (elsewhere.luau).
	elsewhere = table.freeze(elsewhere),
	tools = registry.tools,
	--- Groups of tools agents switch on when they need them (registry.luau).
	group = registry.group,
	offered = registry.offered,
	--- The groups of tools with what each is for, a line each (registry.luau).
	groups_text = registry.groups_text,
	caller = registry.caller,
	--- Giving an agent the editor starts a caller made for it, and only its
	--- tools (registry.luau).
	adopt = registry.adopt,
	SERVED = registry.SERVED,
	--- Helpers for tools' argument schemas, like `schema.object` (registry.luau).
	schema = table.freeze(registry.schema),
	--- An MCP result for a tool to return as it is, and any tool result as
	--- text (registry.luau).
	result = registry.result,
	as_text = registry.as_text,
	error_text = registry.error_text,
	--- Whether an agent asks you before a tool runs, by its kind (registry.luau).
	asks = registry.asks,
	--- What a yes to an agent changing a file covers for the rest of its
	--- session (registry.luau).
	covers_file = registry.covers_file,
	covered_file = registry.covered_file,
	--- Why a call of a tool is risky, by its `danger`; and a call as a line
	--- names it, like "read src/main.rs" (registry.luau).
	danger = registry.danger,
	title = registry.title,
	--- What a call leaves for you to read, like a doc (registry.luau).
	opens = registry.opens,
	--- The whole of what a call will do, for the question asking you.
	preview = registry.preview,
	rest = registry.rest,
	--- Asks about risky MCP calls of the agents the editor runs in their own
	--- sessions (registry.luau).
	asker = registry.asker,
	--- Why arguments don't fit a tool's schema, and running a tool by name
	--- as MCP does, arguments checked first (registry.luau).
	check = registry.check,
	call = registry.call,
	--- Whether a tool's caller is a shell, `greed ctl` (registry.luau).
	from_shell = registry.from_shell,
	--- Saying an agent's caller is done, its session over, and hearing of
	--- callers that are (registry.luau).
	done = registry.done,
	on_done = registry.on_done,
	--- A tool call an agent can take back, running tools as part of one,
	--- and taking it back: what it left waiting, like a proposal, goes
	--- (registry.luau).
	new_call = registry.new_call,
	within_call = registry.within_call,
	cancel_call = registry.cancel_call,
	--- The call a tool runs for, and hearing that one is taken back.
	current_call = registry.current_call,
	on_cancel = registry.on_cancel,
	--- Hearing that the call this runs for was taken back (registry.luau).
	if_taken_back = registry.if_taken_back,
	--- Hearing when a tool call waits on you outside its agent's chat, for
	--- code to approve or questions on a page (registry.luau).
	on_wait = registry.on_wait,
	--- All there is to know of an object, as the inspect tool gives it
	--- (objects.luau).
	about = objects.about,
	--- Has the tools that look at objects and suggest actions on them reach
	--- other sessions' objects too (objects.luau).
	reach = objects.reach,
	--- An agent's suggestion to show now and run later, on your yes
	--- (objects.luau).
	suggestion = objects.suggestion,
	run_suggested = objects.run_suggested,
	--- Session methods that may take long, and calling them (slow.luau).
	slow = table.freeze(slow),
	--- Text someone else wrote, between tags that mark it as data, and
	--- what a model is told once about those tags (untrusted.luau).
	untrusted = untrusted.wrap,
	untrusted_note = untrusted.NOTE,
	--- What an agent is told about building something new: a ui block or
	--- a plugin, and how they combine (registry.luau).
	building_note = registry.BUILDING,
	--- `text` with the secrets it holds hidden, and how many (redact.luau).
	redact = require("@self/redact").redact,
	--- Files agents don't read, and whether a path is one or a command
	--- names one (private.luau).
	private_file = private.file,
	is_private = private.is,
	names_private = private.named_in,
	propose = proposals.propose,
	propose_files = proposals.propose_files,
	propose_changes = proposals.propose_changes,
	propose_ranges = proposals.propose_ranges,
	--- `text` with old_text/new_text edits made, each old_text found
	--- exactly once, as `propose` checks them (proposals.luau).
	apply_edits = proposals.apply,
	--- What the language servers report in buffers just changed (problems.luau).
	problems_after = problems.after_edits,
	pending = proposals.pending,
	try = extend.try,
	install = extend.install,
	--- A plugin check in words for an agent, and whether it may go to the
	--- user to install (extend.luau).
	describe_check = extend.describe,
	--- Where tool results too long to give an agent whole are kept (map.luau).
	output_dir = map.output_dir,
	dirs = extend.dirs,
	ask = ask.ask,
	--- Each run of an agent's code past the sandbox, oldest first (eval.luau).
	eval_log = function(): { eval.Entry }
		return table.clone(eval.log)
	end,
	--- The repo map, symbols and grep agents get (map.luau).
	map = map,
	--- The files you worked in lately (working.luau).
	working = working,
	--- Searching the web and reading pages for agents (web.luau).
	web = web,
	--- What the user has on screen, to send with prompts (context.luau).
	context = context,
	--- Standing preferences you accepted, and agents proposing them (memory.luau).
	memory = memory,
	--- What a write to a plugin.toml lets the plugin do that it couldn't,
	--- to say in the question before it (manifest.luau).
	widens = manifest.widens,
	--- Claude Code in a pane, connected to Greed (claude.luau).
	claude = claude,
})
