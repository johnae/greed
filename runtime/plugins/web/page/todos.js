// The open todos in your notes, each machine's as its hub sees them. A change
// names the todo by its note, line and text, so the hub doesn't touch a line
// that changed since.

import { $, button, el, keep, kept, tell } from "./dom.js";
import { list } from "./hubs.js";

// How the page sends to a hub, set by `setup`.
let send = null;
// What each hub said last, by its id.
const said = new Map();
// What the list shows, to draw it only when that changes.
let drawn = null;

function isoDay(date) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

function dueWords(due) {
  const today = new Date();
  const tomorrow = new Date(today.getFullYear(), today.getMonth(), today.getDate() + 1);
  if (due < isoDay(today)) return { kind: "overdue", text: `overdue, ${due}` };
  if (due === isoDay(today)) return { kind: "today", text: "due today" };
  if (due === isoDay(tomorrow)) return { kind: "soon", text: "due tomorrow" };
  return { kind: "", text: `due ${due}` };
}

function changeTodo(todo, change) {
  return send({ type: "todo-change", hub: todo.hub, note: todo.note, line: todo.line, text: todo.text, ...change });
}

function todoItem(todo) {
  const item = el("li", "todo");
  const tick = button("tick", undefined, () => {
    if (changeTodo(todo, { done: true })) {
      tick.disabled = true;
      item.classList.add("ticked");
    }
  });
  tick.setAttribute("aria-label", `Done: ${todo.plain}`);
  const body = el("div", "todo-body");
  body.append(el("p", "todo-text", todo.plain));
  const meta = el("div", "todo-meta");
  if (todo.due) {
    const words = dueWords(todo.due);
    meta.append(el("span", words.kind, words.text));
  }
  for (const when of todo.reminds) meta.append(el("span", null, `reminds ${when}`));
  if (todo.where) meta.append(el("span", null, todo.where));
  const remind = button("remind-add", "Remind…", () => {
    const input = el("input", "field when");
    input.type = "datetime-local";
    input.setAttribute("aria-label", `Remind about ${todo.plain} at`);
    const set = button("button", "Set", () => {
      if (input.value && changeTodo(todo, { remind: input.value })) set.disabled = true;
    });
    remind.replaceWith(input, set);
    input.focus();
  });
  meta.append(remind);
  body.append(meta);
  item.append(tick, body);
  return item;
}

/** A hub said which todos it has. */
export function renderTodos(message) {
  said.set(message.hub, message);
  // Again even if they're the same: one that wasn't ticked after all comes back.
  drawn = null;
  draw();
}

// The hub a new todo goes to: the one picked last, if it's there.
const addsTo = (hubs) => hubs.find((hub) => hub.id === kept("greed.todos-on")) ?? hubs[0];

/** Draws the todos of the machines that can be reached. */
export function draw() {
  const several = list().length > 1;
  const hubs = list().filter((hub) => said.has(hub.id) && !hub.away);
  const now = JSON.stringify([several, kept("greed.todos-on"), hubs.map((hub) => [hub.id, hub.name, said.get(hub.id)])]);
  // Not while you set a reminder in it.
  const focused = document.activeElement;
  if (now === drawn || (focused.tagName === "INPUT" && $("todo-list").contains(focused))) return;
  drawn = now;
  $("todo-list").replaceChildren(...hubs.map((hub) => {
    const block = el("section");
    const rows = el("ul", "rows");
    const { todos } = said.get(hub.id);
    rows.append(...todos.map((todo) => todoItem({ ...todo, hub: hub.id })));
    if (several && todos.length > 0) block.append(el("h2", null, hub.name));
    block.append(rows);
    return block;
  }));
  const on = addsTo(hubs);
  $("todo-on").hidden = hubs.length < 2;
  $("todo-on").replaceChildren(...hubs.map((hub) => new Option(hub.name, hub.id, false, hub === on)));
  const note = on && said.get(on.id).adds_to;
  $("todo-text").placeholder = note ? `Add a todo to ${note}` : "Add a todo";
  const all = hubs.flatMap((hub) => said.get(hub.id).todos);
  $("no-todos").hidden = hubs.length === 0 || all.length > 0;
  const today = isoDay(new Date());
  const due = all.filter((todo) => todo.due && todo.due <= today).length;
  $("todo-count").textContent = due > 0 ? String(due) : "";
}

/** The new one is in the notes. */
export function added() {
  $("todo-add").reset();
  drawn = null;
  draw();
}

/** Says why a write failed, or with null that one went well. */
export function todoProblem(text) {
  tell("todo-note", text);
}

export const isTodoWrite = (of) => of === "todo-add" || of === "todo-change";

export function setup(sender) {
  send = sender;
  $("todo-add").addEventListener("submit", (event) => {
    event.preventDefault();
    const text = $("todo-text").value.trim();
    if (!text) return;
    const sent = send({ type: "todo-add", hub: $("todo-on").value, text, due: $("todo-due").value, remind: $("todo-remind").value });
    if (!sent) todoProblem("Not connected. Try again once it is.");
  });
  $("todo-on").addEventListener("change", ({ target }) => {
    keep("greed.todos-on", target.value);
    draw();
  });
}
