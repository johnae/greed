// What an agent writes, as elements: the Markdown they use, nothing more.
// Everything goes in as text, so nothing an agent says becomes markup.

import { visible } from "./dom.js";

const INLINE = /(`+)(.+?)\1|\*\*(.+?)\*\*|(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])|(?<!\w)_(?!\s)(.+?)(?<!\s)_(?!\w)|(!?)\[([^\]]*)\]\(([^)\s]+)\)|(https?:\/\/[^\s<>)\]]*[^\s<>)\].,;:!?'"])/g;

function made(tag, ...inside) {
  const node = document.createElement(tag);
  node.append(...inside);
  return node;
}

// The kinds of things a link can be to, which open in Greed (things.js).
const THING = /^(chat-message|chat-room|mail|report|job):\S/;

/**
 * A link to `address` on the web, opened beside the page, or to something of
 * yours, opened in it; anything else shows as code.
 */
export function link(label, address) {
  if (THING.test(address)) {
    const node = made("a", label);
    node.dataset.thing = address;
    node.setAttribute("role", "link");
    node.tabIndex = 0;
    return node;
  }
  if (!/^https?:\/\//i.test(address)) return made("code", label);
  const node = made("a", label);
  node.href = address;
  node.target = "_blank";
  node.rel = "noopener noreferrer";
  return node;
}

/**
 * What stands for an image or a video of the project: what it says it shows,
 * until whoever can fetch the file (docs.js) puts it there.
 */
function embed(label, path) {
  const node = made("span", label || path);
  node.className = "embed";
  node.dataset.path = path;
  return node;
}

function inline(text) {
  const out = document.createDocumentFragment();
  let from = 0;
  for (const m of text.matchAll(INLINE)) {
    out.append(text.slice(from, m.index));
    from = m.index + m[0].length;
    if (m[1]) out.append(made("code", m[2]));
    else if (m[3]) out.append(made("strong", inline(m[3])));
    else if (m[4] ?? m[5]) out.append(made("em", inline(m[4] ?? m[5])));
    else if (m[8]) out.append(m[6] && !/^[a-z][a-z+.-]*:/i.test(m[8]) ? embed(m[7], m[8]) : link(m[7] || m[8], m[8]));
    else out.append(link(m[9], m[9]));
  }
  out.append(text.slice(from));
  return out;
}

/** `text` as a block of code, with a button that copies it. */
function code(text) {
  const pre = made("pre", visible(text));
  pre.className = "code";
  const around = made("div", pre);
  around.className = "code-block";
  // Browsers have a clipboard only on https and localhost.
  if (navigator.clipboard) {
    const copy = made("button", "Copy");
    copy.type = "button";
    copy.className = "copy";
    copy.onclick = async () => {
      copy.textContent = await navigator.clipboard.writeText(text).then(() => "Copied", () => "Couldn't copy");
      setTimeout(() => { copy.textContent = "Copy"; }, 1500);
    };
    around.append(copy);
  }
  return around;
}

const ITEM = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/;
const RULE = /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/;

/** The items from line `at` on as a list, and the line after them. */
function list(lines, at) {
  const [, indent, mark] = lines[at].match(ITEM);
  const numbered = /\d/.test(mark);
  const node = document.createElement(numbered ? "ol" : "ul");
  if (numbered) node.start = parseInt(mark, 10);
  let item = null;
  while (at < lines.length) {
    const m = lines[at].match(ITEM);
    if (m && m[1].length > indent.length && item) {
      const [inner, next] = list(lines, at);
      item.append(inner);
      at = next;
    } else if (m && m[1].length === indent.length) {
      const box = m[3].match(/^\[([ xX])\]\s+(.*)$/);
      item = made("li", box ? `${box[1] === " " ? "☐" : "☑"} ` : "", inline(box ? box[2] : m[3]));
      if (box) item.className = "task";
      node.append(item);
      at += 1;
    } else if (!m && item && /^\s+\S/.test(lines[at])) {
      item.append(" ", inline(lines[at].trim()));
      at += 1;
    } else {
      break;
    }
  }
  return [node, at];
}

const cells = (line) => line.trim().replace(/^\||\|$/g, "").split(/(?<!\\)\|/).map((cell) => cell.trim().replaceAll("\\|", "|"));

function table(lines, at) {
  const row = (tag, line) => made("tr", ...cells(line).map((cell) => made(tag, inline(cell))));
  const head = made("thead", row("th", lines[at]));
  const body = made("tbody");
  at += 2;
  while (at < lines.length && lines[at].includes("|")) body.append(row("td", lines[at++]));
  const around = made("div", made("table", head, body));
  around.className = "table";
  return [around, at];
}

// How deep quotes nest; further in, they show as they're written.
const DEEPEST = 50;

/** `text` as elements. `depth` is how many quotes it's in. */
export function markdown(text, depth = 0) {
  const out = document.createDocumentFragment();
  const lines = String(text ?? "").split("\n");
  let paragraph = [];
  const flush = () => {
    if (paragraph.length) out.append(made("p", inline(paragraph.join("\n"))));
    paragraph = [];
  };
  let at = 0;
  while (at < lines.length) {
    const line = lines[at];
    const fence = line.match(/^\s*(```+|~~~+)/);
    const heading = line.match(/^(#{1,6})\s+(.*)$/);
    if (fence) {
      flush();
      const inside = [];
      for (at += 1; at < lines.length && !lines[at].trim().startsWith(fence[1]); at++) inside.push(lines[at]);
      at += 1;
      out.append(code(inside.join("\n")));
    } else if (heading) {
      flush();
      out.append(made(`h${Math.min(heading[1].length + 2, 6)}`, inline(heading[2])));
      at += 1;
    } else if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) {
      flush();
      out.append(document.createElement("hr"));
      at += 1;
    } else if (ITEM.test(line)) {
      flush();
      const [node, next] = list(lines, at);
      out.append(node);
      at = next;
    } else if (line.includes("|") && RULE.test(lines[at + 1] ?? "")) {
      flush();
      const [node, next] = table(lines, at);
      out.append(node);
      at = next;
    } else if (depth < DEEPEST && /^\s*>/.test(line)) {
      flush();
      const quoted = [];
      while (at < lines.length && /^\s*>/.test(lines[at])) quoted.push(lines[at++].replace(/^\s*>\s?/, ""));
      out.append(made("blockquote", markdown(quoted.join("\n"), depth + 1)));
    } else {
      if (line.trim() === "") flush();
      else paragraph.push(line);
      at += 1;
    }
  }
  flush();
  return out;
}
