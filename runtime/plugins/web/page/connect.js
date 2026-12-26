// How the page reaches the hub: a WebSocket to the server the page came
// from, or iroh to the machine this browser paired with from anywhere. A
// device pairs once with a code from :web-pair (in the link's #pair=...),
// and signs in with the token it got from then on.

import { keep, kept } from "./dom.js";

// Inside another site's page, that site could have you tap what you don't
// see. Greed's own server forbids it in a header; not every host can.
if (window.top !== window) throw new Error("Greed's page doesn't show inside another");

const TOKEN = "greed.token";
// The machine and its relays, for a browser that reaches it over iroh.
const MACHINE = "greed.machine";

// What the link says, taken out of the address so it isn't kept: the code,
// and from anywhere the machine.
function takeLink() {
  const said = new URLSearchParams(location.hash.slice(1));
  const [code, machine, relay] = ["pair", "machine", "relay"].map((name) => said.get(name));
  if (!code) return null;
  history.replaceState(null, "", location.pathname);
  // The machine says its other relays once this browser signed in.
  const far = machine && relay ? { machine, relays: [relay] } : null;
  // Anyone can send a link, and what's typed here goes to the machine in it.
  const known = knownMachine();
  if (far && known && known.machine !== machine
    && !confirm("This link pairs this browser with another machine, instead of the one it knows. Only go on if you made the link.")) return null;
  return { code, far };
}

// The link's, until its code is used.
let link = takeLink();

/** Whether this browser can sign in: it's paired, or its link pairs it. */
export const paired = () => link !== null || kept(TOKEN) !== null;

// The machine this browser paired with from anywhere, or null. The first
// ones were kept with a single relay.
function knownMachine() {
  const known = JSON.parse(kept(MACHINE));
  return known && { machine: known.machine, relays: known.relays ?? [known.relay] };
}

/** Forgets the pairing, which the hub said no longer holds. */
export function forget() {
  keep(TOKEN, null);
  keep(MACHINE, null);
}

/**
 * Connects and signs in as `name`. `heard(message)` is called with each
 * message, `closed()` once when the connection ends or can't be made.
 * Gives back `{ send(message) }` once messages can go, or null
 * after `closed()` when it can't connect.
 */
export async function connect(name, heard, closed) {
  const far = link ? link.far : knownMachine();
  const first = link ? { type: "pair", code: link.code, name } : { type: "hello", token: kept(TOKEN) };
  const took = (text) => {
    const message = JSON.parse(text);
    if (message.type === "paired") keep(TOKEN, message.token);
    if (message.type === "paired" || message.type === "welcome") {
      // Without `far`, a machine it paired with before is forgotten.
      keep(MACHINE, far && JSON.stringify({ machine: far.machine, relays: message.relays ?? far.relays }));
    }
    heard(message);
  };
  const reach = far ? overIroh(far) : overSocket;
  const send = await reach(JSON.stringify(first), took, closed);
  return send && { send: (message) => send(JSON.stringify(message)) };
}

function overSocket(first, took, closed) {
  return new Promise((resolve) => {
    const scheme = location.protocol === "https:" ? "wss" : "ws";
    const socket = new WebSocket(`${scheme}://${location.host}/ws`);
    socket.addEventListener("open", () => {
      socket.send(first);
      link = null;
      resolve((text) => socket.send(text));
    });
    socket.addEventListener("message", ({ data }) => took(data));
    socket.addEventListener("close", () => {
      closed();
      resolve(null);
    });
  });
}

// iroh in this browser, loaded once it's needed: it's bigger than the rest
// of the page.
async function loadIroh() {
  const module = await import("./greed_iroh.js");
  await module.default();
  return module.Browser;
}

// What's been started, by relay.
const started = new Map();

function irohAt(relay, Browser) {
  if (!started.has(relay)) {
    const starting = Browser.start(relay);
    started.set(relay, starting);
    starting.catch(() => started.delete(relay));
  }
  return started.get(relay);
}

// How long a relay has to reach the machine before the next is tried too.
const HEAD_START = 3000;

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// A line to the machine through the first of its relays that gets there. They
// come in the order the machine prefers them, each tried once the one before
// failed or used up its head start.
async function dial({ machine, relays }) {
  const Browser = await loadIroh();
  let reached = null;
  const reach = async (relay) => {
    const line = await (await irohAt(relay, Browser)).connect(machine);
    if (reached) {
      line.close();
      throw new Error("reached through another relay");
    }
    reached = line;
    return line;
  };
  const tries = [];
  for (const relay of relays) {
    const attempt = reach(relay);
    tries.push(attempt);
    // An earlier one may still get there while this one is tried.
    await Promise.race([attempt, Promise.any(tries), wait(HEAD_START)]).catch(() => {});
    if (reached) return reached;
  }
  return Promise.any(tries);
}

// Ends the connection over iroh, while there is one.
let hangUp = null;

const overIroh = (far) => async (first, took, closed) => {
  let line;
  try {
    line = await dial(far);
  } catch {
    closed();
    return null;
  }
  line.send(first);
  link = null;
  const end = () => {
    if (hangUp !== end) return;
    hangUp = null;
    line.close();
    closed();
  };
  hangUp = end;
  // Once whoever connects can send.
  setTimeout(async () => {
    try {
      for (let text = await line.next(); text !== undefined; text = await line.next()) {
        if (hangUp === end) took(text);
      }
    } catch { /* However it ended, it did. */ }
    end();
  });
  return (text) => line.send(text);
};

// A phone that slept comes back with a connection that's likely dead and
// takes a while to find out, so it makes a new one at once.
const SLEPT = 20000;
let hiddenAt = null;
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "hidden") hiddenAt = Date.now();
  else if (hiddenAt !== null && Date.now() - hiddenAt > SLEPT) hangUp?.();
});
