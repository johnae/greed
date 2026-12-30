// Starting an agent: pick which, tap a project, and its chat opens. The
// projects are the sessions running and, from each machine as it answers,
// the ones a session could be started for. Typing a path (`~/` or `/`)
// goes through the folders of a machine instead, to start one anywhere in
// your home folder there.

import { $, basename, el, keep, kept, onMachine, tapRows, tell, tilde } from "./dom.js";

let send = null;
let sendAll = null;
let opened = null;
// What each machine said: its agents and projects, by its hub and name.
const known = new Map();
const said = (machine) => known.get(`${machine.hub}|${machine.name}`);
// The machines and their sessions, as last shown.
let machines = [];
// The project an agent is being started in, and the agent's title.
let starting = null;
// The folders of the folder last asked about, as the hub said them.
let folders = null;
// The machine whose folders a path goes through, once picked.
let among = null;
const isAmong = (machine) => machine.hub === among?.hub && machine.name === among.name;
const foldersOn = () => machines.find(isAmong) ?? machines[0];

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
  const machine = foldersOn();
  if (!machine) return;
  if (folders?.asked === typed.folder && folders.machine === machine.name && folders.hub === machine.hub) return;
  folders = { asked: typed.folder, machine: machine.name, hub: machine.hub, waiting: true };
  send({ type: "folders", hub: machine.hub, machine: machine.name, path: typed.folder });
}

// The rows for a path: open the folder typed in, or go into one of its own.
function folderRows(typed, agent) {
  if (folders?.asked !== typed.folder || folders.waiting || folders.why) return [];
  const rows = [];
  if (typed.name === "") {
    const project = { key: folders.key, name: basename(folders.path), root: folders.path, machine: folders.machine };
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
  for (const machine of machines) for (const agent of said(machine)?.agents ?? []) all.set(agent.name, agent.title);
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
  const others = [];
  for (const machine of machines) {
    const running = new Set();
    const here = said(machine);
    const runs = (name) => here?.agents.some((agent) => agent.name === name);
    for (const session of machine.sessions) {
      if (!session.key || session.service) continue;
      if (session.root) running.add(session.root);
      const name = session.root ? basename(session.root) : session.name;
      list.push({ key: session.key, name, root: session.root || "", machine: machine.name, runs, running: true });
    }
    for (const { key, root } of here?.projects ?? []) {
      if (!running.has(root)) others.push({ key, name: basename(root), root, machine: machine.name, runs, running: false });
    }
  }
  return [...list, ...others];
}

// Whether there's more than one machine to tell apart.
const isSeveral = () => machines.length > 1;

// One of the choices `group`, called `title`; `pick()` when it's tapped.
function chip(group, title, checked, pick) {
  const row = el("label", "chip");
  const input = el("input");
  input.type = "radio";
  input.name = group;
  input.checked = checked;
  input.disabled = starting !== null;
  input.addEventListener("change", () => {
    pick();
    render();
  });
  row.append(input, title);
  return row;
}

function render() {
  if (!$("new").open) return;
  const agent = picked();
  $("new-agents").replaceChildren(...[...agents()].map(([name, title]) => (
    chip("agent", title, name === agent, () => keep("greed.agent", name))
  )));
  const none = $("new-none");
  const typed = typedPath();
  $("new-machines").hidden = !typed || !isSeveral();
  $("new-machines").replaceChildren(...machines.map((machine) => (
    chip("machine", machine.name, machine === foldersOn(), () => {
      among = machine;
      folders = null;
    })
  )));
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
    const text = `${project.root || project.name} ${project.machine}`.toLowerCase();
    return project.runs(agent) && words.every((word) => text.includes(word));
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

// Shows `rows` to tap, `mine` being the one an agent is starting in.
function showRows(rows) {
  tapRows($("new-projects"), rows.map(({ mine, ...row }) => (mine ? { ...row, where: "Starting…", busy: true } : row)), starting !== null);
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
  sendAll({ type: "projects" });
}

/** The machines there are to start one on changed. */
export function status(now) {
  machines = now;
  render();
}

/** Handles what a hub says about starting; false for anything else. */
export function heard(message) {
  if (message.type === "projects") {
    known.set(`${message.hub}|${message.machine}`, message);
    render();
  } else if (message.type === "folders") {
    if (folders?.asked !== message.asked || folders.machine !== message.machine || folders.hub !== message.hub) return true;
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

/**
 * Asks one hub with `sender` and every one with `everyone`; `open(key, about)`
 * shows the agent once started.
 */
export function setup(sender, everyone, open) {
  send = sender;
  sendAll = everyone;
  opened = open;
  $("new-open").addEventListener("click", show);
  $("new-cancel").addEventListener("click", () => $("new").close());
  $("new-find").addEventListener("input", render);
  $("new-find").addEventListener("keydown", (event) => {
    // Enter takes the first, as in Greed's pickers.
    if (event.key === "Enter") $("new-projects").querySelector("button")?.click();
  });
}
