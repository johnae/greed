//! Running scripts apart from Greed: `greed.isolate` for text someone else
//! wrote (a ui block, from an agent or a file), and `greed.limited` for
//! calling what such a script hands back.
//!
//! An isolated script has Luau's own libraries and the names it's given, and
//! nothing else: no `require`, no `loadstring`, no way to look into another
//! function or a metatable. So what it can do is what the functions it's
//! given do. It counts as nobody's code for capabilities; those functions
//! run as the plugin that made them, which should check what they're asked.

use std::time::Duration;

use mlua::chunk::Compiler;
use mlua::{Function, Lua, MultiValue, Table, Value};

use super::deadline;

type LuaResult<T> = mlua::Result<T>;

/// What a script's code is called in errors: `script:3: ...`.
const NAME: &str = "=script";

/// The libraries scripts share. Whole ones are Luau's own, read-only.
const LIBRARIES: &[&str] = &["string", "table", "math", "bit32", "utf8"];

/// What scripts get of `os`: the time, nothing of the system's.
const OS: &[&str] = &["clock", "date", "difftime", "time"];

/// The functions scripts get. Not here on purpose: `require`, `loadstring`,
/// `getfenv` and `setfenv`, `getmetatable` (which would reach the metatables
/// of what it's given), `newproxy`, `coroutine`, `debug` and `print`.
const FUNCTIONS: &[&str] = &[
    "assert",
    "error",
    "ipairs",
    "next",
    "pairs",
    "pcall",
    "rawequal",
    "rawget",
    "rawlen",
    "rawset",
    "select",
    "setmetatable",
    "tonumber",
    "tostring",
    "type",
    "typeof",
    "unpack",
    "xpcall",
];

/// How long a call may work when it isn't said, in ms.
const LIMIT_MS: u64 = 100;

/// How much a call may add to Luau's memory, garbage included: a script
/// building a gigabyte of text fails, rather than Greed.
const MEMORY: usize = 256 * 1024 * 1024;

/// Adds `greed.isolate` and `greed.limited` to `greed`.
pub(super) fn add_functions(lua: &Lua, greed: &Table) -> LuaResult<()> {
    greed.set("isolate", isolate_function(lua)?)?;
    greed.set("limited", limited_function(lua)?)
}

/// `greed.isolate(source)`: the script as a function of the names it's given
/// and how long it may work, which runs it and returns as `greed.limited`
/// does; or nil and what's wrong with the source.
fn isolate_function(lua: &Lua) -> LuaResult<Function> {
    let globals = lua.globals();
    let libraries = lua.create_table()?;
    for &name in LIBRARIES.iter().chain(FUNCTIONS) {
        libraries.set(name, globals.get::<Value>(name)?)?;
    }
    let os: Table = globals.get("os")?;
    let clock = lua.create_table()?;
    for &name in OS {
        clock.set(name, os.get::<Value>(name)?)?;
    }
    clock.set_readonly(true);
    libraries.set("os", clock)?;
    libraries.set_readonly(true);

    lua.create_function(move |lua, source: mlua::LuaString| {
        let code = match Compiler::new().compile(source.as_bytes()) {
            Ok(code) => code,
            Err(err) => {
                // The compiler starts at the line, as it knows no name.
                let said = message(&Value::Error(Box::new(err)));
                return Ok((None, Some(format!("script:{said}"))));
            }
        };
        let libraries = libraries.clone();
        let run = lua.create_function(move |lua, (given, ms): (Table, Option<u64>)| {
            // Its own globals each time: what one run sets, the next doesn't
            // see.
            let env = lua.create_table()?;
            for names in [&libraries, &given] {
                for pair in names.pairs::<Value, Value>() {
                    let (name, value) = pair?;
                    env.raw_set(name, value)?;
                }
            }
            let script = lua
                .load(&code[..])
                .set_name(NAME)
                .set_mode(mlua::chunk::ChunkMode::Binary)
                .set_environment(env)
                .into_function()?;
            limited(lua, ms, script, MultiValue::new())
        })?;
        Ok((Some(run), None))
    })
}

/// `greed.limited(ms, f, ...)`: calls `f`, which can't wait, for at most
/// `ms` of work. Returns true and what it returns, or false and the error as
/// text.
fn limited_function(lua: &Lua) -> LuaResult<Function> {
    lua.create_function(|lua, (ms, f, args): (Option<u64>, Function, MultiValue)| {
        limited(lua, ms, f, args)
    })
}

/// Calls `f` with `args`, stopped once it has worked for `ms` or taken
/// [`MEMORY`], the budget of the call around it as it was after. It never gets
/// longer than that budget, so it's no way out of it.
fn limited(lua: &Lua, ms: Option<u64>, f: Function, mut args: MultiValue) -> LuaResult<MultiValue> {
    // Unoptimised builds are several times slower, as for `BUDGET`.
    let slower = if cfg!(debug_assertions) { 5 } else { 1 };
    let asked = Duration::from_millis(ms.unwrap_or(LIMIT_MS).max(1).saturating_mul(slower));
    let pcall: Function = lua.globals().get("pcall")?;
    args.push_front(Value::Function(f));

    let before = {
        let deadline = deadline(lua);
        let budget = asked.min(deadline.budget.get());
        let before = (
            deadline.at.get(),
            deadline.worked.get(),
            deadline.slice.take(),
            deadline.budget.replace(budget),
        );
        deadline.start();
        before
    };
    let memory = lua.set_memory_limit(lua.used_memory() + MEMORY);
    let called = pcall.call::<MultiValue>(args);
    if let Ok(limit) = memory {
        lua.set_memory_limit(limit)?;
    }
    {
        let deadline = deadline(lua);
        deadline.at.set(before.0);
        deadline.worked.set(before.1);
        deadline.slice.set(before.2);
        deadline.budget.set(before.3);
    }

    let error = match called {
        Ok(results) if matches!(results.front(), Some(Value::Boolean(true))) => {
            return Ok(results);
        }
        Ok(mut results) => {
            results.pop_front();
            message(&results.pop_front().unwrap_or(Value::Nil))
        }
        Err(err) => message(&Value::Error(Box::new(err))),
    };
    let failed = [
        Value::Boolean(false),
        Value::String(lua.create_string(error)?),
    ];
    Ok(MultiValue::from_iter(failed))
}

/// An error as one line of text: what was raised, without where Greed's own
/// code was.
fn message(error: &Value) -> String {
    let err = match error {
        Value::Error(err) => err,
        Value::String(text) => return text.to_string_lossy(),
        // Never its `__tostring`, which would run past the limit.
        other => return format!("a {} raised as an error", other.type_name()),
    };
    let mut err = &**err;
    while let mlua::Error::CallbackError { cause, .. } = err {
        err = cause;
    }
    match err {
        mlua::Error::SyntaxError { message, .. }
        | mlua::Error::RuntimeError(message)
        | mlua::Error::MemoryError(message) => {
            message.lines().next().unwrap_or_default().to_owned()
        }
        other => other
            .to_string()
            .lines()
            .next()
            .unwrap_or_default()
            .to_owned(),
    }
}
