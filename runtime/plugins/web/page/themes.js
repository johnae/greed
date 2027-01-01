// The page's theme. A browser starts out in the one the editor uses on the
// machine it paired with, and keeps it until you pick another here: what you
// pick in the editor doesn't change it. The themes are those of your machines.

import { $, button, el, keep, kept, tell } from "./dom.js";
import { list as hubs } from "./hubs.js";

const COLORS = ["bg", "text", "raised", "high", "sunk", "rule", "accent", "idle", "host", "you", "working", "waiting", "done", "failed", "glow"];
const SWATCH = ["bg", "text", "accent", "idle", "failed"];

// How long the machines have to say which themes they have.
const ANSWER_WITHIN = 10000;

let send = null;
// The colours worn, as they're kept: null until a machine said the first
// ones, "" for the stylesheet's own.
let worn = kept("greed.colors");
// The hubs that can say their themes, and what each said, by its id.
const can = new Set();
const said = new Map();
let waiting = null;

// Whether `colors` are colours for the page, and nothing else.
const wearable = (colors) => colors?.bg !== undefined
  && Object.entries(colors).every(([name, color]) => COLORS.includes(name) && /^#[0-9a-f]{6}$/i.test(color));

// The colours in one order, so the same ones are the same text.
const written = (colors) => JSON.stringify(colors, COLORS);

const channels = (color) => [1, 3, 5].map((i) => parseInt(color.slice(i, i + 2), 16));

// How light `color` is, as WCAG has it.
function light(color) {
  const [r, g, b] = channels(color).map((n) => {
    const part = n / 255;
    return part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

// How far apart `a` and `b` are, as WCAG has it: from 1 to 21.
function contrast(a, b) {
  const [low, high] = [light(a), light(b)].sort((x, y) => x - y);
  return (high + 0.05) / (low + 0.05);
}

// `a` with `part` of `b` in it.
function mixed(a, b, part) {
  const to = channels(b);
  return `#${channels(a).map((n, i) => Math.round(n + (to[i] - n) * part).toString(16).padStart(2, "0")).join("")}`;
}

// What the page writes in, and writes on in the background's colour.
const INKS = ["accent", "idle", "host", "you", "working", "waiting", "done", "failed"];
const READABLE = 3;

// `colors` with the inks that can be read: an editor has some of them only
// behind text, where a theme like zenbones keeps them close to the background.
function readable(colors) {
  const out = { ...colors };
  const faint = (color) => contrast(color, colors.bg) < READABLE;
  if (out.accent && out.you && faint(out.accent)) out.accent = out.you;
  for (const name of INKS) {
    if (!out[name] || !colors.text) continue;
    const from = out[name];
    for (let part = 0.1; part < 1 && faint(out[name]); part += 0.1) out[name] = mixed(from, colors.text, part);
  }
  return out;
}

function wear(own) {
  const root = document.documentElement;
  const colors = readable(own);
  for (const name of COLORS) {
    if (colors[name]) root.style.setProperty(`--${name}`, colors[name]);
    else root.style.removeProperty(`--${name}`);
  }
  root.style.colorScheme = contrast(colors.bg, "#ffffff") > contrast(colors.bg, "#000000") ? "dark" : "light";
  document.querySelector("meta[name=theme-color]").content = colors.bg;
}

function take(colors) {
  wear(colors);
  worn = written(colors);
  keep("greed.colors", worn);
}

if (worn) {
  let colors = null;
  try {
    colors = JSON.parse(worn);
  } catch { /* As if none were kept. */ }
  if (wearable(colors)) wear(colors);
  worn = wearable(colors) ? written(colors) : null;
}

/** Starts out in `colors`, those of a machine's editor, in a browser that has none yet. */
export function begin(colors) {
  if (worn !== null) return;
  if (wearable(colors)) take(colors);
  else {
    worn = "";
    keep("greed.colors", worn);
  }
}

// Every machine's themes by name, each once: as the first paired has it.
function themes() {
  const all = new Map();
  for (const { id } of hubs()) {
    for (const theme of said.get(id) ?? []) if (!all.has(theme.name)) all.set(theme.name, theme);
  }
  return [...all.values()].sort((a, b) => a.name.localeCompare(b.name));
}

function markWorn() {
  for (const row of $("theme-list").querySelectorAll("button")) {
    if (row.dataset.colors === worn) row.setAttribute("aria-current", "true");
    else row.removeAttribute("aria-current");
  }
}

function themeRow({ name, colors }) {
  const row = button("project theme", undefined, () => {
    take(colors);
    markWorn();
  });
  row.dataset.colors = written(colors);
  row.dataset.name = name;
  const shown = readable(colors);
  const swatch = el("span", "swatch");
  for (const color of SWATCH) {
    const part = el("i");
    part.style.background = shown[color];
    swatch.append(part);
  }
  row.append(el("span", "name", name), swatch);
  const item = el("li");
  item.append(row);
  return item;
}

function render() {
  const list = $("theme-list");
  const focused = list.contains(document.activeElement) ? document.activeElement.dataset.name : null;
  const all = themes();
  const first = list.childElementCount === 0;
  list.replaceChildren(...all.map(themeRow));
  markWorn();
  if (focused) list.querySelector(`[data-name="${CSS.escape(focused)}"]`)?.focus({ preventScroll: true });
  else if (first) list.querySelector("[aria-current]")?.scrollIntoView({ block: "center" });
  tell("theme-none", all.length > 0 ? null : waiting ? "Asking your machines…" : "No machine here can say its themes. It takes one that's connected, with a newer Greed.");
}

function ask() {
  const asked = [...can].filter((hub) => send({ type: "themes", hub }));
  clearTimeout(waiting);
  waiting = asked.length === 0 ? null : setTimeout(() => {
    waiting = null;
    render();
  }, ANSWER_WITHIN);
}

/** Takes what `hub` said it can as it let this page in. */
export function welcomed(hub, message) {
  if (message.themes === true) can.add(hub);
  else can.delete(hub);
  if (!$("themes").open) return;
  ask();
  render();
}

/** Handles the themes a machine has; false for anything else. */
export function heard(message) {
  if (message.type !== "themes") return false;
  said.set(message.hub, message.themes.filter(({ name, colors }) => typeof name === "string" && wearable(colors)));
  if ($("themes").open) render();
  return true;
}

export function setup(sender) {
  send = sender;
  $("themes-open").addEventListener("click", () => {
    $("theme-list").replaceChildren();
    $("themes").showModal();
    ask();
    render();
  });
  $("themes-close").addEventListener("click", () => $("themes").close());
}
