// The web page: connects to your machines (hubs.js) and shows your
// assistants, your agents on every machine, your chat, your todos, and the
// machines. Opening an agent is chat.js, starting one start.js, a room of
// your chat rooms.js, and your mail mail.js.

import * as asks from "./asks.js";
import * as assistant from "./assistant.js";
import * as calls from "./calls.js";
import * as chat from "./chat.js";
import { $, ago, basename, button, el, mark, onMachine, refill, tell, tilde } from "./dom.js";
import { pairingOf } from "./connect.js";
import * as hubs from "./hubs.js";
import * as mail from "./mail.js";
import * as paper from "./paper.js";
import * as push from "./push.js";
import * as rooms from "./rooms.js";
import * as start from "./start.js";
import * as themes from "./themes.js";
import * as things from "./things.js";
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
  const at = chat.current() ? hubs.hubOf(chat.current()) : rooms.hub() ?? mail.hub();
  const open = at && all.find((hub) => hub.id === at);
  const there = open ? open.live : live.length > 0;
  let text = "reconnecting";
  if (all.length === 0) text = "not paired";
  else if (all.length === 1 && all[0].problem) text = "refused";
  else if (there && open) text = (chat.current() && chat.machine()) || open.name;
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

// The list ----------------------------------------------------------------

const ORDER = { waiting: 0, working: 1 };

// A line of Markdown as plain words.
const plain = (text) => text.replace(/^[#>\s-]+/, "").replace(/\[([^\]]*)\]\([^)]*\)/g, "$1").replace(/[*_`]/g, "");

function agentRow({ agent, about, state, away, its }) {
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
  // Under your assistant's own, whose it is says itself.
  if (!its || about.machine) body.append(el("span", "where", onMachine(about.project, about.machine)));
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
function pairedRow({ id, name, live, away, problem, hidden }) {
  const item = el("li", "session paired");
  item.append(el("span", "name", name));
  item.append(el("span", "where", problem || (live ? "connected" : away ? "out of reach, trying again" : "connecting")));
  if (hidden.length > 0) {
    const what = hidden.length > 1 ? `${hidden.join(" and ")} aren't` : `${hidden[0]} isn't`;
    item.append(el("span", "where", `Its ${what} shown here. Turn it on with :web-devices there.`));
  }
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
  calls.linked(paired);
  assistant.linked(paired);
  rooms.linked(paired);
  mail.linked(paired);
  if (paired.length === 0) {
    if (document.body.dataset.view !== "pair") showPairing();
    return;
  }
  todos.draw();
  rooms.draw();
  mail.draw();
  // Nothing to show until one said what it has.
  if (machines.length === 0) return;
  const { view } = document.body.dataset;
  showTabs();
  const gone = document.querySelector(`.tab[data-view="${view}"]`)?.hidden || (view === "assistant" && !assistant.there());
  if (view === "pair" || !arrived || gone) show(home());
  arrived = true;
  themes.begin(hubs.colors());
  const several = machines.length > 1;
  const agents = [];
  // Those you talk to your assistants in, which are theirs rather than a
  // project's.
  const talks = [];
  const forms = [];
  for (const machine of machines) {
    for (const session of machine.sessions) {
      const its = assistant.isIts(machine, session.name);
      const project = its ? assistant.nameOf(machine.hub)
        : session.root && !session.service ? basename(session.root) : session.name;
      const place = { project, machine: several ? machine.name : null };
      for (const agent of session.agents) {
        const state = machine.away ? "idle" : agent.question ? "waiting" : agent.status;
        const about = { label: agent.label, ...place };
        (its ? talks : agents).push({ agent, state, about, away: machine.away, its });
        if (agent.key && agent.key === chat.current()) chat.renamed(about);
      }
      const who = onMachine(project, place.machine);
      if (!machine.away) for (const asked of session.asking) forms.push(asks.askForm(asked, who));
    }
  }
  // The one open may be reached through another machine by now.
  const open = chat.current();
  const all = [...talks, ...agents];
  if (open && !all.some((one) => one.agent.key === open)) {
    const now = all.find((one) => one.agent.key && hubs.isSame(one.agent.key, open));
    if (now) {
      history.replaceState({ ...history.state, agent: now.agent.key, about: now.about }, "");
      chat.moved(now.agent.key, now.about);
      showLink(machines);
    }
  }
  const rank = (one) => (one.away ? 3 : ORDER[one.state] ?? 2);
  for (const some of [agents, talks]) some.sort((a, b) => rank(a) - rank(b) || (b.agent.since || 0) - (a.agent.since || 0));
  const asking = all.filter((one) => one.state === "waiting");
  // All that needs you is with your assistant, where there is one.
  const first = assistant.there();
  const also = first ? asking.map((one) => {
    const item = agentRow(one);
    // With the lists side by side it's in its own already.
    item.classList.add("also");
    return item;
  }) : [];
  assistant.draw(machines, first ? [...forms, ...also] : [], talks.map(agentRow));
  refill($("agent-list"), [...(first ? [] : forms), ...agents.map(agentRow)]);
  $("no-agents").hidden = agents.length + (first ? 0 : forms.length) > 0;

  const waiting = forms.length + asking.length + (first ? assistant.count() : 0);
  const count = (n) => (n > 0 ? `◆${n}` : "");
  $("assistant-count").textContent = count(waiting);
  $("agent-count").textContent = count(agents.filter((one) => one.state === "waiting").length + (first ? 0 : forms.length));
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

// Whether the page went to the view it starts at, and the one an agent was
// opened from, to come back to.
let arrived = false;
let from = null;

const home = () => (assistant.there() ? "assistant" : hubs.sees("agents") ? "agents" : rooms.there() ? "rooms" : mail.there() ? "mail" : "machines");

// The views there's something for, by what your machines let this device see.
function showTabs() {
  for (const view of ["agents", "todos"]) {
    const hidden = !hubs.sees("agents");
    $(view).hidden = hidden;
    document.querySelector(`.tab[data-view="${view}"]`).hidden = hidden;
  }
  for (const id of ["rooms", "rooms-tab"]) $(id).hidden = !rooms.there();
  for (const id of ["mail", "mail-tab"]) $(id).hidden = !mail.there();
}

function show(view) {
  document.body.dataset.view = view;
  for (const tab of document.querySelectorAll(".tab")) {
    if (tab.dataset.view === view) tab.setAttribute("aria-current", "page");
    else tab.removeAttribute("aria-current");
  }
}

// What's open beside the lists, or over them on a phone: an agent, a
// room or a thread of mail.
const opened = () => chat.current() ?? rooms.current() ?? mail.current();
const keyIn = (state) => state?.agent ?? (state?.room ? rooms.keyOf(state.room) : state?.mail && mail.keyOf(state.mail));

// Leaves what's open.
function leave() {
  for (const part of [chat, rooms, mail]) part.close();
}

// Shows what the step `state` is at.
function enter(state) {
  // One agent makes way for another by itself.
  if (!(state.agent && chat.current())) leave();
  if (state.room) rooms.open(state.room);
  else if (state.mail) mail.open(state.mail);
  else chat.open(state.agent, state.about);
}

const openAgent = (key, about) => go({ agent: key, about });
const openRoom = (room) => go({ room });
const openMail = (place) => go({ mail: place });

// `linked`: from a link in what's open, which one step back shows again.
function go(state, linked) {
  if (keyIn(state) === opened()) {
    closeSheet();
    if (state.room?.at) rooms.seek(state.room.at);
    return;
  }
  if (sheet) {
    // The sheet's step goes first, then this takes the place of the chat's.
    picked = state;
    closeSheet();
    return;
  }
  // One step back is always the list, or from a thread its room.
  if (opened() && !linked && !state.room?.thread) history.replaceState(state, "");
  else history.pushState(state, "");
  if (!opened()) from = document.body.dataset.view;
  enter(state);
  // Its row is marked.
  render();
}

// Opens what a link names. A report over the page comes back with one step
// back.
function follow(state) {
  const reading = assistant.at();
  if (reading && !sheet) history.replaceState({ ...history.state, reading }, "");
  paper.clear();
  go(state, true);
}

// Opens the message, or the room, a link names.
const openSaid = async (hub, key) => follow({ room: await rooms.locate(hub, ...key.split("|")) });

function openLetter(hub, key) {
  if (!hubs.sees("mail", hub)) throw new Error("This device may not see your mail. Turn it on with :web-devices there.");
  follow({ mail: { hub, key } });
}

// The hub of the machine that said what `node` is in.
function hubAt(node) {
  if (node.closest("#sheet-of-assistant")) return assistant.at()?.hub;
  if (node.closest("#room")) return rooms.hub();
  return chat.current() && hubs.hubOf(chat.current());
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
  const inert = () => {
    for (const id of ["chat", "room", "letter"]) $(id).inert = sheet;
  };
  if (open) inert();
  else setTimeout(inert, INERT_AFTER);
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

// Whether the one open is a conversation with an assistant.
const talksNow = () => $("talk-list").querySelector("[aria-current]") !== null;

// Goes to `view`, which comes up over the chat when one is open on a phone.
function raise(view) {
  show(view);
  if (sheet || wide.matches || !opened()) return;
  history.pushState({ ...history.state, sheet: true }, "");
  setSheet(true);
}

// The pill that says how the agent is doing leads to the others.
$("chat-state").addEventListener("click", () => {
  if (sheet) {
    closeSheet();
    return;
  }
  const [view, id] = rooms.current() ? ["rooms", "room-list"] : mail.current() ? ["mail", "mail-list"]
    : talksNow() ? ["assistant", "talk-list"] : ["agents", "agent-list"];
  raise(view);
  const list = $(id);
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

for (const tab of document.querySelectorAll(".tab")) {
  tab.addEventListener("click", () => {
    arrived = true;
    show(tab.dataset.view);
  });
}

// Shows what the step `state` of the history is.
function step(state) {
  setSheet(Boolean(state?.sheet) && !wide.matches);
  if (!keyIn(state)) {
    // Whatever was looked at in the sheet, a phone goes back to the list.
    if (opened() && !wide.matches) show(from ?? home());
    leave();
  } else if (!opened() || (!state.sheet && keyIn(state) !== opened())) {
    // The sheet comes up over what's open now, also when another was picked
    // in it since.
    enter(state);
  }
}

window.addEventListener("popstate", ({ state }) => {
  if (picked) history.replaceState(picked, "");
  step(picked ?? state);
  render();
  if (!picked && state?.reading) {
    const { reading, ...rest } = state;
    history.replaceState(rest, "");
    const { hub, kind, key } = reading;
    if (!assistant.at()) assistant.read(hub, kind, key);
  }
  picked = null;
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
  if (rooms.heard(message) || mail.heard(message)) {
    render();
    return;
  }
  if (calls.heard(message) || start.heard(message) || chat.heard(message) || themes.heard(message)) return;
  const { type, of, hub } = message;
  if (type === "paired" || type === "welcome") {
    push.signedIn(hub, message.device);
    assistant.welcomed(hub, message);
    chat.welcomed(hub, message);
    rooms.welcomed(hub);
    mail.welcomed(hub);
    themes.welcomed(hub, message);
    hubs.send({ type: "visible", visible: isShown(), hub });
    if (hubs.sees("agents", hub)) {
      hubs.send({ type: "todos", hub });
      hubs.send({ type: "projects", hub });
    }
    if (isShown()) push.clear();
    render();
  } else if (type === "todos") todos.renderTodos(message);
  else if (type === "push") push.turned(hub, message.on);
  else if (type === "done" && todos.isTodoWrite(of)) {
    todos.todoProblem(null);
    if (of === "todo-add") todos.added();
  } else if (type === "done" && of === "reply") {
    asks.answered(message.ask);
    answerProblem(null);
  } else if (type === "error" && todos.isTodoWrite(of)) todos.todoProblem(message.message);
  else if (type === "error" && of === "push") push.showNotify("Can't notify here");
  else if (type === "error" && message.ask !== undefined) {
    answerProblem(message.message);
    asks.sendAgain();
  } else if (type === "error" && (message.kind === "unpaired" || message.kind === "refused")) refused(message);
}

// Says by the questions why an answer didn't go, or with null that one did.
function answerProblem(text) {
  tell(assistant.there() ? "needs-note" : "list-note", text);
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

for (const part of [asks, calls, push, themes, todos]) part.setup(hubs.send);
chat.setup(hubs.send, openAgent);
assistant.setup(hubs.send, openAgent, () => raise("assistant"));
start.setup(hubs.send, hubs.sendAll, openAgent);
rooms.setup(openRoom, render);
mail.setup(openMail, render);
things.setup({
  "chat-message": openSaid,
  "chat-room": openSaid,
  mail: openLetter,
  report: (hub, key) => assistant.read(hub, "report", key),
  job: (hub, key) => assistant.read(hub, "job", key),
}, hubAt);
hubs.start(deviceName(), heard, render);
// Reloaded with an agent open: open it again; it's followed once connected.
step(history.state);
render();
