# The shell

`:shell` opens a shell in a buffer; `greed --shell` starts Greed in one.
Type a command at the prompt and `enter` runs it. It becomes a block above
the prompt: the command, what it printed and how it ended. Blocks stay, so
you can search, fold, copy and rerun them, and send their output to the
next command. For a long interactive session, use a terminal pane.

[![kubectl get pods in the Greed shell, then the pods that aren't running, the failing pod's logs opened from its row, then a chart of block 1's restarts](https://github.com/johnae/greed/releases/download/media/kubectl.png)](https://github.com/johnae/greed/releases/download/media/kubectl.mp4)

```text
❯ 1 cargo test -q                         ✗ exit 101 · 4.1s
error[E0308]: mismatched types
 --> src/main.rs:12:5
❯ 2 git status --short                    ✓ 0.02s
 M src/main.rs
⎇ main ~/s/app ❯ |
```

The prompt shows the shell's folder (every folder but the last cut to its
first letter), and before it what [the prompt](#the-prompt) knows, like
the git branch.

| | |
|---|---|
| `space o s` | Switch to this project's shell, or open one; with several, or from the only one, list them with a new one to open |
| `:shell NAME` | Open another shell |
| `:!cargo test` | From anywhere, run a line in this project's shell (opening one if there's none); its output stays there as a block |

Each shell has its own folder and variables, and a project can have
several. Shells and their blocks last until you close them or the session
ends. There's nothing to save, so `:q` doesn't ask about them.

A new shell says to type `help`, which lists what the shell runs itself,
what a line can hold, which shell runs the rest, and the keys in your
style; `help TOPIC` shows one part (`builtins`, `line`, `tables`, `prompt`
or `keys`).

## The prompt

```text
⎇ main ⎈ prod-eu:payments ~/s/infra ❯ kubectl get pods
```

Before the folder, the prompt shows:

- the branch of the repository the shell is in (with jj, the nearest
  bookmark and the change)
- the kubernetes context and namespace `kubectl` would use (from the
  `kubernetes` plugin), read from the config files `KUBECONFIG` names or
  `~/.kube/config` without running kubectl, so it costs nothing
- `❄ devenv` in a project with a devenv environment (see [Project
  environments](#project-environments))

They're worked out again after every command, so a `cd`, a checkout or
`kubectl config use-context` shows on the next prompt. Plugins can add
pieces of their own, a cloud profile say; `help prompt` lists what's
there.

A context matching a pattern in `shell-production-contexts` (`prod` by
default; several go with spaces between them, as Luau patterns, like
`:set shell-production-contexts "prod ^live%-"`) shows in red, and so
does the `❯`.

| | |
|---|---|
| `space o k` (`:kube-context`) | Switch the context, from those your kubeconfig has with their namespaces, the current and production ones marked. A click on the context in the prompt does the same |
| `space o K` (`:kube-namespace`) | Switch the namespace, from those the cluster has |
| `enter` in either list | Switch everywhere, as `kubectl config use-context` does |
| `ctrl-s` in either list | Switch only in this shell, which then reads a small kubeconfig of its own ahead of yours; other shells and terminals keep theirs (prod in one shell, staging in the next) |
| `:kube-context NAME` | Switch to one directly; `:kube-context! NAME` only in this shell |
| `:kube-namespace NAME` | The same for the namespace; `:kube-namespace! NAME` only in this shell |

Each piece has a color of its own from the theme (`shell.segment.git`,
`shell.segment.kubernetes`, `shell.segment.environment`). With a Nerd Font,
`:set shell-icons nerd` uses its icons in place of `⎇ ⎈ ❄`.

With [starship](https://starship.rs), `:set shell-prompt starship` shows
your starship prompt instead, with its colors. Greed runs `starship
prompt` after each command with the shell's folder, variables, the last
exit code and how long it took. The `❯` stays Greed's own (red in
production), so starship's prompt character is left out. In your config:

```lua
greed.option.set("shell-prompt", "starship")
```

## Blocks

A block starts with its command, `❯` before it (`◆` for one an agent ran)
and its number, the `3` of `$3`. After the command come how it went, how
long it took, where `cd` went and which variables it set:

| | |
|---|---|
| `◐` | Running, with how long so far |
| `✓` | Done |
| `✗ exit 1` | Failed, with its exit code |
| `■ INT` | Stopped |
| `↗` | Handed to a terminal |
| `?` | A question to a model that brought no command back |

A block that went quiet while it could be reading a line says it may be
waiting for input. One that has printed nothing after a second says so
where its output will go, so a slow command (kubectl reaching a far
cluster) shows it's at work.

Output that's JSON or a table is kept as a value on the block too, and
the status says so (`JSON · 3 items`, `table · 12 rows`); see [Filtering
and tables](#filtering-and-tables). Places in files the output names, like
`src/main.rs:12:5`, are links: `] e` and `[ e` go to them, and `enter` on
one opens the file there, taking relative paths from the folder the block
ran in.

A block shows at most `shell-max-lines` (5000) lines of its output, the
first half and the latest half, saying how many it leaves out between them;
`space v` opens all of it in a buffer of its own. Past `shell-max-record`
(8 MB) the whole output goes to a file in the cache folder, which `space v`
opens.

A prompt of more than `shell-confirm-lines` (5) lines, as pasting a
transcript or a file can leave there, asks `y/n` before it runs as one
command.

Everything above the prompt is read-only: you can select and copy it, but
not change it. Typing or pasting there, in any style and with or without
blocks mode, goes to the end of the prompt, and backspace at the prompt's
start deletes nothing.

Undo at the prompt takes back what you typed since the last command ran,
even while output streams in above it; it never reaches into a command
that ran.

## Moving between commands

`esc` at the prompt goes to blocks mode (`BLOCKS` on the status line),
where the commands you ran and the rows they printed are things to move
between and act on, a key each. It takes the place of your style's normal
mode, so coming back to a shell from a file you opened lands here, and so
does clicking in a command's output. The selected command or row is
marked, with its keys on a line under it:

```text
❯ 2 df -kP ✓ 0.04s · table · 13 rows
enter change · r run again · / filter · . actions · ↓ rows · J K commands · esc prompt
Filesystem     1024-blocks       Used  Available Capacity Mounted on
```

| Key | |
|---|---|
| `up` `down` (`k` `j`) | A step through everything you can act on, in order: a command, the rows it printed (a table's rows, like pods or files, or the files and lines it names), the next command, and last the commands still running on the strip above the prompt, where `enter` watches one and `s` stops it. Other text is passed over; `o` opens it to read and search |
| `J` `K` (`ctrl-down` `ctrl-up`) | The next or previous command, past its rows |
| `right` `left` (`l` `h`) | Into the command's rows, or back up to the command |
| `enter` | On a command, put it at the prompt to change: running it then runs it again in its place (`↻ 2` before the prompt says so; empty the prompt to run something new instead). On a row, what the row does: open the file and line it names, describe the pod |
| `r` | Run the command again in its place |
| `b` `d` | What it showed the run before, or what changed since then, `-` then and `+` now |
| `/` | Keep the rows with what you type |
| `.` | What can be done with it, or with the row |
| `y` `Y` | Copy what it printed, or the command |
| `o` | Open what it printed in a buffer of its own, to edit or search |
| `v` | Show it in a pane beside, following it while it runs, to filter there on its own |
| `p` | Its JSON lines readably, or as they came (see [JSON lines](#json-lines)) |
| `s` `ctrl-c` | Stop it |
| `ctrl-t` | Type into its program, in a terminal in the shell's place |
| `ctrl-r` | Pick a command typed before, in any shell |
| `tab` `shift-tab` | Fold it under its command or unfold it, or all of them |
| `:` | The command line |
| `?` | These keys |
| `g` `G` | The first or last command |
| `esc` `i` `a` | Back to the prompt |

Typing a character goes back to the prompt with it, and keys with nothing
on them do nothing, so you never type into a command's output. `space` and
its keys work as elsewhere.

`:set shell-blocks false` goes back to moving about the shell as text, with
`esc` going to your style's own normal mode and the keys under
[Keys](#keys).

### Drilling down

What an action on a row runs comes up where you are, as k9s shows it: `enter`
on a pod, or `.` and "logs", opens what it ran in a float over the shell,
titled with the way there:

```text
❯ 1 pods › victoria-logs-collector-5c9b6 › describe
```

Acting on a row in that float goes a level further down in its place, and
`esc` goes back up one, to the row you were on. Every command still lands
in the shell too, in the order it ran, so it's there to read again,
filter, or pin to a board. This works for every kind of row with actions,
not only pods.

A command that keeps running, like following a pod's logs, stops when you
go back up from the float it was started to show. `ctrl-z` goes back up
and leaves it running instead, on the strip above the prompt, as `ctrl-z`
puts a job in the background in a shell. The float's footer says which
key does what.

`/` in the float filters what it shows, as you type. The shell keeps every
line, lines still to come are filtered as they arrive, and changing the
filter shows the lines it hid. To watch the same log two ways, `v` on the
block in blocks mode (or "open beside" in its actions) opens it in a pane
beside, as many times as you like, each with its own `/` filter.

A float showing a block, like the one `enter` on a running block opens,
keeps its own keys: `esc` closes it.

## Keys

In Helix and Vim you type at the prompt in insert mode. With
`shell-blocks` off, `enter` on a block, the keys for moving between blocks
and files, `g o` and the `space` keys work in normal mode; `up`, `down`,
`alt-enter` and `tab` work while typing.

| Keys | |
|---|---|
| `enter` | At the prompt, run what's there. On a running block's line above the prompt, open the block in a float. On a block, put its command at the prompt to change; on a file and line it names, open it there; on a row that's a thing (a file, a pod), do its usual action |
| `alt-enter` | Another line at the prompt |
| `up` `down` | At the prompt: the commands typed before that start with what's typed |
| `ctrl-r` | Pick a command typed before, in any shell |
| `right` `end` `ctrl-e` | At the end of the prompt, take the rest of the command it suggests |
| `tab` | Complete a program, its arguments and flags, a file or folder, a variable, `$3`, `buf:` or `@sel`: the only match or what they all start with at once, else a menu, which `tab` again goes through |
| `ctrl-c` | Interrupt the running block |
| `ctrl-t` | Type into the running block's program, in a terminal in the shell's place |
| `[ p` `] p` | The block before or after the cursor |
| `g o` | Select the block's output |
| `] e` `[ e` | The next or previous file and line the output names |
| `space r` `space R` | Run the block again as it ran, or in the shell's folder now |
| `space C` | Change the block's command and run it in the block's place |
| `space y` `space Y` | Copy the block's output, or its command |
| `space x` | Stop the running block for good |
| `space v` | Open the block's whole output in a buffer |
| `space c` | Take the finished blocks away |
| `/` | On a block's output, keep the lines (or a table's rows) with what you type; elsewhere, search |
| `space s` `space S` | Sort a table by the column under the cursor; show a block as it came |
| `tab` `shift-tab` | On a block, fold it under its command or unfold it; fold or unfold every block (see [Folding blocks](#folding-blocks)) |

In the vscode style you're always typing, so the keys that need normal
mode have others:

| Keys | |
|---|---|
| `ctrl-c` | Copy when something is selected, else interrupt |
| `ctrl-up` `ctrl-down` | Between blocks |
| `f8` `shift-f8` | Between the files and lines the output names |
| `ctrl-f` | Filter a block |
| `ctrl-k ctrl-l` | Fold or unfold a block; `ctrl-k ctrl-0` folds them all, `ctrl-k ctrl-j` unfolds them all |
| `ctrl-space` | In place of `space` for the keys above |

`space .` (`alt-.` in the vscode style) on a block, or on a row that's a
thing (see [Rows you can act on](#rows-you-can-act-on)), lists what you
can do with it.

## Folding blocks

A folded block shows only its command line, with how it ended and how many
lines it hides (`⋯ 240 lines`). `tab` on a block folds or unfolds it, and `shift-tab` folds or
unfolds them all. In what a command printed, `tab` folds the lines indented
under the line instead, a section of YAML or of `kubectl describe`. A block
that's still printing stays folded as its output grows.

JSON or YAML of more than `shell-fold-structured` lines (100) shows its
top keys folded as it ends, `metadata: ⋯ 24 lines`, and inside a fold
that long, the keys under it, so `kubectl get pods -o json` opens to its
`items`, each one folded. `:set shell-fold-structured 0` shows it all.

Resting the mouse on a folded block shows it in a float without moving the
cursor: scroll it there, or click into it to filter it with `/` and act on
its rows. Moving the mouse away closes it.

Blocks can fold by themselves. Blocks that failed never do, since those are
the ones to read again:

```luau
local greed = require("@greed")
-- Fold a block that printed more than 40 lines as it ends.
greed.option.set("shell-fold-lines", 40)
-- Running a command folds the finished blocks above it.
greed.option.set("shell-fold-older", true)
```

## What runs your commands

The shell runs a few commands itself:

| Command | |
|---|---|
| `cd [DIR]` | Change the shell's folder: a path, `-` for the one before, nothing for home |
| `export NAME=VALUE ...` | Set variables for the commands after |
| `unset NAME ...` | Leave variables out of the commands after |
| `env [reload]` | List the variables this shell sets or leaves out, and the environment its folder brings (devenv, direnv); reload loads that again |
| `history` | The commands typed before |
| `clear` | Take the finished blocks away |
| `open PATH ...` | Open files, or `buf:NAME` buffers, in the editor |
| `help [TOPIC]` | What works here, and the keys in the style you use; a topic for one part |
| `which NAME ...` | What a word at the start of a line runs: a builtin, a table stage, one of your aliases or a program |
| `stop [N ... \| all]` | Stop running blocks by their number, or all of them; without one, list them |
| `watch [-n SECONDS] COMMAND` | Run a command again and again, every two seconds, its block showing what it printed last with the changes marked |
| `prom QUERY [--range DURATION] [--step DURATION] [--url URL]` | Ask Prometheus: a row a series as it is now, or over a range a row a time, to table or chart |
| `data SOURCE [KEY=VALUE...] [QUERY]` | Read a table from a data source: `csv`, `sqlite`, `psql` (see "Databases and files" below) |

What `open` opens comes up in your style's own mode, to read and move
around in, not typing as at the prompt. Plugins add commands of their own
([Writing plugins](plugins.md#the-shell)), and `help builtins` lists them
with these.

Every other line goes to your shell, so `ls` and `ls | head` behave the
same. That's your `$SHELL` when it's a POSIX shell (sh, bash, zsh, dash,
ksh and the like), fish or nu, and `sh` otherwise; `:set shell-fallback
bash` picks one. `cd` and `export` there carry over to the commands after,
as in a terminal. If `shell-fallback` names a shell of another kind, the
line still runs in it, and its block says `cd` and `export` in it don't
carry over. Startup files aren't read for each line, so your shell's
functions are missing unless you `:set shell-fallback-rc true`.

With nu, a table a line gives back (`ls`, `ps`, `open data.csv | where
size > 10`) is data in the block as well as drawn by nu: its rows are
things like any table's (see [Rows you can act on](#rows-you-can-act-on)),
and the stages work on it with its real values: sizes in bytes, dates
in full. Its first 10000 rows are kept that way. nu numbers each row so
the shell knows which line is which.

Your aliases work too. The shell asks your shell for them once, with its
startup files, and a line starting with one runs what it stands for; the
block shows what you typed.

- The shell's own commands win over an alias of the same name.
- `^NAME` runs the program `NAME` whatever else has that name (`^env`, or
  `$3 | ^sort` for the `sort` program rather than the table stage).
- `which NAME` says what runs.
- `:set shell-aliases false` leaves aliases alone.

As in bash and zsh, `!!` in a line is the command before, `!$` its last
word, and a line `^old^new` runs the command before with `old` changed to
`new`. The block shows the command as it ran.

Programs get these variables:

| | |
|---|---|
| `PAGER=cat`, `GIT_PAGER=cat` | So their output comes back as text |
| `GREED_BIN` | The greed program running the editor |
| `GREED_SESSION` | The session's name |
| `GREED_BLOCK` | The block they run in |

## Editing files from a command

A program that opens an editor, like `git commit`, `jj describe`, `kubectl
edit` or `crontab -e`, opens the file in Greed, in the pane the command
ran from. `:wq` (or `:q` once it's saved) hands it back and the shell shows
there again; `:cq` stops the program with an error, so `git commit` gives
up. `EDITOR`, `VISUAL`, `GIT_EDITOR`, `JJ_EDITOR` and `KUBE_EDITOR` are
`greed edit --wait`, so this wins over an editor set in git's or jj's
config. An agent's commands keep your own editor, and `:set shell-editor
false` turns it off; `export EDITOR=vim` in a shell picks another for that
shell.

`greed edit FILE...` works from any terminal too: it opens the files in
the running editor, and with `--wait` returns once each is done with.

## Project environments

In a folder with a `devenv.nix`, the shell loads devenv's environment, as
`devenv shell` would, and its commands run with it: the project's tools on
the `PATH`, its variables, and what `enterShell` sets up. No direnv is
needed, and devenv's own rule applies: a project loads once you've run
`devenv allow` there. The prompt says it's there, `❄ devenv`, with `…`
while it loads (a command typed meanwhile waits for it, its status saying
`loading devenv`, and `ctrl-c` runs it without), or that it failed, which
`env` says more about. A block's time counts from when its program starts,
so the wait isn't in it.

Changing `devenv.nix`, `devenv.yaml`, `devenv.lock` or anything else devenv
read loads it again; `env reload` does too. Leaving the project leaves its
environment behind, and what you `export` wins over it. Every shell in a
project shares one load, and an agent's commands get it too.

A folder with an `.envrc` and no `devenv.nix` loads it through
[direnv](https://direnv.net), when that's installed and you've run `direnv
allow` there, the prompt saying `❄ direnv`. Changing the `.envrc` loads it
again; for other files it reads, `env reload` does. A project with both,
like an `.envrc` holding `use devenv`, gets devenv's straight away.

A folder with a `wrath.toml` loads its wrath project's environment once
you've run `wrath shell --allow` there, the prompt saying `❄ wrath`.
wrath builds it in the background, so the first load waits for that
build, and a change to the project loads it again when the next build is
done. Where the folder also has a `devenv.nix` or an `.envrc`, a wrath
project you haven't allowed leaves it to those.

`shell-environments` (`wrath devenv direnv`) says which kinds load and which
is asked first; `:set shell-environments ""` turns them off. Plugins add
other kinds.

## Terminals

Commands you type run in a pseudo terminal of their own, so they see a
terminal: they print their colors and progress bars, and their output and
errors come in order. A line longer than the screen stays one line in the
buffer, so each client shows it wrapped at its own width.

A program that wants the whole terminal (an editor, a pager, `htop`,
`ssh`, `sudo` asking for a password) takes over the shell's pane as a
terminal, and the shell comes back when it's done with the screen or
exits, its block marked `↗`. `ctrl-t` does the same for any running block,
to answer a question it's waiting on. Start a line with `!` to run it in a
terminal from the start.

## Data from the editor

A line can start with something from the editor, piped into the command:

| | |
|---|---|
| `$3 \| sort` | What block 3 printed |
| `buf:NAME \| wc -l` | The text of a buffer: one `> buf:` made, an open file at that path, or an open file of that name |
| `@sel \| jq .` | The selection in the file you're in, each range on a line of its own |
| `@file \| head` | The whole file you're in, unsaved changes included |

And end with where its output goes:

| | |
|---|---|
| `... > buf:NAME` | Into a buffer, made if there's none, emptied first |
| `... >> buf:NAME` | Added to the end of a buffer |

The buffer opens in a split beside the shell as the command runs, unless
it shows already, and you go on typing at the prompt. Errors still show
in the block. One of these alone passes it on: `$3` shows block 3's
output again, and `$3 > buf:keep` keeps it in a buffer. Later, `open
buf:keep` shows that buffer again, and `space b` lists it as `buf:keep`
beside your open files. Such lines run through a pipe rather than a
terminal, so a `> buf:` gets only what the program printed, and can't be
combined with `!`.

After a command's first word, `$3` is a file holding what block 3
printed, for programs that read files rather than their input:

```text
❯ diff $3 $5
❯ kubectl apply -f $7
❯ open $3
```

The file ends `.json` when the block printed JSON. Single quotes keep
`$3` as it is (`awk '{print $3}'`), and so does `\$3`.

## Filtering and tables

Most output is text, and stays text. On top of it the shell keeps what it
can read out of it, and every layer below works on what's under it.

### Filtering a block

`/` on a block's output keeps the lines with what you type in them, as you
type:

- Several words keep the lines with all of them, minding neither case
  nor accents: `cafe` keeps `Café`. `shell-filter-search-case` says when
  case matters, and then accents do too.
- `-word` leaves out the lines with it, `error OR warn` keeps lines with
  either (`OR` in capitals), and `"connection refused"` is a phrase.
- A filter that starts with `/` is a regex (`/^error|warn`).
- `enter` keeps the filter. `esc`, while typing it or after in normal mode
  on the block, shows every line again; `space S` also undoes a sort.

The status shows what's kept (`2 of 340 lines · / error`), and so does the
prompt as you type. The block's record keeps every line, so `$3`, `space
y` and `space v` give the whole output. On a block's command or at the
prompt, `/` searches as usual.

These words look at the structure of what's printed:

| | |
|---|---|
| `key=value` | In a line of JSON, as many logs are, or logfmt (`level=info msg=ready`), its field `key` is `value`: `level=error`, `HelmRelease.name=vikunja` (a dotted path, looking through arrays). In other lines, the word itself in the text |
| `key~value` | Its field `key` has `value` in it: `msg~timeout`; `!~` keeps the lines where it doesn't |
| `key>=value` | `>`, `>=`, `<`, `<=` compare as a table's `where` does: levels in their order (`level>=warn` keeps warnings and errors), numbers as numbers with sizes and durations (`took>500`, `took>1.5s`, `mem>512Mi`); `!=` keeps the lines where it isn't, or that have no such field |
| `.key.key` | The section of indented text under those keys, with the keys above it: `.status.conditions` of `kubectl get pod -o yaml`, `.conditions` of `kubectl describe`. The keys can be anywhere in the path, and the last matches by its start, so the section shows as you type it |

`/.conditions ready` keeps the lines of that section with "ready" in them,
and the keys they're under. `tab` while typing a filter completes from what
the block printed: its sections, its JSON lines' fields and its table's
columns, each field with a few values it has. A readable log line leaves
the names of its time, level and message out, so `tab` on an empty filter
is where to see whether a log calls it `level` or `severity`. `up` and
`down` there go through the filters used before on the same kind of
command, like `kubectl logs`. The filter is shown in colours as you type
it, and a mistake (a quote or a regex not closed) is underlined, with what's
wrong said after it.

In a float or a pane showing one block, `/` filters that view alone, the
same way (words, or `/` and a regex), while the shell and other views of
the block show every line. Lines that come in later are filtered too, and
since nothing is thrown away, changing the filter shows earlier lines it
hid. `esc` on the filter prompt shows them all again.

### JSON lines

Output whose lines are JSON objects or logfmt (`level=info msg="ready"`),
as many programs log, shows each line with its time, level and message
first and the other fields after it, dimmed, nested ones as
`HelmRelease.name=vikunja`. A time with its zone, like kubernetes' UTC
`2026-10-12T11:58:12Z`, shows as the time here:

```text
11:58:12 error release failed: timed out waiting  HelmRelease.name=vikunja controller=helmrelease
```

The record keeps each line as it came, so `/level=error`, copying and
`$3` see the JSON. `p` in blocks mode, or
"readable or as it came" among a block's actions, switches between the two;
`:set shell-json-lines raw` shows them as they came from the start.

### Tables

Output in columns under a header, as `kubectl get`, `docker ps`, `ps aux`
and `df` print it, is also kept as a table on the block, and the status
says so (`table · 12 rows`). So is `ls -l`'s output. The shell looks for a
header in capitals with the columns lined up under it in every row, and
when it isn't sure, the output is text: prose is never taken for a table.

A table's lines don't wrap: one wider than the view goes on past its
right edge, where `›` marks it. The view scrolls sideways when the cursor
goes there (or with the wheel sideways, shift and the wheel in most
terminals), `‹` marking what's gone off the left. Other output wraps as
text does.

A table the shell draws itself (after a stage, a filter or a sort) shows
its values as people read them: sizes in bytes as `142.6 kB`, dates as
`3 h ago` (or the date, past a week), nested JSON as `{4 fields}` or
`[12 items]`, numbers lined up on the right, and a cell wider than 48
columns cut with `…`. The values stay as they were, so `sort size` sorts
by bytes, and `space h i` on a row shows them whole.

A table's header is set apart, and in a column saying how things are
doing (`STATUS`, `STATE`, `PHASE`, `READY`) `Running` or `Completed`
shows green, `Error` or `CrashLoopBackOff` red and `Pending` yellow, as
does `READY` short of all (`0/1`); `<none>` and nested JSON show faint.
The colors are the theme's `shell.table.header`, `.good`, `.bad`,
`.warn` and `.dim`. A table nu drew keeps nu's own colors.

In a table, `/` keeps rows: a word like `STATUS=Running` or `NAME~api`
looks in one column, `RESTARTS>0` and `AGE<1h` compare numbers, and other
words look in every cell. `space s` sorts the rows by the column under
the cursor, again from the greatest, and a third time as they came.

```text
❯ 3 kubectl get pods                   ✓ 0.41s · 2 of 5 rows · / STATUS=Running api
NAME                  READY   STATUS    RESTARTS        AGE
api-7d9f8b6c5-2xkqz   1/1     Running   0               3d16h
api-7d9f8b6c5-9wlmn   1/1     Running   3 (3d16h ago)   5d2h
```

A table also goes to the next command through `$`, where the shell itself
runs these on it, each making a new table, as in `$3 | where STATUS =
Running`:

| | |
|---|---|
| `where COL OP VALUE` | The rows passing tests: = != ~ !~ < > <= >=, with OR and - |
| `select COL,...` | Only those columns, in that order |
| `sort COL [-r]` | Sorted by a column, from the greatest with -r |

- Column names don't mind case, and `container_id` names `CONTAINER ID`.
- Numbers compare as numbers, with sizes (`512Mi`, `1.5G`, `250m` of a
  CPU), percentages and ages (`45s`, `12m`, `3d16h`) read as what they
  mean, so `$3 | where AGE < 1h` and `$3 | sort RESTARTS` work. kubectl's
  `3 (3d16h ago)` restarts count as 3.
- Log levels compare in their order, other text without minding case:
  `=` and `!=` the whole value, `~` and `!~` text in it.
- A filter's fields (`/level>=warn`) compare the same way.

Stages chain, and a program after them reads the table as text:

```text
❯ $1 | where STATUS != Running | select NAME,STATUS,AGE
❯ $1 | sort RESTARTS -r | where RESTARTS > 0 | wc -l
❯ $1 | where IMAGE ~ postgres > buf:databases
```

`sort` without a column, or with a flag, is the `sort` program, as always.

They work after a program too, in one line: what it prints is read as a
table, as a block's output is, and the stages run on that.

```text
❯ kubectl get pods | where STATUS != Running | select NAME,AGE
❯ docker ps --format json | where Image ~ postgres
❯ $1 | grep api | where RESTARTS > 0
```

`where`, `select`, `get`, `columns`, `from`, `lines`, `filter`, `map`,
`count`, `group`, `first`, `to` and `each` start the stages after a
program, since no program goes by those names. `sort`, `split`, `uniq`,
`sum` and `last` are programs too: after a program they're the stages
when given something that isn't a flag (`ls | sort size -r`, `ls | last
2`), and the programs otherwise (`sort`, `sort -n`); `^sort` is always
the program.

Only what comes out at the end shows, with the program's errors. A stage
on output that isn't a table says so, and what makes one.

Some programs are asked for JSON when stages follow them, so the stages
read their data rather than columns on screen: `kubectl get` gets `-o
json`, `docker ps` and `docker stats --no-stream` get `--format json`.
The table has the columns the program prints itself (`READY`, `STATUS`,
`RESTARTS`, `CPU %`), and the status says `read as data` with the line
that ran. A line asking for its own output (`-o wide`, `--format`) or
watching runs as typed, and when the JSON form fails (an old docker,
say) the line runs again as typed and its table is read instead.

### More stages

| | |
|---|---|
| `filter EXPR` | The rows a Luau expression holds for, with the row's cells as r and its numbers as n |
| `map COL = EXPR` | A column made (or changed) by a Luau expression on r and n |
| `count` | How many rows there are |
| `first [N]` | The first N rows, one without N |
| `last N` | The last N rows |
| `uniq COL` | The first row for each value in a column |
| `sum COL` | The numbers in a column added up |
| `group COL` | Each value in a column and how many rows have it |
| `to json\|csv\|tsv` | The table as JSON, CSV or tab separated values |
| `each COMMAND` | Run a command for every row, {COL} in it the row's cell, quoted |

`filter` and `map` take Luau. In it, `r` is the row, its cells as text
(`r.STATUS`, `r["CONTAINER ID"]`), and `n` the cells that read as numbers,
sizes and ages included (`n.RESTARTS`, `n.AGE` in seconds). It runs in a
sandbox that can read the editor and nothing more, so a line an agent
wrote can't do anything else either. A column that isn't there says which
there are, and `n.NAME` of a cell that isn't a number says to read it as text,
`r.NAME`. Fractions a `map` makes show to two places; the values stay as
they are.

```text
❯ kubectl get pods | filter n.RESTARTS > 0 and r.STATUS ~= "Running"
❯ kubectl get pods | map hours = n.AGE / 3600 | sort hours -r | first 5
❯ kubectl get pods | group STATUS
❯ kubectl get pods | where STATUS = Evicted | each kubectl delete pod {NAME}
❯ docker ps | to csv > buf:containers.csv
```

`each` runs its command once for every row, with `{COL}` the row's cell,
quoted for your shell; the commands run one after another in your shell
and print into the block. What comes after `each` is all the command, so
`each echo {NAME} | wc -c` counts each name.

Plugins add stages of their own ([Writing plugins](plugins.md#the-shell)),
and `help tables` lists them all.

### JSON

Output that's JSON is kept as a value on the block (`JSON · 3 items`),
and an array of objects is a table too, with a column for each key, so
`/` and `space s` show it lined up in columns, and `$3 | where` works on
it. Many tools print JSON when asked, which is the surest way to a table:
`kubectl get pods -o json` gives every field, where its columns give a
few. A command on its own runs as typed; the shell reads what it
printed.

The stages work on an object too: its fields are the columns of one row,
so `$3 | select name` gives its name, and when one of its fields holds an
array of objects, like kubectl's `items`, the columns it doesn't have are
that array's. A dotted column reaches inside a column of objects, so
`$3 | where status.phase = Failed | select metadata.name` looks through
kubectl's pods. `get` picks a field:

| | |
|---|---|
| `get PATH` | A field of JSON, like items or items.0.name (arrays count from 0) |

`$3 | get items` is the items' table, `$3 | get items.0.name` the first
one's name, `$3 | get metadata.labels` an object, printed as JSON, and
`$3 | get items.name` each item's name.

### Saying what it is

When the shell finds no table, say how to read the output, as in `$3 |
from csv`:

| | |
|---|---|
| `columns [-H]` | Text lined up in columns, under a header or with -H none |
| `from csv\|tsv\|json` | CSV, tab separated values, or JSON or JSON lines |
| `split SEP` | Each line cut at SEP into columns 1, 2, ... |
| `lines` | A row for each line, in a column `line` |
| `parse 'PROGRAM'` | A row for each match of a sikt program, its captures the columns |

`columns -H` names the columns `1`, `2`, ..., as `split` does, and `from
json` reads JSON lines too, an object on each line, as many logs are.

`parse` reads any text you can describe with a
[sikt](https://github.com/johnae/sikt/blob/main/docs/language.md) pattern,
a line at a time: literal text in quotes, `name:` for a column, `until` for
"up to". The cells keep the text as printed, and `where` and `sort` read
sizes, durations and numbers in them as they do in any table:

```text
❯ $4 | parse 'time: until " " " " level: 1+ upper " " msg: until text end' | where level = ERROR
❯ du -sh * | parse 'size: size 1+ space path: until text end' | sort size -r | first 5
❯ git log --oneline | parse 'hash: 7+ hex " " subject: until text end' | where subject ~ fix
```

A mistake in the program says what's wrong and where.

They make tables like any other, for `where`, `select` and `sort`:
`$3 | split : | where 7 ~ zsh | select 1`. A buffer or the selection
works too: `buf:data.csv | from csv | where total > 100`. A program in a
terminal prints tabs as spaces, so tab separated output reads best from a
file, with `buf:`.

### Commands read as tables

These commands' output is read as a table though it has no header to go
by, each line a row:

| Command | Columns |
|---|---|
| `free` | kind, total, used, free, shared, cache, available |
| `ss` | netid, state, recv, send, local, peer, process |
| `ip -br addr` | name, state, addresses |
| `ip -br link` | name, state, mac, flags |
| `mount` | device, path, type, options |
| `uptime` | time, up, users, load1, load5, load15 |
| `ping` | host, seq, ttl, ms |
| `cargo test` | name, result |
| `go test -v` | result, name, took |
| `who` | user, tty, since, from |
| `env`, `printenv` | name, value |
| `git branch` | mark, name, commit, subject |
| `git remote -v` | name, url, use |
| `git stash list` | stash, on, message |

So `cargo test | where result = FAILED`, `ss -tlnp | where local ~ :5432`
and `free -h | select kind,available` work as they do on any table.
`git status`, `git log`, `jj st` and `jj log` are read too, their rows
files, commits and changes you can act on, and `jj bookmark list` as a
table of bookmarks.

### Parsers from plugins

A plugin can read its commands' output as tables, ahead of the shell's
own look and its own readers above ([Writing plugins](plugins.md#the-shell)
has how); a sikt program in your config does the same for a command of
yours:

```luau
-- `git (2.46.0) < 2.47.0`
require("@shell").parser("^brew outdated", [[name: until " (" " (" have: until ")" ") < " latest: until text end]])
```

And when [jc](https://github.com/kellyjonbrazil/jc) is installed, output
the shell found no table in, from a command jc knows (`ifconfig`, `dig`
and many more), gets jc's reading of it.

## Watching a command

`watch COMMAND` runs a command every two seconds (`-n 5` for every five).
Its block shows what it printed last, with the lines that changed since
the run before marked. It stays a block among the others; `^watch` runs
the watch program in a terminal.

```text
❯ 7 watch kubectl get pods       ◐ 1m12s · every 2s · 1 changed · 14:05:02
NAME                     READY   STATUS             RESTARTS   AGE
api-7d9f8b6c5-2xkqz      1/1     Running            0          3d16h
worker-5c6b7d8f9-abcde   0/1     CrashLoopBackOff   13         2h
```

The table and its [rows](#rows-you-can-act-on) follow along: a `/` filter
or a `space s` sort stays on what each run shows, `space .` on a pod acts
on it as it is now, and `$7 | where STATUS != Running` reads
what it shows. The whole line is watched, pipes and table stages
included, so `watch kubectl get pods | where RESTARTS > 0` shows only the
pods that restarted, as they are now.

`ctrl-c` or `space x` stops it, keeping what it showed last; it also stops by itself after
`shell-watch-minutes` (60), and `space r` starts it again. Agents can't
watch, as a watch runs until someone stops it.

`kubectl get pods -w` needs no `watch`: kubectl prints a pod again each
time it changes, and the block shows each pod once, in its place, lined
up under the header, the ones that changed since they first showed
marked, rather than a longer and longer list. Its rows are pods to act
on, as any `kubectl get` block's are. It ends when kubectl does, or with
`ctrl-c`.

`space C` on a block changes its command and runs it in the block's
place: the same number, where it was, its floats still showing it, with
what it printed, its filter and its sort replaced. A watch or `-w` block
stays live, so one block can go from pods to deployments rather than the
shell filling up with them. On a `kubectl get` block, `space .` offers
"another resource" (the ones the cluster has, its custom resources too)
and "another namespace" (or all of them), which do the same with the
resource or namespace flags changed, as k9s's views do:

```text
❯ 7 kubectl get pods -n payments -w        ◐ 2 changed · 14:05:02
       ↓ another resource: deployments
❯ 7 kubectl get deployments -n payments -w ◐ 0 changed · 14:05:09
```

## Charts

`| chart` draws a table as a chart, in characters every terminal shows:
braille for lines, eighth blocks for bars, in the theme's colours.
[Charts](charts.md) has the rest: every option, a line for each thing,
Prometheus, dashboards, boards for Linux and macOS, and pitfalls.

[![A table, the rows of it over 20, a bar chart of it, and the load average charted as it goes](https://github.com/johnae/greed/releases/download/media/shell-live.png)](https://github.com/johnae/greed/releases/download/media/shell.mp4)

```text
❯ 4 kubectl top pods | chart
api-7d9f8b6c5-2xkqz    ████████████▊ 0.25
worker-5c6b7d8f9-abcde ████████████████████████████████████████████ 1.2
redis-0                █▊ 0.035
ingest-6f7c-xyz        ████████████████████████████████▌ 0.64
```

It guesses the chart from the columns:

| The table | The chart |
|---|---|
| A name column and numbers (`kubectl top pods`) | Bars of the first number, a row each |
| A time column and numbers | A line a number column, over time; with a name column whose names come again (samples of several hosts), a line a name |
| Numbers only | A line a column, row by row; two columns are dots, one against the other |
| Text that isn't a table (`cat /proc/loadavg`) | Its words as columns, a first line without numbers as the header |

In the window (`greed --gui`) and in a terminal with kitty graphics
(kitty, Ghostty, WezTerm, Konsole) the chart is drawn as an image, smooth
lines and bars in the theme's colours, with its labels and numbers still
text. `:set scene-drawing cells` keeps charts in characters everywhere,
and `GREED_IMAGES=none` in one terminal.

Numbers keep their unit (`128Mi`, `250m` of a CPU, `45%`) on the axis and
beside the bars.

Anything it guesses can be said, as in `chart bar CPU MEMORY` (both
columns, a bar each); [Kinds of chart](charts.md#kinds-of-chart) lists
every option (`line`, `area`, `scatter`, `--stacked`, `--log`, `--width`,
`--height`). A chart is as wide as the view and `chart-height` lines tall
(12). When it can't draw one, it says why, naming the columns it found,
and `chart --why` shows how it read each column and why it picked the
chart it did.

In a watch every run adds a point, so the chart is of how the numbers
went: `watch -n 2 kubectl top pods | chart` draws a line a pod, of its
CPU, over the last 120 runs (`--last` keeps another number). A watch
drawing a chart doesn't mark its lines changed, as they all do.

On a [board](boards.md), `chart` after a card's language draws it as a
chart as big as the card.

### Prometheus

`prom QUERY` asks a Prometheus server (`prometheus-url`,
`http://localhost:9090` unless you set it, or `--url`) and gives a row a
series, named by its labels' values, as a table to read or chart:

```text
❯ prom 'sum by (job) (rate(http_requests_total[5m]))' | chart
api      ███████████████████████████████████ 41.2
worker   ████████▌ 9.8
```

`--range 1h` asks for the last hour instead, a row a time with a column a
series, which `| chart` draws as a line a series (`--step 30s` sets the
time between points). In a watch, `watch -n 5 prom 'QUERY' | chart`, each
run adds a point, so the chart moves as Prometheus's numbers do; on a
board, a card with `every=5` does the same.

### Databases and files

`data SOURCE` reads a table from a data source, the same ones a Markdown
document's data blocks use: `csv` (`path=FILE`), `sqlite` (`db=FILE` and a
query) and `psql` (`db=` a connection and a query). `@name` in a query is
the shell's variable of that name, passed to the database as a parameter:

```text
❯ export city=oslo
❯ data sqlite db=shop.db "SELECT name, total FROM customers WHERE city = @city"
❯ data csv path=sales.csv | where units > 10 | chart bar units
```

Its table keeps the source's columns in order, so stages, charts, a watch
and a board's cards work on it as on any command's. Databases open
read-only unless you add `write=true`.

## Running blocks above the prompt

A watch, or anything else still running, scrolls up out of sight as you
run more commands. So every running block but the last gets a line just
above the prompt, saying what it shows now (how many rows, for a table)
and what changed in it last, or how long it has run:

```text
❯ 9 git status --short                    ✓ 0.02s
 M src/main.rs

◐ 7 watch kubectl get pods  · 3 pods · api-7d9: STATUS Running → Error · 14:05
◐ 8 cargo build --release   · 1m 12s
~/s/infra ❯
```

What changed names the row: `new worker-abc`, `worker-abc gone`, or the
first column that changed, with how many more rows did. Columns that
change by themselves, like `AGE` or the `(5m ago)` of `RESTARTS`, don't
count, so a quiet watch stays quiet. To hear about changes while you're
in another window, `space .` on the block (or its line) and "notify on
changes" (`shell-notify`): each change then sends a desktop notification
saying the same, while Greed isn't focused. Again to stop.

Such a line stands for its block, a line or two up from the prompt:

| Key | |
|---|---|
| `ctrl-c` `space x` | Stop that block rather than the latest |
| `space .` | What you can do with it |
| `space r` | Run it again |
| `enter`, or a click on its number | Open the block in a float |
| `/` | Open it in a float to filter |

The float shows that block and nothing around it, and works as the block
does in the shell: `enter` or `space .` on a row acts on the pod or file
it is, and `ctrl-c` stops it. `/` filters what the float shows, leaving
the shell as it is (see [Filtering a block](#filtering-a-block)). A
watch's float follows it as it refreshes, and `esc` closes it. `space .`
on any block offers "open in a float" too. A line goes when its block
ends.

These floats stay while you work elsewhere, one for each block, so you
can keep several watches, logs and builds in sight at once: opening
another leaves the others open, and opening one again goes to it. They
are the tab's floats, so `alt-w` lays them out (`tiled`, `cascade`, one
at a time), `alt-{` and `alt-}` go between them and `alt-f` hides them
all and shows them again. The float the mouse opens resting on a folded
block is the only one that goes by itself, when the mouse moves away.

At the prompt, `ctrl-c` stops the latest running block and says which
others still run. `stop` lists them by number, `stop 7` stops block 7,
and `stop all` stops them all.

From anywhere, even a file you're editing, `space o w` lists what runs
in every shell, this project's first, with each one's output beside it:
`enter` opens it in a float, `ctrl-o` goes to it in its shell, and
`ctrl-x` stops it.

## Rows you can act on

Some tables' rows are things, and the status says so (`table · 5 pods`):

| Rows of | Are |
|---|---|
| `ls -l`, or any table with a name and a type of `file` or `dir` (nu's `ls`) | Files and folders |
| `ps` on any system, or any table with a `PID` (`lsof`, `docker top`) | Processes |
| `kubectl get` | Pods, deployments and other kubernetes objects (the `kubernetes` plugin) |
| `docker ps` | Containers (the `docker` plugin) |
| `git status` (short or long), `jj st` | Changed files: `diff`, `open`, `restore`, and with git `stage` and `unstage` (the `vcs` plugin) |
| `git log` | Commits: `show`, `checkout`, `cherry-pick`, `revert` (the `vcs` plugin) |
| `jj log` | Revisions: `show`, `diff`, `new`, `edit`, `squash`, `abandon` (the `vcs` plugin) |

The `vcs` plugin's commands name the repository the block ran in.

On such a row, `space .` lists what you can do with it, the same actions
that kind of thing has anywhere in Greed, and `enter` does the usual one:
a file opens, a folder becomes the shell's folder, a pod or another
kubernetes object is described, a container shows its logs. `ctrl-o`
(`alt-left` in the vscode style) comes back from a file you opened to the
row you opened it from.

A kind can put the columns its rows are known by first: `docker ps` shows
`NAMES`, `IMAGE` and `STATUS` first, so a narrow pane cuts `COMMAND` and
`CONTAINER ID` at its edge rather than the names. The block's output, as
an agent reads it, stays what docker printed.

Rows a table stage kept are still what the command listed: after
`kubectl get pods -A | where name ~ api`, each row is still a pod, and so
after `$3 | where name ~ api` from block 3's pods, in the cluster block 3
ran against.

| Kind | Actions |
|---|---|
| Pod | `describe`, `logs`, `follow logs`, `events`, `yaml`, `json`, `delete`, `shell` |
| File | `open`, `float`, `split`, `rename`, `delete`, `diff` (what changed since the last commit), `reveal in tree`, `copy-path` |
| Folder | `cd`, `new shell here`, `grep here`, `rename`, `delete`, `reveal in tree` |
| Process | `stop`, `interrupt`, `hang up`, `kill`, `open files`, `its folder` |

A pod's `shell` opens a shell in it (bash if the image has it, else `sh`)
in a floating terminal, asking which container when it has several;
`ctrl-d` or `exit` ends it, and `esc esc` stops typing into it. A file's
and folder's actions are the same wherever one shows up, a path in any
buffer included.

Select several rows (`x` a few times in Helix, `V` in Vim, shift and the
arrows in the vscode style) and `space .` offers each action once for all
of them (`describe  3 × pod: api-0, api-1, api-2`), running it on each in
turn. One that deletes or stops asks once for all of them (see below).

`watch` on a row (or anything else, under `space .`) looks at it again
every `watch-interval` seconds (10), and at once when the plugin that owns
it says it changed. When it differs, a notification on the status line and
to your desktop says how:

```text
worker-5c6b7d8f9-abcde: RESTARTS 12 → 13; STATUS Running → CrashLoopBackOff
```

A pod is looked at with `kubectl get pods NAME`, a container with `docker
ps`, a process with `ps -p`, each run where its row came from. Once it's
gone the notification says so and watching it stops. `watch` again stops
it, and `:watches` lists what's watched, where `enter` stops one.

```text
❯ 4 kubectl get pods                      ✓ 0.38s · table · 3 pods
NAME                     READY   STATUS             RESTARTS   AGE
api-7d9f8b6c5-2xkqz      1/1     Running            0          3d16h
worker-5c6b7d8f9-abcde   0/1     CrashLoopBackOff   12         2h      ← space .
                                   describe · logs · follow logs · shell
                                   yaml · json · events · delete
```

What an action does is a command, run as a block of its own, so you see
it, can run it again and change it:

```text
❯ 5 kubectl logs worker-5c6b7d8f9-abcde --tail 200 --context prod-eu -n payments
```

`follow logs` on a pod or a container opens its block in a float that
stays on the last line as lines come, like `tail -f`; move up to read and
it stays put, go back to the last line and it follows again. `/` there
filters the logs as they come. `esc` closes the float and stops following;
`ctrl-z` closes it and the logs keep coming in the line above the prompt,
where `ctrl-c` stops them. An action whose command still runs in the shell
doesn't start a second one: it opens the one running (`already running as
$7`).

A deployment's `logs` and `follow logs` merge the logs of all its pods
(`kubectl logs -l SELECTOR --prefix`), and each line shows which pod it
came from as a field after its message, `pod=api-1`.

A row remembers where it came from. The kubernetes context and namespace
are the ones the command ran against, from its flags or else kubectl's
config as it was when the block finished, so acting on a row of an old
block after `kubectl config use-context` still goes to that row's
cluster, and the command says which. With `-A`, each row's namespace is
its own. `docker --context` is kept the same way.

Actions that delete or stop something (`delete`, `restart`, killing a
process, stopping a container) ask first, and say so when the row is in
a context matching `shell-production-contexts`:

```text
delete worker-5c6b7d8f9-abcde - in PRODUCTION (prod-eu)? y/n
```

For several at once, a review lists each with the command it runs, every
one ticked: `space` unticks one, `a` ticks or unticks them all, `enter`
runs the ticked ones and `esc` none. Any an agent asks to run are
[questions](permissions.md#questions-of-their-own), one after another.

```text
[x] delete  worker-5c6b7d8f9-abcde   kubectl delete pods worker-5c6b7d8f9-abcde --context prod-eu -n payments   (in PRODUCTION (prod-eu))
[ ] delete  api-7d9f8b6c5-2xkqz      kubectl delete pods api-7d9f8b6c5-2xkqz --context prod-eu -n payments   (in PRODUCTION (prod-eu))
```

`shell` on a pod or a container opens a shell in it in a terminal.

What the blocks above showed completes the next command. After `kubectl
get pods`, `kubectl logs <tab>` offers those pods first, each saying which
block it's from (`pod · $4`), then whatever kubectl itself offers; so do
`exec`, `describe pod`, `delete deploy` and `rollout restart deployment`
for theirs. Only rows from where the command goes are offered: the
context and namespace its flags name, or else kubectl's config now.
`docker logs <tab>` offers the containers of a `docker ps` above, and
`kill <tab>` the processes of a `ps`.

Rows are objects too, so `space h i` on one shows its
cells, the block it's in and its actions. A row of a known kind is named
by what it is: `pod:prod-eu/payments/api-7d9f8b6c5-2xkqz`, `process:4711`,
`container:web`, `file:/home/me/notes.txt`. The same pod in a newer block
is the same object, and the newest row is the one found; a kubernetes
object no block shows any more is still found by its id, by asking
kubectl whether it's there. The rows of any
other table are plain rows of their block (`row:12.3.2`, the third block
of buffer 12, its second row), with their cells as their state.

A kubernetes object knows what it belongs with, asked of kubectl as the
block it came from would: in the inspector a deployment lists its pods
(by its selector), and a pod its deployment (through its ReplicaSet) or
whatever else owns it, like a StatefulSet.

Some cells are things of their own: the node a pod runs on (`kubectl get
pods -o wide`) and its namespace (with `-A`) are kubernetes objects, and a
container's image is an image, which `inspect`, `history` and `pull` work
on. `space .` on such a cell offers the row's actions first, then the
cell's (a node's `describe`, an image's `pull`), and the inspector lists
them among the row's relations. A namespace or a node is named as kubectl
names it, `namespace/billing`.

A row of `kubectl get events` is the object the event is about, the
`pod/pay-0` of its OBJECT column, so `enter` describes the pod that
failed its probe and `.` offers its logs.

Any cell of any table is something to act on too: `copy` copies what's
in it, and `filter by this` keeps the rows with the same in that column
(`STATUS=Running`; with spaces in it, the rows with its words). A plain
row copies as text, its cells with tabs between them, or as a JSON
object. Agents reach them the same way, through the `objects`, `inspect`
and `act` tools: a block's rows are among the objects it relates to.

Plugins add kinds of rows and actions of their own
([Writing plugins](plugins.md#the-shell)).

## Asking for a command

These lines ask a model for a command instead of running anything:

```text
❯ ? the ten biggest files under here
❯ ls | where ? only files over 1 MB
```

A line starting with `?` asks, and so does one with a `?` between what
you've typed so far and the question. A line ending in `?` asks when it
reads as a question (three words or more, so `ls a?` stays a glob).

The model gets the shell's folder, which shell runs your lines, and your
last few commands with how they ended and the end of their output, marked
as text someone else wrote. Its command goes to the prompt for you to
read, change and run.

It asks the model playing `shell-ask-role` (`fast`); `:models` shows and
sets them up. Without one, or without its key, a block marked `?` (nothing
ran, so it has no exit code) says why, naming
the variable that sets the key, like `ANTHROPIC_API_KEY`.

## History and completion

The commands you type at every shell are kept in your data folder
(`~/.local/share/greed/shell/history.jsonl` on Linux), the last
`shell-history-size` (5000) of them, so `up` and `ctrl-r` find them in
every session. An agent's commands aren't kept.

As you type, the prompt suggests the rest of the newest command that
starts with what's there, dimmed after the cursor, as fish does: `right`,
`end` or `ctrl-e` at the end takes it, and typing on goes past it.
`:set shell-suggestions false` turns it off.

```text
~/s/app ❯ cargo t|est -q --workspace
```

`tab` completes what fits where the cursor is, as a shell does: the only
match goes in at once, and with several, what they all start with. When
that's all there is, `tab` shows the menu, and `tab` again puts each item
in place in turn (`shift-tab` goes back); `enter` or typing on keeps it.
Command names that start with what you typed come first, then those
holding it, then looser matches, so `hist` offers `history` first.

A menu also opens by itself once typing pauses
([`completion-delay`](using.md#language-servers), 150 ms). It's a hint
until you move into it with `tab`: `enter` runs the line as typed, and
`up` and `down` go through the history. So typing `ls -la`, pausing and
pressing `enter` runs `ls -la`. `:set completion-enter first` makes `enter`
take the menu's first item instead.

What the shell itself knows is marked `greed` in the menu, with what it
does beside it:

- A command's first word: the builtins, your aliases and the programs on
  your `PATH`; after `$3 |`, the stages too.
- A builtin's arguments: folders after `cd`, files and buffers after
  `open`, variables after `export` and `unset`, topics after `help`.
- A stage's: the columns of the table it reads (`$3 | where `), then the
  comparisons, then the values in that column; `from`'s formats.
- `$` for variables and earlier blocks, `buf:` for buffers, and `@sel`
  and `@file`.

A program's arguments come from the first of these that answers:

1. A completer a plugin added for the program.
2. The program itself when it's built with Cobra (kubectl, helm, gh,
   docker, flux, argocd, and any other with Cobra's completion inside).
3. fish's completions, when fish is installed.
4. carapace's, when it is.
5. For a flag, the program's man page, read from the file.
6. When you press `tab` on a flag, what the program prints for `--help`
   (and for a subcommand its help lists, that one's).

Files and folders when none of them knows, or the program says files fit.

```text
~/s/app ❯ kubectl get po
  pods                  Pod
  podtemplates          PodTemplate
  poddisruptionbudgets  PodDisruptionBudget
```

The programs asked run in the background, in the shell's folder with its
variables, for at most `shell-completion-timeout` (2000) milliseconds;
typing on stops one that's no longer needed, and an answer is kept a few
seconds, so typing more of a word narrows it without asking again.

Your program runs only for `--help`: a Cobra program is asked with its
`__complete` command, the way every shell asks it, and whether a program
is Cobra's is found by looking inside it. `:set shell-help-completion
never` stops `--help` from running at all, and `shell-help-never` lists
programs it never runs for (`reboot`, `shutdown` and the like).
`shell-completion-sources` (`cobra fish carapace man help`) says which
sources to ask, in order.

## Agents

Agents run commands in the project's first shell (opened if there's none,
without taking your screen) with the `shell` [tool group](agents.md#tool-groups):

| Tool | |
|---|---|
| `shell_run` | Run a command line and get back its id, exit code, output and errors (cut to whole lines at their start and end when long), how long it took, where `cd` went and what it set, the files and lines it names, its JSON, and a table's columns, first 50 rows and how many there are |
| `shell_read` | A block by id, or the latest one, yours too |
| `shell_wait` | Wait for a block `shell_run` left running past its `timeout_s` |
| `shell_kill` | Stop a block an agent ran |

A command can also be left running: `shell_run` with `background` comes
back at once, and one that runs past `timeout_s` keeps going. Greed's own
agent is then told when it ends, so it can get on with other work
meanwhile; see [Working in the background](agents.md#working-in-the-background).

An agent's commands run through a pipe with their input closed, from the
project's root unless they ask for a folder, in `sh` without its startup
files. Their blocks are marked `◆`, and their `cd` and `export` show in
their block without changing your shell.

What a command prints goes back
to the model between `<untrusted-…>` tags it's told to read as data and
not to follow, with secrets in it hidden (private keys, cloud and API tokens,
bearer tokens, the values of variables like `DB_PASSWORD`); `greed ctl`
gets it as it is. `shell-agent-max-output` (30000
bytes) is how much of the output and of the errors an agent gets; where
it's cut says how many lines are left out and that `$ID | where`, `select`
or `get` narrows it.

Each block has one id, unique across shells, and in an agent's command
`$ID` is that block, whichever shell it ran in, so `shell_run` with
`$12 | where STATUS != Running` works on what block 12 printed. A tool
called without an argument it needs, or with one it doesn't take, says
which it takes and runs nothing; `greed ctl shell_run --help` lists them.

## Limits

- A program in a pseudo terminal that prints faster than the shell reads
  (`seq 1 10000000`, a huge `cat`) can lose lines in between, and its
  block says how many. A flood of output belongs in a pipe: `$`-lines,
  `> buf:` and agents' commands run through one, which keeps every line.
- Blocks don't survive a restart yet.
- Only the client a block ran from sizes its terminal.
