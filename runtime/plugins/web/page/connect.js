// How the page reaches the hub: a WebSocket to the server the page came
// from. A device pairs once with a code from :web-pair (in the link's
// #pair=...), and signs in with the token it got from then on.

const TOKEN = "greed.token";

function stored() {
  try {
    return localStorage.getItem(TOKEN);
  } catch {
    return null;
  }
}

function store(token) {
  try {
    if (token) localStorage.setItem(TOKEN, token);
    else localStorage.removeItem(TOKEN);
  } catch {
    // A private window keeps nothing; the device pairs again next time.
  }
}

// The code in the link, taken out of the address so it isn't kept.
function takeCode() {
  const match = location.hash.match(/pair=([0-9a-f]+)/);
  if (!match) return null;
  history.replaceState(null, "", location.pathname);
  return match[1];
}

let code = takeCode();

/** Whether this browser can sign in: it's paired, or its link pairs it. */
export const paired = () => code !== null || stored() !== null;

/** Forgets the pairing, which the hub said no longer holds. */
export const forget = () => store(null);

/**
 * Connects and signs in as `name`. `heard(message)` is called with each
 * message, `closed()` once when the connection ends or can't be made.
 * Gives back `{ send(message), close() }` once messages can go, or null
 * after `closed()` when it can't connect.
 */
export function connect(name, heard, closed) {
  return new Promise((resolve) => {
    const scheme = location.protocol === "https:" ? "wss" : "ws";
    const socket = new WebSocket(`${scheme}://${location.host}/ws`);
    const send = (message) => socket.send(JSON.stringify(message));
    socket.addEventListener("open", () => {
      send(code ? { type: "pair", code, name } : { type: "hello", token: stored() });
      code = null;
      resolve({ send, close: () => socket.close() });
    });
    socket.addEventListener("message", ({ data }) => {
      const message = JSON.parse(data);
      if (message.type === "paired") store(message.token);
      heard(message);
    });
    socket.addEventListener("close", () => {
      closed();
      resolve(null);
    });
  });
}
