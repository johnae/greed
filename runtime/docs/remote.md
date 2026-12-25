# Agents from anywhere

You can talk to Greed's agents through Matrix, from your phone, a browser or
any other Matrix app. Type `/remote` in an agent's box and its session gets a
room of its own. Write there to talk to it, answer its questions with a
reaction, and get a notification when it's done.

Greed only makes outgoing connections to your homeserver, so nothing has to
reach your machine: no open ports, no VPN. Rooms are end-to-end encrypted.

This is still an experiment. It works, but expect some rough edges.

## Setting it up

Greed talks to you from a Matrix account of its own. It can't use yours,
since Matrix doesn't notify you of your own messages. You stay signed in as
yourself in Greed's chat, and Greed's account sits beside yours.

1. Make an account for Greed on your homeserver, like `@greed:example.org`.
   One is enough, however many machines you have.
2. Sign it in with `:chat-login`, as you would any account. If your server uses
   single sign-on, do that in a private browser window logged in as Greed's
   account, so your own login isn't picked up.
3. Tell Greed which account is its and which is you, in your config:

   ```luau
   greed.option.set("remote-matrix-account", "@greed:example.org")
   greed.option.set("remote-matrix-user", "@you:example.org")
   ```

4. Type `/remote` in an agent's box.
5. Accept the two invites in your Matrix app: one for your machine's space,
   one for the session's room. The space is only asked once.

From then on, writing in the room goes to the agent.

Greed listens to `remote-matrix-user` only. Anyone else in a room is
ignored, and so are their reactions.

## Commands

In Greed:

| Command | What it does |
| --- | --- |
| `/remote`, `:remote` | Follows the session in a Matrix room, made the first time |
| `:remote-stop` | Stops following it, also when it's taken up again. The room stays |
| `:remote-project` | Makes the project's room, where writing starts a new session |
| `/rename NAME`, `:agent-rename` | Names the session, and its room with it |

In a session's room:

| You write or react | What happens |
| --- | --- |
| Any message | Goes to the agent, as if you typed it in its box |
| An image, with or without a caption | Goes to the agent as if you pasted it there, with the caption as your message |
| `stop`, or 🛑 on any message | Stops what the agent is doing |
| `!model opus`, `!effort high`, `!mode plan` | Switches the session's model, effort or mode, as `/model` and the others do in its box |
| `!model` (without one) | Lists what there is to pick |
| `!help` | Lists the commands that work from the room |
| 👍 or ✅ on a question | Allows it once |
| 🚀 on a question | Always allows it |
| 👎 or ❌ on a question | Says no |
| A message while it asks | Says no, with what to do instead |

Commands start with `!` because Matrix apps keep `/` for their own (Element
asks before sending an unknown one; if you send it anyway, it works too).
`!auto`, `!compact` and `!rename NAME` work as well. Those that open
something in Greed, like `/resume`, don't; the room says so. A `!word` that
isn't one of them goes to the agent as you wrote it.

"Always" means what the agent offers: Claude Code's "always allow" is for
that kind of call for the rest of the session. A question with no such
choice, like a risky call through Greed's own tools, takes 🚀 as allowing
it once. The question in the room lists the reactions it takes.

Writing in the project's room starts a new session of Greed's own agent in
that project, followed in a room of its own, with your message as its first.

## What a room shows

Each turn starts with your message. If you wrote it in Greed, the room shows
that too, along with any images you pasted. Under it:

- A status line that changes as the agent works: what it runs, how long
  the turn has gone (every 30 seconds), the end of what it's writing, and
  at the end how long it took. It doesn't notify you. While something the
  agent left running in the background goes on, the line says so, also
  after the turn is done.
- While the agent works, Greed's account shows as typing in the room, the
  way your Matrix app shows anyone writing. It stops while a question waits
  for you.
- What the agent says on the way, in the room as quiet messages, so you see
  it's getting somewhere. The tool calls go in a thread under your message,
  so the room stays readable. Open the thread for the details.
- When work left in the background ends, a line in the room says how it
  went.
- The agent's answer, as an ordinary message once the turn is over. That's
  the one you get a notification for. When the agent woke by itself (a
  timer, a check, a command it left running), the answer comes quietly
  instead, so checks don't ping you each time.
- What the agent tells you with `notify`, like `🔔 CI is green`, as a
  message that does notify you. See
  [Being told when it matters](agents.md#being-told-when-it-matters).
- Questions, in the room itself, so they notify you too. Once answered, the
  question changes to show what you chose.

Writing streams in steps of a second or two, since each step is an edit of
the status line.

## Names

A room is named after its session: the project, then the session's title,
like `greed · Fix the flaky bridge test`. That's the first line of what you
asked until the agent answers, then a short title a model writes for the
conversation (see [the session list](agents.md#the-session-list)), so two
rooms started the same way end up with names that tell them apart. Greed's account takes
the same name in that room, so its messages read as from that session.

`/rename` in Greed names the session, and the room follows. Naming the room
in your Matrix app names the session too. The project in front is left out
of the session's name, and the room keeps the name you gave it.

## Several machines

Sign Greed's account in with `:chat-login` on each machine. Each gets a device of
its own; don't copy its login or store between machines.

Rooms go in a space for each machine, `Greed · MACHINE`, so your Matrix app
lists every session you followed, wherever it runs. A session you followed is
followed again in the same room once you take it up again (`/resume`), until
you `:remote-stop` it.

## When it doesn't work

- **No invite.** Check `:chat` shows Greed's account signed in, and that
  `remote-matrix-account` is spelled the way `:chat` shows it.
- **It ignores what you write.** `remote-matrix-user` has to be your full
  Matrix id, like `@you:example.org`, the account you write from.
- **No notifications.** Check `remote-matrix-account` isn't your own
  account. Notifications come for the answer and for questions, not for the
  status line or the thread.
- **The room stopped answering.** Following ends when the Greed session the
  agent runs in does. Take the agent up again with `/resume` and it goes on in
  the same room. What you wrote there meanwhile didn't reach it.

## Limits

- The agent can't post images of its own in the room yet. Yours work: an
  image you send in the room reaches the agent, and one you paste in Greed
  shows in the room.
- Long tool output is left out. A failed call shows its last lines.
- Anyone who can sign in to Greed's Matrix account can talk to your agents
  as you. Keep its password like any other.
