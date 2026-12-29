// The book's title in the top bar goes back to greed.rs's front page.
for (const title of document.querySelectorAll(".menu-title")) {
  const link = document.createElement("a");
  link.href = "/";
  link.textContent = title.textContent;
  link.className = "home";
  title.replaceChildren(link);
}

// The status line isn't part of what moves aside for the sidebar on a phone.
document.body.append(document.querySelector(".status"));

// It says you're in the docs, or on their page about writing plugins.
const here = location.pathname.startsWith("/docs/plugins") ? "/docs/plugins.html" : "/docs/using.html";
document.querySelector(`.status a[href="${here}"]`).setAttribute("aria-current", "true");

// One of mdBook's own themes, picked before the site had Greed's.
const { classList } = document.documentElement;
for (const [old, now] of [["rust", "light"], ["coal", "navy"], ["ayu", "navy"]]) {
  if (classList.contains(old)) classList.replace(old, now);
}

/** An element with a class, holding `children`. */
function el(tag, className, ...children) {
  const made = document.createElement(tag);
  made.className = className;
  made.append(...children);
  return made;
}

// The pages before and after, by name.
for (const link of document.querySelectorAll(".mobile-nav-chapters")) {
  const page = [...document.querySelectorAll(".chapter a")].find(({ href }) => href === link.href);
  if (!page) continue;
  const next = link.classList.contains("next");
  link.textContent = next ? `${page.textContent} ›` : `‹ ${page.textContent}`;
  link.title = next ? "The next page" : "The page before";
  link.removeAttribute("aria-label");
}

/**
 * The commands in a block of shell and the note after each, or nothing when
 * there's more to it: output, a comment of its own, one command over lines.
 */
function commands(text) {
  const lines = text.trimEnd().split("\n");
  const prompts = lines.filter((line) => line.startsWith("$ ")).length;
  if (prompts > 0 && prompts < lines.length) return;
  if (lines.some((line) => /^(\s|#|$)|\\$/.test(line))) return;
  return lines.map((line) => {
    const [, command, note] = line.replace(/^\$ /, "").match(/^(.*?)(?:\s+# (.*))?$/);
    return { command, note };
  });
}

for (const code of document.querySelectorAll("main pre > code")) {
  const language = code.className.match(/language-(\w+)/)?.[1];
  const typed = /^(sh|bash|console)$/.test(language) && commands(code.textContent);
  if (typed) {
    // The block itself stays, unseen, for the button that copies it.
    code.textContent = code.textContent.replace(/^\$ /gm, "");
    code.parentElement.classList.add("commands");
    for (const { command, note } of typed) {
      code.parentElement.append(el("div", "command", el("code", "", command), ...(note ? [el("span", "", note)] : [])));
    }
    continue;
  }
  // mdBook's highlighter knows Luau's parent.
  if (language === "luau") code.innerHTML = hljs.highlight("lua", code.textContent).value;
  const count = code.textContent.trimEnd().split("\n").length;
  if (language && language !== "text" && count > 1) {
    const lines = el("span", "lines", Array.from({ length: count }, (_, i) => i + 1).join("\n"));
    lines.setAttribute("aria-hidden", "true");
    code.before(lines);
  }
}

// The page's headings, on its right: the ones deeper down show for the part
// you're reading.
const headings = [...document.querySelectorAll("main :is(h2, h3)[id]")];
if (headings.length > 1) {
  const list = el("ol", "");
  const nav = el("nav", "headings", list);
  nav.setAttribute("aria-label", "On this page");
  let part = list;
  const entries = headings.map((heading) => {
    const link = el("a", "", heading.textContent);
    link.href = `#${heading.id}`;
    const item = el("li", "", link);
    if (heading.tagName === "H2") {
      part = el("ol", "");
      part.hidden = true;
      item.append(part);
      list.append(item);
    } else {
      part.append(item);
    }
    return { heading, link, part };
  });
  document.querySelector(".page").append(nav);

  let current;
  const follow = () => {
    // The last heading above where you read, found by halving: the API's
    // page has a thousand of them.
    let low = 0;
    let high = entries.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (entries[middle].heading.getBoundingClientRect().top < 120) low = middle + 1;
      else high = middle;
    }
    let entry = entries[Math.max(low - 1, 0)];
    // The last ones can't come up that far: there it's the one you went to,
    // or the last.
    if (innerHeight + scrollY >= document.documentElement.scrollHeight - 2) {
      const last = entries.slice(low);
      entry = last.find(({ link }) => link.hash === location.hash) ?? last.at(-1) ?? entry;
    }
    if (entry === current) return;
    current?.link.removeAttribute("aria-current");
    if (current && current.part !== list) current.part.hidden = true;
    current = entry;
    entry.link.setAttribute("aria-current", "true");
    entry.part.hidden = false;
    const { top, bottom } = entry.link.getBoundingClientRect();
    const box = nav.getBoundingClientRect();
    if (top < box.top + 64 || bottom > box.bottom - 20) nav.scrollTop += top - box.top - box.height / 3;
  };
  let waiting = false;
  addEventListener("scroll", () => {
    if (waiting) return;
    waiting = true;
    requestAnimationFrame(() => {
      waiting = false;
      follow();
    });
  }, { passive: true });
  addEventListener("hashchange", follow);
  follow();
}
