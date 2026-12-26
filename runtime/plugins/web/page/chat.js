// An agent's transcript, live, and talking to it.

import { $, button, el, onMachine, tell } from "./dom.js";
import { markdown } from "./markdown.js";

let send = null;
// The agent open: its key and what it's called, its entries as the hub sent
// them and the elements drawn for them, and which folded rows are open.
let chat = null;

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
  chat = { key, about, entries: [], nodes: [], open: new Set(), session: null };
  describe(about);
  document.body.dataset.chat = "open";
  $("entries").replaceChildren();
  $("chat-empty").hidden = true;
  showState();
  note(null);
  $("send").disabled = false;
  follow();
  // On a phone this would bring up the keyboard over what you came to read.
  if (matchMedia("(pointer: fine)").matches) $("message").focus();
}

/** Follows the agent open, again after the connection dropped. */
export function follow() {
  if (chat) send({ type: "open", agent: chat.key });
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

function entryNode(entry, index) {
  const item = el("li", `entry ${entry.kind}`);
  const waiting = chat.session && chat.session.status === "waiting";
  switch (entry.kind) {
    case "user":
      item.append(el("p", null, entry.text));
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
        item.append(fold(index, "tool", summary, el("pre", null, (tool.cut ? "…\n" : "") + tool.output)));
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
  $("stop").hidden = !/^(working|waiting)$/.test(state) || !session.stops;
}

// Applies a change from the hub: the entries from `from` on are replaced.
function applyChange(change) {
  const list = $("entries");
  const view = $("transcript");
  const near = view.scrollTop + view.clientHeight >= view.scrollHeight - 80;
  const statusBefore = chat.session && chat.session.status;
  if (change.session) {
    chat.session = change.session;
    showState();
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
  $("chat-empty").hidden = chat.entries.length > 0;
  if (near) view.scrollTop = view.scrollHeight;
}

/** Handles what the hub says about the agent open; false for anything else. */
export function heard(message) {
  if (!chat || message.agent !== chat.key) return false;
  if (message.type === "transcript") {
    applyChange(message.change);
  } else if (message.type === "transcript-ended") {
    if (message.why) note(`Can't follow this agent: ${message.why}`, "problem");
    else note("This agent's session ended.");
  } else if (message.type === "done") {
    if (message.of === "send") {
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

export function setup(sender) {
  send = sender;
  $("stop").addEventListener("click", () => chat && send({ type: "stop", agent: chat.key }));
  const box = $("message");
  box.addEventListener("input", grow);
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
    if (!chat || !text || $("send").disabled) return;
    if (send({ type: "send", agent: chat.key, text })) {
      $("send").disabled = true;
      note(null);
    } else {
      note("Not connected. Send it once it is.", "problem");
    }
  });
}
