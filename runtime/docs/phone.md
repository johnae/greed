# On your phone

The hub of a machine can serve a page for phones and browsers: your agents
on every machine, the ones waiting for you first. What it shows comes from
your own Greed, only to devices you paired.

[![An agent asks on the phone before it changes staging, with the laptop's terminal beside it](https://github.com/johnae/greed/releases/download/media/phone.png)](https://github.com/johnae/greed/releases/download/media/phone.mp4)

The line at the bottom is Greed's status line: it takes you to your
[assistant](#your-assistant), your agents, your [chat](#your-chat), your
[mail](#your-mail), your todos and the machines. With an agent open it says
how the agent is doing (`working`, `asks you`, `idle` or `failed`), its project, how many
others wait for you (`◆ 2`) and the machine. The agent's name is at the
top. Tap how it's doing and your agents, todos and machines come up over
the chat: pick another agent, or tap outside, press `esc` or go back to
stay. Going back from the chat itself leads to the list.

In a wide window all of it stays in a drawer beside the chat, and in a wider
one a doc or a report opens on its other side, so you can read it while the
chat goes on.

![A chat in a wide window: the agents, todos and machines in a drawer on its left](https://github.com/johnae/greed/releases/download/media/web-desktop.png)

The marks beside a chat are the editor's: `›` you, `✓` done, `●` working,
`◆` waits for you, `✗` failed, `…` a thought. What the agent does now is
the last line, with how long it has taken.

## Your assistant

The page starts with [your assistant](agents.md#your-assistant), and everything that
waits for you is at the top: questions, agents waiting for an answer, and reports.

Type in the box to ask it something, and its answer opens as a chat. Asking is also
how you get it to look after something: "every weekday at 8, tell me what I have to
answer". It writes the job, and you get all of it to read before you say yes.

Tap a report to read what it found and what it would do about it, each step with
a `Do it`. `Do all` runs them together, but not those that can't be undone, which
take a second tap each. If a report was written again while you read, the page shows
the new one, and the buttons wait a moment.

`Change it` lets you rewrite a reply before it goes out, and `Do it` then sends what you
wrote. If your change makes the step do something else than you read, it doesn't run and
you get to look again. The button only shows when that machine's Greed is new enough.

Links in a report or an answer go to what they're about. A chat message opens in its room,
if this device may [see your chat](#your-chat), and back brings the report up again. Mail
opens the same way, if the device may [see that](#your-mail).

Tap a job to see what it did lately, pause it or have it look now. `Change it` starts
a message for you to finish.

With several machines paired, each has an assistant of its own that only knows its own
machine. The page shows them together, says which machine something is from, and lets
you pick who to ask. It remembers the last one. Nothing goes from one machine to
another through it.

## Your agents

Tap an agent (Greed's own, one over ACP like Claude Code from `space i n`,
or Claude Code in a terminal from `space i C`) to follow its transcript as
it works:

- Write in the box and press Send (`enter` with a keyboard, `shift-enter`
  for a new line). While the agent works, the message waits its turn,
  dimmed at the end, and Edit takes it back to the box to change or
  delete; while it asks something, the message rejects that and says what
  to do instead, as in the editor. With nothing in the box while it works,
  Send is Stop; `esc` in the box stops it too.
- A question shows right above the box, wherever you've scrolled to: the
  whole of what you'd allow, as it's written (characters you wouldn't see are
  spelled out, like `⟨U+202E⟩`), and its answers as buttons. With text in
  the box, a rejection takes it along. A question only you may answer takes
  a second tap to allow. When it asks several things at once, you answer them
  one at a time, the first asked first, and the buttons wait a moment when a
  new question shows, so a tap meant for something else doesn't answer it.
- What an agent in Greed puts in front of you in the editor is asked here
  too: code it wants to run, and changes it proposes, which you accept or
  reject as a whole (change by change is for the editor). A plugin it
  wants installed you can only reject here; you install it in the editor,
  where you can read all of it. Whichever you answer first, the other goes.
- Thoughts and tool calls are folded; tap one to open it. A command shows what
  the agent says it's for, when it says, and opens to the whole command and
  its output. A tool's images show under it either way.
- Three or more finished tool calls in a row fold to one line, like
  `✓ 6 steps · read 3 · ran 2 · 1 edit`, as in the editor
  (`agent-fold-steps`). Tap it to see them.
- When the agent left work running in the background, like a long build,
  the status line says how many (`◌ 2 in background`, or only `◌ 2` on a
  phone); tap it to see each and how long it's been going. Once its turn is
  done, the newest is the chat's last line, since it may go on by itself
  when that ends.
- Typing `/` lists the slash commands there are, Greed's own (`/model`,
  `/effort`, `/mode`, ...) and the agent's; tap one to write it in. Greed's
  run in Greed, as from a chat room, and say what they did as a note.
- `/resume` lists the project's other sessions, running and saved, with a
  search field. Tap one to go on in it; a saved one is taken up again first.
  Those of Claude Code in a terminal aren't listed.
- `/model`, `/mode` and `/effort` list what there is to pick from, with the
  one in use marked. For Greed's own agent, `Another model…` goes on to the
  providers and their models. A model picked there becomes the `agent` role's,
  as in the editor, so new sessions use it too. A provider's key is still set
  in Greed itself (`:models`).
- A doc the agent wrote for you ([more](agents.md#a-plan-docs-and-decisions-you-share))
  shows as a card. Tap it to read it, and it follows along when the agent
  changes it. `docs` on the status line lists those in the project.
- A doc can show images and videos from the project. A video loads when you
  tap play, whole before it starts, so it's meant for clips: up to 50 MB.
- Code blocks have a Copy button, in the chat and in docs. It needs the page
  over https, or on the machine itself.
- A long chat opens at its end, and what came earlier loads as you scroll
  up.
- Images show in the transcript, yours and the ones the agent sends, and
  load as you scroll to them. Tap one to see it larger.
- `+` adds photos and other files to your message (or paste them or drop
  them on the chat, in a desktop browser). Photos are scaled down before
  they're sent, ten at most. Any other file, a zip or a PDF say, may be 50 MB
  and goes to the machine the agent runs on, into the cache folder's
  `agent-files`. The agent is told where it is, so you can ask it to unzip
  it or read it. The files stay there until you delete them.
- Stop ends what it's doing, as `esc` does in the editor.

New agent starts one: tap a project and its chat opens. The projects are
the ones `space P` lists, on every machine whose Greed is new enough.
To start one somewhere else, type a path like `~/src/`: it lists the
folders there, and Open starts a session in the one you're in, with the
agent. Only folders in your home folder are listed (a link there may lead
out of it), hidden ones once you type a dot.
Those with a session running say "open"; the others get one started. The
agent you used last is picked already, and it can have a workspace of
its own if the project is a repository.

Claude Code in a terminal takes a message only while it waits at its
prompt, and no photos; its images don't show either. Its transcript shows
after its first step, once its hooks say where it keeps it.

### Questions

Questions an agent asks you with its `ask` tool show at the top of your
assistant's view with their choices and a box for your own words.

What an agent without a chat in Greed wants to do, like Claude Code in a
terminal running code in the editor, shows there too, with all of the code
or the message and a button for each answer.

So does a program that asks to sign with an ssh key you forwarded with
`greed ssh`: which key, which machine it's on, and a button for each
answer. It waits for two minutes, so you probably want
[notifications](#notifications) on. Set `ssh-agent-confirm-anywhere` to
`false` in the config on the machine the program runs on to keep that one
off the phone ([Your ssh agent](using.md#your-ssh-agent)).

The phone answers as you, with the same rules as the editor. Once you've
answered in one place, a question goes from the others.

## Your chat

If you use Greed's [chat](chat.md), your rooms can be on the page too. It's
off until you say which devices may see it: run `:web-devices`, pick the
device, and then "Let it see your chat".

Rooms with something for you come first (`◆`), then those with anything new,
then the latest. "Find a room" looks through all of them. In a room you read
and write as in the editor: Markdown, pictures, replies, reactions and
threads. Tap `⋯` on a message to react to it, answer it or open its thread,
and scroll up for what was said before. Each day has a line over it, which
stays at the top while you're in that day, and `⋯` says the whole date and
time of a message. A thread starts at its first message, which stays at the
top as you scroll (tap it to go back there), and `Latest ↓` goes to the end.
Having a room open marks it as read.

A video or a recording plays in the room: tap it, and it's fetched whole before it
starts, up to 50 MB. Your browser has to know the format, so an iPhone's `.mov` may not
play everywhere. Links show where they lead, as in the editor; `chat-previews` turns
that off in both.

With notifications on, messages for you reach the phone as well, as
`chat-alerts` says which.

It's new, so some things are still only in the editor: changing or deleting
what you wrote, sending files, opening other files, voting in
polls, invites and searching messages.

## Your mail

If you use Greed's [mail](mail.md), you can read it on the page too. It's off until you
say which devices may see it: run `:web-devices`, pick the device, and then "Let it see
your mail".

Your saved searches are at the top, Inbox first, and the box searches all of your mail with
the same words as the editor: `from:anna`, `is:unread`, `in:inbox`. Tap a thread to read
it. The newest message and the unread ones are open, the rest fold to a line, and so does
quoted text. Opening a thread marks it as read.

Under it are `Archive`, `Trash`, `Mark unread` and `Flag`. Archive and Trash take you back
to the list, with an `Undo` for ten seconds. Nothing is deleted for good from the page.

Mail shows as text, and nothing in it is loaded from anywhere, so a sender can't tell that
you read it. If a link's text names one site and the link goes to another, the page says
where it really goes. Tap an attachment to save it, up to 50 MB.

You can't write or reply from the page yet.

## Todos

The page lists the open todos in your notes (and the hub session's
project notes), soonest due first, as `space n a` does. Tap the box to
tick one, Remind… to add a reminder to it, or add a new one with a due
date and a reminder; it goes to the inbox note. A new one is read as in
the editor too, so "call the bank tomorrow 18:00" is due tomorrow and
reminds you at six. Changes are made in the note itself, so they show in
the editor at once.

## Setting it up

1. Add this to your `init.luau`:

   ```luau
   greed.option.set("web-serve", true)
   greed.option.set("web-anywhere", true)
   ```

2. Run `:web-pair` and scan the code it shows with your phone. For a
   desktop browser, `o` opens the link there and `y` copies it. The
   window closes once the phone is in. The code works once, for ten minutes,
   and the phone stays paired.

That's all of it: the phone needs no app and doesn't have to be on your
network. [From anywhere](#from-anywhere) says how, and what you trust with
it.

### Several machines

The hub you pair with shows the agents on the machines it's linked to, so
one pairing may be enough. If you have machines that don't know of each
other, like a laptop and one at home, run `:web-pair` on each and open the
links in the same browser. The page connects to all of them and shows their
agents in one list:

- A machine that several of them are linked to shows once. The page goes
  through one of them, and through another if that one goes away.
- Todos are grouped by the machine whose notes they're in, and you pick
  where a new one goes.
- When a machine can't be reached, what it last had stays in the list,
  dimmed and marked "Out of reach".

`machines` on the status line lists the ones you paired. Forget takes one
off the page; to stop it from letting this browser in, let the browser go
there too, with `:web-devices`.

### Themes

The page has a theme of its own, for each browser. A new one starts out in
the theme your editor has on the machine you pair it with (or Catppuccin,
when that one leaves the colours to your terminal), and stays in it: picking
another in the editor doesn't change the page.

"Pick a theme" is under your machines (`machines` on the status line, on a
phone). The list has the themes of all your machines, those from plugins too,
and the page changes as you tap them. It takes the theme's colours only, not
its bold or italics.

In Chrome on Android, "Add to Home screen" from the menu installs the page
as an app.

## Who sees what

The page is served by the hub session on your machine. Everything it shows
(agents, transcripts, todos, chat, mail, docs, images) comes from there, and only to
devices you paired.

- From anywhere, it's encrypted end to end between the phone and your
  machine, and relays pass on bytes they can't read. On your own network,
  `tailscale serve` or an ssh tunnel does the encrypting.
- [app.greed.rs](https://app.greed.rs) only hands out the page's code. It
  never sees what the page shows, and you can host the page yourself.
- A notification says only "Something waits for you". The push service
  learns that Greed sent something and nothing more.

What isn't in Greed's hands: an agent sends its model provider what you
write and what it reads, a web search provider sees what agents search for,
and your mail and chat servers see your mail and chat, as they would
anyway. Pick providers you trust, or run the model yourself.
[From anywhere](#from-anywhere) and [Safety](#safety) have the details.

## Over your own network

Without `web-anywhere`, your own Greed serves the page and nothing else is
involved. It listens on `127.0.0.1:7676` (`web-address`, `web-port`), so
make that reachable from your phone. With [Tailscale](https://tailscale.com)
on both, on the machine Greed runs on:

```bash
tailscale serve --bg 7676
```

and set the address it prints:

```luau
greed.option.set("web-url", "https://eris.tail1234.ts.net")
```

An ssh tunnel works too (`ssh -L 7676:127.0.0.1:7676 eris`), for a browser on
the machine you tunnel from.

## From anywhere

This is new and experimental. With `web-anywhere`, devices reach the page
over [iroh](https://www.iroh.computer): both ends connect out to a relay, so
there's no port to open and nothing to install on the phone.

The phone loads the page itself, which is only static files, from
[app.greed.rs](https://app.greed.rs) and then talks to your machine. To
host it yourself, run `crates/greed-iroh/build.sh` in Greed's source, put
the folder it makes on any https server and set `web-page` to its address.

- Everything between the phone and your machine is encrypted between those
  two. The relay sees which devices talk to which machine, from which
  addresses, when and how much. It can't read what they say, though how much
  can hint at it.
- The keys for that are agreed with X25519 and ML-KEM-768 together, so
  traffic someone records today should stay unreadable to a quantum computer
  later. What proves it's your machine (Ed25519) isn't post-quantum yet.
- Your machine isn't listed anywhere. The pairing link holds its public key
  and a relay, and a device still has to pair and sign in.
- Whoever hosts the page could change it, and the page acts as you. With
  app.greed.rs that's Greed's author and GitHub, which serves it.
  [built-from.txt](https://app.greed.rs/built-from.txt) says which commit
  it was built from.
- A link you didn't make can pair the phone with someone else's machine, and
  its agents would show among yours. The page asks before it adds another
  machine to the ones it has.
- The relay is Greed's own, in Helsinki. If it can't be reached, devices
  use one of [n0](https://n0.computer)'s in Germany, which are shared and
  meant for trying things out.
- `web-relay` sets others, like one you run yourself (`iroh-relay`), the
  one to use first in front:

  ```luau
  greed.option.set("web-relay", "https://relay.example.com https://eu1.relay.meshknit.com")
  ```

  Your machine is connected to all of them, and devices hear of a change
  the next time they connect. If you replace every relay at once, they
  can't find the machine any more and have to be paired again.

## Notifications

Tap Notify me above your agents, and allow notifications. From then on the hub
tells the phone when something new waits for you (an agent asks, a question
comes, a reminder goes off or a chat message is for you, if the phone may
see your chat) and the page isn't on screen.
This needs the page over https, as with `tailscale serve` or from
anywhere.

The notice says only "Something waits for you". It goes through your
browser's push service (Google's for Chrome and Android, Mozilla's for
Firefox, Apple's for Safari), which sees that Greed sent something and
nothing more; the page shows what it is. Greed sends to no other address.
Tap Notifying to turn them off. With several machines paired, it's on or off
for all of them, and each sends its own. That part is new and hasn't been
tried on many phones yet.

## Devices

| Command | |
|---|---|
| `:web-pair` | Pair a phone or browser |
| `:web-devices` | The paired devices, what each may see and when it was last seen; pick one to change that or let it go |

A new device sees your agents, your assistant and your todos. Your chat and
your mail are off until you turn them on for that device in `:web-devices`, and
you can turn the agents off too. Greed checks this on your machine, whatever the page
asks for. A device you change connects again by itself and shows what it may
see now.

One thing to keep in mind: a device that sees your agents can ask one of
them to read your chat or mail. So turning chat or mail off for it hides it,
but it doesn't keep it from someone who has the phone. Turn the agents off
too for that, or let the device go.

A paired device keeps a token that signs it in; Greed keeps only its hash,
in its data folder. Letting a device go closes its connections and it has
to be paired again. A device not seen for 60 days is let go by itself.

## Safety

A paired phone that sees your agents acts as you: it answers their
questions, allows their tool calls, starts new ones and changes your todos.
Let a lost phone go with `:web-devices`.

- The page listens on 127.0.0.1 only, unless you change `web-address`.
  Over plain http on a network anyone there can read the traffic and a
  device's token, so put `tailscale serve` or an ssh tunnel in front.
  `:web-pair` warns when it listens elsewhere.
- A connection is taken only from the page's own address: localhost,
  `web-address` or `web-url`. A site you visit can't reach it, even by
  pointing its own name at 127.0.0.1.
- A connection that doesn't sign in within 10 seconds is closed, and no
  more than 64 are served at once.
- A pairing code works once, for ten minutes, and stops working when you
  close `:web-pair`. It's in the link's `#`, so it never reaches a server's
  logs, and the page takes it out of the address once read.
- An agent in Greed asks you before running `:web-pair`, and its tools
  don't give it the code or the page's keys.

## Options

| Option | |
|---|---|
| `web-serve` | Serve the page from this machine's hub session (`false`) |
| `web-address` | Where it listens (`127.0.0.1`) |
| `web-port` | The port (`7676`) |
| `web-url` | The address devices reach it at, for the link `:web-pair` shows (empty: the address it listens on) |
| `web-anywhere` | Let paired devices reach it from anywhere, over iroh (`false`) |
| `web-page` | Where devices from anywhere load the page from (`https://app.greed.rs`) |
| `web-relay` | The iroh relays they connect through, the preferred one first (Greed's own, then n0's) |
| `web-iroh-program` | The `greed-iroh` to run (empty: the one that came with Greed) |
