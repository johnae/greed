//! Sessions go on with the greed they were started with, so after an upgrade
//! (or to try another build) the running ones are behind. This finds them
//! and starts them again with this greed, with what they had open: from the
//! page [`crate::versions`] shows when you'd attach to one, here or over
//! `greed ssh`, and as `greed restart`.
//!
//! Unsaved changes are never lost: a session with some stays as it is.
//! Services hold nothing of yours that isn't on disk, so nobody is asked
//! about them: they follow once no session of another build is left to use
//! them.

use std::path::PathBuf;
use std::time::{Duration, Instant};

use greed_core::control::{self, SessionInfo};
use greed_core::starting::{StartedFrom, spawn_server};
use serde::{Deserialize, Serialize};

use crate::ctl::{self, State};
use crate::versions;

type Error = Box<dyn std::error::Error>;

/// How long a session gets to say what's open in it. One that's stuck
/// doesn't hold up the others.
const ANSWER: Duration = Duration::from_secs(5);

/// How long a session gets to end once told to.
const ENDING: Duration = Duration::from_secs(10);

/// How long this greed gets to start in a session's place.
const STARTING: Duration = Duration::from_secs(30);

/// A running session of another build.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Behind {
    pub name: String,
    /// The version it runs, if it said.
    pub version: Option<String>,
    pub build: Option<String>,
    /// Whether it said what's open in it. One that doesn't may be stuck.
    pub answers: bool,
    pub unsaved: Vec<String>,
    /// What's running in it that starting it again stops.
    pub busy: Vec<String>,
    /// What's running in it that goes on.
    #[serde(default)]
    pub keeps: Vec<String>,
}

impl Behind {
    fn new(info: &SessionInfo) -> Self {
        let state = ctl::state_within(&info.name, ANSWER).ok();
        let answers = state.is_some();
        let State {
            unsaved,
            busy: mut keeps,
            stops,
        } = state.unwrap_or_default();
        // One of each, as two terminals may run the same.
        for what in &stops {
            if let Some(at) = keeps.iter().position(|one| one == what) {
                keeps.remove(at);
            }
        }
        Self {
            name: info.name.clone(),
            version: info.version.clone(),
            build: info.build.clone(),
            answers,
            unsaved,
            busy: stops,
            keeps,
        }
    }

    /// Whether nothing is lost or stopped by starting it again.
    pub fn idle(&self) -> bool {
        self.answers && self.unsaved.is_empty() && self.busy.is_empty()
    }
}

/// Which sessions to start again.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Which {
    All,
    /// Those where it stops nothing.
    Idle,
    Named(Vec<String>),
}

/// How starting the sessions again went.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Done {
    pub restarted: Vec<String>,
    /// The ones that stay as they were, each with why.
    pub stayed: Vec<String>,
}

/// Whether the session runs another build than this greed.
fn another_build(info: &SessionInfo) -> bool {
    info.build.as_deref().is_some_and(|b| b != control::build())
}

/// Whether `theirs` is a later version than `ours`, both like "0.6.1". A
/// build of the same version doesn't say which is later.
fn later(theirs: &str, ours: &str) -> bool {
    let numbers = |version: &str| -> Vec<u64> {
        version
            .split(['.', '-'])
            .map_while(|part| part.parse().ok())
            .collect()
    };
    numbers(theirs) > numbers(ours)
}

/// Whether the session runs a later version than this greed, which is no
/// reason to start it again with this one.
fn runs_later(info: &SessionInfo) -> bool {
    let ours = env!("CARGO_PKG_VERSION");
    info.version.as_deref().is_some_and(|v| later(v, ours))
}

/// The running sessions of another build, not a later version, that aren't
/// services, by name, with `also` first, whatever it is. Each is asked at
/// once what's open.
pub fn behind(also: Option<&str>) -> Result<Vec<Behind>, Error> {
    let mut found: Vec<SessionInfo> = control::sessions()?
        .into_iter()
        .filter(|info| {
            another_build(info)
                && (also == Some(info.name.as_str())
                    || (info.service().is_none() && !runs_later(info)))
        })
        .collect();
    found.sort_by_key(|info| (also != Some(info.name.as_str()), info.name.clone()));
    Ok(std::thread::scope(|scope| {
        let asked: Vec<_> = found
            .iter()
            .map(|info| scope.spawn(|| Behind::new(info)))
            .collect();
        asked
            .into_iter()
            .filter_map(|thread| thread.join().ok())
            .collect()
    }))
}

/// What to ask before showing the session `name`: the sessions of another
/// build, it first. None when there's nothing to ask: it runs this build, a
/// later version, or you said to leave it. With `others` the rest of the
/// machine's sessions are reason enough to ask, as on first reaching it over
/// ssh, whether or not `name` runs yet.
pub fn before_showing(name: &str, others: bool) -> Option<Vec<Behind>> {
    let asks: Vec<SessionInfo> = control::sessions()
        .ok()?
        .into_iter()
        .filter(|info| {
            (info.name == name || (others && info.service().is_none()))
                && another_build(info)
                && !runs_later(info)
                && !left(info, false)
        })
        .collect();
    if asks.is_empty() {
        return None;
    }
    // One with unsaved changes can't start again, which is said once, and
    // asked about once they're saved.
    behind(Some(name)).ok().filter(|found| {
        asks.iter().any(|info| {
            found
                .iter()
                .any(|one| one.name == info.name && (one.unsaved.is_empty() || !left(info, true)))
        })
    })
}

/// The file that says which session you left as it is, and for which build
/// of greed, so it's asked once.
fn left_file(name: &str) -> PathBuf {
    control::sessions_dir().join(format!("{name}.left"))
}

/// What that file says of `info`, left with `unsaved` changes or none.
fn left_mark(info: &SessionInfo, unsaved: bool) -> String {
    let unsaved = if unsaved { " unsaved" } else { "" };
    format!(
        "{} {}{unsaved}",
        info.pid.unwrap_or_default(),
        control::build()
    )
}

fn left(info: &SessionInfo, unsaved: bool) -> bool {
    std::fs::read_to_string(left_file(&info.name))
        .is_ok_and(|said| said == left_mark(info, unsaved))
}

/// Remembers that the session `name`, or without one every session of
/// another build, stays with the greed it runs, for as long as it does and
/// you use this build. One with unsaved changes had to, so that only holds
/// until they're saved.
pub fn leave(name: Option<&str>) -> Result<(), Error> {
    let found = behind(name)?;
    for info in control::sessions()? {
        if another_build(&info) && name.is_none_or(|name| info.name == name) {
            let unsaved = found
                .iter()
                .any(|one| one.name == info.name && !one.unsaved.is_empty());
            std::fs::write(left_file(&info.name), left_mark(&info, unsaved))?;
        }
    }
    Ok(())
}

/// Starts `which` sessions of another build again with this greed (one named
/// also when it runs this build), then the services, if no session of
/// another build is left.
pub fn restart(which: &Which, from: StartedFrom) -> Result<Done, Error> {
    let mut done = Done::default();
    let sessions = control::sessions()?;
    let chosen: Vec<Behind> = match which {
        Which::Named(names) => names
            .iter()
            .map(|name| {
                sessions
                    .iter()
                    .find(|info| info.name == *name)
                    .map(Behind::new)
                    .ok_or_else(|| format!("no session called {name} is running"))
            })
            .collect::<Result<_, _>>()?,
        Which::All => behind(None)?,
        Which::Idle => behind(None)?.into_iter().filter(Behind::idle).collect(),
    };
    let inside = crate::session::inside();
    for session in chosen {
        let name = &session.name;
        let why = if inside.as_ref() == Some(name) {
            Some("you're in it: detach first".to_owned())
        } else if !session.unsaved.is_empty() {
            Some(format!(
                "it has unsaved changes in {}",
                session.unsaved.join(", ")
            ))
        } else {
            let info = sessions.iter().find(|info| info.name == *name);
            again(name, info, from).err().map(|err| err.to_string())
        };
        match why {
            Some(why) => done.stayed.push(format!("{name} stays as it is: {why}")),
            None => done.restarted.push(name.clone()),
        }
    }
    done.stayed.extend(services());
    Ok(done)
}

/// Starts the session `name` again with this greed, for the same project and
/// with what it had open. This one takes its place if it can, so what runs
/// in its terminals goes on; otherwise it ends first.
fn again(name: &str, info: Option<&SessionInfo>, from: StartedFrom) -> Result<(), Error> {
    let _ = std::fs::remove_file(left_file(name));
    if take_place(name, info.and_then(|info| info.build.as_deref()))? {
        return Ok(());
    }
    end(name, info.and_then(|info| info.pid))?;
    control::set_restore();
    spawn_server(name, info.and_then(|info| info.root.as_deref()), from)?;
    Ok(())
}

/// Has this greed take the place of the session `name`, which runs `build`,
/// and waits until it answers. False when the session can't do that, as one
/// of an older greed.
fn take_place(name: &str, build: Option<&str>) -> Result<bool, Error> {
    let program = greed_core::starting::program()?;
    let Some(program) = program.to_str() else {
        return Ok(false);
    };
    match ctl::hand_over(name, program, ENDING) {
        Ok(true) => {}
        Ok(false) => return Ok(false),
        // Stuck: ending it says what to do.
        Err(err) if timed_out(&err) => return Ok(false),
        Err(err) => return Err(err),
    }
    let deadline = Instant::now() + STARTING;
    let mut went = false;
    while Instant::now() < deadline {
        match control::sessions()?.iter().find(|info| info.name == name) {
            Some(info)
                if info.build.as_deref() == Some(control::build())
                    && (went || info.build.as_deref() != build) =>
            {
                return Ok(true);
            }
            Some(_) if went => {
                return Err(
                    "this greed didn't start in its place, so it goes on with its own".into(),
                );
            }
            Some(_) => {}
            None => went = true,
        }
        std::thread::sleep(Duration::from_millis(5));
    }
    Err(format!(
        "it ended, and this greed didn't start in its place: {} says why",
        greed_core::starting::log_path(name).display()
    )
    .into())
}

/// Ends the session `name`, process `pid`, unless something in it is unsaved.
fn end(name: &str, pid: Option<u32>) -> Result<(), Error> {
    let stuck = || match pid {
        Some(pid) => format!("it doesn't end; kill {pid} ends it, and it opens as it was"),
        None => "it doesn't end".to_owned(),
    };
    match ctl::quit_within(name, ENDING) {
        Err(err) if timed_out(&err) => return Err(stuck().into()),
        other => other?,
    }
    if gone(name)? {
        Ok(())
    } else {
        Err(stuck().into())
    }
}

/// Waits until the session `name`, told to quit, has gone: false if it
/// still runs after [`ENDING`].
pub fn gone(name: &str) -> Result<bool, Error> {
    let deadline = Instant::now() + ENDING;
    while running(name)? {
        if Instant::now() > deadline {
            return Ok(false);
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    Ok(true)
}

fn timed_out(err: &Error) -> bool {
    use std::io::ErrorKind::{TimedOut, WouldBlock};
    err.downcast_ref::<std::io::Error>()
        .is_some_and(|err| matches!(err.kind(), TimedOut | WouldBlock))
}

/// Starts the services of another build again with this greed, unless a
/// session of another build still uses them; with no session left at all
/// they only end. The ones that couldn't be, with why.
fn services() -> Vec<String> {
    let Ok(sessions) = control::sessions() else {
        return Vec::new();
    };
    let (services, projects): (Vec<_>, Vec<_>) =
        sessions.iter().partition(|info| info.service().is_some());
    if projects.iter().any(|info| another_build(info)) {
        return Vec::new();
    }
    services
        .into_iter()
        .filter(|info| another_build(info))
        .filter_map(|info| {
            let went = end(&info.name, info.pid).and_then(|()| {
                if projects.is_empty() || running(&info.name)? {
                    return Ok(());
                }
                match spawn_server(&info.name, None, StartedFrom::Here) {
                    // A session that uses it was quicker.
                    Err(_) if running(&info.name)? => Ok(()),
                    other => other.map(|_| ()).map_err(Into::into),
                }
            });
            let err = went.err()?;
            Some(format!("{} stays as it is: {err}", info.name))
        })
        .collect()
}

fn running(name: &str) -> Result<bool, Error> {
    Ok(ctl::live_sessions()?.iter().any(|live| live == name))
}

const USAGE: &str = "usage: greed restart [--idle | --all | NAME...]\n       \
    starts running sessions again with this greed, with what they had open: asks which without\n       \
    arguments; --idle those where nothing stops, --all every one of another build, or those named.\n       \
    One with unsaved changes stays as it is";

/// `greed restart`. `--for-ssh`, first, is how `greed ssh` runs it on the
/// other machine: it only says what stays as it was. With `--leave` after
/// it, and maybe a session, those of another build aren't asked about again.
pub fn command(args: &[String]) -> Result<(), Error> {
    let (for_ssh, args) = match args {
        [flag, rest @ ..] if flag == "--for-ssh" => (true, rest),
        _ => (false, args),
    };
    let from = if for_ssh {
        StartedFrom::Away {
            ssh_forwards: false,
        }
    } else {
        StartedFrom::Here
    };
    let which = match args {
        [flag, name @ ..] if for_ssh && flag == "--leave" => {
            return leave(name.first().map(String::as_str));
        }
        [] => {
            let found = behind(None)?;
            if found.is_empty() {
                let stayed = services();
                let or_later = if control::sessions()?.iter().any(runs_later) {
                    " or a later version"
                } else {
                    ""
                };
                println!(
                    "every session runs this greed (build {}){or_later}",
                    control::build()
                );
                for line in stayed {
                    println!("{line}");
                }
                return Ok(());
            }
            match versions::which(&found)? {
                Some(which) => which,
                None => return Ok(()),
            }
        }
        [flag] if flag == "--all" => Which::All,
        [flag] if flag == "--idle" => Which::Idle,
        names if names.iter().all(|name| !name.starts_with('-')) => Which::Named(names.to_vec()),
        _ => return Err(USAGE.into()),
    };
    let done = restart(&which, from)?;
    if !for_ssh {
        for name in &done.restarted {
            println!("{name} started again");
        }
        if done == Done::default() {
            println!("nothing to start again");
        }
    }
    for line in &done.stayed {
        println!("{line}");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_later_version_is_told_by_its_numbers() {
        assert!(later("0.6.1", "0.6.0"));
        assert!(later("0.10.0", "0.9.9"));
        assert!(later("1.0.0", "0.9.9"));
        assert!(!later("0.6.0", "0.6.0"));
        assert!(!later("0.5.9", "0.6.0"));
        assert!(!later("what", "0.6.0"));
    }

    #[test]
    fn a_session_is_idle_when_it_says_nothing_is_open_or_running() {
        let quiet = Behind {
            answers: true,
            ..Behind::default()
        };
        assert!(quiet.idle());
        assert!(!Behind::default().idle(), "it didn't answer");
        let some = || vec!["x".to_owned()];
        let busy = Behind {
            busy: some(),
            ..quiet.clone()
        };
        let unsaved = Behind {
            unsaved: some(),
            ..quiet
        };
        assert!(!busy.idle() && !unsaved.idle());
    }
}
