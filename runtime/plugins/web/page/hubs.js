// The hubs of the machines this browser is paired with: a connection to each,
// and what they say put together, so the page shows them as one. They don't
// know of each other. What a hub names (an agent, a question, a project)
// gets the hub's id in front here, so what's sent about it goes back there.

import { connect, idOf, keepPairing, pairingOf, pairings, takeLink, watchPairings } from "./connect.js";

// By id: `{ id, name, link, send, connecting, signedIn, retry, timer, since, status,
// problem, sees }`, `link` being the one that pairs it until its code is used,
// `since` when the connection went, `status` what the hub last said it has and
// `sees` what it lets this device see.
const hubs = new Map();
let name = "";
let heard = null;
let changed = null;
// The hub of the agent that's open.
let followed = null;

// How long a hub may be gone before what it has shows as out of reach: a
// phone comes back to dead connections all the time.
const GRACE = 10000;

const NAMED = ["agent", "place", "ask", "key", "opens"];

/** The id of the hub `key` is from. */
export function hubOf(key) {
  const id = String(key).split("|", 1)[0];
  // One from before there were several has none.
  return hubs.has(id) ? id : hubs.keys().next().value;
}

function post(id, message) {
  const hub = hubs.get(id);
  if (!hub?.signedIn) return false;
  const { hub: _, ...own } = message;
  for (const field of NAMED) {
    if (typeof own[field] === "string" && own[field].startsWith(`${id}|`)) own[field] = own[field].slice(id.length + 1);
  }
  hub.send(own);
  return true;
}

/**
 * Sends `message` to the hub it's for: the one of the agent, place or
 * question it names, the one it says as `hub`, or else the one of the agent
 * that's open. False when that can't be reached now.
 */
export function send(message) {
  const about = message.place ?? message.ask ?? message.agent;
  const id = about !== undefined ? hubOf(about) : message.hub ?? followed;
  if (message.type === "open" && followed !== id) {
    // Each hub follows one agent for the page, and knows nothing of the others.
    if (followed) post(followed, { type: "close" });
    followed = id;
  } else if (message.type === "close") followed = null;
  return post(id, message);
}

/** Sends `message` to every hub that can be reached; false when none can. */
export const sendAll = (message) => [...hubs.keys()].filter((id) => post(id, message)).length > 0;

// `message` from hub `id` as the page has it.
function tagged(id, message) {
  const keyed = (one) => (one.key ? { ...one, key: `${id}|${one.key}` } : one);
  if (message.type === "status") {
    const machines = message.machines.map((machine) => ({
      ...machine,
      hub: id,
      sessions: machine.sessions.map((session) => ({
        ...keyed(session), agents: session.agents.map(keyed), asking: session.asking.map(keyed),
      })),
    }));
    return { ...message, hub: id, machines };
  }
  const now = { ...message, hub: id };
  for (const field of NAMED) if (typeof now[field] === "string") now[field] = `${id}|${now[field]}`;
  if (message.type === "projects") now.projects = message.projects.map(keyed);
  return now;
}

const isAway = (hub) => !hub.signedIn && Date.now() - hub.since > GRACE;

/** What each hub is called and how it is, in the order they were paired. */
export const list = () => [...hubs.values()].map((hub) => ({
  id: hub.id,
  name: hub.name ?? "a machine",
  live: hub.signedIn,
  away: isAway(hub),
  problem: hub.problem,
  // What's on it that this device may not see.
  hidden: ["chat", "mail"].filter((area) => hub[area] && hub.sees?.[area] === false),
}));

/**
 * Whether hub `id`, or without one any hub, lets this device see `area`:
 * "agents", "chat", "mail". An older hub, or one not heard from yet, shows its agents.
 */
export function sees(area, id) {
  const all = id === undefined ? [...hubs.values()] : [hubs.get(id)].filter(Boolean);
  return all.some((hub) => (hub.sees ? hub.sees[area] === true : area === "agents"));
}

// Whether `a` and `b` are one machine; older hubs only say what it's called.
const same = (a, b) => (a.id && b.id ? a.id === b.id : a.name === b.name);

/** Whether `a` and `b` are one agent, through whichever hub. */
export const isSame = (a, b) => a.slice(a.indexOf("|") + 1) === b.slice(b.indexOf("|") + 1);

/**
 * Every machine the hubs know, once: as its own hub says it, else as another
 * does, and by one that can be reached rather than one that can't (`away`).
 * The paired ones come first.
 */
export function machines() {
  // The hub of the agent that's open goes first, so its chat stays there.
  const order = [...hubs.values()].sort((a, b) => (b.id === followed) - (a.id === followed));
  const said = order.filter((hub) => hub.status).flatMap((hub) => (
    hub.status.machines.map((machine) => ({ ...machine, away: isAway(hub) }))
  ));
  const all = [];
  for (const away of [false, true]) {
    for (const here of [true, false]) {
      for (const machine of said) {
        if (machine.away !== away || machine.here !== here) continue;
        // Two paired ones are never the same, whatever they're called.
        if (!all.some((other) => !(here && other.here) && same(other, machine))) all.push(machine);
      }
    }
  }
  const at = [...hubs.keys()];
  return all.sort((a, b) => b.here - a.here || (a.here ? at.indexOf(a.hub) - at.indexOf(b.hub) : a.name.localeCompare(b.name)));
}

/** The colours of the editor on the first machine that says some. */
export function colors() {
  const all = [...hubs.values()].filter((hub) => hub.status?.colors);
  return (all.find((hub) => hub.signedIn) ?? all[0])?.status.colors;
}

function took(hub, message) {
  if (hubs.get(hub.id) !== hub) return;
  if (message.type === "paired" || message.type === "welcome") {
    hub.signedIn = true;
    hub.problem = null;
    hub.sees = message.sees ?? null;
    hub.chat = message.chat === true;
    hub.mail = message.mail === true;
  } else if (message.type === "status") {
    hub.status = tagged(hub.id, message);
    const called = message.machines.find((machine) => machine.here)?.name;
    const pairing = pairingOf(hub.id);
    hub.name = called ?? hub.name;
    if (pairing && called && pairing.name !== called) keepPairing(hub.id, { ...pairing, name: called });
    changed();
    return;
  } else if (message.type === "error" && (message.kind === "unpaired" || message.kind === "refused")) {
    hub.problem = message.message;
  }
  heard(tagged(hub.id, message));
}

function lost(hub) {
  hub.send = null;
  hub.close = null;
  hub.connecting = false;
  if (hub.signedIn) hub.since = Date.now();
  hub.signedIn = false;
  if (hubs.get(hub.id) !== hub) return;
  // Let go there, or a link that didn't pair.
  if (!pairingOf(hub.id) && !hub.link) drop(hub);
  else {
    clearTimeout(hub.timer);
    hub.timer = setTimeout(() => reach(hub), hub.retry);
    hub.retry = Math.min(hub.retry * 2, 30000);
    setTimeout(changed, GRACE + 100);
  }
  changed();
}

function drop(hub) {
  clearTimeout(hub.timer);
  hubs.delete(hub.id);
  // Not at once, which would cut off what was just sent.
  setTimeout(() => hub.close?.(), 1000);
  if (followed === hub.id) followed = null;
}

async function reach(hub) {
  if (hub.send || hub.connecting || hubs.get(hub.id) !== hub) return;
  const to = hub.link ?? pairingOf(hub.id);
  if (!to) return;
  hub.connecting = true;
  const made = await connect(to, name, (message) => took(hub, message), () => lost(hub));
  if (!made) return;
  hub.send = made.send;
  hub.close = made.close;
  // Forgotten meanwhile.
  if (hubs.get(hub.id) !== hub) return made.close();
  // Its code works once.
  hub.link = null;
  hub.connecting = false;
  hub.retry = 1000;
}

function add(id, link) {
  const hub = { id, name: pairingOf(id)?.name, link, send: null, connecting: false, signedIn: false, retry: 1000, since: Date.now(), status: null, problem: null, sees: null };
  hubs.set(id, hub);
  setTimeout(changed, GRACE + 100);
  reach(hub);
}

// Goes by the pairings kept, which another tab may have changed.
function follow() {
  const known = pairings().map(idOf);
  for (const hub of [...hubs.values()]) if (!known.includes(hub.id) && !hub.link) drop(hub);
  for (const id of known) if (!hubs.has(id)) add(id, null);
}

/** Forgets the pairing with the machine of hub `id`. */
export function forget(id) {
  keepPairing(id, null);
  const hub = hubs.get(id);
  if (hub) drop(hub);
  changed();
}

/**
 * Connects to every machine as `device`. `onHeard(message)` gets what they
 * say, with the `hub` it's from; `onChanged()` is called when the machines,
 * or which can be reached, changed.
 */
export function start(device, onHeard, onChanged) {
  name = device;
  heard = onHeard;
  changed = onChanged;
  const link = takeLink();
  // In the order they were paired, a new one last.
  for (const id of pairings().map(idOf)) add(id, link && idOf(link) === id ? link : null);
  if (link && !hubs.has(idOf(link))) add(idOf(link), link);
  watchPairings(() => {
    follow();
    changed();
  });
  // Back from the background, look again at once rather than at the next try.
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState !== "visible") return;
    for (const hub of hubs.values()) {
      clearTimeout(hub.timer);
      reach(hub);
    }
  });
  changed();
}
