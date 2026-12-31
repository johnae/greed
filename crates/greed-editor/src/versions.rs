//! When the session greed would show runs another greed, a page says so and
//! asks what to do (the versions plugin), in a greed of its own in this
//! terminal or window, and the caller does what's picked.
//!
//! One that speaks another protocol can't be shown: end it and start one of
//! this version, open it with the version it runs, or start one beside it.
//! One of another build can, so there it's about starting it, and the other
//! sessions that are behind, again with this greed (see [`crate::restart`]),
//! or leaving it for now.

use std::path::{Path, PathBuf};

use greed_core::control::{self, Refused};
use greed_core::server::{self, Input, Output};
use serde_json::json;

use crate::ctl::State;
use crate::restart::{Behind, Which};
use crate::{client, host};

type Error = Box<dyn std::error::Error>;

/// What was picked on the page.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Choice {
    /// End the session (losing unsaved changes, if it had any) and start
    /// one of this version in its place.
    End,
    /// Open it with the greed it runs, to save work first.
    Old,
    /// Start a session of this version beside it.
    Beside,
    /// Start every session that's behind again with this greed.
    All,
    /// The same for those where it stops nothing.
    Idle,
    /// Show it as it is.
    Leave,
    Cancel,
}

/// A session of another version, and what's at stake in it.
#[derive(Debug, Clone, Default)]
pub struct Stale {
    pub session: String,
    /// The machine it runs on, if not this one.
    pub host: Option<String>,
    /// The version it runs, if it said.
    pub version: Option<String>,
    pub state: State,
    /// Its project.
    pub root: Option<PathBuf>,
    /// The greed it runs, when that's here to open it with.
    pub greed: Option<PathBuf>,
    /// The sessions of another build on that machine, it among them.
    pub behind: Vec<Behind>,
}

/// The refusal in `err`, if attaching failed because the session runs
/// another version of greed.
pub fn other_version(err: &Error) -> Option<Refused> {
    let refused = err.downcast_ref::<Refused>().or_else(|| {
        err.downcast_ref::<std::io::Error>()?
            .get_ref()?
            .downcast_ref::<Refused>()
    })?;
    refused.other_version.then(|| refused.clone())
}

/// The session `name` on this machine that refused with `refused`: what's
/// unsaved and running in it, its project, and the greed it runs.
pub fn here(name: &str, refused: &Refused) -> Stale {
    let info = control::sessions()
        .unwrap_or_default()
        .into_iter()
        .find(|session| session.name == name);
    let greed = info
        .as_ref()
        .and_then(|info| info.greed.clone().or_else(|| info.pid.and_then(program_of)));
    let mine = std::env::current_exe().ok();
    Stale {
        session: name.to_owned(),
        host: None,
        version: refused.version.clone(),
        state: crate::ctl::state(name).unwrap_or_default(),
        root: info.and_then(|info| info.root),
        greed: greed.filter(|path| path.is_file() && Some(path) != mine.as_ref()),
        behind: crate::restart::behind(Some(name)).unwrap_or_default(),
    }
}

/// The program process `pid` runs, from `ps`, which says so on Linux and
/// macOS alike.
fn program_of(pid: u32) -> Option<PathBuf> {
    let out = std::process::Command::new("ps")
        .args(["-o", "args=", "-p", &pid.to_string()])
        .output()
        .ok()?;
    let args = String::from_utf8_lossy(&out.stdout);
    let program = args.split_whitespace().next()?;
    Path::new(program)
        .is_absolute()
        .then(|| PathBuf::from(program))
}

/// Shows the page for `stale` and gives back what was picked; cancelled if
/// the page was closed some other way.
pub fn ask(stale: &Stale) -> Result<Choice, Error> {
    ask_with(&json!({
        "session": stale.session,
        "host": stale.host,
        "theirs": stale.version,
        "unsaved": stale.state.unsaved,
        "busy": stale.state.busy,
        "old": stale.greed.is_some(),
        "behind": stale.behind,
    }))
}

/// Asks before showing the session `name` whether to start it and the others
/// in `behind` again with this greed.
pub fn ask_behind(name: &str, behind: &[Behind]) -> Result<Choice, Error> {
    ask_with(&json!({ "session": name, "shows": true, "behind": behind }))
}

/// [`ask_behind`] for a session on `host`, to start again with the greed
/// there, of `version` and `build`.
pub fn ask_behind_on(
    host: &str,
    (version, build): (&str, &str),
    name: &str,
    behind: &[Behind],
) -> Result<Choice, Error> {
    ask_with(&json!({
        "session": name,
        "host": host,
        "ours": version,
        "build": build,
        "shows": true,
        "behind": behind,
    }))
}

/// Asks which of `behind` to start again, for `greed restart`; None for none.
pub fn which(behind: &[Behind]) -> Result<Option<Which>, Error> {
    Ok(
        match ask_with(&json!({ "shows": true, "behind": behind }))? {
            Choice::All => Some(Which::All),
            Choice::Idle => Some(Which::Idle),
            _ => None,
        },
    )
}

fn ask_with(info: &serde_json::Value) -> Result<Choice, Error> {
    let dir = std::env::temp_dir().join(format!("greed-versions-{}", std::process::id()));
    std::fs::create_dir_all(&dir)?;
    let answer = dir.join("answer");
    let mut info = info.clone();
    if info["ours"].is_null() {
        info["ours"] = env!("CARGO_PKG_VERSION").into();
        info["build"] = control::build().into();
    }
    info["answer"] = json!(answer);
    let code = format!("require('@versions').ask({})", in_luau(&info));
    run_page("versions-page", code)?;
    let picked = std::fs::read_to_string(&answer).unwrap_or_default();
    let _ = std::fs::remove_dir_all(&dir);
    Ok(match picked.trim() {
        "end" => Choice::End,
        "old" => Choice::Old,
        "beside" => Choice::Beside,
        "all" => Choice::All,
        "idle" => Choice::Idle,
        "leave" => Choice::Leave,
        _ => Choice::Cancel,
    })
}

/// Shows `message`, why greed can't go on, on a page in a greed of its own:
/// the window has no terminal to say it in. Returns once it's closed.
pub fn tell(message: &str) -> Result<(), Error> {
    let code = format!("require('@versions').tell({})", in_luau(&message.into()));
    run_page("versions-error", code)
}

/// `value` as Luau code. Names in it can come from another machine, and none
/// may end the string and go on as code: a `]=` only ever is in a JSON
/// string, where it can be spelled otherwise.
pub fn in_luau(value: &serde_json::Value) -> String {
    let json = value.to_string().replace("]=", "\\u005d=");
    format!("require('@greed').json.decode([==[{json}]==])")
}

/// Runs `code` as the plugin `name` in a greed of its own here, until its
/// page is closed.
fn run_page(name: &'static str, code: String) -> Result<(), Error> {
    let conn = server::spawn(move || {
        let host = host(None, None, None)?;
        host.load_str(name, &code)?;
        Ok(host)
    });
    // Closing the window lets the editor go, as for any other.
    if matches!(client::run(&conn.input, &conn.output)?, Output::Detached) {
        let _ = conn.input.send(Input::Quit);
    }
    conn.server.join().map_err(|_| "the editor crashed")??;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_name_cant_end_the_string_its_in() {
        let name = "a]==]) evil()--";
        let code = in_luau(&json!({ "unsaved": [name], "busy": [] }));
        let inside = code
            .strip_prefix("require('@greed').json.decode([==[")
            .and_then(|rest| rest.strip_suffix("]==])"))
            .unwrap();
        assert!(!inside.contains("]=="), "{inside}");
        let read: serde_json::Value = serde_json::from_str(inside).unwrap();
        assert_eq!(read["unsaved"][0], name);
    }
}
