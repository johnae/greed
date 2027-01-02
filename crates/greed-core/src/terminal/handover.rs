//! Handing terminals over to the greed that takes this one's place, so what
//! runs in them goes on. The session's process runs the new greed in its own
//! place (`exec`), so the programs stay its children. The terminals'
//! files go through a socket put where the new greed finds it, its standard
//! input: receiving one is the way to own a file by safe code. What each
//! terminal showed goes along as the output that draws it, which any version
//! of Greed can read, as any terminal could.

use std::collections::HashMap;
use std::fmt::Write as _;
use std::fs::File;
use std::io::{self, IoSliceMut, Read, Seek, Write};
use std::mem::MaybeUninit;
use std::os::fd::{AsFd, AsRawFd, OwnedFd, RawFd};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;

use crossbeam_channel::Sender;
use serde::{Deserialize, Serialize};
use unicode_width::UnicodeWidthStr;

use super::{
    Dimensions, Event, Mark, Options, Program, Progress, ProgressState, Row, TermMode, Terminal,
    TerminalId, lock,
};
use crate::theme::{Color, Style, Underline};

/// A terminal on its way from one greed to the next, with what the plugin
/// it belongs to wants told about it there.
pub struct Going {
    pub id: TerminalId,
    pub terminal: Terminal,
    pub about: String,
}

/// What goes along with a terminal's file. The greed that reads it may be
/// another version than the one that wrote it, so what's added later needs
/// a default.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Handed {
    id: u64,
    pid: i32,
    program: String,
    cwd: Option<PathBuf>,
    rows: u16,
    cols: u16,
    cell: (u16, u16),
    scrollback: usize,
    /// Output that draws what it showed, a full screen program's screen
    /// apart from what's behind it.
    shows: Vec<String>,
    /// The start of a sequence or a character whose end hasn't come yet.
    #[serde(default)]
    rest: Vec<u8>,
    #[serde(default)]
    about: String,
}

/// `raw`, a file this process has open, as one it owns: another number for
/// it, closed when a program is started.
pub(super) fn owned(raw: RawFd) -> io::Result<OwnedFd> {
    let (near, far) = UnixStream::pair()?;
    send(&near, raw)?;
    receive(&far)
}

fn send(socket: &UnixStream, file: RawFd) -> io::Result<()> {
    use nix::sys::socket::{ControlMessage, MsgFlags, sendmsg};
    let data = [io::IoSlice::new(b"f")];
    let files = [file];
    let control = [ControlMessage::ScmRights(&files)];
    sendmsg::<()>(socket.as_raw_fd(), &data, &control, MsgFlags::empty(), None)?;
    Ok(())
}

fn receive(socket: impl AsFd) -> io::Result<OwnedFd> {
    use rustix::net::{RecvAncillaryBuffer, RecvAncillaryMessage, RecvFlags, recvmsg};
    let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(1))];
    let mut control = RecvAncillaryBuffer::new(&mut space);
    let mut byte = [0];
    // Not for the programs this one starts; macOS can only say so after.
    #[cfg(target_os = "linux")]
    let flags = RecvFlags::CMSG_CLOEXEC;
    #[cfg(not(target_os = "linux"))]
    let flags = RecvFlags::empty();
    recvmsg(
        socket,
        &mut [IoSliceMut::new(&mut byte)],
        &mut control,
        flags,
    )?;
    let file = control
        .drain()
        .find_map(|message| match message {
            RecvAncillaryMessage::ScmRights(mut files) => files.next(),
            _ => None,
        })
        .ok_or_else(|| io::Error::other("no file came"))?;
    #[cfg(not(target_os = "linux"))]
    rustix::io::fcntl_setfd(&file, rustix::io::FdFlags::CLOEXEC)?;
    Ok(file)
}

/// Lets go of `terminals` for the program that takes this process's place,
/// which gets them with [`receive_all`]: they, and what they showed, wait on
/// this process's standard input from here on. Those whose program has
/// ended stay behind.
pub fn give(terminals: Vec<Going>) -> io::Result<()> {
    let mut handed = Vec::new();
    let mut files = Vec::new();
    for going in terminals {
        if let Some((one, master)) = going.terminal.let_go(going.id, going.about)? {
            handed.push(one);
            files.push(master);
        }
    }
    // A file with no name: gone when both have closed it.
    let path = std::env::temp_dir().join(format!("greed-handover-{}", std::process::id()));
    let mut about = std::os::unix::fs::OpenOptionsExt::mode(
        File::options().read(true).write(true).create_new(true),
        0o600,
    )
    .open(&path)?;
    std::fs::remove_file(&path)?;
    about.write_all(&serde_json::to_vec(&handed)?)?;
    about.rewind()?;
    let (near, far) = UnixStream::pair()?;
    // More than the socket holds fails, rather than waiting for ever.
    near.set_nonblocking(true)?;
    send(&near, about.as_raw_fd())?;
    for file in &files {
        send(&near, file.as_raw_fd())?;
    }
    rustix::stdio::dup2_stdin(&far)?;
    // macOS drops what's on its way once the sending end closes, so it stays
    // open in the next program, which closes it.
    #[cfg(target_os = "macos")]
    {
        rustix::io::fcntl_setfd(&near, rustix::io::FdFlags::empty())?;
        std::mem::forget(near);
    }
    Ok(())
}

/// Terminals another greed left for this one, not read from yet.
#[derive(Debug, Default)]
pub struct Left {
    terminals: Vec<(Handed, OwnedFd)>,
    /// How the programs that ended in between did.
    ended: HashMap<i32, (u32, bool)>,
}

/// The terminals [`give`] left on standard input, which is empty after. To
/// be called before this process starts any program: it takes note of all
/// that have ended, as nothing else here waits for those the greed before
/// started.
pub fn receive_all() -> io::Result<Left> {
    let stdin = io::stdin();
    let mut about = Vec::new();
    File::from(receive(&stdin)?).read_to_end(&mut about)?;
    let handed: Vec<Handed> = serde_json::from_slice(&about)?;
    let terminals = handed
        .into_iter()
        .map(|one| Ok((one, receive(&stdin)?)))
        .collect::<io::Result<_>>()?;
    rustix::stdio::dup2_stdin(File::open("/dev/null")?)?;
    Ok(Left {
        terminals,
        ended: ended(),
    })
}

/// The children of this process that have ended, with how.
fn ended() -> HashMap<i32, (u32, bool)> {
    use nix::sys::wait::{WaitPidFlag, waitpid};
    let mut found = HashMap::new();
    while let Ok(status) = waitpid(None, Some(WaitPidFlag::WNOHANG)) {
        match (status.pid(), super::how_it_ended(status)) {
            (Some(pid), Some(how)) => {
                found.insert(pid.as_raw(), how);
            }
            // The rest still run.
            (None, _) => break,
            (Some(_), None) => {}
        }
    }
    found
}

impl Left {
    /// Goes on with them, their events going to `events`.
    pub fn start(self, events: &Sender<Event>) -> io::Result<Vec<Going>> {
        let Self { terminals, ended } = self;
        terminals
            .into_iter()
            .map(|(one, master)| {
                let id = TerminalId(one.id);
                let program = Program {
                    master,
                    pid: one.pid,
                    name: one.program,
                    ended: ended.get(&one.pid).copied(),
                };
                let options = Options {
                    command: None,
                    cwd: one.cwd,
                    env: Vec::new(),
                    rows: one.rows,
                    cols: one.cols,
                    scrollback: one.scrollback,
                    cell: one.cell,
                };
                let shows = one.shows.into_iter().map(String::into_bytes);
                let before: Vec<_> = shows.chain([one.rest]).collect();
                Ok(Going {
                    id,
                    terminal: Terminal::hold(id, program, &options, events.clone(), &before)?,
                    about: one.about,
                })
            })
            .collect()
    }
}

impl Terminal {
    /// Stops reading the program's output and gives what it takes to go on
    /// with it, as terminal `id`; none when the program has ended. What it
    /// prints meanwhile waits in the terminal.
    fn let_go(mut self, id: TerminalId, about: String) -> io::Result<Option<(Handed, OwnedFd)>> {
        let Some((stop, thread)) = self.reading.take() else {
            return Ok(None);
        };
        drop(stop);
        let Ok(Some(rest)) = thread.join() else {
            return Ok(None);
        };
        let (rows, cols) = self.size();
        let fit = |n: usize| u16::try_from(n).unwrap_or(u16::MAX);
        // Not in the struct below, where it would stay locked for `shows`.
        let scrollback = lock(&self.shared.scrollback).limit;
        let handed = Handed {
            id: id.0,
            pid: self.pid,
            program: self.program.clone(),
            cwd: self.cwd(),
            rows: fit(rows),
            cols: fit(cols),
            cell: *lock(&self.shared.cell),
            scrollback,
            shows: self.shows(),
            rest,
            about,
        };
        Ok(Some((handed, self.master.try_clone()?)))
    }

    /// How many lines and columns the screen has.
    fn size(&self) -> (usize, usize) {
        let term = lock(&self.shared.term);
        (term.grid().screen_lines(), term.grid().columns())
    }

    /// Output that draws what the terminal shows, scrollback first, and sets
    /// the modes the program set. Each part is to be read by itself: lines
    /// move to the scrollback after a read, and only while they're on the
    /// screen that shows.
    fn shows(&self) -> Vec<String> {
        let mut parts = Vec::new();
        let mode = *lock(&self.shared.term).mode();
        let origin = mode.contains(TermMode::ORIGIN);
        let mut out = String::new();
        if let Some(title) = self.title() {
            let _ = write!(out, "\x1b]2;{title}\x07");
        }
        if let Some(Progress { state, percent }) = self.progress() {
            let state = match state {
                ProgressState::Going => 1,
                ProgressState::Error => 2,
                ProgressState::Busy => 3,
                ProgressState::Paused => 4,
            };
            let percent = percent.map_or(String::new(), |percent| format!(";{percent}"));
            let _ = write!(out, "\x1b]9;4;{state}{percent}\x07");
        }
        out.push_str(&lock(&self.shared.graphics).stored());
        if mode.contains(TermMode::ALT_SCREEN) {
            // The one behind the full screen program first.
            let (front, front_pen) = (self.screen(), self.pen(origin));
            {
                let mut term = lock(&self.shared.term);
                term.swap_alt();
                let graphics = lock(&self.shared.graphics);
                super::keep_scrollback(&mut term, &graphics, &mut lock(&self.shared.scrollback));
            }
            self.main_screen(false, &mut out);
            parts.push(std::mem::take(&mut out));
            out.push_str("\x1b[?1049h");
            self.draw_rows(&front.rows, 0, true, &mut out);
            out.push_str(&front_pen);
        } else {
            self.main_screen(origin, &mut out);
        }
        for (flag, number, on) in [
            (TermMode::APP_CURSOR, 1, true),
            (TermMode::LINE_WRAP, 7, false),
            (TermMode::SHOW_CURSOR, 25, false),
            (TermMode::MOUSE_REPORT_CLICK, 1000, true),
            (TermMode::MOUSE_DRAG, 1002, true),
            (TermMode::MOUSE_MOTION, 1003, true),
            (TermMode::FOCUS_IN_OUT, 1004, true),
            (TermMode::UTF8_MOUSE, 1005, true),
            (TermMode::SGR_MOUSE, 1006, true),
            (TermMode::ALTERNATE_SCROLL, 1007, false),
            (TermMode::BRACKETED_PASTE, 2004, true),
        ] {
            if mode.contains(flag) == on {
                let _ = write!(out, "\x1b[?{number}{}", if on { 'h' } else { 'l' });
            }
        }
        if mode.contains(TermMode::INSERT) {
            out.push_str("\x1b[4h");
        }
        if mode.contains(TermMode::LINE_FEED_NEW_LINE) {
            out.push_str("\x1b[20h");
        }
        if mode.contains(TermMode::APP_KEYPAD) {
            out.push_str("\x1b=");
        }
        // The kitty keyboard protocol's flags, in its order.
        let keys: u8 = [
            TermMode::DISAMBIGUATE_ESC_CODES,
            TermMode::REPORT_EVENT_TYPES,
            TermMode::REPORT_ALTERNATE_KEYS,
            TermMode::REPORT_ALL_KEYS_AS_ESC,
            TermMode::REPORT_ASSOCIATED_TEXT,
        ]
        .into_iter()
        .enumerate()
        .map(|(bit, flag)| u8::from(mode.contains(flag)) << bit)
        .sum();
        if keys != 0 {
            let _ = write!(out, "\x1b[>{keys}u");
        }
        parts.push(out);
        parts
    }

    /// Draws the scrollback and the screen under any full screen program's,
    /// and leaves the pen as it is there.
    fn main_screen(&self, origin: bool, out: &mut String) {
        let scrollback = self.scrollback(0);
        let mut rows = scrollback.rows;
        rows.extend(self.screen().rows);
        self.draw_rows(&rows, scrollback.first, false, out);
        out.push_str(&self.pen(origin));
    }

    /// Where the cursor is and what it writes with, and the lines that
    /// scroll, which with `origin` the program counts lines from.
    fn pen(&self, origin: bool) -> String {
        let term = lock(&self.shared.term);
        let mut out = String::new();
        let region = term.scroll_region();
        let lines = i32::try_from(term.grid().screen_lines()).unwrap_or(i32::MAX);
        if region.start.0 != 0 || region.end.0 != lines {
            let _ = write!(out, "\x1b[{};{}r", region.start.0 + 1, region.end.0);
        }
        let cursor = &term.grid().cursor;
        let mut line = cursor.point.line;
        if origin {
            out.push_str("\x1b[?6h");
            line -= region.start;
        }
        go(
            (usize::try_from(line.0).unwrap_or(0), cursor.point.column.0),
            &mut out,
        );
        sgr(&super::cell_style(&cursor.template), &mut out);
        out
    }

    /// Draws `rows`, the first of them line `first`, from the cursor on as a
    /// program would print them, or for a full screen program (`placed`)
    /// each in its place.
    fn draw_rows(&self, rows: &[Row], first: u64, placed: bool, out: &mut String) {
        let (height, cols) = self.size();
        let marks = if placed {
            Vec::new()
        } else {
            self.marks(first)
        };
        let mut marks = marks.iter().peekable();
        let graphics = lock(&self.shared.graphics);
        let last = rows.len().saturating_sub(1);
        // Images whose first row was drawn: that row, and the cell it's from.
        let mut images: HashMap<u64, (usize, usize)> = HashMap::new();
        for (i, row) in rows.iter().enumerate() {
            let line = first + i as u64;
            let mut here = Vec::new();
            while let Some(mark) = marks.next_if(|mark| mark.line <= line) {
                here.push(*mark);
            }
            if placed {
                go((i, 0), out);
            }
            let width = draw(row, &here, out);
            for image in &row.images {
                if (image.row, image.col) == (0, 0) {
                    images.insert(image.id.0, (i, row.text[..image.from].width()));
                }
                // Drawn over its rows once they're all there.
                if (image.row + 1 == image.rows || i == last)
                    && let Some((top, col)) = images.remove(&image.id.0)
                    && i - top < height
                    && let Some(image) = graphics.placed.get(&image.id.0)
                {
                    let up = i - top;
                    out.push_str("\x1b7");
                    if up > 0 {
                        let _ = write!(out, "\x1b[{up}A");
                    }
                    let _ = write!(out, "\x1b[{}G{}\x1b8", col + 1, image.command());
                }
            }
            if placed || i == last {
                continue;
            }
            // A line that went on past the last column does so again. What's
            // above the screen may be from when it had another width, but a
            // blank or two at the end aren't in the text.
            let short = cols.saturating_sub(width);
            if row.wrapped && (short <= 2 || i + height >= rows.len()) {
                out.extend(std::iter::repeat_n(' ', short));
            } else {
                out.push_str("\r\n");
            }
        }
    }
}

fn go((row, col): (usize, usize), out: &mut String) {
    let _ = write!(out, "\x1b[{};{}H", row + 1, col + 1);
}

/// The output that draws `row` where the cursor is, with the shell's
/// `marks` on it; returns how many cells wide it is.
fn draw(row: &Row, marks: &[Mark], out: &mut String) -> usize {
    // Blanks at the end aren't in the text, but a mark may come after them.
    let reach = marks.iter().map(|mark| mark.col).max().unwrap_or(0);
    let mut text = row.text.clone();
    text.extend(std::iter::repeat_n(' ', reach.saturating_sub(text.len())));
    // What goes in between the text, by where. What ends somewhere comes
    // before what starts there.
    let mut between: Vec<(usize, u8, String)> = Vec::new();
    for span in &row.spans {
        let mut style = String::new();
        sgr(
            &Style::from_inline(span.style.trim_start_matches('=')),
            &mut style,
        );
        between.push((span.from, 2, style));
        between.push((span.to, 0, "\x1b[m".to_owned()));
    }
    for link in &row.links {
        between.push((link.from, 2, format!("\x1b]8;;{}\x1b\\", link.uri)));
        between.push((link.to, 0, "\x1b]8;;\x1b\\".to_owned()));
    }
    for mark in marks {
        between.push((
            mark.col,
            1,
            format!("\x1b]133;{}\x07", mark.kind.sequence()),
        ));
    }
    between.sort_by_key(|(at, order, _)| (*at, *order));
    let mut from = 0;
    for (at, _, what) in between {
        out.push_str(&text[from..at]);
        out.push_str(&what);
        from = at;
    }
    out.push_str(&text[from..]);
    text.width()
}

/// The end of `bytes`, the last a program printed, that starts a sequence
/// or a character and doesn't end it.
pub(super) fn unfinished(bytes: &[u8]) -> &[u8] {
    if let Some(at) = bytes.iter().rposition(|&b| b == 0x1b) {
        let after = &bytes[at + 1..];
        let open = match after.first() {
            None | Some(b'P' | b'X' | b'^') => true,
            Some(b'[') => !after[1..].iter().any(|b| (0x40..=0x7e).contains(b)),
            Some(_) => after.iter().all(|b| (0x20..=0x2f).contains(b)),
        };
        if open {
            return &bytes[at..];
        }
    }
    for back in 1..=bytes.len().min(3) {
        let at = bytes.len() - back;
        let needs = match bytes[at] {
            0xc2..=0xdf => 2,
            0xe0..=0xef => 3,
            0xf0..=0xf4 => 4,
            0x80..=0xbf => continue,
            _ => 1,
        };
        return if needs > back { &bytes[at..] } else { &[] };
    }
    &[]
}

fn sgr(style: &Style, out: &mut String) {
    let mut codes = Vec::new();
    for (on, code) in [
        (style.bold, "1"),
        (style.dim, "2"),
        (style.italic, "3"),
        (style.reverse, "7"),
        (style.strikethrough, "9"),
    ] {
        if on == Some(true) {
            codes.push(code.to_owned());
        }
    }
    if let Some(line) = style.underline {
        codes.push(
            match line {
                Underline::Line => "4",
                Underline::Double => "4:2",
                Underline::Curl => "4:3",
                Underline::Dotted => "4:4",
                Underline::Dashed => "4:5",
            }
            .to_owned(),
        );
    }
    for (color, ground) in [(style.fg, 38), (style.bg, 48), (style.underline_color, 58)] {
        match color {
            Some(Color::Ansi(n)) => codes.push(format!("{ground};5;{n}")),
            Some(Color::Rgb(r, g, b)) => codes.push(format!("{ground};2;{r};{g};{b}")),
            Some(Color::Default) | None => {}
        }
    }
    let _ = write!(out, "\x1b[{}m", codes.join(";"));
}

#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use super::*;
    use crate::terminal::{MarkKind, Screen};

    fn until(what: &str, mut check: impl FnMut() -> bool) {
        let deadline = Instant::now() + Duration::from_secs(10);
        while !check() {
            assert!(Instant::now() < deadline, "gave up on {what}");
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    /// A terminal 8 lines by 20 that runs `script`, once it shows `sign`.
    fn running(script: &str, sign: &str) -> Terminal {
        let (events, _) = crossbeam_channel::unbounded();
        let options = Options {
            command: Some(vec!["sh".into(), "-c".into(), script.into()]),
            cwd: None,
            env: Vec::new(),
            rows: 8,
            cols: 20,
            scrollback: 1000,
            cell: (8, 16),
        };
        let terminal = Terminal::spawn(TerminalId(7), &options, events).unwrap();
        until(sign, || {
            let rows = terminal.screen().rows;
            rows.iter().any(|row| row.text.contains(sign))
        });
        terminal
    }

    /// `terminal`, let go and taken up again, without the new process.
    fn handed(terminal: Terminal) -> Terminal {
        let (events, _) = crossbeam_channel::unbounded();
        let gone = terminal.let_go(TerminalId(7), String::new());
        let left = Left {
            terminals: vec![gone.unwrap().unwrap()],
            ended: HashMap::new(),
        };
        left.start(&events).unwrap().remove(0).terminal
    }

    /// What's shown with each image's id made 0, as it gets a new one.
    fn shown(terminal: &Terminal) -> (Screen, Vec<Row>) {
        let mut screen = terminal.screen();
        let mut above = terminal.scrollback(0).rows;
        for row in screen.rows.iter_mut().chain(&mut above) {
            for image in &mut row.images {
                image.id.0 = 0;
            }
        }
        (screen, above)
    }

    /// Checks that a terminal running `script` is the same once taken up.
    fn stays(script: &str) -> Terminal {
        same(running(&ready(script), "READY"), script)
    }

    /// `script`, which then says it's done and stays.
    fn ready(script: &str) -> String {
        format!("{script}; printf READY; sleep 100")
    }

    /// Checks that `before`, which ran `script`, is the same once taken up.
    fn same(before: Terminal, script: &str) -> Terminal {
        let (was, marks, modes) = (shown(&before), before.marks(0), before.modes());
        let after = handed(before);
        assert_eq!(shown(&after), was, "{script}");
        assert_eq!(after.marks(0), marks, "{script}");
        assert_eq!(after.modes(), modes, "{script}");
        after
    }

    #[test]
    fn what_a_terminal_shows_is_the_same_once_taken_up() {
        // Colours, a long line wrapped on the screen and above it, wide and
        // combining characters.
        stays("printf '\\033[1;31mred\\033[0;44m blue \\033[m plain\\n'");
        stays("printf 'a line that goes on past the last column of twenty\\n'");
        stays("printf 'a line that goes on past the last column of twenty\\n'; seq 30");
        stays("printf 'wide 漢字漢字漢字漢字漢字 e\\314\\201\\n'; seq 3");
        stays("printf 'spaces at the wrap   x y z\\n'");
        // Links and the shell's marks, one of them after a blank.
        stays("printf 'a \\033]8;;https://greed.rs\\033\\\\link\\033]8;;\\033\\\\ b\\n'; seq 20");
        let marked = stays(
            "for i in 1 2 3 4 5; do printf '\\033]133;A\\007$ \\033]133;B\\007ls\\n\\033]133;C\\007out\\n\\033]133;D;%d\\007' $i; done",
        );
        assert!(
            marked
                .marks(0)
                .iter()
                .any(|m| m.kind == MarkKind::Done(Some(3)))
        );
        // A full screen program over what was there. It starts once the lines
        // above are in the scrollback: read in one go with it, they'd only
        // move there when it ends, or is taken up.
        let script = "stty -echo; seq 12; read go; printf '\\033[?1049h\\033[2J\\033[3;4Hfull\\033[?1h\\033[?1000h\\033[?2004h'";
        let before = running(&ready(script), "12");
        until("the lines above", || !before.scrollback(0).rows.is_empty());
        before.write(b"\n".to_vec());
        until("the full screen", || {
            let rows = before.screen().rows;
            rows.iter().any(|row| row.text.contains("READY"))
        });
        same(before, script);
    }

    #[test]
    fn images_come_along() {
        // Two by two pixels of red, over 6 by 3 cells.
        let pixels = "/wAA//8AAP//AAD//wAA/w==";
        let image = format!("printf '\\033_Ga=T,s=2,v=2,c=6,r=3,i=9,q=2;{pixels}\\033\\\\\\n'");
        let after = stays(&format!("echo above; {image}; echo below"));
        assert!(!after.screen().rows.iter().all(|row| row.images.is_empty()));
        stays(&format!("{image}; seq 30"));
        stays(&format!("seq 30; {image}"));
    }

    #[test]
    fn output_goes_on_where_it_was_cut() {
        for (first, then) in [
            ("\\033[3", "1mrest"),
            ("\\033", "[31mrest"),
            ("\\033]8;;https://gre", "ed.rs\\007\\033[31mrest"),
            ("\\033[31m\\303", "\\245rest"),
            ("\\033[31m", "rest"),
            ("\\033[?2026h\\033[31mheld ", "rest\\033[?2026l"),
        ] {
            let script = format!(
                "stty -echo; printf 'READY\\n{first}'; read x; printf '{then}\\n'; sleep 100"
            );
            let before = running(&script, "READY");
            // What comes after what it waited for.
            std::thread::sleep(Duration::from_millis(30));
            let after = handed(before);
            after.write(b"\n".to_vec());
            until("the rest", || {
                let rows = after.screen().rows;
                rows.iter().any(|row| row.text.contains("rest"))
            });
            let row = after.screen().rows.remove(1);
            assert!(
                !row.text.contains(['[', 'm', '\u{fffd}']),
                "{first}: {row:?}"
            );
            assert!(row.spans[0].style.contains("red"), "{first}: {row:?}");
        }
    }

    #[test]
    fn lines_keep_scrolling_where_the_program_said() {
        let before = running(
            "stty -echo; printf 'top\\033[2;4r\\033[4;1HREADY'; read x; \
             for i in 1 2 3 4; do printf '\\nline'; done; sleep 100",
            "READY",
        );
        let after = handed(before);
        after.write(b"\n".to_vec());
        until("the lines", || {
            let rows = after.screen().rows;
            rows.iter().filter(|row| row.text == "line").count() == 3
        });
        assert_eq!(after.screen().rows[0].text, "top");
        // Lines counted from the first that scrolls.
        for full in ["", "\\033[?1049h"] {
            let before = running(
                &format!(
                    "stty -echo; printf '{full}\\033[3;6r\\033[?6h\\033[2;2HREADY'; read x; \
                     printf '\\033[1;1Hfirst'; sleep 100"
                ),
                "READY",
            );
            let (screen, after) = (before.screen(), handed(before));
            assert_eq!(after.screen(), screen);
            after.write(b"\n".to_vec());
            until("the line", || after.screen().rows[2].text == "first");
        }
    }

    #[test]
    fn a_program_that_ended_stays_behind() {
        let done = running("printf READY; exit 3", "READY");
        until("its end", || done.exit_code() == Some(3));
        let gone = done.let_go(TerminalId(7), String::new());
        assert!(gone.unwrap().is_none());
    }

    #[test]
    fn the_start_of_a_sequence_or_character_is_unfinished() {
        for (bytes, rest) in [
            (&b"plain"[..], &b""[..]),
            (b"a\x1b[31mb", b""),
            (b"a\x1b[31", b"\x1b[31"),
            (b"a\x1b(", b"\x1b("),
            (b"a\x1b(B", b""),
            (b"a\xe6\xbc", b"\xe6\xbc"),
            (b"a\xe6\xbc\xa2", b""),
            (b"\x1bPq#0", b"\x1bPq#0"),
        ] {
            assert_eq!(unfinished(bytes), rest, "{bytes:?}");
        }
    }
}
