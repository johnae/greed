// Playing a video or a recording that came a piece at a time, in a doc or a
// room.

import { el } from "./dom.js";

/** The bytes of a piece, which comes in base64. */
export const bytesOf = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));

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
