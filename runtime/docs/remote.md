# Agents from anywhere

You can talk to Greed's agents through Matrix, from your phone, a browser or
any other Matrix app. Type `/remote` in an agent's box and its session gets a
room of its own: write there to talk to it, answer its questions with a
reaction, and get a notification when it's done. Rooms go in a space for each
machine, so your Matrix app lists every session you followed, wherever it
runs. Greed only makes outgoing connections, to your homeserver, so nothing
has to reach your machine.

This is an experiment. It works, but it's a chat, so it looks like one.

## Setting it up

Greed talks to you from a Matrix account of its own, not yours: you don't get
notified of your own messages. Make one on your homeserver, like
`@greed:example.org`, and sign it in with `:chat` as you would any account.
Then tell Greed which account is its and which is you:

```luau
greed.option.set("remote-matrix-account", "@greed:example.org")
greed.option.set("remote-matrix-user", "@you:example.org")
```

It listens to `remote-matrix-user` only. Anyone else in a room is ignored.

## Following a session

`/remote` in an agent's box, or `:remote` in its transcript, follows that
session. Greed makes an encrypted room named after the project and the
session, in the space `Greed · MACHINE`, and invites you to both. Accept the
invites once and the room is there from then on. A session taken up again
later goes back to the same room.

`:remote-project` makes the project's own room. Writing there starts a new
session of Greed's own agent in that project, followed in a new room, with
what you wrote as its first message.

`:remote-stop` stops following a session. Its room stays.

## What a room shows

Each turn starts with your message. If you wrote it in Greed, the room shows
that too. Under it:

- A status line that changes as the agent works: what it runs, the end of
  what it's writing, and at the end how long it took. It doesn't notify you.
- The tool calls and whatever the agent said on the way, in a thread under
  your message, so the room stays readable. Open the thread for the details.
- The agent's answer, as an ordinary message once the turn is over. That's
  the one you get a notification for.

Writing streams in steps of a second or two, since each step is an edit of
the status line.

## Answering questions

A question the agent asks shows in the room itself and notifies you. React
to answer it:

| Reaction | Answer |
| --- | --- |
| 👍 (or ✅) | Allow this once |
| 🚀 | Always allow |
| 👎 (or ❌) | No |

To say no and what to do instead, write it as a message. That rejects the
question with your text, as writing in the box does in Greed. The question
changes to show what you chose.

`stop`, or 🛑 on any message, stops what the agent is doing.

## Limits

- Pictures you send don't reach the agent yet, and it can't send any.
- Long tool output is left out. A failed call shows its last lines.
- A room is followed by the Greed session the agent runs in. Following ends
  when that session does, and `/remote` starts it again.
- Anyone who can sign in to Greed's Matrix account can talk to your agents
  as you. Keep its password like any other.
