// Puts the laptop's and the phone's recordings into one video, `node
// compose.mjs OUT`, OUT being what record.sh filled: whichever is in use is
// the big one. The rims round them, the terminal between the laptop's halves
// and the captions are drawn with chromium; ffmpeg does the rest.
import { execFileSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const out = process.argv[2];
const work = mkdtempSync(join(tmpdir(), "greed-compose-"));
const SIZE = { width: 1600, height: 900 };
// Each screen as it's recorded, in pixels, and how round its corners are.
const LAPTOP = { width: 1320, height: 826, round: 12, rim: 2 };
const PHONE = { width: 720, height: 1320, round: 56, rim: 14 };

// Draws `body` as NAME.png, see-through where nothing is.
const draw = (name, body, { width, height } = SIZE) => {
  const page = join(work, `${name}.html`), picture = join(work, `${name}.png`);
  writeFileSync(page, `<!doctype html><meta charset="utf-8"><style>
    * { margin: 0; box-sizing: border-box } body { overflow: hidden; font: 26px "Noto Sans", sans-serif; color: #ece1d1 }
  </style>${body}`);
  execFileSync("chromium", ["--headless=new", `--user-data-dir=${join(work, "chromium")}`, "--no-first-run",
    "--hide-scrollbars", "--default-background-color=00000000", `--window-size=${width},${height}`,
    `--screenshot=${picture}`, `file://${page}`], { stdio: "ignore" });
  return picture;
};
// The shape of a screen, white where it shows, and the rim drawn on it.
const shape = (name, { width, height, round }) => draw(name, `<svg width="${width}" height="${height}" style="display:block">
  <rect width="100%" height="100%" fill="#000"/><rect width="100%" height="100%" rx="${round}" fill="#fff"/></svg>`, { width, height });
const rim = (name, { width, height, round, rim: by }) => draw(name, `<svg width="${width}" height="${height}" style="display:block">
  <rect x="${by / 2}" y="${by / 2}" width="${width - by}" height="${height - by}" rx="${round - by / 2}"
    fill="none" stroke="#4a4039" stroke-width="${by}"/></svg>`, { width, height });

const terminal = (name, typed) => draw(name, `<pre style="width:1320px;height:826px;padding:24px 28px;background:#1c1614;
  font:24px/1.5 'DejaVu Sans Mono',monospace"><span style="color:#8fb3a8">~/shop</span> $ greed
detached; greed attach shop comes back
<span style="color:#8fb3a8">~/shop</span> $ ${typed}<span style="background:#ece1d1"> </span></pre>`, LAPTOP);

const fps = 30;
const { marks, frames } = JSON.parse(readFileSync(join(out, "phone/phone.json"), "utf8"));
const length = (half) => readdirSync(join(out, half, "frames")).length / fps;
// When each part begins, in seconds: the laptop's first half ends as you
// detach, the phone's half comes after, then you type `greed attach shop`
// and the laptop's second half plays to the end.
const detached = length("laptop");
const phoneFrom = detached + 0.4;
const at = (mark) => phoneFrom + marks[mark] - marks.start;
const typing = at("end") + 0.3, attached = typing + 1.9, end = attached + length("back");

// The phone's frames come when something changes, so each says how long.
writeFileSync(join(work, "phone.txt"), "ffconcat version 1.0\n" + frames.map((one, i) => {
  const next = frames[i + 1]?.at ?? marks.end;
  return `file '${join(out, "phone/frames", one.name)}'\nduration ${Math.max(next - one.at, 0.001).toFixed(4)}\n`;
}).join(""));

const command = "greed attach shop";
const key = (i) => typing + 0.3 + i * 0.06;
const typed = [...command].map((_, i) => ({
  picture: terminal(`typed${i}`, command.slice(0, i + 1)), from: key(i),
  to: i + 1 === command.length ? attached : key(i + 1),
}));
const terminals = [{ picture: terminal("detached", ""), from: detached, to: key(0) }, ...typed];

// Where the screens are, from when: the top left corner and the width. The
// phone waits out of the picture until it's needed.
const MOVE = 0.7;
const places = [
  { from: 0, laptop: [150, 16, 1300], phone: [1640, 20, 469] },
  { from: detached + 0.2, laptop: [130, 170, 800], phone: [1091, 20, 469] },
  { from: typing - 0.1, laptop: [40, 90, 1020], phone: [1091, 20, 469] },
];
// `screen`'s `which`th number as an ffmpeg expression of t, easing from
// each place to the next.
const moving = (screen, which) => places.slice(1).reduce((so_far, { from, [screen]: to }, i) => {
  const by = to[which] - places[i][screen][which];
  const part = `clip((t-${from.toFixed(3)})/${MOVE},0,1)`;
  return by === 0 ? so_far : `${so_far}+${by}*${part}*${part}*(3-2*${part})`;
}, String(places[0][screen][which]));

const caption = (text, from, to, { x, y, width, size }, i) => ({
  picture: draw(`caption${i}`, `<p style="position:absolute;left:${x}px;top:${y}px;width:${width}px;
    text-align:center;font-size:${size}px">${text}</p>`), from, to,
});
const UNDER = { x: 150, y: 840, width: 1300, size: 28 };
const BESIDE = { x: 40, y: 710, width: 980, size: 34 };
const BACK = { x: 40, y: 760, width: 1020, size: 32 };
const captions = [
  ["An agent at work in shop, on the laptop", 0, detached + 0.2, UNDER],
  ["Detached. The agents keep working", detached + 0.2 + MOVE, at("waiting"), BESIDE],
  ["Now one waits for you", at("waiting"), at("question"), BESIDE],
  ["It asks before it changes staging", at("question"), at("allowed"), BESIDE],
  ["Allowed, from the phone", at("allowed"), typing - 0.1, BESIDE],
  ["The same conversation, back on the laptop", attached, end, BACK],
].map((one, i) => caption(...one, i));

const seconds = (n) => n.toFixed(3);
// ffmpeg's inputs, each known by its number in the graph.
const inputs = [];
let added = 0;
const input = (...options) => {
  inputs.push(...options.map(String));
  return added++;
};
const still = (picture) => input("-loop", 1, "-framerate", fps, "-i", picture);
const laptopFrames = input("-framerate", fps, "-i", join(out, "laptop/frames/%05d.png"));
const backFrames = input("-framerate", fps, "-i", join(out, "back/frames/%05d.png"));
const phoneFrames = input("-safe", 0, "-f", "concat", "-i", join(work, "phone.txt"));
const laptopShape = still(shape("laptop-shape", LAPTOP)), laptopRim = still(rim("laptop-rim", LAPTOP));
const phoneShape = still(shape("phone-shape", PHONE)), phoneRim = still(rim("phone-rim", PHONE));
for (const one of [...terminals, ...captions]) one.input = still(one.picture);
const during = ({ from, to }) => `enable='between(t,${seconds(from)},${seconds(to - 0.001)})'`;
const base = ({ width, height }, name) => `color=#0b0908:s=${width}x${height}:r=${fps}:d=${seconds(end)}[${name}]`;
const dress = (from, shaped, rimmed, screen) => [
  `[${shaped}]format=gray[${screen}-shape]`,
  `[${from}][${rimmed}]overlay=0:0,format=yuva444p[${screen}-rimmed]`,
  `[${screen}-rimmed][${screen}-shape]alphamerge,scale=w='2*trunc((${moving(screen, 2)})/2)':h=-2:eval=frame:flags=bicubic[${screen}]`,
];
const graph = [
  `color=#120e0d:s=${SIZE.width}x${SIZE.height}:r=${fps}:d=${seconds(end)}[v]`,
  base(LAPTOP, "l"), base(PHONE, "p"),
  `[${backFrames}]setpts=PTS-STARTPTS+${seconds(attached)}/TB[back]`,
  `[${phoneFrames}]fps=${fps},scale=${PHONE.width - 2 * PHONE.rim}:${PHONE.height - 2 * PHONE.rim},setpts=PTS-STARTPTS+${seconds(phoneFrom)}/TB[page]`,
  `[l][${laptopFrames}]overlay=0:0:eof_action=pass[t0]`,
  ...terminals.map((one, i) => `[t${i}][${one.input}]overlay=0:0:${during(one)}[t${i + 1}]`),
  `[t${terminals.length}][back]overlay=0:0:eof_action=repeat:enable='gte(t,${seconds(attached)})'[window]`,
  `[p][page]overlay=${PHONE.rim}:${PHONE.rim}:eof_action=repeat:enable='gte(t,${seconds(phoneFrom)})'[held]`,
  ...dress("window", laptopShape, laptopRim, "laptop"), ...dress("held", phoneShape, phoneRim, "phone"),
  `[v][laptop]overlay=x='${moving("laptop", 0)}':y='${moving("laptop", 1)}':eval=frame[a]`,
  `[a][phone]overlay=x='${moving("phone", 0)}':y='${moving("phone", 1)}':eval=frame[c0]`,
  ...captions.map((one, i) => `[c${i}][${one.input}]overlay=0:0:${during(one)}[c${i + 1}]`),
];
execFileSync("ffmpeg", ["-y", "-loglevel", "error", ...inputs, "-filter_complex", graph.join(";"),
  "-map", `[c${captions.length}]`, "-t", seconds(end), "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "20",
  "-movflags", "+faststart", join(out, "phone.mp4")], { stdio: "inherit" });
// The poster: the question on the phone.
execFileSync("ffmpeg", ["-y", "-loglevel", "error", "-ss", seconds(at("question") + 2), "-i", join(out, "phone.mp4"),
  "-frames:v", "1", join(out, "phone.png")], { stdio: "inherit" });
rmSync(work, { recursive: true, force: true });
console.log(`${join(out, "phone.mp4")}: ${seconds(end)} s, ${(statSync(join(out, "phone.mp4")).size / 1e6).toFixed(1)} MB`);
