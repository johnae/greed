// The web page: connects to the hub (connect.js) and shows your agents on
// every machine, your todos, and the machines. Opening an agent is chat.js,
// starting one start.js.

import * as asks from "./asks.js";
import * as chat from "./chat.js";
import { connect as reach, paired } from "./connect.js";
import { $, ago, basename, button, el, keep, kept, mark, onMachine, tell, tilde } from "./dom.js";
import * as push from "./push.js";
import * as start from "./start.js";
import * as todos from "./todos.js";

// The connection, once it's there, and whether one is being made.
let link = null;
let connecting = false;
let retry = 1000;
let timer = null;
let signedIn = false;

function send(message) {
  if (!link) return false;
  link.send(message);
  return true;
}

function deviceName() {
  const agent = navigator.userAgent;
  const system = /Android/.test(agent) ? "Android" : /iPhone|iPad/.test(agent) ? "iPhone"
    : /Mac/.test(agent) ? "Mac" : /Linux/.test(agent) ? "Linux" : /Windows/.test(agent) ? "Windows" : "a device";
  const browser = /Firefox/.test(agent) ? "Firefox" : /Edg\//.test(agent) ? "Edge"
    : /Chrome/.test(agent) ? "Chrome" : /Safari/.test(agent) ? "Safari" : "a browser";
  return `${browser} on ${system}`;
}

// The machine at the end of the connection, or how making one goes.
function setLink(text, live) {
  const line = $("link");
  line.textContent = text;
  line.classList.toggle("live", live);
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

function agentRow({ agent, about, state }) {
  const item = el("li");
  const row = agent.key ? button("row", undefined, () => openAgent(agent.key, about)) : el("div", "row");
  row.classList.add(state || "idle");
  if (agent.key) row.dataset.key = agent.key;
  if (agent.key && agent.key === chat.current()) row.setAttribute("aria-current", "true");
  const body = el("span", "body");
  const top = el("span", "top");
  top.append(el("span", "name", agent.label), el("span", "when", ago(agent.since)));
  const says = state === "waiting" ? agent.question || "Waits for you"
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

// What the list was drawn from last.
let last = null;

function render(status) {
  last = status;
  if (document.body.dataset.view === "pair") show("agents");
  recolor(status.colors);
  const { machines } = status;
  const several = machines.length > 1;
  const agents = [];
  const forms = [];
  for (const machine of machines) {
    for (const session of machine.sessions) {
      const project = session.root && !session.service ? basename(session.root) : session.name;
      const place = { project, machine: several ? machine.name : null };
      for (const agent of session.agents) {
        const state = agent.question ? "waiting" : agent.status;
        const about = { label: agent.label, ...place };
        agents.push({ agent, state, about });
        if (agent.key && agent.key === chat.current()) chat.renamed(about);
      }
      const who = onMachine(project, place.machine);
      for (const asked of session.asking) forms.push(asks.askForm(asked, who));
    }
  }
  const rank = (one) => ORDER[one.state] ?? 2;
  agents.sort((a, b) => rank(a) - rank(b) || (b.agent.since || 0) - (a.agent.since || 0));
  // Not while you write an answer in it: the list waits until you're done.
  const focused = $("agent-list").contains(document.activeElement) ? document.activeElement : null;
  if (focused?.tagName !== "INPUT") {
    $("agent-list").replaceChildren(...forms, ...agents.map(agentRow));
    const key = focused?.dataset.key;
    if (key) $("agent-list").querySelector(`[data-key="${CSS.escape(key)}"]`)?.focus();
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
    list.append(...machine.sessions.map(sessionRow));
    block.append(el("h2", null, machine.name), list);
    if (machine.sessions.length === 0) block.append(el("p", "quiet", "No sessions running."));
    return block;
  }));
  // With an agent open, the machine it's on.
  setLink(chat.machine() || machines.find((machine) => machine.here)?.name || "connected", true);
  start.status(machines);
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
  if (key === chat.current()) return;
  const state = { agent: key, about };
  // One step back is always the list.
  if (chat.current()) history.replaceState(state, "");
  else history.pushState(state, "");
  chat.open(key, about);
  redraw();
}

// Draws the list again, to mark the row of the agent open.
function redraw() {
  if (!last) return;
  render(last);
  if (!link) setLink("reconnecting", false);
}

// The pill that says how the agent is doing leads to the others: beside the
// chat when there's room for both, else one step back.
$("chat-state").addEventListener("click", () => {
  if (!matchMedia("(min-width: 900px)").matches) {
    history.back();
    return;
  }
  show("agents");
  const list = $("agent-list");
  (list.querySelector("[aria-current]") ?? list.querySelector("button"))?.focus();
});
for (const tab of document.querySelectorAll(".tab")) tab.addEventListener("click", () => show(tab.dataset.view));

window.addEventListener("popstate", ({ state }) => {
  if (state && state.agent) chat.open(state.agent, state.about);
  else chat.close();
  redraw();
});

// Tells the hub whether the page is on screen; once it is, asks for the
// todos again and clears the notices it pushed.
function tellVisible() {
  const shown = document.visibilityState === "visible";
  send({ type: "visible", visible: shown });
  if (!shown) return;
  send({ type: "todos" });
  push.clear();
}

// How often, while the page is on screen, it asks for the todos again.
const TODOS_EVERY = 30000;
setInterval(() => {
  if (signedIn && document.visibilityState === "visible") send({ type: "todos" });
}, TODOS_EVERY);

// The connection ----------------------------------------------------------

function heard(message) {
  if (start.heard(message) || chat.heard(message)) return;
  const { type, of } = message;
  if (type === "status") render(message);
  else if (type === "paired" || type === "welcome") {
    signedIn = true;
    chat.welcomed(message);
    push.signedIn(message.device);
    tellVisible();
    send({ type: "projects" });
  } else if (type === "todos") todos.renderTodos(message);
  else if (type === "push") push.turned(message.on);
  else if (type === "done" && todos.isTodoWrite(of)) {
    todos.todoProblem(null);
    if (of === "todo-add") $("todo-add").reset();
  } else if (type === "done" && of === "reply") {
    asks.answered(message.ask);
    tell("list-note", null);
  } else if (type === "error" && todos.isTodoWrite(of)) todos.todoProblem(message.message);
  else if (type === "error" && of === "push") push.showNotify("Can't notify here");
  else if (type === "error" && message.ask !== undefined) {
    tell("list-note", message.message);
    asks.sendAgain();
  } else if (type === "error" && (message.kind === "unpaired" || message.kind === "refused")) {
    // A link that didn't pair: it signs in as it was paired before.
    if (message.kind === "unpaired" && paired()) return;
    setLink(message.kind === "unpaired" ? "not paired" : "refused", false);
    showPairing(message.message);
  }
}

function lost() {
  link = null;
  connecting = false;
  if (!paired()) return;
  setLink("reconnecting", false);
  clearTimeout(timer);
  timer = setTimeout(connect, retry);
  retry = Math.min(retry * 2, 30000);
}

async function connect() {
  if (link || connecting) return;
  if (!paired()) {
    setLink("not paired", false);
    showPairing();
    return;
  }
  connecting = true;
  const made = await reach(deviceName(), heard, lost);
  if (!made) return;
  link = made;
  connecting = false;
  retry = 1000;
  // Back after a drop: follow the agent that was open again.
  chat.follow();
}

// Back from the background, look again at once rather than at the next try.
document.addEventListener("visibilitychange", () => {
  tellVisible();
  if (document.visibilityState === "visible" && !link && paired()) {
    clearTimeout(timer);
    connect();
  }
});

for (const part of [asks, push, todos]) part.setup(send);
chat.setup(send, openAgent);
start.setup(send, openAgent);
// Reloaded with an agent open: open it again once connected.
if (history.state && history.state.agent) chat.open(history.state.agent, history.state.about);
connect();
