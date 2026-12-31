//! `greed.session`: the sessions running on this machine, and sending the
//! attached client to another one. Each session is its own editor process;
//! switching moves the client, and whoever holds its connection (the
//! terminal, or the bridge on the far end of `greed ssh`) reconnects.

use std::path::Path;

use mlua::{Lua, Table};

use super::arity::NoArgs;
use super::jobs::{self, Output};
use super::{state, state_mut};
use crate::{SwitchTo, control, project, starting};

type LuaResult<T> = mlua::Result<T>;

pub(super) fn module(lua: &Lua) -> LuaResult<Table> {
    let session = lua.create_table()?;
    session.set(
        "list",
        lua.create_function(|lua, NoArgs| {
            let current = state(lua).session_name.clone();
            let list = lua.create_table()?;
            for info in control::sessions().map_err(mlua::Error::external)? {
                let entry = lua.create_table()?;
                entry.set("current", current.as_deref() == Some(info.name.as_str()))?;
                entry.set("service", info.service())?;
                entry.set("name", info.name)?;
                entry.set("root", info.root.map(|r| r.to_string_lossy().into_owned()))?;
                entry.set("build", info.build)?;
                list.push(entry)?;
            }
            Ok(list)
        })?,
    )?;
    session.set(
        "current",
        lua.create_function(|lua, NoArgs| Ok(state(lua).session_name.clone()))?,
    )?;
    session.set(
        "build",
        lua.create_function(|_, NoArgs| Ok(control::build()))?,
    )?;
    session.set(
        "fresh",
        lua.create_function(|_, NoArgs| Ok(control::fresh()))?,
    )?;
    session.set(
        "restoring",
        lua.create_function(|_, NoArgs| Ok(control::restore()))?,
    )?;
    session.set(
        "hand_over",
        lua.create_function(|lua, (program, terminals): (String, Table)| {
            super::terminal::hand_over(lua, program.into(), &terminals)
        })?,
    )?;
    session.set(
        "remote",
        lua.create_function(|lua, NoArgs| {
            // Before any client attached, whether `greed ssh` started it.
            Ok(state(lua)
                .remote
                .unwrap_or_else(|| std::env::var_os(control::REMOTE_ENV).is_some()))
        })?,
    )?;
    session.set(
        "attached",
        lua.create_function(|lua, NoArgs| Ok(state(lua).attached))?,
    )?;
    session.set(
        "program",
        lua.create_function(|_, NoArgs| {
            Ok(starting::program()
                .ok()
                .map(|path| path.to_string_lossy().into_owned()))
        })?,
    )?;
    let start_status = lua.create_function(|lua, name: String| {
        Ok(jobs::start(
            lua,
            format!("greed.session.status {name:?}"),
            move || Output::Status(control::status_of(&name, control::STATUS_WAIT)),
        ))
    })?;
    session.set(
        "status",
        jobs::waiting(lua, "greed.session.status", start_status)?,
    )?;
    let start_session =
        lua.create_function(|lua, (name, path): (Option<String>, Option<String>)| {
            let Some(what) = name.as_deref().or(path.as_deref()) else {
                return Err(mlua::Error::runtime(
                    "greed.session.start needs a session's name or a project's path",
                ));
            };
            Ok(jobs::start(
                lua,
                format!("greed.session.start {what:?}"),
                move || Output::Started(start(name, path.as_deref().map(Path::new))),
            ))
        })?;
    session.set(
        "start",
        jobs::waiting(lua, "greed.session.start", start_session)?,
    )?;
    session.set(
        "switch",
        lua.create_function(|lua, spec: Table| switch(lua, &spec))?,
    )?;
    Ok(session)
}

/// `greed.session.start(name, path)`: starts the session `name`, or without
/// a name the one for the project `path` is in, in the background unless
/// it's running, and waits until it listens. Returns its name. Two sessions
/// starting it at once get one: the second can't take the name, and finds
/// the first listening.
fn start(name: Option<String>, path: Option<&Path>) -> Result<String, String> {
    let (name, running) = if let Some(name) = name {
        let sessions = control::sessions().map_err(|err| err.to_string())?;
        let running = sessions.iter().any(|info| info.name == name);
        (name, running)
    } else {
        let path = path.unwrap_or(Path::new(""));
        if !path.is_absolute() || !path.exists() {
            return Err(format!("there's no folder at {}", path.display()));
        }
        starting::session_for(path).map_err(|err| err.to_string())?
    };
    if !running {
        let mut child = starting::spawn_server(&name, path, starting::StartedFrom::Here)
            .map_err(|err| err.to_string())?;
        // Waited for, so it doesn't linger once it ends.
        std::thread::spawn(move || child.wait());
    }
    Ok(name)
}

/// `greed.session.switch(spec)`: asks for the attached client to go where
/// `spec` says.
fn switch(lua: &Lua, spec: &Table) -> LuaResult<()> {
    let flag =
        |name: &str| -> LuaResult<bool> { Ok(spec.get::<Option<bool>>(name)?.unwrap_or(false)) };
    let mut to = SwitchTo {
        session: spec.get("name")?,
        path: spec.get("path")?,
        host: spec.get("host")?,
        window: flag("window")?,
        back: flag("back")?,
        home: flag("home")?,
    };
    let path_or_host = to.path.is_some() || to.host.is_some();
    let somewhere = to.session.is_some() || path_or_host;
    if to.back || to.home {
        // Home may name a session on the client's machine; back takes none.
        if path_or_host || to.window || (to.back && (to.home || to.session.is_some())) {
            return Err(mlua::Error::runtime(
                "back goes on its own and home with a name at most: no path, host, window or each other",
            ));
        }
    } else if !somewhere {
        return Err(mlua::Error::runtime(
            "switch to what? give a session name, a path or a host, or back or home",
        ));
    }
    // A session of its own, even if one runs for that project here.
    if to.host.is_none()
        && flag("new")?
        && let Some(path) = &to.path
    {
        let taken: Vec<String> = control::sessions()
            .map_err(mlua::Error::external)?
            .into_iter()
            .map(|s| s.name)
            .collect();
        let root = project::root_of(Path::new(path));
        to.session = Some(project::session_name(&root, &taken));
    }
    state_mut(lua).editor.request_switch(to);
    Ok(())
}
