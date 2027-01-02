// A sheet to read something on: beside the chat when there's room, where the
// chat goes on; else over the page. One is open at a time.

import { $ } from "./dom.js";

const beside = matchMedia("(min-width: 1200px)");
const all = new Map();

// Beside the chat when there's room; else over it.
function appear(id) {
  for (const other of all.keys()) if (other !== id) $(other).close();
  if (beside.matches) $(id).show();
  else $(id).showModal();
}

/** Opens the sheet `id` unless it is. */
export function show(id) {
  if (!$(id).open) appear(id);
}

/** Closes what's over the page; one beside the chat stays. */
export function clear() {
  if (!beside.matches) for (const id of all.keys()) $(id).close();
}

/** Makes the dialog `id` such a sheet; `closed()` is called once it's gone. */
export function setup(id, closed) {
  all.set(id, closed);
  // Beside the chat the browser doesn't close it by itself.
  $(id).addEventListener("keydown", (event) => {
    if (event.key === "Escape" && !event.isComposing && beside.matches) $(id).close();
  });
  $(id).addEventListener("close", () => {
    // It comes a moment later, when it may be open again.
    if (!$(id).open) closed();
  });
}

beside.addEventListener("change", () => {
  for (const id of all.keys()) {
    if (!$(id).open) continue;
    $(id).close();
    appear(id);
  }
});
