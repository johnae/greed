// How the page reaches the hub: a WebSocket to the server the page came
// from, or iroh to the machine this browser paired with from anywhere. A
// device pairs once with a code from :web-pair (in the link's #pair=...),
// and signs in with the token it got from then on.

import { keep, kept } from "./dom.js";

// Inside another site's page, that site could have you tap what you don't
// see. Greed's own server forbids it in a header; not every host can.
if (window.top !== window) throw new Error("Greed's page doesn't show inside another");

const TOKEN = "greed.token";
// The machine and its relay, for a browser that reaches it over iroh.
const MACHINE = "greed.machine";

// What the link says, taken out of the address so it isn't kept: the code,
// and from anywhere the machine.
function takeLink() {
  const said = new URLSearchParams(location.hash.slice(1));
  const [code, machine, relay] = ["pair", "machine", "relay"].map((name) => said.get(name));
  if (!code) return null;
  history.replaceState(null, "", location.pathname);
  const far = machine && relay ? { machine, relay } : null;
  // Anyone can send a link, and what's typed here goes to the machine in it.
  const known = JSON.parse(kept(MACHINE));
  if (far && known && known.machine !== machine
    && !confirm("This link pairs this browser with another machine, instead of the one it knows. Only go on if you made the link.")) return null;
  return { code, far };
}

// The link's, until its code is used.
let link = takeLink();

/** Whether this browser can sign in: it's paired, or its link pairs it. */
export const paired = () => link !== null || kept(TOKEN) !== null;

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
  const far = link ? link.far : JSON.parse(kept(MACHINE));
  const first = link ? { type: "pair", code: link.code, name } : { type: "hello", token: kept(TOKEN) };
  const took = (text) => {
    const message = JSON.parse(text);
    if (message.type === "paired") {
      keep(TOKEN, message.token);
      keep(MACHINE, far && JSON.stringify(far));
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

// iroh in this browser, by relay, started once it's needed: it's bigger
// than the rest of the page.
const started = new Map();

function irohAt(relay) {
  if (!started.has(relay)) {
    const starting = (async () => {
      const module = await import("./greed_iroh.js");
      await module.default();
      return module.Browser.start(relay);
    })();
    started.set(relay, starting);
    starting.catch(() => started.delete(relay));
  }
  return started.get(relay);
}

// Ends the connection over iroh, while there is one.
let hangUp = null;

const overIroh = ({ machine, relay }) => async (first, took, closed) => {
  let line;
  try {
    line = await (await irohAt(relay)).connect(machine, first);
  } catch {
    closed();
    return null;
  }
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
