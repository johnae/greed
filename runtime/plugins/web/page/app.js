// The web page: connects to the hub (connect.js) and shows what it says.
// Opening an agent follows its transcript, live, and talks to it.

import { connect as reach, forget, paired } from "./connect.js";
import { markdown } from "./markdown.js";

const $ = (id) => document.getElementById(id);

// The connection, once it's there, and whether one is being made.
let link = null;
let connecting = false;
let retry = 1000;
let timer = null;
// The questions shown last, so only new ones draw the eye.
let shown = new Set();
// The agent open: its key, its entries as the hub sent them and the
// elements drawn for them, and which folded rows are open.
let chat = null;

function sendJSON(message) {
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

function setLink(text, live) {
  const line = $("link");
  line.textContent = text;
  line.classList.toggle("live", live);
}

function showPairing(problem) {
  $("status").hidden = true;
  $("chat").hidden = true;
  $("pair").hidden = false;
  $("problem").hidden = !problem;
  $("problem").textContent = problem || "";
}

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function ago(since) {
  if (typeof since !== "number") return "";
  const seconds = Math.max(0, Math.floor(Date.now() / 1000) - since);
  if (seconds < 60) return "now";
  if (seconds < 3600) return `${Math.floor(seconds / 60)} min`;
  if (seconds < 86400) return `${Math.floor(seconds / 3600)} h`;
  return `${Math.floor(seconds / 86400)} d`;
}

function where(machine, session) {
  return machine.here ? session.name : `${session.name} on ${machine.name}`;
}

// An element that opens agent `key` when tapped, or a plain one without.
function opener(tag, className, key, label) {
  if (!key) return el(tag, className);
  const node = el(tag, `${className} opens`);
  node.tabIndex = 0;
  node.setAttribute("role", "button");
  const open = () => openAgent(key, label);
  node.addEventListener("click", open);
  node.addEventListener("keydown", (event) => {
    if (event.key === "Enter" || event.key === " ") {
      event.preventDefault();
      open();
    }
  });
  return node;
}

function render(status) {
  $("pair").hidden = true;
  if (!chat) $("status").hidden = false;
  const waiting = $("waiting");
  const seen = new Set();
  const ask = (who, question, key, label) => {
    const id = `${who}\n${question}`;
    seen.add(id);
    const item = opener("li", shown.has(id) ? "ask" : "ask new", key, label);
    item.append(el("div", "who", who));
    item.append(el("p", "question", question));
    waiting.append(item);
  };
  const machines = $("machines");
  waiting.replaceChildren();
  machines.replaceChildren();
  for (const machine of status.machines) {
    const block = el("section", "machine");
    block.append(el("h3", null, machine.name));
    if (machine.sessions.length === 0) block.append(el("p", "quiet", "No sessions."));
    for (const session of machine.sessions) {
      const card = el("div", "session");
      card.append(el("span", "name", session.name));
      if (session.root) card.append(el("span", "root", session.root));
      const list = el("ul", "agents");
      for (const agent of session.agents) {
        const state = agent.status || "";
        const label = `${agent.label} in ${where(machine, session)}`;
        const item = opener("li", "agent", agent.key, label);
        item.append(el("span", `state ${state}`, state === "waiting" ? "◆" : state === "working" ? "●" : "○"));
        item.append(el("span", "label", `${agent.label}${state ? `, ${state}` : ""}`));
        item.append(el("span", "when", ago(agent.since)));
        list.append(item);
        if (state === "waiting" || agent.question) {
          ask(label, agent.question || "waits for you", agent.key, label);
        }
      }
      for (const asked of session.asking) waiting.append(askForm(asked, where(machine, session)));
      if (session.agents.length > 0) card.append(list);
      if (session.key) {
        const start = el("button", "start", "New agent");
        start.type = "button";
        start.addEventListener("click", () => askToStart(session.key, where(machine, session)));
        card.append(start);
      }
      block.append(card);
    }
    machines.append(block);
  }
  shown = seen;
  $("nothing-waits").hidden = waiting.children.length > 0;
  document.title = waiting.children.length > 0 ? `(${waiting.children.length}) Greed` : "Greed";
}

// Starting an agent -----------------------------------------------------

// The session it starts in: its key and what it's called, and the title of
// the agent picked.
let starting = null;

function askToStart(key, name) {
  starting = { key, name };
  $("new-title").textContent = `New agent in ${name}`;
  $("new-agents").replaceChildren(el("p", "quiet", "Looking…"));
  $("new-own").hidden = true;
  $("new-note").hidden = true;
  $("new-start").disabled = true;
  $("new").showModal();
  sendJSON({ type: "kinds", session: key });
}

function showKinds({ session, agents, own }) {
  if (session !== starting?.key) return;
  $("new-agents").replaceChildren(...agents.map((agent, i) => {
    const row = el("label", "kind");
    const pick = el("input");
    pick.type = "radio";
    pick.name = "kind";
    pick.value = agent.name;
    pick.checked = i === 0;
    row.append(pick, agent.title);
    return row;
  }));
  $("new-own").hidden = !own;
  $("new-start").disabled = agents.length === 0;
}

$("new-form").addEventListener("submit", (event) => {
  event.preventDefault();
  const picked = document.querySelector("#new-agents input:checked");
  if (!picked) return;
  const own = !$("new-own").hidden && $("new-own-box").checked;
  if (sendJSON({ type: "new", session: starting.key, agent: picked.value, own, text: $("new-text").value })) {
    starting.title = picked.parentElement.textContent;
    $("new-start").disabled = true;
  }
});
$("new-cancel").addEventListener("click", () => $("new").close());

// Questions asked on a page --------------------------------------------
//
// What you picked or wrote for each, by the questions' key and then the
// question's id, kept while the list is drawn again.
const drafts = new Map();

function askForm(asked, who) {
  const draft = drafts.get(asked.key) || {};
  drafts.set(asked.key, draft);
  const item = el("li", "ask form");
  item.append(el("div", "who", who), el("p", "question", asked.title));
  for (const q of asked.questions) {
    const block = el("div", "asked");
    if (q.question !== asked.title || asked.questions.length > 1) block.append(el("p", "asked-text", q.question));
    const row = el("div", "options");
    for (const choice of q.choices) {
      const button = el("button", draft[q.id] === choice ? "option picked" : "option", choice);
      button.type = "button";
      button.setAttribute("aria-pressed", draft[q.id] === choice ? "true" : "false");
      button.addEventListener("click", () => {
        draft[q.id] = choice;
        for (const other of row.querySelectorAll("button")) {
          other.classList.toggle("picked", other === button);
          other.setAttribute("aria-pressed", other === button ? "true" : "false");
        }
        own.value = "";
      });
      row.append(button);
    }
    const own = el("input", "own");
    own.type = "text";
    own.placeholder = q.choices.length ? "Or in your own words" : "Your answer";
    own.setAttribute("aria-label", `Answer: ${q.question}`);
    if (draft[q.id] && !q.choices.includes(draft[q.id])) own.value = draft[q.id];
    own.addEventListener("input", () => {
      draft[q.id] = own.value;
      for (const other of row.querySelectorAll("button")) {
        other.classList.remove("picked");
        other.setAttribute("aria-pressed", "false");
      }
    });
    if (q.choices.length) block.append(row);
    block.append(own);
    item.append(block);
  }
  const send = el("button", "option allow", "Send answers");
  send.type = "button";
  send.addEventListener("click", () => {
    const answers = {};
    for (const q of asked.questions) {
      if (!draft[q.id] || !String(draft[q.id]).trim()) {
        send.textContent = "Answer every question first";
        setTimeout(() => (send.textContent = "Send answers"), 3000);
        return;
      }
      answers[q.id] = String(draft[q.id]).trim();
    }
    if (sendJSON({ type: "reply", ask: asked.key, answers })) {
      send.disabled = true;
      send.textContent = "Sending…";
    }
  });
  item.append(send);
  return item;
}

// The transcript --------------------------------------------------------

function openAgent(key, label, fromHistory) {
  chat = { key, label, entries: [], nodes: [], open: new Set(), session: null, ended: false };
  if (!fromHistory) history.pushState({ agent: key, label }, "", `#agent=${encodeURIComponent(key)}`);
  $("status").hidden = true;
  $("chat").hidden = false;
  $("chat-title").textContent = label;
  $("chat-state").textContent = "";
  $("stop").hidden = true;
  $("entries").replaceChildren();
  note(null);
  sendJSON({ type: "open", agent: key });
  window.scrollTo(0, 0);
}

function closeAgent() {
  if (!chat) return;
  sendJSON({ type: "close" });
  chat = null;
  $("chat").hidden = true;
  $("status").hidden = false;
}

function note(text, kind) {
  const line = $("chat-note");
  line.hidden = !text;
  line.textContent = text || "";
  line.className = `chat-note${kind ? ` ${kind}` : ""}`;
}

const GLYPHS = { completed: "✓", failed: "✗", in_progress: "●", pending: "○" };

// A row that folds: `summary` always, `body` once opened, remembered by the
// entry's place so a change to it doesn't close it again.
function fold(index, className, summary, body) {
  const details = el("details", className);
  details.open = chat.open.has(index);
  details.addEventListener("toggle", () => {
    if (details.open) chat.open.add(index);
    else chat.open.delete(index);
  });
  const head = el("summary");
  head.append(...summary);
  details.append(head);
  if (body) details.append(body);
  return details;
}

function permissionNode(entry, waiting) {
  const permission = entry.permission;
  const card = el("div", entry.chosen || !waiting ? "question answered" : "question");
  card.append(el("p", "title", permission.title));
  if (permission.flagged) card.append(el("p", "flagged", permission.flagged));
  // The whole of what you'd allow, never cut.
  const whole = permission.command || permission.url;
  if (whole) card.append(el("pre", "code whole", whole));
  if (permission.preview) {
    const preview = el("div", "preview");
    preview.append(markdown(permission.preview));
    card.append(preview);
  }
  if (entry.chosen || !waiting) {
    card.append(el("p", "chosen", entry.chosen || "no longer asked"));
    return card;
  }
  const row = el("div", "options");
  for (const option of permission.options) {
    const allows = /^allow/.test(option.kind || "");
    const button = el("button", allows ? "option allow" : "option", option.name);
    button.type = "button";
    // Questions only you may answer, firm ones, take a second tap to allow.
    let armed = false;
    button.addEventListener("click", () => {
      if (permission.firm && allows && !armed) {
        armed = true;
        button.textContent = `Tap again: ${option.name}`;
        setTimeout(() => {
          armed = false;
          button.textContent = option.name;
        }, 4000);
        return;
      }
      const message = { type: "answer", agent: chat.key, option: option.id };
      const draft = $("message").value.trim();
      if (!allows && draft) message.note = draft;
      if (sendJSON(message)) {
        for (const other of row.querySelectorAll("button")) other.disabled = true;
        if (message.note) $("message").value = "";
      }
    });
    row.append(button);
  }
  card.append(row);
  return card;
}

function entryNode(entry, index) {
  const item = el("li", `entry ${entry.kind}`);
  const waiting = chat.session && chat.session.status === "waiting";
  switch (entry.kind) {
    case "user":
      item.append(el("div", "who", "You"), el("p", null, entry.text));
      break;
    case "agent":
      item.append(markdown(entry.text));
      break;
    case "thought": {
      const text = entry.text || "";
      const first = text.split("\n")[0];
      item.append(fold(index, "thought", [el("span", null, entry.open ? `… ${first}` : `Thought: ${first}`)], el("pre", "thought-text", text)));
      break;
    }
    case "tool": {
      const tool = entry.tool;
      const glyph = GLYPHS[tool.status] || "○";
      const summary = [el("span", `glyph ${tool.status || ""}`, glyph), el("span", "tool-title", tool.title)];
      if (tool.detail && tool.detail[0]) summary.push(el("span", "detail", tool.detail[0]));
      if (tool.output) {
        item.append(fold(index, "tool", summary, el("pre", "output", (tool.cut ? "…\n" : "") + tool.output)));
      } else {
        const row = el("div", "tool");
        row.append(...summary);
        item.append(row);
      }
      break;
    }
    case "plan": {
      const list = el("ul", "plan");
      for (const step of entry.items || []) {
        list.append(el("li", step.status, `${GLYPHS[step.status] || "○"} ${step.text}`));
      }
      item.append(list);
      break;
    }
    case "permission":
      item.append(permissionNode(entry, waiting));
      break;
    default:
      item.append(el("p", "note", entry.text || ""));
  }
  return item;
}

function sessionState(session) {
  const now = session.status === "working" ? session.doing || session.tool || "working"
    : session.status === "waiting" ? "waits for you" : session.status;
  const queued = session.queued && session.queued.length ? `, ${session.queued.length} queued` : "";
  return `${now || ""}${queued}`;
}

// Applies a change from the hub: the entries from `from` on are replaced.
function applyChange(change) {
  const list = $("entries");
  const near = window.innerHeight + window.scrollY >= document.body.scrollHeight - 80;
  const statusBefore = chat.session && chat.session.status;
  if (change.session) {
    chat.session = change.session;
    $("chat-state").textContent = sessionState(change.session);
    $("stop").hidden = !/^(working|waiting)$/.test(change.session.status) || !change.session.stops;
  }
  const from = change.from - 1;
  chat.entries.length = Math.min(chat.entries.length, from);
  chat.entries.push(...change.entries);
  chat.entries.length = Math.min(chat.entries.length, change.count);
  // A question's buttons follow whether it still waits.
  const redrawFrom = statusBefore !== (chat.session && chat.session.status) ? 0 : from;
  for (const node of chat.nodes.splice(redrawFrom)) node.remove();
  for (let i = redrawFrom; i < chat.entries.length; i++) {
    const node = entryNode(chat.entries[i], i);
    chat.nodes.push(node);
    list.append(node);
  }
  if (near) window.scrollTo(0, document.body.scrollHeight);
}

$("back").addEventListener("click", () => history.back());
$("stop").addEventListener("click", () => chat && sendJSON({ type: "stop", agent: chat.key }));

window.addEventListener("popstate", (event) => {
  const agent = event.state && event.state.agent;
  if (agent) openAgent(agent, event.state.label, true);
  else closeAgent();
});

const message = $("message");
message.addEventListener("input", () => {
  message.style.height = "auto";
  message.style.height = `${Math.min(message.scrollHeight, 200)}px`;
});
message.addEventListener("keydown", (event) => {
  if (event.key === "Enter" && (event.ctrlKey || event.metaKey)) {
    event.preventDefault();
    $("composer").requestSubmit();
  }
});

$("composer").addEventListener("submit", (event) => {
  event.preventDefault();
  const text = message.value.trim();
  if (!chat || !text) return;
  if (sendJSON({ type: "send", agent: chat.key, text })) {
    $("send").disabled = true;
    note(null);
  } else {
    note("Not connected; it goes once the page reconnects.", "problem");
  }
});

// Todos -------------------------------------------------------------------
//
// The open todos in your notes, as the hub sees them. A change names the
// todo by its note, line and text, so the hub doesn't touch a line that
// changed since.

// How often, while the page is on screen, it asks for the todos again.
const TODOS_EVERY = 30000;

function isoDay(date) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

function dueWords(due) {
  const today = new Date();
  const tomorrow = new Date(today.getFullYear(), today.getMonth(), today.getDate() + 1);
  if (due < isoDay(today)) return { kind: "overdue", text: `overdue, ${due}` };
  if (due === isoDay(today)) return { kind: "today", text: "due today" };
  if (due === isoDay(tomorrow)) return { kind: "soon", text: "due tomorrow" };
  return { kind: "", text: `due ${due}` };
}

function changeTodo(todo, change) {
  return sendJSON({ type: "todo-change", note: todo.note, line: todo.line, text: todo.text, ...change });
}

function todoItem(todo) {
  const item = el("li", "todo");
  const tick = el("button", "tick");
  tick.type = "button";
  tick.setAttribute("aria-label", `Done: ${todo.plain}`);
  tick.addEventListener("click", () => {
    if (changeTodo(todo, { done: true })) {
      tick.disabled = true;
      item.classList.add("ticked");
    }
  });
  const body = el("div", "todo-body");
  body.append(el("p", "todo-text", todo.plain));
  const meta = el("div", "todo-meta");
  if (todo.due) {
    const words = dueWords(todo.due);
    meta.append(el("span", `due ${words.kind}`, words.text));
  }
  for (const when of todo.reminds) meta.append(el("span", "reminds", `reminds ${when}`));
  if (todo.note !== "inbox") meta.append(el("span", "in-note", todo.note));
  const remind = el("button", "remind-add", "Remind…");
  remind.type = "button";
  remind.addEventListener("click", () => {
    const input = el("input", "own when");
    input.type = "datetime-local";
    input.setAttribute("aria-label", `Remind about ${todo.plain} at`);
    const set = el("button", "option allow", "Set");
    set.type = "button";
    set.addEventListener("click", () => {
      if (input.value && changeTodo(todo, { remind: input.value })) set.disabled = true;
    });
    remind.replaceWith(input, set);
    input.focus();
  });
  meta.append(remind);
  body.append(meta);
  item.append(tick, body);
  return item;
}

function renderTodos(message) {
  $("todo-list").replaceChildren(...message.todos.map(todoItem));
  $("no-todos").hidden = message.todos.length > 0;
  $("todo-text").placeholder = message.inbox === "inbox" ? "Add a todo" : `Add a todo to ${message.inbox}`;
}

function todoProblem(text) {
  $("todo-note").hidden = !text;
  $("todo-note").textContent = text || "";
}

function isTodoWrite(of) {
  return of === "todo-add" || of === "todo-change";
}

$("todo-add").addEventListener("submit", (event) => {
  event.preventDefault();
  const text = $("todo-text").value.trim();
  if (!text) return;
  sendJSON({ type: "todo-add", text, due: $("todo-due").value, remind: $("todo-remind").value });
});

setInterval(() => {
  if (device && document.visibilityState === "visible") sendJSON({ type: "todos" });
}, TODOS_EVERY);

// Push messages ---------------------------------------------------------
//
// With them on, the hub pushes when something new waits and this device
// doesn't show the page. Browsers give push only to https pages.

// This device as the hub said at sign-in: whether it takes pushes, and the
// key to ask the browser for them with.
let device = null;

function pushable() {
  return window.isSecureContext && "serviceWorker" in navigator && "PushManager" in window;
}

function keyBytes(text) {
  const base = text.replace(/-/g, "+").replace(/_/g, "/");
  const raw = atob(base + "=".repeat((4 - (base.length % 4)) % 4));
  return Uint8Array.from(raw, (c) => c.charCodeAt(0));
}

function showNotify(problem) {
  const button = $("notify");
  button.hidden = !device || !device.push_key || !pushable();
  if (!device) return;
  button.setAttribute("aria-pressed", device.push ? "true" : "false");
  button.textContent = problem || (device.push ? "Notifying" : "Notify me");
}

async function togglePush() {
  const button = $("notify");
  button.disabled = true;
  try {
    const registration = await navigator.serviceWorker.register("sw.js");
    const existing = await registration.pushManager.getSubscription();
    if (existing) await existing.unsubscribe();
    if (device.push) {
      sendJSON({ type: "unsubscribe" });
    } else if (await Notification.requestPermission() !== "granted") {
      showNotify("Notifications blocked");
    } else {
      const subscription = await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: keyBytes(device.push_key),
      });
      sendJSON({ type: "subscribe", endpoint: subscription.endpoint });
    }
  } catch {
    showNotify("Can't notify here");
  } finally {
    button.disabled = false;
  }
}

$("notify").addEventListener("click", togglePush);

// Tells the hub whether the page is on screen; once it is, asks for the
// todos again and clears the notices it pushed.
function tellVisible() {
  const shown = document.visibilityState === "visible";
  sendJSON({ type: "visible", visible: shown });
  if (!shown) return;
  sendJSON({ type: "todos" });
  if (pushable()) {
    navigator.serviceWorker.getRegistration()
      .then((registration) => registration && registration.getNotifications({ tag: "greed" }))
      .then((notices) => notices && notices.forEach((notice) => notice.close()))
      .catch(() => {});
  }
}

// The connection ----------------------------------------------------------

function heard(message) {
  if (message.type === "paired" || message.type === "welcome") {
    device = message.device;
    showNotify();
    tellVisible();
  } else if (message.type === "todos") {
    renderTodos(message);
  } else if (message.type === "done" && isTodoWrite(message.of)) {
    todoProblem(null);
    if (message.of === "todo-add") $("todo-add").reset();
  } else if (message.type === "error" && isTodoWrite(message.of)) {
    todoProblem(message.message);
  } else if (message.type === "push") {
    device.push = message.on;
    showNotify();
  } else if (message.type === "error" && message.of === "push") {
    showNotify("Can't notify here");
  } else if (message.type === "kinds") {
    showKinds(message);
  } else if (message.type === "started" && message.session === starting?.key) {
    $("new").close();
    $("new-text").value = "";
    openAgent(message.agent, `${starting.title} in ${starting.name}`);
  } else if (message.type === "error" && message.session !== undefined) {
    $("new-note").hidden = false;
    $("new-note").textContent = message.message;
    $("new-start").disabled = false;
  } else if (message.type === "status") render(message);
  else if (message.type === "transcript" && chat && message.agent === chat.key) {
    applyChange(message.change);
  } else if (message.type === "transcript-ended" && chat && message.agent === chat.key) {
    note("This agent's session ended.", null);
  } else if (message.type === "done" && message.of === "reply") {
    drafts.delete(message.ask);
    $("list-note").hidden = true;
  } else if (message.type === "error" && message.ask !== undefined) {
    $("list-note").hidden = false;
    $("list-note").textContent = message.message;
    for (const button of document.querySelectorAll(".ask.form button.allow")) {
      button.disabled = false;
      button.textContent = "Send answers";
    }
  } else if (message.type === "done" && chat && message.agent === chat.key) {
    if (message.of === "send") {
      $("message").value = "";
      $("message").style.height = "auto";
    }
    $("send").disabled = false;
  } else if (message.type === "error" && message.kind === "unpaired") {
    forget();
    setLink("not paired", false);
    showPairing(message.message);
  } else if (message.type === "error" && message.kind === "refused") {
    setLink("refused", false);
    showPairing(message.message);
  } else if (message.type === "error" && chat && message.agent === chat.key) {
    $("send").disabled = false;
    note(message.message, "problem");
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
  setLink("connected", true);
  // Back after a drop: follow the agent that was open again.
  if (chat) sendJSON({ type: "open", agent: chat.key });
}

// Back from the background, look again at once rather than at the next try.
document.addEventListener("visibilitychange", () => {
  tellVisible();
  if (document.visibilityState === "visible" && !link && paired()) {
    clearTimeout(timer);
    connect();
  }
});

// Reloaded with an agent open: open it again once connected.
if (history.state && history.state.agent) openAgent(history.state.agent, history.state.label, true);
connect();
