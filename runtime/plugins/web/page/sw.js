// The service worker: shows a notice when the hub pushes. A push carries
// nothing, so the notice says only that something waits; opening it opens
// the page, which shows what.

"use strict";

self.addEventListener("push", (event) => {
  event.waitUntil(self.registration.showNotification("Greed", {
    body: "Something waits for you.",
    icon: "icon.png",
    tag: "greed",
    renotify: true,
  }));
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
    for (const window of windows) {
      if ("focus" in window) return window.focus();
    }
    return self.clients.openWindow("./");
  })());
});
