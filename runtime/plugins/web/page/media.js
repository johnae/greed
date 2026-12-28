// The images and videos a doc shows, fetched from its project a piece at a
// time: an image when it comes into view, a video when you play it, since it
// may be big.

import { button, el } from "./dom.js";
import { show } from "./photos.js";

const KINDS = ["image/png", "image/jpeg", "image/gif", "image/webp", "video/mp4", "video/webm", "video/quicktime"];
const VIDEO = /\.(mp4|m4v|webm|mov)$/i;

// Asks for the piece of a file that starts so many bytes in; false when
// there's no connection.
let ask = null;
// What the doc open shows, by path: its node, what came so far, and once
// it's whole the address it has here.
let files = new Map();

const seen = new IntersectionObserver((changes) => {
  for (const { isIntersecting, target } of changes) {
    if (!isIntersecting) continue;
    seen.unobserve(target);
    fetchFile(files.get(target.dataset.path));
  }
}, { rootMargin: "300px" });

/** Lets go of what the last doc showed; `asker(path, from)` asks for the next one's. */
export function reset(asker) {
  seen.disconnect();
  for (const file of files.values()) if (file.url) URL.revokeObjectURL(file.url);
  files = new Map();
  ask = asker;
}

function say(file, text) {
  file.node.replaceChildren(el("span", "about", text));
}

function fetchFile(file) {
  if (!file || file.wanted || file.url) return;
  Object.assign(file, { wanted: true, pieces: [], got: 0, version: null });
  say(file, `Loading ${file.label}…`);
  ask(file.path, 0);
}

function offer(file) {
  const play = button("play", undefined, () => fetchFile(file));
  play.append(el("span", "sign", "▶"), el("span", undefined, file.label));
  file.node.replaceChildren(play);
}

/** Puts the files `page` shows where they go. */
export function fill(page) {
  for (const place of page.querySelectorAll(".embed")) {
    const { path } = place.dataset;
    const known = files.get(path);
    if (known) {
      // The doc was written again; what it shows stays as it was. Shown
      // twice, the second is only what it says.
      if (!page.contains(known.node)) place.replaceWith(known.node);
      continue;
    }
    const file = { path, label: place.textContent, video: VIDEO.test(path), node: el("span", "media") };
    file.node.dataset.path = path;
    files.set(path, file);
    place.replaceWith(file.node);
    if (file.video) {
      offer(file);
    } else {
      say(file, file.label);
      seen.observe(file.node);
    }
  }
}

function giveUp(file, why) {
  file.wanted = false;
  file.pieces = [];
  say(file, `Can't show ${file.label}: ${why}`);
  file.node.append(button("quiet-button", "Try again", () => fetchFile(file)));
}

function whole(file, kind) {
  file.url = URL.createObjectURL(new Blob(file.pieces, { type: kind }));
  file.wanted = false;
  file.pieces = [];
  if (kind.startsWith("video/")) {
    const player = el("video");
    Object.assign(player, { src: file.url, controls: true, playsInline: true });
    player.setAttribute("aria-label", file.label);
    player.addEventListener("error", () => say(file, `This browser can't play ${file.label}.`));
    file.node.replaceChildren(player);
    // A browser that thinks the tap was too long ago leaves it to you.
    player.play().catch(() => {});
  } else {
    const image = el("img");
    Object.assign(image, { src: file.url, alt: file.label });
    const larger = button("larger", undefined, () => show(file.url));
    larger.append(image);
    file.node.replaceChildren(larger);
  }
}

const bytesOf = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));

/** Takes a piece the hub sent. */
export function arrived({ path, from, file: piece, why }) {
  const file = files.get(path);
  // One asked for twice, over a dropped connection, counts once.
  if (!file?.wanted || from !== file.got) return;
  if (!piece || !KINDS.includes(piece.kind)) {
    giveUp(file, why ?? "it isn't an image or a video");
    return;
  }
  file.version ??= piece.version;
  const bytes = bytesOf(piece.data);
  if (piece.version !== file.version || (bytes.length === 0 && file.got < piece.size)) {
    giveUp(file, "it changed on the way");
    return;
  }
  file.pieces.push(bytes);
  file.got += bytes.length;
  if (file.got >= piece.size) {
    whole(file, piece.kind);
    return;
  }
  say(file, `Loading ${file.label}… ${Math.floor((100 * file.got) / piece.size)}%`);
  ask(path, file.got);
}

/** Says why nothing on its way is coming. */
export function failed(why) {
  for (const file of files.values()) if (file.wanted) giveUp(file, why);
}

/** Asks again for what was on its way when the connection dropped. */
export function again() {
  for (const file of files.values()) if (file.wanted) ask(file.path, file.got);
}
