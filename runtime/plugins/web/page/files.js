// Files picked for your next message, other than photos: each goes to the
// agent's machine a piece at a time, from when it's picked, and the message
// says which go with it.

import { $, button, el } from "./dom.js";
import { dataUrl } from "./photos.js";

// A device's message may be 1 MB, and base64 makes this a third more.
const PIECE = 512 * 1024;
// The biggest Greed takes (the agent plugin's `files.most`).
const BIGGEST = 50 * 1024 * 1024;

// Those picked, in order: `ref` the page's own name for one, `key` Greed's,
// `got` how much of it is there. The first not done is on its way.
let picked = [];
let going = [];
let refs = 0;
// Sends a piece; false when there's no connection.
let ask = () => false;
// Told when what's picked changes, and what went wrong.
let changed = () => {};
let failed = () => {};

const done = (one) => one.key !== null && one.got >= one.file.size;

/** A size as people read it, as Greed writes it. */
export function size(bytes) {
  if (bytes < 1000) return `${bytes} B`;
  return bytes < 1e6 ? `${(bytes / 1e3).toFixed(1)} kB` : `${(bytes / 1e6).toFixed(1)} MB`;
}

function show() {
  changed();
  const list = $("files");
  list.hidden = picked.length === 0;
  list.replaceChildren(...picked.map((one) => {
    const item = el("li");
    const how = done(one) ? size(one.file.size) : `${Math.floor((100 * one.got) / (one.file.size || 1))}% of ${size(one.file.size)}`;
    const remove = button("remove", "×", () => drop(one));
    remove.setAttribute("aria-label", `Remove ${one.file.name}`);
    item.append(el("span", "name", one.file.name), el("span", "where", how), remove);
    return item;
  }));
}

function drop(one) {
  const first = picked.find((other) => !done(other)) === one;
  picked = picked.filter((other) => other !== one);
  show();
  if (first) next();
}

// Sends the next piece of the first file that isn't all there.
async function next() {
  const one = picked.find((other) => !done(other));
  if (!one) return;
  const { ref } = one;
  let url = null;
  try {
    url = await dataUrl(one.file.slice(one.got, one.got + PIECE));
  } catch {
    failed(`This browser can't read ${one.file.name}.`);
    drop(one);
    return;
  }
  // Removed, or begun again, while it was read.
  if (!picked.includes(one) || one.ref !== ref) return;
  ask({ ref, name: one.file.name, file: one.key ?? undefined, from: one.got, data: url.slice(url.indexOf(",") + 1) });
}

/** Adds `files` to the next message. */
export function add(files) {
  const idle = picked.every(done);
  for (const file of files) {
    if (file.size > BIGGEST) failed(`${file.name} is over ${BIGGEST / (1024 * 1024)} MB, the most a file may be.`);
    else picked.push({ ref: (refs += 1), file, key: null, got: 0 });
  }
  show();
  if (idle) next();
}

/** Takes what became of a piece. */
export function heard({ ref, file, size: got, why }) {
  const one = picked.find((other) => other.ref === ref);
  if (!one) return;
  if (why) {
    failed(`${one.file.name} didn't get there: ${why}`);
    drop(one);
    return;
  }
  one.key = file;
  one.got = got;
  show();
  next();
}

/** Starts over for another agent; `asker(piece)` sends a piece to it. */
export function reset(asker) {
  ask = asker;
  picked = [];
  show();
}

/** Begins again with what was on its way when the connection dropped. */
export function again() {
  for (const one of picked) if (!done(one)) Object.assign(one, { ref: (refs += 1), key: null, got: 0 });
  show();
  next();
}

/** How many go with the next message. */
export const count = () => picked.length;

/** Whether some are still on their way. */
export const busy = () => !picked.every(done);

/** What the message sent now names them by. */
export function take() {
  going = [...picked];
  return going.map((one) => one.key);
}

/** Drops those taken last, which got there; ones added since stay. */
export function sent() {
  picked = picked.filter((one) => !going.includes(one));
  show();
}

/** Calls `onChange` when what's picked changes, `onProblem(text)` when one can't go. */
export function setup(onChange, onProblem) {
  changed = onChange;
  failed = onProblem;
}
