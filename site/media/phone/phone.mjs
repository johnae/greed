// The phone's half of the recording: the page in headless Chromium at a
// phone's size, driven over the DevTools protocol, its frames saved with
// when each was drawn. Then the page in a wide window, for the docs:
// web-desktop.png, beside OUT. `node phone.mjs OUT URL GONE`: OUT is where
// frames go, URL the page with a pairing code, and GONE a file that's there
// once the laptop has let go. Needs chromium.
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [out, url, gone] = process.argv.slice(2);
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
mkdirSync(join(out, "frames"), { recursive: true });
const profile = mkdtempSync(join(tmpdir(), "greed-phone-"));
const chromium = spawn("chromium", [
  "--headless=new", "--remote-debugging-port=0", `--user-data-dir=${profile}`,
  "--no-first-run", "--disable-extensions", "--hide-scrollbars", "about:blank",
], { stdio: ["ignore", "ignore", "pipe"] });
const address = await new Promise((found, failed) => {
  let said = "";
  chromium.stderr.on("data", (data) => {
    said += data;
    const at = said.match(/DevTools listening on (ws:\S+)/);
    if (at) found(at[1]);
  });
  setTimeout(() => failed(new Error(`chromium didn't start: ${said}`)), 15000);
});
const socket = new WebSocket(address);
await new Promise((open) => socket.addEventListener("open", open));

let last = 0, session, frames = 0;
const waiting = new Map(), drawn = [];
const call = (method, params = {}) => new Promise((resolve, reject) => {
  last += 1;
  waiting.set(last, { resolve, reject });
  socket.send(JSON.stringify({ id: last, method, params, ...(session && { sessionId: session }) }));
});
socket.addEventListener("message", ({ data }) => {
  const message = JSON.parse(data);
  if (message.id) {
    const { resolve, reject } = waiting.get(message.id);
    waiting.delete(message.id);
    message.error ? reject(new Error(message.error.message)) : resolve(message.result);
  } else if (message.method === "Page.screencastFrame") {
    const name = `${String(frames++).padStart(5, "0")}.png`;
    writeFileSync(join(out, "frames", name), Buffer.from(message.params.data, "base64"));
    drawn.push({ name, at: message.params.metadata.timestamp });
    call("Page.screencastFrameAck", { sessionId: message.params.sessionId });
  }
});
const evaluate = async (expression) => {
  const { result, exceptionDetails } = await call("Runtime.evaluate", { expression, returnByValue: true });
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
  return result.value;
};
const until = async (what, ms = 15000) => {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(50)) {
    if (await evaluate(what).catch(() => false)) return;
  }
  throw new Error(`never: ${what}\n${await evaluate("document.body.innerText")}`);
};
// Taps what `selector` finds, with a dot where the finger is.
const tap = async (selector) => {
  await evaluate(`(() => {
    const box = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect();
    const dot = document.createElement("div");
    dot.style.cssText = "position:fixed;z-index:99;width:44px;height:44px;border-radius:50%;pointer-events:none;"
      + "background:#fff6;box-shadow:0 0 0 2px #fff8;transform:translate(-50%,-50%);"
      + "left:" + (box.x + Math.min(box.width / 2, 120)) + "px;top:" + (box.y + box.height / 2) + "px";
    (document.querySelector("dialog[open]") ?? document.body).append(dot);
    setTimeout(() => dot.remove(), 450);
  })()`);
  await sleep(300);
  await evaluate(`document.querySelector(${JSON.stringify(selector)}).click()`);
};

// The page as it is now, as `path`.
const picture = async (path) => {
  const { data } = await call("Page.captureScreenshot", { format: "png" });
  writeFileSync(path, Buffer.from(data, "base64"));
};

// Chromium may be behind a wrapper script, so it's asked to go, not killed.
const close = async (code) => {
  const over = new Promise((exit) => chromium.on("exit", exit));
  session = undefined;
  call("Browser.close").catch(() => {});
  await over;
  rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
  process.exit(code);
};
process.on("SIGTERM", () => close(1));
process.on("unhandledRejection", () => close(1));

const marks = {};
const mark = (name) => { marks[name] = Date.now() / 1000; };
let failed = 0;
try {
  ({ sessionId: session } = await call("Target.attachToTarget", {
    targetId: (await call("Target.createTarget", { url: "about:blank" })).targetId, flatten: true,
  }));
  await call("Page.enable");
  await call("Runtime.enable");
  await call("Emulation.setDeviceMetricsOverride", { width: 380, height: 696, deviceScaleFactor: 2, mobile: true });
  await call("Page.navigate", { url });
  await until(`document.querySelector("#agent-list button.row")`);
  while (!existsSync(gone)) await sleep(30);
  await call("Page.startScreencast", { format: "png", maxWidth: 760, maxHeight: 1392 });
  mark("start");
  await until(`document.querySelector("#agent-list button.row").innerText.includes("kubectl")`);
  mark("waiting");
  await sleep(2200);
  await tap("#agent-list button.row");
  await until(`document.querySelector("#asking .question .allow")`);
  mark("question");
  await sleep(3200);
  // It changes the cluster, so the page asks for a second tap.
  await tap("#asking .question .allow");
  await sleep(1400);
  await tap("#asking .question .allow");
  mark("allowed");
  await until(`document.querySelector("#entries").innerText.includes("the deployment.")`);
  mark("done");
  await sleep(2500);
  mark("end");
  await call("Page.stopScreencast");
  // The same chat in a wide window, the agents in a drawer beside it.
  await call("Emulation.setDeviceMetricsOverride", { width: 1200, height: 750, deviceScaleFactor: 2, mobile: false });
  await sleep(1000);
  await picture(join(out, "../web-desktop.png"));
} catch (error) {
  failed = 1;
  console.error(error.message);
  await picture(join(out, "failed.png"));
}
writeFileSync(join(out, "phone.json"), JSON.stringify({ marks, frames: drawn }));
await close(failed);
