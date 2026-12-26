// The open todos in your notes, as the hub sees them. A change names the
// todo by its note, line and text, so the hub doesn't touch a line that
// changed since.

import { $, button, el, tell } from "./dom.js";

// How the page sends to the hub, set by `setup`.
let send = null;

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
  return send({ type: "todo-change", note: todo.note, line: todo.line, text: todo.text, ...change });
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
  if (todo.note !== "inbox") meta.append(el("span", null, todo.note));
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

export function renderTodos(message) {
  $("todo-list").replaceChildren(...message.todos.map(todoItem));
  $("no-todos").hidden = message.todos.length > 0;
  $("todo-text").placeholder = message.inbox === "inbox" ? "Add a todo" : `Add a todo to ${message.inbox}`;
  const today = isoDay(new Date());
  const due = message.todos.filter((todo) => todo.due && todo.due <= today).length;
  $("todo-count").textContent = due > 0 ? String(due) : "";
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
    send({ type: "todo-add", text, due: $("todo-due").value, remind: $("todo-remind").value });
  });
}
