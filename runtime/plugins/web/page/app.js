// The web page: connects to your machines (hubs.js) and shows your agents on
// every machine, your todos, and the machines. Opening an agent is chat.js,
// starting one start.js.

import * as asks from "./asks.js";
import * as chat from "./chat.js";
import { $, ago, basename, button, el, keep, kept, mark, onMachine, tell, tilde } from "./dom.js";
import { pairingOf } from "./connect.js";
import * as hubs from "./hubs.js";
import * as push from "./push.js";
import * as start from "./start.js";
import * as todos from "./todos.js";

function deviceName() {
  const agent = navigator.userAgent;
  const system = /Android/.test(agent) ? "Android" : /iPhone|iPad/.test(agent) ? "iPhone"
    : /Mac/.test(agent) ? "Mac" : /Linux/.test(agent) ? "Linux" : /Windows/.test(agent) ? "Windows" : "a device";
  const browser = /Firefox/.test(agent) ? "Firefox" : /Edg\//.test(agent) ? "Edge"
    : /Chrome/.test(agent) ? "Chrome" : /Safari/.test(agent) ? "Safari" : "a browser";
  return `${browser} on ${system}`;
}

// How the connections go, at the end of the status line: with an agent open,
// the machine it's on; else the machine, or how many of them are there.
function showLink(machines) {
  const all = hubs.list();
  const live = all.filter((hub) => hub.live);
  const open = chat.current() && all.find((hub) => hub.id === hubs.hubOf(chat.current()));
  const there = open ? open.live : live.length > 0;
  let text = "reconnecting";
  if (all.length === 0) text = "not paired";
  else if (all.length === 1 && all[0].problem) text = "refused";
  else if (there && open) text = chat.machine() || open.name;
  else if (there && all.length === 1) text = machines.find((machine) => machine.here)?.name || "connected";
  else if (there) text = `${live.length} of ${all.length}`;
  $("link").textContent = text;
  $("link").title = all.length > 1 ? `${live.length} of ${all.length} machines connected` : "";
  $("link").classList.toggle("live", there);
}

function showPairing(problem) {
  document.body.dataset.view = "pair";
  tell("problem", problem);
}

// The colours -----------------------------------------------------------
//
// The theme the editor uses, kept so the page opens in it next time; the
// stylesheet's own until one is known.

const COLORS = ["bg", "text", "raised", "high", "sunk", "rule", "accent", "idle", "host", "you", "working", "waiting", "done", "failed", "glow"];

// Whether `colors` are colours for the page, and nothing else.
const wearable = (colors) => colors?.bg !== undefined
  && Object.entries(colors).every(([name, color]) => COLORS.includes(name) && /^#[0-9a-f]{6}$/i.test(color));

function wear(colors) {
  const root = document.documentElement;
  for (const [name, color] of Object.entries(colors)) root.style.setProperty(`--${name}`, color);
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(colors.bg.slice(i, i + 2), 16));
  root.style.colorScheme = 0.3 * r + 0.59 * g + 0.11 * b < 128 ? "dark" : "light";
  document.querySelector("meta[name=theme-color]").content = colors.bg;
}

let worn = kept("greed.colors");
try {
  const colors = JSON.parse(worn);
  if (wearable(colors)) wear(colors);
} catch { /* The stylesheet's own do. */ }

function recolor(colors) {
  const now = colors ? JSON.stringify(colors) : null;
  if (!now || now === worn || !wearable(colors)) return;
  wear(colors);
  worn = now;
  keep("greed.colors", now);
}

// The list ----------------------------------------------------------------

const ORDER = { waiting: 0, working: 1 };

// A line of Markdown as plain words.
const plain = (text) => text.replace(/^[#>\s-]+/, "").replace(/\[([^\]]*)\]\([^)]*\)/g, "$1").replace(/[*_`]/g, "");

function agentRow({ agent, about, state, away }) {
  const item = el("li");
  const row = agent.key ? button("row", undefined, () => openAgent(agent.key, about)) : el("div", "row");
  row.classList.add(state || "idle");
  row.classList.toggle("away", away);
  if (agent.key) row.dataset.key = agent.key;
  if (agent.key && agent.key === chat.current()) row.setAttribute("aria-current", "true");
  const body = el("span", "body");
  const top = el("span", "top");
  top.append(el("span", "name", agent.label), el("span", "when", ago(agent.since)));
  const says = away ? "Out of reach"
    : state === "waiting" ? agent.question || "Waits for you"
    : state === "working" ? agent.doing || "Working"
    : state === "failed" ? agent.failed || "Failed"
    : agent.said ? plain(agent.said) : "";
  body.append(top);
  if (says) body.append(el("span", state === "working" ? "says wave" : "says", says));
  body.append(el("span", "where", onMachine(about.project, about.machine)));
  row.append(mark(state || "idle"), body);
  item.append(row);
  return item;
}

function sessionRow(session) {
  const item = el("li", "session");
  item.append(el("span", "name", session.name));
  item.append(el("span", "where", session.service ? "service" : tilde(session.root || "")));
  return item;
}

// A machine this page is paired with, and how to let go of it.
function pairedRow({ id, name, live, away, problem }) {
  const item = el("li", "session paired");
  item.append(el("span", "name", name));
  item.append(el("span", "where", problem || (live ? "connected" : away ? "out of reach, trying again" : "connecting")));
  const forget = button("quiet-button", "Forget", () => {
    if (!confirm(`Forget ${name}? This page shows it again once you pair it with :web-pair there.`)) return;
    push.forget(id);
    hubs.forget(id);
  });
  forget.setAttribute("aria-label", `Forget ${name}`);
  item.append(forget);
  return item;
}

function render() {
  const machines = hubs.machines();
  showLink(machines);
  const paired = hubs.list();
  $("paired-list").replaceChildren(...paired.map(pairedRow));
  if (paired.length === 0) {
    if (document.body.dataset.view !== "pair") showPairing();
    return;
  }
  todos.draw();
  // Nothing to show until one said what it has.
  if (machines.length === 0) return;
  if (document.body.dataset.view === "pair") show("agents");
  recolor(hubs.colors());
  const several = machines.length > 1;
  const agents = [];
  const forms = [];
  for (const machine of machines) {
    for (const session of machine.sessions) {
      const project = session.root && !session.service ? basename(session.root) : session.name;
      const place = { project, machine: several ? machine.name : null };
      for (const agent of session.agents) {
        const state = machine.away ? "idle" : agent.question ? "waiting" : agent.status;
        const about = { label: agent.label, ...place };
        agents.push({ agent, state, about, away: machine.away });
        if (agent.key && agent.key === chat.current()) chat.renamed(about);
      }
      const who = onMachine(project, place.machine);
      if (!machine.away) for (const asked of session.asking) forms.push(asks.askForm(asked, who));
    }
  }
  // The one open may be reached through another machine by now.
  const open = chat.current();
  if (open && !agents.some((one) => one.agent.key === open)) {
    const now = agents.find((one) => one.agent.key && hubs.isSame(one.agent.key, open));
    if (now) {
      history.replaceState({ ...history.state, agent: now.agent.key, about: now.about }, "");
      chat.moved(now.agent.key, now.about);
      showLink(machines);
    }
  }
  const rank = (one) => (one.away ? 3 : ORDER[one.state] ?? 2);
  agents.sort((a, b) => rank(a) - rank(b) || (b.agent.since || 0) - (a.agent.since || 0));
  // Not while you write an answer in it: the list waits until you're done.
  const focused = $("agent-list").contains(document.activeElement) ? document.activeElement : null;
  if (focused?.tagName !== "INPUT") {
    $("agent-list").replaceChildren(...forms, ...agents.map(agentRow));
    const key = focused?.dataset.key;
    if (key) $("agent-list").querySelector(`[data-key="${CSS.escape(key)}"]`)?.focus({ preventScroll: true });
  }
  $("no-agents").hidden = agents.length + forms.length > 0;

  const asking = agents.filter((one) => one.state === "waiting");
  const waiting = forms.length + asking.length;
  $("agent-count").textContent = waiting > 0 ? `◆${waiting}` : "";
  chat.others(waiting - asking.filter((one) => one.agent.key === chat.current()).length);
  document.title = waiting > 0 ? `(${waiting}) Greed` : "Greed";

  $("machine-list").replaceChildren(...machines.map((machine) => {
    const block = el("section");
    const list = el("ul", "rows");
    if (!machine.away) list.append(...machine.sessions.map(sessionRow));
    block.append(el("h2", null, machine.name), list);
    if (machine.away) block.append(el("p", "quiet", "Out of reach."));
    else if (machine.sessions.length === 0) block.append(el("p", "quiet", "No sessions running."));
    return block;
  }));
  start.status(machines.filter((machine) => !machine.away));
}

// Views -------------------------------------------------------------------

function show(view) {
  document.body.dataset.view = view;
  for (const tab of document.querySelectorAll(".tab")) {
    if (tab.dataset.view === view) tab.setAttribute("aria-current", "page");
    else tab.removeAttribute("aria-current");
  }
}

function openAgent(key, about) {
  if (key === chat.current()) {
    closeSheet();
    return;
  }
  const state = { agent: key, about };
  if (sheet) {
    // The sheet's step goes first, then this takes the place of the chat's.
    picked = state;
    closeSheet();
    return;
  }
  // One step back is always the list.
  if (chat.current()) history.replaceState(state, "");
  else history.pushState(state, "");
  chat.open(key, about);
  // Its row is marked.
  render();
}

// The sheet ---------------------------------------------------------------
//
// On a phone the views come up over the chat, from the status line; with
// room for both they're beside it. The sheet is a step of its own, so going
// back closes it before it leaves the chat.

const wide = matchMedia("(min-width: 900px)");
let sheet = false;
const INERT_AFTER = 700;
// The agent picked in it, to open once it's closed.
let picked = null;

function setSheet(open) {
  if (open === sheet) return;
  sheet = open;
  document.body.toggleAttribute("data-sheet", open);
  $("chat-state").setAttribute("aria-expanded", String(open));
  // What's behind it takes no keys; a tap there closes it. It stays so for a
  // moment after, or a second tap on a row could answer the question under it.
  if (open) $("chat").inert = true;
  else setTimeout(() => ($("chat").inert = sheet), INERT_AFTER);
  // The one row of tabs, where the views are.
  if (open) {
    $("sheet-head").prepend($("tabs"));
    $("tabs").querySelector("[aria-current]")?.focus();
  } else {
    $("chat-state").before($("tabs"));
    // Made wider, the views only move: you go on with what you were at.
    if (!wide.matches) $("chat-state").focus();
  }
}

function closeSheet() {
  if (!sheet) return;
  setSheet(false);
  history.back();
}

// The pill that says how the agent is doing leads to the others.
$("chat-state").addEventListener("click", () => {
  if (sheet) {
    closeSheet();
    return;
  }
  show("agents");
  if (!wide.matches) {
    history.pushState({ ...history.state, sheet: true }, "");
    setSheet(true);
  }
  const list = $("agent-list");
  (list.querySelector("[aria-current]") ?? list.querySelector("button"))?.focus();
});
$("main").addEventListener("click", ({ target }) => {
  // What's behind the sheet takes no taps, so they land on what's around it.
  if (target === $("main")) closeSheet();
});
document.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && !event.isComposing && !document.querySelector("dialog[open]")) closeSheet();
});
wide.addEventListener("change", closeSheet);
$("sheet-new").addEventListener("click", () => $("new-open").click());

for (const tab of document.querySelectorAll(".tab")) tab.addEventListener("click", () => show(tab.dataset.view));

// Shows what the step `state` of the history is.
function step(state) {
  setSheet(Boolean(state?.sheet) && !wide.matches);
  if (!state?.agent) {
    // Whatever was looked at in the sheet, a phone goes back to the agents.
    if (chat.current() && !wide.matches) show("agents");
    chat.close();
  } else if (!chat.current() || (!state.sheet && state.agent !== chat.current())) {
    // The sheet comes up over the agent open now, also when another was picked
    // in it since.
    chat.open(state.agent, state.about);
  }
}

window.addEventListener("popstate", ({ state }) => {
  if (picked) history.replaceState(picked, "");
  step(picked ?? state);
  picked = null;
  render();
});

const isShown = () => document.visibilityState === "visible";

// Tells the hubs whether the page is on screen; once it is, asks for the
// todos again and clears the notices they pushed.
document.addEventListener("visibilitychange", () => {
  hubs.sendAll({ type: "visible", visible: isShown() });
  if (!isShown()) return;
  hubs.sendAll({ type: "todos" });
  push.clear();
});

// How often, while the page is on screen, it asks for the todos again.
const TODOS_EVERY = 30000;
setInterval(() => {
  if (isShown()) hubs.sendAll({ type: "todos" });
}, TODOS_EVERY);

// What the hubs say -------------------------------------------------------

function heard(message) {
  if (start.heard(message) || chat.heard(message)) return;
  const { type, of, hub } = message;
  if (type === "paired" || type === "welcome") {
    push.signedIn(hub, message.device);
    chat.welcomed(hub, message);
    hubs.send({ type: "visible", visible: isShown(), hub });
    hubs.send({ type: "todos", hub });
    hubs.send({ type: "projects", hub });
    if (isShown()) push.clear();
    render();
  } else if (type === "todos") todos.renderTodos(message);
  else if (type === "push") push.turned(hub, message.on);
  else if (type === "done" && todos.isTodoWrite(of)) {
    todos.todoProblem(null);
    if (of === "todo-add") todos.added();
  } else if (type === "done" && of === "reply") {
    asks.answered(message.ask);
    tell("list-note", null);
  } else if (type === "error" && todos.isTodoWrite(of)) todos.todoProblem(message.message);
  else if (type === "error" && of === "push") push.showNotify("Can't notify here");
  else if (type === "error" && message.ask !== undefined) {
    tell("list-note", message.message);
    asks.sendAgain();
  } else if (type === "error" && (message.kind === "unpaired" || message.kind === "refused")) refused(message);
}

// The hub of a machine doesn't let this page in.
function refused({ hub, kind, message }) {
  // A link that didn't pair: it signs in as it was paired before.
  if (kind === "unpaired" && pairingOf(hub)) return;
  const all = hubs.list();
  const about = all.find((one) => one.id === hub);
  if (all.length > 1) tell("list-note", about ? `${about.name}: ${message}` : message);
  else showPairing(message);
}

for (const part of [asks, push, todos]) part.setup(hubs.send);
chat.setup(hubs.send, openAgent);
start.setup(hubs.send, hubs.sendAll, openAgent);
hubs.start(deviceName(), heard, render);
// Reloaded with an agent open: open it again; it's followed once connected.
step(history.state);
render();
