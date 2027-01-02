// The videos and recordings in a room, fetched a piece at a time when you
// play one, since it may be big.

import { button, el, visible } from "./dom.js";
import { size } from "./files.js";
import { piecesOf, playerOf } from "./player.js";

// What a browser may play, by how its name ends; also the only kinds it's
// told a file is.
const KINDS = new Map([
  ["mp4", "video/mp4"],
  ["m4v", "video/mp4"],
  ["webm", "video/webm"],
  ["mov", "video/quicktime"],
  ["mp3", "audio/mpeg"],
  ["m4a", "audio/mp4"],
  ["ogg", "audio/ogg"],
  ["oga", "audio/ogg"],
  ["opus", "audio/ogg"],
  ["wav", "audio/wav"],
  ["flac", "audio/flac"],
  ["aac", "audio/aac"],
]);
// The biggest one played here (the web plugin's pieces.luau).
const MOST = 50 * 1024 * 1024;

// Those of the room that's open, by their message's event, which keep their
// place when the message is drawn again.
let clips = new Map();

// What kind of video or recording a file is, or null.
function kindOf({ mime, name }) {
  const said = (mime ?? "").split(";")[0].trim().toLowerCase();
  if ([...KINDS.values()].includes(said)) return said;
  return KINDS.get(name.split(".").pop().toLowerCase()) ?? null;
}

/** Lets go of those of the room before. */
export function reset() {
  for (const clip of clips.values()) if (clip.url) URL.revokeObjectURL(clip.url);
  clips = new Map();
}

const say = (clip, text) => clip.node.replaceChildren(el("span", "about", text));

function offer(clip) {
  const play = button("play", undefined, () => fetchClip(clip));
  play.append(el("span", "sign", "▶"), el("span", undefined, clip.label), el("span", "where", clip.size));
  clip.node.replaceChildren(play);
}

function giveUp(clip, why) {
  say(clip, `Can't play ${clip.label}: ${why}`);
  clip.node.append(button("quiet-button", "Try again", () => fetchClip(clip)));
}

async function fetchClip(clip) {
  say(clip, `Loading ${clip.label}…`);
  // Until you go to another room.
  const wanted = () => clips.get(clip.event) === clip;
  let pieces;
  try {
    pieces = await piecesOf(clip.ask, wanted, (percent) => say(clip, `Loading ${clip.label}… ${percent}%`));
  } catch (error) {
    if (wanted()) giveUp(clip, error.message);
    return;
  }
  if (!pieces) return;
  clip.url = URL.createObjectURL(new Blob(pieces, { type: clip.kind }));
  playerOf(clip.node, clip.url, clip.kind, clip.label);
}

/**
 * What plays the video or recording message `event` carries, `media`, or null
 * for another kind of file or too big a one. `ask(from)` gets the piece of it
 * that starts so many bytes in.
 */
export function clipNode(event, media, ask) {
  const kind = kindOf(media);
  if (!kind || media.size > MOST) return null;
  let clip = clips.get(event);
  if (!clip) {
    clip = { event, kind, ask, label: visible(media.name), size: media.size ? size(media.size) : "", node: el("div", "media"), url: null };
    clips.set(event, clip);
    offer(clip);
  }
  return clip.node;
}
