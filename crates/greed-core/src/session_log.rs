//! What a background session writes to its log (NAME.log, where `greed`
//! sends its error output), each line with the time: when it started and
//! why it ended, clients coming and going, and terminals ending. A session
//! whose log stops without saying why it ended was killed outright (SIGKILL,
//! or out of memory). Only `greed serve` turns it on: a session in the
//! client's own process would write over its screen.

use std::io::Write;
use std::sync::atomic::{AtomicBool, Ordering};

static ON: AtomicBool = AtomicBool::new(false);

/// Has [`note`] write from now on.
pub fn turn_on() {
    ON.store(true, Ordering::Relaxed);
}

/// Writes `line` to the log, after the time, if it's on.
pub fn note(line: impl std::fmt::Display) {
    if !ON.load(Ordering::Relaxed) {
        return;
    }
    let now = jiff::Zoned::now().strftime("%Y-%m-%d %H:%M:%S %:z");
    let _ = writeln!(std::io::stderr(), "{now} {line}");
}
