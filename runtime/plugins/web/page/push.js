// Push messages: with them on, each hub pushes when something new waits and
// this device doesn't show the page. Browsers give push only to https pages.

import { pairingOf } from "./connect.js";
import { $ } from "./dom.js";

let send = null;

// This device as each hub knows it, by the hub's id: whether it takes pushes
// (`push`), and the key to ask the browser for them with (`push_key`).
const devices = new Map();

function pushable() {
  return window.isSecureContext && "serviceWorker" in navigator && "PushManager" in window;
}

function keyBytes(text) {
  const base = text.replace(/-/g, "+").replace(/_/g, "/");
  const raw = atob(base + "=".repeat((4 - (base.length % 4)) % 4));
  return Uint8Array.from(raw, (c) => c.charCodeAt(0));
}

// A browser gives each service worker pushes from one sender, so every hub
// gets a worker of its own, told apart by the address it's for.
function scopeOf(id) {
  return new URL(pairingOf(id)?.first ? "./" : `./push/${id.slice(0, 16)}/`, location.href).href;
}

async function workerOf(id) {
  // Before waiting, as one being forgotten is gone after.
  const scope = scopeOf(id);
  return (await navigator.serviceWorker.getRegistrations()).find((one) => one.scope === scope);
}

// Once `registration`'s worker runs, which it has to for pushes.
async function active(registration) {
  const worker = registration.installing ?? registration.waiting;
  if (registration.active || !worker) return registration;
  await new Promise((resolve) => {
    worker.addEventListener("statechange", () => {
      if (worker.state === "activated" || worker.state === "redundant") resolve();
    });
  });
  return registration;
}

async function unsubscribe(id) {
  const subscription = await (await workerOf(id))?.pushManager.getSubscription();
  await subscription?.unsubscribe();
}

async function subscribe(id) {
  const registration = await active(await navigator.serviceWorker.register("sw.js", { scope: scopeOf(id) }));
  await unsubscribe(id);
  const subscription = await registration.pushManager.subscribe({
    userVisibleOnly: true,
    applicationServerKey: keyBytes(devices.get(id).push_key),
  });
  send({ type: "subscribe", endpoint: subscription.endpoint, hub: id });
}

// The hubs that can push here, and whether all of them do.
const able = () => [...devices].filter(([id, device]) => device.push_key && pairingOf(id)).map(([id]) => id);
const isOn = () => able().length > 0 && able().every((id) => devices.get(id).push);

/** Shows whether pushes are on, or `problem`. */
export function showNotify(problem) {
  const button = $("notify");
  button.hidden = able().length === 0 || !pushable();
  button.setAttribute("aria-pressed", isOn() ? "true" : "false");
  button.textContent = problem || (isOn() ? "Notifying" : "Notify me");
}

// Turns them on for every hub that doesn't push yet, or off for all.
async function togglePush() {
  const button = $("notify");
  button.disabled = true;
  try {
    if (isOn()) {
      for (const id of able()) {
        await unsubscribe(id);
        send({ type: "unsubscribe", hub: id });
      }
    } else if (await Notification.requestPermission() !== "granted") {
      showNotify("Notifications blocked");
    } else {
      for (const id of able()) if (!devices.get(id).push) await subscribe(id);
    }
  } catch {
    showNotify("Can't notify here");
  } finally {
    button.disabled = false;
  }
}

/** Signed in to hub `id`: this device as it knows it. */
export function signedIn(id, now) {
  devices.set(id, now);
  showNotify();
}

/** Hub `id` says whether it pushes to this device now. */
export function turned(id, on) {
  devices.get(id).push = on;
  showNotify();
}

/** Takes no more pushes from hub `id`, which is being forgotten. */
export function forget(id) {
  devices.delete(id);
  send({ type: "unsubscribe", hub: id });
  if (pushable()) unsubscribe(id).catch(() => {});
  showNotify();
}

/** Clears the notices pushed, once the page is on screen. */
export function clear() {
  if (!pushable()) return;
  navigator.serviceWorker.getRegistrations()
    .then((all) => Promise.all(all.map((registration) => registration.getNotifications({ tag: "greed" }))))
    .then((notices) => notices.flat().forEach((notice) => notice.close()))
    .catch(() => {});
}

export function setup(sender) {
  send = sender;
  $("notify").addEventListener("click", togglePush);
}
