//! `greed.web`: a web server a plugin runs ([`crate::web`]), serving files
//! from a folder and passing WebSocket connections to the plugin's
//! handlers, each in a coroutine of its own. A server belongs to the plugin
//! that started it and stops when that plugin unloads.

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use mlua::{Function, Lua, Table, Value};

use super::arity::NoArgs;
use super::jobs::{self, Output};
use super::{capabilities, plugin_dirs, state, state_mut, tasks};
use crate::registry::PluginId;
use crate::web::{Event, Server};

type LuaResult<T> = mlua::Result<T>;

/// A running server and who hears from it.
struct Hosted {
    owner: PluginId,
    server: Server,
    on_open: Option<Function>,
    on_message: Option<Function>,
    on_close: Option<Function>,
}

/// The servers running, by id.
#[derive(Default)]
pub(crate) struct Servers {
    next: u64,
    running: HashMap<u64, Hosted>,
}

impl Servers {
    /// Stops the servers plugin `name` started.
    pub(crate) fn remove_owned_by(&mut self, name: &str) {
        self.running.retain(|_, hosted| &*hosted.owner != name);
    }
}

/// `greed.web` for `owner`.
pub(super) fn module(lua: &Lua, owner: &PluginId) -> LuaResult<Table> {
    let web = lua.create_table()?;
    let owner = owner.clone();
    web.set(
        "serve",
        lua.create_function(move |lua, spec: Table| serve(lua, &owner, &spec))?,
    )?;
    Ok(web)
}

fn serve(lua: &Lua, owner: &PluginId, spec: &Table) -> LuaResult<Table> {
    let address: Option<String> = spec.get("address")?;
    let port: Option<u16> = spec.get("port")?;
    let root: Option<String> = spec.get("root")?;
    let root = root.map(PathBuf::from);
    if let Some(root) = &root {
        may_serve(lua, owner, root)?;
    }
    let function = |key: &str| -> LuaResult<Option<Function>> {
        match spec.get::<Value>(key)? {
            Value::Nil => Ok(None),
            Value::Function(f) => Ok(Some(f)),
            other => Err(mlua::Error::runtime(format!(
                "{key} is a {}; give a function",
                other.type_name()
            ))),
        }
    };
    let (on_open, on_message, on_close) = (
        function("on_open")?,
        function("on_message")?,
        function("on_close")?,
    );
    let id = {
        let mut state = state_mut(lua);
        state.web.next += 1;
        state.web.next
    };
    // Its events come with the editor's other work, as a program's output
    // does.
    let (events, received) = crossbeam_channel::unbounded();
    let done = jobs::sender(lua);
    std::thread::spawn(move || {
        for event in received {
            if done
                .send(jobs::Done::uncounted(Output::Web(id, event)))
                .is_err()
            {
                return;
            }
        }
    });
    let address = address.as_deref().unwrap_or("127.0.0.1");
    let server = Server::start(address, port.unwrap_or(0), root.as_deref(), events)
        .map_err(|err| mlua::Error::runtime(format!("can't serve on {address}: {err}")))?;
    let bound = server.address();
    state_mut(lua).web.running.insert(
        id,
        Hosted {
            owner: owner.clone(),
            server,
            on_open,
            on_message,
            on_close,
        },
    );
    handle_to_lua(lua, id, bound)
}

/// Fails unless `owner` may serve the files in `root`: its own folder, or
/// any folder for a plugin that may read files.
fn may_serve(lua: &Lua, owner: &PluginId, root: &Path) -> LuaResult<()> {
    let reads_files = state(lua)
        .grants
        .get(owner)
        .is_none_or(|grant| grant.allows("fs.read"));
    if reads_files {
        return capabilities::check_for(lua, owner, "fs.read");
    }
    let root = root
        .canonicalize()
        .map_err(|err| mlua::Error::runtime(format!("can't serve {}: {err}", root.display())))?;
    let own = plugin_dirs(lua)
        .into_iter()
        .find(|(name, _)| name == owner)
        .and_then(|(_, dir)| dir.canonicalize().ok())
        .is_some_and(|dir| root.starts_with(dir));
    if own {
        Ok(())
    } else {
        Err(mlua::Error::runtime(format!(
            "{owner} can only serve files from its own folder: add \"fs.read\" to capabilities in its plugin.toml to serve {}",
            root.display()
        )))
    }
}

/// The server `id`, for `f`, or an error saying it was stopped.
fn with_server<R>(lua: &Lua, id: u64, f: impl FnOnce(&Hosted) -> R) -> LuaResult<R> {
    let state = state(lua);
    let hosted = state
        .web
        .running
        .get(&id)
        .ok_or_else(|| mlua::Error::runtime("this server was stopped"))?;
    Ok(f(hosted))
}

/// The table a plugin runs server `id` through.
fn handle_to_lua(lua: &Lua, id: u64, bound: std::net::SocketAddr) -> LuaResult<Table> {
    let handle = lua.create_table()?;
    handle.set("address", bound.ip().to_string())?;
    handle.set("port", bound.port())?;
    handle.set(
        "send",
        lua.create_function(move |lua, (connection, text): (u64, String)| {
            // Stopped meanwhile: there's nobody left to tell.
            Ok(
                with_server(lua, id, |hosted| hosted.server.send(connection, text))
                    .unwrap_or(false),
            )
        })?,
    )?;
    handle.set(
        "close",
        lua.create_function(move |lua, connection: u64| {
            let _ = with_server(lua, id, |hosted| hosted.server.close(connection));
            Ok(())
        })?,
    )?;
    handle.set(
        "stop",
        lua.create_function(move |lua, NoArgs| {
            // Dropping the server stops it.
            let stopped = state_mut(lua).web.running.remove(&id);
            drop(stopped);
            Ok(())
        })?,
    )?;
    handle.set(
        "running",
        lua.create_function(move |lua, NoArgs| Ok(state(lua).web.running.contains_key(&id)))?,
    )?;
    super::handles::methods(lua, handle)
}

/// An event from server `id`, for its plugin's handler.
pub(super) fn event_arrived(lua: &Lua, id: u64, event: Event) -> LuaResult<()> {
    let Ok((owner, on_open, on_message, on_close)) = with_server(lua, id, |hosted| {
        (
            hosted.owner.clone(),
            hosted.on_open.clone(),
            hosted.on_message.clone(),
            hosted.on_close.clone(),
        )
    }) else {
        // Stopped meanwhile.
        return Ok(());
    };
    match event {
        Event::Opened {
            connection,
            query,
            origin,
            host,
        } => {
            if let Some(handler) = on_open {
                let opened = lua.create_table()?;
                opened.set("connection", connection)?;
                opened.set("query", query)?;
                opened.set("origin", origin)?;
                opened.set("host", host)?;
                tasks::spawn(lua, handler, opened, owner, None)?;
            }
        }
        Event::Message { connection, text } => {
            let _ = with_server(lua, id, |hosted| hosted.server.taken(connection));
            if let Some(handler) = on_message {
                tasks::spawn(lua, handler, (connection, text), owner, None)?;
            }
        }
        Event::Closed { connection } => {
            if let Some(handler) = on_close {
                tasks::spawn(lua, handler, connection, owner, None)?;
            }
        }
    }
    Ok(())
}
