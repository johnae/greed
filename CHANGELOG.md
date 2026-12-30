# Changelog

What changed in each release of Greed. The commits behind each line are in
the repository's history.

## 0.6.0 - 2026-12-30

### Highlights

- Your agents on your phone: `:web-pair` shows a code, you scan it, and you can follow, answer, start and stop agents on all your machines from anywhere. The phone needs no app, and what's sent is encrypted between it and your machine. It's off until you set `web-serve` and `web-anywhere`; [On your phone](https://greed.rs/docs/phone.html) has the rest.
- UI blocks: live interfaces written as small Luau scripts, like a table over `kubectl`, a form or a chart, in an agent's answer, a Markdown file, a float or a pane, and saved as a command and a key. Experimental, so expect the elements to change.
- A session is one project now. `:project` goes to the other project's session, and `:project-add` takes another folder into the one you're in, for search, the file picker and agents. Plugins using `greed.project` may need a change, see below.
- Agents ask less and more clearly: commands that only look at the project run unasked, a question shows the whole of what you'd allow, and what you were typing no longer answers one.
- Long files, long chats and the window are faster to open and to type in.

### Changed

- A session holds one project. `alt-o` in `space P` and `:project-close` are gone, and `:project` goes to the project's own session. Files from anywhere still open.
- For plugins: `greed.project.list`, `open`, `switch` and `close` are gone, and so are `buffer:project()` and `view:project()`. `greed.project.current` is still there, and `set_root` is new.
- Greed's own agent no longer asks before commands that only look at the project, like `ls`, `git log` and `rg`. `agent-ask-looks` has it ask again.
- Auto mode asks you where the decision model says no, rather than blocking it. `agent-auto-unsafe block` has the old way, for when you're away.
- Keys answer an agent's question only once you've paused for half a second (`answer-pause`).

### New

- web: a page for phones and browsers with your agents on every machine, the ones waiting for you first; you follow a chat, answer its questions, write to it and stop it, or start one in any project or folder
- web: paired phones reach the page from anywhere over iroh, with post-quantum key exchange, through Greed's own relay or n0's when that can't be reached
- web: photos and other files go with a message, images show in the chat, and code blocks have a Copy button
- web: slash commands, `/resume`, and picking the model, mode and effort from a list
- web: your todos, to tick, add and set reminders on, and the docs agents wrote for you
- web: in a wide window, your agents in a drawer beside the chat and a doc open on its other side
- ui: UI blocks, with `:ui-preview` to try one as you edit it and `:ui-save` to make it a command and a key
- core: `:project-add`, `:project-folders` and `:project-remove`, for other folders searched along with the project
- core: a click on a widget in a read-only view presses it; `core.ui` views can bind keys of their own, and tables sort and mark rows
- acp: one list has every agent, in every project and on every machine
- acp: `/clear` starts the session over and keeps the old one for `/resume`, which lists running sessions too
- acp: a command shows what it's for, and opens to the whole of it; what runs in the background stands out, and `alt-b` lists it
- acp: a file dropped on an agent's chat goes with your next message
- agent: docs an agent writes for you, shown as a card in the chat and read in the editor or on the phone, with images and videos
- agent: always allowing a command covers others like it and nothing more, and a yes to a UI block covers changing it in that session
- agent: queued messages can be taken back to change or delete
- agent: a long thought is closed in the same answer, its cap following the effort
- remote: a session followed in Matrix is followed again when it's taken up again
- data: what a command prints read as a table, a list or a column, with column names you can give
- vcs: `jj bookmark list` reads as a table, and `jj log` says which change is @
- languages: a diff grammar
- record: `wait-limit` and `if-shows` in recordings, and `wait-for` says how long it waited
- record: captions and shown keys sit under the editor, where they cover nothing
- luau: `greed.isolate` runs a script that sees only what you give it, and `greed.fs.write` can add to a file

### Fixed

- a rare crash at start on macOS 26
- agent: a memory, code to run, a plugin or a change an agent proposes is asked in its chat, and stopping the agent takes the question away
- agent: enter goes on with your message when a question comes, and a stray key never allows always
- agent: auto mode no longer runs lines that hide what they do
- agent: agents ask before setting what decides who may do what, and don't get at Greed's own keys or pairing codes
- agent: a link in a project doesn't take agents out of it, and a project's `AGENTS.md` takes in only the project's files
- agent: an edit that can't be made fails before it asks, one sent twice is made once, and `write_file` leaves a binary file alone
- agent: a stopped turn says who or what stopped it, and an agent that isn't signed in says how to
- agent: `kubectl`, `docker`, `awk`, `ps` and `sqlite3` commands that only look are recognised, and so is asking a program for `--help` or `--version`
- eval: sandboxed code doesn't open indexes or load grammars unasked
- models: token usage from OpenAI-like servers counts toward what a session spent, and Mistral Medium 3.5's context window is known
- notes: a notes folder that links out of the project isn't searched
- hoard: a search that ends after you've left the home no longer says a buffer was closed
- shell: `kubectl`, `gh` and others keep completing after an ask was stopped or took too long; they fell back to file names for the rest of the session
- render: characters that reorder text show as a �, and markup you can't edit stays hidden while typing
- markdown: a fence in a thought coming in doesn't turn the box into code
- hub: a session goes on reaching others after Greed was replaced on disk, and an error from another session reads as that session said it
- plugins: a loop that waits now and then is never stopped as runaway, and reloading a plugin runs the ones using it again
- core: lists that came from JSON are copied again, like todos, chat members and saved layouts
- gui: a space after prose is as wide as the next character sees it

### Faster

- markdown: a long file opens with what's in sight first, and typing in it reads only what's around the edit
- acp: long agent sessions redraw only what changed, and one taken up again shows in one go
- chat: a change in a room lays out only the messages it touches
- picker: the outline opens quickly in files with many functions
- gui: the window opens faster, the GPU starting while fonts are found
- hub: a very long line from a program no longer ties up the editor

## 0.5.0 - 2026-12-19

### Highlights

- A new look: `greed`, a warm theme of its own, with `greed-light` beside it; input boxes drawn as cards that stay at the bottom while the text above them scrolls; margins, pane headers, and a drawer on the left with your files, agents, mail and chat in one column. The icon is terracotta now.
- Agent sessions followed in Matrix rooms (`/remote`), to watch and answer an agent from your phone or any Matrix app, with images both ways and the session's commands as `!model opus`.
- Greed's own agent works in the background: timers, recurring checks, commands it leaves running and helpers, and it tells you what matters with `notify` while checks stay quiet.
- Chat has a Members panel beside a room (online first, with what's pinned), a colour for each author, reactions as chips, and presence dots for direct messages.
- Messages you send while an agent works reach it mid-turn, and runs of tool calls fold to one line in the transcript.

### New

- theme: `greed`, warm and dark, and `greed-light`; text in steps from bright to faint, a calmer tab line, rounded highlights in the window, the status line a shade deeper than the panels
- core: a drawer on the left with files and agents in one column, as the `drawer` option lists; its parts fit their lines, fold to their titles, and `/` filters the section you're in
- core: `pane-header`, a row over each pane with the fields it names; agents can show a file's proposals there, with accept and reject
- core: margins by buffer kind, kept clear of cards, and a hairline under the tabs and pane headers
- core: a buffer's last lines can stay at the bottom of its views, as an input card does, while the rest scrolls above them
- core: you can see where keys go: a frame around the focused pane, hollow cursors in the others, a light when focus moves
- gui: input boxes drawn as one card with rounded corners
- tabs: `bufferline`, the open files in the tab line while there's one tab, and `multiple` to show the row only once two files are open
- statusline: short mode names, and the tab only once there are several; unread mail and chat counts, off by default
- tree: changed files get their letter by the right edge
- chat: a Members panel beside a room, online first, with what's pinned; direct messages show presence with its dots
- chat: the rooms sidebar is the drawer's chat section, a jump line and account count over the rooms, a header over each room
- chat: each author gets a colour, reactions are chips with yours raised, and a room's box is the same card as the agent's
- chat: `chat-agents-send` names rooms where agents may send without asking; Matrix posts come with their event ids
- mail: the drawer lists your accounts with a dot for how each syncs, and saved searches; threads open beside the list, and a narrow list is a line a mail
- remote: agent sessions followed in Matrix rooms, named after their session and renamed both ways, with images both ways, typing and elapsed time while the agent works, and the session's commands from the room
- acp: Greed's agent works in the background with timers, checks, commands and helpers, shows what it left running, and tells you what matters with `notify`
- acp: messages sent while the agent works reach it mid-turn; runs of tool calls fold to one line
- acp: name a session with `/rename`, or let a model name it after what it's about
- acp: your own `AGENTS.md` for Greed's agents, with `@path` includes
- acp: sessions talked to, stopped and answered from elsewhere, and other plugins' slash commands
- acp: continue a Claude session in Claude Code in a terminal
- acp: `agent-opens-in` picks where a new agent shows, and another agent takes a pane's or panel's place as files do
- acp: `agent-heading none` hides the line under each turn; a cell of margin around the transcript
- agent: questions show the whole of what an agent asks to do; MCP clients that can ask their user get risky calls asked there
- agent: `open` takes where: here, a split, a new tab or a float
- agent: pasted images show as chips in the box; drawer rows get a mark for their state and progress
- shell: wrath projects' environments, like devenv's

### Fixed

- sessions: an idle session no longer keeps a core busy with several sessions running; they looked for the hub at every socket each time they built their status, and every look woke the others to draw again
- mail: undo moves back a mail whose move was already on its way to the server; before, it could stay moved
- control: a wrong token never sets the agent session; agent session keys can't be guessed, and nothing without a sender counts as you
- agent: `greed ctl` run by an agent asks like the agent would, and only a connection you approved answers risky calls in its own UI
- acp: closing a session stops what it left running, and sessions taken up again keep their background rows
- acp: wakes survive errors and stops, and a recurring check stops after a day unless told how many times
- acp: an agent's jj workspace starts where yours is, with jj 0.48 too
- acp: a turn the agent went on with by itself ends when it falls quiet, and one going on after its prompt was answered shows as working
- acp: Claude Code takes a session over only once it stopped here; a question from an agent's `greed mcp` stops waiting when it goes
- acp: images go to agents scaled down; helpers are named after their task
- acp: an agent in a service's session says the service, not its folder
- remote: queued messages never jam, `/remote` says why it can't follow, and long questions still say how to answer
- chat: each project has a Members panel of its own, and a room's header knows its room without the list open
- core: each client's pane header shows what's at its own cursor; panels fill their background and a long label is cut at their width
- core: text drawn plain is left out of the buffer's own parse
- gui: a line's background reaches its end after prose
- tree: opening it on another folder keeps its place in the drawer
- setup: the first-start page closed while its choices were being made no longer errors; before, a client leaving right after attaching left an error behind

### Faster

- markdown: a long page shows what's in sight first, and inline markup is looked for only on lines with its marker
- statusline: a file's indentation is counted once a version, not every frame
- hints: command docs are listed once, not on every key
- tree: saves close together ask for marks once

## 0.4.5 - 2026-12-11

### Highlights

- A session outlives whatever started it, like a remote connection that restarts, in a process session and a systemd scope of its own the way tmux does it.
- A change opens in place from its sign in the gutter, and `jj squash` works from a change; changes are objects to act on several at once.
- Agents can react to chat messages, and Mattermost reactions take any emoji.
- Session logs say why a session ended, and the last one is kept.

### New

- vcs: a change opens in place from its sign, and signs follow commits and staging done elsewhere
- vcs: `jj squash` from a change, and changes are objects, to act on several at once and pin for agents
- chat: agents react to messages, and Mattermost reactions take any emoji
- sessions: session logs say why a session ended, and the last one is kept

### Fixed

- sessions: a session outlives what started it, in a process session and a systemd scope of its own; before, restarting the service that started it (an ssh or remote shell daemon) took its terminals down with it
- sessions: a client let go sees its connection end, even when another program holds its side open; before, a bridge could hang after detaching
- shell: a nu line's exit code is its own, not one nu got from its environment
- panes: `w` in the pane mode leaves it when hiding floats too, as it does showing them
- languages: `:health`'s table fits its longest language name

## 0.4.4 - 2026-11-29

### Highlights

- A ```` ```terminal ```` block in a Markdown page is a live terminal under it: `enter` types its lines one at a time, then you type into it, and `⤓ keep` saves what it shows with the file.
- A block's output shows under it as it runs, and `run=terminal` or `space T` runs a block in a terminal instead.
- `↳ shell` on a block puts it at the project shell's prompt, to run from there.
- Over `greed ssh`, links open in the browser of the machine you're at, chat sign-ins too.
- `ctrl`-click (`cmd`-click in the window on a Mac) goes to a definition.
- A language server that dies or hangs while starting says so, and `:health` shows what it printed.

### New

- blocks: a ```` ```terminal ```` block is a terminal right under it in the page: `enter` types its next line, then you type into it; `⤓ keep` saves what it shows with the file, and `run=terminal terminal=NAME` types another block into it; `shell=fish` picks its shell, and `✕ close` takes away a stopped one
- blocks: `↳ shell` on a block's fence puts it at the project shell's prompt in a float, to run from there; a `python`, `node` or `ruby` block goes as a file the line runs
- blocks: `run=terminal` types a block into a terminal and runs it there, live, opening a floating terminal when there's none; `space T` in a Markdown code block sends the whole block
- blocks: a block's output shows under it as it comes, not only once it's done; `stream=false` or `:set blocks-stream false` turns that off, and a progress bar shows as it ended up
- ssh: links open on the machine you're at when you're attached over `greed ssh`, so a chat sign-in or a link in a terminal opens in your own browser
- mouse: `ctrl`-click goes to where the thing clicked is defined; in the window on a Mac `cmd`-click does, in terminals too

### Fixed

- links: a link Greed can't open, as on a server with no browser, shows in a float where `y` copies it; before, it was only in a status message cut off at the edge
- chat: signing in through the browser where no browser opens copies the link for you to open in yours, and Mattermost's prompt says to cancel its "open Mattermost" dialog and copy the address
- languages: a buffer that isn't a file, like an agent's transcript, shows no language server; it said `marksman starting` forever, as servers only start for files
- languages: a server that keeps dying as it starts says `failed` on the status line, one that hasn't answered in 30 seconds `not answering`, and `:health` shows the last lines each printed; before, both said `starting` forever
- vscode: `greed ls` and other commands plugins add no longer print the style's hint about where commands are when your config sets the style
- agents: `greed mcp` and `greed ctl` with several sessions open use the one whose project holds the folder they run in, so an agent started in a project reaches its editor; before, they gave up unless `GREED_SESSION` was set

## 0.4.3 - 2026-11-25

### Highlights

- On macOS the window stays and keeps drawing when you switch projects or sessions; before, it went blank or disappeared, over `greed ssh` too.
- A new window (alt-w) from a session on another machine opens on that machine.
- Going back to a buffer puts the cursor and scroll where you left them, however you switch (#33).
- More languages download their grammar: XML, ERB, EJS, CodeQL, Protobuf, Scheme, Jinja, QML and others. A language can borrow another's grammar, and the docs say how to add one Greed doesn't have.
- An agent's proposal is reviewed as one change, accepted or rejected as a whole.
- You choose what the top of an agent's message box shows (`agent-box`): the model by default, plus your own fields or text, each toggled with `:agent-box`. The model heads the agent's turns, and `agent-title` and `agent-pane-title` choose or drop the name above the transcript and on its panel.

### New

- agent: a shell block's `▶ run` and `↳ prompt` show the shell in a float, and what came of the command goes to the agent with your next message; `◆ agent runs it` asks the agent to run it
- agent: `/resume` in a transcript picks a saved session of the project and takes it up there, for Greed's own agent and Claude alike
- search: `ref:` finds what mentions a Jira ticket, a GitLab or GitHub issue or MR, a commit or a link, in notes, mail and chat; `space .` on one has `mentioned-elsewhere`
- watch: watchers, Greed's agent keeping an eye on chat rooms, mentions and DMs from your config: it escalates, drafts replies or answers where allowed, starting in quarantine
- models: evroc's Think models as a built-in provider, its key from `:secret-set evroc` or `EVROC_API_KEY`
- agent: choose what the line under the message box shows, with your own fields, and who the line ending the agent's turns names
- agent: a quieter transcript: your messages start with `›` on a shaded background, the agent's are plain and each turn ends with who answered and how long it took; the box is a shaded card with a line under it saying the model, what the agent does in a word (`running`, `editing`) and how full its context is, yellow then red; a tool call takes one line however long its command; the box sits at the bottom of the view from the first message
- syntax: a mark can colour its text as another language (`language = "bash"`), with the languages inside it, in any buffer; an agent's commands are coloured as shell, and its edits as the file's language
- chat: go to any room or person by name (`alt-g`, `space M g`; `alt-enter` opens it beside), write to someone new, join a Mattermost channel or a Matrix room on your server by name, and `:chat` opens the sidebar in every session
- chat: agents list, read and search your rooms with the `chat` tools, and send a message after asking you every time
- agent: a proposal is reviewed as one change, accepted or rejected as a whole
- languages: a language can use another's grammar, so Starlark is highlighted as Python
- languages: download grammars for XML, ERB, EJS, CodeQL, requirements and queries
- languages: download Protobuf, Scheme, Jinja, QML and other grammars Greed builds

### Fixed

- gui: colours look as in the terminal on compositors that offer a wide-colour surface first, like Umbriel; they came out washed out (#34)
- agent: a long line in the box keeps the box's bar down all its rows, so the box no longer looks broken where it wraps
- agent: the transcript can't be scrolled past its end, which left its box up in the middle of the pane
- agent: a resumed Claude session shows your messages as you wrote them, without the editor context Greed sent along, and where you stopped it as a note
- agent: a call the agent gives up on takes back what it proposed
- agent: a newer proposal for the same text replaces the one waiting there
- agent: Claude Code sees the chat tools after switching their group on; one tool's empty list of required arguments made it drop the whole group
- going back to a buffer puts the cursor and scroll where the view left them (#33)
- gui: switching sessions keeps the window on macOS, and new windows open on the session's machine
- ssh: copying your config from a Mac no longer makes tar on the other end warn
- ssh: waking from sleep reconnects at once, retries come every second at first, and the window keeps the last screen with `reconnecting…` meanwhile
- chat: rooms show by name in `space space`, not as chat-room
- chat: Mattermost webhook posts (alerts, CI) are searchable, with their attachments' text and the webhook's name
- chat: search finds an edited Matrix message by its newest text; fetching older messages could put the text from before the edit back
- picker: `space f` in a big project opens several times faster without holding up the editor, and lists every file; it stopped at 100,000 before
- markdown: a table wider than the view runs past its edge instead of each row wrapping apart, and in an agent's transcript a table no longer swallows the tool call after it
- chat: the sidebar shows an account's rooms as soon as it has signed in; after a restart it could wait minutes, until something changed in one of them
- statusline: the function the cursor is in is looked up once per edit or move, not for every frame; it was most of the status line's time, a few ms a key
- statusline: a piece is moved out of the frame only once it's slow three times in a row, and it says so in the debug log (`:debug plugin:statusline`); one slow moment, like a busy machine, kept putting a notice on the status line about pieces as quick as the tab's name
- render: drawing looks only at the marks in sight, line by line, and lays each line out once a frame; a terminal with colored scrollback took up to 0.7 s a frame, and a full screen program redrawing at 50 fps is drawn in half the time
- gui: the window draws again only the rows whose text changed, reusing the rest from the frame before, so a key's frame takes about a third of the time it did
- gui: rows that only moved, like those under a line you add, are drawn from the frame before too
- gui: spaces skip the glyph work, which most cells did for nothing, and finding a line shaped before copies nothing
- gui: `greed ssh --gui` says in the window what it's doing while it connects, like putting greed on the other machine and how many MB of it went; the window stayed shut until then, which looked stuck
- agents: the box you write in no longer leaves the transcript scrolled away once it shrinks again, as after deleting or sending a long message; with the cursor at the end, a view now fills the rows below it
- typing within a line draws color swatches again only on that line, and TODO comments look for fewer words; together they were most of what each key's edit cost plugins
- ssh: `greed ssh` compresses what goes over the connection with zstd, some 50 times less to send for typing and moving around; a session's machine with an older greed goes on uncompressed
- chat: on a machine where you haven't signed in to chat, searching and the agent's chat tools say so; they used to start an empty chat service and find nothing
- chat: a room left open in a session nobody is attached to stays unread and alerts, and Mattermost asks for your rooms at most every two seconds rather than on every post

### Documentation

- how to add a grammar Greed doesn't have

## 0.4.2 - 2026-11-06

### Highlights

- Several language servers in one buffer: eslint, Biome and Stylelint run beside a language's main server where a project sets them up, and their problems, completions and fixes show together (#32).
- Any Markdown file is a slide deck: `:slides` shows it a slide at a time with blocks running on the slide, and `:slides-presenter` adds the notes, the next slide and the time.
- Agents can read the web: `web_fetch` is always there, `web_search` can search the news, and `:research` hands a question to a helper that only has the web. After reading a page, auto mode watches where fetches go next.
- Terminals running bash, zsh or fish mark their commands and folder with nothing to set up, and what a program notifies goes to your desktop.
- Runnable blocks: `safe=true` marks one that may run unasked, `space m k` checks the safe ones, and a result that came out different shows what changed.
- rust-analyzer checks on save again (#31).

### New

- blocks: safe=true marks a block that may run unasked; others ask first, as an input or in run all
- blocks: a result that came out different shows what changed; space m k checks the safe blocks
- lsp: project symbols of one kind, :pick-workspace-symbol function, functions from rust-analyzer too
- terminal: what a program notifies goes to your desktop, and its progress shows by its name
- process: greed.process.env, one of the editor's own environment variables
- terminal: bash, zsh and fish mark their commands and folder with nothing to set up
- view: view:set_keys binds keys for one view, ahead of its buffer's
- view: view:hide_marks leaves some namespaces' marks out of one view
- client: a client's status line can be hidden, its row going to the text
- view: view:set_padding leaves room above and left of a view's text
- view: view:hide_cursor draws no cursor or selection in one view
- client: a client says whether it draws scaled text; kitty inside tmux or zellij doesn't
- slides: any Markdown file is a slide deck; :slides shows it a slide at a time, blocks running on the slide
- shell: > buf:NAME opens the buffer in a split beside the shell
- slides: a talk shows on every screen at once, and :slides-presenter adds the notes, the next slide and the time
- html: greed.html.read gives a page's main content as Markdown; agents' web_fetch uses it
- agent: web_fetch is always there, and answers a question from a page with the fast model
- acp: after reading from outside, auto mode watches where fetches go and what addresses carry
- acp: research hands a question to a helper with only the web, and :research does it for you
- agent: web_search can search the news, and web-sources puts sources you trust first
- lsp: a language can have servers that run beside its main one, each where its files say
- lsp: each server's diagnostics stay its own, so several show together
- lsp: plugins see a buffer's servers and can ask one by its id
- lsp: each feature goes to the servers that do it, as only and except allow
- lsp: servers beside a language's main one show by name in the status line, objects and :health
- lsp: servers that report diagnostics only when asked, as eslint's does, are asked
- languages: eslint, biome and stylelint run beside a language's main server where a project sets them up

### Fixed

- picker: a picker that asks as you type asks as it opens too, so the project's symbols show at once
- languages: a language's settings and start options reach its servers when set on their own
- mail: moving or undoing right after a move waits for the message's new UID instead of doing nothing
- gui: a float's box takes its colors from its border, not the cell the cursor is on
- cmdline: what tab or history filled in can be deleted again
- client: a hidden status line still shows a message, like a question waiting for a key
- terminal: esc esc leaves even when the editor was too busy to see the second in time
- shell: a > buf:NAME buffer goes by its name, and space b lists it
- slides: speaker notes go in a speaker block, as a notes block is a notes query
- gui: scaled text's background is as tall as the text, and the rows under it draw none of their own
- lsp: servers that ask hear when a file is saved, so rust-analyzer checks on save (#31)
- site: a demo recording stops its servers and removes its scratch folder even when it fails
- agent: less noise from the web: custom elements' tags go, search lines are capped
- lsp: a definition opens in a file no server has yet, and each server gets its own problems back to fix
- languages: eslint works with the server from vscode-langservers-extracted 4.10
- process: a program's output is read in whole characters, never cut inside one
- lsp: :lsp-restart finds each buffer's root again, so a .luaurc made since counts
- setup: the config's .luaurc is written right after setup saves it, and whenever the config changes
- languages: eslint gets the folder with its config as workspaceFolder, so paths in it resolve

### Documentation

- kubernetes: a pod's shell says it's kubectl exec, so typing exec finds it
- rust-analyzer takes its settings as init_options, and the docs say so
- site: the tour shows a Markdown file as slides, a block running on one, and the presenter's view
- plugins: a buffer's several language servers, in greed.lsp and core.lsp

## 0.4.1 - 2026-10-27

### Highlights

- A scroll margin: the view now keeps 5 lines in sight above and below the cursor as you move. Set `scroll-margin` to change it, or to 0 for how it was: `require("@greed").option.set("scroll-margin", 0)`.
- Pickers show an item's detail in a column of its own: the outline says function or type and its line, the command picker each command's keys and description.
- The current item's detail shows in full under its row, and the list scrolls to keep it in sight.
- Each heading level has a color of its own (#25).
- Rulers and indent guides past a line's end no longer move the cursor (#24).
- Chat names Matrix senders by their display name, and a new account keeps every room's older messages for search.

### New

- theme: each heading level in a color of its own, written and read
- scroll: a scroll margin keeps lines in sight around the cursor (scrolloff)
- picker: an item's detail lines up in a column of its own; the outline says function or type and the line
- picker: the current item's detail shows in full under it, and the list scrolls to keep both in sight
- pickers: numbers say what they are: the outline's line, a shell block's $3, when a machine was reached

### Fixed

- chat: Matrix messages go by their writer's name, members fetched as a room opens
- chat: a new account comes in ready, and every room's older messages are kept to search, rooms that come later too
- guides: rulers and guides past a line's end are overlays, so the cursor stays where it is

### Documentation

- chat: a video of chat, recorded on a Tuwunel of its own with made-up people and rooms
- keys: a panel's keys, a picker's say, are rebound for its kind
- site: the tour shows the outline and the command picker's descriptions

## 0.4.0 - 2026-10-25

### Highlights

- Chat (`greed chat`), still experimental: Matrix and Mattermost rooms with threads, reactions, files and pictures, encrypted Matrix rooms, search, and notifications for mentions and direct messages.
- Mail, chat and Hoard each run in a session of their own that does the syncing, and every other session shows them; nothing of them starts until you set it up.
- Search your notes, mail and chat at once, and so can your agent.
- Plugins from elsewhere: zenbones is the first on the new [Plugins to install](https://greed.rs/docs/plugins-to-install.html) page, a plugin's own docs show in `:docs`, `greed check` checks one from a shell or CI, and `plugin.toml` can say the oldest Greed it needs.
- Starting is faster: loading the plugins takes about 65 ms instead of 155, since compiled plugins are kept between starts.
- A theme can give a style any font family in the window, like comments in a handwritten one.
- Hover shows as Markdown with code in its colors, `space L` searches the buffer as you type, and there are rulers, case changes and the function you're in on the status line.
- Greed starts on Ubuntu's default umask again (#22), and mail no longer fails the odd archive or undo with "database is locked".

### New

- lsp: a language's servers get their settings and init options
- statusline: the function and type you're in, as a path
- core: change case to snake, camel, Pascal, kebab, title or sentence
- guides: rulers at the columns the rulers option names
- render: rounded floats in the terminal too, from the same rounded setting
- lsp: the diagnostic signs are a table to change, require("@lsp").signs
- plugin: greed.plugin.cleanup takes your own cleanup too, for what Greed doesn't know about
- events: plugins hear each message the status line shows
- marks: view:decorate, for marks one view draws and the others don't
- grep: space L searches this buffer as you type, listing the lines that match
- lsp: hover shows as Markdown, code in its colors and links to follow
- plugins: how long each plugin took to load, in :plugins
- theme: a style can name any font family for the window
- plugins: plugin.toml says the oldest Greed it works with
- plugins: greed check, a plugin's types, tests and warnings from the command line
- docs: a plugin's own docs folder shows in :docs beside the manual
- chat: the chat protocol and the JSON-RPC loop services answer it with
- chat: greed-matrix signs in with a password and restores the session
- chat: greed-mattermost signs in with a password
- chat: browser sign-in: Mattermost SSO by desktop token, Matrix SSO by loopback
- chat: both services sync, list rooms, keep live timelines and send
- chat: the chat plugin: sign in, rooms, a room's timeline and sending
- chat: messages read as Markdown, laid out with styles
- chat: threads, edits, deleting, reactions, read marks, typing and presence
- chat: files and pictures: shown, opened, and sent
- chat: links back from the browser, Matrix OAuth, calls and links to the service's own app
- chat: encrypted Matrix rooms: recovery key, setting up, verifying this device
- chat: notifications for mentions and direct messages
- chat: Mattermost slash commands, and buttons and menus in messages
- chat: search messages
- chat: link previews
- chat: joining rooms: by address, invites, the directory
- chat: polls, locations, and voice messages played
- hub: what asks to be told of needing you is told wherever you are, as chat alerts
- chat: Matrix spaces: their rooms listed under them, browsed and joined
- chat: a bar of your rooms over a room, as mail's searches; tabs drawn by core.ui
- chat: in the chat session the rooms are a sidebar, a room opens beside it
- sessions: a service runs in a session of its own, started in the background
- service: @service, state kept by one owner and shown through views in any session
- chat: chat on the chat service; one owner runs the accounts, every session shows them
- mail: mail on the mail service; one greed-mail syncs, every session asks it
- hoard: Hoard's session is the hoard service; it reminds you and runs the scheduled jobs
- chat: files go in pieces as data; starting chat reads no secrets
- plugin: greed.plugin.handler; a service's handle runs as its owner's plugin
- mail: the owner searches the index; views never open it
- index: index:items gives back what an index holds for keys
- chat: the services tell of every message, and give a room's older ones
- chat: the chat service keeps every message to search, in Greed's query language
- search: search your notes, mail and chat at once
- mail: a mailbox the server suddenly shows nearly empty is held, not emptied here
- mail: syncing shows how far it got of all there is, as a bar
- service: services start at launch only when services-at-start names them
- image: space . on a picture zooms it, as its keys do
- chat: a reply shows what it answers, quoted above it
- chat: code and tables in a message keep their lines, through ui.markdown
- core: ] m and [ m move by item: a message in a chat room or a mail thread, a row of the mail list
- image: q and esc go back from a picture or a PDF to where it was opened
- core: back, the same everywhere: q and esc go back where you read rather than edit

### Fixed

- sessions: the sessions folder is made private however the umask is set, and one 0.3.0 made too open is closed again
- format: edits typed while a formatter runs aren't lost
- cmdline: :set keeps a number typed for a string option as it was typed
- autosave: saves through the save hooks, quietly and without formatting
- theme: a theme from a plugin is used once the plugin adds it
- plugins: a plugin from git loads as soon as it's fetched, not on the next start
- nix: greed-mail comes with Greed from Nix and in the static build
- ssh: greed-mail goes along with the greed greed ssh puts on another machine
- chat: a request that fails says why, down to its cause
- chat: verifying works when the other device says the emoji match first
- chat: joining a room on another server is given the minutes it takes
- chat,mail: chat and mail open in the tab's floating view, one each, moving between what they show
- chat: :chat shows the rooms, and a room says how to get back to them
- control: replies in order, requests don't queue, slow readers cut off
- mail,chat: their programs keep to the folders Greed uses
- services: start checks run as their plugin, and programs start once
- mail: a password command that waits doesn't stop greed-mail, and the list says so
- mail,chat: greed-mail names its TLS crypto, and the programs end on a panic
- rpc: a program that exits is reaped, not left a zombie
- mail: messages the server lists that the store hasn't got are fetched again
- mail: a held mailbox is named once in what the list says
- sessions: the file a session starts with opens as any file does, a picture too
- chat: a Matrix sync that stops on an error starts again, and an account's trouble takes one line
- chat: code a Matrix message's HTML has in <pre> shows as code
- ssh: greed-matrix and greed-mattermost go along too, so greed chat works there
- mail: searching everything leaves mail out until it's set up, saying nothing
- mail: writers take the store's and the index's lock as they begin, so none fails as locked

### Faster

- plugins: compiled bytecode is kept between starts
- approvals: only plugins in watched folders are hashed as they load
- menus: sent once after a run of changes, not again for every plugin
- mail: greed-mail syncs on a thread of its own, so it answers at once
- mail: headers come before bodies, and refilling skips what's here
- mail: a new message finds its thread by its Message-ID's index, not a scan
- mail: what you open is fetched on a connection of its own, not after the sync's step

### Documentation

- contributing: keep PRs small, an AGENTS.md for coding agents, and a PR template
- readme: a clearer intro, why Greed exists, and a smoother read
- site: the landing page reads more easily, with why Greed exists up front
- an intro page that reads more easily, and lists every page
- readme: say how Greed is built where it says why, so there's no separate Why to explain
- the intro names what the plugins cover, as the README does
- plugins to install, zenbones the first of them, and how to share yours
- why Hoard, mail and chat are there, and that none runs until set up

## 0.3.0 - 2026-10-22

### Highlights

- Hoard (`greed notes`): your notes and todos on a home page with today, the agenda and a search over everything; todos in plain words (`call the bank tomorrow 18:00`), repeats, habits and reminders.
- An Obsidian vault works as it is: links, aliases, embeds and pictures, callouts, front matter, daily notes, templates and the Tasks plugin's dates.
- Mail (`greed mail`): your IMAP accounts (Gmail, and Proton through Bridge) in a local copy, searched as you type, offline too; threads, HTML laid out with nothing loaded, writing in Markdown, invites, rules and undo.
- One query language for notes, mail and the shell's filters (`is:todo due:..+7d`, `in:inbox from:anna`), checked as you type, and notes blocks that keep a list of what a query finds.
- Agents in both: ask your notes a question, pull the todos out of a meeting, sum up the week, ask which mail needs an answer; jobs can run on a schedule, and what they change waits for your review.
- A mail becomes a todo in your notes, linking back to its thread.
- The shell reads more commands as tables (free, ss, ip, mount, uptime, ping, test runs, git's branches and stashes), and `parse` turns any text into a table with a sikt program.
- A session that crashed or was upgraded comes back as it was; one you quit starts clean.

### New

- core: greed.sikt reads rows out of text with sikt programs, on other threads for many texts
- core: a sikt program's rows can hold each capture as the text it matched
- shell: parse reads text as a table with a sikt program, and a parser can be one
- shell: free, ss, ip, mount, uptime, ping, test runs, who, env and git's branches, remotes and stashes read as tables
- core: :w! makes a folder that isn't there, as :wa!, :wq! and :wqa! do
- core: reading dates in plain words moves to core, for notes, queries and the rest
- core: one query language: a query parsed into a tree, with its mistakes, and printed back
- core: a date in a query read as the days it covers: today, 2w, eow, monday, last week, 2026-10
- core: a query checked against its source and run over items: fields, flags, dates, places, sorting
- index: queries run over rows in Rust, with maybe for what only Luau can tell
- index: an index on SQLite: items in items, fields and flags, words in FTS5, searched with the same rules
- index: greed.index: indexes Luau reads and writes, on another thread
- core: a search box for queries: colours, the live *, mistakes, counts, tab and history
- index: words and values match without minding accents: cafe finds Café
- core: in: naming nothing says so, with the name likely meant; tab completes names
- query: an item can be in several places, as a mail in its labels, and in: finds it there
- core: greed.fs.scan lists a folder's files with sizes and times, and reads them, in the background
- core: core.file.on_changed hears what Greed writes, moves and removes
- notes: an index of every note, kept current: titles, outline, todos, tags, links, fields, reminders
- hoard: greed notes opens Hoard, a home for your notes: search, today, the agenda, adding todos
- notes: todos say when in plain words, like tomorrow 18:00 or every monday, and repeating todos come back
- hoard: greed capture adds to today's note from any shell, and today's note starts from a template
- lsp: a completion source can ask to be asked first
- hoard: / in a note offers a todo, dates, a reminder, a repeat, a link, a heading, a table or a tag
- notes: links go to headings, blocks and aliases as Obsidian writes them, and the Tasks plugin's due dates count
- notes: embeds show the note, section or block in place
- notes: :notes-link links to a heading, list item or block, giving it an id
- notes: renaming a note or folder changes the links to it
- hoard: [[ completes notes, their headings and blocks as you type
- hoard: modeless and without line numbers or spelling servers, unless set otherwise
- hoard: the status line and going back lead home from a note
- hoard: the home is a box to write in, adding to today and searching as you type
- hoard: :hoard goes to Hoard's session from anywhere, :hoard-window in a window of its own
- hoard: the arrows move about the home, and the widget you're on lights up
- hoard: esc in a note goes back to the home
- hoard: todos written today are on the agenda, and the box fits its width
- hoard: a todo on the agenda moves to another day with its when button or alt-d
- notes: repeats on several days or every few, habits, from and until, and reminders at a time alone
- core: quick-fix asks plugins first, then the language server
- notes: a line names the notes it mentions, the quick fix links them, and notes list where they're mentioned
- hoard: the home brings back old notes and waiting todos, and the week gets a review
- markdown: list items and sections move, indent and zoom with what's under them
- notes: notes, todos and headings answer queries, and agents can ask them
- notes: a notes block in a note lists what its query finds, as the notes change
- hoard: the home's search reads an index of everything the notes say, and takes queries
- core: greed.fs.write can write in the background, so a slow disk doesn't hold the editor
- hoard: the first time, the home says where notes are and how to add to them
- notes: a todo a notes block lists is ticked from its row, as a data source's row offers what can be done with it
- hoard: the agenda as a note of queries, made the first time and then yours to change
- markdown: Obsidian's callouts show their sign and title, their bar in their kind's colour
- notes: front matter's lists and links are fields queries read, and its date is the note's
- notes: in an Obsidian vault, today's note goes where its daily notes settings say, from their template
- notes: note kinds from templates, and front matter completion
- notes: agent jobs: pull out todos, ask your notes, sum up the week
- notes: rename a tag in every note
- notes: picture embeds, found as Obsidian finds attachments
- notes: a tag naming a note kind offers its missing fields
- notes: agent jobs on a schedule, skipped when there's nothing new
- restore: a session that was quit starts clean, one that crashed or was upgraded comes back
- mail: greed-mail: accounts, logging in over TLS, what a server can do, its mailboxes
- mail: the store and the first sync: headers newest first, by UID range, a batch at a time
- mail: flags and labels kept up to date, messages gone from the server go, Bridge's labels as places
- mail: bodies: each message's text, its HTML packed and what's attached, unread first
- mail: threads: replies join what they reply to, in whichever order they come
- mail: the index: messages and threads by words, places, fields and flags, kept up with the store
- mail: greed-mail serve: syncs in the background, answers search results and threads over JSON-RPC
- mail: :mail searches your mail as you type and reads its threads, from greed-mail
- mail: new mail comes at once through IDLE; a failing account is tried again, later each time
- mail: greed mail opens mail in a session of its own on a full page; a quick look elsewhere
- mail: mark read, flag, archive and trash; changes show at once and go to the server each round
- mail: write, reply and send mail over SMTP; a copy in Sent, the original marked answered
- mail: tags: keywords on plain IMAP, shown in the list, t to set or take off; Proton and Gmail wait
- mail: HTML mail laid out as styled text in Greed, its links opened from it; h for its text, b for a browser that loads nothing
- mail: attachments open from a thread or save where you say, fetched whole the first time
- mail: a list shows a thread once, its changes made to the messages found
- mail: saved searches over the list, their unread counted as mail comes; g 1 to g 9
- mail: rules for new mail: a query and what to do with what it finds, in Luau
- mail: T makes a todo of a message, linking back; mail: links open its thread
- mail: invites read as a card; accept, maybe or decline answers the organizer
- mail: the quick look elsewhere changes mail through the mail session
- mail: z undoes the last change or takes back mail just sent; deleting for good asks
- mail: a thread opens on what's new, older messages and long quotes folded; o shows all
- mail: writing mail: From by who it went to, aliases, addresses completed from your mail, attachments
- mail: tags set as Gmail labels, and Proton labels once an account turns them on
- mail: aliases are you: is:mine, invites to them, and never offered as contacts
- mail: the list says what greed-mail is busy with: a bar while indexing, how much is in while syncing
- mail: what's written is kept as a draft as you go; :mail-drafts writes one again, z reopens mail taken back
- mail: space . acts on the mail at the cursor, and on the draft being written
- core: files open by type: in Greed, outside it as open_with says, never a program
- mail: what's attached shows in the list and under each message, with how it opens
- mail: space . on what's attached: open, open outside, save, save all, copy its path
- mail: search what's attached by its name and kind: file:invoice type:pdf
- mail: what's attached to recent and flagged mail is fetched ahead, so it opens at once
- mail: g s picks any saved search by name, however many there are
- mail: tab and shift-tab go through the saved searches, alt-1 to alt-9 to one
- mail: identities: a signature, Reply-To and Bcc to yourself for each address you send from
- mail: mail is written in Markdown and goes as its text and the HTML it makes
- mail: a default From for new mail, and :mail-from picks who it's from with that identity's signature
- mail: greed-mail and the plugin say which protocol they speak, and a mismatch says what to rebuild
- mail: rules can be tried on the mail you have, then run over it; and a rule can be kept for mail of an age
- mail: ctrl-enter or alt-enter sends the mail being written
- agent: what you're in says what it is: mail and its search, a shell, Hoard, a terminal
- mail: agents search and read your mail, show a thread, and mark or archive it, with mail tools
- mail: a mail: link opens its thread at that message, unfolded

### Fixed

- core: greed.sikt.compile gives nil and why, as assert takes them, and check lists a program's mistakes and warnings
- notes: a [[link]] in Markdown outside the notes opens the file beside it
- session: greed FILE opens a file not there yet, also with another version's session
- index: taking an item out finds its field words by rowid, without reading them all
- ui: a list leaves a span its own press, like a box to tick
- render: text after a line's end reaches the last column and stays put under the cursor
- core: numbers come back from greed.json as they went, to the last bit
- data: a table without rows says so, rather than drawing an empty one
- notes: links find notes as Obsidian does, by file name in any folder and any case, front matter's too
- mail: the index searches only a message's text fields by word
- mail: an index made again gets every message again; a search finding nothing lists nothing
- mail: is:mine is mail from your address, not one that ends like it
- mail: flagged mail shows a flag in the list
- mail: an index from an older greed-mail says what makes it again
- mail: a list of threads copies greed-mail's tags, a JSON array, without cloning it
- rpc: sending to a program never waits on it reading: a writer thread per connection
- cmdline: fewer matches than before all show, none left scrolled out of sight
- mail: mail with nothing attached sends: an empty table from Luau is an empty list
- mail: mail due goes out between batches of a long index catch-up, not after it
- mail: \Recent isn't kept as a flag, so Bridge's mail isn't indexed again every round
- mail: changes and fetched bodies index only themselves, never waiting on a long catch-up
- mail: a message cut short only in what's attached doesn't say its text goes on
- mail: b opens the message in the browser, not as its HTML in Greed
- mail: new mail shows in all its places at once, the inbox too, before a round's slow part
- agent: mail being read reaches an agent marked as from outside
- agent: an agent sending mail asks you first, every time
- agent: an agent sees the mail, shell or list you're in, and reads a buffer by its id
- test: waiting lets time pass when a timer woke the test, so timers started meanwhile fire
- hoard: question-only job prompts, no templates in recent, links as words
- mail: search and todo prompts end in a space, rows cut in a narrow pane

### Faster

- index: candidates load a thousand at a time, a limit stops early, and numbers narrow in SQL
- index: statements are prepared once, and only text fields get word rows
- index: a search sorted by date walks it in order and stops at a page; text only read for words
- notes: the notes' index is written in slices and batches, searches reuse what they worked out, and budgets measure both
- notes: what the notes' indexes worked out is saved, so a new session reads only notes that changed
- notes: the index's rows read each note's days once, labels reuse the parsed text, and today is read once a second
- notes: notes' lines are read with sikt, and lines with anything rarer with syntax as before
- markdown: empty lines and lines starting with a mark no block starts with read as prose at once, and table cells are found a bar at a time
- mail: a thread's subject found by an index, the index written 2000 at a time, dates in UTC
- mail: saved searches count their unread from the index alone, asking greed-mail nothing

### Documentation

- sessions, machines and the hub
- shell: filters mind neither case nor accents
- hoard: where notes are and Obsidian vaults up front; README says what Hoard does
- mail: setting it up, several accounts, the mail session and the quick look, mail.toml for Gmail and Proton
- mail: a guide to mail in Greed: setting up, keys, Hoard, agents, what's there and not
- charts: an example namespace that's nobody's
- site: code in one font everywhere, so boxes and bars line up on every device
- site: Hoard and Mail on the front page and their docs, with recorded demos

## 0.2.1 - 2026-10-18

### Highlights

- Snippets in VS Code's format: copy in VS Code snippet files or sets like friendly-snippets, with places, choices, variables and transforms.
- Brackets and quotes typed in pairs, in the Helix and VS Code styles, and completion from words in open files and from paths as you type.
- Undo lasts across restarts, kept with each save.
- `space -` shows a folder as text: rename, make, move and delete files by editing it. Deletes go to the trash.
- Plugins from git, named in your config and pinned to commits in a lock file next to it.
- Indent guides, color swatches and TODO comments picked out.
- Trusting a project is asked in a box that stays until you answer, and the status line says when a language server waits for `:trust`.

### New

- core: brackets and quotes typed in pairs, in the helix and vscode styles
- lsp: words from open files and paths complete as you type
- core: snippets with places to fill in, tab going from one to the next
- snippets: your own snippets, in VS Code's format, a file per language
- indent guides, color swatches and TODO comments picked out
- undo lasts across restarts, kept with each save
- folders: edit a folder as text to rename, make, move and delete files; deleting goes to the trash
- git-plugins: plugins from git, fetched in the background and pinned in a lock file
- record: demos can show the keys they press and a caption
- core: greed.text.matches finds a regex's matches and groups in a string
- snippets: choices offered in the menu, and VS Code's transforms
- git-plugins: a plugin taken out of the config is removed by :plugins-sync

### Fixed

- core: the question whether to trust a project was cut off on narrow screens, and outside a repository it asked about the file's folder instead of the one the language server runs in, so rust-analyzer kept waiting after a yes (#3); it's now a box that stays until you answer
- lsp: a server held back in an untrusted project says it waits for :trust
- notes: reminders go off in one session when several are running
- projects: space P says what enter does, and alt-o opens a project here

### Documentation

- 0.2.0's highlights as the release page shows them, one line each
- site: plain text and a recording of Greed in place of the generated picture
- plain wording, tables and examples in place of long prose, on every page
- provider-neutral examples, agents by protocol, a shorter front page
- site: a short hero and a tour of recent additions
- show-keys and caption in recording scripts

## 0.2.0 - 2026-10-17

### Highlights

![A Markdown page working out a budget: fields, formulas, a table's worked-out columns and a bar chart](https://raw.githubusercontent.com/johnae/greed/v0.2.0/site/media/changelog/0.2.0-live-markdown.png)

- Live Markdown: fields, `{{ formulas }}`, worked-out table columns and charts under tables, recomputed as you type. Data blocks read tables live from CSV, SQLite and PostgreSQL.
- Agents across machines: one session follows the others and the hubs on machines you reached with `greed ssh`. `space space` lists every session and agent, and you can answer or stop an agent from anywhere, Claude Code's questions included.
- Auto mode for agents: commands that only look, build or test run by themselves, and a decision model you pick judges the rest or asks you. `:decision-check` tries a model before you rely on it.
- Untrusted projects run none of their own code until you trust them: config, language servers that run the project's code, and formatting on save. Greed asks once.
- `core.ui`, a way for plugins to draw interfaces as text: lists, grids, inputs and buttons. The picker, completion and the command line use it.
- Some 330 more languages from Helix's list, Terraform, OpenTofu and HCL among them.
- In the window, views scroll smoothly, buttons light up under the mouse and input methods compose at the cursor. `:s///c` asks about each match.
- Install on macOS and Linux with Homebrew: `brew install johnae/greed/greed`, or `brew install --cask johnae/greed/greed-app` for Greed.app.

### New

- languages: Terraform, OpenTofu and HCL: HCL's grammar downloaded with Helix's queries, terraform-ls or tofu-ls
- languages: some 330 more languages from Helix's list: files, comments, indent and language servers
- sessions: space B goes back to the session you were in, on whichever machine, and home comes back from another machine
- agent: agent-max-tokens stops Greed's own agent once a session has read and written that many tokens
- agent: a status tool, greed ctl status: what needs you and the agents at work, with a schema version
- terminal: agents in terminals say through their hooks when they work, wait for you or idle; greed ctl KEY=@- reads stdin
- agent: Greed's own sessions fork too, going on from what was said with the same model and tool groups
- agent: agents in workspaces of their own hear when another changes the same files
- core: objects.changed nudges whoever follows an object to look again now; terminals keep their agent's state per source, trusted or not, reconciled when the program ends
- agent: the Claude Code Greed starts tells Greed through its hooks when it works or waits, with nothing to set up; the status line counts agents in terminals too
- agent: agents running in terminals show in the session list, where enter goes to their terminal and x closes it
- ssh: greed ssh notices a dropped connection, through a heartbeat both ends keep, and comes back to the same session by itself
- cli: greed ls says how each session's agents are doing, asking it as an ordinary client; greed.session.status
- agent: greed ctl watch follows a session's status: all of it at once, again on each change and every 15 seconds
- hub: one session on the machine follows the others, so each says what waits elsewhere (space i A goes there)
- agent: the status says which machine it's on, by an id made once, for hubs to tell machines apart
- hub: the hub tells each machine once when an agent anywhere waits for you
- hub: hubs follow other machines' hubs over ssh, so you see and hear of agents there
- hub: follow the machines you reached with greed ssh lately, no config needed
- hub: a session over greed ssh shows what's on your machine, asked through your client
- picker: space space lists your sessions and agents on every machine, from plugins' places
- agent: answer or stop an agent from anywhere: its actions in space space, here or on other machines
- agent: Claude Code's questions wait in Greed while you're elsewhere, answered from anywhere
- agent: questions Greed's agent asks are answered from anywhere; greed ctl acting as you asks an agent every time
- agent: Claude Code's multiple-choice questions are asked on a page while you're elsewhere
- blocks: what runs by itself runs only as you last let it; changes from outside wait
- core: formulas, Luau's expressions worked out without running code
- markdown: live values, {{ formulas }}, lets and fields, worked out as you edit
- markdown: formula columns in tables, worked out row by row
- blocks: command buttons in Markdown, values quoted as one argument each
- chart: charts under Markdown tables, drawn again as the table changes
- chart: charts under tables drawn as vectors where the client can
- blocks: code blocks get the page's values, fields, lets and tables
- markdown: edit tables as drawn from normal mode
- markdown: markup opens as written when the cursor steps inside
- markdown: a hidden part says when it shows, and opens with the cursor on it
- notes: a todo can have several reminders, each going off on its own
- core: tables of data in one shape, and the sources they come from
- data: data blocks in Markdown, tables read live from csv, sqlite and psql
- chart: a chart line under a data block charts the table it read
- core: core.ui, interfaces drawn as text and marks from a view's state
- data: a data block's table opens in a float as text; tables drawn by core.ui
- core: core.ui grids, values under the cursor, items kept as lines move, button rows
- data: data SOURCE in the shell, so boards and shell blocks read databases
- core: core.ui keyed parts drawn again only when they change, and soon for bursts
- gui: scrolled views glide to their place, unless gui-smooth-scroll is off
- core: core.ui inputs under a view, marks of a span's own, and its namespace and width
- core: core.ui finds lines by value, picks out fuzzy matches, and mounts before it draws
- core: a core.ui view can draw under an input line, as a picker's list under its query
- core: a core.ui view over an input can have no lines, leaving only the input
- acp: images sent while the agent works go with the message, to Greed's agent at its next step
- core: a core.ui list marks its current row; picker, completion and the command line use it
- core: value_at gives the value of the span at a position
- gui: hover lights up buttons, fields and choices; input methods compose at the cursor
- core: risk.safe tells command lines that only look, build or test
- acp: auto mode answers agents' questions where it safely can
- acp: auto mode's decision model judges commands by what you asked, risky ones too
- models: decide asks yes-or-no questions of a System One decision model or any chat model
- acp: auto mode asks the decision model how likely a command is harmful and asked for
- acp: up and down bring back what you sent; auto or manual shown in colour and remembered
- acp: auto mode asks whether a command is safe and asked for, as clef-flash answers best
- acp: :decision-check tries the decision model on commands it should and shouldn't let run
- core: greed.fs.dirs gives the system's folder for temporary files
- acp: auto mode judges scratch files in /tmp, tells ACP agents why, and stops after twenty blocks
- core: language servers start only in folders Luau trusts, held back until then
- core: an untrusted project runs none of its own code until you trust it, asked once
- cmdline: :s///c asks about each match, vim's y/n/a/l/q
- core: greed.fs takes relative paths from the shown project's root
- site: recordings get the room on wide screens and open larger on a click

### Fixed

- ssh: greed ssh relays an agent that answers, falling back to IdentityAgent, and says on the status line why one doesn't
- ssh: a session puts its own greed on its programs' PATH when none is there, so greed FILE works on machines greed ssh set up
- hub: ask a client attaching from elsewhere about its machine at once
- agent: a tool call without its path tells the model; a crash ends the turn instead of hanging it
- agent: an answer a question doesn't offer is ignored, not taken as a no
- hub: the status line counts agents from what the hub heard, not by listing sessions each frame
- markdown: a table's last row no longer drawn in the border's dim style
- markdown: a command button's values are left for its command
- blocks: a command button's output shows in a float as it runs
- markdown: fill out table rows typed short of cells
- chart: a Markdown chart's comment line stays in sight above it
- blocks: command buttons run in sh, the same for anyone
- shell: values in lines for your shell are quoted for it, nu and fish too
- acp: a long command in the box's bottom line is cut to fit, its time still shown
- acp: an image sent while the agent works says it goes with the next message
- gui: only a view that scrolled glides, never rows moved by its text or a pane with fixed parts or pictures
- board: i, a, c and o open a card's file in typing mode too
- acp: typing in the box keeps the status animated rather than drawing it still for a moment
- core: a cursor kept by core.ui lands on a whole character
- board: updates drawn together, charts run again once a resize settles
- models: decide reads the provider's key as models, whoever asks
- acp: the decision model sees your newest message apart, and a new one asks it again
- acp: auto mode asks the decision model one plain question, whether a command is safe to run
- core: servers that only read files start untrusted, and tests trust every project
- core: a key other than y or n at the trust question does what it would have
- markdown: a search into a table, or typing that changed nothing, leaves it as written

### Faster

- keys are drawn before background work; slow status line pieces move aside
- delta: rows a scrolled view still shows move on the client and aren't sent again
- markdown: an edit reads only the lines it changed, and questions and charts look only where they can be
- core: a view resizing is drawn once per burst, parts that wrap kept as they are
- acp: folded thoughts are the same at any width, so a resize edits only the box

### Documentation

- agents and models beyond Claude: any MCP client, ACP agents and Greed's own with any provider; setup adds Greed to every agent installed
- site: a text environment for you and your agents
- decision models are a judgment call; test yours before relying on auto mode
- a changelog from the commits with highlights, shown on the release page
- a guide to building interfaces with core.ui, auto mode setup, Homebrew, and what 0.2.0 left out
- site: live Markdown on the front page, Homebrew, demos that trust their projects

## 0.1.8 - 2026-10-14

### New

- render: wrapped rows start at their line's indent, a transcript's bar on each

### Fixed

- shell: the rows of $3 | where ... are what block 3's were, pods still pods

### Documentation

- the kubectl demo charts block 1 with $1, and the site says what $1 does

## 0.1.7 - 2026-10-14

### New

- agent: Greed's own agent can work in a workspace of its own, and knows how its work gets back to you
- agent: space i W starts Claude Code in a workspace of its own, listed with the sessions to review and bring in
- gui: going to another session keeps the window, and alt-w in space P opens a project in another window
- terminal: esc waits a moment in programs on the normal screen, so esc esc leaves Claude Code without stopping it
- gui: ctrl-shift-n, or cmd-n on macOS, opens another window on the session, laid out on its own
- agent: agents are told the tool groups as they connect, so your todos are found in your notes
- kubernetes: a pod's shell opens in a floating terminal, bash if it has one, picking the container

### Fixed

- shell: rows a table stage kept are still what the command listed, so filtered pods stay pods
- panes: closing a terminal's float or panel ends its program, as closing its pane does
- core: :project takes ~ and paths from the project, and opens the file it names

### Documentation

- plugins: what Luau is and why plugins are written in it
- media: the kubectl demo opens a filtered pod's logs, and demos run in ~/shop
- the kubectl video's caption says it opens the failing pod's logs
- site: a new lead, Luau explained and linked, and the Nix cache
- media: the panes demo goes to a second project and back with space P
- an agent demo with a scripted model, on the site and in the agent docs; the sample projects are repositories

## 0.1.6 - 2026-10-14

### New

- models: :login vibe signs in through Mistral's console as Vibe does, so requests count against the plan's allowance
- gui: a watchdog notices when the window stops showing frames, makes its surface again and asks for a whole frame
- agent: the system prompt names the model answering, so it doesn't guess or take on another's name
- agent: Greed's agent reads what an answer depends on first, and with agent-care thorough surveys with helpers and says what it checked
- agent: the chat's rows can be reached while it streams: it stays where you moved, alt-up/alt-down pick rows from the box, enter or a click opens them, and a helper's float closes with esc or q

### Fixed

- client: frames are numbered and a client whose deltas stop fitting asks for a whole frame, one client's bad draw doesn't stop the others, and a lost window surface is made again
- shell: esc in a shell where nothing has run yet leaves typing for normal mode
- markdown: an indented list's first item and indented headings get their bullet and markers where the markup is, however the text was read
- agent: a transcript is drawn in one go, so no frame shows it half drawn while an agent streams; core.atomic runs code without a pause
- gui: the window's events keep a frame boxed, as macOS's menu events made the sizes too far apart for clippy

### Documentation

- what attaches to a session is a client, in a terminal or a window

## 0.1.5 - 2026-10-13

### New

- docker: docker ps shows NAMES first, so a narrow pane cuts the other columns
- models: Mistral as a provider, and :login asks for the key of one that only takes a key
- models: pick a model from the provider's own list, in :models and in Greed's agent chat
- models: Greed's agent names its conversation for providers that only cache with a key, Mistral by default
- acp: OpenCode among the agents to start
- agent: the transcript is read-only above the box; typing or pasting there goes into the box
- shell: everything above the prompt is read-only; typing or pasting there goes to the prompt
- agent: Greed's agent hands work to helpers it can watch: offered from the start, read-only by default, live rows while they run
- effects: edits you didn't type light up and fade, big jumps flash their line, inactive panes can dim, floats cast shadows by default
- agent: an effort per role and /effort mid-chat, thoughts shown folded, and / commands in the chat box
- models: Mistral's reasoning models get their thinking back with what they said
- shell: shell.project() for plugins that run programs in the project's environment; the plugin guide shows how, and plugin_try doesn't urge installing
- models: the per-request debug line says how long until the first bytes, the whole, and the pace
- agent: thoughts show their tail and size while they stream, the status says waiting, thinking or writing, and outside text is tagged rather than wrapped in warnings
- models: a model that goes quiet is given up on and asked once more, as are dropped connections and busy servers
- models: GLM 5.3 on Mistral: its window, efforts per model with a max level, thinking always on
- agent: keep thoughts short, and a thought past agent-max-thought is stopped and the model asked for smaller steps
- agent: tab after /effort, /model and /mode lists what the model takes, how each effort is sent
- agent: no turn limit unless agent-max-turns says, with a note every 200 steps

### Fixed

- shell: ctrl-c just after enter stops the line instead of being lost
- models: a message after a turn stopped at tool results follows a word from the model
- agent: run_command and act work in your view, never the agent's chat; views and buffers close by id
- agent: the eval review page opens read-only in normal mode, without its fences; big headings in floats take their rows
- agent: ctrl-c stops the agent at once, esc rejects a question with what you typed, messages sent while it works are queued
- models: Mistral's reasoning models keep the first word of their answer
- agent: a rejection means stop and ask, and the turn ends after two; tools say what they acted on, focus gives ids and the real mode, eval points at describe
- core: backspace and vim's paste step back by characters, not bytes, after ❯ and the like
- core: setting a mode that doesn't exist is an error naming the modes there are
- api: greed.view(id) and greed.buffer(id) find one by id, functions given arguments they don't take say so, and eval's sandbox asks before closing, switching tabs or changing the mode
- lsp: an accepted completion is your edit, not the plugin's
- agent: plugin_try says so when file paths start from the project instead of the plugin's folder
- gui: text beside a float stays where it is without the float, and floats over panels cast their shadow on them
- models: Mistral gets ten minutes of quiet, since it sends a tool call whole once it's written
- agent: one draw of a transcript at a time, so a long one redrawn twice at once keeps one box
- agent: redacting secrets takes time in step with the text, so a large selection no longer takes seconds
- agent: esc in insert mode leaves it before rejecting, a rejected edit doesn't stop the tests, local and Berget models get ten minutes of quiet, empty answers aren't sent, and a long loop saves the session every few seconds

## 0.1.4 - 2026-10-13

### New

- greed --fresh starts a session without restoring what it had open
- debug topics, :debug and :debug-log, greed.debug and a debug_log tool
- chart: a line for each name over time, same names in a watch add up, --why is text alone
- macos: holding Shift as the app opens starts it fresh
- shell: blocks mode: move between commands and rows, act with a key, run again in place and compare with the run before
- shell: up and down in blocks mode go through every row too, J and K between commands
- gui: dropping a file on the window pastes its path, copied to the session's machine first over greed ssh
- over greed ssh, a paste of paths to files on your machine sends the files
- shell: drill down: what an action on a row runs shows where you are, esc goes back up
- shell: filters of a view's own, panes beside, and drilled-down commands stop when you go back
- shell: JSON lines shown readably, filters by field and section, tab folds sections
- shell: tab completes a filter's sections, fields and columns
- shell: a filter's fields show values they have, as readable logs hide their names
- shell: logfmt reads readably too, log times show as the time here
- shell: a filter's prompt says how much it keeps as it's typed
- shell: a column not found by name says the dotted path that has it
- a line that doesn't wrap marks what's out of sight at its edges
- shell: a slow command says it hasn't printed anything yet
- filters compare: level>=warn in levels' order, took>500, level!=debug
- shell: up in a filter brings back those used on the same kind of command
- shell: long JSON and YAML show their keys folded as they end
- kubernetes: an event's row is the object it's about
- one way to compare values, the same in a view's filter and a table's where
- process: run takes env, a timeout, a group and on_start, built on spawn; the shell's hand-made loops use it
- rpc: messages framed one a line, as agents send them
- test: a plugin's tests require its files as the plugin loaded them
- tab width per buffer, from the language or tab-width; API conventions written down, mode aliases gone
- actions: a kind's default action lives in core.actions and comes first
- kubernetes: find a pod or any object by its id, asking kubectl when no block shows it
- agent: risky commands ask every time, saying why; core.risk knows which
- agent: secrets in output are hidden before a model reads it
- agent: Greed's agent runs its commands as blocks of the project's shell
- kubernetes: a deployment relates to its pods, a pod to what owns it
- kubernetes: a deployment's logs, all its pods merged, each line's pod a field
- acp: agent sessions are objects, to inspect, show, stop and close
- shell: a shell is an object, with its blocks
- board: boards and their cards are objects
- notes: notes and todos are objects, to open and tick
- restore: a session reopens the project's tabs, panes and terminals; saved layouts go from the project's root
- ssh agent forwarding through Greed: one socket per session, following you across reconnects, asking before a key signs
- core: ssh-agent-confirm per machine, with ssh-agent-confirm-hosts
- typed command arguments, checked before a command runs and completed from their type
- agent: agents find commands and run them with checked arguments; commands on one object are its actions
- agent: agent-compact-at compacts Greed's agent at a fixed size
- agent: agent-new takes the agent and a first message, so ctl and scripts can start one

### Fixed

- gui: Command with a character no longer types the plain character
- prometheus: prom asks with its own network access, waits 30 s, and says when nothing matched
- shell: blocks mode stays out of floats, and steps only through rows to act on
- shell: blocks mode stands in for normal mode, : and ? and shift-tab work, keys that type nothing stay
- shell: blocks mode reaches the running commands on the strip, and the leader works in it
- shell: a block whose draw failed as its program exited still ends
- shell: what real kubectl, ps and logs turned up
- shell: events' warnings colored, a followed log's newest line stays readable
- shell: a selected command's status reads on its usual ground
- shell: ctrl-c before a command's program starts stops it once it does
- lines break only at \n, \r\n and \r, as compilers and language servers count them
- http: a redirect never drops from https to http; URLs read as browsers read them
- shell: a failing listener can't leave a block running, and listeners go with their plugin
- a plugin's Claude Code connection, menus and HTTP streams go with it
- process: unread output waits, programs nobody holds are let go, a gone group isn't signalled
- shell: a program that caught ctrl-c and exited isn't 'killed'; where splits at the first operator
- shell: ctrl-c reaches a program the moment it starts, not only once it owns the terminal
- shell: a followed block doesn't pull back a cursor just moved off its last line
- shell: ctrl-c stops a waiting builtin; each client drills down on its own
- fs: every greed.fs function takes ~ as home; mkdir can't block Greed's own files
- plugins: capability gating fails closed, and a test names any function left ungated
- programs Greed starts can be stopped with ctrl-c even when Greed was started ignoring it
- shell: a block drawn again keeps the lines that read the same, and a cursor on them stays
- lsp: completion in a buffer without a server says nothing
- luau: a program's end reaches a coroutine between slices; a failed caller's jobs end
- agent: a proposed change isn't accepted over your edit of its text
- core: acting for another client gives back the one before, so the server acts for it again
- picker: a command needing an argument opens the command line with its name
- shell: a block whose shell closed while it ran still ends
- shell: a block's time is its program's, the wait for the environment shown apart
- picker: long items stay on one row, cut at the edge; several targets say how many
- statusline: a buffer named after its kind shows the kind once
- shell: a block that can't start ends failed with why; the shell's own housekeeping isn't charged to the plugin asking it to run
- secrets: a keyring that can't be reached says so, and a secret saved to the file says why
- agent: changes outside the project always ask, questions name their files, agent options need eval, eval's session allowance stays with that session

### Documentation

- an events reference with each event's type and fields
- a charts guide: kinds, lines per thing, PromQL, dashboards, Linux and macOS boards
- greed --record, shot with commands that take arguments, the Mac's Greed menu, --session in usage
- agents: debug_log among the tools
- what runs where with greed ssh, config both ways, the ssh agent today
- a run through the docs against the code: fixes, and what was missing
- plugins: shell.run's options and capabilities; t:run, t:tempdir and fake programs in tests
- permissions and sandboxing, one page: who asks what, policies, what always asks, plugins and the sandbox, setting up

## 0.1.3 - 2026-10-11

### Fixed

- macos: the app asks what to do about an older session, says why it stops, draws its window on launch, and Option, Quit and finding files at home work as on a Mac

### Documentation

- download links that always get the latest release, and releases carry names without the version

## 0.1.2 - 2026-10-11

### New

- kubernetes: switch the context and namespace, everywhere or in one shell
- keymap: say when a plugin's keys hide another's, and show it in space h k
- shell: change a block in place; kubectl get blocks switch resource and namespace
- board: boards of live shell commands, saved as markdown
- board: cards side by side as the board is wide enough, moved with < and >
- chart: | chart draws a table as a chart, in characters every terminal shows
- scene: scenes in the render model, drawn as images under the text in kitty terminals
- chart: numbers keep their unit, and scene-drawing keeps charts in characters
- gui: the window draws scenes under its text, as kitty terminals do
- chart: --why says how each column was read and why the chart
- docs: the manual comes with the editor, searchable; the website builds from the same pages
- gui: braille and eighth blocks are drawn as shapes, whatever the font
- board: typing on a card opens the board's file at it
- board: a card's chart shows coloured, and as an image where it can be, as big as the card
- board: front matter sets a board's columns, for the same layout in any window
- prometheus: prom asks Prometheus, and a plugin's builtin feeds table stages
- shell: kubectl and docker are read from their JSON when stages follow
- blocks: shell blocks run in the Greed shell, with charts and every=N live
- gui: greed --record plays a demo script and draws each frame, for videos
- board: cards are shell blocks, and shell blocks take input=
- site: demos of notes, boards, kubectl and panes, in Catppuccin Frappé
- gui: greed shot saves the editor as the window shows it, after a few steps
- test: t:frame gives the screen as the window draws it, to check how it looks

### Fixed

- scene: a scene is drawn only while every line of its characters shows
- shell: the strip cuts a line by characters, and says a chart is one
- chart: ids aren't charted unasked, a TIME of hours isn't time, and the greatest rows show
- board: a card cut narrower than its chart shows it without an error
- board: one load of a board at a time, and a load that fails says why
- scene: charts under a shell block draw as images, in the window's colours
- gui: big text takes rows only in its own pane, so panes beside it keep theirs
- blocks: only the run button looks like one, so a block's fence stays readable
- shell: macOS ps stays a table when a long user name moves a row along
- markdown: big pages open with less drawing, and unoptimised builds get more time per call
- shell: a watch's next run is timed from when the last one ended
- dist: notarizing asks again through a dropped connection, for up to three hours
- shell: a watch told to stop just as its command ends stops

### Documentation

- Greed as a text environment, with videos of the shell, notes, boards and panes

## 0.1.1 - 2026-10-10

### New

- panes: click a float's border arrows, names or dots to go to that float
- core: objects: kinds, ids, state, relations and actions, for the editor's own things
- terminals, shell blocks, language servers and proposals are objects
- describe: space h i inspects objects: state, related objects to go to, actions to run
- languages: :language NAME sets a buffer's language, :setf as in Vim
- agent: objects, inspect and act: agents find, read and act on the editor's objects
- shell: table rows are objects: a pod, process or container by what it is, other rows by their block
- shell: kinds match rows by their columns, whatever printed them
- shell: nu's tables come back as data, their rows things like any table's
- shell: cells can be objects too: a pod's node, a container's image
- shell: git status, git log, jj st and jj log rows are changed files, commits and revisions
- shell: cells and plain rows have actions: copy, filter by this, as JSON
- context: pin any object for agents; its state goes with every prompt
- jumps: back and forward per view, from whatever showed another buffer
- view: narrow a view to some lines; a block's float shows only the block
- actions: the row's thing first, actions every kind has last, kubectl's names
- shell: follow logs in a float on the last line; an action already running opens its block
- picker: space space switches to anything open; @kind narrows it
- actions: rename, delete, diff and reveal files; grep and new shell in folders; more for processes
- actions: a selection over several rows acts on each of them
- inspect: forward as well as back, on ctrl-o and ctrl-i
- view: lines that don't wrap scroll sideways; a table's rows stay rows in a narrow pane
- objects: watch anything for changes, with a notification saying how
- actions: keep what was done to each thing; history and the inspector show it
- shell: keep several block floats open, one for each block, laid out as the tab's floats
- sessions: a build id; attaching to another build says so, greed --new starts one beside it, greed ssh brings this build
- actions: destroying actions ask in one place; several, or an agent's, are reviewed together
- shell: drawn tables show sizes, dates and nested JSON as people read them
- shell: a table's header and the cells saying how things are doing are colored
- shell: map and filter say what's wrong with a column; fractions show to two places
- sessions: greed --shell shows the project's greed shell, as --terminal shows a terminal

### Fixed

- agent: only you decide on proposed changes, never code an agent or plugin started
- shell: stages after a nu line work on the table nu gave back
- shell: sort, last, uniq, sum and split after a program are the stages when given an argument; a block float's cursor stays on whole characters

### Documentation

- Get, Reflect, Eval, Edit, Delegate; an execution environment with a good editor built in

## 0.1.0 - 2026-10-10

The first release.
