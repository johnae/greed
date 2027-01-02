// Your chat: the rooms of every machine that lets this device see its chat,
// and the room or thread that's open, live, to read and write in.

import { call } from "./calls.js";
import { clipNode, reset as resetClips } from "./clips.js";
import { $, ago, button, el, grow, mark, onMachine, refill, tell, visible } from "./dom.js";
import { size } from "./files.js";
import * as hubs from "./hubs.js";
import { link, markdown } from "./markdown.js";
import * as photos from "./photos.js";

let openRoom = null;
// What each hub said last of its rooms, by its id.
const said = new Map();
// What's open: `{ place, items, nodes, loaded, more, older, replying, chosen,
// typing, problem, seeks, starts, plays, previews, first }`, `place` being
// `{ hub, account, room, name, thread?, at? }`, `nodes` the elements drawn by
// item, `chosen` the message whose reactions and replies are offered,
// `seeks` the one to go to once it's loaded, by its event, and `starts`
// whether it stays at its first message while it loads, as a thread does
// until you scroll or write. `plays` and `previews` say that its hub gives
// out videos and recordings, and what links lead to. `first` is what started
// the thread, if its hub says.
let room = null;
// Whether what's open is scrolled to its end, where it then stays.
let atEnd = true;
// What's typed and not sent, by the room it's for.
const drafts = new Map();
// Whether the whole list shows, or only the first rooms.
let whole = false;

// A list as the hub passes it on, where an empty one may come as `{}`.
const some = (list) => (Array.isArray(list) ? list : []);

// How many rooms the list starts with.
const FIRST = 15;
// The reactions offered, as in the editor.
const QUICK = ["👍", "❤️", "😄", "🎉", "👀", "✅", "🙏"];

/** What `place` is known by. */
export const keyOf = (place) => JSON.stringify([place.hub, place.account, place.room, place.thread ?? null]);

/** The key of what's open, or null. */
export const current = () => room && keyOf(room.place);

/** The hub of the room that's open. */
export const hub = () => room?.place.hub;

// Asks the hub of `place` to do `what` in it.
const ask = (place, what, more) => call({
  type: "chat", hub: place.hub, what, account: place.account, room: place.room, thread: place.thread, ...more,
}).then((answer) => answer.got);

/**
 * Where room `room` of `account` at `hub` opens, at message `event` if given:
 * its place, or an error with why not.
 */
export async function locate(hub, account, room, event) {
  if (!hubs.sees("chat", hub)) throw new Error("This device may not see your chat. Turn it on with :web-devices there.");
  const place = { hub, account, room };
  const { name, thread } = await ask(place, "find", { event });
  return { ...place, name, thread, at: event };
}

// The list ----------------------------------------------------------------

// The hubs whose chat shows, as `hubs.list` has them.
const withChat = () => hubs.list().filter((one) => said.get(one.id)?.accounts.length > 0 && hubs.sees("chat", one.id));

/** Whether there's chat to show. */
export const there = () => withChat().length > 0;

function roomRow(one, hubbed, several) {
  const { id: hubId, name: machine, away } = hubbed;
  const place = { hub: hubId, account: one.account, room: one.id, name: one.name };
  const key = keyOf(place);
  const item = el("li");
  const row = button("row", undefined, () => openRoom(place));
  row.dataset.key = key;
  const calls = one.mentions > 0;
  const unread = one.unread > 0 && !one.muted;
  row.classList.toggle("waiting", calls);
  row.classList.toggle("unread", unread || calls);
  row.classList.toggle("away", away);
  if (room && key === keyOf({ ...room.place, thread: undefined })) row.setAttribute("aria-current", "true");
  const body = el("span", "body");
  const top = el("span", "top");
  top.append(el("span", "name", visible(one.name)), el("span", "when", ago(one.active && one.active / 1000)));
  body.append(top);
  const news = calls ? `${one.mentions} for you` : unread ? `${one.unread} new` : "";
  const where = onMachine(one.space ? visible(one.space) : "", several ? machine : null).trim();
  if (news) body.append(el("span", "says", news));
  if (where) body.append(el("span", "where", where));
  row.append(calls ? mark("waiting", "for you") : mark(unread ? "on" : "idle", null), body);
  item.append(row);
  return item;
}

// What's for you first, then what's new, then the latest.
const ahead = (a, b) => (b.mentions > 0) - (a.mentions > 0)
  || (b.unread > 0 && !b.muted) - (a.unread > 0 && !a.muted)
  || (b.active ?? 0) - (a.active ?? 0);

/** Draws the rooms, and says how many messages are for you. */
export function draw() {
  const from = withChat();
  const all = from.flatMap((one) => said.get(one.id).rooms.map((r) => ({ r, one }))).sort((a, b) => ahead(a.r, b.r));
  const wanted = $("room-find").value.trim().toLowerCase();
  const found = wanted ? all.filter(({ r }) => `${r.name} ${r.space ?? ""}`.toLowerCase().includes(wanted)) : all;
  const shown = wanted || whole ? found : found.filter(({ r }, i) => i < FIRST || r.mentions > 0);
  refill($("room-list"), shown.map(({ r, one }) => roomRow(r, one, from.length > 1)));
  $("rooms-more").hidden = shown.length === found.length;
  $("rooms-more").textContent = `All ${found.length} rooms`;
  tell("no-rooms", found.length > 0 ? null : wanted ? "No room is called that." : "No rooms yet.");
  const troubles = from.filter((one) => !one.away).flatMap((one) => said.get(one.id).accounts)
    .filter((account) => account.state === "trouble").map((account) => visible(`${account.name}: ${account.why || "can't connect"}`));
  tell("rooms-note", troubles.join("\n"));
  const calls = all.filter(({ r, one }) => !one.away && r.mentions > 0).length;
  $("room-count").textContent = calls > 0 ? `◆${calls}` : "";
}

// The room ----------------------------------------------------------------

function note(text) {
  if (room) room.problem = text;
  tell("room-note", text);
}

const time = (at) => new Date(at).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });

function day(at) {
  const days = Math.round((new Date().setHours(0, 0, 0, 0) - new Date(at).setHours(0, 0, 0, 0)) / 86400000);
  if (days === 0) return "Today";
  if (days === 1) return "Yesterday";
  return new Date(at).toLocaleDateString([], { weekday: "long", day: "numeric", month: "long", ...(days > 300 && { year: "numeric" }) });
}

// The day and the time, whole.
const moment = (at) => new Date(at).toLocaleString([], { weekday: "long", day: "numeric", month: "long", year: "numeric", hour: "2-digit", minute: "2-digit" });

// When `item` was sent: the time, and the day too where you point at it.
function whenNode(item) {
  const node = el("span", "when", time(item.at));
  node.title = moment(item.at);
  return node;
}

const ASIDE = ["day", "read_marker", "start", "change", "call"];
const isMessage = (item) => !ASIDE.includes(item.kind);

// Whether `item` goes on under the name above it, as in the editor.
const follows = (item, previous) => Boolean(previous) && isMessage(previous)
  && previous.sender.id === item.sender.id && item.at - previous.at < 5 * 60 * 1000;

// The pictures fetched, by their message's event, for the room that's open.
let pictures = new Map();
const near = new IntersectionObserver((changes) => {
  for (const { isIntersecting, target } of changes) {
    if (!isIntersecting) continue;
    near.unobserve(target);
    fetchPicture(target);
  }
}, { rootMargin: "300px" });

// The picture of message `event` in `place`, as an address to show it from.
async function pictureUrl(place, event, large) {
  const { jpeg } = await ask(place, "picture", { event, large });
  return `data:image/jpeg;base64,${jpeg}`;
}

async function fetchPicture(node) {
  const { event } = node.dataset;
  const mine = room;
  if (!mine) return;
  try {
    const url = await pictureUrl(mine.place, event, false);
    if (room !== mine) return;
    pictures.set(event, url);
    photos.fill(node, url, node.dataset.name);
  } catch (error) {
    if (room === mine) node.textContent = `Can't show it: ${error.message}`;
  }
}

async function showLarge(event) {
  const mine = room;
  // What's there already, until the larger one is.
  if (pictures.has(event)) photos.show(pictures.get(event));
  try {
    const url = await pictureUrl(mine.place, event, true);
    if (room === mine && $("picture").open) $("picture-image").src = url;
  } catch { /* The small one stays. */ }
}

function pictureNode(item) {
  const { media, event } = item;
  const node = button("picture", visible(media.name), () => showLarge(event));
  node.setAttribute("aria-label", `Show ${visible(media.name)} larger`);
  node.dataset.event = event;
  node.dataset.name = visible(media.name);
  if (media.width && media.height) {
    node.style.aspectRatio = `${media.width} / ${media.height}`;
    node.style.setProperty("--width", `${media.width}px`);
    node.style.setProperty("--ratio", media.width / media.height);
  }
  if (pictures.has(event)) photos.fill(node, pictures.get(event), node.dataset.name);
  else near.observe(node);
  const row = el("div", "pictures");
  row.append(node);
  return row;
}

// What links lead to, by address: a promise of the preview, or of null for
// one without.
let previews = new Map();

// The first link in `text`, without what ends the sentence after it, as the
// editor finds it.
const firstLink = (text) => text.match(/https?:\/\/[^\s<>()[\]"'`]+/)?.[0].replace(/[.,;:!?]+$/, "");

function fillPreview(node, { url, title, description, site }) {
  let from = site;
  try {
    from ??= new URL(url).hostname;
  } catch { /* It goes without. */ }
  node.replaceChildren(el("span", "where", visible(from ?? "")), link(visible(title ?? url), url));
  if (description) node.append(el("span", "says", visible(description)));
  node.hidden = false;
}

// What the first link in `item` leads to, hidden until that's known.
function previewNode(item) {
  const url = item.preview?.url ?? firstLink(item.text);
  if (!url) return null;
  const node = el("div", "preview");
  node.hidden = true;
  if (item.preview) {
    fillPreview(node, item.preview);
    return node;
  }
  const mine = room;
  if (!previews.has(url)) previews.set(url, ask(mine.place, "preview", { url }).then(({ preview }) => preview ?? null).catch(() => null));
  previews.get(url).then((preview) => {
    if (!preview || room !== mine) return;
    fillPreview(node, preview);
    if (atEnd) toEnd();
  });
  return node;
}

// The video, recording or other file message `event` carries.
function fileNode(event, media) {
  const mine = room;
  return (mine.plays && event && clipNode(event, media, (from) => ask(mine.place, "file", { event, from })))
    || el("p", "where", `${visible(media.name)}  ${media.size ? size(media.size) : ""}`);
}

// Something that happened, on a line of its own.
function asideNode(item) {
  if (item.kind === "read_marker") return el("li", "aside new", "New");
  if (item.kind === "start") return el("li", "aside", "The start of the room");
  const node = el("li", "aside", `${time(item.at)}  ${item.kind === "call" ? `${visible(item.sender.name)} started a call` : visible(item.text)}`);
  if (item.kind === "call" && /^https:\/\//.test(item.link ?? "")) node.append(" ", link("Join", item.link));
  return node;
}

// What it says, as the editor words it for one without text.
function words(item) {
  if (item.kind === "deleted") return "*(deleted)*";
  if (item.kind === "unreadable") return "*(can't be read here yet: its key hasn't come)*";
  return item.media && item.text === item.media.name ? "" : item.text;
}

async function react(event, key) {
  const mine = room;
  choose(null);
  try {
    await ask(mine.place, "react", { event, key });
  } catch (error) {
    if (room === mine) note(`Can't react: ${error.message}`);
  }
}

// What's under a message: its reactions, yours raised, and its thread.
function chips(item) {
  const row = el("div", "reactions");
  for (const { key, count, mine } of some(item.reactions)) {
    const chip = button("reaction", `${visible(key)} ${count}`, () => react(item.event, key));
    chip.setAttribute("aria-pressed", String(mine));
    row.append(chip);
  }
  if (item.replies > 0 && !room.place.thread) {
    row.append(button("reaction", item.replies === 1 ? "↳ 1 reply" : `↳ ${item.replies} replies`, () => openThread(item)));
  }
  return row;
}

const openThread = (item) => openRoom({ ...room.place, thread: item.thread ?? item.event });

// What you can do with the message that's tapped.
function offers(item) {
  const row = el("div", "offers");
  row.append(el("span", "when", moment(item.at)));
  for (const key of QUICK) {
    const one = button("offer", key, () => react(item.event, key));
    one.setAttribute("aria-label", `React with ${key}`);
    row.append(one);
  }
  row.append(button("quiet-button", "Reply", () => {
    room.replying = item;
    choose(null);
    showReplying();
    $("room-text").focus();
  }));
  if (!room.place.thread) row.append(button("quiet-button", "Thread", () => openThread(item)));
  return row;
}

function messageNode(item, goesOn) {
  const node = el("li", goesOn ? "said goes-on" : "said");
  node.classList.toggle("mine", item.mine);
  if (!goesOn) {
    const head = el("div", "who");
    head.append(el("span", "name", visible(item.sender.name)), whenNode(item));
    node.append(head);
  }
  if (item.reply_to) {
    const first = item.replied?.text.split("\n")[0];
    node.append(el("p", "answers", item.replied ? `↳ ${visible(item.replied.sender.name)}: ${visible(first)}` : "↳ a message further back"));
  }
  const text = words(item);
  if (text) {
    const body = el("div", "entry words");
    body.append(markdown(text));
    // Who does it, which isn't Markdown whatever they're called.
    if (item.kind === "emote") body.querySelector("p")?.prepend(el("em", null, visible(item.sender.name)), " ");
    node.append(body);
  }
  const { media, poll, location } = item;
  if (media && item.event && ["image", "sticker"].includes(item.kind)) node.append(pictureNode(item));
  else if (media) node.append(fileNode(item.event, media));
  const preview = room.previews && text ? previewNode(item) : null;
  if (preview) node.append(preview);
  if (poll) {
    const list = el("ul", "poll");
    for (const answer of some(poll.answers)) {
      list.append(el("li", null, `${answer.mine ? "●" : "○"} ${visible(answer.text)}  ${answer.votes === 1 ? "1 vote" : `${answer.votes} votes`}`));
    }
    node.append(list);
  }
  if (location) {
    const { latitude: lat, longitude: lon } = location;
    node.append(link(`${lat}, ${lon}`, `https://www.openstreetmap.org/?mlat=${lat}&mlon=${lon}#map=16/${lat}/${lon}`));
  }
  if (item.edited) node.append(el("span", "when", "edited"));
  if (item.sending) {
    const failed = item.sending.state === "failed";
    node.append(el("span", failed ? "when problem" : "when", failed ? `not sent: ${visible(item.sending.why)}` : "sending…"));
  }
  const under = chips(item);
  if (under.children.length > 0) node.append(under);
  if (item.event && item.kind !== "deleted") {
    const more = button("more", "⋯", () => choose(room.chosen === item.event ? null : item.event));
    more.setAttribute("aria-label", `React or reply to ${visible(item.sender.name)}`);
    more.setAttribute("aria-expanded", String(room.chosen === item.event));
    node.append(more);
    if (room.chosen === item.event) node.append(offers(item));
  }
  return node;
}

// The element for `item` after `previous`, the one there was if it reads the
// same. One that can't be drawn says so, and leaves the rest as it is.
function nodeFor(item, previous, before) {
  const goesOn = isMessage(item) && follows(item, previous);
  const key = `${goesOn}|${room.chosen !== null && room.chosen === item.event}`;
  const had = before.get(item);
  if (had?.key === key) return had;
  try {
    return { key, node: isMessage(item) ? messageNode(item, goesOn) : asideNode(item) };
  } catch (error) {
    console.error(error);
    return { key, node: el("li", "aside", "This can't be shown here; it's in the editor.") };
  }
}

// Draws the items into `room.nodes`, and gives all there is to show: a line
// over each day as it is where you read this, whether the service marks them
// or not, and one under what started a thread.
function draws() {
  const { thread } = room.place;
  const before = room.nodes;
  const shown = [];
  let previous = null;
  let on = null;
  room.nodes = new Map();
  for (const item of room.items) {
    if (item.kind === "day") continue;
    const date = new Date(item.at).toDateString();
    // Where you stopped reading and where the room starts have no time.
    if (item.at > 0 && date !== on) {
      shown.push(el("li", "aside day", day(item.at)));
      on = date;
      previous = null;
    }
    const one = nodeFor(item, previous, before);
    room.nodes.set(item, one);
    shown.push(one.node);
    previous = item;
    if (thread && item.event === thread) {
      const replies = room.items.filter((other) => isMessage(other) && other !== item).length;
      if (replies > 0) shown.push(el("li", "aside replies", replies === 1 ? "1 reply" : `${replies} replies`));
      previous = null;
    }
  }
  return shown;
}

function toEnd() {
  const view = $("said");
  view.scrollTop = view.scrollHeight;
  atEnd = true;
  $("room-latest").hidden = true;
}

// What started the thread, over its replies while it's scrolled out of sight
// or not fetched yet. A tap goes to it.
const pinned = el("div", "pinned");
pinned.hidden = true;

function showFirst() {
  const thread = room?.place.thread;
  const first = thread && (room.items.find((item) => item.event === thread) ?? room.first);
  const node = first && room.nodes.get(first)?.node;
  const view = $("said");
  pinned.hidden = !first || !room.loaded
    || (node != null && node.getBoundingClientRect().bottom > view.getBoundingClientRect().top);
  if (!pinned.hidden && pinned.item !== first) fillFirst(first, thread);
  // The day you're at stays under it.
  view.style.setProperty("--pinned", `${pinned.hidden ? 0 : pinned.firstElementChild.offsetHeight}px`);
}

function fillFirst(first, thread) {
  pinned.item = first;
  const go = button("first", null, () => seek(thread));
  const text = { deleted: "(deleted)", unreadable: "(can't be read here yet)" }[first.kind] ?? (first.text || first.media?.name || "");
  go.append(el("span", "name", visible(first.sender.name)), ` ${visible(text.slice(0, 300))}`);
  pinned.replaceChildren(go);
}

// Takes whether the end is on screen from where it's scrolled to.
function whereAt() {
  const view = $("said");
  showFirst();
  atEnd = view.scrollTop + view.clientHeight >= view.scrollHeight - 80;
  $("room-latest").hidden = atEnd || !room?.loaded;
}

// Draws what's said again, with what's on screen staying where it is.
function render() {
  const view = $("said");
  const stays = atEnd;
  const top = view.getBoundingClientRect().top;
  const anchor = stays ? null : [...$("said-list").children].find((node) => !node.matches(".day, .replies") && node.getBoundingClientRect().bottom > top);
  const was = anchor?.getBoundingClientRect().top;
  $("said-list").replaceChildren(...draws());
  if (room.starts) view.scrollTop = 0;
  else if (stays) toEnd();
  else if (anchor?.isConnected) view.scrollTop += anchor.getBoundingClientRect().top - was;
  tell("room-empty", !room.loaded ? "Opening…" : room.items.some(isMessage) ? null : "Nothing said yet.");
  $("room-earlier").hidden = !room.loaded || !room.more;
  showFirst();
}

function choose(event) {
  if (!room) return;
  room.chosen = event;
  render();
  const open = $("said-list").querySelector(".more[aria-expanded=true]");
  open?.focus({ preventScroll: true });
  open?.nextElementSibling?.scrollIntoView({ block: "nearest" });
}

function showReplying() {
  const bar = $("replying");
  bar.hidden = !room?.replying;
  if (bar.hidden) return;
  const { sender } = room.replying;
  bar.replaceChildren(el("span", null, `Answers ${visible(sender.name)}`), button("quiet-button", "Cancel", () => {
    room.replying = null;
    showReplying();
  }));
}

function showTyping() {
  const who = room?.typing ?? [];
  tell("typing", who.length === 0 ? null : who.length === 1 ? `${visible(who[0])} is writing…` : `${who.length} are writing…`);
}

// Whether the room's latest is on screen; a thread isn't marked as read.
const isRead = () => room?.loaded && !room.place.thread && atEnd && document.visibilityState === "visible";

// Tells the service you've read it.
let marked = 0;
let marking = null;
function markRead() {
  if (marking || !isRead()) return;
  // Once for a burst of messages.
  marking = setTimeout(() => {
    marking = null;
    if (!isRead()) return;
    marked = Date.now();
    ask(room.place, "read").catch(() => {});
  }, Math.max(0, marked + 2000 - Date.now()));
}

// Applies a timeline's changes, as the chat protocol says.
function apply(items, changes) {
  for (const change of changes) {
    if (change.op === "reset") items.splice(0, items.length, ...some(change.items));
    else if (change.op === "insert") items.splice(change.at, 0, change.item);
    else if (change.op === "set") items[change.at] = change.item;
    else if (change.op === "remove") items.splice(change.at, 1);
    else if (change.op === "truncate") items.length = Math.min(items.length, change.len);
    else if (change.op === "clear") items.length = 0;
  }
}

// Fetches what's said in the room that's open, again after the connection
// dropped.
async function load() {
  const mine = room;
  mine.loaded = false;
  // What was on its way went with the connection.
  mine.older = false;
  try {
    const { items, plays, previews: shows, first } = await ask(mine.place, "open");
    if (room !== mine) return;
    Object.assign(mine, { items, loaded: true, more: true, plays: plays === true, previews: shows === true, first });
    note(null);
    if (mine.seeks || mine.starts) atEnd = false;
    render();
    if (mine.seeks) seek(mine.seeks);
    else if (mine.starts) start();
    else markRead();
  } catch (error) {
    if (room !== mine) return;
    note(`Can't open it: ${error.message}`);
    tell("room-empty", null);
  }
}

async function earlier() {
  const mine = room;
  if (!mine?.loaded || !mine.more || mine.older) return;
  mine.older = true;
  try {
    const { more } = await ask(mine.place, "back");
    mine.more = more;
  } catch (error) {
    mine.more = false;
    if (room === mine) note(`Can't show what came earlier: ${error.message}`);
  }
  mine.older = false;
  if (room === mine && mine.loaded) render();
}

const pause = (ms) => new Promise((done) => setTimeout(done, ms));
// How often it asks for older messages, looking for one.
const SEEKS = 20;

// Fetches `mine`'s older messages until `found()` or there are none, saying
// `words`, if any, meanwhile; false when you've left it.
async function reach(mine, found, words) {
  for (let tries = 0; !found() && mine.more && tries < SEEKS; tries += 1) {
    if (words) note(words);
    if (mine.older) await pause(100);
    else await earlier();
    // The older messages come as changes, a moment after.
    await pause(100);
    if (room !== mine) return false;
  }
  return true;
}

// Shows a thread from what started it, however many replies it has.
async function start() {
  const mine = room;
  if (!await reach(mine, () => false)) return;
  mine.starts = false;
  whereAt();
}

/** Goes to message `event` in the room that's open, back as far as it takes. */
export async function seek(event) {
  const mine = room;
  if (!mine) return;
  // Still loading, which goes there once it's done.
  mine.seeks = mine.loaded ? null : event;
  mine.starts = false;
  if (!mine.loaded) return;
  atEnd = false;
  const spot = () => {
    const item = mine.items.find((one) => one.event === event);
    return item && mine.nodes.get(item)?.node;
  };
  if (!await reach(mine, spot, "Looking for the message…")) return;
  const node = spot();
  if (!node) {
    note("That message isn't in what the room has here.");
    return;
  }
  note(null);
  node.scrollIntoView({ block: "center" });
  node.classList.add("sought");
  setTimeout(() => node.classList.remove("sought"), 3000);
}

function putAway() {
  if (room) drafts.set(current(), $("room-text").value);
  $("room-text").value = "";
}

// The status line says which room it is, and leads to the others.
function showPlace() {
  const pill = $("chat-state");
  pill.className = "pill state";
  pill.textContent = "chat";
  pill.setAttribute("aria-label", "Switch room");
  pill.hidden = false;
  $("chat-place").hidden = false;
  $("chat-project").textContent = visible(room.place.name);
}

/** Opens the room, or thread, at `place`. */
export function open(place) {
  putAway();
  near.disconnect();
  pictures = new Map();
  previews = new Map();
  resetClips();
  room = { place, items: [], nodes: new Map(), loaded: false, more: false, older: false, replying: null, chosen: null, typing: [], problem: null, seeks: place.at, starts: place.thread != null && !place.at, plays: false, previews: false };
  atEnd = true;
  document.body.dataset.chat = "room";
  $("room").setAttribute("aria-label", visible(place.name));
  $("room-name").textContent = place.thread ? `Thread in ${visible(place.name)}` : visible(place.name);
  $("room-text").value = drafts.get(current()) ?? "";
  $("room-text").placeholder = place.thread ? "Reply in the thread" : `Message ${visible(place.name)}`;
  grow($("room-text"));
  showSend();
  showPlace();
  showReplying();
  showTyping();
  note(null);
  render();
  load();
  if (matchMedia("(pointer: fine)").matches) $("room-text").focus({ preventScroll: true });
}

/** Leaves what's open. */
export function close() {
  if (!room) return;
  putAway();
  call({ type: "chat", hub: room.place.hub, what: "close" }).catch(() => {});
  near.disconnect();
  resetClips();
  room = null;
  delete document.body.dataset.chat;
  $("chat-state").hidden = true;
  $("chat-place").hidden = true;
}

// Sending ------------------------------------------------------------------

let sending = false;

const showSend = () => { $("room-send").disabled = sending || $("room-text").value.trim() === ""; };

async function sendText() {
  const mine = room;
  const text = $("room-text").value.trim();
  if (!mine || sending || !text) return;
  sending = true;
  showSend();
  note(null);
  try {
    const { replying } = mine;
    await ask(mine.place, "send", { text, reply_to: replying?.event });
    // Another may be picked to answer by now.
    if (mine.replying === replying) mine.replying = null;
    const key = keyOf(mine.place);
    if (drafts.get(key)?.trim() === text) drafts.delete(key);
    // Also when you left it and came back meanwhile.
    if (current() === key) {
      // What you wrote on meanwhile stays.
      if ($("room-text").value.trim() === text) $("room-text").value = "";
      grow($("room-text"));
      showReplying();
      mine.starts = false;
      toEnd();
    }
  } catch (error) {
    if (room === mine) note(`Not sent: ${error.message}`);
  }
  sending = false;
  showSend();
}

// What the hubs say --------------------------------------------------------

/** Takes that `hub` let this device in: what was open there is opened again. */
export function welcomed(id) {
  if (!hubs.sees("chat", id)) said.delete(id);
  if (room?.place.hub !== id) return;
  if (hubs.sees("chat", id)) load();
  else {
    Object.assign(room, { items: [], loaded: false });
    render();
    tell("room-empty", null);
    note("This device may no longer see the chat there.");
  }
}

/** Lets go of the rooms of machines no longer paired. */
export function linked(all) {
  for (const id of said.keys()) if (!all.some((one) => one.id === id)) said.delete(id);
}

/** Handles what a hub says about its chat; false for anything else. */
export function heard(message) {
  if (message.type === "rooms") {
    said.set(message.hub, message);
    return true;
  }
  if (message.type !== "room-changed" && message.type !== "room-typing") return false;
  // One for a room that was open before.
  if (!room?.loaded || message.hub !== room.place.hub || message.account !== room.place.account || message.room !== room.place.room) return true;
  if (message.type === "room-typing") {
    room.typing = message.who;
    showTyping();
  } else if ((message.thread ?? null) === (room.place.thread ?? null)) {
    apply(room.items, message.changes);
    render();
    markRead();
  }
  return true;
}

/** `opener(place)` opens a room; `changed()` is called when the list is to be drawn again. */
export function setup(opener, changed) {
  openRoom = opener;
  $("room-find").addEventListener("input", changed);
  $("rooms-more").addEventListener("click", () => {
    whole = true;
    changed();
  });
  $("said").prepend(pinned);
  $("room-earlier").addEventListener("click", earlier);
  $("room-latest").addEventListener("click", () => {
    if (room) room.starts = false;
    toEnd();
  });
  $("said").addEventListener("scroll", ({ target }) => {
    if (room && target.scrollTop > 0) room.starts = false;
    whereAt();
    if (target.scrollTop < 600) earlier();
    if (atEnd) markRead();
  }, { passive: true });
  new ResizeObserver(() => atEnd && toEnd()).observe($("said"));
  document.addEventListener("visibilitychange", markRead);
  const box = $("room-text");
  box.addEventListener("input", () => {
    grow(box);
    showSend();
  });
  box.addEventListener("keydown", (event) => {
    if (event.isComposing || event.key !== "Enter" || event.shiftKey) return;
    if (event.ctrlKey || event.metaKey || matchMedia("(pointer: fine)").matches) {
      event.preventDefault();
      sendText();
    }
  });
  // The keyboard stays up.
  $("room-send").addEventListener("pointerdown", (event) => event.preventDefault());
  $("room-box").addEventListener("submit", (event) => {
    event.preventDefault();
    sendText();
  });
}
