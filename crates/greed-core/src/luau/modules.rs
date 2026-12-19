//! Plugin environments and `require`, resolved the way Luau's own tools
//! resolve them so `luau-analyze` and `luau-lsp` see what runs:
//!
//! - `require("@greed")` is the editor API; `require("@greed/test")` is the
//!   test API, available in test files.
//! - `require("./x")` loads `x.luau` (or `x/init.luau`) next to the file
//!   doing the require. From an `init.luau`, siblings are `@self/x`.
//!
//! A plugin's files share its globals, and can't require anything outside
//! the plugin's directory.

use std::collections::BTreeMap;
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};

use mlua::chunk::Compiler;
use mlua::{Function, Lua, Table, Value};

use super::capabilities::{self, Grant};
use super::{api, state, state_mut};
use crate::registry::PluginId;

type LuaResult<T> = mlua::Result<T>;

/// Everything needed to run one plugin's code.
#[derive(Clone)]
pub(super) struct Modules {
    owner: PluginId,
    /// The plugin's globals, over the read-only standard library.
    globals: Table,
    greed: Table,
    test: Option<Function>,
    /// The plugin's directory; `None` for inline code, which can only
    /// require `@greed`.
    root: Option<PathBuf>,
    /// Loaded modules, by path.
    loaded: Table,
    /// Sandboxed code, which can require nothing but `@greed`.
    sandboxed: bool,
    /// Config, tests and the REPL, which may change other plugins' modules;
    /// plugins get them read-only.
    trusted: bool,
}

impl Modules {
    pub fn new(
        lua: &Lua,
        owner: &str,
        root: Option<PathBuf>,
        test: Option<Function>,
        grant: &Grant,
    ) -> LuaResult<Self> {
        let globals = lua.create_table()?;
        let meta = lua.create_table()?;
        meta.set("__index", lua.globals())?;
        globals.set_metatable(Some(meta))?;
        globals.set("coroutine", capabilities::coroutine_module(lua)?)?;
        let owner: PluginId = owner.into();
        own_code_only(lua, &globals)?;
        let greed = api::greed_module(lua, &owner)?;
        capabilities::gate(lua, &greed, &owner, grant)?;
        Ok(Self {
            greed,
            owner,
            globals,
            test,
            root,
            loaded: lua.create_table()?,
            sandboxed: false,
            trusted: *grant == Grant::All,
        })
    }

    /// Fresh modules for sandboxed code: no capabilities, none of the parts
    /// of `@greed` that act beyond the buffers' text, and no other plugin to
    /// require, since a plugin's code runs with its own capabilities.
    pub fn sandbox(lua: &Lua) -> LuaResult<Self> {
        let mut modules = Self::new(
            lua,
            capabilities::SANDBOX,
            None,
            None,
            &capabilities::sandbox_grant(),
        )?;
        capabilities::sandbox(lua, &modules.greed, &modules.globals)?;
        modules.sandboxed = true;
        Ok(modules)
    }

    /// The files loaded so far, by path.
    pub fn loaded(&self) -> &Table {
        &self.loaded
    }

    /// These modules with `loaded` as the files loaded so far, to share
    /// them with another plugin's.
    pub fn sharing(mut self, loaded: Table) -> Self {
        self.loaded = loaded;
        self
    }

    /// Runs a file of this plugin, returning what it returns.
    pub fn run_file(&self, lua: &Lua, file: &Path) -> LuaResult<Value> {
        self.load_file(lua, file)
    }

    /// Evaluates inline source, returning its values.
    pub fn eval(&self, lua: &Lua, source: &str, chunk_name: &str) -> LuaResult<mlua::MultiValue> {
        lua.load(source)
            .set_name(chunk_name)
            .set_environment(self.file_env(lua, None)?)
            .eval()
    }

    fn load_file(&self, lua: &Lua, file: &Path) -> LuaResult<Value> {
        let source = std::fs::read_to_string(file)
            .map_err(|err| mlua::Error::runtime(format!("can't read {}: {err}", file.display())))?;
        let relative = self
            .root
            .as_deref()
            .and_then(|root| file.strip_prefix(root).ok())
            .unwrap_or(file);
        let name = format!("{}/{}", self.owner, relative.display());
        state_mut(lua).sources.insert(name.clone(), file.to_owned());
        let env = self.file_env(lua, Some(file))?;
        let compiled = compiled(file, source);
        let chunk = match &compiled {
            Ok(code) => lua.load(&code[..]),
            Err(source) => lua.load(source.as_str()),
        };
        chunk
            .set_name(format!("@{name}"))
            .set_environment(env)
            .eval()
    }

    /// The environment for one file: the plugin's globals, plus a `require`
    /// that resolves relative to that file.
    fn file_env(&self, lua: &Lua, file: Option<&Path>) -> LuaResult<Table> {
        let env = lua.create_table()?;
        let meta = lua.create_table()?;
        meta.set("__index", &self.globals)?;
        meta.set("__newindex", &self.globals)?;
        env.set_metatable(Some(meta))?;

        let modules = self.clone();
        let file = file.map(Path::to_owned);
        env.raw_set(
            "require",
            lua.create_function(move |lua, name: String| {
                modules.require(lua, file.as_deref(), &name)
            })?,
        )?;
        // Code the plugin loads at runtime is named after it and shares this
        // environment, so capabilities, which go by whose code runs, count
        // it as the plugin's whatever name the caller gave.
        let name = format!("@{}/loadstring", self.owner);
        let load = lua.create_function(
            move |lua, (env, source, _): (Table, mlua::LuaString, Value)| {
                let loaded = lua
                    .load(source.as_bytes().to_vec())
                    .set_name(&name)
                    .set_mode(mlua::chunk::ChunkMode::Text)
                    .set_environment(env)
                    .into_function();
                Ok(match loaded {
                    Ok(f) => (Some(f), None),
                    Err(err) => (None, Some(err.to_string())),
                })
            },
        )?;
        env.raw_set("loadstring", bind(lua, load, &env)?)?;
        Ok(env)
    }

    fn require(&self, lua: &Lua, from: Option<&Path>, name: &str) -> LuaResult<Value> {
        match name {
            "@greed" => return Ok(Value::Table(self.greed.clone())),
            _ if self.sandboxed => {
                return Err(capabilities::needs_approval(&format!(
                    "require {name}, whose code has capabilities of its own"
                )));
            }
            "@greed/test" => {
                return self.test.clone().map(Value::Function).ok_or_else(|| {
                    mlua::Error::runtime("@greed/test is only available in test files")
                });
            }
            _ => {}
        }
        if let Some(plugin) = name.strip_prefix('@').filter(|n| !n.starts_with("self/")) {
            let module = state(lua).exports.get(plugin).cloned().ok_or_else(|| {
                mlua::Error::runtime(format!(
                    "can't require {name:?}: add {plugin:?} to `requires` in plugin.toml"
                ))
            })?;
            if *self.owner != *plugin {
                state_mut(lua)
                    .uses
                    .entry(self.owner.clone())
                    .or_default()
                    .insert(plugin.into());
            }
            if self.trusted || *self.owner == *plugin {
                return Ok(module);
            }
            return read_only(lua, module, plugin);
        }
        // Canonical, so a plugin and its tests, loaded from different
        // spellings of its folder, find each other's files.
        let path = self.resolve(from, name)?;
        let canonical = path.canonicalize().unwrap_or_else(|_| path.clone());
        let key = canonical.to_string_lossy();
        if let Some(module) = self.loaded.get::<Option<Value>>(&*key)? {
            return Ok(module);
        }
        let module = self.load_file(lua, &path)?;
        self.loaded.set(&*key, module.clone())?;
        Ok(module)
    }

    /// The file `name` refers to when required from `from`.
    fn resolve(&self, from: Option<&Path>, name: &str) -> LuaResult<PathBuf> {
        let fail = |why: &str| mlua::Error::runtime(format!("can't require {name:?}: {why}"));
        let (Some(root), Some(from)) = (&self.root, from) else {
            return Err(fail("only @greed can be required here"));
        };
        let dir = from.parent().unwrap_or(root);
        let is_init = from.file_name().is_some_and(|f| f == "init.luau");
        let base = if let Some(rest) = name.strip_prefix("@self/") {
            if !is_init {
                return Err(fail("@self is for init.luau; use \"./\" in other files"));
            }
            dir.join(rest)
        } else if name.starts_with("./") || name.starts_with("../") {
            // An init.luau stands for its directory, so "./" means that
            // directory's siblings.
            let dir = if is_init {
                dir.parent().unwrap_or(dir)
            } else {
                dir
            };
            dir.join(name)
        } else {
            return Err(fail(
                "use \"@greed\", \"./file\", or \"@self/file\" from init.luau",
            ));
        };
        let base = normalize(&base);
        if !base.starts_with(root) {
            if let (true, Some(rest)) = (is_init, name.strip_prefix("./")) {
                return Err(fail(&format!(
                    "init.luau stands for its folder, so \"./\" there is outside it; \
                     use \"@self/{rest}\""
                )));
            }
            return Err(fail("it is outside the plugin"));
        }
        let mut file = base.clone().into_os_string();
        file.push(".luau");
        [PathBuf::from(file), base.join("init.luau")]
            .into_iter()
            .find(|p| p.is_file())
            .ok_or_else(|| fail("no such file"))
    }
}

/// Where bytecode is kept between runs, once [`keep_bytecode_in`] says.
static BYTECODE: OnceLock<PathBuf> = OnceLock::new();

/// Keeps the bytecode plugins compile to in `dir`, a folder of its own for
/// this build, so the next start loads it instead of compiling every file
/// again. The `greed` program calls it; tests don't, so they write nothing
/// there.
pub fn keep_bytecode_in(dir: PathBuf) {
    let _ = BYTECODE.set(dir);
}

/// The bytecode for `file`'s `source`, compiled once per process (tests
/// load the same plugins into a fresh editor for every test) and kept on
/// disk if [`keep_bytecode_in`] said where. Like evaluating source, it's
/// the file as an expression if it is one, else as a block. Source that
/// doesn't compile comes back, to load as it is and report what's wrong.
fn compiled(file: &Path, source: String) -> Result<Arc<[u8]>, String> {
    compiled_keeping_in(BYTECODE.get().map(PathBuf::as_path), file, source)
}

/// [`compiled`], keeping bytecode in `dir` if given.
fn compiled_keeping_in(
    dir: Option<&Path>,
    file: &Path,
    source: String,
) -> Result<Arc<[u8]>, String> {
    /// Each file's source as last compiled, and its bytecode.
    type Compiled = BTreeMap<PathBuf, (String, Arc<[u8]>)>;
    static COMPILED: Mutex<Compiled> = Mutex::new(BTreeMap::new());
    let cache = || COMPILED.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some((cached, code)) = cache().get(file)
        && *cached == source
    {
        return Ok(code.clone());
    }
    let kept = dir.map(|dir| dir.join(source_hash(&source)));
    let code: Arc<[u8]> = if let Some(code) = kept.as_ref().and_then(|at| std::fs::read(at).ok()) {
        code.into()
    } else {
        let compiler = Compiler::new();
        let Ok(code) = compiler
            .compile(format!("return {source}"))
            .or_else(|_| compiler.compile(&source))
        else {
            return Err(source);
        };
        if let Some(at) = &kept {
            keep(at, &code);
        }
        code.into()
    };
    cache().insert(file.to_owned(), (source, code.clone()));
    Ok(code)
}

/// The name a file's bytecode is kept under: 128 bits of `SipHash` of its
/// source, a few times faster than SHA-256 on every plugin at every start.
/// The folder is this build's, so the hash only has to agree with itself.
fn source_hash(source: &str) -> String {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let half = |seed: u8| {
        let mut hasher = DefaultHasher::new();
        seed.hash(&mut hasher);
        source.hash(&mut hasher);
        hasher.finish()
    };
    format!("{:016x}{:016x}", half(0), half(1))
}

/// Writes `code` to `at`, beside it first and then renamed into place, so
/// another session starting at the same time never reads half of it. A
/// write that fails only means compiling again next time.
fn keep(at: &Path, code: &[u8]) {
    let Some(dir) = at.parent() else {
        return;
    };
    let partial = at.with_extension(std::process::id().to_string());
    let written = std::fs::create_dir_all(dir)
        .and_then(|()| std::fs::write(&partial, code))
        .and_then(|()| std::fs::rename(&partial, at));
    if written.is_err() {
        let _ = std::fs::remove_file(&partial);
    }
}

/// Takes away `getfenv`/`setfenv`, which reach into another plugin's
/// environment to borrow its `require` and capabilities. `loadstring` is
/// kept, but each file's [`file_env`](Modules::file_env) names what it
/// loads after the plugin, so loaded code can't shed its plugin either.
fn own_code_only(lua: &Lua, globals: &Table) -> LuaResult<()> {
    for name in ["getfenv", "setfenv"] {
        globals.set(
            name,
            lua.create_function(move |_, _: mlua::MultiValue| -> LuaResult<()> {
                Err(mlua::Error::runtime(format!(
                    "{name} isn't available to plugins"
                )))
            })?,
        )?;
    }
    Ok(())
}

/// `f` with `first` passed ahead of its own arguments. The binding is a
/// Luau closure, which the garbage collector looks into: a Rust closure
/// holding `first` would keep it alive for good, and with it whatever it
/// holds, like the function itself when `first` is the table it's in.
fn bind(lua: &Lua, f: Function, first: &Table) -> LuaResult<Function> {
    const BINDER: &str = "greed.bind";
    let binder = if let Some(binder) = lua.named_registry_value::<Option<Function>>(BINDER)? {
        binder
    } else {
        let binder = lua
            .load("local f, first = ...\nreturn function(...) return f(first, ...) end")
            .set_name("=bind")
            .into_function()?;
        lua.set_named_registry_value(BINDER, &binder)?;
        binder
    };
    binder.call((f, first))
}

/// Resolves `.` and `..` without touching the file system.
pub(super) fn normalize(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other),
        }
    }
    out
}

/// Luau returning `view(t, name)`, which makes the read-only view of `t`
/// for `read_only`.
const READ_ONLY_VIEW: &str = r#"
local views = setmetatable({}, { __mode = "kv" })
local function view(t, name)
    local seen = views[t]
    if seen then
        return seen
    end
    local function wrap(value)
        return if type(value) == "table" then view(value, name) else value
    end
    local made = setmetatable({}, {
        __index = function(_, key)
            return wrap(t[key])
        end,
        __newindex = function(_, key, value)
            -- A frozen table takes no writes but through its own
            -- __newindex, like a list only added to.
            if table.isfrozen(t) then
                t[key] = value
                return
            end
            error(`{name}'s module is read-only for other plugins: can't set {tostring(key)}; use the functions it offers`, 2)
        end,
        __iter = function()
            local pairs = {}
            for key, value in t do
                table.insert(pairs, { key, value })
            end
            local i = 0
            return function()
                i += 1
                local pair = pairs[i]
                if pair then
                    return pair[1], wrap(pair[2])
                end
                return nil
            end
        end,
        __len = function()
            return #t
        end,
        __tostring = function()
            return `{name}'s module`
        end,
        __metatable = false,
    })
    views[t] = made
    return made
end
return view
"#;

/// What `require("@name")` gives other plugins: a read-only view of the
/// module. Reads pass through, nested tables as views too, and writes
/// fail. Each table has one view.
fn read_only(lua: &Lua, module: Value, name: &str) -> LuaResult<Value> {
    const KEY: &str = "greed.read_only";
    if !module.is_table() {
        return Ok(module);
    }
    let cached = lua.named_registry_value::<Option<Function>>(KEY)?;
    let view = if let Some(view) = cached {
        view
    } else {
        let view: Function = lua
            .load(READ_ONLY_VIEW)
            .set_name("=greed.read_only")
            .eval()?;
        lua.set_named_registry_value(KEY, &view)?;
        view
    };
    view.call((module, name))
}

/// `t` as a plain table: itself, or for a table with a metatable, like
/// another plugin's module seen through its read-only view, a copy of what
/// iterating it gives.
pub(super) fn plain(lua: &Lua, t: Table) -> LuaResult<Table> {
    const KEY: &str = "greed.plain";
    if t.metatable().is_none() {
        return Ok(t);
    }
    if let Some(copy) = lua.named_registry_value::<Option<Function>>(KEY)? {
        return copy.call(t);
    }
    let copy: Function = lua
        .load("return function(t) local out = {} for k, v in t do out[k] = v end return out end")
        .set_name("=greed.plain")
        .eval()?;
    lua.set_named_registry_value(KEY, &copy)?;
    copy.call(t)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bytecode_is_kept_on_disk_and_read_back_by_its_source() {
        let dir = std::env::temp_dir().join(format!("greed-bytecode-{}", std::process::id()));
        let source = "local answer = 1\nreturn answer";
        let first =
            compiled_keeping_in(Some(&dir), Path::new("/a.luau"), source.to_owned()).unwrap();
        let at = dir.join(source_hash(source));
        assert_eq!(std::fs::read(&at).unwrap(), &first[..], "kept as compiled");
        // Another file with the same source reads what was kept, not
        // compiling it again.
        let other = Compiler::new().compile("return 2").unwrap();
        std::fs::write(&at, &other).unwrap();
        let read =
            compiled_keeping_in(Some(&dir), Path::new("/b.luau"), source.to_owned()).unwrap();
        assert_eq!(&read[..], &other[..]);
        let entries = std::fs::read_dir(&dir).unwrap().count();
        assert_eq!(entries, 1, "nothing partial is left behind");
        std::fs::remove_dir_all(dir).unwrap();
    }
}
