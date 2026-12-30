// An agent's transcript, live, and talking to it.

import { $, ago, button, clock, el, mark, onMachine, tell, visible } from "./dom.js";
import * as choose from "./choose.js";
import * as docs from "./docs.js";
import * as files from "./files.js";
import { hubOf } from "./hubs.js";
import { markdown } from "./markdown.js";
import * as photos from "./photos.js";

let send = null;
// The agent open: its key and what it's called, its entries as the hub sent
// them and the elements drawn for them, which folded rows and runs of steps
// are open and the lines the runs show. The entries are those from `first`
// on; the ones before come when asked for.
let chat = null;
// What each hub said it can, by its id, and what the agent's does.
const can = new Map();
// Whether it hands out images and takes photos; an older one doesn't.
let images = false;
// Whether it takes other files.
let takesFiles = false;
// Whether it lists what a slash command takes.
let choices = false;
// Whether it hands out the docs agents write.
let written = false;
// Whether it takes back messages queued for an agent.
let unqueues = false;
// Whether the agent open works and can be stopped.
let stoppable = false;
// Whether a message is on its way, and until when the button rests after one.
let sending = false;
let rests = 0;
// Whether the transcript is scrolled to its end, where it then stays as the
// room it has changes: a keyboard coming up, a question, a longer message.
let atEnd = true;

/** The key of the agent open, or null. */
export const current = () => chat && chat.key;

/** The machine the agent open is on, when there are several. */
export const machine = () => chat && chat.about.machine;

/** Says how many others wait for you. */
export function others(waiting) {
  const count = $("chat-others");
  count.hidden = waiting === 0;
  count.textContent = `◆ ${waiting}`;
  count.setAttribute("aria-label", waiting === 1 ? "1 other waits for you" : `${waiting} others wait for you`);
}

function note(text, kind) {
  tell("chat-note", text);
  $("chat-note").className = kind ? `note ${kind}` : "note";
}

// Its name and where it works, as told when it was opened and then as the
// list says: a new one gets its name once it has answered.
function describe(about) {
  chat.about = about;
  $("chat").setAttribute("aria-label", `${about.label}, ${onMachine(about.project, about.machine)}`);
  $("chat-project").textContent = about.project;
  // The status line says the project; no need to say it twice.
  tell("chat-name", about.label === about.project ? null : about.label);
}

// What's typed and not sent, by the agent it's for.
const drafts = new Map();

// Puts what's in the box away with the agent it's for.
function putAway() {
  if (chat) drafts.set(chat.key, $("message").value);
  $("message").value = "";
}

export function open(key, about) {
  putAway();
  // One open beside the chat was the last agent's.
  docs.close();
  chat = { key, about, first: 0, entries: [], nodes: [], open: new Set(), steps: new Set(), lines: new Map(), shown: new Map(), asking: "", session: null };
  learn();
  atEnd = true;
  photos.reset((image) => send({ type: "image", agent: key, image }));
  files.reset((piece) => send({ type: "file", agent: key, ...piece }));
  describe(about);
  document.body.dataset.chat = "open";
  $("message").value = drafts.get(key) || "";
  grow();
  $("entries").replaceChildren();
  showAsking();
  $("earlier").hidden = true;
  $("chat-empty").hidden = true;
  showState();
  note(null);
  showSlash();
  follow();
  // On a phone this would bring up the keyboard over what you came to read.
  if (matchMedia("(pointer: fine)").matches) $("message").focus();
}

/** Follows the agent open, again after the connection dropped. */
export function follow() {
  if (!chat) return;
  // Whether a message on its way got there shows in the transcript.
  sending = false;
  showSend();
  chat.again = true;
  // An answer may have been lost on its way: the question comes back to tap.
  showAsking(true);
  // Its answer went with the connection it was asked on.
  chat.asked = null;
  send({ type: "open", agent: chat.key, tail: true });
  if (written) docs.count(chat.key);
  photos.again();
  files.again();
}

/** Takes what the hub says it can as this device signs in. */
export function welcomed(hub, message) {
  can.set(hub, message);
  if (!chat || hubOf(chat.key) !== hub) return;
  learn();
  docs.again();
  // Back after a drop, or here for the first time.
  follow();
  showState();
}

// Takes what the hub of the agent open said it can.
function learn() {
  const said = can.get(hubOf(chat.key)) ?? {};
  images = said.images === true;
  takesFiles = said.files === true;
  choices = said.choices === true;
  written = said.docs === true;
  unqueues = said.unqueue === true;
  docs.learn(said);
}

export function close() {
  if (!chat) return;
  putAway();
  send({ type: "close" });
  $("background").close();
  choose.close();
  docs.close();
  chat = null;
  delete document.body.dataset.chat;
  showState();
  showSlash();
}

/** The agent open is reached through another hub now, which has it as `key`. */
export function moved(key, about) {
  const text = $("message").value;
  open(key, about);
  $("message").value = text;
  grow();
}

/** Takes the name the list has for it now. */
export function renamed(about) {
  if (JSON.stringify(about) !== JSON.stringify(chat.about)) describe(about);
}

// The longest title sure to fit on a phone; a longer one opens to show whole.
const SHORT_TITLE = 30;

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
  details.append(head, body);
  return details;
}

const isOpen = (entry) => entry.permission && !entry.chosen;

// How long a question shows before its buttons work, so a tap meant for what
// was there before doesn't answer it.
const ANSWER_PAUSE = 700;

// Has the buttons of `permission` wait until it's been answerable for a while.
function settle(permission, buttons) {
  const key = permission.id || permission.title;
  if (!chat.shown.has(key)) chat.shown.set(key, Date.now());
  const left = chat.shown.get(key) + ANSWER_PAUSE - Date.now();
  if (left <= 0) return;
  for (const one of buttons) one.disabled = true;
  setTimeout(() => {
    for (const one of buttons) one.disabled = false;
  }, left);
}

const waits = () => chat?.session?.status === "waiting";

// Shows what it asks, right above the box: one question at a time, the first
// asked, as in the editor. One that didn't change is left as it is, however
// far it's scrolled and whatever is tapped in it, unless `again`.
function showAsking(again) {
  const open = waits() ? chat.entries.filter(isOpen) : [];
  const now = JSON.stringify(open);
  const place = $("asking");
  if (now === chat.asking && !again) return;
  chat.asking = now;
  place.hidden = open.length === 0;
  place.replaceChildren();
  if (open.length === 0) return;
  place.append(permissionNode(open[0], true));
  if (open.length > 1) place.append(el("p", "note", `${open.length - 1} more after this one.`));
}

// A question: `asking` while it's yours to answer, else what came of it.
function permissionNode(entry, asking) {
  const permission = entry.permission;
  const card = el("div", asking ? "question" : "question answered");
  card.append(mark(asking ? "waiting" : entry.chosen ? "completed" : "idle", asking ? "" : "answered"));
  card.append(el("p", "title", visible(permission.title)));
  if (permission.flagged) card.append(el("p", "flagged", visible(permission.flagged)));
  // The whole of what you'd allow, never cut, and as it's written: Markdown
  // would show a link without where it goes.
  if (permission.command) card.append(el("pre", "whole command", visible(permission.command)));
  for (const text of [permission.url, permission.preview, permission.locations?.join("\n")]) {
    if (text) card.append(el("pre", "whole", visible(text)));
  }
  if (permission.always) {
    card.append(el("p", "covers", "Allow always covers:"), el("pre", "whole", visible(permission.always)));
  }
  if (!asking) {
    card.append(el("p", "chosen", entry.chosen || "no longer asked"));
    return card;
  }
  const row = el("div", "options");
  for (const option of permission.options) {
    const allows = !/^reject/.test(option.kind || "");
    // Questions only you may answer, firm ones, take a second tap to allow.
    let armed = false;
    const name = visible(option.name);
    const answer = button(allows ? "option allow" : "option", name, () => {
      if (permission.firm && allows && !armed) {
        armed = true;
        answer.textContent = `Tap again: ${name}`;
        setTimeout(() => {
          armed = false;
          answer.textContent = name;
        }, 4000);
        return;
      }
      const message = { type: "answer", agent: chat.key, question: permission.id, option: option.id, confirmed: armed };
      const draft = $("message").value.trim();
      if (!allows && draft) message.note = draft;
      if (send(message)) {
        for (const other of row.children) other.disabled = true;
        if (message.note) {
          $("message").value = "";
          showSlash();
        }
      }
    });
    row.append(answer);
  }
  settle(permission, [...row.children]);
  card.append(row);
  return card;
}

// What stands for an image in the text, where the image itself shows.
const CHIPS = /\n?🖼 image [^\n]*$/;
const STAND_IN = /\n?\[image\]/g;

// An entry as an element. One it can't draw says so, and leaves the rest of
// the chat as it is.
function entryNode(entry, index) {
  try {
    return drawEntry(entry, index);
  } catch (error) {
    console.error(error);
    return el("li", `entry ${entry?.kind}`, "This can't be shown here; it's in the editor.");
  }
}

function drawEntry(entry, index) {
  const shown = images && entry.images ? photos.pictures(entry.images) : null;
  const words = (text) => (shown ? (text || "").replace(CHIPS, "").replace(STAND_IN, "").trim() : text);
  const item = el("li", `entry ${entry.kind}`);
  switch (entry.kind) {
    case "user": {
      const text = words(entry.text);
      item.append(mark("you"));
      if (text) item.append(el("p", null, text));
      if (shown) item.append(shown);
      break;
    }
    case "agent":
      item.append(markdown(words(entry.text)));
      if (shown) item.append(shown);
      break;
    case "thought": {
      const text = entry.text || "";
      const first = text.split("\n")[0];
      item.append(fold(index, "thought", [mark("folded", "Thought"), el("span", "tool-title", first)], el("pre", "thought-text", text)));
      break;
    }
    case "tool": {
      if (written && entry.doc) {
        item.append(docs.card(chat.key, entry.doc));
        break;
      }
      const tool = entry.tool;
      // What the agent says it's for, else what it is; the rest once opened.
      const title = tool.description || tool.title;
      const summary = [mark(tool.status), el("span", "tool-title", title)];
      const detail = words((tool.detail && tool.detail[0]) || "");
      if (detail) summary.push(el("span", "detail", detail));
      const output = words(tool.output || "");
      const named = !tool.description && tool.title.endsWith(tool.command);
      const command = named ? "" : tool.command;
      if (command || output || title.length > SHORT_TITLE) {
        const body = el("div");
        if (command) body.append(el("pre", "command", command));
        if (output) body.append(el("pre", null, (tool.cut ? "…\n" : "") + output));
        item.append(fold(index, "tool", summary, body));
      } else {
        const row = el("div", "tool");
        row.append(...summary);
        item.append(row);
      }
      // Its images show under it, folded or not.
      if (shown) item.append(shown);
      break;
    }
    case "plan": {
      const list = el("ul", "plan");
      for (const step of entry.items || []) {
        const line = el("li", step.status);
        line.append(mark(step.status), step.text);
        list.append(line);
      }
      item.append(list);
      break;
    }
    case "permission":
      // One to answer is above the box instead.
      item.hidden = waits() && isOpen(entry);
      if (!item.hidden) item.append(permissionNode(entry, false));
      break;
    default:
      item.append(el("p", "note", entry.text || ""));
  }
  return item;
}

// How long what it does now has taken, on the row that says what that is.
const took = el("span", "took");
const showTook = () => {
  took.textContent = chat?.since ? clock((Date.now() - chat.since) / 1000) : "";
};
setInterval(showTook, 1000);

const runs = (entry) => entry?.kind === "tool" && !["completed", "failed"].includes(entry.tool.status);

// What it does now, as the transcript's last row. A step under way has a row
// already; its turn done, it's the newest of what it left running, as it may
// go on from there by itself.
function showNow() {
  const session = chat?.session;
  const row = $("now");
  const last = chat ? chat.entries.length - 1 : -1;
  const newest = chat?.background?.at(-1);
  let what = null;
  let seconds;
  took.remove();
  row.hidden = true;
  row.replaceChildren();
  if (session?.status === "working") {
    seconds = session.seconds;
    if (runs(chat.entries[last])) {
      const title = chat.nodes[last].querySelector(".tool-title");
      title.classList.add("wave");
      title.parentNode.append(took);
    } else what = ["working", session.doing || session.tool || "working"];
  } else if (session?.status === "idle" && newest) {
    seconds = Date.now() / 1000 - newest.since;
    what = ["background", newest.description];
  }
  if (what) {
    row.hidden = false;
    row.append(mark(what[0]), el("span", "tool-title wave", what[1]), took);
  }
  if (chat) chat.since = typeof seconds === "number" ? Date.now() - seconds * 1000 : null;
  showTook();
}

const STATES = { working: "working", waiting: "asks you", idle: "idle", failed: "failed" };

// Its state, on the status line, and what else is there about it.
function showState() {
  const session = chat && chat.session;
  // A turn that failed shows as failed, as in the agents list, until the next.
  const state = session && session.failed && session.status === "idle" ? "failed" : (session && session.status) || "";
  const pill = $("chat-state");
  pill.className = `pill state ${state}`;
  const word = STATES[state] || state || "opening";
  pill.textContent = word;
  pill.setAttribute("aria-label", `${word}. Switch agent`);
  pill.hidden = !chat;
  $("chat-place").hidden = !chat;
  // What it left running, working or not.
  const background = (chat && chat.background) || [];
  const chip = $("chat-background");
  chip.hidden = background.length === 0;
  chip.replaceChildren(`◌ ${background.length}`, el("span", "wide", " in background"));
  chip.setAttribute("aria-label", `${background.length} in the background`);
  if ($("background").open) showBackground();
  // Only once its project has docs to show.
  $("docs-open").hidden = !written || !chat || !docs.has(chat.key);
  $("photo").hidden = !images || !session || !session.images;
  $("photo-files").accept = takesFiles && session?.files ? "" : "image/*";
  $("message").placeholder = state === "waiting" ? "Or say what to do instead" : "Message";
  stoppable = state === "working" && Boolean(session.stops);
  showSend();
  showQueued();
}

// What you sent while it worked, at the end until it goes, to take back.
function showQueued() {
  const session = chat?.session;
  const queued = session?.queued || [];
  $("queued").hidden = queued.length === 0;
  $("queued-text").textContent = queued.join("\n\n");
  $("unqueue").hidden = !unqueues || !session?.unqueues;
}

// Puts the messages taken back in the box, before what's typed there.
function takenBack(text) {
  if (!text) {
    note("Nothing of yours is queued any more.");
    return;
  }
  const box = $("message");
  box.value = box.value.trim() ? `${text}\n\n${box.value}` : text;
  grow();
  showSlash();
  showSend();
  box.focus();
}

// What a kind of tool call adds up to, as words for how many, as the
// editor says it.
const DID = {
  read: (n) => `read ${n}`,
  search: (n) => (n === 1 ? "1 search" : `${n} searches`),
  edit: (n) => (n === 1 ? "1 edit" : `${n} edits`),
  execute: (n) => `ran ${n}`,
  fetch: (n) => `fetched ${n}`,
};

// Whether entry `i` can fold into a run of steps: a tool call that's done,
// with no images or doc to show, or a thought between them that's no longer coming.
function foldable(i) {
  const entry = chat.entries[i];
  if (entry.kind === "thought") return i < chat.entries.length - 1 && !entry.open;
  const tool = entry.kind === "tool" && entry.tool;
  return Boolean(tool) && (tool.status === "completed" || tool.status === "failed") && !(images && entry.images) && !(written && entry.doc);
}

// The line a run of steps, entries `first` to `last`, shows folded.
function stepsLine(first, last) {
  const calls = chat.entries.slice(first, last + 1).filter((entry) => entry.kind === "tool");
  const failed = calls.filter((entry) => entry.tool.status === "failed").length;
  const parts = [`${calls.length} steps`];
  for (const [kind, words] of Object.entries(DID)) {
    const n = calls.filter((entry) => entry.tool.kind === kind).length;
    if (n) parts.push(words(n));
  }
  const other = calls.filter((entry) => !DID[entry.tool.kind]).length;
  if (other) parts.push(`${other} other`);
  if (failed) parts.push(`${failed} failed`);
  return { text: parts.join(" · "), failed };
}

// Folds each run of finished tool calls long enough to one line, as the
// editor does (`agent-fold-steps`); tapped, it opens to the calls. Only the
// runs from entry `from` on are drawn again, so a streamed change to the
// last entry doesn't redo a long chat.
function foldSteps(from = 0) {
  const entries = chat.entries;
  // A run from before `from` may reach it. A thought only folds when
  // something follows it, so one may have stopped a run before and not now.
  let i = Math.min(from, entries.length);
  while (i > 0 && (foldable(i - 1) || entries[i - 1].kind === "thought")) i -= 1;
  for (const [key, line] of chat.lines) {
    if (key < chat.first + i) continue;
    line.remove();
    chat.lines.delete(key);
  }
  const at = chat.session?.fold_steps ?? 3;
  while (i < entries.length) {
    let last = i;
    let calls = 0;
    if (entries[i].kind === "tool") {
      for (let j = i; j < entries.length && foldable(j); j += 1) {
        if (entries[j].kind === "tool") {
          last = j;
          calls += 1;
        }
      }
    }
    // Too short to fold, and so is any run starting inside it.
    if (at <= 0 || calls < at) {
      for (let k = i; k <= last; k += 1) chat.nodes[k].classList.remove("folded");
      i = last + 1;
      continue;
    }
    const key = chat.first + i;
    const opened = chat.steps.has(key);
    const { text, failed } = stepsLine(i, last);
    const row = button("tool steps", "", () => {
      if (chat.steps.has(key)) chat.steps.delete(key);
      else chat.steps.add(key);
      foldSteps(key - chat.first);
    });
    row.setAttribute("aria-expanded", String(opened));
    row.append(
      mark(failed ? "failed" : "completed"),
      el("span", "tool-title", opened ? `${calls} steps` : text),
      el("span", "detail", opened ? "▾" : "›"),
    );
    const line = el("li", "entry steps");
    line.append(row);
    chat.nodes[i].before(line);
    chat.lines.set(key, line);
    for (let k = i; k <= last; k += 1) chat.nodes[k].classList.toggle("folded", !opened);
    i = last + 1;
  }
}

// The list of what it left running, which the chip opens.
function showBackground() {
  const background = (chat && chat.background) || [];
  if (background.length === 0) {
    $("background").close();
    return;
  }
  $("background-list").replaceChildren(...background.map((task) => {
    const row = el("li", "background-task");
    row.append(el("span", null, task.description), el("span", "when", ago(task.since)));
    return row;
  }));
}

const nearEnd = (view) => view.scrollTop + view.clientHeight >= view.scrollHeight - 80;

function toEnd() {
  const view = $("transcript");
  view.scrollTop = view.scrollHeight;
  atEnd = true;
}

// Applies a change from the hub: the entries from `from` on are replaced.
function applyChange(change) {
  const list = $("entries");
  const view = $("transcript");
  // At the end already, or your message is what's new.
  const sent = chat.sent && change.entries.some((entry) => entry.kind === "user");
  if (sent) chat.sent = false;
  const near = sent || atEnd || nearEnd(view);
  const statusBefore = chat.session && chat.session.status;
  if (change.session) {
    chat.session = change.session;
    // How long each has run counts on here.
    const now = Math.floor(Date.now() / 1000);
    chat.background = (change.session.background || []).map((task) => ({ ...task, since: now - task.seconds }));
    showState();
  }
  const from = change.from - 1;
  // What's here is let go when what came doesn't follow on it: some went
  // missing while the connection was gone, or it's another conversation.
  const at = from - chat.first;
  const same = !chat.again || chat.entries.length === 0
    || JSON.stringify(chat.entries[at]) === JSON.stringify(change.entries[0]);
  chat.again = false;
  if (at < 0 || at > chat.entries.length || !same) {
    chat.first = from;
    chat.entries = [];
    chat.open.clear();
    chat.steps.clear();
    for (const line of chat.lines.values()) line.remove();
    chat.lines.clear();
  }
  chat.entries.length = Math.min(chat.entries.length, from - chat.first);
  chat.entries.push(...change.entries);
  for (const { doc } of change.entries) if (doc) docs.wrote(chat.key, doc.name);
  // Whether a question shows here follows whether it still waits.
  const restated = statusBefore !== (chat.session && chat.session.status);
  const redrawFrom = restated ? 0 : from - chat.first;
  for (const node of chat.nodes.splice(redrawFrom)) node.remove();
  const nodes = chat.entries.slice(redrawFrom).map((entry, i) => entryNode(entry, chat.first + redrawFrom + i));
  chat.nodes.push(...nodes);
  list.append(...nodes);
  foldSteps(redrawFrom);
  showNow();
  showAsking();
  $("chat-empty").hidden = chat.first + chat.entries.length > 0;
  showEarlier();
  if (near) toEnd();
}

// Offers what came before what's here, when there's any.
function showEarlier() {
  const button = $("earlier");
  button.hidden = chat.first === 0;
  button.disabled = chat.asked === chat.first;
}

function askEarlier() {
  const button = $("earlier");
  if (!chat || button.hidden || button.disabled) return;
  if (send({ type: "earlier", agent: chat.key, before: chat.first + 1 })) chat.asked = chat.first;
  showEarlier();
}

// Puts entries from before in front, and keeps what's on screen in place.
function addEarlier({ before, from, entries, why }) {
  if (before !== chat.first + 1) return;
  if (why) {
    note(`Can't show what came earlier: ${why}`, "problem");
    chat.asked = null;
    showEarlier();
    return;
  }
  const view = $("transcript");
  const below = view.scrollHeight - view.scrollTop;
  chat.first = from - 1;
  chat.entries.unshift(...entries);
  const nodes = entries.map((entry, i) => entryNode(entry, from - 1 + i));
  chat.nodes.unshift(...nodes);
  $("entries").prepend(...nodes);
  showAsking();
  foldSteps(entries.length);
  showEarlier();
  view.scrollTop = view.scrollHeight - below;
}

/** Handles what the hub says about the agent open; false for anything else. */
export function heard(message) {
  if (choose.heard(message) || docs.heard(message)) return true;
  if (!chat || message.agent !== chat.key) return false;
  if (message.type === "transcript") {
    applyChange(message.change);
  } else if (message.type === "earlier") {
    addEarlier(message);
  } else if (message.type === "transcript-ended") {
    if (message.why) note(`Can't follow this agent: ${message.why}`, "problem");
    else note("This agent's session ended.");
  } else if (message.type === "image") {
    photos.arrived(message);
  } else if (message.type === "file") {
    files.heard(message);
  } else if (message.type === "done") {
    if (message.of === "send") {
      photos.sent();
      files.sent();
      $("message").value = "";
      grow();
      showSlash();
      // A second tap on Send must not land on Stop.
      rests = Date.now() + ANSWER_PAUSE;
      setTimeout(showSend, ANSWER_PAUSE);
    } else if (message.of === "unqueue") {
      takenBack(message.text);
    }
    sending = false;
    showSend();
  } else if (message.type === "error") {
    sending = false;
    showSend();
    note(message.message, "problem");
    if (message.of === "answer") showAsking(true);
  } else return false;
  return true;
}

// The slash commands there are.
const commands = () => chat?.session?.commands || [];

// Opens the list of what the slash command `c` takes, in place of what's in
// the box; false when there's none to pick from.
function pick(c) {
  if (!choices || !c?.choices) return false;
  $("message").value = "";
  grow();
  showSlash();
  choose.show(chat.key, c.name);
  return true;
}

// While a command's name is typed after a slash, the commands it could be,
// above the box; a tap writes it in, or lists what it takes.
function showSlash() {
  const list = $("slash");
  const box = $("message");
  const typed = /^\/(\S*)$/.exec(box.value);
  const matching = typed ? commands().filter((c) => c.name.startsWith(typed[1])) : [];
  list.hidden = matching.length === 0;
  list.replaceChildren(...matching.map((c) => {
    const row = button("slash-command", "", () => {
      if (pick(c)) return;
      box.value = `/${c.name} `;
      box.focus();
      showSlash();
    });
    // Before the keyboard takes the tap as a move away from the box.
    row.addEventListener("pointerdown", (event) => event.preventDefault());
    row.append(el("span", "name", `/${c.name}`), el("span", "about", c.hint ? `${c.description} (${c.hint})` : c.description));
    const item = el("li");
    item.append(row);
    return item;
  }));
}

// The box as high as what's in it.
function grow() {
  const box = $("message");
  box.style.height = "auto";
  box.style.height = `${Math.min(box.scrollHeight, 200)}px`;
}

// While it works and there's nothing to send, the send button stops it
// instead; something typed or picked makes it send again, queued.
function showSend() {
  const button = $("send");
  const something = $("message").value.trim() !== "" || photos.count() > 0 || files.count() > 0;
  const stop = stoppable && !something && !sending && Date.now() >= rests;
  button.textContent = stop ? "Stop" : "Send";
  button.setAttribute("aria-label", stop ? "Stop the agent" : "Send");
  button.classList.toggle("stop", stop);
  button.disabled = sending || (!something && !stop);
}

const stop = () => send({ type: "stop", agent: chat.key });

const isImage = (file) => file.type.startsWith("image/");

// Adds what's picked, pasted or dropped to the next message.
async function attach(list) {
  note(null);
  const others = list.filter((file) => !isImage(file));
  if (others.length > 0) {
    if (takesFiles && chat?.session?.files) files.add(others);
    else note("The Greed there is too old for files: it takes images only.", "problem");
  }
  const problem = await photos.add(list.filter(isImage));
  if (problem) note(problem, "problem");
}

/** Asks with `sender`; `opened(key, about)` shows another agent. */
export function setup(sender, opened) {
  send = sender;
  photos.setup(showSend);
  files.setup(showSend, (text) => note(text, "problem"));
  choose.setup(sender, (key, label) => opened(key, { ...chat.about, label }));
  docs.setup(sender, showState);
  $("docs-open").addEventListener("click", () => chat && docs.list(chat.key));
  $("earlier").addEventListener("click", askEarlier);
  // Reached by scrolling up, it's as good as tapped.
  $("transcript").addEventListener("scroll", ({ target }) => {
    atEnd = nearEnd(target);
    if (target.scrollTop < 600) askEarlier();
  }, { passive: true });
  new ResizeObserver(() => atEnd && toEnd()).observe($("transcript"));
  $("photo").addEventListener("click", () => $("photo-files").click());
  $("photo-files").addEventListener("change", ({ target }) => {
    const list = [...target.files];
    // So picking the same one again counts as a change.
    target.value = "";
    attach(list);
  });
  $("unqueue").addEventListener("click", () => chat && send({ type: "unqueue", agent: chat.key }));
  $("chat-background").addEventListener("click", () => {
    showBackground();
    $("background").showModal();
  });
  $("background-close").addEventListener("click", () => $("background").close());
  const box = $("message");
  box.addEventListener("input", grow);
  box.addEventListener("input", showSlash);
  box.addEventListener("input", showSend);
  box.addEventListener("paste", (event) => {
    const list = [...event.clipboardData.files];
    if ($("photo").hidden || list.length === 0) return;
    event.preventDefault();
    attach(list);
  });
  // Files dropped on the chat, as on Greed's window.
  const pane = $("composer").parentElement;
  pane.addEventListener("dragover", (event) => {
    if (event.dataTransfer.types.includes("Files")) event.preventDefault();
  });
  pane.addEventListener("drop", (event) => {
    const list = [...event.dataTransfer.files];
    if (list.length === 0) return;
    event.preventDefault();
    if (!$("photo").hidden) attach(list);
  });
  box.addEventListener("keydown", (event) => {
    if (event.isComposing) return;
    if (event.key === "Escape") {
      if (!$("slash").hidden) $("slash").hidden = true;
      else if (stoppable) stop();
      return;
    }
    if (event.key !== "Enter" || event.shiftKey) return;
    // With a keyboard enter sends, as in the editor; on a phone it's a new
    // line, and the button sends.
    if (event.ctrlKey || event.metaKey || matchMedia("(pointer: fine)").matches) {
      event.preventDefault();
      $("composer").requestSubmit();
    }
  });
  // The keyboard stays up.
  $("send").addEventListener("pointerdown", (event) => event.preventDefault());
  // Only the button stops it: enter in an empty box does nothing.
  $("send").addEventListener("click", (event) => {
    if (!event.currentTarget.classList.contains("stop")) return;
    event.preventDefault();
    stop();
  });
  $("composer").addEventListener("submit", (event) => {
    event.preventDefault();
    const text = box.value.trim();
    if (!chat || sending) return;
    if (photos.busy() || files.busy()) {
      note(files.busy() ? "The files aren't all there yet." : "The photos aren't ready yet.");
      return;
    }
    if (text.startsWith("/") && pick(commands().find((c) => text === `/${c.name}`))) return;
    const pictures = photos.take();
    const others = files.take();
    if (!text && pictures.length === 0 && others.length === 0) return;
    // Each on its own, since a message may only be so big.
    for (const data of pictures) send({ type: "photo", data });
    if (send({ type: "send", agent: chat.key, text, files: others })) {
      chat.sent = true;
      sending = true;
      showSend();
      note(null);
    } else {
      note("Not connected. Send it once it is.", "problem");
    }
  });
}
