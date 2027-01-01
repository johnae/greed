// Images in a chat: the photos picked for your next message, and the ones in
// the transcript, fetched as they come into view.

import { $, button, el } from "./dom.js";

// The next message ----------------------------------------------------------

// As big as an agent's model takes them (acp's IMAGE_SIDE).
const LONGEST = 1568;
// A device's message may be 1 MB, and base64 makes this a third more.
const BIGGEST = 700000;
// The most in one message (the web plugin's PHOTOS).
const MOST = 10;

// The photos picked, as data: URLs, the ones of them on their way, and how
// many times more are being added.
let picked = [];
let going = [];
let adding = 0;

const blobOf = (canvas, quality) => new Promise((resolve) => canvas.toBlob(resolve, "image/jpeg", quality));

/** What's in `blob` as a data: URL. */
export const dataUrl = (blob) => new Promise((resolve, reject) => {
  const reader = new FileReader();
  reader.addEventListener("load", () => resolve(reader.result));
  reader.addEventListener("error", () => reject(reader.error));
  reader.readAsDataURL(blob);
});

// `file` as a JPEG small enough to send, whatever the browser can show.
async function shrunk(file) {
  const image = await createImageBitmap(file);
  let scale = Math.min(1, LONGEST / Math.max(image.width, image.height));
  try {
    for (;;) {
      const canvas = el("canvas");
      canvas.width = Math.max(1, Math.round(image.width * scale));
      canvas.height = Math.max(1, Math.round(image.height * scale));
      const context = canvas.getContext("2d");
      // A JPEG has nothing see-through.
      context.fillStyle = "#fff";
      context.fillRect(0, 0, canvas.width, canvas.height);
      context.drawImage(image, 0, 0, canvas.width, canvas.height);
      for (const quality of [0.85, 0.7]) {
        const blob = await blobOf(canvas, quality);
        if (!blob) throw new Error("can't make a JPEG of it");
        if (blob.size <= BIGGEST) return await dataUrl(blob);
      }
      scale *= 0.75;
    }
  } finally {
    image.close();
  }
}

// Told when the photos picked change.
let changed = () => {};

function showPicked() {
  changed();
  const strip = $("photos");
  strip.hidden = picked.length === 0;
  strip.replaceChildren(...picked.map((url, i) => {
    const item = el("li");
    const image = el("img");
    image.src = url;
    image.alt = "";
    // Tapped, it shows as large as it goes, to check it's the right one.
    const look = button("look", "", () => show(url));
    look.setAttribute("aria-label", `Show photo ${i + 1} larger`);
    look.append(image);
    const remove = button("remove", "×", () => {
      picked = picked.filter((other) => other !== url);
      showPicked();
    });
    remove.setAttribute("aria-label", `Remove photo ${i + 1}`);
    item.append(look, remove);
    return item;
  }));
}

/** Adds `files` to the next message; gives back what's wrong, if anything. */
export async function add(files) {
  let problem = null;
  const mine = chat;
  adding += 1;
  for (const file of files) {
    let url = null;
    try {
      url = await shrunk(file);
    } catch {
      problem = `This browser can't read ${file.name || "that image"}.`;
    }
    // Another agent was opened meanwhile.
    if (chat !== mine) return null;
    if (!url || picked.includes(url)) continue;
    if (picked.length >= MOST) {
      problem = `A message takes ${MOST} photos at most.`;
      break;
    }
    picked.push(url);
    showPicked();
  }
  adding -= 1;
  return problem;
}

/** Whether photos are still being made ready. */
export const busy = () => adding > 0;

/** The photos for the message sent now, as base64. */
export function take() {
  going = [...picked];
  return going.map((url) => url.slice(url.indexOf(",") + 1));
}

/** Drops the photos taken last, which got there; ones added since stay. */
export function sent() {
  picked = picked.filter((url) => !going.includes(url));
  showPicked();
}

// The transcript ------------------------------------------------------------

// Those fetched, by the image's id, so an entry drawn again has them at once;
// null while one is on its way.
let fetched = new Map();
let ask = () => {};
// Counts the agents opened.
let chat = 0;

const KINDS = ["image/png", "image/jpeg"];

const seen = new IntersectionObserver((changes) => {
  for (const { isIntersecting, target } of changes) {
    if (!isIntersecting) continue;
    seen.unobserve(target);
    const { id } = target.dataset;
    if (!fetched.has(id) && ask(id)) fetched.set(id, null);
  }
}, { rootMargin: "300px" });

/** Starts over for another agent; `asker(id)` asks for an image of it. */
export function reset(asker) {
  seen.disconnect();
  fetched = new Map();
  ask = asker;
  chat += 1;
  adding = 0;
  picked = [];
  showPicked();
}

/** Asks again for what was on its way when the connection dropped. */
export function again() {
  for (const [id, url] of fetched) if (url === null) fetched.delete(id);
  for (const node of document.querySelectorAll("#entries .picture:not(.there)")) {
    seen.unobserve(node);
    seen.observe(node);
  }
}

/** Puts the image at `url`, which shows `alt`, in the space kept for it. */
export function fill(node, url, alt = "") {
  const image = el("img");
  image.src = url;
  image.alt = alt;
  node.replaceChildren(image);
  node.classList.add("there");
}

/** Shows the image at `url` over the whole screen. */
export function show(url) {
  $("picture-image").src = url;
  $("picture").showModal();
}

/** The images of an entry, each in a space of its size until it's there. */
export function pictures(images) {
  const row = el("div", "pictures");
  for (const { id, width, height, loading } of images) {
    const node = button("picture", loading ? "" : `${width}×${height}`, () => {
      const url = fetched.get(id);
      if (url) show(url);
    });
    node.setAttribute("aria-label", "Show the image larger");
    node.dataset.id = id;
    if (!loading) {
      node.style.aspectRatio = `${width} / ${height}`;
      node.style.setProperty("--width", `${width}px`);
      node.style.setProperty("--ratio", width / height);
      const url = fetched.get(id);
      if (url) fill(node, url);
      else seen.observe(node);
    }
    row.append(node);
  }
  return row;
}

/** Takes an image the hub sent. */
export function arrived({ image: id, data, kind, why }) {
  const url = data && KINDS.includes(kind) ? `data:${kind};base64,${data}` : null;
  if (url) fetched.set(id, url);
  for (const node of document.querySelectorAll("#entries .picture")) {
    if (node.dataset.id !== id) continue;
    if (url) fill(node, url);
    else node.textContent = `Can't show this image: ${why}`;
  }
}

/** How many photos go with the next message. */
export const count = () => picked.length;

/** Calls `onChange` whenever the photos picked change. */
export function setup(onChange) {
  changed = onChange;
  $("picture").addEventListener("click", () => $("picture").close());
}
