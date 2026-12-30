//! Starting a session in the background: `greed serve` for it, its output
//! going to a log, waited for until it listens. `greed` does it for the
//! session it shows, and plugins for a service's session
//! (`greed.session.start`).

use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use crate::{control, project};

/// Where a session listens for its programs' ssh agent requests, set for
/// `greed serve`.
pub const AGENT_ENV: &str = "GREED_AGENT_SOCK";

/// The socket of the ssh agent on the session's own machine, if there's
/// one, set along with [`AGENT_ENV`].
pub const OWN_AGENT_ENV: &str = "GREED_OWN_AGENT_SOCK";

/// The longest path a socket can have, on the systems with the least room.
const LONGEST_SOCKET: usize = 103;

/// How long starting waits for the server to listen. It listens before it
/// loads anything, so this is only long for a loaded machine.
const STARTUP: Duration = Duration::from_secs(30);

/// This greed's program, to run it again. When it was replaced since it
/// started, as an upgrade in place does, that's the new one.
pub fn program() -> std::io::Result<PathBuf> {
    Ok(replaced(std::env::current_exe()?))
}

/// `exe` without the " (deleted)" Linux ends it with once its file is gone,
/// if there's a file there now.
fn replaced(exe: PathBuf) -> PathBuf {
    let now = exe
        .to_str()
        .and_then(|exe| exe.strip_suffix(" (deleted)"))
        .map(PathBuf::from)
        .filter(|now| !exe.exists() && now.exists());
    now.unwrap_or(exe)
}

/// The session `target` (a file or folder) belongs to: the one running for
/// its project, else a new name for that project; and whether it's running.
pub fn session_for(target: &Path) -> std::io::Result<(String, bool)> {
    let running = control::sessions()?;
    let root = project::root_of(target);
    if let Some(session) = running.iter().find(|s| s.root.as_ref() == Some(&root)) {
        return Ok((session.name.clone(), true));
    }
    let names: Vec<String> = running.into_iter().map(|s| s.name).collect();
    Ok((project::session_name(&root, &names), false))
}

/// Where a background session's output goes.
pub fn log_path(name: &str) -> PathBuf {
    control::sessions_dir().join(format!("{name}.log"))
}

/// `--fresh` and `--restore` as this greed was given them (or, for
/// `--restore`, an upgrade asked), for a greed it starts a session with.
pub fn restore_flags() -> impl Iterator<Item = &'static str> {
    [
        control::fresh().then_some("--fresh"),
        control::restore().then_some("--restore"),
    ]
    .into_iter()
    .flatten()
}

/// The path in the environment variable `name`, if it's set to one.
pub fn path_in_env(name: &str) -> Option<PathBuf> {
    std::env::var_os(name)
        .filter(|path| !path.is_empty())
        .map(PathBuf::from)
}

/// The ssh agent on this machine: `SSH_AUTH_SOCK`, or in a session, where
/// that's the session's socket, the one the session knows of.
fn own_agent() -> Option<PathBuf> {
    let session = path_in_env(AGENT_ENV);
    path_in_env("SSH_AUTH_SOCK")
        .filter(|path| Some(path) != session.as_ref())
        .filter(|path| !path.starts_with(control::sessions_dir()))
        .or_else(|| path_in_env(OWN_AGENT_ENV))
}

/// Who a session is started for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StartedFrom {
    /// Someone on this machine.
    Here,
    /// Someone on another, through `greed ssh`. With `ssh_forwards`, ssh
    /// may have brought their agent along by itself.
    Away { ssh_forwards: bool },
}

/// Starts `greed serve` for the session called `name` in the background, its
/// output going to a log, and waits until it listens. A service's session
/// gets neither `--fresh` nor `--restore`: those were asked of the session
/// you see, not of the services it uses.
pub fn spawn_server(name: &str, file: Option<&Path>, from: StartedFrom) -> std::io::Result<Child> {
    control::make_sessions_dir(&control::sessions_dir())?;
    let log_path = log_path(name);
    // The last session's log stays beside it, to say how that one ended.
    let _ = std::fs::rename(&log_path, log_path.with_extension("log.1"));
    let log = std::fs::File::create(&log_path)?;
    let exe = program()?;
    // Commands over ssh may come without it; the session and the programs
    // in its terminals should have what a login has.
    let runtime = control::runtime_dir();
    let mut command = in_own_scope(name, &exe, runtime.as_deref()).unwrap_or_else(|| {
        let mut plain = Command::new(&exe);
        if let Some(dir) = &runtime {
            plain.env("XDG_RUNTIME_DIR", dir);
        }
        plain
    });
    command.args(["serve", "--session", name]);
    if control::service_of(name).is_none() {
        command.args(restore_flags());
    }
    if let Some(file) = file {
        command.arg(file);
    }
    if let Some(path) = path_with_greed() {
        command.env("PATH", path);
    }
    // Started from a terminal of a session, it would think it's in that one.
    command
        .env_remove("GREED_SESSION")
        .env_remove("GREED_TERMINAL");
    // Started by an agent, your own shells there would pass for its.
    for name in control::AGENT_VARIABLES {
        command.env_remove(name);
    }
    if from != StartedFrom::Here {
        command.env(control::REMOTE_ENV, "1");
    }
    // Its programs reach ssh agents through the session, at a path that
    // stays the same however often you attach, and from where.
    // An agent ssh forwarded isn't this machine's: its keys need asking for.
    let own = own_agent().filter(|_| from != StartedFrom::Away { ssh_forwards: true });
    let agent = crate::ssh_agent::socket_of(name);
    if agent.as_os_str().len() <= LONGEST_SOCKET {
        command.env(AGENT_ENV, &agent).env("SSH_AUTH_SOCK", &agent);
        match own {
            Some(own) => command.env(OWN_AGENT_ENV, own),
            None => command.env_remove(OWN_AGENT_ENV),
        };
    } else {
        command.env_remove(AGENT_ENV).env_remove(OWN_AGENT_ENV);
        match own {
            Some(own) => command.env("SSH_AUTH_SOCK", own),
            None => command.env_remove("SSH_AUTH_SOCK"),
        };
    }
    // Out of the session of what started it, so a hangup there, or a
    // signal to its process group, doesn't end it.
    crate::child::own_session(&mut command);
    let mut child = command
        .stdin(Stdio::null())
        .stdout(log.try_clone()?)
        .stderr(log)
        .spawn()?;
    let (socket, _) = control::session_files(name);
    let deadline = Instant::now() + STARTUP;
    while std::os::unix::net::UnixStream::connect(&socket).is_err() {
        if child.try_wait()?.is_some() || Instant::now() > deadline {
            // One that is only slow would otherwise start later with no
            // one attached, and run until someone finds it.
            let _ = child.kill();
            let _ = child.wait();
            let log = std::fs::read_to_string(&log_path).unwrap_or_default();
            return Err(std::io::Error::other(format!(
                "the editor didn't start: {}",
                log.trim()
            )));
        }
        std::thread::sleep(Duration::from_millis(5));
    }
    Ok(child)
}

/// A command that runs `exe` in a systemd scope of its own under the
/// user's systemd, as tmux does, with `runtime` as its `XDG_RUNTIME_DIR`.
/// Otherwise a session started by a service (starmole runs what it's asked
/// to in its own cgroup) or from a login (when logging out ends its
/// processes) would end when that does. None without a systemd for the
/// user to ask.
#[cfg(target_os = "linux")]
fn in_own_scope(name: &str, exe: &Path, runtime: Option<&Path>) -> Option<Command> {
    use std::sync::atomic::{AtomicU32, Ordering};
    // With this process's id, keeps apart sessions of the same name started
    // at once by others, or one after another by this one.
    static STARTED: AtomicU32 = AtomicU32::new(0);
    crate::lsp::which("systemd-run")?;
    // The user's systemd is found here, whatever the session uses.
    let manager = format!("/run/user/{}", nix::unistd::getuid());
    let systemd_run = || {
        let mut command = Command::new("systemd-run");
        command
            .args(["--user", "--scope", "--quiet", "--collect"])
            // Left alone, it would expand `$` in paths.
            .arg("--expand-environment=no")
            .env("XDG_RUNTIME_DIR", &manager);
        command
    };
    // Asking costs a moment, and only sessions starting pay it.
    let reachable = systemd_run()
        .args(["--", "true"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success());
    if !reachable {
        return None;
    }
    // Unit names take letters, digits, `-` and `_`.
    let unit: String = name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' {
                c
            } else {
                '_'
            }
        })
        .collect();
    let count = STARTED.fetch_add(1, Ordering::Relaxed);
    let mut command = systemd_run();
    command.arg(format!(
        "--unit=greed-{unit}-{}-{count}",
        std::process::id()
    ));
    if let Some(dir) = runtime {
        let mut set = std::ffi::OsString::from("XDG_RUNTIME_DIR=");
        set.push(dir);
        command.arg("-E").arg(set);
    }
    // systemd-run becomes `exe`, so the child is the session itself.
    command.arg("--").arg(exe);
    Some(command)
}

#[cfg(not(target_os = "linux"))]
fn in_own_scope(_name: &str, _exe: &Path, _runtime: Option<&Path>) -> Option<Command> {
    None
}

/// `PATH` with this greed's folder added at the end, when no greed is on it,
/// as on a machine `greed ssh` put greed on: so `greed FILE` and `greed ctl`
/// work in the session's terminals. A greed you installed stays first.
fn path_with_greed() -> Option<std::ffi::OsString> {
    if crate::lsp::which("greed").is_some() {
        return None;
    }
    let exe = std::env::current_exe().ok()?;
    let mut dirs: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|path| std::env::split_paths(&path).collect())
        .unwrap_or_default();
    dirs.push(exe.parent()?.to_path_buf());
    std::env::join_paths(dirs).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_replaced_program_is_the_one_there_now() {
        let dir = std::env::temp_dir().join(format!("greed-replaced-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let (exe, gone) = (dir.join("greed"), dir.join("greed (deleted)"));
        assert_eq!(replaced(gone.clone()), gone, "nothing took its place");
        std::fs::write(&exe, "").unwrap();
        assert_eq!(replaced(gone), exe);
        assert_eq!(replaced(exe.clone()), exe);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
