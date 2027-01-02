// Questions to a hub that it answers once, told apart by a number: what its
// assistant is asked, its chat and its mail.

let send = null;
// What's asked of a hub and not answered yet, by its number.
const asked = new Map();
let number = 0;

/** Sends `message` to the hub it says; its answer, or an error with why not. */
export function call(message) {
  return new Promise((resolve, reject) => {
    number += 1;
    asked.set(number, { hub: message.hub, resolve, reject });
    if (send({ ...message, n: number })) return;
    asked.delete(number);
    reject(new Error("Not connected. Try again once it is."));
  });
}

/** Lets go of what was asked of a hub that's not in `hubs` or not live: the answers went with the connection. */
export function linked(hubs) {
  for (const [n, one] of asked) {
    if (hubs.find((hub) => hub.id === one.hub)?.live) continue;
    asked.delete(n);
    one.reject(new Error("The connection dropped: look how it went, then try again."));
  }
}

/** Handles an answer; false for anything else. */
export function heard(message) {
  if (!["assistant", "chat", "mail"].includes(message.type)) return false;
  const one = asked.get(message.n);
  // Only the one asked answers.
  if (one?.hub !== message.hub) return true;
  asked.delete(message.n);
  if (message.why) one.reject(new Error(message.why));
  else one.resolve(message);
  return true;
}

export function setup(sender) {
  send = sender;
}
