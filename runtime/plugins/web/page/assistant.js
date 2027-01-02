// Your assistants, one on each machine: what they found and would do about
// it, the jobs they do by themselves, and a box to ask one something. Each
// machine's answers for what's its own; they're only put together here.

import * as calls from "./calls.js";
import { $, ANSWER_PAUSE, ago, button, el, keep, kept, mark, onMachine, refill, settled, tell, visible } from "./dom.js";
import { list } from "./hubs.js";
import { markdown } from "./markdown.js";
import * as paper from "./paper.js";

let send = null;
let openAgent = null;
// Goes to the view the assistants are in.
let goThere = null;
// What each hub's assistant is called, by the hub's id; an older hub has none.
const names = new Map();
// What each has, as last drawn: `{ hub, name, machine, away, jobs, reports }`.
let assistants = [];
// What's on the sheet: `{ hub, kind, key, shown, line, looks, busy, problem,
// timer }`: what was fetched last, how the list had it then and how many times
// it was, whether something is being done about it, and why the last didn't go.
let reading = null;
// What you wrote in place of what a step says, `{ name: text }` by `editKey`.
const edits = new Map();
// The hub of the assistant picked last to ask.
let picked = kept("greed.ask-of");

/** Whether there's an assistant on a machine this page is paired with. */
export const there = () => list().some((hub) => names.has(hub.id));

/** Whether the session `name` on `machine` is its assistant's, shown here. */
export const isIts = (machine, name) => machine.here && name === "assistant.service" && names.has(machine.hub);

/** What the assistant of the machine with hub `id` is called. */
export const nameOf = (id) => names.get(id) ?? "Assistant";

// Has the assistant of `hub` do `what`; its answer, or an error with why not.
async function call(hub, what, params) {
  const { got, opens } = await calls.call({ type: "assistant", hub, what, params });
  return { ...got, opens };
}

/** Lets go of what's shown from a hub that's not in `hubs`. */
export function linked(hubs) {
  if (reading && !(hubs.some((hub) => hub.id === reading.hub) && names.has(reading.hub))) $("sheet-of-assistant").close();
}

/** Takes what the hub says it can as this device signs in. */
export function welcomed(hub, message) {
  if (typeof message.assistant === "string") names.set(hub, message.assistant);
  else names.delete(hub);
  if (reading?.hub === hub && !reading.busy) look();
}

// The lists ---------------------------------------------------------------

// The machine of hub `id`, when there are several to tell apart.
const machineOf = (id) => (assistants.length > 1 ? assistants.find((one) => one.hub === id)?.machine : null);
const things = (n) => (n === 1 ? "1 thing to do" : `${n} things to do`);

function row(key, glyph, name, when, says, where, run) {
  const item = el("li");
  const tap = button("row", undefined, run);
  tap.dataset.key = key;
  const body = el("span", "body");
  const top = el("span", "top");
  top.append(el("span", "name", visible(name)), el("span", "when", when));
  body.append(top);
  if (says) body.append(el("span", "says", visible(says)));
  if (where) body.append(el("span", "where", visible(where)));
  tap.append(glyph, body);
  item.append(tap);
  return item;
}

function reportRow({ hub }, report) {
  const item = row(
    `${hub}|report|${report.id}`,
    report.done ? mark("completed", "put away") : mark("waiting"),
    report.title,
    ago(report.at),
    !report.done && report.open > 0 ? things(report.open) : "",
    onMachine(report.job, machineOf(hub)),
    () => read(hub, "report", report.id),
  );
  if (!report.done) item.firstChild.classList.add("waiting");
  return item;
}

// When something was, in words that stand by themselves.
const since = (at) => (ago(at) === "now" ? "just now" : `${ago(at)} ago`);
const clockDay = (at) => new Date(at * 1000).toLocaleString([], { weekday: "short", hour: "2-digit", minute: "2-digit" });

// How a job is doing: its mark and a word or two.
function doing(job) {
  if (job.problem) return ["failed", "can't run"];
  if (job.failing) return ["failed", "keeps failing"];
  if (job.state === "running") return ["working", "at work"];
  if (job.state === "changed") return ["waiting", "changed: waits for your yes"];
  if (job.state === "on") return ["on", job.looked ? `looked ${since(job.looked)}` : job.next ? `next ${clockDay(job.next)}` : "on"];
  return ["pending", { new: "not started", paused: "paused", over: "over" }[job.state] ?? "stopped"];
}

function jobRow({ hub }, job) {
  const [glyph, words] = doing(job);
  const machine = machineOf(hub);
  return row(
    `${hub}|job|${job.name}`,
    mark(glyph, null),
    job.name,
    words,
    job.problem ?? job.last,
    job.when ? onMachine(job.when, machine) : machine,
    () => read(hub, "job", job.name),
  );
}

/** The reports that wait for you, newest first. */
const waiting = () => assistants.flatMap((one) => one.reports.filter((report) => !report.done).map((report) => [one, report]))
  .sort(([, a], [, b]) => b.at - a.at);

/** How many reports wait for you. */
export const count = () => waiting().length;

// Things to ask for, until there's a job: tapped, one goes in the box.
const TRIES = [
  "Every weekday at 8, tell me what came in that I have to answer",
  "Tell me when one of my agents or builds gets stuck",
  "Go through new mail and draft the replies it needs",
];

/**
 * Draws what the assistants on `machines` have, with `others` (the questions
 * and the agents that wait, as rows) before it, and their `talks`.
 */
export function draw(machines, others, talks) {
  const shown = there();
  $("assistant").hidden = !shown;
  $("assistant-tab").hidden = !shown;
  if (!shown) return;
  assistants = list().filter((hub) => names.has(hub.id)).map((hub) => {
    const said = hub.away ? null : machines.find((machine) => machine.hub === hub.id && machine.here)?.assistant;
    return { hub: hub.id, name: nameOf(hub.id), machine: hub.name, away: hub.away, jobs: said?.jobs ?? [], reports: said?.reports ?? [] };
  });
  const title = assistants.length === 1 ? assistants[0].name : "Assistant";
  $("assistant-title").textContent = title;

  const options = assistants.map((one) => [one.name === "Assistant" ? one.machine : `${one.name}, ${one.machine}`, one.hub]);
  const now = JSON.stringify(options);
  // Only when they changed: it may be open.
  if ($("ask-of").dataset.now !== now) {
    $("ask-of").dataset.now = now;
    $("ask-of").replaceChildren(...options.map(([label, hub]) => new Option(label, hub)));
  }
  $("ask-of").hidden = assistants.length < 2;
  $("ask-of").value = askedOf().hub;

  refill($("needs"), [...others, ...waiting().map(([one, report]) => reportRow(one, report))]);
  const gone = assistants.filter((one) => one.away).map((one) => one.machine);
  $("no-needs").textContent = gone.length > 0 ? `Out of reach now: ${gone.join(", ")}.` : "Nothing waits for you.";
  $("no-needs").hidden = gone.length === 0 && $("needs").children.length > 0;

  const jobs = assistants.flatMap((one) => one.jobs.map((job) => jobRow(one, job)));
  refill($("job-list"), jobs);
  $("tries").hidden = jobs.length > 0 || gone.length === assistants.length;
  refill($("talk-list"), talks);
  $("talks").hidden = talks.length === 0;
  const away = assistants.flatMap((one) => one.reports.filter((report) => report.done).map((report) => reportRow(one, report)));
  refill($("away-list"), away);
  $("away").hidden = away.length === 0;

  // What's on the sheet changed there.
  if (reading && !reading.busy && lineOf(reading) !== reading.line) look();
}

// Asking ------------------------------------------------------------------

// The assistant a question goes to: the one picked last, out of reach or not,
// so it never goes to another than you meant.
const askedOf = () => assistants.find((one) => one.hub === picked) ?? assistants[0];

function pick(hub) {
  picked = hub;
  keep("greed.ask-of", hub);
}

function opens(hub, key) {
  const name = nameOf(hub);
  openAgent(key, { label: name, project: name, machine: machineOf(hub) });
}

async function ask() {
  const question = $("ask-text").value.trim();
  const one = askedOf();
  if (!question || !one || $("ask-send").disabled) return;
  $("ask-send").disabled = true;
  // Its session may have to start first, which takes some seconds.
  tell("ask-note", `Asking ${one.name}…`);
  try {
    const got = await call(one.hub, "ask", { question });
    // You may have gone on writing.
    if ($("ask-text").value.trim() === question) $("ask-text").value = "";
    tell("ask-note", null);
    opens(one.hub, got.opens);
  } catch (error) {
    tell("ask-note", error.message);
  } finally {
    $("ask-send").disabled = false;
    grow();
  }
}

function grow() {
  const box = $("ask-text");
  box.style.height = "auto";
  box.style.height = `${box.scrollHeight}px`;
}

// Puts `text` in the box for the assistant of `hub`, to go on writing.
function write(text, hub) {
  if (hub) pick(hub);
  $("sheet-of-assistant").close();
  goThere();
  if (hub) $("ask-of").value = hub;
  const box = $("ask-text");
  box.value = text;
  grow();
  box.focus();
  box.setSelectionRange(text.length, text.length);
}

// The sheet: a report or a job --------------------------------------------

function lineOf({ hub, kind, key }) {
  const one = assistants.find((other) => other.hub === hub);
  const line = kind === "report" ? one?.reports.find((report) => report.id === key) : one?.jobs.find((job) => job.name === key);
  return JSON.stringify(line ?? null);
}

/** What's on the sheet, to `read` again: `{ hub, kind, key }`, or null. */
export const at = () => reading && { hub: reading.hub, kind: reading.kind, key: reading.key };

/** Shows the report or job (`kind`) called `key` of the assistant of `hub`. */
export function read(hub, kind, key) {
  reading = { hub, kind, key };
  $("sheet-title").textContent = kind === "report" ? "Report" : "Job";
  $("sheet-body").replaceChildren();
  $("sheet-foot").replaceChildren();
  tell("sheet-note", "Opening…");
  paper.show("sheet-of-assistant");
  $("sheet-body").scrollTop = 0;
  $("sheet-title").focus();
  look();
}

const acts = () => [...$("sheet-of-assistant").querySelectorAll(".act, .rewrite")];

// Takes no more taps on what's shown until it's drawn again.
function hold() {
  // A button that stops working loses the focus, and esc with it.
  if (acts().includes(document.activeElement)) $("sheet-title").focus();
  for (const one of acts()) one.disabled = true;
  reading.shown = null;
}

// How often a report with a step that runs is looked at again: that it's
// done doesn't show in the list.
const RUNS_EVERY = 3000;

// Gets what's on the sheet, and shows it as it is now.
async function look() {
  const mine = reading;
  clearTimeout(mine.timer);
  mine.line = lineOf(mine);
  mine.looks = (mine.looks ?? 0) + 1;
  const nth = mine.looks;
  const late = () => reading !== mine || mine.busy || mine.looks !== nth;
  try {
    const got = await call(mine.hub, mine.kind, mine.kind === "report" ? { id: mine.key } : { name: mine.key });
    if (late()) return;
    tell("sheet-note", mine.problem);
    if (JSON.stringify(got) !== JSON.stringify(mine.shown)) {
      mine.shown = got;
      render();
    }
    if (got.plan?.some((step) => step.state === "running")) {
      mine.timer = setTimeout(() => {
        if (reading === mine && !mine.busy) look();
      }, RUNS_EVERY);
    }
  } catch (error) {
    if (late()) return;
    hold();
    tell("sheet-note", mine.problem ?? error.message);
  }
}

// Does `what` about what's on the sheet, then shows how it is now, or why
// it didn't go. `reading.busy` says at once whether it's being done.
async function act(what, params, after) {
  const mine = reading;
  if (!list().find((hub) => hub.id === mine.hub)?.live) {
    tell("sheet-note", "Not connected. Try again once it is.");
    return;
  }
  mine.busy = true;
  mine.problem = null;
  hold();
  tell("sheet-note", null);
  try {
    await call(mine.hub, what, params);
  } catch (error) {
    mine.problem = error.message;
  }
  mine.busy = false;
  if (reading !== mine) return;
  if (!mine.problem && after) after();
  else look();
}

function render() {
  const [body, foot] = [$("sheet-body"), $("sheet-foot")];
  const at = body.scrollTop;
  const focused = document.activeElement;
  const inside = focused !== body && (body.contains(focused) || foot.contains(focused));
  const writes = focused.dataset.field && { field: focused.dataset.field, from: focused.selectionStart, to: focused.selectionEnd };
  if (reading.kind === "report") showReport(reading.shown);
  else showJob(reading.shown);
  for (const box of body.querySelectorAll(".rewrite")) fit(box);
  body.scrollTop = at;
  // What's under your finger now may not be what you meant to tap.
  settled(new Map(), "", acts().filter((one) => one.matches(".act")));
  // You go on writing where you were.
  const box = writes && body.querySelector(`[data-field="${CSS.escape(writes.field)}"]`);
  if (box) {
    box.focus({ preventScroll: true });
    box.setSelectionRange(writes.from, writes.to);
  } else if (inside) $("sheet-title").focus();
}

const firstUp = (text) => text.charAt(0).toUpperCase() + text.slice(1);

// How long the first tap on such a button counts.
const SURE_FOR = 4000;

// A button for what can't be undone: the first tap only asks, and a double
// tap counts as one.
function twice(className, text, run) {
  let asks = 0;
  const node = button(className, text, () => {
    const since = Date.now() - asks;
    if (since < ANSWER_PAUSE) return;
    if (since < SURE_FOR) {
      run();
      return;
    }
    asks = Date.now();
    node.textContent = "Tap again to do it";
    setTimeout(() => (node.textContent = text), SURE_FOR);
  });
  return node;
}

// What your change of `step` is kept under: a report written again keeps it
// on a step that stayed the same.
const editKey = (report, step) => JSON.stringify([reading.hub, report.id, step.session, step.id, step.action,
  Object.entries(step.with ?? {}).sort()]);

// Your change of `step`, when it still waits for you.
const editOf = (report, step) => (!step.state || step.state === "failed" ? edits.get(editKey(report, step)) : undefined);

function fit(box) {
  box.style.height = "auto";
  box.style.height = `${box.scrollHeight}px`;
}

// What step `n` gives its action, to write over: `edit`, by name.
function rewriting(step, n, edit) {
  const names = Object.keys(edit).sort();
  const boxes = names.map((name) => {
    const box = el("textarea", "rewrite");
    box.value = edit[name];
    box.dataset.field = `${n}|${name}`;
    box.rows = 1;
    box.setAttribute("aria-label", `Change the ${name}`);
    box.addEventListener("input", () => {
      edit[name] = box.value;
      fit(box);
    });
    return names.length > 1 ? [el("p", "why", name), box] : [box];
  }).flat();
  const about = step.asked?.about;
  return about ? [el("pre", "whole", visible(about)), ...boxes] : boxes;
}

// Step `n` (from 1) of a report's plan: all it would do, and its buttons.
function stepItem(report, step, n) {
  const item = el("li", "step");
  const about = step.asked ?? {};
  const where = step.session ? ` in ${visible(step.session)}` : "";
  const does = el("p", "does", `${firstUp(visible(about.does ?? step.action))}${where}`);
  does.id = `step-${n}`;
  item.append(does);
  if (step.why) item.append(el("p", "why", visible(step.why)));
  if (about.warning) item.append(el("p", "warning", visible(about.warning)));
  // As it's written: Markdown would show a link without where it goes.
  if (about.says) item.append(el("pre", "whole command", visible(about.says)));
  const edit = editOf(report, step);
  if (edit) item.append(...rewriting(step, n, edit));
  else if (about.detail) item.append(el("pre", "whole", visible(about.detail)));
  const run = () => {
    act("run", { id: report.id, rev: report.rev, step: n, with: edit });
    if (reading.busy) tap.replaceWith(went({ state: "running" }));
  };
  let tap = null;
  if (step.state) item.append(went(step));
  if (!step.state || step.state === "failed") {
    const text = step.state ? "Try again" : "Do it";
    if (about.danger) {
      item.append(el("p", "warning", "This can't be undone."));
      tap = twice("option act", text, run);
    } else tap = button("option act", text, run);
    // Which of them it does, for who hears only the button.
    tap.setAttribute("aria-describedby", does.id);
    const row = el("div", "options");
    row.append(tap);
    // An older assistant would run it as it was, whatever you wrote.
    if (report.changes && Object.keys(step.with ?? {}).length > 0) {
      const change = button("quiet-button act", edit ? "As it was" : "Change it", () => {
        if (edit) edits.delete(editKey(report, step));
        else edits.set(editKey(report, step), { ...step.with });
        render();
        const box = $("sheet-body").querySelector(`[data-field^="${n}|"]`);
        box?.focus();
        box?.setSelectionRange(box.value.length, box.value.length);
      });
      change.setAttribute("aria-describedby", does.id);
      row.append(change);
    }
    item.append(row);
  }
  return item;
}

function went(step) {
  const line = el("p", `went ${step.state}`);
  const words = { done: "Done", running: "Doing it…", failed: `Didn't go: ${visible(step.why_not ?? "")}` };
  line.append(mark({ done: "completed", running: "working" }[step.state] ?? "failed", null), el("span", null, words[step.state] ?? step.state));
  return line;
}

function showReport(report) {
  const parts = [
    el("h2", "headline", visible(report.title)),
    el("p", "where", `${onMachine(visible(report.job), machineOf(reading.hub))}, ${since(report.changed)}`),
    markdown(visible(report.text)),
  ];
  const plan = report.plan ?? [];
  if (plan.length > 0) {
    const steps = el("ol", "to-do");
    steps.append(...plan.map((step, i) => stepItem(report, step, i + 1)));
    parts.push(el("h3", "about", "What it would do"), steps);
  }
  $("sheet-body").replaceChildren(...parts);

  const foot = [];
  const left = plan.flatMap((step, i) => (!step.state && !step.asked?.danger ? [i + 1] : []));
  // With your change in one, each is run by itself.
  if (left.length > 1 && !report.done && !plan.some((step) => editOf(report, step))) {
    const text = left.length === plan.length ? `Do all ${left.length}` : `Do ${left.join(", ")}`;
    const all = button("button act", text, () => {
      act("run", { id: report.id, rev: report.rev });
      if (reading.busy) all.textContent = "Doing them…";
    });
    foot.push(all);
  }
  if (!report.done) {
    const away = (useless) => act("done", { id: report.id, rev: report.rev, useless }, () => $("sheet-of-assistant").close());
    foot.push(button("option act", "Done with it", () => away(false)), button("quiet-button act", "Not useful", () => away(true)));
  }
  $("sheet-foot").replaceChildren(...foot);
}

// What can be done to a job in each state: the words and what it's called.
const CAN = {
  on: [["Look now", "run"], ["Pause", "pause"], ["Stop", "stop"]],
  running: [["Pause", "pause"], ["Stop", "stop"]],
  paused: [["Go on", "resume"], ["Stop", "stop"]],
  changed: [["Start as it is now", "start"], ["Stop", "stop"]],
};
const OFF = [["Start", "start"], ["Remove", "remove"]];

function showJob(job) {
  const { hub } = reading;
  const [glyph, words] = doing(job);
  const state = el("p", "where state-of");
  const how = [words, job.when].filter(Boolean).join(", ");
  state.append(mark(glyph, null), el("span", null, onMachine(visible(how), machineOf(hub))));
  const text = [el("h3", "about", "The job"), el("pre", "whole", visible(job.text))];
  const did = (job.log ?? []).slice(-12).reverse();
  const log = el("ul", "log");
  log.append(...did.map((entry) => {
    const line = el("li");
    line.append(el("span", "when", clockDay(entry.at)), el("span", null, visible(entry.text ? `${entry.what}: ${entry.text}` : entry.what)));
    return line;
  }));
  const parts = [el("h2", "headline", job.name), state];
  if (job.problem) parts.push(el("p", "problem", visible(job.problem)));
  const past = did.length > 0 ? [el("h3", "about", "What it did"), log] : [];
  if (job.notes?.length > 0) {
    const notes = el("ul");
    notes.append(...job.notes.map((note) => el("li", null, visible(note))));
    past.push(el("h3", "about", "Its notes"), notes);
  }
  // What you'd say yes to comes first.
  const asks = job.state === "new" || job.state === "changed";
  parts.push(...(asks ? [...text, ...past] : [...past, ...text]));
  $("sheet-body").replaceChildren(...parts);

  const run = (what) => act("job-do", { name: job.name, what, sign: job.sign }, what === "remove" ? () => $("sheet-of-assistant").close() : null);
  const foot = (CAN[job.state] ?? OFF).map(([label, what], i) => (
    what === "remove" ? twice("option act", label, () => run(what)) : button(`${i === 0 ? "button" : "option"} act`, label, () => run(what))
  ));
  foot.push(button("quiet-button", "Change it", () => write(`Change the job ${job.name}: `, hub)));
  if (job.opens) {
    foot.push(button("quiet-button", "Last run", () => {
      $("sheet-of-assistant").close();
      opens(hub, job.opens);
    }));
  }
  $("sheet-foot").replaceChildren(...foot);
}

/**
 * Asks with `sender`; `open(key, about)` opens a conversation, and `here()`
 * goes to the view the assistants are in.
 */
export function setup(sender, open, here) {
  send = sender;
  openAgent = open;
  goThere = here;
  $("ask-box").addEventListener("submit", (event) => {
    event.preventDefault();
    ask();
  });
  $("ask-text").addEventListener("input", grow);
  $("ask-text").addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.shiftKey || event.isComposing || !matchMedia("(pointer: fine)").matches) return;
    event.preventDefault();
    ask();
  });
  $("ask-of").addEventListener("change", ({ target }) => pick(target.value));
  $("try-list").append(...TRIES.map((text) => {
    const item = el("li");
    item.append(button("try", text, () => write(text)));
    return item;
  }));
  paper.setup("sheet-of-assistant", () => (reading = null));
  $("sheet-close").addEventListener("click", () => $("sheet-of-assistant").close());
}
