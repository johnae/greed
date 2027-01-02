# How the phone connects

You scan a code, and a page on a public website shows the agents on your own machine. It
looks a bit like magic, so here's what happens in between, who sees what, and what you have
to trust.

The short version:

- [app.greed.rs](https://app.greed.rs) hands out the page's code and nothing else. What the
  page shows goes between your phone and your machine, and never to that site.
- The code you scan holds your machine's public key. Your phone talks only to the machine
  that can prove it has the other half, and everything between the two is encrypted.
- They meet at a relay, which passes on bytes it can't read.
- You do have to trust whoever publishes the page. That's me and GitHub, or you if you
  [host it yourself](#the-page-itself).

This is about `web-anywhere`. Without it your own Greed serves the page
[over your own network](phone.md#over-your-own-network), and there's no app.greed.rs and no
relay.

## The parts

```text
                app.greed.rs
                     │ the page's code, over https
                     ▼
              your phone's browser              your machine
                     │                               │
                     └──────────► relay ◄────────────┘
                       encrypted from end to end
```

Your machine and your phone both connect out to the relay, and it passes on what they send
each other. That's why you don't open a port, and why the phone needs no app and no VPN. A
browser can't be reached directly, so it always goes through the relay.

The connection is [iroh](https://www.iroh.computer)'s, which runs in the page as
WebAssembly. Greed adds no encryption of its own.

## Pairing, step by step

1. The first time `web-anywhere` is on, Greed makes a key pair for your machine. The secret
   half stays in Greed's data folder, in a file only you can read. The public half is what
   the machine is known by.
2. `:web-pair` makes a one-time code, 128 random bits, and shows a link with it as a QR code:

   ```text
   https://app.greed.rs/#machine=PUBLIC-KEY&relay=RELAY&pair=CODE
   ```

3. Your phone opens the link. Browsers don't send what's after the `#`, so the site sees
   that someone loaded the page and nothing of the key or the code. The page reads them and
   takes them out of the address.
4. The page connects to the relay and asks for the machine with that public key.
5. The two set up an encrypted connection (TLS 1.3, over QUIC). Your machine signs its part
   with its secret key, and the browser checks that against the public key from the link. If
   it doesn't match, it stops there.
6. Only then does the page send the code. Your machine checks it, uses it up, and gives the
   browser a token of its own: 256 random bits. The browser keeps it together with the
   machine's key, and Greed keeps only a hash of it.

From then on the phone does 4 and 5 again each time and signs in with its token. The machine
is checked first every time, so the token never goes to another one.

Step 5 is what makes it private. The key went from your screen to your phone's camera, so
the relay never had a chance to swap it for its own. It's like having a server's ssh host key
before you connect the first time.

## Who sees what

| | Sees | Doesn't see |
|---|---|---|
| app.greed.rs (GitHub) | That your address loaded the page, and when | Your machines, the link's key and code, anything the page shows |
| The relay (mine, unless you set another) | The addresses of both ends, your machine's public key, when they talk and how much | What they say |
| The push service, with notifications on | That Greed sent something, and when | What it's about: it says only "Something waits for you" |

How much is sent and when can hint at what you're doing. The relay could also refuse to pass
anything on, and then the phone tries the next one.

Traffic someone records today should stay unreadable later too. The keys are made anew for
each connection, and agreed with X25519 and ML-KEM-768 together, so a future quantum computer
shouldn't help either. What proves it's your machine (Ed25519) isn't post-quantum yet.

## What you trust

### The page itself

This is the big one. The page acts as you once you've paired, so whoever can change its code
could do that too, and no encryption between phone and machine helps against it. With
app.greed.rs that's me, and GitHub, which builds and serves it.

What's done about it:

- It's built from Greed's public source by
  [a workflow anyone can read](https://github.com/johnae/greed-app), with its tools pinned to
  exact versions. It only runs when I start it by hand.
- [built-from.txt](https://app.greed.rs/built-from.txt) says which commit is live.
- Each build's log lists the hash of every file, in
  [the workflow's runs](https://github.com/johnae/greed-app/actions), so you can compare one
  with what you get:

  ```bash
  curl -s https://app.greed.rs/app.js | sha256sum
  ```

- The page loads no code from anywhere else, and tells the browser to run none.

Comparing shows that you got what GitHub built. It can't promise what the site sends next
time. If that's not enough, host the page yourself: run `crates/greed-iroh/build.sh` in
Greed's source, put the folder it makes on any https server, and set `web-page` to its
address. Then I'm out of it, except for having written Greed.

### Your phone

The token is in the browser's storage for the page. Someone with your unlocked phone is you,
as far as Greed can tell. What each device may see is set on your machine with
`:web-devices`, and so is letting one go ([Devices](phone.md#devices)).

### Greed and iroh

Nobody outside the project has audited how Greed does this. It's also new, so if you find
something wrong with it I'd like to know.

## What if

**Someone else scans the code?** It works once, so either you or they get in. If your phone
says the code was used already, look in `:web-devices` and let go of the one you don't know.
The code stops working after ten minutes, or when you close `:web-pair`.

**Someone sends you a link?** It would pair your phone with their machine, and what you type
to its agents goes to them. The page asks before it adds another machine to the ones you have.
Only open links you made yourself.

**You lose the phone?** Let it go in `:web-devices`. Its connections close and its token stops
working. A device that isn't seen for 60 days is let go by itself.

**The relay is broken into?** They'd see what the relay sees: addresses, times and amounts.
They can't read anything or pose as your machine. You can also
[run your own](phone.md#from-anywhere).

**Someone copies your machine's secret key?** Then they could pose as it to your phone. They'd
have had to read your files to get it, so you have bigger problems, but to get a new one:
turn `web-anywhere` off, delete `web-iroh-key.json` in Greed's data folder (usually
`~/.local/share/greed`), turn it on again, forget the machine on the page and pair again.
