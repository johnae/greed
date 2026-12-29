// The theme you pick from the status line, on the front page and in the docs.
// It's loaded in the head, so a page is in your theme from the start.

const KEY = "greed-theme";
const root = document.documentElement;

/** The theme you picked, or null to go by the system. */
function saved() {
  try {
    // One picked in the docs before they had Greed's own.
    const old = localStorage.getItem("mdbook-theme");
    if (old) {
      localStorage.removeItem("mdbook-theme");
      localStorage.setItem(KEY, /light|rust/.test(old) ? "greed-light" : "greed");
    }
    return localStorage.getItem(KEY);
  } catch {
    return null;
  }
}

/** Shows the page in theme `name`, or the system's light or dark. */
function show(name) {
  if (name) root.dataset.theme = name;
  else delete root.dataset.theme;
  if (document.body) follow();
}

/** What isn't CSS goes along: the browser's own bar, and the light or dark icon. */
function follow() {
  const style = getComputedStyle(root);
  for (const meta of document.querySelectorAll('meta[name="theme-color"]')) {
    meta.content = style.getPropertyValue("--g-bg").trim();
  }
  for (const source of document.querySelectorAll(".brand source")) {
    source.media = style.colorScheme === "dark" ? "all" : "not all";
  }
}

show(saved());

/** Says in the status line's first pill what's open: themes or the docs' search. */
function mode() {
  const pill = document.querySelector(".status .mode");
  const open = (document.querySelector(".themes:not([hidden])") && "theme")
    || (document.querySelector(".search:not(.hidden)") && "find");
  pill.textContent = open || "NOR";
  pill.classList.toggle("open", Boolean(open));
}

function themes() {
  const line = document.querySelector(".status");
  const button = document.createElement("button");
  button.type = "button";
  button.className = "pick";
  button.textContent = "theme";
  button.setAttribute("aria-expanded", "false");
  line.querySelector(".home").before(button);

  const list = document.createElement("div");
  list.className = "rise themes";
  list.setAttribute("role", "group");
  list.setAttribute("aria-label", "Theme");
  list.hidden = true;
  // themes.css has their names beside their colours.
  const names = getComputedStyle(root).getPropertyValue("--g-themes").replaceAll('"', "").trim().split(" ");
  // One you picked that's gone since: the system decides again.
  if (root.dataset.theme && !names.includes(root.dataset.theme)) show("");
  for (const name of ["", ...names]) {
    const row = document.createElement("button");
    row.type = "button";
    row.value = name;
    row.textContent = name || "as your system";
    if (name) {
      const colors = document.createElement("span");
      colors.className = "swatch";
      colors.dataset.theme = name;
      colors.append(...["bg", "accent", "string", "function"].map((color) => {
        const part = document.createElement("i");
        part.className = color;
        return part;
      }));
      row.append(colors);
    }
    list.append(row);
  }
  line.before(list);

  const mark = () => {
    for (const row of list.children) row.setAttribute("aria-pressed", String(row.value === (root.dataset.theme ?? "")));
  };
  const toggle = (open) => {
    if (open === !list.hidden) return;
    list.hidden = !open;
    button.setAttribute("aria-expanded", String(open));
    mode();
    if (open) {
      mark();
      // The list comes before the line, so tabbing on wouldn't reach it.
      list.querySelector('[aria-pressed="true"]')?.focus();
    }
  };
  button.addEventListener("click", () => toggle(list.hidden));
  // It stays open, so you can try a few.
  list.addEventListener("click", (event) => {
    const row = event.target.closest("button");
    if (!row) return;
    show(row.value);
    mark();
    try {
      if (row.value) localStorage.setItem(KEY, row.value);
      else localStorage.removeItem(KEY);
    } catch {
      // It's for this page only, then.
    }
  });
  // A click or the focus going elsewhere closes it, but not the click by which
  // the docs close their search as this opens.
  const away = ({ target, isTrusted }) => {
    if (isTrusted && !list.contains(target) && !button.contains(target)) toggle(false);
  };
  document.addEventListener("click", away);
  document.addEventListener("focusin", away);
  document.addEventListener("keydown", (event) => {
    if (event.key !== "Escape" || list.hidden) return;
    if (list.contains(document.activeElement)) button.focus();
    toggle(false);
  });
}

// After the docs' own scripts, which set the bar's colour too.
addEventListener("load", follow);
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => requestAnimationFrame(follow));
document.addEventListener("DOMContentLoaded", () => {
  follow();
  themes();
});
// A page the browser kept while you picked a theme on another.
addEventListener("pageshow", (event) => {
  if (event.persisted) show(saved());
});
