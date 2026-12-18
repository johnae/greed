# Keys

Every key runs a command, and every binding can be changed from your
config. This page covers finding out what keys do, binding your own, and
how keymaps are organised.

## Finding out what a key does

| Keys | |
|---|---|
| `space h k` | Press a key and see the command it runs, its other keys and where it's defined |
| `space h c` | Pick a command and see what it does and which keys run it |
| `space h h` | Describe anything: commands, options, events, functions of the plugin API, plugins, modes, editing styles and the objects of the running editor, from one picker |
| `space h i` | Inspect what's under the cursor, or with nothing there the editor itself: an object's state, the objects it relates to (`enter` goes to one, `backspace` or `ctrl-o` comes back, `ctrl-i` goes forward again) and its actions (`enter` runs one) |
| `space h o` `space h e` `space h a` `space h p` `space h m` `space h s` | Describe an option (its value, default and who set it), an event (what handlers get, who listens), an API function, a plugin, a mode and its keys, or an editing style: its modes, the role each plays and its leader |
| `space ?` | Every command, with its keys; enter runs one |
| `f1` | The keys of the mode you're in and what each does, in the pane, tab and resize modes and in terminals too |
| `space h d` | Go to a page or heading of this manual, which comes with Greed (`:docs WORDS` goes straight to one) |
| `space h /` | Search this manual as you type |
| `space .` (`alt-.` in the vscode style) | What you can do with what's under the cursor: a file path, a link, a symbol, a problem, a change, a button, the selection; `alt-.` in a picker does the same for the current item |
| `space`, `g`, `]`, ... | After the first key of a sequence, a hint lists what can follow, naming the groups of keys that lead further (`require("@hints").leader_groups` names your own) |

Commands have names like `goto-end` or `select-line`, and `:` runs any of
them by name. Keys starting with `space` are the leader's: in the vscode style
they start with `ctrl-space` instead.

## Going back

`q` and `esc` go back in anything you read rather than edit: a picture, a
PDF, help, the file tree, a multibuffer, mail, chat. If the thing has steps
of its own they come first, so in mail `q` takes a thread back to the list,
and in a chat room it stops an answer you started. Then it goes where you
came from, same as `ctrl-o`, and a float with nowhere to go closes.

In text you edit, `q` and `esc` stay your style's (macros, normal mode),
and in a prompt or a picker only `esc` cancels, since `q` is something you
type. `ctrl-o` and `ctrl-i` go back and forward through where a pane has
been everywhere.

## Binding keys

Bindings go in `~/.config/greed/init.luau`. Commands like finding a file
or searching the project live in the leader, a layer every editing style
opens its own way (`space` in Helix and Vim, `ctrl-space` in the vscode
style). Bind there and the key works in whichever style you use:

```luau
local greed = require("@greed")

-- space q in Helix and Vim, ctrl-space q in the vscode style
greed.keymap.bind({ layer = "leader" }, {
	q = "quit",
	W = "save-all",
	["g p"] = "pick-changed-file",
})
```

Check a key is free first (`space h k`, or the hint after the leader): a
binding replaces every longer sequence that starts with the same keys, so
binding the leader's `w` alone would take away `space w v` and the other
window keys. `space h k` shows what a key hides, under the command it
runs.

Other keys belong to a role. Each style says which of its modes plays
each one:

| Role | For | Helix | Vim | vscode |
|---|---|---|---|---|
| `command` | Moving around and running commands | normal mode | normal mode | none |
| `typing` | What you type goes in | insert mode | insert mode | its one mode |
| `selecting` | Moving selects | select mode | visual mode | none |

Bind for a role and the key works in every style's mode for it,
including styles a plugin adds later; add `style` for one style only:

```luau
-- In every style's typing mode: insert mode in Helix and Vim, vscode's mode
greed.keymap.bind({ role = "typing" }, { ["ctrl-s"] = "save" })

-- In normal mode in every style that has one
greed.keymap.bind({ role = "command" }, { ["g P"] = "pick-changed-file" })

-- Only in Vim's normal mode
greed.keymap.bind({ style = "vim", role = "command" }, { ["g h"] = "line-start" })
```

For exact control, bind in a mode by its name:

```luau
greed.keymap.bind("helix", { ["g q"] = "quit-all" })
```

The mode names depend on your editing style: `helix`, `helix-insert` and
`helix-select` for Helix, `vim`, `vim-insert` and `vim-visual` for Vim,
and `vscode` for the vscode style. The status line shows them as NOR,
INS, VIS and so on (NORMAL with `statusline-mode` "full"); [Modes and
layers](#modes-and-layers) lists them all.

A binding maps a key, or a sequence of keys separated by spaces, to a
command name. When the same keys are bound in several places, the more
specific wins:

1. keys for the kind of buffer you're in, like the file tree's
2. keys for one style's role (`{ style = "vim", role = "command" }`)
3. the leader, for the keys that open it
4. the mode's own keys, like those its style binds
5. keys for a role in every style (`{ role = "command" }`)
6. keys for every mode (`{}`)

Within one place, a newer binding replaces an older one for the same
keys, so your config, loaded last, wins over the default plugins. To
change a key a style binds itself, bind it for that style's role or its
mode; a binding for every style's role stays behind it. Helix's `g p`, for
one, still goes to the previous buffer whatever you bind for
`{ role = "command" }`.

Roles decide where keys live, not what commands mean: Helix still
selects and then acts, and Vim's `d w` reads its motion straight from the
keyboard, so role and leader keys don't apply after an operator.

Key names:

- Letters, digits and symbols as themselves: `x`, `X`, `5`, `%`, `/`.
  Capitals are shifted letters.
- Named keys: `space`, `enter`, `esc`, `tab`, `backspace`, `delete`,
  `insert`, `up`, `down`, `left`, `right`, `home`, `end`, `pageup`,
  `pagedown`, and the function keys `f1`, `f2` and on.
- Modifiers in front, joined with `-`: `ctrl-s`, `alt-x`, `ctrl-shift-left`,
  `ctrl--` for ctrl and minus.

## Taking keys away

```luau
-- Hide some keys; whatever they did before comes back if the plugin that
-- unbound them is removed
greed.keymap.unbind("helix", { "U", "g w" })

-- Start a mode over: everything bound in it so far is hidden, and bindings
-- made afterwards apply as usual
greed.keymap.clear("helix")
```

## Panes, tabs and terminals

These follow [zellij](https://zellij.dev): `alt` keys that work
everywhere, in every editing style and while typing into a terminal, and
two modes where single keys act until `esc`.

| Keys | |
|---|---|
| `alt-h` `alt-j` `alt-k` `alt-l` (or `alt` and an arrow) | Move to the pane or panel (the file tree, an agent) on that side; from a pane at the left or right edge, on to the tab before or after, stopping at the first and last tab. A panel at the edge stays. In a zoomed tab, every pane shows again |
| `alt-n` | A terminal in a new pane, on the pane's longer side; while floating views are shown, a floating terminal |
| `alt-f` | Hide the tab's floating views or show them again, where they were (terminals keep running); with none, open a floating terminal |
| `alt-F` | This file in a new floating view (`:float-file PATH` for another) |
| `alt-w` | Lay the tab's floating views out with the next float layout: `free`, `one`, `tiled`, `cascade` |
| `alt-{` `alt-}` | Bring the floating view before or after to the front (in `one`, the one that shows) |
| `alt-W` | Pick a floating view from the dock: its number, or the arrows and `enter` |
| `alt-=` `alt--` | Give the pane more room, or less |
| `alt-<` `alt->`, `alt-1` to `alt-9` | The tab before or after (round the ends), or tab N. `alt-[` and `alt-]` too, in terminals with the kitty keyboard protocol: in others they start an escape code |
| `alt-space` | Arrange the tab with the next layout |
| `alt-m` | Swap the pane with the main one |
| `alt-p` | Pane mode: `h j k l` move, `tab` the next pane, `n` / `r` / `d` a terminal (anywhere, right, below), `v` / `s` this file again (right, below), `x` close, `f` zoom in on the pane, `g` label the panes and go to the one you type (`esc` leaves the mode), `w` (or `z`) hide or show the floats, `W` another floating terminal, `E` this file floating, `e` (or `F`) float the pane or panel (the tab's last pane shows another buffer instead) or put a float back, `b` move the pane to a new tab, `t` to a tab you pick, `P` into a panel, `T` tile the floats, `C` cascade them, `O` one at a time, `Y` pick a float layout, `{ }` the float before or after, `H J K L` make the pane bigger toward that side, `= -` resize, `R` the resize mode, `p` place a new pane (a frame shows where; `h j k l` move it, `enter` opens it, `t` a terminal, `esc` cancels), `space` next layout, `y` pick a layout, `m` swap with main, `o` rotate, `[ ]` main smaller or bigger, `f1` every key, `esc` done. Keys that open, hide or move something (`n`, `x`, `w`, `z`, `b`, `t`, `P`, `y`, `Y`, `p`) leave the mode |
| `alt-t` | Tab mode: `h l` (or `[ ]`) switch, `n` new, `t` new with a terminal, `x` close, `r` rename (these four leave the mode), `f1` every key, `esc` done |
| `alt-r` | Resize mode: `h j k l` make the pane, panel or floating view bigger toward that side, `H J K L` smaller from that side (at the screen's edge the other edge moves), arrows move a floating view, `= -` every way, `esc` done |

The window keys from Vim and Helix follow `ctrl-w` in normal mode, and
the leader's `w` in every style (`space w`, or `ctrl-space w`): `v` and `s`
split, `h j k l` move, `H J K L` swap the pane with its neighbour, `w` the
next pane, `q` close, `o` close the others, `t` a terminal, `z` zoom, `g`
label the panes, `f` and `F` open the file named under the cursor below or
to the right, `n s` and `n v` a new empty buffer below or to the right. In
the Vim style, `g t` and `g T` change tabs.

All of these are ordinary bindings to commands (`pane-left`,
`pane-terminal`, `tab-next`, ...), so they change like any other:

```luau
local greed = require("@greed")

-- alt-n is something else in my shell
greed.keymap.unbind({}, { "alt-n" })
greed.keymap.unbind("terminal", { "alt-n" })

-- Split with space | and space -
greed.keymap.bind({ layer = "leader" }, {
	["|"] = "pane-split-right",
	["-"] = "pane-split-down",
})

-- The pane mode on ctrl-p, in terminals too, as in zellij
greed.keymap.bind({}, { ["ctrl-p"] = "pane-mode" })
greed.keymap.bind("terminal", { ["ctrl-p"] = "pane-mode" })
```

The terminal's mode takes every key, so the `alt` keys are bound in the
`terminal` layer too; unbind a key there as well to let it through to the
program. `require("@panes").keys` holds the defaults, by layer.

In a terminal, keys go to the program except those bound in the
`terminal` layer: `ctrl-\` to stop typing into it (or `esc` twice
quickly; once goes to the program), `ctrl-space` to stop
and open the leader (so `ctrl-space f` finds a file), and the `alt` keys
above. Bind more there the same way:

```luau
-- ctrl-o finds a file without leaving the terminal first
greed.keymap.bind("terminal", { ["ctrl-o"] = "pick-file" })
```

## Modes and layers

Bindings live in layers. Most belong to a mode:

| Mode | Used by |
|---|---|
| `helix`, `helix-insert`, `helix-select` | The Helix style |
| `vscode` | The vscode style |
| `vim`, `vim-insert`, `vim-visual` (and `vim-visual-line`, `vim-visual-block`, `vim-replace`, `vim-multi`) | The Vim style |
| `terminal` | Typing into a terminal (takes every key) |
| `pane`, `tab`, `resize` | The pane, tab and resize modes |
| `view` | The sticky view mode (`Z` in the Helix style) |

The `leader` layer isn't a mode: each style's mode opens it with its own
keys (`space`, or `ctrl-space` in the vscode style), and what's bound in it works
after them. A style can open any layer this way with
`greed.keymap.enter(mode, keys, layer)`. Role layers aren't modes either:
each style's mode for a role uses `{ role = ... }` after its own keys and
`{ style = ..., role = ... }` ahead of them.

A layer can also be limited to one kind of buffer, so a key does
something different in the file tree or a picker than in a file. Bound
for the kind alone, a panel's keys work in every style and every mode,
ahead of the mode's own:

```luau
-- o opens the file under the cursor, but only in the file tree
greed.keymap.bind({ kind = "tree" }, { o = "tree-open" })

-- Only in Helix's mode, in the file tree
greed.keymap.bind({ mode = "helix", kind = "tree" }, { O = "tree-open" })

-- An empty layer applies in every mode
greed.keymap.bind({}, { ["ctrl-q"] = "quit" })
```

That's also how you change the keys of Greed's own panels: a picker's are
bound for the kind `picker`, the file tree's for `tree`, help's for `help`.
`space h k` in one shows where a key comes from, like `kind:picker ->
picker-next`. Say you'd rather move through pickers with `ctrl-j` and
`ctrl-k`, and drop `ctrl-n`:

```luau
greed.keymap.bind({ kind = "picker" }, {
	["ctrl-j"] = "picker-next",
	["ctrl-k"] = "picker-prev",
})
greed.keymap.unbind({ kind = "picker" }, { "ctrl-n" })
```

When a key is pressed, Greed looks first in the layers for the buffer's
kind: the style's role's, the mode's, the leader's, those of the layers
and modes it inherits, then the kind's for every mode. Then come the
style's role layer, the leader if the keys open it, the mode's own layer,
the layers and modes it inherits (the role's for every style), and the
layer for every mode. The first layer where the keys run a command, or
start a longer sequence, decides.

`greed.keymap.inherit` lets a mode use another mode's keys, all of them or
only those starting with some prefixes, and what that mode inherits in
turn. Helix's select mode uses it to keep normal mode's keys; see
[Editing styles](editing-styles.md#making-your-own).

## Binding your own commands

Any Luau function can become a command, and then a key:

```luau
local greed = require("@greed")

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

-- alt-u while typing, in every style
greed.keymap.bind({ role = "typing" }, { ["alt-u"] = "upcase-line" })
```

[Writing plugins](plugins.md) covers commands, and the rest of the API,
in more detail.
