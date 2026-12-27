// An agent's transcript, live, and talking to it.

import { $, button, el, onMachine, tell } from "./dom.js";
import { markdown } from "./markdown.js";
import * as photos from "./photos.js";

let send = null;
// The agent open: its key and what it's called, its entries as the hub sent
// them and the elements drawn for them, and which folded rows are open. The
// entries are those from `first` on; the ones before come when asked for.
let chat = null;
// Whether the hub hands out images and takes photos; an older one doesn't.
let images = false;

/** The key of the agent open, or null. */
export const current = () => chat && chat.key;

function note(text, kind) {
  tell("chat-note", text);
  $("chat-note").className = kind ? `note ${kind}` : "note";
}

// Its name and where it works, as told when it was opened and then as the
// list says: a new one gets its name once it has answered.
function describe(about) {
  chat.about = about;
  $("chat-title").textContent = about.label;
  $("chat-where").textContent = onMachine(about.project, about.machine);
}

export function open(key, about) {
  chat = { key, about, first: 0, entries: [], nodes: [], open: new Set(), session: null };
  photos.reset((image) => send({ type: "image", agent: key, image }));
  describe(about);
  document.body.dataset.chat = "open";
  $("entries").replaceChildren();
  $("earlier").hidden = true;
  $("chat-empty").hidden = true;
  showState();
  note(null);
  follow();
  // On a phone this would bring up the keyboard over what you came to read.
  if (matchMedia("(pointer: fine)").matches) $("message").focus();
}

/** Follows the agent open, again after the connection dropped. */
export function follow() {
  if (!chat) return;
  // Whether a message on its way got there shows in the transcript.
  $("send").disabled = false;
  chat.again = true;
  // Its answer went with the connection it was asked on.
  chat.asked = null;
  send({ type: "open", agent: chat.key, tail: true });
  photos.again();
}

/** Takes what the hub says it can as this device signs in. */
export function welcomed(message) {
  images = message.images === true;
  showState();
}

export function close() {
  if (!chat) return;
  send({ type: "close" });
  chat = null;
  delete document.body.dataset.chat;
  showState();
}

/** Takes the name the list has for it now. */
export function renamed(about) {
  if (about.label !== chat.about.label) describe(about);
}

const GLYPHS = { completed: "✓", failed: "✗", in_progress: "●", pending: "○" };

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

function permissionNode(entry, waiting) {
  const permission = entry.permission;
  const card = el("div", entry.chosen || !waiting ? "question answered" : "question");
  card.append(el("p", "title", permission.title));
  if (permission.flagged) card.append(el("p", "flagged", permission.flagged));
  // The whole of what you'd allow, never cut.
  const whole = permission.command || permission.url;
  if (whole) card.append(el("pre", "whole", whole));
  if (permission.preview) {
    const preview = el("div");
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
    // Questions only you may answer, firm ones, take a second tap to allow.
    let armed = false;
    const answer = button(allows ? "option allow" : "option", option.name, () => {
      if (permission.firm && allows && !armed) {
        armed = true;
        answer.textContent = `Tap again: ${option.name}`;
        setTimeout(() => {
          armed = false;
          answer.textContent = option.name;
        }, 4000);
        return;
      }
      const message = { type: "answer", agent: chat.key, option: option.id };
      const draft = $("message").value.trim();
      if (!allows && draft) message.note = draft;
      if (send(message)) {
        for (const other of row.children) other.disabled = true;
        if (message.note) $("message").value = "";
      }
    });
    row.append(answer);
  }
  card.append(row);
  return card;
}

// What stands for an image in the text, where the image itself shows.
const CHIPS = /\n?🖼 image [^\n]*$/;
const STAND_IN = /\n?\[image\]/g;

function entryNode(entry, index) {
  const shown = images && entry.images ? photos.pictures(entry.images) : null;
  const words = (text) => (shown ? (text || "").replace(CHIPS, "").replace(STAND_IN, "").trim() : text);
  const item = el("li", `entry ${entry.kind}`);
  const waiting = chat.session && chat.session.status === "waiting";
  switch (entry.kind) {
    case "user": {
      const text = words(entry.text);
      // Around both, beside the ›.
      const body = el("div");
      if (text) body.append(el("p", null, text));
      if (shown) body.append(shown);
      item.append(body);
      break;
    }
    case "agent":
      item.append(markdown(words(entry.text)));
      if (shown) item.append(shown);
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
      // What the agent says it's for, else what it is; the rest once opened.
      const title = tool.description || tool.title;
      const summary = [el("span", `glyph ${tool.status || ""}`, glyph), el("span", "tool-title", title)];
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

// Its state, on the status line: the mode pill, and what it does.
function showState() {
  const session = chat && chat.session;
  const state = (session && session.status) || "";
  const pill = $("chat-state");
  pill.className = `pill state ${state}`;
  pill.textContent = state === "waiting" ? "for you" : state || "opening";
  pill.hidden = !chat;
  const doing = state === "working" ? session.doing || session.tool || "" : "";
  const queued = session && session.queued && session.queued.length ? `${session.queued.length} queued` : "";
  $("chat-doing").textContent = [doing, queued].filter(Boolean).join(", ");
  $("photo").hidden = !images || !session || !session.images;
  $("stop").hidden = !/^(working|waiting)$/.test(state) || !session.stops;
}

// Applies a change from the hub: the entries from `from` on are replaced.
function applyChange(change) {
  const list = $("entries");
  const view = $("transcript");
  // At the end already, or your message is what's new.
  const sent = chat.sent && change.entries.some((entry) => entry.kind === "user");
  if (sent) chat.sent = false;
  const near = sent || view.scrollTop + view.clientHeight >= view.scrollHeight - 80;
  const statusBefore = chat.session && chat.session.status;
  if (change.session) {
    chat.session = change.session;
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
  }
  chat.entries.length = Math.min(chat.entries.length, from - chat.first);
  chat.entries.push(...change.entries);
  // A question's buttons follow whether it still waits.
  const restated = statusBefore !== (chat.session && chat.session.status);
  const redrawFrom = restated ? 0 : from - chat.first;
  for (const node of chat.nodes.splice(redrawFrom)) node.remove();
  const nodes = chat.entries.slice(redrawFrom).map((entry, i) => entryNode(entry, chat.first + redrawFrom + i));
  chat.nodes.push(...nodes);
  list.append(...nodes);
  $("chat-empty").hidden = chat.first + chat.entries.length > 0;
  showEarlier();
  if (near) view.scrollTop = view.scrollHeight;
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
  const nodes = entries.map((entry, i) => entryNode(entry, from - 1 + i));
  chat.first = from - 1;
  chat.entries.unshift(...entries);
  chat.nodes.unshift(...nodes);
  $("entries").prepend(...nodes);
  showEarlier();
  view.scrollTop = view.scrollHeight - below;
}

/** Handles what the hub says about the agent open; false for anything else. */
export function heard(message) {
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
  } else if (message.type === "done") {
    if (message.of === "send") {
      photos.sent();
      $("message").value = "";
      grow();
    }
    $("send").disabled = false;
  } else if (message.type === "error") {
    $("send").disabled = false;
    note(message.message, "problem");
  } else return false;
  return true;
}

// The box as high as what's in it.
function grow() {
  const box = $("message");
  box.style.height = "auto";
  box.style.height = `${Math.min(box.scrollHeight + 2, 200)}px`;
}

async function addPhotos(files) {
  note(null);
  const problem = await photos.add(files);
  if (problem) note(problem, "problem");
}

export function setup(sender) {
  send = sender;
  photos.setup();
  $("earlier").addEventListener("click", askEarlier);
  // Reached by scrolling up, it's as good as tapped.
  $("transcript").addEventListener("scroll", ({ target }) => {
    if (target.scrollTop < 600) askEarlier();
  }, { passive: true });
  $("photo").addEventListener("click", () => $("photo-files").click());
  $("photo-files").addEventListener("change", ({ target }) => {
    const files = [...target.files];
    // So picking the same one again counts as a change.
    target.value = "";
    addPhotos(files);
  });
  $("stop").addEventListener("click", () => chat && send({ type: "stop", agent: chat.key }));
  const box = $("message");
  box.addEventListener("input", grow);
  box.addEventListener("paste", (event) => {
    const files = [...event.clipboardData.files].filter((file) => file.type.startsWith("image/"));
    if ($("photo").hidden || files.length === 0) return;
    event.preventDefault();
    addPhotos(files);
  });
  box.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.isComposing || event.shiftKey) return;
    // With a keyboard enter sends, as in the editor; on a phone it's a new
    // line, and the button sends.
    if (event.ctrlKey || event.metaKey || matchMedia("(pointer: fine)").matches) {
      event.preventDefault();
      $("composer").requestSubmit();
    }
  });
  $("composer").addEventListener("submit", (event) => {
    event.preventDefault();
    const text = box.value.trim();
    if (!chat || $("send").disabled) return;
    if (photos.busy()) {
      note("The photos aren't ready yet.");
      return;
    }
    const pictures = photos.take();
    if (!text && pictures.length === 0) return;
    // Each on its own, since a message may only be so big.
    for (const data of pictures) send({ type: "photo", data });
    if (send({ type: "send", agent: chat.key, text })) {
      chat.sent = true;
      $("send").disabled = true;
      note(null);
    } else {
      note("Not connected. Send it once it is.", "problem");
    }
  });
}
