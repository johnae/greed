# UI blocks

A UI block is a live interface written as a small Luau script: a form, a table or
a chart over your data, or a terminal-style tool you drive with keys over a
CLI like kubectl. An agent can put one in its answer, open one in a float,
or save one as a command and a key for you.
You can write them too, in a `.ui.luau` file or a ```` ```ui ```` fence in
Markdown.

It's experimental. Expect the element set to change.

Like this:

```ui
state({ region = "north" })
local orders = Data({ id = "orders", source = "sqlite", db = "shop.db", query = [[
  SELECT day, total FROM orders WHERE region = @region ORDER BY id
]] })
return {
  Heading("Orders"),
  Choice({ bind = "region", options = { "north", "south", "west" }, columns = 3 }),
  Row({
    Value({ label = "orders", of = #orders }),
    Value({ label = "total", of = sum(orders.total) }),
  }),
  Table({ of = orders }),
  Chart({ of = orders, kind = "bar", columns = "total" }),
}
```

Picking a region reads the table again with the new `@region`.

## Trying one

- `:ui-preview` opens the buffer as a block in a float, drawn again as you
  edit it.
- `:ui-save NAME [KEY]` saves the buffer as `ui/NAME.ui.luau` in your config
  folder. `:ui-NAME` opens it from then on, in any session, and `KEY` binds
  it under `space U`, so saved blocks keep out of the leader's own keys
  (`:ui-save orders o` makes it `space U o`). The file's first line keeps
  its settings, to change there: `-- ui block: title="Orders" key="o" where="pane"`.
- In Markdown, a ```` ```ui ```` fence is drawn under its fence, its text
  folded away. `enter` on its first line opens it live in a float, where
  the widgets work.
- In an agent's chat, a ```` ```ui ```` fence in the answer is live right
  there, and keeps what you picked while the answer goes on streaming in.

## The script

The script runs from the top for every drawing and returns a list of
elements. It's all of Luau (not Lua 5.1): `if a then b else c` expressions,
`+=`, `for _, row in orders do`, functions of your own, and text with
values in it in backticks, `` `{n} rows` ``. There's no `require` and no
`greed`: it works on values and gives elements. It shouldn't do slow work,
as it runs at each drawing.

An element is a function: `Name({ attribute = value, child, child })`.
Children are elements, text, or lists of them, and `nil` and `false` are left
out, so `state.open and Text("...")` shows only when it's open. One that
takes only text can be written `Heading("Orders")`, and with attributes
`Text("Orders", tone = "quiet")`.

`state` holds what the user picks: `state({ q = "", n = 0 })` gives first
values (what you pick stays, whatever the text says later), `state.q` reads
one, and `state.q = "x"` in an action sets it.

`Data` gives what it read: `for _, row in orders do` goes over the rows,
`orders[1].day` is a value, `#orders` how many rows, and `orders.total` a
column as a list. Until it's read it has no rows and `orders.loading` is
true. `sum(list)`, `avg(list)` and `round(n, digits)` work on them.

## Actions

`on =` on a `Button` (and on `Toggle`, `Field` and `Choice`, after they set
their value) is a function. It sets `state`, and can call:

- `refresh()` reads every `Data` again, `refresh("id")` one of them
- `close()` closes the float the block is in
- `ask("name", "label")` asks for `state.name` at the bottom of the screen,
  setting it as you type, so a filter narrows while you write it; esc
  puts back what it was. `ask("name", "label", choices)` picks from
  choices instead, written as `Choice` options, and takes what's typed
  when it matches none. It waits for the answer, and gives false after esc.
- `run("id")` runs the block's `Run` with that id, and `edit("id")` its
  `Edit` (below)
- `push("id")` shows the block's `Page` with that id over it, and `back()`
  goes back to what was under it, the cursor on the row it left from. esc and
  `q` go back too, unless the page binds them itself.
- `sort("name", "AGE")` sets `state.name` to `AGE`, or to `-AGE` when it
  already is, for a `Table`'s `sort = state.name`
- `mark()` marks the plain table row under the cursor, or unmarks it, and
  `unmark()` unmarks them all. A key's function gets `(row, rows)`: `rows`
  is the marked rows, or the row under the cursor when none are. `rows.NAME`
  lists their names, and a `run()` that runs clears the marks.
- `command("name", ...)` runs a Greed command, like one a plugin adds
  for the block, with the rest as its arguments. It asks first, once, as a
  `Run` does.

```ui
state({ n = 0 })
return {
  Button({ "Count", on = function() state.n += 1 end }),
  Value({ label = "pressed", of = state.n }),
}
```

How an action runs:

- Setting `state` takes effect at once, so a `run()`, `edit()` or `push()`
  after it sees the new value: `state.name = row.NAME; run("delete")` deletes
  that row's.
- A `Run`, `Edit` or `command()` reads its `@name`s when it runs. A `Data`
  or `Output` reads them at each drawing, and reads again when one changes.
- After the action, the block is drawn again.

A plain table's rows are things to act on, like a shell block's or a
file's: `space .` on one lists the block's keys that work on a row (their
function takes one) by their labels, and an agent can act on them the same
way. So the keys you write are the row's actions too.

A row a kind Greed knows reads is that thing too, as in the shell: a
`kubectl get pods` row is a pod, a `jj log` row a change, a `ps` row a
process, with their actions from whichever plugin knows them, ahead of
the block's own. Keep a command's own column names (`NAME`, `PID`) for
that; rows nothing reads are just rows.

## Elements

- `Column({ gap = 1, ... })`, `Row({ gap = 2, fit = true, ... })`,
  `Box({ title = "...", ... })`, `Gap()`, `Rule({ label = "..." })`: layout.
- `Heading("...")` (or with `level = 2`), `Text("...")` (Markdown;
  `tone = "quiet"` dims it; `language = "yaml"` shows it as that language
  instead, coloured), `Value({ of = ..., label = "..." })`,
  `Progress({ label = "...", done = 3, of = 10 })`.
- `Line({ "text", Span({ "more", tone = "good" }) })`: text and `Span`s side
  by side on one line. Each can have a `tone`: `quiet`, `dim`, `good`, `bad`,
  `warn`, `accent`, `key`, `strong` or `header`, or `style =` with a theme's
  own name for one.
- `Button({ "label", on = function() ... end })`,
  `Toggle({ bind = "name", label = "..." })`,
  `Field({ bind = "name", label = "..." })` (enter asks for the value),
  `Choice({ bind = "name", options = { "a", "b" }, columns = 2 })`. `bind`
  names the `state` it sets. Options are a list of texts, or of
  `{ value = "m", label = "medium", doc = "the usual" }`.
- `Tabs({ bind = "name", Tab({ label = "...", ... }), ... })`;
  `Steps({ bind = "name", Step({ label = "...", ... }), ... })`, where steps
  done can be gone back to and a step's own button goes on
  (`state.step = 2`).
- `Table({ of = orders, columns = "a,b", rows = 10, open = function(row) ... end })`:
  a table read by `Data`, or a list of records you made. `open` runs when a
  row is pressed. `filter = state.q` keeps the rows with `q` in a cell,
  whatever the case. `plain = true` draws it without borders, its columns
  spread over the width, a bar on the row the cursor's on, each row in the
  tone that `tone = function(row) ... end` gives, and `key = "ns,name"` naming
  rows by those columns so the cursor stays on one as the table's read again.
  `sort = state.s` orders it by the column named (`"AGE"`, or `"-AGE"` for
  the largest first): numbers, percentages and ages like `3d4h` by size,
  the rest by its letters. A plain table marks the column in its header.
- `Key({ bind = "d", label = "describe", on = function(row, rows) ... end })`: a
  key for the block while it has focus, `row` the plain table row under the
  cursor. One key each, like `d`, `ctrl-d`, `/` or `esc`. Call it before the
  `return`, or put it in a `Page` for that page only; inside an `if`, it's
  there only while the `if` holds. `hidden = true` leaves it out of `Keys`. A
  block's keys come ahead of every other binding, so `q` and the leader
  (`space`) are kept out of reach: `q` always closes the block or goes back
  from a page. Binding `:` works, but then the command line only opens once
  you've left the block, and it says so.
- `Keys({ columns = 3 })`: the block's keys and labels, `<d> describe`, ending
  with `<q> close` (or `<q> back` on a page).
- `Run({ id = "logs", where = "float", command = "...", confirm = "...", keep = true })`:
  a command for `run("logs")`, `@name`s in it as in `Data`; `where` is `float`,
  `pane` or `quiet`. It shows in a terminal, which closes when the command
  ends well unless it says `keep`; `quiet` runs it out of sight, says how it
  went and reads the block's data again. A list value
  (`state.names = rows.NAME`) is one word an item. It asks first: `y` runs it
  this time, `a` always from where the block came from. With `confirm =` it
  asks that question every time. Call it before the `return`.
- `Edit({ id = "yaml", of = "kubectl get pod @name -o yaml", language = "yaml", command = "kubectl apply -f -" })`:
  for `edit("yaml")`, what the `of` command prints opens in a float to
  edit, as `kubectl edit` does. `:w` (or `:q`) gives the edited text to
  `command`, and when that goes well, closes the float and reads the block's
  data again. When it fails, it says why and stays open to fix; `:cq`, or
  leaving it as it was, applies nothing. It asks before it runs, as a `Run`
  does.
- `Output({ id = "logs", command = "...", follow = true, wrap = true, filter = state.q, lines = 5000, language = "diff" })`:
  what a command prints, streaming in as it comes, errors marked, the last
  `lines` kept. `follow` keeps the cursor on its last line, `wrap` wraps
  long lines rather than cutting them, and `language` colours it as that
  language (`diff` for `jj diff --git`, `yaml`, `json`, ...). It asks before
  it runs, as `Data` does, stops when it's hidden or the block closes, and
  starts over when it shows again or its `@values` change. A grammar Greed
  downloads, like diff's, is fetched the first time a block uses it.
- `Page({ id = "logs", ... })`: what `push("logs")` shows in place of the
  block, as a terminal tool opens a pod's logs. The block's `Key`s, `Run`s and
  `Data` still work on a page (the page's own keys win), and anything at the
  top of the block that says `always = true`, like a header, stays drawn above
  it. Pages have ids of their own, so the `Output` on `Page({ id = "logs" })`
  can be `id = "logs"` too. Call it before the `return`.
- `Chart({ of = ..., kind = "bar", columns = "a,b", by = "..", over = "..", height = 10 })`:
  the chart the `chart` shell stage draws, of a table read by `Data` or a list
  of records you made; `kind` is `bar`, `line`, `area` or `scatter`.
- `Data({ id = "...", source = "...", ... })`: a table from a data source (below).

## Data and permissions

```ui
state({ ns = "default" })
local pods = Data({ id = "pods", every = "10s", command = "kubectl get pods -n @ns" })
return {
  Field({ bind = "ns", label = "Namespace" }),
  Table({ of = pods }),
}
```

`Data` reads a table from a data source: `csv` (`path =`),
`sqlite` (`db =`), `psql` (`db =`, else psql's own settings) and `command` (what
the command prints, read as the shell reads it: JSON, CSV, columns under a
header like `kubectl get pods` prints, or what a plugin knows a command
prints, so plain `jj log` and `git status` are tables too). Left out,
`source` is `sqlite` with a `db`, `csv` with a `path`, else `command`.
Its `query` or `command` is read as written; write it in `[[ ]]` so quotes and
backslashes need nothing.
`@name` puts a value from `state` in, as a bound parameter for SQL and
an environment variable for `command`, never pasted into the text: write
`@ns`, not `$ns`, which the shell reads as empty, and don't build the command
with backticks and `{state.ns}`, which would ask to be allowed again for each
value. Single quotes keep it out too, so hand it to awk as
`awk -v lvl=@level '$2 == lvl'`. A command's CSV needs a header line.
`every = "10s"` reads it again while the block shows.

Output that isn't JSON, CSV or columns reads as one column, `LINE`, a
line a row: with `local host = Data({ id = "host", command = "hostname" })`,
`host[1].LINE` is the name.

A command that prints plain lines needs no JSON: `columns = "ID,AGE,DESC"`
names its columns, a line a row, split at `sep` (`sep = "tab"`, `sep = "|"`)
or else at runs of spaces. The last column takes the rest of the line, so
put free text like a description last. Most CLIs can print tab-separated
fields, which is the easiest to read:

```ui
local log = Data({ id = "log", columns = "CHANGE,AUTHOR,DESCRIPTION", sep = "tab", command = [[jj log --no-graph -r 'ancestors(@, 20)' -T 'change_id.short() ++ "\t" ++ author.email() ++ "\t" ++ description.first_line() ++ "\n"']] })
return { Table({ of = log, plain = true, key = "CHANGE" }) }
```

The script never needs asking, and neither does a shell command that only
looks: `jj log`, `git status`, `kubectl get`, `docker ps`, `ls`, by the
same list of read-only commands the agent's shell commands are checked
against. A `sqlite` query doesn't ask either: the database opens
read-only, unless the block says `write = "true"`. Anything else that runs
a program (psql, a command that changes things) waits
with an `▶ Allow` button showing what it would run, and runs once you
press it. When a block has several of
those, including its `Run`s and `Edit`s, an `▶ Allow all` button at the
top lists them and lets them all run with one press. That's remembered for
that query and where the block came from (the agent, the saved block, the
file), with the same approvals Markdown's code blocks use; a changed query
asks again, a changed `@value` doesn't. When an agent saves a block with
`ui_save`, the question lists the commands you haven't allowed yet, and
your yes lets the saved block run them from then on.

A `Run`, an `Edit` and `command()` you haven't allowed yet ask at the
bottom of the screen the first time, and only a key you press answers
(`y`), never one a plugin or an agent feeds in. Like a `Data`'s query,
it's remembered for that command and where the block came from, so a
changed `@value` doesn't ask again. A `Run` that only looks doesn't ask.
With `confirm =`, it asks every time, for things like deleting.

## Recipes

Starting points to copy. Each is a whole block.

### A terminal tool over a CLI

Keys, a plain table, pages and `Run`s make a block that works like a terminal
tool: move with the usual keys, act on the row under the cursor (or the rows
you marked), sort, and esc back from its logs.

```ui
state({ ns = "default", q = "", name = "", names = "", sort = "" })
local pods = Data({ id = "pods", every = "5s", command = "kubectl get pods --namespace=@ns" })
local nslist = Data({ id = "nslist", command = "kubectl get namespaces" })
Key({ bind = "/", label = "filter", on = function() ask("q", "filter") end })
Key({ bind = "n", label = "namespace", on = function() ask("ns", "namespace", nslist.NAME) end })
Key({ bind = "l", label = "logs", on = function(row) state.name = row.NAME; push("logs") end })
Key({ bind = "e", label = "edit", on = function(row) state.name = row.NAME; edit("yaml") end })
Key({ bind = "m", label = "mark", on = function(row) mark() end })
Key({ bind = "ctrl-d", label = "delete", on = function(row, rows) state.names = rows.NAME; run("delete") end })
Key({ bind = "N", label = "by name", on = function() sort("sort", "NAME") end })
Run({ id = "delete", where = "quiet", confirm = `Delete {#state.names} pods?`, command = "kubectl delete pod --namespace=@ns @names" })
Edit({ id = "yaml", of = "kubectl get pod --namespace=@ns @name -o yaml", language = "yaml", command = "kubectl apply -f -" })
Page({ id = "logs",
  Output({ id = "logs", follow = true, command = "kubectl logs -f --tail=200 --namespace=@ns @name" }),
})
return {
  Keys({ columns = 2, always = true }),
  Box({ title = ` Pods({state.ns}) `,
    Table({ of = pods, plain = true, key = "NAME", filter = state.q, sort = state.sort,
      tone = function(row) return if row.STATUS == "Running" then "" else "warn" end }),
  }),
}
```

There are whole ones to look at, too (see [Examples](#examples)).

### A version control tool

Plain `jj log` reads as a table of changes, each one a change with the
version control actions too, its `AT` column `@` on the working copy's.
Plain `jj bookmark list` reads as `NAME`, `REMOTE` (a row for each
remote under its bookmark), `CHANGE`, `COMMIT`, `DESCRIPTION` and
`STATUS`. A page shows a change's diff, coloured:

```ui
state({ rev = "@" })
local log = Data({ id = "log", every = "5s", command = "jj log -r 'ancestors(@, 30)'" })
Key({ bind = "enter", label = "diff", on = function(row) state.rev = row.CHANGE; push("diff") end })
Key({ bind = "d", label = "describe", on = function(row) state.rev = row.CHANGE; edit("describe") end })
Key({ bind = "n", label = "new on it", on = function(row) state.rev = row.CHANGE; run("new") end })
Key({ bind = "a", label = "abandon", on = function(row) state.rev = row.CHANGE; run("abandon") end })
Edit({ id = "describe", of = "jj log -r @rev --no-graph -T description", command = "jj describe -r @rev --stdin" })
Run({ id = "new", where = "quiet", command = "jj new @rev" })
Run({ id = "abandon", where = "quiet", confirm = `Abandon {state.rev}?`, command = "jj abandon @rev" })
Page({ id = "diff", Output({ id = "diff", language = "diff", command = "jj diff --git -r @rev" }) })
return {
  Keys({ columns = 2 }),
  Table({ of = log, plain = true, key = "CHANGE", columns = "CHANGE,DESCRIPTION",
    tone = function(row) return if row.AT == "@" then "accent" else "" end }),
}
```

For git, `git log --oneline` reads as `SHA` and `SUBJECT` columns, and
`git show @rev` gives a commit's diff.

### A form that runs a command

```ui
state({ env = "staging", tag = "" })
Run({ id = "deploy", keep = true, confirm = `Deploy {state.tag} to {state.env}?`, command = "./deploy.sh @env @tag" })
return {
  Choice({ bind = "env", options = { "staging", "production" }, columns = 2 }),
  Field({ bind = "tag", label = "Tag" }),
  Button({ "Deploy", on = function() run("deploy") end }),
}
```

### Following a log

```ui
state({ q = "" })
Key({ bind = "/", label = "filter", on = function() ask("q", "filter") end })
return {
  Keys(),
  Output({ id = "log", follow = true, filter = state.q, command = "journalctl --user -f -n 200" }),
}
```

### A dashboard over a database

The block at the top of this page: a `Data` with SQL, `Value`s, a `Table`
and a `Chart`, read again when a `Choice` changes.

## Examples

Blocks are mostly for the thing you need right now, so ask an agent for one
that fits it: "show what our nightly jobs did this week, with the failed ones
first". These are whole ones to learn from or start with, in `docs/examples`
next to this page. Open one and `:ui-preview` runs it, `:ui-save NAME` keeps it.

- `disk.ui.luau`: what fills a folder. Rows and a chart worked out in the
  script from plain `du`, and going into a folder and back up.
- `prs.ui.luau`: a repository's pull requests over `gh`, with their diffs and
  checks on pages.
- `jj.ui.luau`: a change log you describe, squash and abandon from.
- `kube.ui.luau`: a bigger one, close to k9s. Several resources behind `:`,
  logs, yaml to edit, a header with the cluster's details, a shell in a pod.

## For agents

The `ui` tool group has `ui_guide` (this page), `ui_show` (open a block in
a float or a pane, wait a moment for its data, and hear what's wrong; to fix
the block it showed, an agent sends only the changes), `ui_problems`
(what's wrong with it as it runs, once you've pressed Allow), `ui_check` and
`ui_save` (asks you first, and saves the block shown last unless given
another). A ```` ```ui ```` fence in an answer shows live without
any tool.

A block is the quick way to anything you look at and act on: a tool over a
CLI, an API or a database, a dashboard, a form. A plugin is for changing
how the editor behaves, and for the piece a block is missing. The two
combine: a plugin can add a command, which a block's key runs with
`command("name")`, or a data source, which a block reads with
`Data({ source = "..." })`. So a GitHub client might be a block over `gh`, with
a small plugin only if it needs something `gh` can't print.
