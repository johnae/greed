// Questions that wait for you, to answer in the list: a form for those an
// agent asks on a page, buttons for one that only its choices answer.

import { button, el, settled, visible } from "./dom.js";

let send = null;

// What you picked or wrote for each, by the questions' key and then the
// question's id, kept while the list is drawn again.
const drafts = new Map();

function mark(option, picked) {
  option.classList.toggle("picked", picked);
  option.setAttribute("aria-pressed", picked ? "true" : "false");
}

// When each question was first shown, by its key.
const shown = new Map();
// Those an answer was sent to.
const sent = new Set();

function choicesOf(asked, who) {
  const item = el("li", "ask");
  item.append(el("p", "question", visible(asked.title)), el("p", "where", who));
  if (asked.why) item.append(el("p", "asked why", visible(asked.why)));
  if (asked.warning) item.append(el("p", "warning", visible(asked.warning)));
  // As it's written: Markdown would show a link without where it goes.
  if (asked.shows) item.append(el("pre", "whole", visible(asked.shows)));
  const row = el("div", "options asked");
  const disable = () => {
    for (const one of row.children) one.disabled = true;
  };
  const [question] = asked.questions;
  for (const choice of question.choices) {
    const main = choice === question.choices[0] && choice !== asked.refuses;
    const answer = button(main ? "option allow" : "option", choice, () => {
      if (!send({ type: "reply", ask: asked.key, answers: { [question.id]: choice } })) return;
      sent.add(asked.key);
      disable();
    });
    answer.dataset.key = `${asked.key}|${choice}`;
    row.append(answer);
  }
  if (sent.has(asked.key)) disable();
  else settled(shown, asked.key, [...row.children]);
  item.append(row);
  return item;
}

export function askForm(asked, who) {
  if (asked.pick) return choicesOf(asked, who);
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
      option.dataset.key = `${asked.key}|${q.id}|${choice}`;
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
  submit.dataset.key = asked.key;
  item.append(submit);
  return item;
}

/** The answers to `key` arrived. */
export function answered(key) {
  drafts.delete(key);
  shown.delete(key);
}

/** They didn't: the answers can be sent again. */
export function sendAgain() {
  sent.clear();
  for (const node of document.querySelectorAll(".ask .options.asked button")) node.disabled = false;
  for (const node of document.querySelectorAll(".ask > button.allow")) {
    node.disabled = false;
    node.textContent = "Send answers";
  }
}

export function setup(sender) {
  send = sender;
}
