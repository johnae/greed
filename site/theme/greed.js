// The status line isn't part of what moves aside for the sidebar on a phone.
document.body.append(document.querySelector(".status"));

// It says you're in the docs, or on their page about writing plugins.
const here = location.pathname.startsWith("/docs/plugins") ? "/docs/plugins.html" : "/docs/using.html";
document.querySelector(`.status a[href="${here}"]`).setAttribute("aria-current", "true");

// Code is in the theme's colours, not mdBook's light or dark ones.
for (const sheet of document.querySelectorAll('link[id$="-css"]')) sheet.remove();

/** An element with a class, holding `children`. */
function el(tag, className, ...children) {
  const made = document.createElement(tag);
  made.className = className;
  made.append(...children);
  return made;
}

// The sidebar's there or not by the window's width, whatever mdBook made of it.
document.getElementById("mdbook-sidebar").removeAttribute("aria-hidden");
const pages = [...document.querySelectorAll(".chapter a")];
for (const link of pages) link.removeAttribute("tabindex");

// Search is mdBook's own, moved to the status line. Before you type it lists
// the pages, which is how you get around on a phone.
const finder = document.getElementById("mdbook-search-wrapper");
const toggle = document.getElementById("mdbook-search-toggle");
if (finder && toggle) {
  toggle.className = "";
  toggle.replaceChildren(el("b", "", "/"), el("span", "", " search"));
  toggle.setAttribute("aria-label", "Search the docs");
  document.querySelector(".status .home").before(toggle);
  const input = document.getElementById("mdbook-searchbar");
  input.placeholder = "Search the docs";
  input.setAttribute("aria-label", "Search the docs");
  const file = ({ href }) => new URL(href).pathname.replace(/^.*?\/docs\//, "").replace(/^index\.html$/, "README.html").replace(/\.html$/, ".md");
  const list = el("ul", "pages", ...pages.map((page) => {
    const link = el("a", "", page.textContent, el("span", "", file(page)));
    link.href = page.href;
    if (page.classList.contains("active")) link.setAttribute("aria-current", "page");
    return el("li", "", link);
  }));
  const all = el("a", "", "Everything on one page, to print");
  all.href = document.querySelector('.right-buttons a').href;
  list.append(el("li", "", all));
  finder.classList.add("rise", "search");
  finder.append(list);
  document.querySelector(".status").before(finder);

  const open = () => !finder.classList.contains("hidden");
  new MutationObserver(() => {
    mode();
    // Closed, it leaves the address too: mdBook would open it again as you
    // follow a link to a heading.
    const url = new URL(location.href);
    if (open() || !url.searchParams.has("search")) return;
    url.searchParams.delete("search");
    history.replaceState(null, "", url);
  }).observe(finder, { attributeFilter: ["class"] });
  mode();

  // mdBook goes to the top of the page as it opens search, which was there.
  // Now you stay where you are.
  let y = 0;
  for (const event of ["click", "keydown"]) {
    addEventListener(event, () => {
      y = scrollY;
    }, true);
    addEventListener(event, () => {
      if (open() && scrollY !== y) scrollTo(0, y);
    });
  }
  addEventListener("keydown", ({ key }) => {
    // mdBook marks the result you're on, but doesn't scroll to it.
    if (/^Arrow(Up|Down)$/.test(key)) finder.querySelector("li.focus")?.scrollIntoView({ block: "nearest" });
    if (key === "Escape" && finder.contains(document.activeElement)) toggle.focus();
  });
  document.addEventListener("click", ({ target }) => {
    if (open() && !finder.contains(target) && !toggle.contains(target)) toggle.click();
  });

  // A phone's keyboard covers part of the page: the list keeps to the rest.
  const room = () => finder.style.setProperty("--room", `${visualViewport.height}px`);
  visualViewport.addEventListener("resize", room);
  room();
}

// The pages before and after, by name.
for (const link of document.querySelectorAll(".mobile-nav-chapters")) {
  const page = pages.find(({ href }) => href === link.href);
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
