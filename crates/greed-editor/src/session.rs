//! Running the editor as a session that outlives its terminal, like zellij
//! or tmux: `greed serve` runs it headless, `greed attach` shows it, plain
//! `greed` starts one in the background and attaches, and `greed ssh` shows a
//! session on another machine through `greed bridge` running there.

use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use greed_core::SwitchTo;
use greed_core::control::{self, Attachment, Opening};
use greed_core::luau::Replacement;
use greed_core::project;
use greed_core::server::{self, Input, Output};
use greed_core::session_log;
use greed_core::starting::{
    AGENT_ENV, OWN_AGENT_ENV, StartedFrom, log_path, path_in_env, restore_flags, session_for,
    spawn_server,
};
use greed_core::terminal::handover::{self, Left};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::install::Ready;
use crate::link;
use crate::restart::{self, Behind, Which};
use crate::versions::{self, Choice, Stale};
use crate::{client, ctl, host};

type Error = Box<dyn std::error::Error>;

/// `greed serve`: runs the editor with no terminal until something quits it.
/// A service's session works from a folder of its own, wherever it was
/// started from.
pub fn serve(name: &str, path: Option<&Path>, left: Option<Left>) -> Result<(), Error> {
    let target = absolute(path)?;
    let root = match control::service_of(name) {
        Some(service) => {
            let root = control::service_root(service).ok_or("no data folder for services")?;
            std::fs::create_dir_all(&root)?;
            root
        }
        None => project::root_of(&target),
    };
    // The session works from its project's root, so paths in it are short.
    std::env::set_current_dir(&root)?;
    // A file that isn't there yet opens empty, to be written there.
    let file = (path.is_some() && !target.is_dir()).then_some(target);
    session_log::turn_on();
    session_log::note(format_args!(
        "started the session {name} for {}, greed {} (pid {})",
        root.display(),
        env!("CARGO_PKG_VERSION"),
        std::process::id()
    ));
    note_ending_signals();
    let mut session = control::listen(name, Some(&root))?;
    if let Some(agent) = path_in_env(AGENT_ENV)
        && let Err(err) = session.serve_ssh_agent(&agent, path_in_env(OWN_AGENT_ENV))
    {
        eprintln!("greed: programs in this session won't reach an ssh agent: {err}");
    }
    let requests = session.sender().clone();
    let conn = server::spawn_with_session(
        move || host(file.as_deref(), Some(requests), left),
        Some(session),
    );
    // Nothing is drawn until a client attaches and says how big it is.
    let ended: Result<(), Error> = match conn.server.join() {
        Ok(done) => done.map_err(Error::from),
        Err(_) => Err("the editor crashed".into()),
    };
    if ended.is_ok()
        && let Ok(replacement) = conn.replacement.try_recv()
    {
        return Err(replace(name, replacement));
    }
    match &ended {
        Ok(()) => session_log::note("ended: the editor quit"),
        Err(err) => session_log::note(format_args!("ended: {err}")),
    }
    ended
}

/// The flag `greed serve --session NAME` has when it takes the place of the
/// session that runs it.
pub const TAKING_OVER: &str = "--taking-over";

/// Runs another greed in place of this one, which has ended the session
/// `name`, with the terminals it keeps. If that one doesn't start, this one
/// does again, so what runs in them goes on either way. Returns only when
/// neither did.
fn replace(name: &str, replacement: Replacement) -> Error {
    use std::os::unix::process::CommandExt;
    let Replacement { program, terminals } = replacement;
    if let Err(err) = handover::give(terminals) {
        session_log::note(format_args!("ended: can't hand the terminals over: {err}"));
        return err.into();
    }
    let run = |program: &Path| {
        session_log::note(format_args!("{} takes over", program.display()));
        let err = std::process::Command::new(program)
            .args(["serve", "--session", name, TAKING_OVER, "--restore"])
            .exec();
        session_log::note(format_args!("{} didn't start: {err}", program.display()));
        err
    };
    let err = run(&program);
    match greed_core::starting::program() {
        Ok(me) => run(&me).into(),
        Err(_) => err.into(),
    }
}

/// `greed serve` in the place of the session `name`, which ran this and
/// left its terminals.
pub fn take_over(name: &str) -> Result<(), Error> {
    // Before anything is started from here.
    let left = handover::receive_all()?;
    serve(name, None, Some(left))
}

/// Writes to the log when the session is told to end with SIGHUP or
/// SIGTERM, then ends as the signal would have ended it anyway.
fn note_ending_signals() {
    use signal_hook::consts::{SIGHUP, SIGTERM};
    let Ok(mut signals) = signal_hook::iterator::Signals::new([SIGHUP, SIGTERM]) else {
        return;
    };
    let _ = std::thread::Builder::new()
        .name("greed-signals".into())
        .spawn(move || {
            if let Some(signal) = signals.forever().next() {
                let name = if signal == SIGHUP {
                    "SIGHUP"
                } else {
                    "SIGTERM"
                };
                session_log::note(format_args!("ended: told to by {name}"));
                let _ = signal_hook::low_level::emulate_default_handler(signal);
            }
        });
}

/// `path` made absolute, or the current directory.
fn absolute(path: Option<&Path>) -> Result<PathBuf, Error> {
    let cwd = std::env::current_dir()?;
    Ok(match path {
        Some(path) => cwd.join(path),
        None => cwd,
    })
}

/// Which session `path` (or the current directory) belongs to: `name` if
/// given, else the one running for its project, else a new name for that
/// project. Returns the name, whether it's running, and the path.
fn find_session(name: Option<&str>, path: Option<&Path>) -> Result<(String, bool, PathBuf), Error> {
    let target = absolute(path)?;
    if let Some(name) = name {
        let is_running = control::sessions()?.iter().any(|s| s.name == name);
        return Ok((name.to_owned(), is_running, target));
    }
    let (name, running) = session_for(&target)?;
    Ok((name, running, target))
}

/// A name for another session for `path`'s project, beside any running for
/// it: the project's name, or that with `-2`, `-3`, ... after it.
pub fn new_name(path: Option<&Path>) -> Result<String, Error> {
    let root = project::root_of(&absolute(path)?);
    let names: Vec<String> = control::sessions()?.into_iter().map(|s| s.name).collect();
    Ok(project::session_name(&root, &names))
}

/// `greed attach`: shows the session called `name` (or the only one running)
/// in this terminal until it quits or lets this terminal go.
pub fn attach(name: Option<&str>) -> Result<(), Error> {
    let name = match name
        .map(str::to_owned)
        .or_else(|| std::env::var("GREED_SESSION").ok())
    {
        Some(name) => name,
        None => ctl::only_session("name one")?,
    };
    if inside().as_deref() == Some(name.as_str()) {
        return Err(format!(
            "this terminal is in session {name}; attaching to it here would show it inside itself"
        )
        .into());
    }
    follow(name, None, Opening::Nothing)
}

/// The session whose terminal this runs in (`$GREED_TERMINAL`), if it's
/// still running.
pub fn inside() -> Option<String> {
    let name = std::env::var("GREED_TERMINAL")
        .ok()
        .filter(|name| !name.is_empty())?;
    ctl::live_sessions().ok()?.contains(&name).then_some(name)
}

/// `greed [FILE]` in a terminal of session `name`: opens the file in that
/// session instead of starting another editor inside it.
pub fn open_inside(name: &str, path: Option<&Path>) -> Result<(), Error> {
    let Some(path) = path else {
        return Err(format!(
            "this terminal is in Greed already (session {name}); greed FILE opens a file there"
        )
        .into());
    };
    let path = absolute(Some(path))?;
    if path.is_dir() {
        return Err(format!(
            "this terminal is in Greed already (session {name}); :session {} goes to that folder's project",
            path.display()
        )
        .into());
    }
    let result = ctl::connect_to(Some(name))?
        .call(
            "tools/call",
            &json!({ "name": "open", "arguments": { "path": path } }),
        )?
        .map_err(std::io::Error::other)?;
    if result["isError"].as_bool() == Some(true) {
        return Err(format!("couldn't open {}: {}", path.display(), result["content"]).into());
    }
    Ok(())
}

/// Shows the session called `name` in this terminal, asking it to open
/// `open`, and follows the client wherever it goes from there.
fn follow(name: String, open: Option<PathBuf>, opening: Opening) -> Result<(), Error> {
    travel(Next::Here { name, open }, opening)
}

/// A session this client showed: on this machine, or on `host`. A session
/// on another machine whose greed doesn't say its name is that machine's
/// default one.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Place {
    host: Option<String>,
    session: Option<String>,
}

/// How many places the client remembers for going back.
const TRAIL: usize = 20;

/// Where the client goes next.
enum Next {
    /// The session `name` here, asked to open `open`.
    Here { name: String, open: Option<PathBuf> },
    /// The session `to` points at on `host`, or with `new` another beside
    /// the one there.
    There {
        host: String,
        to: SwitchTo,
        new: bool,
    },
}

/// What `greed ssh` needs for one machine: found once per visit.
struct Machine {
    host: String,
    config: Option<String>,
    greed: String,
    /// What to say about that greed once a session there shows.
    note: Option<String>,
    agent: Option<PathBuf>,
    /// Whether you were asked about the sessions of another build there, or
    /// didn't need to be: once per visit.
    settled: bool,
}

impl Machine {
    fn reach(host: &str) -> Result<Self, Error> {
        crate::client::show(&format!("connecting to {host}…"));
        let config = bring_config(host);
        let Ready { greed, note } = remote_greed(host)?;
        Ok(Self {
            host: host.to_owned(),
            config,
            greed,
            note,
            agent: relays_agent(host),
            settled: false,
        })
    }
}

/// Shows sessions in this terminal or window, starting with `next`, and
/// follows the client to wherever it switches, here or on other machines,
/// keeping where it was so it can go back, until a session quits or lets it
/// go. A terminal or shell (`opening`) is asked for once, not again after a
/// switch.
fn travel(mut next: Next, mut opening: Opening) -> Result<(), Error> {
    let mut trail: Vec<Place> = Vec::new();
    let mut machine: Option<Machine> = None;
    // What to say once the next session shows, like why it didn't go back.
    let mut problem: Option<String> = None;
    // How many times in a row the connection to another machine went or
    // couldn't be made again, while it's tried again.
    let mut tries: u32 = 0;
    loop {
        let (place, ended) = match &mut next {
            Next::Here { name, open } => {
                let stayed = settle_behind(name)?;
                problem = both(problem, stayed);
                let Some(Attachment { reader, writer, .. }) =
                    attach_here(name, open.as_deref(), opening)?
                else {
                    return Ok(());
                };
                // Coming back to a machine finds it again, bringing your
                // config as it is then.
                machine = None;
                set_away(None);
                let place = Place {
                    host: None,
                    session: Some(name.clone()),
                };
                let Some(ended) = show(reader, writer, false, None, problem.take(), false)? else {
                    eprintln!(
                        "greed: the session {name} ended without saying so; its log may say why: {}",
                        log_path(name).display()
                    );
                    return Ok(());
                };
                (place, ended)
            }
            Next::There { host, to, new } => {
                if machine.as_ref().is_none_or(|m| m.host != *host) {
                    machine = Some(Machine::reach(host)?);
                }
                let there = machine.as_mut().expect("just reached");
                // The note stays until a session shows: another greed there may
                // need asking about first.
                let saying = both(problem.clone(), there.note.clone());
                set_away(Some(host.clone()));
                match ssh_once(there, to, opening, *new, saying, tries > 0) {
                    Ok((session, Some(ended))) => {
                        tries = 0;
                        there.note = None;
                        let place = Place {
                            host: Some(host.clone()),
                            session: session.or_else(|| to.session.clone()),
                        };
                        (place, ended)
                    }
                    // The connection went: the same session again, after a
                    // while, until it's back or you stop it.
                    Ok((session, None)) => {
                        to.session = session.or_else(|| to.session.take());
                        *new = false;
                        wait_to_retry(host, &mut tries, &mut problem);
                        continue;
                    }
                    Err(err) if tries > 0 && !another_greed(&err) => {
                        eprintln!("greed: can't reach {host} yet: {err}");
                        wait_to_retry(host, &mut tries, &mut problem);
                        continue;
                    }
                    Err(err) => match settle_there(host, &there.greed, err)? {
                        Some(settled) => {
                            *new = settled.beside;
                            to.session = settled.session.or_else(|| to.session.take());
                            problem = both(problem, settled.stayed);
                            continue;
                        }
                        None => return Ok(()),
                    },
                }
            }
        };
        opening = Opening::Nothing;
        // Each place once, the latest last, so going back twice comes back.
        trail.retain(|p| *p != place);
        trail.push(place.clone());
        if trail.len() > TRAIL {
            trail.remove(0);
        }
        next = match ended {
            Output::Switch(to) => {
                let (to, said) = where_to(to, &place, &mut trail)?;
                problem = said;
                to
            }
            Output::Detached => {
                say_detached(&place);
                return Ok(());
            }
            Output::Exit
            | Output::Frame(_)
            | Output::Delta(_)
            | Output::Image(_)
            | Output::Scene(_)
            | Output::Clipboard(_)
            | Output::ReadClipboardImage(_)
            | Output::SshAgentRequest(..)
            | Output::HomeStatus(_)
            | Output::OpenLink(..)
            | Output::Notify(_)
            | Output::Ping
            | Output::Lost => return Ok(()),
        };
    }
}

/// Attaches to the session `name` here, asking it to open `open` and
/// `opening`. When another version of greed runs it, you say what to do:
/// `name` becomes the session beside it to attach to instead, or None when
/// you'd rather stop.
fn attach_here(
    name: &mut String,
    open: Option<&Path>,
    opening: Opening,
) -> Result<Option<Attachment>, Error> {
    loop {
        let attached = ctl::connect_to(Some(name))?.attach_opening(client::kind(), open, opening);
        let err: Error = match attached {
            Ok(attachment) => return Ok(Some(attachment)),
            Err(err) => err.into(),
        };
        let Some(refused) = versions::other_version(&err) else {
            return Err(err);
        };
        match settle(name, &refused, open)? {
            Some(beside) => *name = beside,
            None => return Ok(None),
        }
    }
}

/// Waits before trying a connection to `host` again, the `tries`th time,
/// saying so the first time; what to say once it's back goes in `problem`.
fn wait_to_retry(host: &str, tries: &mut u32, problem: &mut Option<String>) {
    if *tries == 0 {
        eprintln!("greed: lost the connection to {host}; trying again (ctrl-c stops)");
    }
    *tries += 1;
    *problem = Some(format!("back on {host} after losing the connection"));
    std::thread::sleep(retry_after(*tries));
}

/// Says how to come back to `place` after letting it go.
fn say_detached(place: &Place) {
    match (&place.host, &place.session) {
        (Some(host), _) => println!("detached; greed ssh {host} comes back"),
        (None, Some(name)) => println!("detached; greed attach {name} comes back"),
        (None, None) => println!("detached"),
    }
}

/// How often a heartbeat checks whether the session is still heard from,
/// so a machine waking from sleep notices within about this long.
const CHECK_EVERY: Duration = Duration::from_secs(1);

/// The tries made a second apart before waiting longer: a network coming
/// back after sleep takes a few seconds.
const QUICK_TRIES: u32 = 20;

/// Whether a session with a heartbeat last heard from `awake` ago, counting
/// only time this machine was awake, and `wall` ago by the clock, is gone.
/// A machine that slept longer than [`control::HEARTBEAT_LOST`] was let go
/// by the session meanwhile, so it knows at once on waking.
fn gone(awake: Duration, wall: Duration) -> bool {
    awake > control::HEARTBEAT_LOST || wall > control::HEARTBEAT_LOST
}

/// Milliseconds since 1970 by the wall clock.
fn wall_millis() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX))
}

/// How long to wait before trying a lost connection again for the
/// `tries`th time: a second for the first [`QUICK_TRIES`], then longer each
/// time, up to half a minute.
fn retry_after(tries: u32) -> Duration {
    match tries.checked_sub(QUICK_TRIES) {
        None | Some(0) => Duration::from_secs(1),
        Some(later) => Duration::from_secs(1 << later.min(5)).min(Duration::from_secs(30)),
    }
}

/// Where a switch `to` from `here` goes, with the places the client has been
/// (`trail`, each once, ending with `here`): back to the latest before it,
/// home to the session on this machine it was on last (or the one for this
/// folder), to another machine, or to a session on the same machine as
/// `here`. Also what to tell the user there, as when there's nowhere to go
/// back to.
fn where_to(
    to: SwitchTo,
    here: &Place,
    trail: &mut Vec<Place>,
) -> Result<(Next, Option<String>), Error> {
    // A session here that has ended since is passed over; one on another
    // machine is found (or started) there.
    let live = ctl::live_sessions()?;
    let go = |place: &Place| -> Option<Next> {
        match (&place.host, &place.session) {
            (Some(host), session) => Some(Next::There {
                host: host.clone(),
                to: SwitchTo {
                    session: session.clone(),
                    ..SwitchTo::default()
                },
                new: false,
            }),
            (None, Some(name)) if live.contains(name) => Some(Next::Here {
                name: name.clone(),
                open: None,
            }),
            (None, _) => None,
        }
    };
    if to.back {
        // The latest place before this one; sessions here that ended since
        // are forgotten.
        while trail.len() > 1 {
            let before = trail[trail.len() - 2].clone();
            if let Some(next) = go(&before) {
                return Ok((next, None));
            }
            trail.remove(trail.len() - 2);
        }
        let stay = go(here).ok_or("the session ended")?;
        return Ok((stay, Some("nowhere to go back to".to_owned())));
    }
    if to.home {
        // A session named on this machine, if it runs.
        if let Some(name) = to.session.filter(|name| live.contains(name)) {
            return Ok((Next::Here { name, open: None }, None));
        }
        let last_here = trail.iter().rev().filter(|p| p.host.is_none()).find_map(go);
        if let Some(next) = last_here {
            return Ok((next, None));
        }
        let (name, open) = resolve(&SwitchTo::default())?;
        return Ok((Next::Here { name, open }, None));
    }
    // Anywhere else is on the machine named, or on the one shown.
    if let Some(host) = to.host.clone().or_else(|| here.host.clone()) {
        let to = SwitchTo { host: None, ..to };
        return Ok((
            Next::There {
                host,
                to,
                new: false,
            },
            None,
        ));
    }
    let (name, open) = resolve(&to)?;
    Ok((Next::Here { name, open }, None))
}

/// Asks what to do about the session `name` here, which another version
/// of greed runs (`refused` says which), and does it: the session to
/// attach to then, or None to stop. Opening it with that version replaces
/// this process, which asks it to open `open` too.
fn settle(
    name: &str,
    refused: &control::Refused,
    open: Option<&Path>,
) -> Result<Option<String>, Error> {
    let stale = versions::here(name, refused);
    let choice = versions::ask(&stale)?;
    match choice {
        // In its place when that greed can, so what runs in it goes on.
        Choice::End if stale.state.unsaved.is_empty() => {
            let done = restart::restart(&Which::Named(vec![name.to_owned()]), StartedFrom::Here)?;
            match done.stayed.first() {
                Some(why) if done.restarted.is_empty() => Err(why.as_str().into()),
                _ => Ok(Some(name.to_owned())),
            }
        }
        Choice::End => {
            ctl::quit(Some(name), true)?;
            if !restart::gone(name)? {
                return Err(format!("the session {name} didn't end").into());
            }
            // It was quit only to start again with this version.
            control::set_restore();
            spawn_server(name, stale.root.as_deref(), StartedFrom::Here)?;
            Ok(Some(name.to_owned()))
        }
        Choice::Beside => {
            let beside = new_name(stale.root.as_deref())?;
            spawn_server(&beside, stale.root.as_deref(), StartedFrom::Here)?;
            Ok(Some(beside))
        }
        Choice::Old => {
            use std::os::unix::process::CommandExt;
            let greed = stale
                .greed
                .ok_or("that version of greed isn't here any more")?;
            Err(other_greed(&greed, name, open, client::kind() == "gui")
                .exec()
                .into())
        }
        Choice::All | Choice::Idle => {
            for line in restart::restart(&which_of(choice, name), StartedFrom::Here)?.stayed {
                client::say(&line);
            }
            Ok(Some(name.to_owned()))
        }
        Choice::Leave | Choice::Cancel => Ok(None),
    }
}

/// The sessions `choice` starts again, picked as the session `name` was
/// about to be shown.
fn which_of(choice: Choice, name: &str) -> Which {
    match choice {
        Choice::All => Which::All,
        Choice::Idle => Which::Idle,
        _ => Which::Named(vec![name.to_owned()]),
    }
}

/// Before showing the session `name` here: when it runs another build, asks
/// whether to start it, and others that do, again with this greed, and does
/// it. What to say of the ones that stayed as they were.
fn settle_behind(name: &str) -> Result<Option<String>, Error> {
    let Some(behind) = restart::before_showing(name, false) else {
        return Ok(None);
    };
    let choice = versions::ask_behind(name, &behind)?;
    let stayed = match choice {
        Choice::Leave | Choice::Cancel => Vec::new(),
        _ => restart::restart(&which_of(choice, name), StartedFrom::Here)?.stayed,
    };
    // Asked once, whatever came of it: about this one, when it was picked.
    restart::leave((choice == Choice::End).then_some(name))?;
    Ok(said(&stayed))
}

/// What there is to say of `one` and `other`.
fn both(one: Option<String>, other: Option<String>) -> Option<String> {
    let lines: Vec<String> = [one, other].into_iter().flatten().collect();
    said(&lines)
}

/// `lines` as one to say, if there are any.
fn said(lines: &[String]) -> Option<String> {
    (!lines.is_empty()).then(|| lines.join("; "))
}

/// The session `greed ssh` would show, or others on that machine, run
/// another build than this greed: the bridge says so rather than attach,
/// when the client can ask what to do.
#[derive(Debug, Serialize, Deserialize)]
struct BehindThere {
    session: String,
    /// The greed they'd start again with, the bridge's.
    version: String,
    build: String,
    behind: Vec<Behind>,
}

impl std::fmt::Display for BehindThere {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "the session {} runs another build of greed",
            self.session
        )
    }
}

impl std::error::Error for BehindThere {}

/// The error code of a bridge's answer that says [`BehindThere`].
const BEHIND: i64 = -32002;

/// Whether `err` says another greed runs the session on the other machine,
/// which is for you to say what to do about.
fn another_greed(err: &Error) -> bool {
    versions::other_version(err).is_some() || err.is::<BehindThere>()
}

/// How to attach again after asking about another greed there: to a session
/// beside the one there, or to `session` if it was named, and what to say
/// of the ones that stayed as they were.
#[derive(Default)]
struct Settled {
    beside: bool,
    session: Option<String>,
    stayed: Option<String>,
}

/// Asks what to do when attaching on `host` failed with `err` because
/// another greed runs the session, and does it there with `greed`, this
/// one there. None to stop; any other error is given back.
fn settle_there(host: &str, greed: &str, err: Error) -> Result<Option<Settled>, Error> {
    if let Some(refused) = versions::other_version(&err) {
        let beside = settle_remote(host, greed, &refused)?;
        return Ok(beside.map(|beside| Settled {
            beside,
            ..Settled::default()
        }));
    }
    let asked = err.downcast::<BehindThere>()?;
    let stayed = settle_behind_there(host, greed, &asked)?;
    Ok(Some(Settled {
        beside: false,
        session: Some(asked.session),
        stayed,
    }))
}

/// [`settle_behind`] for the session on `host`, done there with `greed`, this
/// build there.
fn settle_behind_there(
    host: &str,
    greed: &str,
    asked: &BehindThere,
) -> Result<Option<String>, Error> {
    let name = &asked.session;
    let there = |args: &str| -> Result<String, Error> {
        remote_run(host, &format!("{} restart --for-ssh {args}", quote(greed)))
    };
    let choice =
        versions::ask_behind_on(host, (&asked.version, &asked.build), name, &asked.behind)?;
    let stayed = match choice {
        Choice::Leave | Choice::Cancel => String::new(),
        Choice::All => there("--all")?,
        Choice::Idle => there("--idle")?,
        _ => there(&quote(name))?,
    };
    // As in [`settle_behind`].
    if choice == Choice::End {
        there(&format!("--leave {}", quote(name)))?;
    } else {
        there("--leave")?;
    }
    let stayed: Vec<String> = stayed.lines().map(str::to_owned).collect();
    Ok(said(&stayed))
}

/// The command for `greed`, another version, to show session `name`,
/// opening `open` there, in a window with `gui`.
fn other_greed(greed: &Path, name: &str, open: Option<&Path>, gui: bool) -> Command {
    let mut command = Command::new(greed);
    // Every version takes `--session NAME FILE`; `attach` takes no file.
    match open {
        Some(open) => command.args(["--session", name]).arg(open),
        None => command.args(["attach", name]),
    };
    if gui {
        command.arg("--gui");
    }
    command
}

/// The session `to` points at, started if it isn't running, and what to
/// ask it to open.
fn resolve(to: &SwitchTo) -> Result<(String, Option<PathBuf>), Error> {
    if let Some(name) = &to.session {
        if !ctl::live_sessions()?.contains(name) {
            spawn_server(name, to.path.as_deref().map(Path::new), StartedFrom::Here)?;
        }
        return Ok((name.clone(), None));
    }
    let (name, running, target) = find_session(None, to.path.as_deref().map(Path::new))?;
    if running {
        Ok((name, Some(target)))
    } else {
        spawn_server(&name, Some(&target), StartedFrom::Here)?;
        Ok((name, None))
    }
}

/// The machine of the session shown, when it's another one.
static AWAY: Mutex<Option<String>> = Mutex::new(None);

fn set_away(host: Option<String>) {
    *AWAY.lock().unwrap_or_else(PoisonError::into_inner) = host;
}

/// Opens `to` in a window of its own, for a window that stays on its
/// session: another `greed --gui`, attached to the session `to` names or
/// to the project's (started if need be), or over `greed ssh`. Without a
/// host, it's on the machine of the session shown.
pub fn open_window(to: SwitchTo) {
    let away = AWAY.lock().unwrap_or_else(PoisonError::into_inner).clone();
    std::thread::spawn(move || {
        let mut args = vec!["--gui".to_owned()];
        if let Some(host) = to.host.clone().or(away) {
            args.extend(["ssh".to_owned(), host]);
            if let Some(name) = to.session {
                args.extend(["--session".to_owned(), name]);
            }
            args.extend(to.path);
        } else {
            match resolve(&to) {
                Ok((name, _)) => args.extend(["attach".to_owned(), name]),
                Err(err) => {
                    eprintln!("greed: can't open another window: {err}");
                    return;
                }
            }
        }
        let Ok(program) = greed_core::starting::program() else {
            return;
        };
        // Started from a terminal in a session, it would open in that one.
        let started = Command::new(program)
            .args(&args)
            .env_remove("GREED_SESSION")
            .env_remove("GREED_TERMINAL")
            .stdin(Stdio::null())
            .spawn();
        match started {
            // Waited for, so it doesn't linger once it ends.
            Ok(mut child) => {
                let _ = child.wait();
            }
            Err(err) => eprintln!("greed: can't open another window: {err}"),
        }
    });
}

/// Milliseconds since `started`.
fn millis_since(started: Instant) -> u64 {
    u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX)
}

/// Shows an attached session in this terminal: input goes to `writer` and
/// frames come from `reader`, one JSON message per line, from a session on
/// another machine with `remote`. The session's requests for your ssh agent
/// go to `agent`, the one this client relays. `problem` goes on its status
/// line. With `heartbeat`, as the session agreed to as this client
/// attached, both say they're there every few seconds. Returns how it
/// ended, or None when the connection went without the session saying so:
/// it closed, or with a heartbeat, nothing came for a while.
fn show(
    reader: impl BufRead + Send + 'static,
    mut writer: impl Write + Send + 'static,
    remote: bool,
    agent: Option<PathBuf>,
    problem: Option<String>,
    heartbeat: bool,
) -> Result<Option<Output>, Error> {
    client::set_remote(remote);
    let (input, inputs) = crossbeam_channel::unbounded::<Input>();
    if let Some(problem) = problem {
        let _ = input.send(Input::Problem(problem));
    }
    let (outputs, output) = crossbeam_channel::unbounded::<Output>();
    std::thread::spawn(move || {
        for message in inputs {
            let Ok(line) = serde_json::to_string(&message) else {
                continue;
            };
            if writeln!(writer, "{line}")
                .and_then(|()| writer.flush())
                .is_err()
            {
                return;
            }
        }
    });
    // When the session was last heard from, and whether the connection
    // went without it saying how things ended.
    // Heard by both clocks: the steady one stops while the machine sleeps,
    // the wall clock doesn't.
    let started = Instant::now();
    let heard = Arc::new(AtomicU64::new(0));
    let heard_wall = Arc::new(AtomicU64::new(wall_millis()));
    let lost = Arc::new(AtomicBool::new(false));
    // Whether this run is over, for the heartbeat to stop.
    let over = Arc::new(AtomicBool::new(false));
    if heartbeat {
        let (input, outputs, heard, heard_wall, lost, over) = (
            input.clone(),
            outputs.clone(),
            heard.clone(),
            heard_wall.clone(),
            lost.clone(),
            over.clone(),
        );
        std::thread::spawn(move || {
            let mut pinged = Instant::now();
            while !over.load(Ordering::Relaxed) {
                std::thread::sleep(CHECK_EVERY);
                let awake = millis_since(started).saturating_sub(heard.load(Ordering::Relaxed));
                let wall = wall_millis().saturating_sub(heard_wall.load(Ordering::Relaxed));
                if gone(Duration::from_millis(awake), Duration::from_millis(wall)) {
                    lost.store(true, Ordering::Relaxed);
                    let _ = outputs.send(Output::Lost);
                    return;
                }
                if pinged.elapsed() >= control::HEARTBEAT {
                    pinged = Instant::now();
                    if input.send(Input::Ping).is_err() {
                        return;
                    }
                }
            }
        });
    }
    let replies = input.clone();
    // Whether the agent's last failure was said, so a burst of requests
    // says it once, and again only after it answered in between.
    let failure_said = Arc::new(AtomicBool::new(false));
    let reading_lost = lost.clone();
    std::thread::spawn(move || {
        // Whether the session said how this ends, before the connection did.
        let mut said_end = false;
        for line in reader.lines() {
            let Ok(line) = line else { break };
            heard.store(millis_since(started), Ordering::Relaxed);
            heard_wall.store(wall_millis(), Ordering::Relaxed);
            // One this client can't read, as from a newer session, is left
            // out; a frame or delta left out makes the next delta not fit,
            // and the client asks for a whole frame.
            let message = match serde_json::from_str::<Output>(&line) {
                Ok(Output::Ping) => continue,
                Ok(message) => message,
                Err(err) => {
                    let said = format!("couldn't read a message from the session: {err}");
                    let _ = replies.send(Input::Log(said));
                    continue;
                }
            };
            let Some(message) = answer_here(message, agent.as_ref(), &replies, &failure_said)
            else {
                continue;
            };
            said_end |= message.ends();
            if outputs.send(message).is_err() {
                return;
            }
        }
        if !said_end {
            reading_lost.store(true, Ordering::Relaxed);
            let _ = outputs.send(Output::Lost);
        }
    });
    let ended = crate::client::run(&input, &output);
    over.store(true, Ordering::Relaxed);
    let ended = ended?;
    Ok(if lost.load(Ordering::Relaxed) {
        None
    } else {
        Some(ended)
    })
}

/// Opens the web or mail link `link` with this machine's opener, for a
/// session elsewhere; anything else (a file, a program's own scheme) it
/// won't, whoever asks.
fn open_here(link: &str) -> Result<(), String> {
    let scheme = link.split_once(':').map(|(s, _)| s.to_ascii_lowercase());
    if !matches!(scheme.as_deref(), Some("http" | "https" | "mailto")) {
        return Err(format!("only web and mail links open here, not {link}"));
    }
    let opener = if cfg!(target_os = "macos") {
        "open"
    } else {
        "xdg-open"
    };
    let done = std::process::Command::new(opener)
        .arg(link)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::piped())
        .output()
        .map_err(|err| format!("can't run {opener}: {err}"))?;
    if done.status.success() {
        Ok(())
    } else {
        Err(String::from_utf8_lossy(&done.stderr).trim().to_owned())
    }
}

/// Answers what the session asks this client to find out on its own
/// machine, off the reading thread, sending the answer on `replies`: a
/// request for your ssh agent (to `agent`; `failure_said` keeps a burst of
/// failures to one word on the status line), or what the hub here says.
/// Gives back any other message, for the client.
fn answer_here(
    message: Output,
    agent: Option<&PathBuf>,
    replies: &crossbeam_channel::Sender<Input>,
    failure_said: &Arc<AtomicBool>,
) -> Option<Output> {
    match message {
        Output::HomeStatus(id) => {
            let replies = replies.clone();
            std::thread::spawn(move || {
                let status = ctl::hub()
                    .ok()
                    .and_then(|hub| control::status_of(&hub, control::STATUS_WAIT).ok());
                let _ = replies.send(Input::HomeStatus(id, status));
            });
            None
        }
        Output::OpenLink(id, link) => {
            let replies = replies.clone();
            std::thread::spawn(move || {
                let _ = replies.send(Input::LinkOpened(id, open_here(&link).err()));
            });
            None
        }
        // A key touch can take a while.
        Output::SshAgentRequest(id, body) => {
            let (agent, replies, failure_said) =
                (agent.cloned(), replies.clone(), failure_said.clone());
            std::thread::spawn(move || {
                let answer = greed_core::ssh_agent::ask_base64(agent.as_deref(), &body);
                // Why it failed goes on the status line, rather than only
                // "agent refused operation" in the program.
                match &answer {
                    Ok(_) => failure_said.store(false, Ordering::Relaxed),
                    Err(why) if !failure_said.swap(true, Ordering::Relaxed) => {
                        let _ = replies.send(Input::Problem(why.clone()));
                    }
                    Err(_) => {}
                }
                let _ = replies.send(Input::SshAgentReply(id, answer.ok()));
            });
            None
        }
        other => Some(other),
    }
}

/// Tells a `greed --fresh` that the session `name` is already running, so
/// it keeps what it has open.
fn fresh_does_nothing(name: &str) {
    if control::fresh() {
        eprintln!(
            "greed: the session {name} is running, so --fresh does nothing; quit it first, or start another with --new"
        );
    }
}

/// Plain `greed`: attaches to the session for `path`'s project (or the one
/// called `name`), starting it in the background if it isn't running.
pub fn start(name: Option<&str>, path: Option<&Path>, opening: Opening) -> Result<(), Error> {
    let (name, running, target) = find_session(name, path)?;
    // A running session opens what was asked for; a new one starts with it.
    let open = if running {
        fresh_does_nothing(&name);
        path.map(|_| target)
    } else {
        spawn_server(&name, Some(&target), StartedFrom::Here)
            .map_err(|err| format!("{err} (GREED_NO_SESSION=1 runs it in this terminal)"))?;
        None
    };
    follow(name, open, opening)
}

/// `greed bridge`, run on the machine a session is on: connects this
/// process's input and output to the session called `name`, or to the one
/// for `path`'s project, starting it if it isn't running. What comes
/// through is passed on as it is; the client on the other end attaches.
pub fn bridge(name: Option<&str>, path: Option<&Path>) -> Result<(), Error> {
    let (name, running, target) = find_session(name, path)?;
    let mut stdin = BufReader::new(std::io::stdin());
    // The client attaches through us: say it's over ssh, and ask a running
    // session to open the path along the way, since only this end knows
    // what it means.
    let mut first = String::new();
    stdin.read_line(&mut first)?;
    let mut attach: Value = serde_json::from_str(&first)?;
    let params = attach
        .as_object_mut()
        .map(|a| a.entry("params").or_insert_with(|| json!({})))
        .and_then(Value::as_object_mut)
        .ok_or_else(|| std::io::Error::other("the first message isn't an attach request"))?;
    params.insert("remote".into(), Value::Bool(true));
    // An older greed doesn't say.
    let ssh_forwards = params.get("ssh_forwards") != Some(&Value::Bool(false));
    let asks = |what: &str| params.get(what) == Some(&Value::Bool(true));
    if asks("asks_behind")
        && let Some(behind) = restart::before_showing(&name, asks("asks_others"))
    {
        let behind = BehindThere {
            version: env!("CARGO_PKG_VERSION").to_owned(),
            build: control::build().to_owned(),
            session: name,
            behind,
        };
        let answer = json!({
            "jsonrpc": "2.0",
            "id": attach["id"],
            "error": { "code": BEHIND, "message": behind.to_string(), "data": behind },
        });
        println!("{answer}");
        return Ok(());
    }
    if running {
        fresh_does_nothing(&name);
        if path.is_some() {
            params.insert("open".into(), Value::from(target.to_string_lossy()));
        }
    } else {
        spawn_server(&name, Some(&target), StartedFrom::Away { ssh_forwards })?;
    }
    let first = format!("{attach}\n");
    let asked = std::env::var_os(link::ASK).is_some();
    let (rest, output) = link::bridge(stdin, std::io::stdout(), asked)?;
    let input = std::io::Cursor::new(first.into_bytes()).chain(rest);
    ctl::connect_to(Some(&name))?.pipe(input, output)?;
    Ok(())
}

/// `greed ssh`: shows a session on `host`, through `greed bridge` run there
/// over ssh, starting one if none is running, or with `new` another one
/// beside it, and follows the client wherever it goes from there.
/// `$GREED_SSH` replaces the ssh command and `$GREED_REMOTE` the greed on
/// the other end.
pub fn ssh(
    host: &str,
    name: Option<&str>,
    file: Option<&str>,
    opening: Opening,
    new: bool,
) -> Result<(), Error> {
    let to = SwitchTo {
        session: name.map(str::to_owned),
        path: file.map(str::to_owned),
        ..SwitchTo::default()
    };
    travel(
        Next::There {
            host: host.to_owned(),
            to,
            new,
        },
        opening,
    )
}

/// Asks what to do about the session on `host` that another version of
/// greed runs (`refused` says which), and does it there with `greed`, this
/// version's greed on `host`: whether to attach again with a new session
/// beside it (true) or in its place (false), or None to stop. Opening it
/// with its own version isn't offered: that greed isn't here.
fn settle_remote(
    host: &str,
    greed: &str,
    refused: &control::Refused,
) -> Result<Option<bool>, Error> {
    let name = refused
        .session
        .clone()
        .ok_or("the session there didn't say its name")?;
    let open_there = remote_run(
        host,
        &format!("{} ctl state {}", quote(greed), quote(&name)),
    )
    .ok()
    .and_then(|out| serde_json::from_str::<Value>(out.trim()).ok())
    .map(|value| ctl::State::from_json(&value))
    .unwrap_or_default();
    let stale = Stale {
        session: name.clone(),
        host: Some(host.to_owned()),
        version: refused.version.clone(),
        state: open_there,
        root: None,
        greed: None,
        behind: Vec::new(),
    };
    match versions::ask(&stale)? {
        Choice::End => {
            let what = if stale.state.unsaved.is_empty() {
                "restart --for-ssh"
            } else {
                "ctl quit --force"
            };
            remote_run(host, &format!("{} {what} {}", quote(greed), quote(&name)))?;
            // The bridge starts it again with this version, restored.
            control::set_restore();
            Ok(Some(false))
        }
        Choice::Beside => Ok(Some(true)),
        _ => Ok(None),
    }
}

/// Runs `line` on `host` with its shell, giving back what it printed; its
/// errors show here.
fn remote_run(host: &str, line: &str) -> Result<String, Error> {
    let mut out = Vec::new();
    remote_run_into(host, line, &mut std::io::empty(), &mut out)?;
    Ok(String::from_utf8_lossy(&out).into_owned())
}

/// [`remote_run`], for a line that reads all of `from` before it prints
/// anything, passing what it prints on to `out` as it comes.
fn remote_run_into(
    host: &str,
    line: &str,
    from: &mut impl std::io::Read,
    out: &mut impl Write,
) -> Result<(), Error> {
    let (mut child, mut input, mut output) = remote(host, line)?;
    // One that ended before reading it all says why itself.
    let _ = std::io::copy(from, &mut input);
    // The shell there ends after the line once its input does.
    drop(input);
    std::io::copy(&mut output, out)?;
    if !child.wait()?.success() {
        return Err(format!("{line} failed on {host}").into());
    }
    Ok(())
}

/// Whether ssh may ask anything (a password, a new host key): not for
/// `greed ssh HOST ctl`, which programs run.
static NO_QUESTIONS: AtomicBool = AtomicBool::new(false);

/// `greed ssh HOST ctl ARGS`: `greed ctl ARGS` on `host`, with the greed
/// `greed ssh` uses there (put there if it isn't), printing what it prints
/// as it does. ssh asks nothing, so it fails rather than waits when it
/// would have to, as a program like a hub following another machine needs.
pub fn ssh_ctl(host: &str, args: &[String]) -> Result<(), Error> {
    NO_QUESTIONS.store(true, Ordering::Relaxed);
    let greed = remote_greed(host)?.greed;
    let mut line = format!("exec {} ctl", quote(&greed));
    for arg in args {
        line.push(' ');
        line.push_str(&quote(arg));
    }
    let out = &mut std::io::stdout().lock();
    if crate::ctl::reads_input(args) {
        remote_run_into(host, &line, &mut std::io::stdin().lock(), out)
    } else {
        remote_run_into(host, &line, &mut std::io::empty(), out)
    }
}

/// The greed to run on `host`: `$GREED_REMOTE`, or this version, put there
/// if it isn't (see [`crate::install`]).
fn remote_greed(host: &str) -> Result<Ready, Error> {
    match std::env::var("GREED_REMOTE") {
        Ok(greed) => Ok(Ready::as_asked(greed)),
        Err(_) => crate::install::ensure(host),
    }
}

/// Your config, copied to `host` (see [`send_config`]), or `None` with a
/// word on why when it couldn't be.
fn bring_config(host: &str) -> Option<String> {
    send_config(host).unwrap_or_else(|err| {
        crate::client::say(&format!(
            "couldn't bring your config to {host}, going on without it: {err}"
        ));
        None
    })
}

/// The ssh agent `greed ssh` relays to the session on `host`, when your ssh
/// config forwards one there, as `ssh -G` reads it: the one `ForwardAgent`
/// names or, when it's only `yes`, `SSH_AUTH_SOCK` if it answers, else the `IdentityAgent` your config
/// names for the host if that does. A shell can keep a socket that's gone,
/// like a terminal's whose window closed. With neither answering it's still
/// `SSH_AUTH_SOCK`, so the session can say why requests fail.
fn relays_agent(host: &str) -> Option<PathBuf> {
    if host.starts_with('-') {
        return None;
    }
    let out = ssh_command()
        .args(["-G", host])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()
        .filter(|out| out.status.success())?;
    let config = String::from_utf8_lossy(&out.stdout);
    let setting = |name: &str| {
        config.lines().find_map(|line| {
            let (key, value) = line.trim().split_once(' ')?;
            key.eq_ignore_ascii_case(name)
                .then(|| value.trim().to_owned())
        })
    };
    // A socket as ssh config has them: a path, or `$NAME` for a variable.
    let socket = |v: String| match (v.strip_prefix('$'), v.strip_prefix("~/")) {
        (Some(name), _) => path_in_env(name),
        (_, Some(rest)) => path_in_env("HOME").map(|home| home.join(rest)),
        _ => Some(PathBuf::from(v)),
    };
    let forwards = setting("forwardagent").filter(|v| !v.eq_ignore_ascii_case("no"))?;
    if !forwards.eq_ignore_ascii_case("yes") {
        return socket(forwards);
    }
    let local = path_in_env("SSH_AUTH_SOCK");
    if local.as_deref().is_some_and(greed_core::ssh_agent::answers) {
        return local;
    }
    let named = setting("identityagent")
        .filter(|v| !v.eq_ignore_ascii_case("none") && !v.eq_ignore_ascii_case("SSH_AUTH_SOCK"))
        .and_then(socket);
    named
        .filter(|path| greed_core::ssh_agent::answers(path))
        .or(local)
}

/// Shows the session `to` points at on `machine` until it ends, lets go or
/// switches; returns the session's name, when its greed says it, and which
/// of those it was, or None when the connection went without the session
/// saying so. With an agent to relay, an ssh agent's socket here, it
/// relays that agent to the session. `problem` goes on its status line once it shows.
/// Coming back after a lost connection (`again`), ssh gives up connecting
/// sooner, to try again.
fn ssh_once(
    machine: &mut Machine,
    to: &SwitchTo,
    opening: Opening,
    new: bool,
    problem: Option<String>,
    again: bool,
) -> Result<(Option<String>, Option<Output>), Error> {
    let others = !std::mem::replace(&mut machine.settled, true) && !new;
    let Machine {
        host,
        config,
        greed,
        agent,
        ..
    } = machine;
    let line = bridge_command(greed, to, config.as_deref(), new);
    let attach_failed = |err: Error| -> Error {
        // Another greed there is for the caller to ask about.
        if another_greed(&err) {
            return err;
        }
        format!("couldn't attach on {host}: {err}").into()
    };
    let mut options: Vec<&str> = Vec::new();
    if again {
        options.extend(["-o", "ConnectTimeout=15"]);
    }
    let (mut child, writer, reader) = remote_with(host, &options, &line).map_err(attach_failed)?;
    let (session, heartbeat, reader, writer) = handshake(
        reader,
        writer,
        to.session.as_deref(),
        opening,
        agent.is_some(),
        others,
    )
    .map_err(|err| {
        // Not ssh's own end (255), which says why itself.
        if err.is::<Closed>()
            && let Ok(status) = child.wait()
            && status.code() != Some(255)
        {
            return format!("{greed} on {host} ended without an answer ({status})").into();
        }
        attach_failed(err)
    })?;
    remember_host(host);
    let ended = show(reader, writer, true, agent.clone(), problem, heartbeat)?;
    // The session lives on the other end, so closing ssh loses nothing,
    // and the bridge there goes when its input does.
    let _ = child.kill();
    let _ = child.wait();
    Ok((session, ended))
}

/// Notes in Greed's data folder that you reached `host` now (`ssh-hosts`:
/// JSON, each host with when, in seconds since 1970), so this machine's hub
/// follows the hub there; the hub plugin reads it. Not noted if it can't be.
fn remember_host(host: &str) {
    let Some(data) = greed_core::dirs::dir(greed_core::dirs::Kind::Data) else {
        return;
    };
    let file = data.join("ssh-hosts");
    let mut hosts: serde_json::Map<String, Value> = std::fs::read_to_string(&file)
        .ok()
        .and_then(|text| serde_json::from_str(&text).ok())
        .unwrap_or_default();
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |since| since.as_secs());
    hosts.insert(host.to_owned(), now.into());
    let _ = std::fs::create_dir_all(&data);
    let _ = std::fs::write(&file, Value::Object(hosts).to_string());
}

/// The other end went before it answered.
#[derive(Debug)]
struct Closed;

impl std::fmt::Display for Closed {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("the other end closed the connection (see above for why)")
    }
}

impl std::error::Error for Closed {}

/// Asks to attach over `reader` and `writer`, already connected to the
/// session `session` (or whichever the other end picks), with a heartbeat,
/// since ssh can go quiet without closing. Fails with the session's reason
/// if it refuses, e.g. because the two ends run greed versions that don't
/// speak the same protocol. It answers for the hub on this machine
/// (`Output::HomeStatus`), and with `agent` says it relays your ssh agent.
/// With `others` every session of another build there is asked about, not
/// only this one.
/// Returns the session's name, when its greed says, whether it agreed to
/// the heartbeat (an older one doesn't know it), and the connection from
/// then on, compressed if the bridge does (see [`link`]).
fn handshake(
    reader: impl BufRead + Send + 'static,
    mut writer: impl Write + Send + 'static,
    session: Option<&str>,
    opening: Opening,
    agent: bool,
    others: bool,
) -> Result<(Option<String>, bool, link::Reader, link::Writer), Error> {
    let mut params = control::attach_params(client::kind());
    opening.ask(&mut params);
    params["heartbeat"] = Value::Bool(true);
    params["home"] = Value::Bool(true);
    params["links"] = Value::Bool(true);
    params["asks_behind"] = Value::Bool(true);
    params["asks_others"] = Value::Bool(others);
    // As [`remote_with`] has it.
    params["ssh_forwards"] = Value::Bool(false);
    if agent {
        params["ssh_agent"] = Value::Bool(true);
    }
    let request = json!({
        "jsonrpc": "2.0",
        "id": 1,
        "method": "attach",
        "params": params,
    });
    writeln!(writer, "{request}")
        .and_then(|()| writer.flush())
        .map_err(|err| -> Error {
            // It can be gone before it's asked.
            if err.kind() == std::io::ErrorKind::BrokenPipe {
                Closed.into()
            } else {
                err.into()
            }
        })?;
    let (mut reader, writer) = link::client(reader, writer)?;
    let mut line = String::new();
    if reader.read_line(&mut line)? == 0 {
        return Err(Closed.into());
    }
    let response: Value = serde_json::from_str(&line)?;
    if let Some(error) = response.get("error") {
        if error["code"].as_i64() == Some(BEHIND)
            && let Ok(behind) = serde_json::from_value::<BehindThere>(error["data"].clone())
        {
            return Err(behind.into());
        }
        let said = error["message"].as_str().unwrap_or("refused");
        return Err(control::Refused::new(session, said).into());
    }
    let result = &response["result"];
    Ok((
        result["session"].as_str().map(str::to_owned),
        result["heartbeat"].as_bool() == Some(true),
        reader,
        writer,
    ))
}

/// The ssh command, which `$GREED_SSH` replaces.
fn ssh_command() -> Command {
    let mut command = Command::new(std::env::var("GREED_SSH").unwrap_or_else(|_| "ssh".to_owned()));
    if NO_QUESTIONS.load(Ordering::Relaxed) {
        command.args(["-o", "BatchMode=yes"]);
    }
    command
}

/// What the remote sh prints once it has read the line it runs.
const READY: &str = "greed-ready";

/// Runs the sh `line` on `host` and returns ssh with its input and output,
/// for the program the line `exec`s.
///
/// ssh hands the remote command to the user's login shell, which may not
/// speak POSIX sh (fish, nushell), so the command is only `sh -s`, two
/// plain words every shell reads the same, and the line goes to that sh as
/// input. Some shells (busybox's) read ahead of the line they run, so
/// nothing more is sent until the line says it's running.
pub(crate) fn remote(
    host: &str,
    line: &str,
) -> Result<(Child, ChildStdin, BufReader<ChildStdout>), Error> {
    remote_with(host, &[], line)
}

/// [`remote`], giving ssh `options` too. ssh never forwards your agent:
/// the session there reaches it through Greed, which asks you first.
fn remote_with(
    host: &str,
    options: &[&str],
    line: &str,
) -> Result<(Child, ChildStdin, BufReader<ChildStdout>), Error> {
    if host.starts_with('-') {
        return Err(format!("{host} isn't a host's name").into());
    }
    let mut child = ssh_command()
        .args(options)
        .args(["-o", "ForwardAgent=no", "-T", host, "sh", "-s"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()?;
    let mut input = child.stdin.take().ok_or("ssh has no input")?;
    let mut output = BufReader::new(child.stdout.take().ok_or("ssh has no output")?);
    writeln!(input, "echo {READY}; {line}")?;
    input.flush()?;
    let mut said = String::new();
    loop {
        said.clear();
        if output.read_line(&mut said)? == 0 {
            return Err(Closed.into());
        }
        if said.trim_end() == READY {
            return Ok((child, input, output));
        }
    }
}

/// `arg` quoted for a POSIX shell.
fn quote(arg: &str) -> String {
    format!("'{}'", arg.replace('\'', r"'\''"))
}

/// `greed serve` without a name: the session for `path`'s project, named
/// after it.
pub fn serve_project(path: Option<&Path>) -> Result<(), Error> {
    let (name, running, _) = find_session(None, path)?;
    if running {
        return Err(format!("the session {name} is already running for that project").into());
    }
    serve(&name, path, None)
}

/// The sh line that runs `greed bridge` (in its place) on the other machine for `to`,
/// with the config `greed ssh` brought along in `config` (a folder, which
/// may use `$HOME`).
fn bridge_command(greed: &str, to: &SwitchTo, config: Option<&str>, new: bool) -> String {
    let mut args = vec![greed.to_owned(), "bridge".to_owned()];
    args.extend(restore_flags().map(str::to_owned));
    if let Some(name) = &to.session {
        args.extend(["--session".to_owned(), name.clone()]);
    } else if new {
        args.push("--new".to_owned());
    }
    args.extend(to.path.clone());
    // ssh joins its arguments into one command line for the remote shell.
    let command = args
        .iter()
        .map(|arg| quote(arg))
        .collect::<Vec<_>>()
        .join(" ");
    let ask = link::ASK;
    match config {
        // Double quotes, so the remote shell fills in $HOME.
        Some(dir) => format!("GREED_SSH_CONFIG_DIR=\"{dir}\" {ask}=1 exec {command}"),
        None => format!("{ask}=1 exec {command}"),
    }
}

/// Copies your config (init.luau and plugins) to `host` with tar over ssh,
/// into a folder named after this machine, and returns that folder as the
/// remote shell should write it. Nothing to copy, or `$GREED_SSH_CONFIG` set
/// to 0, gives `None`.
fn send_config(host: &str) -> Result<Option<String>, Error> {
    let Some(local) = crate::config_dir().filter(|dir| dir.is_dir()) else {
        return Ok(None);
    };
    if std::env::var("GREED_SSH_CONFIG").is_ok_and(|v| v == "0") {
        return Ok(None);
    }
    let dir = format!("$HOME/.cache/greed/config-from-{}", this_machine());
    let mut tar = Command::new("tar");
    // macOS's tar packs extended attributes and ._ files, which tar on
    // Linux warns about.
    if cfg!(target_os = "macos") {
        tar.arg("--no-xattrs").env("COPYFILE_DISABLE", "1");
    }
    let mut tar = tar
        .arg("-C")
        .arg(&local)
        .args(["-cf", "-", "."])
        .stdout(Stdio::piped())
        .spawn()?;
    let mut packed = tar.stdout.take().ok_or("tar has no output")?;
    // A fresh copy each time, so plugins you removed go from there too.
    let unpack = format!("rm -rf \"{dir}\" && mkdir -p \"{dir}\" && exec tar -C \"{dir}\" -xf -");
    let (mut ssh, mut input, _) = remote(host, &unpack)?;
    std::io::copy(&mut packed, &mut input)?;
    drop(input);
    let status = ssh.wait()?;
    tar.wait()?;
    if !status.success() {
        return Err(format!("unpacking it there failed ({status})").into());
    }
    Ok(Some(dir))
}

/// This machine's name, in characters that are safe in a folder name.
fn this_machine() -> String {
    let name = gethostname::gethostname().to_string_lossy().into_owned();
    let name: String = name
        .trim()
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' {
                c
            } else {
                '_'
            }
        })
        .collect();
    if name.is_empty() {
        "local".to_owned()
    } else {
        name
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_session_is_gone_after_three_quiet_beats_awake_or_asleep() {
        let s = Duration::from_secs;
        assert!(!gone(s(4), s(4)), "heard a beat ago");
        assert!(gone(s(16), s(16)), "three beats missed while awake");
        // Asleep for half an hour: the steady clock barely moved, but the
        // session let the client go long ago.
        assert!(gone(s(1), s(30 * 60)), "woke from a long sleep");
        assert!(!gone(s(1), s(10)), "a short sleep the session waited out");
    }

    #[test]
    fn lost_connections_are_tried_each_second_at_first_then_less_often() {
        let s = Duration::from_secs;
        assert_eq!(retry_after(1), s(1));
        assert_eq!(retry_after(QUICK_TRIES), s(1));
        assert_eq!(retry_after(QUICK_TRIES + 1), s(2));
        assert_eq!(retry_after(QUICK_TRIES + 3), s(8));
        assert_eq!(retry_after(QUICK_TRIES + 50), s(30));
    }

    #[test]
    fn the_bridge_command_quotes_paths_and_brings_the_config() {
        let to = SwitchTo {
            session: Some("greed".to_owned()),
            path: Some("it's here.rs".to_owned()),
            ..SwitchTo::default()
        };
        assert_eq!(
            bridge_command(
                "greed",
                &to,
                Some("$HOME/.cache/greed/config-from-box"),
                false
            ),
            r#"GREED_SSH_CONFIG_DIR="$HOME/.cache/greed/config-from-box" GREED_BRIDGE_ZSTD=1 exec 'greed' 'bridge' '--session' 'greed' 'it'\''s here.rs'"#
        );
        let plain = SwitchTo::default();
        assert_eq!(
            bridge_command("/opt/greed", &plain, None, false),
            "GREED_BRIDGE_ZSTD=1 exec '/opt/greed' 'bridge'"
        );
    }

    #[test]
    fn another_version_is_asked_to_open_the_file_too() {
        let args = |open: Option<&str>, gui| -> Vec<String> {
            other_greed(Path::new("/old/greed"), "app", open.map(Path::new), gui)
                .get_args()
                .map(|arg| arg.to_string_lossy().into_owned())
                .collect()
        };
        assert_eq!(
            args(Some("/app/new.md"), false),
            ["--session", "app", "/app/new.md"]
        );
        assert_eq!(args(None, false), ["attach", "app"]);
        assert_eq!(args(None, true), ["attach", "app", "--gui"]);
    }
}
