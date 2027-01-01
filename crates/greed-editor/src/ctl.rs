//! `greed ctl`: drives a running editor from the shell, through its session
//! socket. Every tool a plugin offers agents is a subcommand here too.

use std::io;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use greed_core::control::{self, Client};
use serde_json::{Map, Value, json};

const USAGE: &str = "\
usage: greed ctl tools                 list the tools the editor offers
       greed ctl TOOL [JSON | KEY=VALUE...]
                                      run a tool, e.g. greed ctl read path=src/main.rs;
                                      KEY=@- reads that value from standard input
       greed ctl TOOL --help           what a tool does and the arguments it takes
       greed ctl sessions              list running editors
       greed ctl watch [SESSION]       the session's status as JSON, a line at once, whenever
                                      it changes and at least every 15 seconds
       greed ctl watch --hub           the same of this machine's hub, which follows the other
                                      sessions here
       greed ctl follow AGENT [LAST]   an agent's transcript as JSON, a line at once and one
                                      for each change (AGENT as the status names it,
                                      agent-session:3), or its LAST entries at most
       greed ctl call METHOD [JSON]    call a session method, like agent/send, and print its
                                      answer; - reads the JSON from standard input
       greed ctl agent-socket [SESSION]
                                      the socket a session from greed ssh reaches your
                                      ssh agent on, for SSH_AUTH_SOCK
       greed ctl state SESSION         what's unsaved and running in a session, of any
                                      greed version, as JSON
       greed ctl quit [--force] [SESSION]
                                      end a session, even one of another greed version,
                                      unless files in it have unsaved changes (--force
                                      ends it anyway)
The session is the one --session NAME names first (greed ctl --session NAME TOOL ...),
or $GREED_SESSION, or the only editor running.";

/// Whether `greed ctl ARGS` reads standard input, so `greed ssh HOST ctl`
/// sends it along.
pub fn reads_input(args: &[String]) -> bool {
    let args = match args {
        [flag, _, rest @ ..] if flag == "--session" => rest,
        _ => args,
    };
    match args {
        [cmd, _, params] if cmd == "call" => params == "-",
        _ => args.iter().any(|arg| arg.ends_with("=@-")),
    }
}

/// Whether `arg` asks for help.
fn is_help(arg: &str) -> bool {
    matches!(arg, "help" | "--help" | "-h")
}

/// The session `--session NAME` named, for what this run of `greed ctl`
/// talks to; it comes before `$GREED_SESSION`, which can't be set over ssh.
static SESSION: std::sync::OnceLock<String> = std::sync::OnceLock::new();

pub fn run(args: &[String]) -> Result<(), Box<dyn std::error::Error>> {
    if let [flag, name, rest @ ..] = args
        && flag == "--session"
    {
        let _ = SESSION.set(name.clone());
        return run(rest);
    }
    match args {
        [cmd] if is_help(cmd) => {
            println!("{USAGE}");
            Ok(())
        }
        [tool, flag] if flag == "--help" || flag == "-h" => tool_help(tool),
        [cmd, rest @ ..] if cmd == "quit" => {
            let force = rest.iter().any(|arg| arg == "--force");
            match rest
                .iter()
                .filter(|arg| *arg != "--force")
                .collect::<Vec<_>>()[..]
            {
                [] => quit(None, force),
                [name] => quit(Some(name.as_str()), force),
                _ => Err(USAGE.into()),
            }
        }
        [cmd, name] if cmd == "state" => {
            let state = state(name)?;
            println!(
                "{}",
                json!({ "unsaved": state.unsaved, "busy": state.busy })
            );
            Ok(())
        }
        [cmd] if cmd == "agent-socket" => agent_socket(None),
        [cmd, name] if cmd == "agent-socket" => agent_socket(Some(name)),
        [cmd, flag] if cmd == "watch" && flag == "--hub" => watch(Some(&hub()?)),
        [cmd] if cmd == "watch" => watch(None),
        [cmd, name] if cmd == "watch" => watch(Some(name)),
        [cmd, agent] if cmd == "follow" => follow(agent, None),
        [cmd, agent, last] if cmd == "follow" => follow(agent, Some(last.parse()?)),
        [cmd, method] if cmd == "call" => call(method, None),
        [cmd, method, params] if cmd == "call" => call(method, Some(params)),
        [cmd] if cmd == "sessions" => {
            for session in control::sessions()? {
                let root = session
                    .root
                    .map(|r| r.display().to_string())
                    .unwrap_or_default();
                println!("{:<20} {root}", session.name);
            }
            Ok(())
        }
        [cmd] if cmd == "tools" => {
            let tools = connect()?
                .call("tools/list", &Value::Null)?
                .map_err(io::Error::other)?;
            for tool in tools
                .get("tools")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
            {
                let name = tool.get("name").and_then(Value::as_str).unwrap_or("?");
                let description = tool
                    .get("description")
                    .and_then(Value::as_str)
                    .unwrap_or("");
                println!("{name:<20} {description}");
            }
            Ok(())
        }
        [tool, rest @ ..] => {
            let arguments = arguments(rest)?;
            let result = connect()?
                .call(
                    "tools/call",
                    &json!({ "name": tool, "arguments": arguments }),
                )?
                .map_err(io::Error::other)?;
            let text = result_text(&result);
            if result["isError"].as_bool() == Some(true) {
                return Err(text.into());
            }
            // Pretty-print JSON results; print anything else as it is.
            match serde_json::from_str::<Value>(&text) {
                Ok(json @ (Value::Object(_) | Value::Array(_))) => {
                    println!("{}", serde_json::to_string_pretty(&json)?);
                }
                _ => println!("{text}"),
            }
            Ok(())
        }
        [] => Err(USAGE.into()),
    }
}

/// This machine's hub, as its sessions say (the hub plugin's `hub/name`):
/// the first by name that answers.
pub(crate) fn hub() -> Result<String, Box<dyn std::error::Error>> {
    let mut names = live_sessions()?;
    names.sort();
    for name in names {
        let said = session_client(Some(&name), false)
            .ok()
            .and_then(|mut client| client.call("hub/name", &Value::Null).ok());
        if let Some(Ok(Value::String(hub))) = said {
            return Ok(hub);
        }
    }
    Err("no session on this machine says which is its hub".into())
}

/// How long `greed ctl watch` waits to hear from the session before taking
/// it for gone: three of the times it says its status anyway (every 15
/// seconds, the agent plugin's `status.RESEND`).
const WATCH_QUIET: Duration = Duration::from_secs(45);

/// `greed ctl watch [SESSION]`: prints the session's status as JSON, a line
/// at a time: at once, whenever it changes, and at least every 15 seconds,
/// until the session ends or goes quiet. Asked as an ordinary client, not
/// a shell's: watching can't do anything there.
fn watch(name: Option<&str>) -> Result<(), Box<dyn std::error::Error>> {
    let mut client = session_client(name, false)?;
    client.set_wait(Some(WATCH_QUIET))?;
    stream(&mut client, "status/watch", &Value::Null, "status/changed")
}

/// `greed ctl follow AGENT [LAST]`: prints an agent's transcript, or its
/// `last` entries, as JSON, a line at once and one for each change, until
/// the session ends. As you, since a transcript holds what you and the agent
/// said.
fn follow(agent: &str, last: Option<u32>) -> Result<(), Box<dyn std::error::Error>> {
    let mut client = connect()?;
    stream(
        &mut client,
        "agent/follow",
        &json!({ "id": agent, "last": last }),
        "agent/changed",
    )
}

/// Prints what `method` answers, then the params of each `notification`
/// that follows, a line each, until the session ends; an error if it goes
/// quiet.
fn stream(
    client: &mut Client,
    method: &str,
    params: &Value,
    notification: &str,
) -> Result<(), Box<dyn std::error::Error>> {
    use std::io::Write;
    let first = client.call(method, params)?.map_err(io::Error::other)?;
    let mut out = io::stdout().lock();
    writeln!(out, "{first}")?;
    out.flush()?;
    loop {
        let message = match client.next_notification() {
            Ok(message) => message,
            Err(err)
                if matches!(
                    err.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                ) =>
            {
                return Err("the session went quiet".into());
            }
            // The session ended, and so does this.
            Err(err) if err.kind() == io::ErrorKind::UnexpectedEof => return Ok(()),
            Err(err) => return Err(err.into()),
        };
        if message["method"] == notification {
            writeln!(out, "{}", message["params"])?;
            out.flush()?;
        }
    }
}

/// `greed ctl call METHOD [JSON]`: calls a session method as you and prints
/// its answer as JSON.
fn call(method: &str, params: Option<&str>) -> Result<(), Box<dyn std::error::Error>> {
    let params = match params {
        // More than an argument can be, like a photo.
        Some("-") => serde_json::from_reader(io::stdin().lock())?,
        Some(text) => serde_json::from_str(text)?,
        None => Value::Null,
    };
    let answer = connect()?
        .call(method, &params)?
        .map_err(io::Error::other)?;
    println!("{answer}");
    Ok(())
}

/// Prints what the tool `name` does and the arguments it takes, from the
/// editor's list; for ctl's own commands, the usage.
fn tool_help(name: &str) -> Result<(), Box<dyn std::error::Error>> {
    if matches!(
        name,
        "tools" | "sessions" | "quit" | "state" | "watch" | "follow" | "call"
    ) {
        println!("{USAGE}");
        return Ok(());
    }
    let tools = connect()?
        .call("tools/list", &Value::Null)?
        .map_err(io::Error::other)?;
    let tool = tools["tools"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|tool| tool["name"].as_str() == Some(name))
        .ok_or_else(|| format!("no tool called {name}; greed ctl tools lists them"))?;
    println!("{}", tool["description"].as_str().unwrap_or(""));
    let schema = &tool["inputSchema"];
    let required: Vec<&str> = schema["required"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .collect();
    let Some(properties) = schema["properties"].as_object().filter(|p| !p.is_empty()) else {
        println!("\nIt takes no arguments.");
        return Ok(());
    };
    println!("\nArguments, as KEY=VALUE or one JSON object:");
    for (key, spec) in properties {
        let kind = spec["type"].as_str().unwrap_or("any");
        let needed = if required.contains(&key.as_str()) {
            ", required"
        } else {
            ""
        };
        let about = spec["description"].as_str().unwrap_or("");
        println!("  {key:<16} {kind}{needed}  {about}");
    }
    Ok(())
}

/// Ends the session `name`, or `$GREED_SESSION` or the only one running,
/// unless files in it have unsaved changes and not `force`. It asks through
/// the `eval` tool, which a session of an older greed answers too, since a
/// client of this one can't attach to that.
pub(crate) fn quit(name: Option<&str>, force: bool) -> Result<(), Box<dyn std::error::Error>> {
    quit_through(session_client(name, true)?, force)
}

/// [`quit`] for the session `name`, not forced, which has `wait` for each
/// answer: one that's stuck fails as timed out.
pub(crate) fn quit_within(name: &str, wait: Duration) -> Result<(), Box<dyn std::error::Error>> {
    quit_through(client_within(name, wait)?, false)
}

fn quit_through(mut client: Client, force: bool) -> Result<(), Box<dyn std::error::Error>> {
    let code = format!(
        "{FORGET_EMPTY}
        require('@greed').run('quit-session', {{ force = {force}, wait = true }})"
    );
    let call = json!({ "name": "eval", "arguments": { "code": code } });
    let result = match client.call("tools/call", &call) {
        // It went before it answered.
        Err(err) if err.kind() == io::ErrorKind::UnexpectedEof => return Ok(()),
        other => other?.map_err(io::Error::other)?,
    };
    if result["isError"].as_bool() == Some(true) {
        let text = result_text(&result);
        // The reason, without where in the plugins it came from.
        let why = text.split("\nstack traceback:").next().unwrap_or_default();
        let why = why.trim_start_matches("runtime error: ");
        if force {
            return Err(why.into());
        }
        return Err(format!("{why} (greed ctl quit --force ends it anyway)").into());
    }
    Ok(())
}

/// Luau for a session about to end: in a greed up to 0.6.0, a buffer typed in
/// and emptied again, never a file, counted as unsaved and kept the session
/// from ending. Marked as scratch it doesn't; not while something else is
/// unsaved, as the session then stays.
const FORGET_EMPTY: &str = r#"
        do
            local ok, core = pcall(require, "@core")
            local empty, others = {}, false
            for _, buffer in if ok then require("@greed").buffers() else {} do
                if core.file.unsaved(buffer) then
                    if buffer:path() == nil and buffer:len() == 0 then
                        table.insert(empty, buffer)
                    else
                        others = true
                    end
                end
            end
            if not others then
                for _, buffer in empty do
                    core.file.scratch(buffer)
                end
            end
        end"#;

/// What's open in a session that matters before ending it.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub(crate) struct State {
    /// The files with unsaved changes, as paths from home (`~/...`).
    pub unsaved: Vec<String>,
    /// What's running in it, as `core.file.busy` says.
    pub busy: Vec<String>,
    /// What of that ends when another greed takes the session's place: all
    /// of it in a session of a greed that can't hand its terminals over.
    pub stops: Vec<String>,
}

/// What's unsaved and running in the session `name`, asked through the
/// `eval` tool, which a session of an older greed answers too.
pub(crate) fn state(name: &str) -> Result<State, Box<dyn std::error::Error>> {
    state_through(session_client(Some(name), true)?)
}

/// [`state`], for a session that may be stuck: it has `wait` for each answer.
pub(crate) fn state_within(
    name: &str,
    wait: Duration,
) -> Result<State, Box<dyn std::error::Error>> {
    state_through(client_within(name, wait)?)
}

/// Has the greed at `program` take the place of the session `name`, whose
/// terminals go on in it, or says that it can't, as in an older greed's.
/// It has `wait` for each answer.
pub(crate) fn hand_over(
    name: &str,
    program: &str,
    wait: Duration,
) -> Result<bool, Box<dyn std::error::Error>> {
    let code = format!(
        "{FORGET_EMPTY}
        local ok, core = pcall(require, '@core')
        if not ok or core.file.hand_over == nil then return 'no' end
        core.file.hand_over({})
        return 'yes'",
        crate::versions::in_luau(&json!(program))
    );
    match eval(&mut client_within(name, wait)?, &code) {
        Ok(said) => Ok(said == "yes"),
        // It went before it answered.
        Err(err)
            if err
                .downcast_ref::<io::Error>()
                .is_some_and(|err| err.kind() == io::ErrorKind::UnexpectedEof) =>
        {
            Ok(true)
        }
        Err(err) => Err(err),
    }
}

/// What `code` returns in the session `client` is connected to.
fn eval(client: &mut Client, code: &str) -> Result<String, Box<dyn std::error::Error>> {
    let call = json!({ "name": "eval", "arguments": { "code": code } });
    let result = client
        .call("tools/call", &call)?
        .map_err(io::Error::other)?;
    let text = result_text(&result);
    if result["isError"].as_bool() == Some(true) {
        return Err(text.into());
    }
    // The tool may quote what the code returned.
    Ok(serde_json::from_str::<String>(&text).unwrap_or(text))
}

fn state_through(mut client: Client) -> Result<State, Box<dyn std::error::Error>> {
    let code = r#"
        local greed = require("@greed")
        local ok, core = pcall(require, "@core")
        local out = { unsaved = {}, busy = {}, stops = {} }
        local home = greed.fs.dirs().home
        if ok then
            for _, buffer in greed.buffers() do
                -- An older greed counts an empty one too ([`FORGET_EMPTY`]).
                local empty = buffer:path() == nil and buffer:len() == 0
                if core.file.unsaved(buffer) and not empty then
                    local path = buffer:path() or "a buffer with no file"
                    if home and string.sub(path, 1, #home + 1) == home .. "/" then
                        path = "~" .. string.sub(path, #home + 1)
                    end
                    table.insert(out.unsaved, path)
                end
            end
            local got, busy = pcall(core.file.busy)
            if got then
                out.busy = busy
                out.stops = core.file.busy(true)
            end
        end
        return greed.json.encode(out)
    "#;
    let json = eval(&mut client, code)?;
    Ok(State::from_json(&serde_json::from_str(&json)?))
}

impl State {
    /// A state as `greed ctl state` prints it.
    pub(crate) fn from_json(value: &Value) -> Self {
        let list = |key: &str| -> Vec<String> {
            value[key]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|item| item.as_str().map(str::to_owned))
                .collect()
        };
        Self {
            unsaved: list("unsaved"),
            busy: list("busy"),
            stops: list("stops"),
        }
    }
}

/// `greed edit [--wait] FILE...`: shows the files in the running editor,
/// where the shell block in `$GREED_BLOCK` ran, as `$EDITOR` for the
/// programs Greed's shell runs. With `--wait` it returns once each is done
/// with, failing when `:cq` stopped one, so `git commit` gives up.
pub fn edit(args: &[String]) -> Result<(), Box<dyn std::error::Error>> {
    let wait = args.iter().any(|arg| arg == "--wait");
    let mut paths = Vec::new();
    for arg in args.iter().filter(|arg| *arg != "--wait") {
        // Some programs pass `+LINE` before the file, as for Vim.
        if arg.starts_with('+') {
            continue;
        }
        if arg.starts_with('-') {
            return Err(format!("edit: unknown flag {arg}; it takes --wait").into());
        }
        paths.push(std::path::absolute(arg)?.to_string_lossy().into_owned());
    }
    if paths.is_empty() {
        return Err("usage: greed edit [--wait] FILE...".into());
    }
    let mut arguments = json!({ "paths": paths, "wait": wait });
    if let Some(block) = std::env::var("GREED_BLOCK")
        .ok()
        .and_then(|b| b.parse::<u64>().ok())
    {
        arguments["block"] = json!(block);
    }
    let result = connect()?
        .call(
            "tools/call",
            &json!({ "name": "shell_edit", "arguments": arguments }),
        )?
        .map_err(io::Error::other)?;
    let text = result_text(&result);
    if result["isError"].as_bool() == Some(true) {
        return Err(text.into());
    }
    if text == "aborted" {
        return Err("edit: stopped with :cq".into());
    }
    Ok(())
}

/// An MCP tool result's text content, its parts on lines of their own.
fn result_text(result: &Value) -> String {
    result["content"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|part| part["text"].as_str())
        .collect::<Vec<_>>()
        .join("\n")
}

/// A tool's arguments: one JSON object, or `key=value` pairs where each
/// value is JSON if it parses as JSON and a string otherwise. `key=@-`
/// takes the value from standard input, as a hook's JSON comes, which may
/// be longer than an argument can be.
fn arguments(args: &[String]) -> Result<Value, Box<dyn std::error::Error>> {
    if let [only] = args
        && only.trim_start().starts_with('{')
    {
        return Ok(serde_json::from_str(only)?);
    }
    let mut map = Map::new();
    for arg in args {
        let (key, value) = arg
            .split_once('=')
            .ok_or_else(|| format!("expected KEY=VALUE or a JSON object, got {arg:?}"))?;
        let value = if value == "@-" {
            io::read_to_string(io::stdin())?
        } else {
            value.to_owned()
        };
        let value = serde_json::from_str(&value).unwrap_or(Value::String(value));
        map.insert(key.to_owned(), value);
    }
    Ok(Value::Object(map))
}

/// The names of the sessions whose editors are still running.
pub fn live_sessions() -> io::Result<Vec<String>> {
    Ok(control::sessions()?.into_iter().map(|s| s.name).collect())
}

/// A shell's connection, for `greed ctl`: to `$GREED_SESSION`, or to the only
/// running editor. Whoever runs `greed ctl` can run anything already, so the
/// editor treats its requests as yours, unless an agent runs it.
fn connect() -> Result<Client, Box<dyn std::error::Error>> {
    session_client(None, true)
}

/// A connection to the session called `name`, or without one to
/// `$GREED_SESSION` or the only running editor.
pub fn connect_to(name: Option<&str>) -> Result<Client, Box<dyn std::error::Error>> {
    session_client(name, false)
}

/// A connection to the session called `name`, or `$GREED_SESSION` or the
/// only running editor, as a shell's if `shell`.
fn session_client(name: Option<&str>, shell: bool) -> Result<Client, Box<dyn std::error::Error>> {
    let (socket, token) = socket_and_token(name)?;
    if shell && run_by_agent(|name| std::env::var_os(name)) {
        return Ok(Client::connect_for_agent(&socket, &token)?);
    }
    Ok(Client::connect_as(&socket, &token, shell)?)
}

/// A shell's connection to the session `name` that has `wait` for each
/// answer. An agent's goes on as [`session_client`]'s: you may be asked.
fn client_within(name: &str, wait: Duration) -> Result<Client, Box<dyn std::error::Error>> {
    if run_by_agent(|name| std::env::var_os(name)) {
        return session_client(Some(name), true);
    }
    let (socket, token) = socket_and_token(Some(name))?;
    Ok(Client::connect_within(&socket, &token, true, Some(wait))?)
}

/// The socket of the session `name` ([`session_name`] picks it), and its
/// token.
fn socket_and_token(
    name: Option<&str>,
) -> Result<(std::path::PathBuf, String), Box<dyn std::error::Error>> {
    let name = session_name(name)?;
    let (socket, token_file) = control::session_files(&name);
    control::check_sessions_dir(&control::sessions_dir())?;
    let token = read_token(&socket, &token_file)
        .map_err(|err| format!("can't read the token for session {name}: {err}"))?;
    Ok((socket, token.trim().to_owned()))
}

/// Whether an agent runs this, by the variables `var` finds: then its calls
/// are the agent's, and risky ones ask you, as they would through MCP. It
/// keeps an agent from doing as you by accident or when talked into it by
/// what it read; one set on getting around it can still unset them.
fn run_by_agent(var: impl Fn(&str) -> Option<std::ffi::OsString>) -> bool {
    control::AGENT_VARIABLES
        .iter()
        .any(|name| var(name).is_some_and(|value| !value.is_empty()))
}

/// `name`, or without one the session `--session` named, `$GREED_SESSION`
/// or the only running editor.
fn session_name(name: Option<&str>) -> Result<String, Box<dyn std::error::Error>> {
    if let Some(name) = name
        .map(str::to_owned)
        .or_else(|| SESSION.get().cloned())
        .or_else(|| std::env::var("GREED_SESSION").ok())
    {
        return Ok(name);
    }
    only_session(
        "run this in one's project folder, or set GREED_SESSION to pick one (greed ls lists them, with how their agents are doing)",
    )
}

/// The session to use when none is named: the only one running, leaving
/// out services' sessions, which run beside the ones you use. With several,
/// the one whose project holds the folder this runs in (the innermost, for
/// projects inside others), as an agent starts `greed mcp` in its project;
/// else the error names them and says `pick`, how to choose.
pub fn only_session(pick: &str) -> Result<String, Box<dyn std::error::Error>> {
    let mut sessions = control::sessions()?;
    sessions.retain(|session| control::service_of(&session.name).is_none());
    match sessions.as_slice() {
        [only] => Ok(only.name.clone()),
        [] => Err("no editor is running".into()),
        several => {
            let here = std::env::current_dir().ok().map(canonical);
            let holding = several
                .iter()
                .filter_map(|session| Some((session, canonical(session.root.clone()?))))
                .filter(|(_, root)| here.as_ref().is_some_and(|here| here.starts_with(root)))
                .max_by_key(|(_, root)| root.components().count());
            if let Some((session, _)) = holding {
                return Ok(session.name.clone());
            }
            let names: Vec<&str> = several.iter().map(|s| s.name.as_str()).collect();
            Err(format!("several editors are running ({}); {pick}", names.join(", ")).into())
        }
    }
}

/// `path` with symlinks resolved where it exists, as on macOS, where the
/// temporary folder is a link.
fn canonical(path: PathBuf) -> PathBuf {
    path.canonicalize().unwrap_or(path)
}

/// `greed ctl agent-socket`: the socket the session `name` (or
/// `$GREED_SESSION`, or the only one) reaches your ssh agents on, for
/// shells outside it to use as `SSH_AUTH_SOCK`.
fn agent_socket(name: Option<&str>) -> Result<(), Box<dyn std::error::Error>> {
    let name = session_name(name)?;
    let socket = greed_core::ssh_agent::socket_of(&name);
    if UnixStream::connect(&socket).is_err() {
        return Err(format!(
            "the session {name} has no ssh agent socket; one an older greed started gets it once restarted"
        )
        .into());
    }
    println!("{}", socket.display());
    Ok(())
}

/// The token in `token_file`. A session that has just started listens on
/// `socket` a moment before its token is there, so while the socket
/// answers, a missing token is waited for.
fn read_token(socket: &Path, token_file: &Path) -> io::Result<String> {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        match std::fs::read_to_string(token_file) {
            Err(err)
                if err.kind() == io::ErrorKind::NotFound
                    && Instant::now() < deadline
                    && UnixStream::connect(socket).is_ok() =>
            {
                std::thread::sleep(Duration::from_millis(5));
            }
            read => return read,
        }
    }
}

/// `greed mcp`: an MCP server on stdin and stdout for the running editor, for
/// agents like Claude Code (`claude mcp add greed -- greed mcp`).
pub fn mcp() -> Result<(), Box<dyn std::error::Error>> {
    // Not a shell's: what comes through is an agent's. One the editor
    // started for an agent of its own says which, so what it asks of you is
    // asked in that agent's session.
    let client = match std::env::var("GREED_AGENT_SESSION") {
        Ok(agent_session) if !agent_session.is_empty() => {
            let (socket, token) = socket_and_token(None)?;
            Client::connect_for_session(&socket, &token, &agent_session)?
        }
        _ => connect_to(None)?,
    };
    client.pipe(io::BufReader::new(io::stdin()), io::stdout())?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_agent_is_told_by_the_variables_it_sets() {
        let with = |set: &'static [(&'static str, &'static str)]| {
            run_by_agent(|name| {
                set.iter()
                    .find(|(key, _)| *key == name)
                    .map(|(_, value)| (*value).into())
            })
        };
        assert!(!with(&[]));
        assert!(!with(&[("CLAUDECODE", ""), ("HOME", "/home/me")]));
        assert!(with(&[("CLAUDECODE", "1")]));
        assert!(with(&[("AI_AGENT", "claude-code")]));
        assert!(with(&[("GREED_AGENT", "1")]));
        assert!(with(&[("GEMINI_CLI", "1")]));
    }

    fn dir(label: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("greed-token-{label}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_token_not_there_yet_is_waited_for_while_the_socket_answers() {
        let dir = dir("late");
        let (socket, token) = (dir.join("s.sock"), dir.join("s.token"));
        let _listener = std::os::unix::net::UnixListener::bind(&socket).unwrap();
        let writer = {
            let token = token.clone();
            std::thread::spawn(move || {
                std::thread::sleep(Duration::from_millis(50));
                // Renamed into place, as a session does.
                let new = token.with_extension("new");
                std::fs::write(&new, "abc").unwrap();
                std::fs::rename(new, token).unwrap();
            })
        };
        assert_eq!(read_token(&socket, &token).unwrap(), "abc");
        writer.join().unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn without_a_session_a_missing_token_fails_at_once() {
        let dir = dir("none");
        let started = Instant::now();
        let err = read_token(&dir.join("s.sock"), &dir.join("s.token")).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::NotFound);
        assert!(started.elapsed() < Duration::from_secs(1));
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
