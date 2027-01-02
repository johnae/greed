// Small helpers the page's modules share.

export const $ = (id) => document.getElementById(id);

export function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

export function button(className, text, onClick) {
  const node = el("button", className, text);
  node.type = "button";
  node.addEventListener("click", onClick);
  return node;
}

// How long a question shows before its buttons work, so a tap meant for what
// was there before doesn't answer it.
export const ANSWER_PAUSE = 700;

/**
 * Has `buttons` of the question `key` wait until it's been answerable for a
 * while; `shown` keeps since when each has been.
 */
export function settled(shown, key, buttons) {
  if (!shown.has(key)) shown.set(key, Date.now());
  const left = shown.get(key) + ANSWER_PAUSE - Date.now();
  if (left <= 0) return;
  for (const one of buttons) one.disabled = true;
  setTimeout(() => {
    for (const one of buttons) one.disabled = false;
  }, left);
}

/**
 * Fills `list` with `rows` to tap, each `{ name, when, where, busy, now, run }`:
 * `busy` while it's being done, `now` when it's the one in use.
 */
export function tapRows(list, rows, disabled) {
  list.replaceChildren(...rows.map((row) => {
    const tap = button("project", undefined, row.run);
    tap.disabled = disabled;
    if (row.now) tap.setAttribute("aria-current", "true");
    const body = el("span", "body");
    const top = el("span", "top");
    top.append(el("span", "name", row.name), el("span", "when", row.when));
    body.append(top);
    if (row.where) body.append(el("span", row.busy ? "where wave" : "where", row.where));
    tap.append(body);
    const item = el("li");
    item.append(tap);
    return item;
  }));
}

/**
 * Draws `list` again with `items`. What you're at in it stays so, by its
 * `data-key`; while you write in it, the list waits until you're done.
 */
export function refill(list, items) {
  const focused = list.contains(document.activeElement) ? document.activeElement : null;
  if (focused?.tagName === "INPUT") return;
  list.replaceChildren(...items);
  const key = focused?.dataset.key;
  if (key) list.querySelector(`[data-key="${CSS.escape(key)}"]`)?.focus({ preventScroll: true });
}

/** Makes the text box `box` as high as what's in it. */
export function grow(box) {
  box.style.height = "auto";
  box.style.height = `${Math.min(box.scrollHeight, 200)}px`;
}

/** Shows `text` in the line called `id`, or hides the line without any. */
export function tell(id, text) {
  $(id).hidden = !text;
  $(id).textContent = text || "";
}

// What stands in the gutter beside something, and what it says to those who
// can't see it, as the editor's own marks.
const MARKS = {
  you: ["›", "You"],
  completed: ["✓", "done"],
  working: ["●", "working"],
  in_progress: ["●", "working"],
  waiting: ["◆", "waits for you"],
  idle: ["○", "idle"],
  pending: ["○", "not started"],
  failed: ["✗", "failed"],
  folded: ["…", "folded"],
  background: ["◌", "in the background"],
  on: ["●", "on"],
};

/**
 * The mark for `state`, called `label` when its own name doesn't say enough,
 * or nothing (null) when words beside it say it.
 */
export function mark(state, label) {
  const known = MARKS[state] ? state : "pending";
  const [glyph, name] = MARKS[known];
  const node = el("span", `mark ${known}`, glyph);
  if (label === null) node.setAttribute("aria-hidden", "true");
  else {
    node.setAttribute("role", "img");
    node.setAttribute("aria-label", label || name);
  }
  return node;
}

/** `what`, and which machine it's on when there are several. */
export const onMachine = (what, machine) => (machine ? `${what} on ${machine}` : what);

export function ago(since) {
  if (typeof since !== "number") return "";
  const seconds = Math.max(0, Math.floor(Date.now() / 1000) - since);
  if (seconds < 60) return "now";
  if (seconds < 3600) return `${Math.floor(seconds / 60)} min`;
  if (seconds < 86400) return `${Math.floor(seconds / 3600)} h`;
  return `${Math.floor(seconds / 86400)} d`;
}

/** `seconds` as a clock shows them: 0:42, 1:02:05. */
export function clock(seconds) {
  const [h, m, s] = [Math.floor(seconds / 3600), Math.floor(seconds / 60) % 60, Math.floor(seconds) % 60];
  const two = (n) => String(n).padStart(2, "0");
  return h > 0 ? `${h}:${two(m)}:${two(s)}` : `${m}:${two(s)}`;
}

/** What this browser keeps as `name`; a private window may keep nothing. */
export function kept(name) {
  try {
    return localStorage.getItem(name);
  } catch {
    return null;
  }
}

/** Keeps `value` as `name`, or forgets it when it's null. */
export function keep(name, value) {
  try {
    if (value === null) localStorage.removeItem(name);
    else localStorage.setItem(name, value);
  } catch {
    // Asked again next time.
  }
}

/** A list as a hub passes it on, where an empty one may come as `{}`. */
export const some = (list) => (Array.isArray(list) ? list : []);

/** The last part of a path. */
export const basename = (path) => path.replace(/\/+$/, "").split("/").pop() || path;

/** A path with the home folder as ~. */
export const tilde = (path) => path.replace(/^\/(home|Users)\/[^/]+(?=\/|$)/, "~");

// Characters that show as nothing, or change the order others show in.
const HIDDEN = /[\p{Cf}\p{Cc}\p{Zl}\p{Zp}\u115F\u1160\u3164\uFFA0]/gu;

/** `text` with those written out, so it can't read as something else. */
export const visible = (text) => String(text).replace(HIDDEN, (c) => (c === "\n" || c === "\t" ? c
  : `⟨U+${c.codePointAt(0).toString(16).toUpperCase().padStart(4, "0")}⟩`));
