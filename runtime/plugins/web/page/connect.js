// Reaching one machine's hub: a WebSocket to the server the page came from,
// or iroh to a machine this browser paired with from anywhere. A device pairs
// once with a code from :web-pair (in the link's #pair=...), and signs in with
// the token it got from then on. hubs.js holds a connection to each.

import { keep, kept } from "./dom.js";

// Inside another site's page, that site could have you tap what you don't
// see. Greed's own server forbids it in a header; not every host can.
if (window.top !== window) throw new Error("Greed's page doesn't show inside another");

// The machines this browser is paired with, oldest first, each `{ token, name }`
// and for one reached over iroh its `machine` and `relays`. A token is kept
// with its machine, so it goes to no other.
const PAIRINGS = "greed.pairings";
// How the only one was kept before there could be several.
const PAIRING = "greed.pairing";
const TOKEN = "greed.token";
const MACHINE = "greed.machine";

function parsed(name) {
  try {
    return JSON.parse(kept(name));
  } catch {
    return null;
  }
}

function before() {
  const one = parsed(PAIRING);
  if (one) return one;
  const token = kept(TOKEN);
  if (!token) return null;
  const far = parsed(MACHINE);
  // The first ones were kept with a single relay.
  return far ? { token, machine: far.machine, relays: far.relays ?? [far.relay] } : { token };
}

/** The pairings kept. */
export function pairings() {
  const now = parsed(PAIRINGS);
  if (Array.isArray(now)) return now;
  const one = before();
  // Its notices came through the page's own service worker (push.js).
  return one ? [{ ...one, first: true }] : [];
}

/** What a pairing is known by: its machine's key, or "here" for the page's own server. */
export const idOf = (pairing) => pairing.machine ?? "here";

/** The pairing known by `id`, if there is one. */
export const pairingOf = (id) => pairings().find((one) => idOf(one) === id);

/** Keeps `now` as the pairing known by `id`, or forgets it when it's null. */
export function keepPairing(id, now) {
  const all = pairings();
  const at = all.findIndex((one) => idOf(one) === id);
  if (at < 0) {
    if (now) all.push(now);
  } else if (now) all[at] = now;
  else all.splice(at, 1);
  keep(PAIRINGS, JSON.stringify(all));
  for (const old of [PAIRING, TOKEN, MACHINE]) keep(old, null);
}

/** Calls `changed()` when another tab paired or forgot a machine. */
export function watchPairings(changed) {
  window.addEventListener("storage", ({ key }) => {
    if (key === PAIRINGS || key === null) changed();
  });
}

/**
 * What the link the page was opened with says, taken out of the address so
 * it isn't kept: `{ code }`, and from anywhere the `machine` and its `relays`.
 */
export function takeLink() {
  const said = new URLSearchParams(location.hash.slice(1));
  const [code, machine, relay] = ["pair", "machine", "relay"].map((name) => said.get(name));
  if (!code) return null;
  history.replaceState(null, "", location.pathname);
  const known = pairings();
  // One without a machine is for the page that machine serves itself.
  if (!machine || !relay) return known.some((one) => one.machine) ? null : { code };
  // Anyone can send a link, and what's typed here goes to the machine in it.
  if (known.length > 0 && !known.some((one) => idOf(one) === machine)
    && !confirm("This link adds another machine to this page. Only go on if you made the link.")) return null;
  // The machine says its other relays once this browser signed in.
  return { code, machine, relays: [relay] };
}

/**
 * Connects to the machine of `to`, a pairing or a link, and signs in as
 * `name`. `heard(message)` is called with each message, `closed()` once when
 * the connection ends or can't be made. Gives back `{ send(message), close() }`
 * once messages can go, or null after `closed()` when it can't connect.
 */
export async function connect(to, name, heard, closed) {
  const id = idOf(to);
  const pairing = to.code !== undefined;
  let token = to.token;
  let signedIn = false;
  // Another tab may have paired anew meanwhile, which isn't this one's to change.
  const current = () => pairingOf(id)?.token === token;
  const took = (text) => {
    const message = JSON.parse(text);
    if (!signedIn && message.type !== "error") {
      // Until it answers what it was sent, nothing else counts. Only a
      // machine that took the code replaces an earlier pairing with it.
      if (message.type !== (pairing ? "paired" : "welcome")) return;
      signedIn = true;
      if (pairing) token = message.token;
      if (pairing || current()) {
        const now = { ...pairingOf(id), token };
        if (to.machine) Object.assign(now, { machine: to.machine, relays: message.relays ?? to.relays });
        keepPairing(id, now);
      }
    }
    // A code that didn't work leaves an earlier pairing as it was.
    if (message.type === "error" && message.kind === "unpaired" && token && current()) keepPairing(id, null);
    heard(message);
  };
  const first = pairing ? { type: "pair", code: to.code, name } : { type: "hello", token };
  const line = await (to.machine ? overIroh(to) : overSocket)(JSON.stringify(first), took, closed);
  return line && { send: (message) => line.send(JSON.stringify(message)), close: line.close };
}

function overSocket(first, took, closed) {
  return new Promise((resolve) => {
    const scheme = location.protocol === "https:" ? "wss" : "ws";
    const socket = new WebSocket(`${scheme}://${location.host}/ws`);
    socket.addEventListener("open", () => {
      socket.send(first);
      resolve({ send: (text) => socket.send(text), close: () => socket.close() });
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

// What ends each connection over iroh there is.
const hangUps = new Set();

const overIroh = (far) => async (first, took, closed) => {
  let line;
  try {
    line = await dial(far);
  } catch {
    closed();
    return null;
  }
  line.send(first);
  const end = () => {
    if (!hangUps.delete(end)) return;
    line.close();
    closed();
  };
  hangUps.add(end);
  // Once whoever connects can send.
  setTimeout(async () => {
    try {
      for (let text = await line.next(); text !== undefined; text = await line.next()) {
        if (hangUps.has(end)) took(text);
      }
    } catch { /* However it ended, it did. */ }
    end();
  });
  return { send: (text) => line.send(text), close: end };
};

// A phone that slept comes back with connections that are likely dead and
// take a while to find out, so it makes new ones at once.
const SLEPT = 20000;
let hiddenAt = null;
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "hidden") hiddenAt = Date.now();
  else if (hiddenAt !== null && Date.now() - hiddenAt > SLEPT) for (const end of [...hangUps]) end();
});
