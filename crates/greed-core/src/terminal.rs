//! Terminals: a program running in a pseudo terminal, its output kept as a
//! grid of styled cells by alacritty's emulator. The terminal plugin shows
//! the grid in a buffer and sends keys; this holds the parts that need
//! threads and speed.
//!
//! Lines that scroll off the top move out of the emulator into a scrollback
//! of our own, numbered from the first line the terminal ever had, so the
//! plugin can ask for just the lines it hasn't shown yet.

use std::collections::VecDeque;
use std::ffi::OsString;
use std::fs::File;
use std::io::{self, Read, Write};
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::ffi::OsStringExt;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use alacritty_terminal::event::{Event as TermEvent, EventListener};
use alacritty_terminal::grid::{Dimensions, Row as GridRow};
use alacritty_terminal::index::{Column, Line};
use alacritty_terminal::term::cell::{Cell, Flags, ImagePiece};
use alacritty_terminal::term::{Config, Term, TermMode};
use alacritty_terminal::vte::ansi::{Color as TermColor, NamedColor, Processor, Rgb};
use crossbeam_channel::Sender;
use nix::sys::termios::LocalFlags;
use portable_pty::{CommandBuilder, PtySize};

use crate::image::{Image, ImageId};
use crate::keymap::{Key, KeyCode, Mods};
use crate::mouse::{Button, Mouse, MouseKind};
use crate::theme::{Color, Style, Underline};

mod graphics;
pub mod handover;

use graphics::{Graphics, Piece, Splitter};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct TerminalId(pub u64);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Event {
    /// There's new output. Sent once until the screen or the scrollback
    /// is next read.
    Output(TerminalId),
    /// The program ended, with its exit code, and whether a signal ended it.
    Exited(TerminalId, u32, bool),
}

#[derive(Debug, Clone)]
pub struct Options {
    /// The program and its arguments; without, the user's shell.
    pub command: Option<Vec<String>>,
    pub cwd: Option<PathBuf>,
    /// Variables to set, or with `None`, to leave out.
    pub env: Vec<(String, Option<String>)>,
    pub rows: u16,
    pub cols: u16,
    /// How many lines that scrolled off the top are kept.
    pub scrollback: usize,
    /// A cell's width and height in pixels, for sizing images.
    pub cell: (u16, u16),
}

/// A line of the grid: its text, and the parts of it with a style of their
/// own as byte ranges.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Row {
    pub text: String,
    pub spans: Vec<Span>,
    /// The images on it, as runs of cells.
    pub images: Vec<RowImage>,
    /// The links on it (OSC 8): byte ranges and where they go.
    pub links: Vec<RowLink>,
    /// Whether the text carries on on the next row: the program printed
    /// past the last column, so the terminal wrapped the line.
    pub wrapped: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RowLink {
    pub from: usize,
    pub to: usize,
    pub uri: Arc<str>,
}

/// Part of an image on a row: from byte `from`, its cells from (`col`,
/// `row`) on, of an image `cols` by `rows` cells.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RowImage {
    pub from: usize,
    pub id: ImageId,
    pub col: u16,
    pub row: u16,
    pub cols: u16,
    pub rows: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Span {
    pub from: usize,
    pub to: usize,
    /// An inline style name, e.g. `=fg:red bold`.
    pub style: Arc<str>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Screen {
    pub rows: Vec<Row>,
    /// The cursor's row and byte offset in it, unless the program hid it.
    pub cursor: Option<(usize, usize)>,
    /// Whether a full screen program, like an editor or a pager, is showing.
    pub alternate: bool,
}

/// The modes the program set, for telling what kind of program runs.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[expect(clippy::struct_excessive_bools, reason = "independent modes")]
pub struct Modes {
    /// A full screen program, like an editor or a pager, is showing.
    pub alternate: bool,
    /// The terminal hands over input a line at a time, as for a shell
    /// reading a command; off in raw mode, which editors and prompts set.
    pub canonical: bool,
    /// Typed text is echoed back; off while a program reads a password.
    pub echo: bool,
    /// The program asked for mouse events.
    pub mouse: bool,
    /// Arrow keys are sent in application mode.
    pub app_cursor: bool,
    /// Pastes are marked as pastes.
    pub bracketed_paste: bool,
}

/// What a shell marked, with `OSC 133`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MarkKind {
    /// Where its prompt starts (`A`).
    Prompt,
    /// Where the command you type starts, after the prompt (`B`).
    Command,
    /// Where the command's output starts, once it runs (`C`).
    Output,
    /// Where the command ended (`D`), with its exit code if the shell said.
    Done(Option<i32>),
}

impl MarkKind {
    /// The kind `OSC 133;...` names, from what follows `133;`.
    fn parse(sequence: &[u8]) -> Option<Self> {
        let mut parts = sequence.split(|&b| b == b';');
        Some(match parts.next()? {
            b"A" => Self::Prompt,
            b"B" => Self::Command,
            b"C" => Self::Output,
            b"D" => Self::Done(
                parts
                    .next()
                    .and_then(|code| std::str::from_utf8(code).ok()?.parse().ok()),
            ),
            _ => return None,
        })
    }

    /// What `OSC 133;` is followed by to mark this.
    fn sequence(self) -> String {
        match self {
            Self::Prompt => "A".to_owned(),
            Self::Command => "B".to_owned(),
            Self::Output => "C".to_owned(),
            Self::Done(None) => "D".to_owned(),
            Self::Done(Some(code)) => format!("D;{code}"),
        }
    }
}

/// A notification a program sent (`OSC 9;BODY` or
/// `OSC 777;notify;TITLE;BODY`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Notice {
    pub title: Option<String>,
    pub body: String,
}

/// How far a program says it got (`OSC 9;4;STATE;PERCENT`, as Windows Terminal reads it).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Progress {
    pub state: ProgressState,
    /// 0 to 100, when the program gave one.
    pub percent: Option<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProgressState {
    /// Going, `percent` of the way (1).
    Going,
    /// Failed (2).
    Error,
    /// Busy, with no telling how far (3).
    Busy,
    /// Paused, or going with a warning (4).
    Paused,
}

impl ProgressState {
    pub fn name(self) -> &'static str {
        match self {
            Self::Going => "going",
            Self::Error => "error",
            Self::Busy => "busy",
            Self::Paused => "paused",
        }
    }
}

/// What a program told with `OSC 9` or `OSC 777`.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Told {
    Notice(Notice),
    /// Its progress, or none any more (state 0).
    Progress(Option<Progress>),
}

impl Told {
    /// What `sequence` tells: the whole OSC's text, like `9;done`. Other
    /// `9;N;` codes of the same family and `777` other than `notify` tell nothing.
    fn parse(sequence: &[u8]) -> Option<Self> {
        let text = String::from_utf8_lossy(sequence);
        if let Some(rest) = text.strip_prefix("777;notify;") {
            let (title, body) = rest.split_once(';').unwrap_or((rest, ""));
            let title = (!title.is_empty()).then(|| title.to_owned());
            return Some(Self::Notice(Notice {
                title,
                body: body.to_owned(),
            }));
        }
        let rest = text.strip_prefix("9;")?;
        // ConEmu's codes are a number, alone or before a `;`; anything else
        // is a notification's text.
        let (code, args) = rest.split_once(';').unwrap_or((rest, ""));
        if code.is_empty() || !code.bytes().all(|b| b.is_ascii_digit()) {
            return Some(Self::Notice(Notice {
                title: None,
                body: rest.to_owned(),
            }));
        }
        if code != "4" {
            return None;
        }
        let (state, percent) = args.split_once(';').unwrap_or((args, ""));
        let percent = percent.parse::<u8>().ok().map(|p| p.min(100));
        let state = match state {
            "1" => ProgressState::Going,
            "2" => ProgressState::Error,
            "3" => ProgressState::Busy,
            "4" => ProgressState::Paused,
            _ => return Some(Self::Progress(None)),
        };
        Some(Self::Progress(Some(Progress { state, percent })))
    }
}

/// How many notifications a terminal keeps until they're taken.
const NOTICES: usize = 16;

/// A place a shell marked, on line `line`, counting from the terminal's
/// first line as scrollback does, at byte `col` of that line's text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Mark {
    pub line: u64,
    pub col: usize,
    pub kind: MarkKind,
}

/// The most marks a terminal keeps, the oldest going first.
const MARKS: usize = 10_000;

/// Lines of scrollback: `rows[0]` is line `first`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Scrollback {
    pub first: u64,
    pub rows: Vec<Row>,
}

/// How many lines may scroll off in one read before they move to the
/// scrollback. More than a read can hold.
const OVERFLOW: usize = 100_000;

pub struct Terminal {
    shared: Arc<Shared>,
    input: Sender<Vec<u8>>,
    /// This side of the pseudo terminal.
    master: OwnedFd,
    /// The program it started.
    pid: i32,
    /// Whether the program was waited for already, so its number may be
    /// another's.
    waited: bool,
    title: Arc<Mutex<Option<String>>>,
    copied: Arc<Mutex<Option<String>>>,
    exit: Arc<Mutex<Option<u32>>>,
    /// The name of the program it started, like "nu" or "cargo".
    program: String,
    /// Closing it stops the thread that reads the output, which gives what
    /// came of something unfinished, or none if the program ended; none once
    /// the terminal was handed over.
    reading: Option<(UnixStream, std::thread::JoinHandle<Option<Vec<u8>>>)>,
}

struct Shared {
    term: Mutex<Term<Listener>>,
    /// Locked after `term` when both are.
    graphics: Mutex<Graphics>,
    scrollback: Mutex<Lines>,
    /// The shell's marks, oldest first.
    marks: Mutex<VecDeque<Mark>>,
    /// How many marks the shell has made, kept or not.
    made: AtomicU64,
    /// The folder the shell last said it's in, or the one it started in.
    cwd: Mutex<Option<PathBuf>>,
    /// Notifications not taken yet, oldest first, the latest `NOTICES`.
    notices: Mutex<VecDeque<Notice>>,
    /// How far the program last said it got.
    progress: Mutex<Option<Progress>>,
    /// Whether an `Output` event was sent that no read has answered yet.
    /// Each read clears it before reading, so output that lands during a
    /// read sends another event.
    unread: AtomicBool,
    /// A cell's size in pixels on the client's screen.
    cell: Mutex<(u16, u16)>,
}

struct Lines {
    first: u64,
    rows: VecDeque<Row>,
    limit: usize,
}

impl Lines {
    fn push(&mut self, row: Row) {
        self.rows.push_back(row);
        while self.rows.len() > self.limit {
            self.rows.pop_front();
            self.first += 1;
        }
    }
}

impl Terminal {
    /// Starts `options.command` in a new pseudo terminal. Output and the
    /// program's end arrive on `events`.
    pub fn spawn(id: TerminalId, options: &Options, events: Sender<Event>) -> io::Result<Self> {
        let (rows, cols) = fit(options.rows, options.cols);
        let pair = portable_pty::native_pty_system()
            .openpty(pty_size(rows, cols, options.cell))
            .map_err(io::Error::other)?;
        let child = pair
            .slave
            .spawn_command(command(options))
            .map_err(io::Error::other)?;
        drop(pair.slave);
        let raw = pair
            .master
            .as_raw_fd()
            .ok_or_else(|| io::Error::other("the terminal has no file"))?;
        let program = Program {
            master: handover::owned(raw)?,
            pid: child
                .process_id()
                .and_then(|pid| i32::try_from(pid).ok())
                .ok_or_else(|| io::Error::other("the program has no process id"))?,
            name: program_name(options),
            ended: None,
        };
        Self::hold(id, program, options, events, &[])
    }

    /// Holds `program`, whose output so far is `before`, as `options` say.
    fn hold(
        id: TerminalId,
        program: Program,
        options: &Options,
        events: Sender<Event>,
        before: &[Vec<u8>],
    ) -> io::Result<Self> {
        let (rows, cols) = fit(options.rows, options.cols);
        let Program {
            master,
            pid,
            name,
            ended: waited,
        } = program;
        let mut writer = File::from(master.try_clone()?);
        let (input, inputs) = crossbeam_channel::unbounded::<Vec<u8>>();
        std::thread::Builder::new()
            .name("greed-terminal-in".into())
            .spawn(move || {
                for bytes in inputs {
                    if writer.write_all(&bytes).is_err() {
                        break;
                    }
                }
            })?;

        let title = Arc::new(Mutex::new(None));
        let copied = Arc::new(Mutex::new(None));
        let listener = Listener {
            input: input.clone(),
            title: title.clone(),
            copied: copied.clone(),
        };
        let config = Config {
            scrolling_history: OVERFLOW,
            kitty_keyboard: true,
            ..Config::default()
        };
        let size = Size::new(rows, cols);
        let shared = Arc::new(Shared {
            term: Mutex::new(Term::new(config, &size, listener)),
            scrollback: Mutex::new(Lines {
                first: 0,
                rows: VecDeque::new(),
                limit: options.scrollback,
            }),
            graphics: Mutex::new(Graphics::default()),
            marks: Mutex::new(VecDeque::new()),
            made: AtomicU64::new(0),
            cwd: Mutex::new(options.cwd.clone()),
            notices: Mutex::new(VecDeque::new()),
            progress: Mutex::new(None),
            unread: AtomicBool::new(false),
            cell: Mutex::new(options.cell),
        });
        let exit = Arc::new(Mutex::new(None));
        let mut reader = Reading::new(id, shared.clone(), events.clone(), input.clone());
        for bytes in before.iter().flat_map(|part| part.chunks(64 * 1024)) {
            reader.take(bytes);
        }
        let output = File::from(master.try_clone()?);
        let (stop, stopped) = UnixStream::pair()?;
        let ended = exit.clone();
        let out = std::thread::Builder::new()
            .name("greed-terminal-out".into())
            .spawn(move || {
                if !pump(&mut reader, output, &stopped) {
                    return Some(reader.finish());
                }
                let (code, signaled) = waited.unwrap_or_else(|| wait_for(pid));
                *lock(&ended) = Some(code);
                let _ = events.send(Event::Exited(id, code, signaled));
                None
            })?;
        Ok(Terminal {
            shared,
            input,
            master,
            pid,
            waited: waited.is_some(),
            title,
            copied,
            exit,
            program: name,
            reading: Some((stop, out)),
        })
    }

    /// The visible grid and the cursor.
    pub fn screen(&self) -> Screen {
        self.shared.unread.store(false, Ordering::Release);
        let term = lock(&self.shared.term);
        let graphics = lock(&self.shared.graphics);
        let grid = term.grid();
        let mode = *term.mode();
        let point = grid.cursor.point;
        let mut cursor = None;
        let rows = (0..grid.screen_lines())
            .map(|r| {
                let line = Line(i32::try_from(r).unwrap_or(i32::MAX));
                let at = (mode.contains(TermMode::SHOW_CURSOR) && point.line == line)
                    .then_some(point.column.0);
                let (row, offset) = row(&grid[line], grid.columns(), at, &graphics);
                if at.is_some() {
                    cursor = Some((r, offset));
                }
                row
            })
            .collect();
        Screen {
            rows,
            cursor,
            alternate: mode.contains(TermMode::ALT_SCREEN),
        }
    }

    /// The scrollback from line `from` on, or from the oldest line still
    /// kept if `from` is gone.
    pub fn scrollback(&self, from: u64) -> Scrollback {
        self.shared.unread.store(false, Ordering::Release);
        let lines = lock(&self.shared.scrollback);
        let skip = usize::try_from(from.saturating_sub(lines.first)).unwrap_or(usize::MAX);
        Scrollback {
            first: lines
                .first
                .max(from.min(lines.first + lines.rows.len() as u64)),
            rows: lines.rows.iter().skip(skip).cloned().collect(),
        }
    }

    /// The folder the shell last said it's in (`OSC 7`), or the one it
    /// started in.
    pub fn cwd(&self) -> Option<PathBuf> {
        lock(&self.shared.cwd).clone()
    }

    /// The notifications the program sent since this was last asked,
    /// oldest first.
    pub fn take_notices(&self) -> Vec<Notice> {
        lock(&self.shared.notices).drain(..).collect()
    }

    /// How far the program last said it got, if it says.
    pub fn progress(&self) -> Option<Progress> {
        *lock(&self.shared.progress)
    }

    /// How many marks the shell has made so far, to tell when there are new
    /// ones without asking for them all.
    pub fn marks_made(&self) -> u64 {
        self.shared.made.load(Ordering::Acquire)
    }

    /// The marks the shell made on line `from` and after, oldest first.
    pub fn marks(&self, from: u64) -> Vec<Mark> {
        lock(&self.shared.marks)
            .iter()
            .filter(|mark| mark.line >= from)
            .copied()
            .collect()
    }

    /// Sends `bytes` to the program as if typed.
    pub fn write(&self, bytes: Vec<u8>) {
        let _ = self.input.send(bytes);
    }

    /// Sends `key` the way a terminal encodes it for the program's modes.
    pub fn key(&self, key: Key) {
        let mode = *lock(&self.shared.term).mode();
        let bytes = encode_key(key, mode);
        if !bytes.is_empty() {
            self.write(bytes);
        }
    }

    /// The modes the program set. Line input and echo come from the
    /// terminal's settings, and count as on where the system can't say.
    pub fn modes(&self) -> Modes {
        let mode = *lock(&self.shared.term).mode();
        let (canonical, echo) =
            nix::sys::termios::tcgetattr(&self.master).map_or((true, true), |termios| {
                let flags = termios.local_flags;
                (
                    flags.contains(LocalFlags::ICANON),
                    flags.contains(LocalFlags::ECHO),
                )
            });
        Modes {
            alternate: mode.contains(TermMode::ALT_SCREEN),
            canonical,
            echo,
            mouse: mode.intersects(TermMode::MOUSE_MODE),
            app_cursor: mode.contains(TermMode::APP_CURSOR),
            bracketed_paste: mode.contains(TermMode::BRACKETED_PASTE),
        }
    }

    /// Whether the program asked for mouse events, as editors and `htop` do.
    pub fn wants_mouse(&self) -> bool {
        lock(&self.shared.term)
            .mode()
            .intersects(TermMode::MOUSE_MODE)
    }

    /// Sends `mouse` to the program, its `col` and `row` a cell of the
    /// program's screen, if it asked for that kind of event. Returns whether
    /// it did.
    pub fn mouse(&self, mouse: Mouse) -> bool {
        let mode = *lock(&self.shared.term).mode();
        match encode_mouse(mouse, mode) {
            Some(bytes) => {
                self.write(bytes);
                true
            }
            None => false,
        }
    }

    /// Sends pasted text, marked as a paste when the program asked for that.
    pub fn paste(&self, text: &str) {
        let bracketed = lock(&self.shared.term)
            .mode()
            .contains(TermMode::BRACKETED_PASTE);
        let bytes = if bracketed {
            format!("\x1b[200~{}\x1b[201~", text.replace('\x1b', ""))
        } else {
            text.replace("\r\n", "\r").replace('\n', "\r")
        };
        self.write(bytes.into_bytes());
    }

    /// Changes the size in cells, and the size of a cell in pixels.
    pub fn resize(&self, rows: u16, cols: u16, cell: (u16, u16)) -> io::Result<()> {
        let (rows, cols) = fit(rows, cols);
        *lock(&self.shared.cell) = cell;
        self.set_size(pty_size(rows, cols, cell))?;
        lock(&self.shared.term).resize(Size::new(rows, cols));
        self.shared.unread.store(false, Ordering::Release);
        Ok(())
    }

    fn set_size(&self, size: PtySize) -> io::Result<()> {
        let size = rustix::termios::Winsize {
            ws_row: size.rows,
            ws_col: size.cols,
            ws_xpixel: size.pixel_width,
            ws_ypixel: size.pixel_height,
        };
        Ok(rustix::termios::tcsetwinsize(&self.master, size)?)
    }

    /// The process group in the foreground.
    fn foreground(&self) -> Option<i32> {
        nix::unistd::tcgetpgrp(&self.master)
            .ok()
            .map(nix::unistd::Pid::as_raw)
            .filter(|group| *group > 0)
    }

    /// The image placed with id `id`, which rows name.
    pub fn image(&self, id: ImageId) -> Option<Arc<Image>> {
        lock(&self.shared.graphics)
            .placed
            .get(&id.0)
            .map(|placed| placed.image.clone())
    }

    /// What the program copied (OSC 52) since this was last asked, if
    /// anything.
    pub fn take_copied(&self) -> Option<String> {
        lock(&self.copied).take()
    }

    /// What the program called the window, if it did.
    pub fn title(&self) -> Option<String> {
        lock(&self.title).clone()
    }

    /// The name of the program it started, like "nu" or "cargo": its file
    /// name, or the shell's for a terminal started without a command.
    pub fn program(&self) -> &str {
        &self.program
    }

    /// The program's exit code, once it has ended.
    pub fn exit_code(&self) -> Option<u32> {
        *lock(&self.exit)
    }

    /// Whether a program other than the one it started is in the
    /// foreground, like a command its shell runs. False once it has ended.
    pub fn busy(&self) -> bool {
        if self.exit_code().is_some() {
            return false;
        }
        self.foreground().is_some_and(|leader| leader != self.pid)
    }

    pub fn kill(&mut self) {
        use nix::sys::signal::{Signal, kill};
        if self.exit_code().is_none() && !self.waited {
            let _ = kill(nix::unistd::Pid::from_raw(self.pid), Signal::SIGHUP);
        }
    }

    /// Interrupts the program as ctrl-c does: SIGINT to what runs in the
    /// foreground. Typed, ctrl-c reaches nothing until the program has made
    /// the terminal its own, just after it starts; this reaches it then too.
    /// Returns whether it went.
    pub fn interrupt(&self) -> bool {
        use nix::sys::signal::{Signal, kill, killpg};
        use nix::unistd::Pid;
        if self.exit_code().is_some() {
            return false;
        }
        let pid = Pid::from_raw(self.pid);
        self.foreground()
            .is_some_and(|group| killpg(Pid::from_raw(group), Signal::SIGINT).is_ok())
            || !self.waited
                && (killpg(pid, Signal::SIGINT).is_ok() || kill(pid, Signal::SIGINT).is_ok())
    }
}

impl Drop for Terminal {
    fn drop(&mut self) {
        if self.reading.is_some() {
            self.kill();
        }
    }
}

/// The file name of the program `options` starts: its command's, or the
/// user's shell from `$SHELL` (`sh` without it).
fn program_name(options: &Options) -> String {
    let program = match options.command.as_deref() {
        Some([program, ..]) => program.clone(),
        _ => std::env::var("SHELL").unwrap_or_else(|_| "sh".to_owned()),
    };
    std::path::Path::new(&program).file_name().map_or_else(
        || program.clone(),
        |name| name.to_string_lossy().into_owned(),
    )
}

fn command(options: &Options) -> CommandBuilder {
    let mut command = match options.command.as_deref() {
        Some([program, args @ ..]) => {
            let mut command = CommandBuilder::new(program);
            command.args(args);
            command
        }
        _ => CommandBuilder::new_default_prog(),
    };
    command.env("TERM", "xterm-256color");
    command.env("COLORTERM", "truecolor");
    if let Some(cwd) = &options.cwd {
        command.cwd(cwd);
    }
    for (key, value) in &options.env {
        match value {
            Some(value) => command.env(key, value),
            None => command.env_remove(key),
        }
    }
    command
}

/// The size programs see, in cells and in pixels, which image tools ask
/// for to size what they send.
fn pty_size(rows: u16, cols: u16, cell: (u16, u16)) -> PtySize {
    PtySize {
        rows,
        cols,
        pixel_width: cols.saturating_mul(cell.0),
        pixel_height: rows.saturating_mul(cell.1),
    }
}

/// A program running in a pseudo terminal: this side of the terminal, its
/// process, which is this one's child, and its name.
struct Program {
    master: OwnedFd,
    pid: i32,
    name: String,
    /// How it ended, if it was waited for already.
    ended: Option<(u32, bool)>,
}

/// Waits for the child `pid` to end: its exit code, and whether a signal
/// ended it.
fn wait_for(pid: i32) -> (u32, bool) {
    use nix::errno::Errno;
    loop {
        match nix::sys::wait::waitpid(nix::unistd::Pid::from_raw(pid), None) {
            Ok(status) => {
                if let Some(how) = how_it_ended(status) {
                    return how;
                }
            }
            Err(Errno::EINTR) => {}
            Err(_) => return (1, false),
        }
    }
}

/// The exit code, and whether a signal ended it, of a program that has.
fn how_it_ended(status: nix::sys::wait::WaitStatus) -> Option<(u32, bool)> {
    use nix::sys::wait::WaitStatus;
    match status {
        WaitStatus::Exited(_, code) => Some((u32::try_from(code).unwrap_or(1), false)),
        WaitStatus::Signaled(..) => Some((1, true)),
        _ => None,
    }
}

/// Feeds `reader` what comes from `output` until the program ends, which
/// is true, or `stopped` is closed or written to.
fn pump(reader: &mut Reading, mut output: File, stopped: &UnixStream) -> bool {
    use nix::poll::{PollFd, PollFlags, PollTimeout, poll};
    let mut buf = vec![0; 64 * 1024];
    loop {
        let mut waiting = [
            PollFd::new(stopped.as_fd(), PollFlags::POLLIN),
            PollFd::new(output.as_fd(), PollFlags::POLLIN),
        ];
        match poll(&mut waiting, PollTimeout::NONE) {
            Ok(_) => {}
            Err(nix::errno::Errno::EINTR) => continue,
            Err(_) => return true,
        }
        if waiting[0].any() != Some(false) {
            return false;
        }
        match output.read(&mut buf) {
            Ok(0) => return true,
            Ok(n) => reader.take(&buf[..n]),
            Err(err) if err.kind() == io::ErrorKind::Interrupted => {}
            // EIO once the program and everything it started have gone.
            Err(_) => return true,
        }
    }
}

/// Feeds the program's output to the emulator, with images cut out and
/// placed, and the replies they call for sent to `replies`.
struct Reading {
    id: TerminalId,
    shared: Arc<Shared>,
    events: Sender<Event>,
    replies: Sender<Vec<u8>>,
    processor: Processor,
    splitter: Splitter,
    /// The end of what came last.
    tail: Vec<u8>,
}

/// How much of the end of the output is kept, for a sequence cut in two.
const TAIL: usize = 256;

impl Reading {
    fn new(
        id: TerminalId,
        shared: Arc<Shared>,
        events: Sender<Event>,
        replies: Sender<Vec<u8>>,
    ) -> Self {
        Self {
            id,
            shared,
            events,
            replies,
            processor: Processor::new(),
            splitter: Splitter::default(),
            tail: Vec::new(),
        }
    }

    /// Shows what the emulator holds back for a program that draws in one
    /// go, and gives the start of what hasn't ended yet, for the next
    /// reader.
    fn finish(mut self) -> Vec<u8> {
        let mut term = lock(&self.shared.term);
        let graphics = lock(&self.shared.graphics);
        self.processor.stop_sync(&mut *term);
        keep_scrollback(&mut term, &graphics, &mut lock(&self.shared.scrollback));
        let mut rest = graphics.unfinished();
        match self.splitter.unfinished() {
            Some(held) => rest.extend(held),
            None => rest.extend_from_slice(handover::unfinished(&self.tail)),
        }
        rest
    }

    fn take(&mut self, bytes: &[u8]) {
        let end = &bytes[bytes.len().saturating_sub(TAIL)..];
        self.tail
            .drain(..(self.tail.len() + end.len()).saturating_sub(TAIL));
        self.tail.extend_from_slice(end);
        let Self {
            shared,
            replies,
            processor,
            splitter,
            ..
        } = self;
        {
            let mut term = lock(&shared.term);
            let mut graphics = lock(&shared.graphics);
            let cell = *lock(&shared.cell);
            splitter.split(bytes, |piece| match piece {
                Piece::Bytes(bytes) => processor.advance(&mut *term, bytes),
                Piece::Kitty(command) => {
                    if let Some(reply) = graphics.kitty(&command, &mut term, cell) {
                        let _ = replies.send(reply.into_bytes());
                    }
                }
                Piece::Iterm(command) => graphics.iterm(&command, &mut term, cell),
                Piece::Prompt(sequence) => {
                    if let Some(kind) = MarkKind::parse(&sequence) {
                        mark(&term, &graphics, &lock(&shared.scrollback), &*shared, kind);
                    }
                }
                Piece::Cwd(uri) => {
                    if let Some(path) = cwd_from(&uri) {
                        *lock(&shared.cwd) = Some(path);
                    }
                }
                Piece::Notice(sequence) => match Told::parse(&sequence) {
                    Some(Told::Notice(notice)) => {
                        let mut notices = lock(&shared.notices);
                        notices.push_back(notice);
                        if notices.len() > NOTICES {
                            notices.pop_front();
                        }
                    }
                    Some(Told::Progress(progress)) => *lock(&shared.progress) = progress,
                    None => {}
                },
            });
            keep_scrollback(&mut term, &graphics, &mut lock(&shared.scrollback));
        }
        if !shared.unread.swap(true, Ordering::AcqRel) {
            let _ = self.events.send(Event::Output(self.id));
        }
    }
}

/// The folder in an `OSC 7` URI, `file://HOST/PATH` with the path
/// percent-encoded.
fn cwd_from(uri: &[u8]) -> Option<PathBuf> {
    let rest = uri.strip_prefix(b"file://")?;
    let path = &rest[rest.iter().position(|&b| b == b'/')?..];
    let mut bytes = Vec::with_capacity(path.len());
    let mut i = 0;
    while i < path.len() {
        let hex = path
            .get(i + 1..i + 3)
            .filter(|h| path[i] == b'%' && h.iter().all(u8::is_ascii_hexdigit))
            .and_then(|h| u8::from_str_radix(std::str::from_utf8(h).ok()?, 16).ok());
        if let Some(byte) = hex {
            bytes.push(byte);
            i += 3;
        } else {
            bytes.push(path[i]);
            i += 1;
        }
    }
    Some(PathBuf::from(OsString::from_vec(bytes)))
}

/// Keeps a mark of `kind` where the cursor is. Lines that scrolled off but
/// haven't moved to `lines` yet count, so the number is the one the line
/// will have in the scrollback. A full screen program's screen has no
/// lines to keep, so marks there are dropped.
fn mark(
    term: &Term<Listener>,
    graphics: &Graphics,
    lines: &Lines,
    shared: &Shared,
    kind: MarkKind,
) {
    if term.mode().contains(TermMode::ALT_SCREEN) {
        return;
    }
    let grid = term.grid();
    let point = grid.cursor.point;
    let line = lines.first
        + lines.rows.len() as u64
        + grid.history_size() as u64
        + u64::try_from(point.line.0).unwrap_or(0);
    let col = row(
        &grid[point.line],
        grid.columns(),
        Some(point.column.0),
        graphics,
    )
    .1;
    let mut marks = lock(&shared.marks);
    marks.push_back(Mark { line, col, kind });
    if marks.len() > MARKS {
        marks.pop_front();
    }
    shared.made.fetch_add(1, Ordering::Release);
}

/// Moves the lines that scrolled off the emulator's screen into `lines`.
fn keep_scrollback(term: &mut Term<Listener>, graphics: &Graphics, lines: &mut Lines) {
    let grid = term.grid();
    let history = grid.history_size();
    if history == 0 {
        return;
    }
    let cols = grid.columns();
    for back in (1..=history).rev() {
        let line = Line(-i32::try_from(back).unwrap_or(i32::MAX));
        lines.push(row(&grid[line], cols, None, graphics).0);
    }
    term.grid_mut().clear_history();
}

/// The text and styles of `cells`, without trailing blanks, and the byte
/// offset of column `cursor`, which the text reaches when given.
fn row(
    cells: &GridRow<Cell>,
    cols: usize,
    cursor: Option<usize>,
    graphics: &Graphics,
) -> (Row, usize) {
    let blank = |cell: &Cell| {
        cell.c == ' '
            && cell.bg == TermColor::Named(NamedColor::Background)
            && !cell
                .flags
                .intersects(Flags::INVERSE | Flags::ALL_UNDERLINES)
            && cell.image().is_none()
    };
    let end = (0..cols)
        .rev()
        .find(|&c| !blank(&cells[Column(c)]))
        .map_or(0, |c| c + 1)
        .max(cursor.unwrap_or(0));
    let mut row = Row::default();
    let mut offset = 0;
    let mut run: Option<(Style, usize)> = None;
    for c in 0..end {
        if Some(c) == cursor {
            offset = row.text.len();
        }
        let cell = &cells[Column(c)];
        if cell
            .flags
            .intersects(Flags::WIDE_CHAR_SPACER | Flags::LEADING_WIDE_CHAR_SPACER)
        {
            continue;
        }
        let style = cell_style(cell);
        if run.as_ref().is_none_or(|(s, _)| *s != style) {
            finish_run(&mut row, run.take());
            run = Some((style, row.text.len()));
        }
        if let Some(piece) = cell.image() {
            add_image(&mut row, piece, graphics);
        }
        let start = row.text.len();
        row.text.push(if cell.flags.contains(Flags::HIDDEN) {
            ' '
        } else {
            cell.c
        });
        row.text.extend(cell.zerowidth().unwrap_or_default());
        if let Some(link) = cell.hyperlink() {
            add_link(&mut row, start, link.uri());
        }
    }
    finish_run(&mut row, run);
    row.wrapped = cells[Column(cols - 1)].flags.contains(Flags::WRAPLINE);
    if cursor == Some(end) {
        offset = row.text.len();
    }
    (row, offset)
}

/// Adds the image cell about to be written to the end of `row`, to the
/// run before it if it carries on from there.
fn add_image(row: &mut Row, piece: ImagePiece, graphics: &Graphics) {
    let Some(placed) = graphics.placed.get(&piece.id) else {
        return;
    };
    let width = |image: &RowImage| u16::try_from(row.text.len() - image.from).unwrap_or(u16::MAX);
    let carries_on = row.images.last().is_some_and(|last| {
        last.id.0 == piece.id
            && last.row == piece.row
            && u32::from(last.col) + u32::from(width(last)) == u32::from(piece.col)
    });
    if !carries_on {
        row.images.push(RowImage {
            from: row.text.len(),
            id: ImageId(piece.id),
            col: piece.col,
            row: piece.row,
            cols: placed.cols,
            rows: placed.rows,
        });
    }
}

/// Adds the cell just written, from byte `start`, to the link run before it
/// if it carries on with the same link, or starts a new one.
fn add_link(row: &mut Row, start: usize, uri: &str) {
    match row.links.last_mut() {
        Some(last) if last.to == start && &*last.uri == uri => last.to = row.text.len(),
        _ => row.links.push(RowLink {
            from: start,
            to: row.text.len(),
            uri: uri.into(),
        }),
    }
}

fn finish_run(row: &mut Row, run: Option<(Style, usize)>) {
    if let Some((style, from)) = run
        && style != Style::default()
    {
        row.spans.push(Span {
            from,
            to: row.text.len(),
            style: style.inline_name().into(),
        });
    }
}

fn cell_style(cell: &Cell) -> Style {
    let flag = |f: Flags| cell.flags.contains(f).then_some(true);
    let underline = [
        (Flags::UNDERLINE, Underline::Line),
        (Flags::DOUBLE_UNDERLINE, Underline::Double),
        (Flags::UNDERCURL, Underline::Curl),
        (Flags::DOTTED_UNDERLINE, Underline::Dotted),
        (Flags::DASHED_UNDERLINE, Underline::Dashed),
    ]
    .into_iter()
    .find_map(|(f, kind)| cell.flags.contains(f).then_some(kind));
    Style {
        fg: color(cell.fg),
        bg: color(cell.bg),
        underline,
        underline_color: cell.underline_color().and_then(color),
        bold: flag(Flags::BOLD),
        italic: flag(Flags::ITALIC),
        dim: flag(Flags::DIM),
        reverse: flag(Flags::INVERSE),
        strikethrough: flag(Flags::STRIKEOUT),
        ..Style::default()
    }
}

/// A terminal color as a theme color; the default colors are left out so
/// the editor's own show.
fn color(color: TermColor) -> Option<Color> {
    match color {
        TermColor::Spec(Rgb { r, g, b }) => Some(Color::Rgb(r, g, b)),
        TermColor::Indexed(i) => Some(indexed(i)),
        TermColor::Named(named) => {
            let n = named as usize;
            let dim = NamedColor::DimBlack as usize;
            match n {
                0..16 => u8::try_from(n).ok().map(Color::Ansi),
                _ if (dim..dim + 8).contains(&n) => u8::try_from(n - dim).ok().map(Color::Ansi),
                _ => None,
            }
        }
    }
}

/// One of the 256 colors: the 16 terminal colors, a 6x6x6 cube, then 24
/// greys.
fn indexed(i: u8) -> Color {
    match i {
        0..16 => Color::Ansi(i),
        16..232 => {
            let level = |v: u8| if v == 0 { 0 } else { 55 + v * 40 };
            let i = i - 16;
            Color::Rgb(level(i / 36), level(i / 6 % 6), level(i % 6))
        }
        _ => {
            let grey = 8 + (i - 232) * 10;
            Color::Rgb(grey, grey, grey)
        }
    }
}

/// The bytes a terminal sends for `key` under the program's `mode`: in the
/// kitty protocol if it asked for that, otherwise as xterm does.
fn encode_key(key: Key, mode: TermMode) -> Vec<u8> {
    if let Some(bytes) = encode_kitty_key(key, mode) {
        return bytes;
    }
    let app_cursor = mode.contains(TermMode::APP_CURSOR);
    let ctrl = key.mods.contains(Mods::CTRL);
    let alt = key.mods.contains(Mods::ALT);
    let shift = key.mods.contains(Mods::SHIFT);
    let m = 1 + u8::from(shift) + 2 * u8::from(alt) + 4 * u8::from(ctrl);
    let letter = |end: char, app: bool| {
        if m > 1 {
            format!("\x1b[1;{m}{end}")
        } else if app {
            format!("\x1bO{end}")
        } else {
            format!("\x1b[{end}")
        }
        .into_bytes()
    };
    let tilde = |n: u8| {
        if m > 1 {
            format!("\x1b[{n};{m}~")
        } else {
            format!("\x1b[{n}~")
        }
        .into_bytes()
    };
    let bytes: Vec<u8> = match key.code {
        KeyCode::Up => return letter('A', app_cursor),
        KeyCode::Down => return letter('B', app_cursor),
        KeyCode::Right => return letter('C', app_cursor),
        KeyCode::Left => return letter('D', app_cursor),
        KeyCode::Home => return letter('H', app_cursor),
        KeyCode::End => return letter('F', app_cursor),
        KeyCode::Insert => return tilde(2),
        KeyCode::Delete => return tilde(3),
        KeyCode::PageUp => return tilde(5),
        KeyCode::PageDown => return tilde(6),
        KeyCode::F(n @ 1..=4) => return letter(char::from(b"PQRS"[usize::from(n - 1)]), true),
        KeyCode::F(n) => {
            return match n {
                5 => tilde(15),
                6..=10 => tilde(n + 11),
                11 | 12 => tilde(n + 12),
                _ => Vec::new(),
            };
        }
        KeyCode::Enter => b"\r".to_vec(),
        KeyCode::Tab if shift => return b"\x1b[Z".to_vec(),
        KeyCode::Tab => b"\t".to_vec(),
        KeyCode::Backspace if ctrl => b"\x08".to_vec(),
        KeyCode::Backspace => b"\x7f".to_vec(),
        KeyCode::Esc => b"\x1b".to_vec(),
        KeyCode::Char(c) if ctrl => control(c),
        KeyCode::Char(c) => c.to_string().into_bytes(),
    };
    if alt {
        [b"\x1b".as_slice(), &bytes].concat()
    } else {
        bytes
    }
}

/// `key` in the kitty keyboard protocol, for a program that turned it on,
/// or `None` where it's sent as xterm sends it. Only presses are sent, and
/// a shifted symbol is reported as itself: which key types it depends on
/// the keyboard layout, which keys don't carry.
fn encode_kitty_key(key: Key, mode: TermMode) -> Option<Vec<u8>> {
    if !mode.intersects(TermMode::KITTY_KEYBOARD_PROTOCOL) {
        return None;
    }
    let all = mode.contains(TermMode::REPORT_ALL_KEYS_AS_ESC);
    let ctrl = key.mods.contains(Mods::CTRL);
    let alt = key.mods.contains(Mods::ALT);
    let (code, shifted) = match key.code {
        KeyCode::Char(c) => {
            let lower = c.to_lowercase().next().filter(|l| *l != c);
            (u32::from(lower.unwrap_or(c)), lower.map(|_| c))
        }
        KeyCode::Enter => (13, None),
        KeyCode::Tab => (9, None),
        KeyCode::Backspace => (127, None),
        KeyCode::Esc => (27, None),
        _ => return None,
    };
    let shift = key.mods.contains(Mods::SHIFT) || shifted.is_some();
    let m = 1 + u8::from(shift) + 2 * u8::from(alt) + 4 * u8::from(ctrl);
    let types_text = matches!(key.code, KeyCode::Char(_)) && !ctrl && !alt;
    let plain = key.code != KeyCode::Esc && (m == 1 || types_text);
    if plain && !all {
        return None;
    }
    let alternate = shifted
        .filter(|_| mode.contains(TermMode::REPORT_ALTERNATE_KEYS))
        .map(|c| format!(":{}", u32::from(c)))
        .unwrap_or_default();
    let rest = match key.code {
        KeyCode::Char(c) if types_text && mode.contains(TermMode::REPORT_ASSOCIATED_TEXT) => {
            format!(";{m};{}", u32::from(c))
        }
        _ if m > 1 => format!(";{m}"),
        _ => String::new(),
    };
    Some(format!("\x1b[{code}{alternate}{rest}u").into_bytes())
}

/// The bytes a terminal reports `mouse` with, in the encoding the program
/// asked for (SGR, UTF-8 or the original), or `None` if it didn't ask for
/// that kind of event.
fn encode_mouse(mouse: Mouse, mode: TermMode) -> Option<Vec<u8>> {
    if !mode.intersects(TermMode::MOUSE_MODE) {
        return None;
    }
    let sgr = mode.contains(TermMode::SGR_MOUSE);
    let button = |b: Button| match b {
        Button::Left => 0,
        Button::Middle => 1,
        Button::Right => 2,
    };
    let base: u32 = match mouse.kind {
        MouseKind::Press(b) => button(b),
        MouseKind::Release(b) if sgr => button(b),
        MouseKind::Release(_) => 3,
        MouseKind::Drag(b) if mode.intersects(TermMode::MOUSE_DRAG | TermMode::MOUSE_MOTION) => {
            32 + button(b)
        }
        MouseKind::Move if mode.contains(TermMode::MOUSE_MOTION) => 35,
        MouseKind::Drag(_) | MouseKind::Move => return None,
        MouseKind::ScrollUp => 64,
        MouseKind::ScrollDown => 65,
        MouseKind::ScrollLeft => 66,
        MouseKind::ScrollRight => 67,
    };
    let code =
        base + 4 * u32::from(mouse.shift) + 8 * u32::from(mouse.alt) + 16 * u32::from(mouse.ctrl);
    let (x, y) = (u32::from(mouse.col) + 1, u32::from(mouse.row) + 1);
    if sgr {
        let end = if matches!(mouse.kind, MouseKind::Release(_)) {
            'm'
        } else {
            'M'
        };
        return Some(format!("\x1b[<{code};{x};{y}{end}").into_bytes());
    }
    let mut bytes = b"\x1b[M".to_vec();
    for n in [code, x, y] {
        if mode.contains(TermMode::UTF8_MOUSE) {
            bytes.extend(char::from_u32(32 + n)?.to_string().bytes());
        } else {
            bytes.push(u8::try_from(32 + n).ok()?);
        }
    }
    Some(bytes)
}

/// What ctrl and `c` send: a control character where there is one.
fn control(c: char) -> Vec<u8> {
    let byte = match c.to_ascii_lowercase() {
        ' ' | '@' | '2' => 0,
        c @ 'a'..='z' => c as u8 - b'a' + 1,
        '[' | '3' => 27,
        '\\' | '4' => 28,
        ']' | '5' => 29,
        '^' | '6' => 30,
        '_' | '-' | '/' | '7' => 31,
        '?' | '8' => 127,
        _ => return c.to_string().into_bytes(),
    };
    vec![byte]
}

/// Answers the emulator's requests to write to the program, and keeps the
/// window title.
struct Listener {
    input: Sender<Vec<u8>>,
    title: Arc<Mutex<Option<String>>>,
    /// What the program last copied (OSC 52), until it's taken.
    copied: Arc<Mutex<Option<String>>>,
}

impl EventListener for Listener {
    fn send_event(&self, event: TermEvent) {
        match event {
            TermEvent::PtyWrite(text) => {
                let _ = self.input.send(text.into_bytes());
            }
            TermEvent::Title(title) => *lock(&self.title) = Some(title),
            TermEvent::ResetTitle => *lock(&self.title) = None,
            TermEvent::ClipboardStore(_, text) => *lock(&self.copied) = Some(text),
            _ => {}
        }
    }
}

/// `rows` and `cols` kept to at least one each and to no more than the
/// biggest screen drawn, so the grid fits in memory.
fn fit(rows: u16, cols: u16) -> (u16, u16) {
    let most = crate::render::Size::MAX;
    (rows.clamp(1, most.height), cols.clamp(1, most.width))
}

struct Size {
    rows: usize,
    cols: usize,
}

impl Size {
    fn new(rows: u16, cols: u16) -> Self {
        Size {
            rows: usize::from(rows.max(1)),
            cols: usize::from(cols.max(1)),
        }
    }
}

impl Dimensions for Size {
    fn total_lines(&self) -> usize {
        self.rows
    }

    fn screen_lines(&self) -> usize {
        self.rows
    }

    fn columns(&self) -> usize {
        self.cols
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(name: &str) -> Key {
        Key::parse(name).unwrap()
    }

    #[test]
    fn keys_are_sent_as_xterm_sends_them() {
        let sent = |name: &str| encode_key(key(name), TermMode::empty());
        assert_eq!(sent("a"), b"a");
        assert_eq!(sent("ctrl-c"), [3]);
        assert_eq!(sent("alt-b"), b"\x1bb");
        assert_eq!(sent("enter"), b"\r");
        assert_eq!(sent("backspace"), [0x7f]);
        assert_eq!(sent("up"), b"\x1b[A");
        assert_eq!(encode_key(key("up"), TermMode::APP_CURSOR), b"\x1bOA");
        assert_eq!(sent("ctrl-right"), b"\x1b[1;5C");
        assert_eq!(sent("shift-tab"), b"\x1b[Z");
        assert_eq!(sent("delete"), b"\x1b[3~");
        assert_eq!(sent("f1"), b"\x1bOP");
        assert_eq!(sent("f5"), b"\x1b[15~");
        assert_eq!(sent("f12"), b"\x1b[24~");
        assert_eq!(sent("ctrl-space"), [0]);
        assert_eq!(sent("é"), "é".as_bytes());
    }

    #[test]
    fn what_a_program_tells_is_read_as_a_notification_or_its_progress() {
        let told = |s: &str| Told::parse(s.as_bytes());
        let notice = |title: Option<&str>, body: &str| {
            Some(Told::Notice(Notice {
                title: title.map(str::to_owned),
                body: body.to_owned(),
            }))
        };
        assert_eq!(told("9;build done"), notice(None, "build done"));
        assert_eq!(
            told("9;42 files"),
            notice(None, "42 files"),
            "a number, then words"
        );
        assert_eq!(
            told("777;notify;Tests;all 40 pass"),
            notice(Some("Tests"), "all 40 pass")
        );
        assert_eq!(told("777;notify;;just a body"), notice(None, "just a body"));
        assert_eq!(
            told("777;notify;Only a title"),
            notice(Some("Only a title"), "")
        );
        assert_eq!(told("777;preexec"), None, "777 other than notify");
        let progress = |state, percent| Some(Told::Progress(Some(Progress { state, percent })));
        assert_eq!(told("9;4;1;42"), progress(ProgressState::Going, Some(42)));
        assert_eq!(told("9;4;2"), progress(ProgressState::Error, None));
        assert_eq!(told("9;4;3;0"), progress(ProgressState::Busy, Some(0)));
        assert_eq!(
            told("9;4;4;250"),
            progress(ProgressState::Paused, Some(100))
        );
        assert_eq!(
            told("9;4;0"),
            Some(Told::Progress(None)),
            "done with progress"
        );
        assert_eq!(told("9;4"), Some(Told::Progress(None)));
        assert_eq!(told("9;9;/home/me"), None, "ConEmu's other codes");
    }

    #[test]
    fn the_shells_folder_is_read_from_its_uri() {
        assert_eq!(
            cwd_from(b"file://box/home/me/my%20files"),
            Some(PathBuf::from("/home/me/my files"))
        );
        assert_eq!(
            cwd_from(b"file:///tmp"),
            Some(PathBuf::from("/tmp")),
            "no host"
        );
        assert_eq!(
            cwd_from(b"file://box/a%zz"),
            Some(PathBuf::from("/a%zz")),
            "not a byte"
        );
        assert_eq!(cwd_from(b"https://example.com/"), None);
    }

    #[test]
    fn marks_are_read_with_or_without_their_extras() {
        assert_eq!(MarkKind::parse(b"A;aid=7"), Some(MarkKind::Prompt));
        assert_eq!(MarkKind::parse(b"D"), Some(MarkKind::Done(None)));
        assert_eq!(MarkKind::parse(b"D;130"), Some(MarkKind::Done(Some(130))));
        assert_eq!(MarkKind::parse(b"P;k=i"), None, "kinds it doesn't use");
    }

    #[test]
    fn keys_are_sent_as_kitty_sends_them_to_programs_that_ask() {
        let sent = |name: &str, mode| String::from_utf8(encode_key(key(name), mode)).unwrap();
        let plain = TermMode::DISAMBIGUATE_ESC_CODES;
        // Text stays text; keys that collide with others get their own.
        assert_eq!(sent("a", plain), "a");
        assert_eq!(sent("A", plain), "A");
        assert_eq!(sent("enter", plain), "\r");
        assert_eq!(sent("esc", plain), "\x1b[27u");
        assert_eq!(sent("ctrl-c", plain), "\x1b[99;5u");
        assert_eq!(sent("ctrl-i", plain), "\x1b[105;5u");
        assert_eq!(sent("alt-b", plain), "\x1b[98;3u");
        assert_eq!(sent("ctrl-space", plain), "\x1b[32;5u");
        assert_eq!(sent("shift-enter", plain), "\x1b[13;2u");
        assert_eq!(sent("shift-tab", plain), "\x1b[9;2u");
        assert_eq!(sent("ctrl-backspace", plain), "\x1b[127;5u");
        assert_eq!(sent("ctrl-up", plain), "\x1b[1;5A");
        assert_eq!(sent("f5", plain), "\x1b[15~");
        // Every key, with the shifted key and the text it types if asked.
        let all = plain | TermMode::REPORT_ALL_KEYS_AS_ESC;
        assert_eq!(sent("a", all), "\x1b[97u");
        assert_eq!(sent("A", all), "\x1b[97;2u");
        assert_eq!(sent("enter", all), "\x1b[13u");
        let alternate = all | TermMode::REPORT_ALTERNATE_KEYS;
        assert_eq!(sent("A", alternate), "\x1b[97:65;2u");
        assert_eq!(sent("ctrl-a", alternate), "\x1b[97;5u");
        let text = all | TermMode::REPORT_ASSOCIATED_TEXT;
        assert_eq!(sent("A", text), "\x1b[97;2;65u");
        assert_eq!(sent("ctrl-a", text), "\x1b[97;5u");
    }

    #[test]
    fn the_mouse_is_reported_as_the_program_asked() {
        let at = |kind| Mouse {
            kind,
            col: 4,
            row: 2,
            ctrl: false,
            alt: false,
            shift: false,
        };
        let press = at(MouseKind::Press(Button::Left));
        assert_eq!(encode_mouse(press, TermMode::empty()), None, "not asked");
        let sgr = TermMode::MOUSE_REPORT_CLICK | TermMode::SGR_MOUSE;
        assert_eq!(encode_mouse(press, sgr).unwrap(), b"\x1b[<0;5;3M");
        let release = at(MouseKind::Release(Button::Left));
        assert_eq!(encode_mouse(release, sgr).unwrap(), b"\x1b[<0;5;3m");
        let scroll = at(MouseKind::ScrollDown);
        assert_eq!(encode_mouse(scroll, sgr).unwrap(), b"\x1b[<65;5;3M");
        // Drags only when asked for them; the original encoding adds 32.
        let drag = at(MouseKind::Drag(Button::Left));
        assert_eq!(encode_mouse(drag, sgr), None);
        let legacy = TermMode::MOUSE_DRAG;
        assert_eq!(encode_mouse(drag, legacy).unwrap(), b"\x1b[M@%#");
        let ctrl = Mouse {
            ctrl: true,
            ..press
        };
        assert_eq!(encode_mouse(ctrl, sgr).unwrap(), b"\x1b[<16;5;3M");
    }

    #[test]
    fn the_256_colors_are_the_usual_ones() {
        assert_eq!(indexed(1), Color::Ansi(1));
        assert_eq!(indexed(16), Color::Rgb(0, 0, 0));
        assert_eq!(indexed(196), Color::Rgb(255, 0, 0));
        assert_eq!(indexed(255), Color::Rgb(238, 238, 238));
        assert_eq!(color(TermColor::Named(NamedColor::Foreground)), None);
        assert_eq!(
            color(TermColor::Named(NamedColor::BrightRed)),
            Some(Color::Ansi(9))
        );
    }
}
