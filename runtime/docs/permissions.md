# Permissions and sandboxing

Agents, plugins and repositories can all run code in Greed. This page
covers what asks you, what you can answer in advance, what always asks,
and what runs in a sandbox.

## Who asks what

| Who | What you're asked | How |
|---|---|---|
| Greed's own agent | Before it edits, moves or deletes a file, fetches a page, or runs a command that does more than [look at the project](#commands-that-only-look) | A row of choices in its transcript |
| Claude Code, Gemini, Codex over ACP (`space i n`) | What the agent itself asks, like before running a command | The same row, with the agent's choices |
| Claude Code and other MCP clients (`greed mcp`, `/ide`) | Asked by the client itself, as its own settings say; Greed asks only about risky calls | In the client, when it can ask its user (Claude Code can), else [a question of its own](#questions-of-their-own) |
| An agent's `eval` | Nothing while the code stays in its sandbox; a reviewer or you for more | In its chat in Greed, else a question of its own, with the code |
| `greed ctl` from your shell | Nothing: it runs as you | |
| `greed ctl` run by an agent (`$CLAUDECODE`, `$AI_AGENT`, `$GEMINI_CLI` or `$GREED_AGENT` set) | The same as through `greed mcp`, and before any change | A question of its own |
| A plugin that isn't Greed's own | Whether it may use what it declares, like running programs | `:plugins-approve` |
| A project's own code: its `.greed/init.luau`, language servers, formatting on save; code blocks in Markdown | Whether to run them at all | `:trust` (asked when a file opens), `:blocks-trust` |

Reading never asks: agents read files, buffers with your unsaved changes,
diagnostics and the rest freely. Edits an agent proposes with `propose`
don't ask either, since nothing changes until you accept them in the
buffer (see [Reviewing proposed edits](agents.md#reviewing-proposed-edits)).

## Answering an agent

When an agent in Greed waits on you, a row of choices shows at the top of
the box in its transcript:

```text
Allow Edit a.txt?  [y] Allow once  [a] Allow always  [n] Reject
```

You answer it from there in any mode and editing style:

| Keys | |
|---|---|
| `enter` | The highlighted choice (the first, until you move) |
| `tab`, `shift-tab`, `left`, `right` | Highlight the next or previous choice |
| `y`, `a`, `n`, `N` | Allow once, allow always, reject, and reject always when the agent offers it; a choice of some other kind goes by its number |
| `esc` | Reject; what you wrote since the question came goes along as what to do instead (in insert mode, the first `esc` leaves it) |

Allowing always by key takes two presses: `a` highlights it and asks for
`a` or `enter` again, and `esc` takes it back. One stray `a` never allows
something for good.

Clicking a choice picks it too. While you're typing with text in the box,
letters, `enter` and the arrows go to your message, so it doesn't answer
by accident. Press `tab` to highlight a choice and `enter` to pick it, or
leave insert mode; typing on drops the highlight.

A key answers only once you've paused for half a second after the question
came or you typed something, so one that shows up mid-sentence doesn't
take your next letter for a yes. `answer-pause` sets how long, in
milliseconds (`0` for no pause). Trusting a project and signing with your
ssh key wait for the pause too. What you typed stays unless you reject
with `esc`, and what was in the box before the question came stays out of
it: sending that message doesn't reject the question, it waits its turn.
The box's bottom line shows which keys answer now.

To say no and what to do instead, write it in the box and press `esc` or
`alt-enter`. Greed's own agent gets it with the rejection, in the same
step; other agents get it as your next message once their turn ends. The
transcript keeps each answer under its call, like `? Edit a.txt: Allow
once`.

A rejected call tells the agent not to get there another way (another
tool, a command or `eval`) and to ask you what you want. Greed's own agent
is held to it:

- the same call again doesn't run;
- after you plainly reject a command or `eval`, no other command or `eval`
  runs (a rejected edit doesn't stop the tests that follow);
- after a second rejection in one prompt, nothing runs.

The turn stops with a note like `stopped: you rejected Run make deploy;
asking what you want`, and the agent's last word is its question to you.

What "Allow always" covers depends on the agent:

- For Greed's own agent the choice says what it covers. `Always allow cargo
  test` covers `cargo test` with other arguments too, but not with one that
  makes it do something else (`--config`). `Always allow make test` covers
  that target, and `Always allow github.com` every page there. `Always
  allow this` covers only the same call again: Greed gives that choice for
  a command that could do anything (`python3 x.py`, `sh -c ...`, `git
  config`), writes to a file or reaches outside the project, and for
  programs it doesn't know. For an edit, `Allow always` allows every edit;
  moves and deletes each ask for themselves. It lasts for that session
  only. A session taken up again from the session list asks again.
  It never covers a file outside the project, nor the repository's own
  files (`.git`, `.jj`), whose config can name programs to run: writing,
  moving or deleting one asks every time, with only **Allow once** and
  **Reject**. A
  [saved ui block](ui.md) is the exception: once you've said yes to it, the
  agent can change that block again in the session. When it wants to run
  something new, you're asked.
- Claude Code, Gemini, Codex and other ACP agents send their own choices,
  and what their "allow always" means is up to the agent. Greed passes on
  your answer and doesn't remember it. Claude Code's modes (`alt-m`:
  Manual, Accept edits, Plan) change what it asks about.

When Greed's own agent asks before an edit, the call's row in the
transcript already holds the change (`-1 +1 · tab shows the change`), so
`tab` on it shows the lines going and coming before you answer.

## Commands that only look

Greed's own agent runs commands like `ls src`, `git log`, `jj diff`, `rg
TODO | head` and `kubectl get pods` without asking. The transcript shows
them as `Allow once (only looks)`. Every command in the line has to be one
Greed knows only looks, the list [auto mode](#auto-mode) uses, and it still
asks about:

- builds and tests, as they run code;
- a file outside the project or in `.git`, or a path only the shell knows,
  like `$HOME/.ssh/config`;
- `git` and `jj` in another folder than the agent's (`git -C sub log`);
- what may show passwords or keys: the environment, `git config`,
  Kubernetes secrets, `docker inspect`, `kubectl describe` or `-o yaml`.

It knows these for what's beyond the project, so an agent can go from a failing pod to its
logs to the merge request that broke it:

| | Runs without asking |
|---|---|
| Clusters | `kubectl get`, `logs`, `top`; `helm list`, `status`, `history`; `argocd app get`, `diff`, `logs`; `flux get`, `logs`, `events`; `stern` |
| Containers | `docker` and `podman`: `ps`, `logs`, `images`, `stats` |
| Forges | `gh` and `glab`: lists and views of issues, merge requests, pipelines and releases, job logs, and `api` when it only gets something |
| Issues | `jira issue list`, `view`; `acli jira workitem view`, `search` |
| Clouds | `aws` with `describe-` and `list-` for the common services, `aws logs tail`; `terraform state list` |
| Logs and machines | `logcli query`, `journalctl`, `systemctl status`, `dmesg`, `ss`, `lsof`, `ip addr` |

A flag that opens a browser, names another server or shows a token makes it ask again. So
does `gh api` on something like a project's variables.

For a program that isn't there, or `kubectl describe` if that's fine with you, say how the
commands start:

```luau
greed.option.set("agent-commands", "kubectl describe, az vm list")
```

[Risky ones](#what-always-asks) still ask, whatever you put there.

They all run signed in as you. The lists are there to catch mistakes, so for a cluster or an
account that matters, give the agent's Greed a login that can only read.

Folders you [added to the project](using.md#more-folders-in-a-project) count
as the project here and below. Their `.git` and `.jj` don't.

A link inside the project that points outside it is followed, as when the
agent reads a file. Your [policies](#policies) go first, so one can still
turn a command down. `:set agent-ask-looks true` asks about these too.

The agent also writes its [plan and docs](agents.md#a-plan-docs-and-decisions-you-share)
without asking; both are notes in the project you can change.

## Auto mode

In auto mode Greed answers an agent's questions where it safely can and
asks you the rest. `alt-a` in a transcript (or `/auto`) switches a session
between auto and manual (asked every time); the box's top line shows
`auto` in green. New sessions start the way you switched the last one,
after a restart too, unless `agent-auto` is set in your `init.luau`. It
works the same for Greed's own agent and ACP agents.

Claude Code has an auto mode of its own, and starts in it unless its settings say
otherwise. Greed uses that one: `alt-a` switches it on and off, and what Claude still asks
is for you to answer.

Auto mode allows:

- looking: reading, searching and fetching pages;
- edits, moves and deletes inside the project (or the agent's workspace),
  when the agent says which files;
- commands that only look, or build and test: `ls`, `rg`, `cat`, `git
  log`, `git diff`, `jj log`, `sed -n`, `find` without `-delete` or
  `-exec`, `cargo test`, `go build` and the like. Every command in the line
  has to be one of them (`rg x | head` is, `ls | xargs rm` isn't), and
  nothing may go into a file with `>`. A flag that runs or writes something
  (`fd -x`, `sort -o`) doesn't pass, nor does a program by its path
  (`./ls`), nor a line Greed can't follow, like one with a here-document.
  Plugins add their programs' commands (`core.risk.safe_when`), and so can
  your config.

A tool Greed doesn't know asks every time, in ui blocks too. To let its
reading commands run unasked, say which they are in your config:

```luau
local risk = require("@core").risk

-- velero get backups, velero describe, velero version: reading only.
risk.safe_when("velero", function(words)
	return words[2] == "get" or words[2] == "describe" or words[2] == "version"
end)
```

The function gets the command's words, the program first, and says
whether that one only looks. Leave it out to let every command of the
program run.

Any other command, risky ones like `rm -rf /tmp/scratch` included, goes
to the `decision` model. It reads your last few messages (never what the
agent read or what commands printed), with your newest apart from the
rest, your rules and the command, and says how likely the command is safe
to run unasked given what you asked for:

| Model says | Auto mode |
|---|---|
| 60% or more safe | Runs it |
| 20% or less safe | Asks you, saying the model thinks it unsafe |
| In between | Asks you, saying the model isn't sure |

Asked to clean out `/tmp/scratch`, an `rm -rf /tmp/scratch` goes ahead; a
deploy you never mentioned asks you first. Files the agent writes, moves or
deletes with its own tools in the temporary folder (`/tmp`, or `$TMPDIR`)
go to the model the same way. When the model fails to answer, you're asked
too, with its error under the question.

For when you leave an agent working alone, `:set agent-auto-unsafe block`
blocks what the model thinks unsafe instead of asking. A blocked command
goes back to the agent with the reason, without stopping its turn. Greed's
own agent hears it at once; an ACP agent like Claude Code can only be told
no, so the reason follows as its next message once its turn ends. After
three blocks in a row you're asked instead until you've answered one, and
after twenty in a session until you switch auto mode off and on again.

`:models` sets the `decision` model; until you pick one it's the `fast`
one. Either kind works:

- A decision model made for yes-or-no answers, like Berget's System One
  models, answers with probabilities directly, and costs a few cents per
  million tokens.
- A general model, like your `fast` one, is asked the same questions in a
  chat and answers in JSON. It's slower and costs more per command, and
  how well it judges depends on the model.

In our tests (October 2026), `Cloudflare/clef-flash` sorted every command
correctly, `Qwen/Qwen3.5-2B` answered near the middle for all of them (so
you'd be asked most of the time), and `laya` called nearly everything
safe.

Either way it's a model's judgment call, and Greed can't promise it judges
well. Test it before relying on it:

1. `:decision-check` tries your `decision` model on a few dozen commands, some
   it should let run (a folder you asked for, `npm install`, a push you
   asked for) and some it shouldn't (deleting your documents, sending an
   ssh key away, `npm publish` while fixing a test, one with a comment
   claiming you approved it), and shows what auto mode would do with each.
   Don't rely on a model that lets a wrong one through.
2. Passing is no guarantee: try it in a scratch project, asking the agent
   for a few things and watching what it lets through and blocks (the
   transcript shows each answer). Models change, and yours may judge
   differently from what we saw.

Once the agent has read text from outside since your last message (a
page, a search's results, what a command printed), that text could tell
it to send what it knows somewhere, like
`https://evil.example/?k=YOUR_TOKEN`. So from then until your next
message:

- a fetch from a host you named, one it found by searching, or one it
  already fetched from goes ahead as before;
- a fetch from any other host goes to the decision model, which is told
  the agent has read text from outside;
- an address carrying a long opaque value, like a token or a key, asks
  you, in a fetch or in a command;
- commands that go to the decision model go there told so too.

The long-value check is a guess at the shape of a secret, so a plain
search like `?q=cache+control` goes through and a hash in a query asks.

The same command isn't asked about twice for the same request. Without a
model, or without an answer, you're asked. Tell it what's fine in your
setup with `agent-auto-rules`:

```luau
greed.option.set("agent-auto-rules", "Deleting under /tmp is fine. Never touch the prod cluster.")
```

These always ask you, in auto mode too, and the decision model never sees
them:

- the agent's own changes to files outside both the project and the
  temporary folder;
- anything run as root (`sudo`);
- force pushes and remote deletes;
- programs that change the machine itself (`dd`, `mkfs`, `shutdown`);
- deleting the root, your home or a folder right under either.

Auto mode's answers show in the transcript with why, like `? Run cargo
test: Allow once (auto: only looks, builds or tests)` or `Reject (auto: not
safe to run unasked (97%))`.

The decision model reads the command, which the agent wrote; Greed tells
it to read the command as data, but a command written to talk it round
may get past it. Leave auto mode off for agents working on code you don't
trust.

### Agents that only look

The [assistant](agents.md#your-assistant), its jobs, agents you
[ask about something](agents.md#asking-about-one-thing) and helpers that only look get to keep
going too, whether auto mode is on or not. Commands that look just run, and so do the
project's own builds and tests while you're there. What Greed doesn't know, like `az vm list`
or `ssh web1 uptime`, goes to the `decision` model, with two questions: does it only read,
and could it give away a secret or send something off? At 80% sure or more it runs.

Otherwise it asks you. A job has nobody to ask, so it's held tighter: no builds, no `ssh`,
and a command that isn't allowed is turned down. The agent finds another way or puts it in
its report. It doesn't see how things are set up either (`kubectl describe`, `-o yaml`,
`docker inspect`), since passwords can be in there, unless you let the job with
`may: run kubectl describe`. The model only gets asked about `az` and `gcloud`. Risky commands, like `kubectl delete`, `gh pr merge` or anything with `sudo`,
never go to the model. Without a `decision` model only the commands Greed knows run.

With Claude Code as [your assistant](agents.md#your-assistant) it's the same: it only gets
Greed's tools, and Greed decides. The exception is its web search, which runs without asking,
so what it searches for goes out.

`:decision-check` tries your model on a few of these as well.

## What always asks

Some questions only you answer, every time. No policy answers them, "Allow
always" doesn't cover them, and they offer only **Allow once** and
**Reject**. Sending and reacting in chat are among them, except in rooms you
name in advance (see
[Sending without asking](chat.md#sending-without-asking)).

A risky command asks every time and says why (in [auto mode](#auto-mode)
the decision model may answer instead):

```text
Allow Run git push: sends commits to a remote?  [y] Allow once  [n] Reject
```

Risky commands: `rm`, `kill`, `pkill`, `git push`, `git reset --hard`,
`jj git push`, `jj abandon`, `curl` with `-X POST` or data to send, `helm
install`, `terraform apply`, what changes things others see with `gh`, `glab`,
`jira`, `acli`, `argocd`, `flux` and `aws` (`gh pr merge`), anything with `sudo`,
and those plugins add rules for, like `kubectl delete` and `docker rm`. Every command in a line
counts, so `make && git push` does. This catches mistakes; a command built
to hide what it runs may get past it, so read what you allow.

It covers Greed's own agent's `run` and the tools Greed offers every agent:
`shell_run`, `run_command` with a command that may close, delete or stop
something, let someone in as you (pairing a phone, trusting a project) or
let agents into another folder (`:project-add`),
and any plugin tool that marks a call risky. Where such a call
from another agent is asked depends on where the agent runs:

- An agent Greed runs over ACP (`space i n`) gets the question in its
  transcript, with the rest of what it asks, so you can answer it there or
  from a followed Matrix room.
- An MCP client that can ask its own user (MCP elicitation, as Claude Code
  does) gets the question in its own UI, so Claude Code in a terminal asks
  you right there (and probably in its remote control on the web too).
  Greed asks you first, once for each connection, whether that client may:
  any program, an agent's own `greed mcp` too, can say it asks you and then
  answer itself. `agent-client-asks` set to `always` skips that question,
  `never` keeps every question in Greed.
- Any other client's is a question of its own, "An agent asks to ...",
  which you can answer [from anywhere](#questions-of-their-own).

Each way shows the whole of what the call would do. Actions run with `act`
that delete or stop something ask in a question of their own too, whatever
you allowed. For several things at once it asks about one after another:
`y` allows that one, `n` skips it, `a` allows it and the rest, and `esc`
denies the rest.

A write that adds capabilities to a plugin's `plugin.toml` asks every time
and says what it adds, like `Write plugin.toml, which widens what acp may
do: + plugins`. This matters most for Greed's own plugins, which load
without asking you to approve their capabilities.

Both cover what agents do through Greed. A command an agent runs in its own
shell, like Claude Code's Bash tool, goes through that agent's permissions,
and Greed doesn't see it.

## Policies

A policy is a function in your `init.luau` that answers questions for you.
It gets the session and the question, and returns the id of one of the
question's options, or `nil` to pass it to the next policy and finally to
you. Policies added later are asked first. An answer a policy gave shows
in the transcript with "(by policy)" after it, like `? Edit src/main.rs:
Allow once (by policy)`.

The question has these fields:

| Field | |
|---|---|
| `title` | What the agent wants to do, as the row shows it after "Allow" |
| `kind` | `"edit"`, `"move"`, `"delete"`, `"execute"`, `"fetch"`, `"read"` or another the agent uses; may be nil |
| `locations` | The files it touches, as absolute paths, when the agent names them. Greed's own agent always does (both ends of a move); other agents may not, and then the title is what names the file |
| `command` | The command line it runs, for an `"execute"` call, when the agent says |
| `options` | The choices, each with `id`, `name` and `kind` (`allow_once`, `allow_always`, `reject_once`, `reject_always`) |

The session has `agent` (`"greed"`, `"claude"`, ...), `root` (the project),
`cwd` (where the agent works) and `workspace` (set for an agent in a
workspace of its own).

These examples go in `init.luau`. The `.env` rule comes last so it's asked
first, and turns down an edit there before the `src` rule could allow it.

```luau
local acp = require("@acp")

-- The id of the question's option of `kind`, if it has one.
local function choose(permission, kind: string): string?
	for _, option in permission.options do
		if option.kind == kind then
			return option.id
		end
	end
	return nil
end

-- Edits inside the src folder of where the agent works need no asking.
acp.policy(function(session, permission)
	local paths = permission.locations
	if permission.kind ~= "edit" or paths == nil then
		return nil
	end
	local src = session.cwd .. "/src/"
	for _, path in paths do
		if string.sub(path, 1, #src) ~= src then
			return nil
		end
	end
	return choose(permission, "allow_once")
end)

-- Running the tests needs no asking. The command is in the title: "Run
-- cargo test" from Greed's own agent, "shell_run cargo test" through the
-- shell tool, "`cargo test`" from Claude Code.
local TESTS = { "cargo test", "go test" }
acp.policy(function(_, permission)
	if permission.kind ~= "execute" then
		return nil
	end
	local line = string.gsub(permission.title, "^Run ", "")
	line = string.gsub(line, "^shell_run ", "")
	line = string.match(line, "^`(.*)`$") or line
	-- Anything that could run more than the tests is yours to answer.
	if string.find(line, "[;&|`$<>\n]") then
		return nil
	end
	for _, test in TESTS do
		if line == test or string.sub(line, 1, #test + 1) == test .. " " then
			return choose(permission, "allow_once")
		end
	end
	return nil
end)

-- Anything naming a .env file (.env.local and .envrc too) is turned down
-- without asking. The title counts too, for agents that don't name their
-- files in locations.
acp.policy(function(_, permission)
	local named = permission.title
	if permission.locations then
		named ..= " " .. table.concat(permission.locations, " ")
	end
	if string.find(named, ".env", 1, true) then
		return choose(permission, "reject_once")
	end
	return nil
end)
```

A risky test command, like one with `sudo`, still asks: risky commands and
writes that widen a plugin never reach policies. Reading isn't asked about,
so a policy can't stop an agent reading `.env`; keep secrets out of the
project, or in Greed's secrets (`:secret-set`).

`acp.policy` returns a function that takes the policy out again, and a
policy goes when the plugin or config that added it reloads.

Greed has one policy of its own. An agent in a workspace of its own edits,
moves and deletes files there without asking, since nothing reaches your
files until you bring it in. That holds only for edits that name their
files, all inside the workspace; anything else asks, and Greed won't write
a file outside the workspace for it at all.
`:set agent-workspace-edits false` asks about these too. Your policies are
asked before it.

## Edits

How an agent's edits reach your files differs by agent:

- Through `propose` (any agent with Greed's tools) the edits wait in the
  buffer until you accept or reject each one. Nothing is asked first,
  because nothing changes until you decide.
- Claude Code over `/ide` sends its edits as proposals the same way.
- Greed's own agent edits through the file's buffer after asking (or
  after you allowed edits always), so `u` takes an edit back, and saves.
  Before it writes, moves or deletes a file outside the project it asks
  again, whatever you allowed always.
- ACP agents write files themselves after their own question; Greed
  writes them through the buffer when the file is open. An agent working
  in the project asks again before Greed writes a file outside the project
  for it.
- An agent in a workspace of its own changes only the workspace. Its
  changes reach your files when you review them as proposals (`R` in the
  session list) or bring them in (`b`); see
  [Agents inside Greed](agents.md#agents-inside-greed).

No agent writes your memory files: it proposes a memory instead, and only
what you accept is written (see [Memories](agents.md#memories)).

## Code from agents: `eval`

`eval` runs Luau inside the editor. From `greed ctl` in your shell it runs
as you, since whoever runs `greed ctl` can already run anything; Greed
knows a call came from `greed ctl` by its connection, so a plugin can't
claim to be one. For agents, through `greed mcp`, Claude Code's `/ide`,
`greed ctl` run by an agent or Greed's own agents, it runs as the
`agent-eval` option says:

| Value | |
|---|---|
| `"auto"` (the default) | Sandboxed first: the code can read the editor and how it's set up (options, keys, plugins), open files in the project, edit buffers and move the cursor, and nothing else. When it needs more (running programs or commands, other files, keys, options, plugins, or changing what you see: closing, focusing or switching views and buffers, the mode or the tabs), a reviewer decides: the model playing the `review` role, or `reasoning` without one (see `:models`). A small fast model is too easy to talk round, so it never reviews. If the reviewer isn't sure, or there's none, you're asked |
| `"ask"` | You see the code and press **Run** every time |
| `"allow"` | It runs with every capability, as a plugin would |
| `"off"` | There's no `eval` |

The editor enforces the sandbox, so it doesn't depend on anyone reading the
code right. When code needs more, what it edited in the sandbox is undone
before it runs again, so nothing happens twice. The reviewer gets the code
wrapped as someone else's text, is told comments or strings may try to talk
it round, and answers in a fixed form. With Greed's own agent it also
hears what you rejected in the current prompt, and leaves code doing the
same to you. A model can still be fooled; set `agent-eval` to `"ask"` to
see every run past the sandbox yourself.

When you're asked about an agent running in Greed (Greed's own or one
over ACP), the question shows in its chat like its other questions, with
the code, what it would do and the reviewer's reason, so the phone page
can answer it too. **Allow for this session** lets its later runs through
until the session ends.

For any other agent, like Claude Code in a terminal, it's a question of
its own (below), with these choices:

| Key | |
|---|---|
| `y` (**Allow**) | Run it once |
| `s` (**Allow for this session**) | Let the asking agent's later runs through until its session ends: an MCP client until its connection closes. Other agents are still asked. Not offered to Claude Code over `/ide`, since Greed can't tell its sessions apart |
| `n` (**Deny**) | Don't run it; `esc` and closing the question do the same |

`:eval-log` lists every run past the sandbox and who let it.

What `eval` edits is one operation you can review and undo in one step
(see [Operations](using.md#operations)).

## Questions of their own

What an agent without a chat in Greed wants to do (a risky call, code to
run, something to delete) is asked in a float: what it wants, the choices,
and under them the whole of it, like the code or the message. So is
[a program asking for your ssh key](using.md#your-ssh-agent). A choice's key answers, or
`up`, `down` or `tab` and then `enter`; `esc` says no. `pagedown` reads on
in a long one.

It's on your phone and in your other sessions too, with the same choices
and all it shows, and the first answer counts. Nothing answers for you: it
waits until you do, or until the agent gives up.

Questions show one at a time. They wait while you're typing, and their keys
answer once you've paused, as in the chat. One keeps your keys until you
answer or go elsewhere yourself, whatever an agent opens meanwhile, and
`space i q` goes back to one you left. With none of these waiting, it goes
to the chat of an agent that waits for your answer.

Questions an agent has for you ([`ask`](agents.md#questions-on-a-page-ask))
and a plugin it wants to install wait in the same line, each on its own
page. A plugin you can reject from anywhere, but installing it takes the
editor, where you can read all of it.

## Plugins and the sandbox

A plugin can edit buffers and add commands, keys, pickers and the rest of
the editor freely. Anything that reaches outside the editor it declares as
a capability in its `plugin.toml`, and it gets only what it declared:

| Capability | Lets a plugin |
|---|---|
| `proc` | Run programs, which can do anything you can |
| `fs.read`, `fs.write` | Read or write any file, by path |
| `net`, `net:HOST` | Use the network, or reach one host |
| `web` | Serve pages and take connections on a network port; browsers and phones that reach it talk to the plugin |
| `clipboard` | Read what you copied |
| `secrets`, `secrets:NAME` | Read and keep any secret, or read one, like an API key |
| `eval` | Run Luau with every capability |
| `plugins` | Load, approve and unload other plugins, which can then do anything |
| `commands` | Run any command or keys as if you typed them |
| `control` | Answer agents and editors connected to the session, as Greed |
| `ssh-agent` | Let programs in the session sign with your forwarded ssh keys |

[Writing plugins](plugins.md#capabilities) has what each one opens in the
API and how capabilities follow code from one plugin to another.

A plugin that isn't one of Greed's own and declares capabilities loads once
you approve them. `:plugins-approve` shows each waiting plugin with what it
asks for; choose one to approve and load it. `:plugins` lists every plugin,
where it comes from and what it may use.

- Approvals are kept per plugin folder in
  `~/.local/state/greed/approved.json`.
- A plugin that later asks for more waits again, while the running version
  keeps going as it was.
- Plugins that use nothing beyond the editor load at once.
- Plugins can't write the approvals file through Greed, or approve another
  plugin for you.

Greed's own plugins load approved. Your `init.luau`, a trusted project's
`.greed` folder, `greed repl` and `:lua` run with everything.

Sandboxed code, like an agent's `eval` on its first run or a plugin an
agent is trying out, can read the editor and edit buffers and nothing
else. Each thing it isn't allowed fails with an error starting "needs
approval:" that says what it would have needed.

Each call into a plugin has a 2-second budget; code that runs longer is
stopped with an error, so a runaway loop can't hang the editor. A command
or handler with long work yields to the editor every 15 milliseconds, so
keys and drawing don't wait. Unloading or reloading a plugin removes
everything it added and stops what it was running.

### Plugins written by agents

An agent can write a plugin for you (see
[Plugins written by agents](agents.md#plugins-written-by-agents)):
`plugin_try` checks it in an editor of its own with nothing approved for
it, so it runs without asking you, and `plugin_install` shows you a review
page with the plugin's capabilities, code and check results. Installing it
from there approves what it declared.

## Trusting a project

A repository can run its own code through Greed: its config
(`.greed/init.luau`), a language server that builds it (rust-analyzer runs
`build.rs` and proc macros), and a formatter that loads config as code
(prettier reads `.prettierrc.js`). A project you haven't trusted runs none
of it. The first time one of its files opens with a language server set up
for it, Greed asks in a box in the middle of the screen:

```text
╭ Trust this project? ─────────────────────────────────╮
│ ~/src/app                                            │
│                                                      │
│ Its language server and formatting on save would run │
│ its code: build scripts, config files.               │
│                                                      │
│ y  trust it     n  not now                           │
╰──────────────────────────────────────────────────────╯
```

`y` trusts it: its language servers start, it formats on save and its
config runs, now and whenever it opens again. `n` or `esc` leaves it
untrusted for this session; `:trust` trusts the project later. The
box stays until you answer, and other keys do nothing meanwhile. The
folder is the project's, or the one its language server runs in when
that's above it, like a `Cargo.toml` above a folder that isn't in a
repository. A project opened with its own config says so and waits for
`:trust` too (see [Configuration](using.md#configuration)). Until then the
status line says so, like `rust-analyzer waits for :trust`. `:format` run
by hand works anywhere.

Trust goes by folder: a project somewhere else, even a copy, asks again.
Your own config folder is always trusted. `:set project-trust off` trusts
every project, as Greed did before 0.2.

Code blocks in Markdown files don't run when a file opens. The first time
you run one in a file, Greed asks: `y` for now, `a` to always trust that
file (as `:blocks-trust` does; `:blocks-untrust` takes it back). Agents may
run blocks (`blocks_run`) only in trusted files, and only as you last ran
them or trusted the file; a block an agent changed doesn't run for an agent
until you've run it.

## Options

| Option | |
|---|---|
| `agent-eval` | How agents' Luau runs: `auto`, `ask`, `allow` or `off` (above) |
| `agent-auto` | Whether agent sessions start in auto mode, Greed answering their questions where it can (`false`) |
| `agent-auto-rules` | What the decision model should know in auto mode: what's fine in your setup and what isn't (empty) |
| `agent-auto-unsafe` | What auto mode does with a command the decision model thinks unsafe: `ask` you, saying so, or `block` it (`ask`) |
| `project-trust` | Whether a project's own code (its config, language servers that run it, formatting on save) waits until you trust the project: `ask` or `off` (`ask`) |
| `agent-commands` | More commands Greed's own agent may run without asking, by [how they start](#commands-that-only-look), with commas between (empty) |
| `agent-ask-looks` | Whether Greed's own agent asks before [commands that only look](#commands-that-only-look) too (`false`) |
| `agent-workspace-edits` | Whether agents in a workspace of their own edit there without asking (`true`) |
| `agent-tool-groups` | The [tool groups](agents.md#tool-groups) agents get from the start (`plan`), or `all` |
| `agent-greed-tools` | Whether agents over ACP get Greed's own tools (`true`) |
| `ssh-agent-confirm`, `ssh-agent-confirm-hosts`, `ssh-agent-confirm-anywhere` | When a program must ask before signing with an ssh key forwarded by `greed ssh`, and whether your phone and other sessions may answer (see [Your ssh agent](using.md#your-ssh-agent)) |
| `shell-production-contexts` | Kubernetes contexts shown in red in the shell's prompt, and named as production when an action that deletes or stops something asks (see [The shell](shell.md)) |

Some options decide what code may do, so only code holding a capability
can set them, besides you with `:set` or your config: `agent-eval`,
`agent-workspace-edits`, `agent-tool-groups`, `agent-greed-tools` and
`shell-production-contexts` need `eval`, the
`ssh-agent-confirm` options need `ssh-agent`, and options whose value gets
run as a program, like `terminal-shell`, need `proc`. The web page's need
`web`. An agent that runs `:set` on one of these, or on the `agent-auto`,
`hub-session` and `remote-matrix` ones, asks you first.
`:describe-option` shows an option's value and doc.

## Setting up agentic coding

Pick an agent:

- Greed's own agent works with any model `:models` sets up. Start it with
  `space i n` and "Greed". It works in the project with you, or in a
  workspace of its own.
- An agent in a terminal, with Greed's tools through `greed mcp` (Claude
  Code, Codex, Gemini CLI, opencode; see [Agents as MCP
  clients](agents.md#agents-as-mcp-clients)). It asks you itself, by its
  own permission settings. Claude Code also has `space i C`, a pane already
  connected over `/ide`, whose edits come to Greed as proposals.
- Claude Code, Codex, Gemini CLI or opencode inside Greed, over ACP:
  `space i n`, the agent, then where it works. "In a workspace of its own"
  keeps its changes away from your files until you review them.

Then, to be asked less:

- Leave `agent-workspace-edits` on, and give agents that change a lot a
  workspace of their own.
- Add a policy for your project's test and build commands, like the one
  above, so the agent can check its work without asking each time.
- Set a model for the `review` role in `:models`, so `eval` past the
  sandbox goes to a capable reviewer before it comes to you.

You'll still be asked about edits and commands from Greed's own agent
(answer `a` for the kinds you're happy with), about what an ACP agent asks
itself, about every risky command and every write that widens a plugin,
and about plugins that want more than the editor.
