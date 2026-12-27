// Starting an agent: pick which, tap a project, and its chat opens. The
// projects are the sessions running and, from each machine as it answers,
// the ones a session could be started for. Typing a path (`~/` or `/`)
// goes through the folders of this machine instead, to start one anywhere
// in your home folder.

import { $, basename, button, el, keep, kept, onMachine, tell, tilde } from "./dom.js";

let send = null;
let opened = null;
// What each machine said: its agents and projects, by its name.
const known = new Map();
// The machines and their sessions, as last shown.
let machines = [];
// The project an agent is being started in, and the agent's title.
let starting = null;
// The folders of the folder last asked about, as the hub said them.
let folders = null;

// The path typed, split into the folder it's in and the start of a name;
// null when it isn't a path.
function typedPath() {
  const text = $("new-find").value.trim();
  if (!/^[~/]/.test(text)) return null;
  const cut = text === "~" ? 1 : text.lastIndexOf("/") + 1;
  return { folder: text.slice(0, cut) || "/", name: text.slice(cut) };
}

// Asks for the folders of the folder being typed in, unless they're here.
function askFolders(typed) {
  const machine = machines[0]?.name;
  if (!machine || folders?.asked === typed.folder) return;
  folders = { asked: typed.folder, waiting: true };
  send({ type: "folders", machine, path: typed.folder });
}

// The rows for a path: open the folder typed in, or go into one of its own.
function folderRows(typed, agent) {
  if (folders?.asked !== typed.folder || folders.waiting || folders.why) return [];
  const rows = [];
  if (typed.name === "") {
    const project = { key: folders.key, name: basename(folders.path), root: folders.path, machine: machines[0]?.name };
    rows.push({ name: `Open ${project.name || project.root}`, where: tilde(project.root), when: "starts a session", mine: starting?.key === project.key, run: () => start(project, agent) });
  }
  // Hidden ones once a dot is typed.
  const begins = typed.name.toLowerCase();
  for (const name of folders.folders) {
    if (!name.toLowerCase().startsWith(begins) || (name.startsWith(".") && !begins.startsWith("."))) continue;
    const path = `${typed.folder}${name}/`;
    rows.push({ name: `${name}/`, where: tilde(`${folders.path}/${name}`.replace("//", "/")), when: "go in", run: () => {
      $("new-find").value = path;
      render();
    } });
  }
  return rows;
}

// The titles of the agents there are on any machine, by name.
function agents() {
  const all = new Map();
  for (const said of known.values()) for (const agent of said.agents) all.set(agent.name, agent.title);
  return all;
}

// The agent picked last, else the first there is.
function picked() {
  const all = agents();
  const last = kept("greed.agent");
  return all.has(last) ? last : all.keys().next().value;
}

// Every project an agent can be started in, those with a session first.
function projects() {
  const list = [];
  const running = new Set();
  for (const machine of machines) {
    for (const session of machine.sessions) {
      if (!session.key || session.service) continue;
      if (session.root) running.add(`${machine.name}:${session.root}`);
      const name = session.root ? basename(session.root) : session.name;
      list.push({ key: session.key, name, root: session.root || "", machine: machine.name, running: true });
    }
  }
  for (const [machine, said] of known) {
    for (const { key, root } of said.projects) {
      if (!running.has(`${machine}:${root}`)) list.push({ key, name: basename(root), root, machine, running: false });
    }
  }
  return list;
}

// Whether there's more than one machine to tell apart.
const isSeveral = () => known.size > 1 || machines.length > 1;

function render() {
  if (!$("new").open) return;
  const agent = picked();
  $("new-agents").replaceChildren(...[...agents()].map(([name, title]) => {
    const row = el("label", "chip");
    const pick = el("input");
    pick.type = "radio";
    pick.name = "agent";
    pick.checked = name === agent;
    pick.disabled = starting !== null;
    pick.addEventListener("change", () => {
      keep("greed.agent", name);
      render();
    });
    row.append(pick, title);
    return row;
  }));
  const none = $("new-none");
  const typed = typedPath();
  if (typed) {
    askFolders(typed);
    const rows = folderRows(typed, agent);
    showRows(rows);
    none.hidden = rows.length > 0;
    none.textContent = folders?.why || (folders?.waiting ? "Looking…" : "No folder called that.");
    return;
  }
  const words = $("new-find").value.toLowerCase().split(/\s+/).filter(Boolean);
  const several = isSeveral();
  const shown = projects().filter((project) => {
    const said = known.get(project.machine);
    const text = `${project.root || project.name} ${project.machine}`.toLowerCase();
    return said?.agents.some((a) => a.name === agent) && words.every((word) => text.includes(word));
  });
  showRows(shown.map((project) => ({
    name: project.name,
    when: project.running ? "open" : "starts a session",
    where: onMachine(tilde(project.root), several ? project.machine : null),
    mine: starting?.key === project.key,
    run: () => start(project, agent),
  })));
  none.hidden = shown.length > 0;
  none.textContent = known.size === 0 ? "Asking your machines…" : words.length ? "No project called that." : "No projects to start one in.";
}

// Shows `rows` to tap, each `{ name, when, where, mine, run }`, `mine`
// being the one an agent is starting in.
function showRows(rows) {
  $("new-projects").replaceChildren(...rows.map((row) => {
    const item = el("li");
    const tap = button("project", undefined, row.run);
    tap.disabled = starting !== null;
    const body = el("span", "body");
    const top = el("span", "top");
    top.append(el("span", "name", row.name), el("span", "when", row.when));
    body.append(top, el("span", row.mine ? "where wave" : "where", row.mine ? "Starting…" : row.where));
    tap.append(body);
    item.append(tap);
    return item;
  }));
}

function start(project, agent) {
  if (!send({ type: "new", place: project.key, agent, own: $("new-own").checked })) {
    problem("Not connected. Try again once it is.");
    return;
  }
  problem(null);
  starting = { ...project, title: agents().get(agent) };
  render();
}

function problem(text) {
  tell("new-note", text);
}

function show() {
  starting = null;
  folders = null;
  problem(null);
  $("new-find").value = "";
  $("new-own").checked = false;
  $("new").showModal();
  render();
  send({ type: "projects" });
}

/** The machines changed. */
export function status(now) {
  machines = now;
  render();
}

/** Handles what the hub says about starting; false for anything else. */
export function heard(message) {
  if (message.type === "projects") {
    known.set(message.machine, message);
    render();
  } else if (message.type === "folders") {
    if (folders?.asked !== message.asked) return true;
    folders = message;
    render();
  } else if (message.type === "started") {
    if (message.place !== starting?.key) return true;
    const { title, name, machine } = starting;
    starting = null;
    $("new").close();
    opened(message.agent, { label: title, project: name, machine: isSeveral() ? machine : null });
  } else if (message.type === "error" && message.place !== undefined) {
    starting = null;
    problem(message.message);
    render();
  } else return false;
  return true;
}

/** Asks with `sender`; `open(key, about)` shows the agent once started. */
export function setup(sender, open) {
  send = sender;
  opened = open;
  $("new-open").addEventListener("click", show);
  $("new-cancel").addEventListener("click", () => $("new").close());
  $("new-find").addEventListener("input", render);
  $("new-find").addEventListener("keydown", (event) => {
    // Enter takes the first, as in Greed's pickers.
    if (event.key === "Enter") $("new-projects").querySelector("button")?.click();
  });
}
