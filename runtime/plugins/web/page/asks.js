// Questions asked on a page, as forms to answer in the list.

import { button, el } from "./dom.js";

let send = null;

// What you picked or wrote for each, by the questions' key and then the
// question's id, kept while the list is drawn again.
const drafts = new Map();

function mark(option, picked) {
  option.classList.toggle("picked", picked);
  option.setAttribute("aria-pressed", picked ? "true" : "false");
}

export function askForm(asked, who) {
  const draft = drafts.get(asked.key) || {};
  drafts.set(asked.key, draft);
  const item = el("li", "ask");
  item.append(el("p", "question", asked.title), el("p", "where", who));
  for (const q of asked.questions) {
    const block = el("div", "asked");
    if (q.question !== asked.title || asked.questions.length > 1) block.append(el("p", "asked-text", q.question));
    const row = el("div", "options");
    for (const choice of q.choices) {
      const option = button("option", choice, () => {
        draft[q.id] = choice;
        for (const other of row.children) mark(other, other === option);
        own.value = "";
      });
      mark(option, draft[q.id] === choice);
      row.append(option);
    }
    const own = el("input", "field own-words");
    own.type = "text";
    own.placeholder = q.choices.length ? "Or in your own words" : "Your answer";
    own.setAttribute("aria-label", `Answer: ${q.question}`);
    if (draft[q.id] && !q.choices.includes(draft[q.id])) own.value = draft[q.id];
    own.addEventListener("input", () => {
      draft[q.id] = own.value;
      for (const option of row.children) mark(option, false);
    });
    if (q.choices.length) block.append(row);
    block.append(own);
    item.append(block);
  }
  const submit = button("option allow", "Send answers", () => {
    const answers = {};
    for (const q of asked.questions) {
      if (!draft[q.id] || !String(draft[q.id]).trim()) {
        submit.textContent = "Answer every question first";
        setTimeout(() => (submit.textContent = "Send answers"), 3000);
        return;
      }
      answers[q.id] = String(draft[q.id]).trim();
    }
    if (send({ type: "reply", ask: asked.key, answers })) {
      submit.disabled = true;
      submit.textContent = "Sending…";
    }
  });
  item.append(submit);
  return item;
}

/** The answers to `key` arrived. */
export function answered(key) {
  drafts.delete(key);
}

/** They didn't: the answers can be sent again. */
export function sendAgain() {
  for (const node of document.querySelectorAll(".ask button.allow")) {
    node.disabled = false;
    node.textContent = "Send answers";
  }
}

export function setup(sender) {
  send = sender;
}
