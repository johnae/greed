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
