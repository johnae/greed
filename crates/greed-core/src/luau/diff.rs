//! `greed.diff`: line changes between two texts, e.g. to show a new version
//! of a file as changes to review, and `greed.unified`: the same as the
//! unified format diff and patch use, to show or to apply.

use mlua::Lua;

type LuaResult<T> = mlua::Result<T>;

/// `greed.diff(old, new)`: the line changes that turn `old` into `new`, as
/// `{ from, to, text }` with byte offsets into `old`.
pub(super) fn diff_function(lua: &Lua) -> LuaResult<mlua::Function> {
    lua.create_function(|lua, (old, new): (mlua::LuaString, mlua::LuaString)| {
        let (old, new) = (old.to_str()?, new.to_str()?);
        let list = lua.create_table()?;
        for (range, text) in crate::diff::line_changes(&old, &new) {
            let change = lua.create_table()?;
            change.set("from", range.start)?;
            change.set("to", range.end)?;
            change.set("text", text)?;
            list.push(change)?;
        }
        Ok(list)
    })
}

/// `greed.unified(old, new)`: `old` against `new` in the unified format,
/// without the `---`/`+++` header; "" when they are the same.
pub(super) fn unified_function(lua: &Lua) -> LuaResult<mlua::Function> {
    lua.create_function(|_, (old, new): (mlua::LuaString, mlua::LuaString)| {
        let (old, new) = (old.to_str()?, new.to_str()?);
        Ok(crate::diff::unified(&old, &new))
    })
}
