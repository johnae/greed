// The docs agents write for you, to read: one opened from its card in a
// transcript, or picked from the list of those in the agent's project.

import { $, ago, button, el, tapRows, tell } from "./dom.js";
import { markdown } from "./markdown.js";
import * as media from "./media.js";

let send = null;
// The agent whose project the docs are in, the name of the one open (null
// for the list), whether it was picked from the list, and whether it's there
// yet.
let reading = null;
// Whether the hub hands out what docs show; an older one doesn't.
let files = false;
// How many docs each agent's project has, once asked, and what hears it
// change.
const counts = new Map();
let counted = () => {};
// Whether there's room to read a doc beside the chat.
const beside = matchMedia("(min-width: 1200px)");

/** Whether the project `agent` works in has docs, as last heard. */
export const has = (agent) => (counts.get(agent) || 0) > 0;

/** Asks how many docs the project `agent` works in has. */
export function count(agent) {
  send({ type: "docs", agent });
}

/** Takes what the hub of the agent open said it can. */
export function learn(said) {
  files = said.doc_files === true;
}

/** Connected again: asks for what was on its way. */
export function again() {
  media.again();
}

function ask() {
  const { agent, name } = reading;
  const sent = send(name === null ? { type: "docs", agent } : { type: "doc", agent, name });
  if (!sent) tell("docs-note", "Not connected. Open it again once it is.");
}

// Shows the doc `name`, or the list for null.
function go(name, listed) {
  reading = { ...reading, name, listed, here: false };
  $("docs-title").textContent = name === null ? "Docs" : "Doc";
  $("docs-back").hidden = !listed || name === null;
  $("docs-list").replaceChildren();
  $("docs-list").hidden = name !== null;
  $("doc").replaceChildren();
  media.reset((path, from) => send({ type: "doc-file", agent: reading.agent, name, path, from }));
  $("doc").hidden = name === null;
  tell("docs-note", "Opening…");
  // What was tapped may be gone now, and esc closes it only from inside.
  $("docs-title").focus();
  ask();
}

// Beside the chat when there's room, where the chat goes on; else over it.
function appear() {
  if (beside.matches) $("docs").show();
  else $("docs").showModal();
}

/** Opens the doc `name` of the project `agent` works in, or their list for null. */
export function show(agent, name) {
  reading = { agent };
  if (!$("docs").open) appear();
  go(name, false);
}

/** Lists the docs of the project `agent` works in. */
export const list = (agent) => show(agent, null);

export function close() {
  $("docs").close();
}

/** Reads the doc open again when `agent` just wrote it. */
export function wrote(agent, name) {
  counts.set(agent, Math.max(1, counts.get(agent) || 0));
  counted();
  if (reading?.agent === agent && reading.name === name) ask();
}

/** The card for the doc a tool call wrote. */
export function card(agent, doc) {
  const node = button("doc-card", undefined, () => show(agent, doc.name));
  const about = el("span", "body");
  about.append(el("span", "name", doc.title), el("span", "about", "doc"));
  const sign = el("span", "sign", "›");
  sign.setAttribute("aria-hidden", "true");
  node.append(about, sign);
  return node;
}

function render(doc) {
  const page = $("doc");
  // Written again while you read, it stays where you were.
  const at = reading.here ? page.scrollTop : 0;
  page.replaceChildren(markdown(doc.text));
  if (files) media.fill(page);
  if (doc.cut) page.append(el("p", "note", "The rest is too long to show here."));
  page.scrollTop = at;
  reading.here = true;
}

/** Handles what the hub says about docs; false for anything else. */
export function heard(message) {
  const of = message.type === "error" ? message.of : message.type;
  if (of !== "doc" && of !== "docs" && of !== "doc-file") return false;
  if (message.type === "docs" && message.docs) {
    counts.set(message.agent, message.docs.length);
    counted();
  }
  if (reading?.agent !== message.agent) return true;
  if (of === "doc-file") {
    if (message.type === "error") media.failed(message.message);
    else if (message.name === reading.name) media.arrived(message);
    return true;
  }
  if (message.type === "error") {
    tell("docs-note", message.message);
    return true;
  }
  // One gone back from may still answer.
  if ((of === "doc" ? message.name : null) !== reading.name) return true;
  if (message.why) {
    tell("docs-note", `Can't show it: ${message.why}`);
  } else if (of === "doc") {
    tell("docs-note", null);
    render(message.doc);
  } else {
    tell("docs-note", message.docs.length > 0 ? null : "No docs yet. Ask the agent to write one.");
    tapRows($("docs-list"), message.docs.map((doc) => ({
      name: doc.title,
      when: ago(doc.modified),
      run: () => go(doc.name, true),
    })), false);
  }
  return true;
}

/** Asks with `sender`, and tells `changed` when a project's docs come or go. */
export function setup(sender, changed) {
  send = sender;
  counted = changed;
  $("docs-close").addEventListener("click", close);
  $("docs-back").addEventListener("click", () => go(null, false));
  // Beside the chat the browser doesn't close it by itself.
  $("docs").addEventListener("keydown", (event) => {
    if (event.key === "Escape" && !event.isComposing && beside.matches) close();
  });
  beside.addEventListener("change", () => {
    if (!$("docs").open) return;
    close();
    appear();
  });
  $("docs").addEventListener("close", () => {
    // It comes a moment later, when it may be open again.
    if ($("docs").open) return;
    reading = null;
    media.reset(null);
  });
}
