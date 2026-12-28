//! `greed.project`: the project the session is for, a folder.

use std::path::PathBuf;

use mlua::{Lua, Table};

use super::arity::NoArgs;
use super::{state, state_mut};

pub(super) fn module(lua: &Lua) -> mlua::Result<Table> {
    let project = lua.create_table()?;
    project.set(
        "current",
        lua.create_function(|lua, NoArgs| {
            let table = lua.create_table()?;
            table.set("root", state(lua).editor.project_root().to_string_lossy())?;
            Ok(table)
        })?,
    )?;
    project.set(
        "set_root",
        lua.create_function(|lua, root: String| {
            state_mut(lua).editor.set_project_root(PathBuf::from(root));
            Ok(())
        })?,
    )?;
    Ok(project)
}
