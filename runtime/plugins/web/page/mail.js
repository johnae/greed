// Your mail: what a search finds on every machine that lets this device see
// it, and the thread that's open, to read, mark and archive. Nothing in a
// message is loaded: it's the text it reads as, with its links to tap.

import { call } from "./calls.js";
import { $, button, el, mark, onMachine, refill, some, tell, visible } from "./dom.js";
import { size } from "./files.js";
import * as hubs from "./hubs.js";
import { piecesOf } from "./player.js";

let openThread = null;
let changed = null;
// What each hub said last of its mail as a whole, by its id.
const said = new Map();
// The search that's picked, the first unless you pick one; what's typed goes
// before it.
let picked = null;
// What the search found: `{ query, rows, more, problem }`, each row with its
// `hub`, or null before the first.
let found = null;
// How many messages it asks each machine for, and the latest time it asked.
let most = 50;
let asked = 0;
let looking = false;
// What's open: `{ place, thread, opened, unfolded, problem, busy }`, `place`
// being `{ hub, key, subject, found? }`, `opened` the messages shown whole and
// `unfolded` the quotes, by message and number.
let letter = null;
// How long undoing a change is offered.
const UNDO_FOR = 10000;
let undoing = null;

/** What `place` is known by. */
export const keyOf = (place) => JSON.stringify(["mail", place.hub, place.key]);

/** The key of what's open, or null. */
export const current = () => letter && keyOf(letter.place);

/** The hub of the thread that's open. */
export const hub = () => letter?.place.hub;

const ask = (id, what, more) => call({ type: "mail", hub: id, what, ...more }).then((answer) => answer.got);

const withMail = () => hubs.list().filter((one) => said.has(one.id) && hubs.sees("mail", one.id));

/** Whether there's mail to show. */
export const there = () => withMail().length > 0;

// The list ----------------------------------------------------------------

const searches = () => withMail().flatMap((one) => some(said.get(one.id).searches));
const pickedNow = () => picked ?? searches()[0]?.query ?? "in:inbox";
const typed = () => $("mail-find").value.trim();
const query = () => typed() || pickedNow();

// When a message in a thread is from: the day and the time, and for one that's
// `open` the weekday and the year too.
function whenIn(date, open) {
  const at = new Date(date ?? "");
  if (Number.isNaN(at.getTime())) return "";
  return at.toLocaleString([], { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", ...(open && { weekday: "short", year: "numeric" }) });
}

// When a row in the list is from: the time today, else the day.
function when(date) {
  const at = new Date(date ?? "");
  if (Number.isNaN(at.getTime())) return "";
  const now = new Date();
  if (at.toDateString() === now.toDateString()) return at.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  return at.toLocaleDateString([], { day: "numeric", month: "short", ...(at.getFullYear() !== now.getFullYear() && { year: "numeric" }) });
}

// Asks every machine again what the search finds.
async function search() {
  const wanted = query();
  const from = withMail().filter((one) => one.live);
  asked += 1;
  const mine = asked;
  looking = true;
  const got = await Promise.all(from.map(async (one) => {
    try {
      const { rows, more } = await ask(one.id, "list", { query: wanted, most });
      return { rows: some(rows).map((row) => ({ ...row, hub: one.id, machine: one.name })), more };
    } catch (error) {
      return { rows: [], problem: from.length > 1 ? `${one.name}: ${error.message}` : error.message };
    }
  }));
  if (mine !== asked) return;
  looking = false;
  found = {
    query: wanted,
    rows: got.flatMap((one) => one.rows).sort((a, b) => new Date(b.date ?? 0) - new Date(a.date ?? 0)),
    more: got.some((one) => one.more),
    problem: got.map((one) => one.problem).filter(Boolean).join("\n"),
  };
  draw();
}

const placeOf = (row) => ({ hub: row.hub, key: row.key, subject: row.subject, found: some(row.found) });

function mailRow(row, several) {
  const item = el("li");
  const node = button("row", undefined, () => openThread(placeOf(row)));
  const key = keyOf(row);
  node.dataset.key = key;
  node.classList.toggle("unread", row.unread);
  // A list finds a thread by its newest message, and it opens by that.
  if (key === current()) node.setAttribute("aria-current", "true");
  const body = el("span", "body");
  const top = el("span", "top");
  top.append(el("span", "name", visible(row.from)), el("span", "when", when(row.date)));
  body.append(top, el("span", "says", visible(row.subject || "(no subject)")));
  const about = [row.flagged && "flagged", row.attached > 0 && `${row.attached} attached`, row.tags && visible(row.tags)].filter(Boolean).join("  ");
  const where = onMachine(about, several ? row.machine : null).trim();
  if (where) body.append(el("span", "where", where));
  node.append(mark(row.unread ? "on" : "idle", row.unread ? "unread" : null), body);
  item.append(node);
  return item;
}

const count = (n) => (n > 999 ? "999+" : String(n));

// The searches to pick from, each with how many unread there are on all
// machines.
function picks() {
  const all = new Map();
  for (const { name, query: its, unread } of searches()) {
    all.set(its, { name, unread: (all.get(its)?.unread ?? 0) + unread });
  }
  return [...all].map(([its, { name, unread }]) => {
    const one = button("reaction", unread > 0 ? `${visible(name)} ${count(unread)}` : visible(name), () => {
      picked = its;
      $("mail-find").value = "";
      most = 50;
      changed();
      search();
    });
    one.dataset.key = its;
    one.setAttribute("aria-pressed", String(!typed() && its === pickedNow()));
    return one;
  });
}

/** Draws the list, asking for it the first time there's mail to show. */
export function draw() {
  const from = withMail();
  if (from.length === 0) {
    // Nothing of it stays behind, nor comes late.
    asked += 1;
    looking = false;
    found = null;
    $("mail-list").replaceChildren();
    return;
  }
  if (!found && !looking) search();
  refill($("mail-picks"), picks());
  const rows = (found?.rows ?? []).filter((row) => from.some((one) => one.id === row.hub));
  refill($("mail-list"), rows.map((row) => mailRow(row, from.length > 1)));
  $("mail-more").hidden = !found?.more;
  tell("no-mail", !found ? "Looking…" : rows.length > 0 || found.problem ? null : "No mail here.");
  const stuck = from.filter((one) => !one.away).flatMap((one) => some(said.get(one.id).stuck));
  tell("mail-note", [found?.problem, ...stuck.map(visible)].filter(Boolean).join("\n"));
  // What's unread in the first search, the inbox unless you set others.
  const first = searches()[0]?.query;
  const unread = searches().reduce((sum, one) => sum + (one.query === first ? one.unread : 0), 0);
  $("mail-count").textContent = unread > 0 ? count(unread) : "";
}

// The thread --------------------------------------------------------------

const ADDRESS = /https?:\/\/[^\s<>)\]"']*[^\s<>)\]"'.,;:!?]/g;

// What reads as a site's name, or as an address in numbers.
const SITE = /(?:[\p{L}\p{M}\p{N}_-]+\.)+\p{L}[\p{L}\p{M}\p{N}-]+|\d+(?:\.\d+){3}/gu;

// Whether `text` names another site than `host`, as it looks: without what
// doesn't show, and with everything that looks like a dot as one.
function misleads(text, host) {
  const names = text.normalize("NFKC").replace(/\p{Default_Ignorable_Code_Point}/gu, "").replaceAll("\u3002", ".")
    .replaceAll("://", " ").replace(/[/?#\\]\S*/g, " ").match(SITE) ?? [];
  return names.some((name) => {
    let site = name.toLowerCase();
    try {
      site = new URL(`http://${name}`).hostname;
    } catch { /* As it's written. */ }
    return host !== site && !host.endsWith(`.${site}`) && site !== `www.${host}`;
  });
}

// A link to the web only: nothing mail says leads to what's yours here. One
// that reads as another address than it goes to says where it goes, counting
// what it's written together with in `word`.
function webLink(text, address, word = text) {
  let to;
  try {
    to = new URL(address);
  } catch { /* It stays text. */ }
  if (!to || !["http:", "https:"].includes(to.protocol)) return visible(text);
  const node = el("a", undefined, visible(text));
  node.href = to.href;
  node.target = "_blank";
  node.rel = "noopener noreferrer";
  node.title = to.href;
  if (!misleads(word, to.hostname)) return node;
  const both = document.createDocumentFragment();
  both.append(node, el("span", "goes", ` (goes to ${to.hostname})`));
  return both;
}

function plain(text) {
  const out = document.createDocumentFragment();
  let from = 0;
  for (const m of text.matchAll(ADDRESS)) {
    out.append(visible(text.slice(from, m.index)), webLink(m[0], m[0]));
    from = m.index + m[0].length;
  }
  out.append(visible(text.slice(from)));
  return out;
}

const TAGS = { strong: "strong", emphasis: "em", code: "code", strike: "s", image: "em" };

function spanNode({ text, style, link }, word) {
  if (link) return webLink(text, link, word);
  if (!TAGS[style]) return plain(text);
  const node = el(TAGS[style]);
  node.append(plain(text));
  return node;
}

// A line of spans, each with the words it's part of: a link may be only a
// piece of an address.
function spansNode(spans) {
  const line = spans.map((span) => span.text).join("");
  const out = document.createDocumentFragment();
  let from = 0;
  for (const span of spans) {
    const to = from + span.text.length;
    const end = line.indexOf(" ", to);
    const word = line.slice(from === 0 ? 0 : line.lastIndexOf(" ", from - 1) + 1, end < 0 ? line.length : end);
    out.append(spanNode(span, word));
    from = to;
  }
  return out;
}

function linesNode(lines) {
  const node = el("div", "letter-text");
  lines.forEach((line, i) => {
    if (i > 0) node.append("\n");
    if (typeof line === "string") node.append(plain(line));
    else node.append(spansNode(some(line)));
  });
  return node;
}

function partNode(message, part, n) {
  const lines = some(part.lines);
  const id = `${message.key} ${n}`;
  if (!part.quoted || letter.unfolded.has(id)) return linesNode(lines);
  return button("quiet-button quoted", lines.length === 1 ? "1 line quoted" : `${lines.length} lines quoted`, () => {
    letter.unfolded.add(id);
    show();
  });
}

// Fetches what's attached, a piece at a time, for the browser to save.
async function save(node, message, one) {
  const mine = letter;
  const label = node.textContent;
  node.disabled = true;
  try {
    const pieces = await piecesOf(
      (from) => ask(mine.place.hub, "file", { key: message.key, index: one.index, from }),
      () => letter === mine,
      (percent) => { node.textContent = `${label}  ${percent}%`; },
    );
    if (!pieces) return;
    // Never as what it says it is, so the browser saves it rather than opens it.
    const url = URL.createObjectURL(new Blob(pieces, { type: "application/octet-stream" }));
    const to = el("a");
    to.href = url;
    to.download = one.name || "attachment";
    to.click();
    setTimeout(() => URL.revokeObjectURL(url), 60000);
  } catch (error) {
    if (letter === mine) problem(`Can't save ${visible(one.name)}: ${error.message}`);
  }
  node.textContent = label;
  node.disabled = false;
}

function messageNode(message, last) {
  const item = el("li", "letter");
  const open = last || letter.opened.has(message.key);
  const head = button("letter-head", undefined, () => {
    if (letter.opened.has(message.key)) letter.opened.delete(message.key);
    else letter.opened.add(message.key);
    show();
  });
  head.disabled = last;
  head.setAttribute("aria-expanded", String(open));
  head.append(el("span", "name", visible(message.who)), el("span", "when", whenIn(message.date, open)));
  item.append(head);
  const parts = some(message.parts);
  if (!open) {
    const first = some(parts[0]?.lines).map((line) => (typeof line === "string" ? line : some(line).map((span) => span.text).join(""))).join(" ").trim();
    if (first) item.append(el("p", "letter-start", visible(first.slice(0, 200))));
    return item;
  }
  const to = [message.from, `to ${message.to}`, message.cc && `cc ${message.cc}`].filter(Boolean).join("\n");
  item.append(el("p", "where", visible(to)));
  if (message.coming) item.append(el("p", "quiet", "Its text is on its way from the server…"));
  item.append(...parts.map((part, n) => partNode(message, part, n)));
  if (message.cut) item.append(el("p", "quiet", "The rest is too long for here: it's in Greed."));
  const attached = some(message.attached);
  if (attached.length > 0) {
    const row = el("div", "reactions");
    for (const one of attached) {
      const node = button("reaction", `${visible(one.name || "attachment")}  ${size(one.size)}`, () => save(node, message, one));
      node.setAttribute("aria-label", `Save ${visible(one.name || "attachment")}`);
      row.append(node);
    }
    item.append(row);
  }
  return item;
}

function problem(text) {
  if (letter) letter.problem = text;
  tell("letter-note", text);
}

// Makes the change `action` on what's open. One that `leaves` goes back to the
// list it was opened from, or stays when that was a link, with undoing it
// offered, as `done` says.
async function act(action, leaves, done) {
  const mine = letter;
  if (!mine || mine.busy) return;
  mine.busy = true;
  show();
  try {
    const { place } = mine;
    // From a list only the messages found: your own replies stay in Sent.
    const keys = place.found?.length > 0 && leaves ? place.found : [mine.thread.key];
    const { undo } = await ask(place.hub, "act", { keys, action });
    if (leaves && (place.found || letter === mine)) offerUndo(place, undo, done);
    if (letter === mine) {
      if (leaves && place.found) history.back();
      else if (action === "flag" || action === "unflag") mine.thread.flagged = action === "flag";
    }
    search();
  } catch (error) {
    if (letter === mine) problem(`Nothing changed: ${error.message}`);
  }
  mine.busy = false;
  if (letter === mine) show();
}

function hideUndo() {
  clearTimeout(undoing);
  for (const id of ["mail-undo", "letter-undo"]) $(id).hidden = true;
}

function offerUndo(place, undo, done) {
  hideUndo();
  const bar = $(place.found ? "mail-undo" : "letter-undo");
  const put = (text, more) => {
    bar.replaceChildren(el("span", undefined, text), ...(more ? [more] : []));
    bar.hidden = false;
    undoing = setTimeout(hideUndo, UNDO_FOR);
  };
  put(done, undo && button("quiet-button", "Undo", async () => {
    hideUndo();
    try {
      await ask(place.hub, "undo", { undo });
      search();
    } catch (error) {
      put(`Can't undo it: ${error.message}`);
    }
  }));
}

function show() {
  const { thread, busy } = letter;
  $("letter-name").textContent = visible(thread?.subject || letter.place.subject || "(no subject)");
  const messages = some(thread?.messages);
  $("letter-list").replaceChildren(...messages.map((one, i) => messageNode(one, i === messages.length - 1)));
  tell("letter-empty", thread || letter.problem ? null : "Opening…");
  const bar = $("letter-bar");
  bar.hidden = !thread;
  const acts = [
    ["Archive", () => act("archive", true, "Archived.")],
    ["Trash", () => act("trash", true, "In the trash.")],
    ["Mark unread", () => act("unread", true, "Marked unread.")],
    [thread?.flagged ? "Unflag" : "Flag", () => act(thread.flagged ? "unflag" : "flag")],
  ];
  bar.replaceChildren(...acts.map(([name, run]) => {
    const one = button("quiet-button", name, run);
    one.disabled = busy;
    return one;
  }));
}

async function load() {
  const mine = letter;
  try {
    const thread = await ask(mine.place.hub, "read", { key: mine.place.key });
    if (letter !== mine) return;
    // What was unread opens whole, as well as the last.
    if (!mine.thread) for (const one of some(thread.messages)) if (one.unread) mine.opened.add(one.key);
    mine.thread = thread;
    problem(null);
  } catch (error) {
    if (letter !== mine) return;
    problem(`Can't open it: ${error.message}`);
  }
  show();
}

/** Opens the thread at `place`. */
export function open(place) {
  letter = { place, thread: null, opened: new Set(), unfolded: new Set(), problem: null, busy: false };
  document.body.dataset.chat = "mail";
  const pill = $("chat-state");
  pill.className = "pill state";
  pill.textContent = "mail";
  pill.setAttribute("aria-label", "Back to your mail");
  pill.hidden = false;
  $("chat-place").hidden = false;
  $("chat-project").textContent = visible(place.subject || "");
  $("letter-body").scrollTop = 0;
  $("letter-undo").hidden = true;
  problem(null);
  show();
  load();
}

/** Leaves what's open. */
export function close() {
  if (!letter) return;
  letter = null;
  delete document.body.dataset.chat;
  $("chat-state").hidden = true;
  $("chat-place").hidden = true;
}

// What the hubs say --------------------------------------------------------

/** Takes that `hub` let this device in: what was open there is read again. */
export function welcomed(id) {
  if (!hubs.sees("mail", id)) said.delete(id);
  if (letter?.place.hub !== id) return;
  if (hubs.sees("mail", id)) load();
  else drop("This device may no longer see the mail there.");
}

// Takes what's open off the page, saying why.
function drop(why) {
  letter.thread = null;
  letter.place = { ...letter.place, subject: "" };
  $("chat-project").textContent = "";
  problem(why);
  show();
}

/** Lets go of the mail of machines no longer paired. */
export function linked(all) {
  for (const id of said.keys()) if (!all.some((one) => one.id === id)) said.delete(id);
  if (letter && !all.some((one) => one.id === letter.place.hub)) drop("That machine isn't paired any more.");
}

/** Handles what a hub says about its mail; false for anything else. */
export function heard(message) {
  if (message.type !== "mails") return false;
  said.set(message.hub, message);
  search();
  // The text of one just opened may have come.
  if (letter?.place.hub === message.hub && some(letter.thread?.messages).some((one) => one.coming)) load();
  return true;
}

/** `opener(place)` opens a thread; `redraw()` is called when the page is to be drawn again. */
export function setup(opener, redraw) {
  openThread = opener;
  changed = redraw;
  let typing = null;
  $("mail-find").addEventListener("input", () => {
    clearTimeout(typing);
    typing = setTimeout(() => {
      most = 50;
      search();
    }, 300);
  });
  $("mail-more").addEventListener("click", () => {
    most += 50;
    search();
  });
}
