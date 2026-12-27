// Picking what a slash command takes, like /model: the choices in a sheet,
// the one in use marked. Some lead to more of them, like a provider to its
// models, and Back goes up again.

import { $, tapRows, tell } from "./dom.js";

let send = null;
let opened = null;
// What's being picked: the agent, the command's name, the choices picked on
// the way and the step they led to (null until it comes), and the one being
// set, if any.
let picking = null;

const TITLES = { model: "Model", mode: "Mode", effort: "Effort", resume: "Resume a session" };

function render() {
  if (!picking) return;
  const { name, path, step, setting } = picking;
  const words = $("choose-find").value.trim();
  $("choose-title").textContent = path.length > 0 ? path[path.length - 1] : TITLES[name] || name;
  $("choose-back").hidden = path.length === 0;
  tell("choose-about", step?.about);
  const wanted = words.toLowerCase().split(/\s+/).filter(Boolean);
  const all = step?.choices || [];
  const shown = all.filter((choice) => {
    const text = `${choice.label} ${choice.doc || ""}`.toLowerCase();
    return wanted.every((word) => text.includes(word));
  });
  const rows = shown.map((choice) => ({
    name: choice.label,
    when: choice.now ? "now" : choice.more ? "›" : choice.when || "",
    where: setting === choice.value ? (name === "resume" ? "Opening…" : "Switching…") : choice.doc,
    busy: setting === choice.value,
    now: choice.now,
    run: () => (choice.more ? go([...path, choice.value]) : choose(choice.value)),
  }));
  if (step?.typed && words && !all.some((choice) => choice.value === words)) {
    const busy = setting === words;
    rows.push({ name: `Use ${words}`, when: "", where: busy ? "Switching…" : "as typed", busy, run: () => choose(words) });
  }
  tapRows($("choose-list"), rows, setting !== null);
  tell("choose-none", rows.length > 0 ? null : !step ? "Asking…" : step.why || "Nothing called that.");
}

// Asks the hub for `type` with `path`; false, saying so, when it can't.
function ask(type, path) {
  const sent = send({ type, agent: picking.agent, name: picking.name, path });
  if (!sent) fail("Not connected. Try again once it is.");
  return sent;
}

// Shows the choices after those in `path`.
function go(path) {
  picking = { ...picking, path, step: null, setting: null };
  $("choose-find").value = "";
  tell("choose-note", null);
  render();
  ask("choices", path);
}

function choose(value) {
  tell("choose-note", null);
  if (!ask("choose", [...picking.path, value])) return;
  picking.setting = value;
  render();
}

function fail(why) {
  picking.setting = null;
  picking.step ||= { choices: [], why: "Nothing to pick from." };
  tell("choose-note", why);
  render();
}

/** Picks what the slash command `name` of `agent` takes. */
export function show(agent, name) {
  picking = { agent, name };
  $("choose").showModal();
  go([]);
}

export function close() {
  $("choose").close();
}

/** Handles what the hub says about picking; false for anything else. */
export function heard(message) {
  if (message.type === "choices") {
    // One gone back from may still answer.
    if (picking?.agent !== message.agent || picking.name !== message.name || picking.path.join("\n") !== message.path.join("\n")) return true;
    if (!message.step) {
      fail(message.why);
      return true;
    }
    picking.step = message.step;
    render();
  } else if (message.of === "choices" || message.of === "choose") {
    // Its answer doesn't matter once you've gone back.
    if (picking?.agent !== message.agent || (message.of === "choose" && picking.setting === null)) return true;
    if (message.type === "done") {
      const label = picking.step.choices.find((choice) => choice.value === picking.setting)?.doc;
      close();
      if (message.opens) opened(message.opens, label);
    } else fail(message.message);
  } else return false;
  return true;
}

/**
 * Asks with `sender`; `open(key, label)` shows the agent a pick goes on in,
 * when that's another.
 */
export function setup(sender, open) {
  send = sender;
  opened = open;
  $("choose-cancel").addEventListener("click", close);
  $("choose-back").addEventListener("click", () => go(picking.path.slice(0, -1)));
  $("choose").addEventListener("close", () => {
    // It comes a moment later, when it may be open again.
    if (!$("choose").open) picking = null;
  });
  $("choose-find").addEventListener("input", render);
  $("choose-find").addEventListener("keydown", (event) => {
    // Enter takes the first, as in Greed's pickers.
    if (event.key === "Enter") $("choose-list").querySelector("button")?.click();
  });
}
