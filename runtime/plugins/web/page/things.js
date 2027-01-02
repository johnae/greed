// Links to what's yours: a chat message, a room, a report or a job, as your
// agents write them. Tapped, one opens here, at the machine it was written on.

import { el } from "./dom.js";

// What opens each kind, by the kind its link starts with:
// `(hub, key) => …`, which fails with why it can't.
let opens = {};
// The hub of the machine that said what `node` is in.
let hubAt = () => null;

const WORDS = { mail: "Mail isn't on this page yet: open it in Greed." };

async function follow(node) {
  if (node.hasAttribute("aria-busy")) return;
  node.setAttribute("aria-busy", "true");
  if (node.nextSibling?.className === "no-thing") node.nextSibling.remove();
  try {
    const [, kind, rest] = node.dataset.thing.match(/^([^:]*):(.*)$/s);
    const hub = hubAt(node);
    if (!opens[kind]) throw new Error(WORDS[kind] ?? "This opens in Greed, not here.");
    if (!hub) throw new Error("Its machine isn't paired here any more.");
    await opens[kind](hub, decodeURIComponent(rest));
  } catch (error) {
    const why = error instanceof URIError ? "This link is broken." : error.message;
    const note = el("span", "no-thing", ` (${why})`);
    note.setAttribute("role", "status");
    node.after(note);
  }
  node.removeAttribute("aria-busy");
}

/** Opens links with `openers`, by kind; `where(node)` gives the hub of what a node is in. */
export function setup(openers, where) {
  opens = openers;
  hubAt = where;
  document.addEventListener("click", ({ target }) => {
    const node = target.closest?.("a[data-thing]");
    if (node) follow(node);
  });
  // Without an address the browser doesn't press it.
  document.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || !event.target.matches?.("a[data-thing]")) return;
    event.preventDefault();
    follow(event.target);
  });
}
