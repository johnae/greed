// Push messages: with them on, the hub pushes when something new waits and
// this device doesn't show the page. Browsers give push only to https pages.

import { $ } from "./dom.js";

let send = null;

// This device as the hub said at sign-in: whether it takes pushes, and the
// key to ask the browser for them with.
let device = null;

function pushable() {
  return window.isSecureContext && "serviceWorker" in navigator && "PushManager" in window;
}

function keyBytes(text) {
  const base = text.replace(/-/g, "+").replace(/_/g, "/");
  const raw = atob(base + "=".repeat((4 - (base.length % 4)) % 4));
  return Uint8Array.from(raw, (c) => c.charCodeAt(0));
}

/** Shows whether pushes are on, or `problem`. */
export function showNotify(problem) {
  const button = $("notify");
  button.hidden = !device || !device.push_key || !pushable();
  if (!device) return;
  button.setAttribute("aria-pressed", device.push ? "true" : "false");
  button.textContent = problem || (device.push ? "Notifying" : "Notify me");
}

async function togglePush() {
  const button = $("notify");
  button.disabled = true;
  try {
    const registration = await navigator.serviceWorker.register("sw.js");
    const existing = await registration.pushManager.getSubscription();
    if (existing) await existing.unsubscribe();
    if (device.push) {
      send({ type: "unsubscribe" });
    } else if (await Notification.requestPermission() !== "granted") {
      showNotify("Notifications blocked");
    } else {
      const subscription = await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: keyBytes(device.push_key),
      });
      send({ type: "subscribe", endpoint: subscription.endpoint });
    }
  } catch {
    showNotify("Can't notify here");
  } finally {
    button.disabled = false;
  }
}

/** Signed in: this device as the hub knows it. */
export function signedIn(now) {
  device = now;
  showNotify();
}

/** The hub says whether it pushes to this device now. */
export function turned(on) {
  device.push = on;
  showNotify();
}

/** Clears the notices pushed, once the page is on screen. */
export function clear() {
  if (!pushable()) return;
  navigator.serviceWorker.getRegistration()
    .then((registration) => registration && registration.getNotifications({ tag: "greed" }))
    .then((notices) => notices && notices.forEach((notice) => notice.close()))
    .catch(() => {});
}

export function setup(sender) {
  send = sender;
  $("notify").addEventListener("click", togglePush);
}
