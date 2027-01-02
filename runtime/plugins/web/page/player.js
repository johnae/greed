// Files that come a piece at a time, and playing a video or a recording that
// did, in a doc or a room.

import { el } from "./dom.js";

/** The bytes of a piece, which comes in base64. */
export const bytesOf = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));

/**
 * All the pieces of a file: `ask(from)` gets the one that starts so many bytes
 * in, and `progress(percent)` hears how far it is. Null once `wanted()` is
 * false.
 */
export async function piecesOf(ask, wanted, progress) {
  const pieces = [];
  let got = 0;
  for (;;) {
    const piece = await ask(got);
    if (!wanted()) return null;
    const bytes = bytesOf(piece.data);
    if (bytes.length === 0 && piece.size > 0) throw new Error("it came without the end");
    pieces.push(bytes);
    got += bytes.length;
    if (got >= piece.size) return pieces;
    progress(Math.floor((100 * got) / piece.size));
  }
}

/** Plays the video or recording at `url`, called `label`, in `node`. */
export function playerOf(node, url, kind, label) {
  const player = el(kind.startsWith("video/") ? "video" : "audio");
  Object.assign(player, { src: url, controls: true, playsInline: true });
  player.setAttribute("aria-label", label);
  player.addEventListener("error", () => node.replaceChildren(el("span", "about", `This browser can't play ${label}.`)));
  node.replaceChildren(player);
  // A browser that thinks the tap was too long ago leaves it to you.
  player.play().catch(() => {});
}
