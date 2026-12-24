//! The window: a winit event loop that draws the session's frames and sends
//! keys, the mouse and its size back, as the TUI does in a terminal.

use std::borrow::Cow;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::thread::JoinHandle;
use std::time::Instant;

use crossbeam_channel::{Receiver, Sender};
use greed_core::SwitchTo;
use greed_core::keymap::{Key, KeyCode, Mods};
use greed_core::mouse::{Button, Mouse, MouseKind};
use greed_core::server::{Input, Output};
use winit::application::ApplicationHandler;
use winit::dpi::{LogicalSize, PhysicalPosition, PhysicalSize};
use winit::event::{ElementState, Ime, KeyEvent, MouseButton, MouseScrollDelta, WindowEvent};
use winit::event_loop::{
    ActiveEventLoop, ControlFlow, EventLoop, EventLoopProxy, OwnedDisplayHandle,
};
use winit::keyboard::{Key as WinitKey, ModifiersState, NamedKey};
use winit::platform::run_on_demand::EventLoopExtRunOnDemand;
use winit::window::{Window, WindowId};

use crate::columns::Columns;
use crate::gpu::Gpu;
use crate::paint::{ATLAS_SIZE, Painter, Taken};
use crate::watchdog::{Alarm, Watchdog};

/// What reaches the event loop from other threads.
pub(crate) enum Event {
    /// A session to show in the window.
    Attach(Box<Attach>),
    /// What the attachment with this number sent; a later attachment's
    /// window drops what an earlier one still had on its way.
    Output(u64, Box<Output>),
    /// The work `host` runs beside the event loop is over.
    Done,
    /// Lines to show until a session's frame comes, see [`say`].
    Say(Vec<String>),
    /// A menu bar item was chosen: the command to run.
    #[cfg(target_os = "macos")]
    Menu(String),
}

/// What opens another session in a window of its own, for a switch that
/// asks for one; without it, the window goes to that session instead.
static NEW_WINDOW: OnceLock<fn(SwitchTo)> = OnceLock::new();

/// What the window says over the last screen while it connects again.
const RECONNECTING: &str = "reconnecting…";

/// Sets what opens a session in another window: the program knows how to
/// find and start sessions, and this crate only draws them.
pub fn on_new_window(open: fn(SwitchTo)) {
    let _ = NEW_WINDOW.set(open);
}

fn opens_in_new_window(to: &SwitchTo) -> bool {
    to.window && NEW_WINDOW.get().is_some()
}

/// A session for the window to show, and where to say how it ended.
pub(crate) struct Attach {
    input: Sender<Input>,
    output: Receiver<Output>,
    size_file: Option<PathBuf>,
    done: Sender<Output>,
}

/// Reaches the event loop `host` runs, while it runs.
static HOST: Mutex<Option<EventLoopProxy<Event>>> = Mutex::new(None);

fn host_slot() -> MutexGuard<'static, Option<EventLoopProxy<Event>>> {
    HOST.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Runs the window's event loop on this thread, the program's first, and
/// `work` on another, until `work` is done; returns what it returned. The
/// loop runs the whole time, so sessions `work` shows with [`run`] come and
/// go in the same window: macOS hides a window whose loop stopped and
/// started again.
pub fn host<T: Send + 'static>(
    work: impl FnOnce() -> T + Send + 'static,
) -> Result<T, Box<dyn std::error::Error>> {
    let mut event_loop = EventLoop::<Event>::with_user_event().build()?;
    let proxy = event_loop.create_proxy();
    *host_slot() = Some(proxy.clone());
    let worker = std::thread::spawn(move || {
        let out = work();
        let _ = proxy.send_event(Event::Done);
        out
    });
    let mut app = App::new(&event_loop);
    let ran = event_loop.run_app_on_demand(&mut app);
    *host_slot() = None;
    // No window ever opened: a driver may crash if the program exits while
    // the GPU is starting.
    if let Some(starting) = app.starting.take() {
        let _ = starting.join();
    }
    // A session still showing hears the window is gone.
    drop(app);
    ran?;
    worker.join().map_err(|_| "greed crashed".into())
}

/// Shows `lines` in the window, opening it if it isn't yet, until the next
/// frame of a session comes: what's happening while there's none to show,
/// like connecting to another machine. Does nothing outside [`host`].
pub fn say(lines: Vec<String>) {
    if let Some(proxy) = host_slot().clone() {
        let _ = proxy.send_event(Event::Say(lines));
    }
}

/// Shows the session in the window until it exits, lets go or switches, or
/// the window is closed (`Output::Detached`), sending keys and sizes to
/// `input` and drawing the frames from `output`. Returns how it ended. A
/// switch keeps the window for the next session; anything else closes it.
/// The window opens at the size kept in `size_file`, if there is one, and
/// keeps its size there. Runs inside [`host`].
pub fn run(
    input: &Sender<Input>,
    output: &Receiver<Output>,
    size_file: Option<&Path>,
) -> Result<Output, Box<dyn std::error::Error>> {
    let proxy = host_slot()
        .clone()
        .ok_or("no window: greed_gui::run goes inside greed_gui::host")?;
    let (done, ended) = crossbeam_channel::bounded(1);
    let attach = Attach {
        input: input.clone(),
        output: output.clone(),
        size_file: size_file.map(Path::to_path_buf),
        done,
    };
    proxy
        .send_event(Event::Attach(Box::new(attach)))
        .map_err(|_| "the window is gone")?;
    Ok(ended.recv().unwrap_or(Output::Detached))
}

/// Passes what the attachment `id` sends on into the loop, until its last
/// message or `stopped`.
fn forward(
    id: u64,
    outputs: Receiver<Output>,
    proxy: EventLoopProxy<Event>,
    stopped: Receiver<()>,
) {
    std::thread::spawn(move || {
        loop {
            crossbeam_channel::select! {
                recv(outputs) -> message => {
                    let message = message.unwrap_or(Output::Exit);
                    let elsewhere = matches!(&message, Output::Switch(to) if opens_in_new_window(to));
                    let last = !elsewhere && !matches!(message, Output::Frame(_) | Output::Delta(_) | Output::Image(_) | Output::Scene(_) | Output::Clipboard(_) | Output::ReadClipboardImage(_) | Output::SshAgentRequest(..) | Output::HomeStatus(_) | Output::OpenLink(..) | Output::Notify(_));
                    if proxy.send_event(Event::Output(id, Box::new(message))).is_err() || last {
                        return;
                    }
                }
                recv(stopped) -> _ => return,
            }
        }
    });
}

/// The session the window shows.
struct Attached {
    id: u64,
    done: Sender<Output>,
    size_file: Option<PathBuf>,
    /// Stops passing on its output.
    stop: Sender<()>,
}

fn instance(display: OwnedDisplayHandle) -> wgpu::Instance {
    wgpu::Instance::new(wgpu::InstanceDescriptor::new_with_display_handle(Box::new(
        display,
    )))
}

/// The GPU, ready to draw with.
struct Started {
    instance: wgpu::Instance,
    adapter: wgpu::Adapter,
    device: wgpu::Device,
    queue: wgpu::Queue,
}

impl Started {
    /// The first GPU the system offers that can show on `surface`, or the
    /// first of all while there's no surface yet.
    fn on(instance: wgpu::Instance, surface: Option<&wgpu::Surface<'static>>) -> Option<Self> {
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            compatible_surface: surface,
            ..Default::default()
        }))
        .ok()?;
        let (device, queue) =
            pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor::default())).ok()?;
        Some(Self {
            instance,
            adapter,
            device,
            queue,
        })
    }
}

/// The window's drawing state, made once it exists.
struct Shown {
    window: Arc<Window>,
    /// Kept to make the surface again, should it be lost.
    instance: wgpu::Instance,
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    gpu: Gpu,
}

struct App {
    input: Sender<Input>,
    /// The GPU for the first window, starting on a thread of its own while
    /// the fonts are found: each takes about as long as the other.
    starting: Option<JoinHandle<Option<Started>>>,
    shown: Option<Shown>,
    painter: Painter,
    /// Where the last frame put each row's cells, for the mouse.
    columns: Columns,
    mods: ModifiersState,
    /// The cell the mouse is over, and the button held, for drags.
    mouse: (u16, u16),
    held: Option<Button>,
    /// Scrolling by pixels, gathered until it adds up to a line.
    scrolled: f64,
    clipboard: Option<arboard::Clipboard>,
    /// Notices when the window stops showing frames, so it can recover.
    watchdog: Watchdog,
    /// The session shown, while one is.
    attached: Option<Attached>,
    /// The last attachment's number.
    attachments: u64,
    proxy: EventLoopProxy<Event>,
    /// The window's size, before the screen's scale.
    size: Option<LogicalSize<f64>>,
    /// The system's menu bar, filled with the frame's menus.
    #[cfg(target_os = "macos")]
    menubar: Option<crate::menubar::MenuBar>,
}

impl App {
    /// The text on the system clipboard, if there's any.
    fn clipboard_text(&mut self) -> Option<String> {
        self.clipboard
            .as_mut()?
            .get_text()
            .ok()
            .filter(|text| !text.is_empty())
    }

    /// Whether the system clipboard holds an image. Reading it is the only
    /// way to tell.
    fn clipboard_has_image(&mut self) -> bool {
        self.clipboard
            .as_mut()
            .is_some_and(|clipboard| clipboard.get_image().is_ok())
    }

    fn new(event_loop: &EventLoop<Event>) -> Self {
        let display = event_loop.owned_display_handle();
        Self {
            // Before the painter, which finds the fonts.
            starting: Some(std::thread::spawn(|| Started::on(instance(display), None))),
            // Nothing listens until a session attaches.
            input: crossbeam_channel::unbounded().0,
            shown: None,
            painter: Painter::new().gliding(),
            columns: Columns::default(),
            mods: ModifiersState::empty(),
            mouse: (0, 0),
            held: None,
            scrolled: 0.0,
            clipboard: arboard::Clipboard::new().ok(),
            watchdog: Watchdog::default(),
            attached: None,
            attachments: 0,
            proxy: event_loop.create_proxy(),
            size: None,
            #[cfg(target_os = "macos")]
            menubar: Some(crate::menubar::MenuBar::new(event_loop.create_proxy())),
        }
    }

    /// Shows the session `attach` brings: in the window a switch left, told
    /// its size and drawn again once the first frame comes, or in a new one.
    fn attach(&mut self, event_loop: &ActiveEventLoop, attach: Attach) {
        let Attach {
            input,
            output,
            size_file,
            done,
        } = attach;
        self.attachments += 1;
        let (stop, stopped) = crossbeam_channel::bounded(1);
        forward(self.attachments, output, self.proxy.clone(), stopped);
        if self.size.is_none() {
            self.size = size_file
                .as_deref()
                .and_then(|path| parse_size(&std::fs::read_to_string(path).ok()?));
        }
        self.attached = Some(Attached {
            id: self.attachments,
            done,
            size_file,
            stop,
        });
        self.input = input;
        self.watchdog = Watchdog::default();
        self.held = None;
        match &self.shown {
            Some(shown) => {
                self.send_size(shown.window.inner_size());
                self.want_redraw();
            }
            None => self.open(event_loop),
        }
    }

    /// The session shown ended as `ended` says: told to whoever attached
    /// it. A switch keeps the window for the next session, and a lost
    /// connection keeps it showing what it had while it connects again;
    /// anything else closes it.
    fn end(&mut self, ended: Output) {
        let Some(attached) = self.attached.take() else {
            return;
        };
        let _ = attached.stop.send(());
        if let (Some(path), Some(size)) = (&attached.size_file, self.size) {
            let _ = std::fs::write(path, format!("{} {}\n", size.width, size.height));
        }
        if matches!(ended, Output::Lost) {
            self.painter.overlay = vec![RECONNECTING.to_owned()];
            self.want_redraw();
        } else if !matches!(ended, Output::Switch(_)) {
            self.shown = None;
            self.painter = Painter::new().gliding();
            self.columns = Columns::default();
        }
        let _ = attached.done.send(ended);
    }

    /// Takes up the font the frame's options choose, if it's another one,
    /// and tells the session the cells' new size.
    fn follow_options(&mut self) {
        if self.painter.follow_options()
            && let Some(shown) = &self.shown
        {
            self.send_size(shown.window.inner_size());
        }
    }

    /// Sends what `what` says as a debug line, while the session asks for
    /// what happens on this side (its `client` topic is on).
    fn log(&self, what: impl FnOnce() -> String) {
        if self.logging() {
            let _ = self.input.send(Input::Log(what()));
        }
    }

    /// Says what a window event was, while the session asks.
    fn log_event(&self, event: &WindowEvent) {
        if self.logging()
            && let Some(text) = described(event, self.mods)
        {
            let _ = self.input.send(Input::Log(text));
        }
    }

    fn logging(&self) -> bool {
        self.painter
            .frame()
            .is_some_and(|frame| frame.gui.contains_key(greed_core::debug::CLIENT))
    }

    /// Sends a file dropped on the window, with what's in it when it's small
    /// enough for a session on another machine to keep. Read off this
    /// thread: a big file takes a moment.
    fn dropped(&self, path: std::path::PathBuf) {
        let input = self.input.clone();
        std::thread::spawn(move || {
            let data = greed_core::dropped::contents(&path);
            let _ = input.send(Input::Dropped(path.to_string_lossy().into_owned(), data));
        });
    }

    /// Tells the session how many cells fit in `size`, and how big a cell is.
    fn send_size(&self, size: PhysicalSize<u32>) {
        for input in self.painter.size_inputs(size.width, size.height) {
            let _ = self.input.send(input);
        }
    }

    fn redraw(&mut self) {
        let started = self.logging().then(Instant::now);
        let drawn = self.draw();
        // A view gliding to where it scrolled is drawn again each frame.
        if self.painter.animating()
            && let Some(shown) = &self.shown
        {
            shown.window.request_redraw();
        }
        match &drawn {
            Ok(()) => self.watchdog.presented(),
            // Before the first frame there's nothing to present.
            Err(_) if self.painter.frame().is_none() => self.watchdog.presented(),
            Err(_) => {
                if let Some(alarm) = self.watchdog.missed(Instant::now()) {
                    self.alarm(&alarm);
                }
            }
        }
        if let Some(started) = started {
            let took = started.elapsed().as_secs_f64() * 1000.0;
            let what = drawn.err().unwrap_or(Cow::Borrowed("drew a frame"));
            self.log(|| format!("{what} in {took:.2} ms"));
        }
    }

    /// Sends what a key press is: the system's paste, or a key.
    fn key_pressed(&mut self, event: &KeyEvent) {
        let input = if is_paste(&event.logical_key, self.mods) {
            if let Some(text) = self.clipboard_text() {
                Some(Input::Paste(text))
            } else if self.clipboard_has_image() {
                // An image, which what you're in may take, like an agent's
                // box.
                Some(Input::Run("paste-image".into()))
            } else {
                None
            }
        } else {
            option_key(event, self.mods).or_else(|| key(event, self.mods).map(Input::Key))
        };
        if let Some(input) = input
            && self.input.send(input).is_ok()
        {
            self.watchdog.sent(Instant::now());
        }
    }

    /// Asks the window for a redraw, which the watchdog waits on.
    fn want_redraw(&mut self) {
        if let Some(shown) = &self.shown {
            shown.window.request_redraw();
            self.watchdog.wanted(Instant::now());
        }
    }

    /// Recovers from what the watchdog noticed. Redraws that never showed
    /// are said whatever the debug topics, on stderr and to the session's
    /// `client` topic; a refresh after input only while the topic is on.
    fn alarm(&mut self, alarm: &Alarm) {
        let did: Cow<str> = match alarm {
            Alarm::Unpresented { .. } => {
                let made = match self.shown.as_mut().map(Shown::remake) {
                    Some(Ok(())) => "made the window's surface again".into(),
                    Some(Err(e)) => format!("couldn't make the window's surface again ({e})"),
                    None => "no window yet".into(),
                };
                self.want_redraw();
                format!("{made}, asked for a whole frame").into()
            }
            Alarm::Unanswered(_) => "asked for a whole frame".into(),
        };
        if self.input.send(Input::Refresh).is_err() {
            return;
        }
        let text = format!("{alarm}; {did}");
        // A key that changes nothing gets no frame either, so a refresh
        // after one is said only while the session asks.
        if matches!(alarm, Alarm::Unanswered(_)) {
            self.log(|| text);
            return;
        }
        eprintln!("greed: {text}");
        let _ = self.input.send(Input::Log(text));
    }

    /// Draws the last frame. Err says why nothing was presented.
    fn draw(&mut self) -> Result<(), Cow<'static, str>> {
        let Some(shown) = &mut self.shown else {
            return Err("no window to draw in yet".into());
        };
        let Some(scene) = self.painter.paint(&mut shown.gpu) else {
            return Err("no frame to draw yet".into());
        };
        let texture = match shown.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(texture)
            | wgpu::CurrentSurfaceTexture::Suboptimal(texture) => texture,
            // Drawn again when the window shows (a window opened from
            // Spotlight starts out covered).
            wgpu::CurrentSurfaceTexture::Occluded => {
                return Err("left a frame undrawn: the window is covered".into());
            }
            // Configuring a lost surface again doesn't bring it back, and
            // the window would keep its last picture: it's made anew.
            wgpu::CurrentSurfaceTexture::Lost => {
                let made = shown.remake();
                shown.window.request_redraw();
                return Err(match made {
                    Ok(()) => "the window's surface was lost; made it again".into(),
                    Err(e) => format!(
                        "the window's surface was lost and making it again failed ({e}); \
                         configured the old one again"
                    )
                    .into(),
                });
            }
            not_ready @ (wgpu::CurrentSurfaceTexture::Timeout
            | wgpu::CurrentSurfaceTexture::Outdated
            | wgpu::CurrentSurfaceTexture::Validation) => {
                shown.surface.configure(&shown.gpu.device, &shown.config);
                shown.window.request_redraw();
                let why = match not_ready {
                    wgpu::CurrentSurfaceTexture::Timeout => "timed out",
                    wgpu::CurrentSurfaceTexture::Outdated => "outdated",
                    _ => "a validation error",
                };
                return Err(
                    format!("the window wasn't ready to draw in ({why}); drawing again").into(),
                );
            }
        };
        let view = texture
            .texture
            .create_view(&wgpu::TextureViewDescriptor::default());
        shown
            .gpu
            .render(&view, (shown.config.width, shown.config.height), &scene);
        shown.window.pre_present_notify();
        shown.gpu.queue.present(texture);
        // An input method shows what it's composing by the cursor.
        if let Some(at) = self.painter.frame().and_then(|frame| frame.cursor) {
            let fonts = &self.painter.fonts;
            let (cw, ch) = (f64::from(fonts.cell_w), f64::from(fonts.cell_h));
            let x = scene.columns.x(usize::from(at.row), usize::from(at.col));
            shown.window.set_ime_cursor_area(
                PhysicalPosition::new(f64::from(x), f64::from(at.row) * ch),
                PhysicalSize::new(cw, ch),
            );
        }
        self.columns = scene.columns;
        Ok(())
    }

    fn handle(&mut self, output: Output) {
        match self.painter.take(output) {
            // The session's screen again, after connecting again.
            Ok(Taken::Frame) => self.painter.overlay.clear(),
            Ok(Taken::Stale) => {
                let _ = self.input.send(Input::Refresh);
            }
            // `session::show` answers ssh agent requests and home asks before output gets here.
            Ok(Taken::Kept)
            | Err(
                Output::Notify(_)
                | Output::SshAgentRequest(..)
                | Output::HomeStatus(_)
                | Output::OpenLink(..),
            ) => {
                return;
            }
            Err(Output::Clipboard(text)) => {
                if let Some(clipboard) = &mut self.clipboard {
                    let _ = clipboard.set_text(text);
                }
                return;
            }
            // Made PNG off this thread: a big screenshot takes a moment.
            Err(Output::ReadClipboardImage(ask)) => {
                let image = self
                    .clipboard
                    .as_mut()
                    .and_then(|clipboard| clipboard.get_image().ok());
                let input = self.input.clone();
                std::thread::spawn(move || {
                    use base64::Engine;
                    let png = image
                        .and_then(png_of)
                        .map(|png| base64::engine::general_purpose::STANDARD.encode(png));
                    let _ = input.send(Input::ClipboardImage(ask, png));
                });
                return;
            }
            Err(Output::Switch(to)) if opens_in_new_window(&to) => {
                if let Some(open) = NEW_WINDOW.get() {
                    open(to);
                }
                return;
            }
            Err(other) => {
                self.end(other);
                return;
            }
        }
        self.follow_options();
        #[cfg(target_os = "macos")]
        if let (Some(bar), Some(frame)) = (&mut self.menubar, self.painter.frame()) {
            bar.show(&frame.menus);
        }
        self.watchdog.frame();
        self.want_redraw();
    }

    /// The cell under `position`, as the last frame placed its text: in a
    /// row with prose, the cell of the character there.
    fn cell_at(&self, position: PhysicalPosition<f64>) -> (u16, u16) {
        let row = (position.y / f64::from(self.painter.fonts.cell_h)).max(0.0) as usize;
        let col = self.columns.col_at(row, position.x as f32);
        (
            u16::try_from(col).unwrap_or(u16::MAX),
            u16::try_from(row).unwrap_or(u16::MAX),
        )
    }

    /// What an input method is composing shows at the cursor until it's
    /// typed, as keys one by one, or given up.
    fn input_method(&mut self, ime: Ime) {
        match ime {
            Ime::Preedit(text, at) => self.painter.set_preedit(text, at.map(|(from, _)| from)),
            Ime::Commit(text) => {
                self.painter.set_preedit(String::new(), None);
                for c in text.chars().filter(|c| !c.is_control()) {
                    let _ = self.input.send(Input::Key(Key {
                        code: KeyCode::Char(c),
                        mods: Mods::NONE,
                    }));
                }
            }
            Ime::Disabled => self.painter.set_preedit(String::new(), None),
            Ime::Enabled => return,
        }
        self.want_redraw();
    }

    fn mouse(&self, kind: MouseKind) {
        let _ = self.input.send(Input::Mouse(Mouse {
            kind,
            col: self.mouse.0,
            row: self.mouse.1,
            ctrl: mouse_ctrl(self.mods),
            alt: self.mods.alt_key(),
            shift: self.mods.shift_key(),
        }));
    }
}

impl App {
    /// Opens the window for the session attached. Without one it can't
    /// show, that session ends.
    fn open(&mut self, event_loop: &ActiveEventLoop) {
        let attributes = Window::default_attributes()
            .with_title("Greed")
            .with_inner_size(self.size.unwrap_or(LogicalSize::new(1100.0, 720.0)));
        // The app id desktops match against greed.desktop, for its icon and
        // name in docks and task switchers.
        #[cfg(any(target_os = "linux", target_os = "freebsd"))]
        let attributes = {
            use winit::platform::{
                wayland::WindowAttributesExtWayland, x11::WindowAttributesExtX11,
            };
            let attributes = WindowAttributesExtWayland::with_name(attributes, "greed", "greed");
            WindowAttributesExtX11::with_name(attributes, "greed", "greed")
        };
        let window = match event_loop.create_window(attributes) {
            Ok(window) => window,
            Err(err) => {
                eprintln!("greed: can't open a window: {err}");
                self.end(Output::Detached);
                return;
            }
        };
        window.set_ime_allowed(true);
        let window = Arc::new(window);
        let started = self
            .starting
            .take()
            .and_then(|starting| starting.join().ok().flatten());
        let Some(shown) = Shown::new(window.clone(), event_loop, started) else {
            eprintln!("greed: no GPU to draw the window with");
            self.end(Output::Detached);
            return;
        };
        self.painter.set_scale(window.scale_factor());
        self.send_size(window.inner_size());
        self.shown = Some(shown);
        // Frames may have come before the window did.
        self.want_redraw();
    }
}

impl ApplicationHandler<Event> for App {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.shown.is_none() && self.attached.is_some() {
            self.open(event_loop);
        }
    }

    fn user_event(&mut self, event_loop: &ActiveEventLoop, event: Event) {
        match event {
            Event::Attach(attach) => self.attach(event_loop, *attach),
            Event::Output(id, output) => {
                if self.attached.as_ref().is_some_and(|a| a.id == id) {
                    self.handle(*output);
                }
            }
            Event::Done => event_loop.exit(),
            Event::Say(lines) => {
                self.painter.overlay = lines;
                if self.shown.is_none() {
                    self.open(event_loop);
                } else {
                    self.want_redraw();
                }
            }
            #[cfg(target_os = "macos")]
            Event::Menu(command) => {
                let _ = self.input.send(Input::Run(command));
            }
        }
    }

    fn window_event(&mut self, event_loop: &ActiveEventLoop, _id: WindowId, event: WindowEvent) {
        self.log_event(&event);
        match event {
            // Closed while connecting again, there's no session to tell.
            WindowEvent::CloseRequested if self.attached.is_none() => event_loop.exit(),
            WindowEvent::CloseRequested => self.end(Output::Detached),
            WindowEvent::Resized(size) => {
                if let Some(shown) = &mut self.shown {
                    shown.config.width = size.width.max(1);
                    shown.config.height = size.height.max(1);
                    shown.surface.configure(&shown.gpu.device, &shown.config);
                }
                self.size = Some(size.to_logical(self.painter.scale));
                self.send_size(size);
            }
            WindowEvent::ScaleFactorChanged { scale_factor, .. } => {
                self.painter.set_scale(scale_factor);
                if let Some(shown) = &self.shown {
                    self.send_size(shown.window.inner_size());
                }
            }
            WindowEvent::ModifiersChanged(mods) => self.mods = mods.state(),
            WindowEvent::KeyboardInput { event, .. } if event.state == ElementState::Pressed => {
                self.key_pressed(&event);
            }
            // What you copied in another program becomes Greed's clipboard
            // too, for its own paste keys.
            WindowEvent::Focused(true) => {
                if let Some(text) = self.clipboard_text() {
                    let _ = self.input.send(Input::Clipboard(text));
                }
            }
            WindowEvent::Ime(ime) => self.input_method(ime),
            WindowEvent::CursorMoved { position, .. } => {
                let cell = self.cell_at(position);
                if cell != self.mouse {
                    self.mouse = cell;
                    self.mouse(self.held.map_or(MouseKind::Move, MouseKind::Drag));
                    let at = (usize::from(cell.0), usize::from(cell.1));
                    if self.painter.mouse_at(Some(at)) {
                        self.want_redraw();
                    }
                }
            }
            WindowEvent::CursorLeft { .. } => {
                if self.painter.mouse_at(None) {
                    self.want_redraw();
                }
            }
            WindowEvent::MouseInput { state, button, .. } => {
                let Some(button) = (match button {
                    MouseButton::Left => Some(Button::Left),
                    MouseButton::Right => Some(Button::Right),
                    MouseButton::Middle => Some(Button::Middle),
                    _ => None,
                }) else {
                    return;
                };
                if state == ElementState::Pressed {
                    self.held = Some(button);
                    self.mouse(MouseKind::Press(button));
                    self.watchdog.sent(Instant::now());
                } else {
                    self.held = None;
                    self.mouse(MouseKind::Release(button));
                }
            }
            WindowEvent::MouseWheel { delta, .. } => {
                let lines = match delta {
                    MouseScrollDelta::LineDelta(_, y) => f64::from(y),
                    MouseScrollDelta::PixelDelta(p) => {
                        self.scrolled += p.y / f64::from(self.painter.fonts.cell_h);
                        let whole = self.scrolled.trunc();
                        self.scrolled -= whole;
                        whole
                    }
                };
                let kind = if lines > 0.0 {
                    MouseKind::ScrollUp
                } else {
                    MouseKind::ScrollDown
                };
                for _ in 0..lines.abs() as u32 {
                    self.mouse(kind);
                }
            }
            WindowEvent::RedrawRequested => self.redraw(),
            WindowEvent::DroppedFile(path) => self.dropped(path),
            WindowEvent::Occluded(covered) => {
                self.watchdog.covered(covered);
                if !covered {
                    self.want_redraw();
                }
            }
            _ => {}
        }
    }

    /// Acts on the watchdog's alarms that are due, and wakes up again only
    /// when the next one could be.
    fn about_to_wait(&mut self, event_loop: &ActiveEventLoop) {
        while let Some(alarm) = self.watchdog.due(Instant::now()) {
            self.alarm(&alarm);
        }
        event_loop.set_control_flow(
            self.watchdog
                .deadline()
                .map_or(ControlFlow::Wait, ControlFlow::WaitUntil),
        );
    }
}

impl Shown {
    /// Draws with the GPU `started`. Without one, or when it can't show on
    /// this window (a machine may have several), finds one that can.
    fn new(
        window: Arc<Window>,
        event_loop: &ActiveEventLoop,
        started: Option<Started>,
    ) -> Option<Self> {
        let early = started.and_then(|started| {
            let surface = started.instance.create_surface(window.clone()).ok()?;
            started
                .adapter
                .is_surface_supported(&surface)
                .then_some((started, surface))
        });
        let (started, surface) = if let Some(early) = early {
            early
        } else {
            let instance = instance(event_loop.owned_display_handle());
            let surface = instance.create_surface(window.clone()).ok()?;
            (Started::on(instance, Some(&surface))?, surface)
        };
        let Started {
            instance,
            adapter,
            device,
            queue,
        } = started;
        let caps = surface.get_capabilities(&adapter);
        let format = surface_format(&caps.formats)?;
        let size = window.inner_size();
        let config = wgpu::SurfaceConfiguration {
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format,
            width: size.width.max(1),
            height: size.height.max(1),
            present_mode: present_mode(&caps.present_modes),
            // One frame queued at most, so a key shows on the next refresh
            // rather than behind frames drawn before it.
            desired_maximum_frame_latency: 1,
            alpha_mode: caps
                .alpha_modes
                .first()
                .copied()
                .unwrap_or(wgpu::CompositeAlphaMode::Auto),
            view_formats: vec![],
            color_space: if caps
                .color_spaces(format)
                .contains(wgpu::SurfaceColorSpaces::SRGB)
            {
                wgpu::SurfaceColorSpace::Srgb
            } else {
                wgpu::SurfaceColorSpace::Auto
            },
        };
        surface.configure(&device, &config);
        Some(Self {
            window,
            instance,
            surface,
            config,
            gpu: Gpu::new(device, queue, format, ATLAS_SIZE),
        })
    }

    /// Makes the surface anew and configures it. When making it fails, the
    /// old one is configured again and kept.
    fn remake(&mut self) -> Result<(), wgpu::CreateSurfaceError> {
        let made = self
            .instance
            .create_surface(self.window.clone())
            .map(|surface| self.surface = surface);
        self.surface.configure(&self.gpu.device, &self.config);
        made
    }
}

/// What a window event was, for a debug line: keys as the system gave them
/// and what they became, the input method, modifiers and focus. None for
/// the rest, like the mouse moving.
fn described(event: &WindowEvent, mods: ModifiersState) -> Option<String> {
    Some(match event {
        WindowEvent::KeyboardInput { event: key, .. } if key.state == ElementState::Pressed => {
            let sent = option_key(key, mods)
                .map(|input| format!("{input:?}"))
                .or_else(|| self::key(key, mods).map(|key| format!("{key}")))
                .unwrap_or_else(|| "nothing".to_owned());
            format!(
                "key {:?} ({:?}) typing {:?} with {mods:?}: sent {sent}",
                key.logical_key, key.physical_key, key.text
            )
        }
        WindowEvent::Ime(ime) => format!("input method: {ime:?}"),
        WindowEvent::ModifiersChanged(now) => format!("modifiers: {:?}", now.state()),
        WindowEvent::Focused(focused) => format!("focused: {focused}"),
        WindowEvent::Occluded(covered) => format!("covered: {covered}"),
        WindowEvent::Resized(size) => format!("resized to {}x{}", size.width, size.height),
        _ => return None,
    })
}

/// A window size kept as "WIDTH HEIGHT", if it's one a screen could have.
fn parse_size(text: &str) -> Option<LogicalSize<f64>> {
    let mut parts = text.split_whitespace().map(str::parse::<f64>);
    let (Some(Ok(width)), Some(Ok(height)), None) = (parts.next(), parts.next(), parts.next())
    else {
        return None;
    };
    let fits = |v: f64| (200.0..=20_000.0).contains(&v);
    (fits(width) && fits(height)).then(|| LogicalSize::new(width, height))
}

/// How frames go to the screen: Mailbox where the system has it, which
/// shows the newest frame at the next refresh without tearing and never
/// waits behind older ones; otherwise Fifo, which every system has.
fn present_mode(available: &[wgpu::PresentMode]) -> wgpu::PresentMode {
    if available.contains(&wgpu::PresentMode::Mailbox) {
        wgpu::PresentMode::Mailbox
    } else {
        wgpu::PresentMode::Fifo
    }
}

/// Whether a click counts as a ctrl-click: on a Mac cmd-click, as ctrl-click
/// is the right button there.
fn mouse_ctrl(mods: ModifiersState) -> bool {
    mods.control_key() || (cfg!(target_os = "macos") && mods.super_key())
}

/// The format to draw in. Colors are given already sRGB-encoded, as the
/// theme has them, so the surface must take them as they are: an 8-bit
/// format that doesn't encode again (not `*Srgb`), else another one that
/// doesn't. `Rgba16Float` is the last resort, since systems show it as
/// linear light and the colors come out washed out.
fn surface_format(available: &[wgpu::TextureFormat]) -> Option<wgpu::TextureFormat> {
    use wgpu::TextureFormat::{Bgra8Unorm, Rgba8Unorm, Rgba16Float};
    available
        .iter()
        .find(|f| matches!(f, Bgra8Unorm | Rgba8Unorm))
        .or_else(|| {
            available
                .iter()
                .find(|f| !f.is_srgb() && **f != Rgba16Float)
        })
        .or_else(|| available.first())
        .copied()
}

/// A clipboard image as PNG.
fn png_of(image: arboard::ImageData<'_>) -> Option<Vec<u8>> {
    let width = u32::try_from(image.width).ok()?;
    let height = u32::try_from(image.height).ok()?;
    let rgba = image::RgbaImage::from_raw(width, height, image.bytes.into_owned())?;
    let mut png = std::io::Cursor::new(Vec::new());
    rgba.write_to(&mut png, image::ImageFormat::Png).ok()?;
    Some(png.into_inner())
}

/// Whether a key press is the system's paste: ctrl-shift-v or shift-insert,
/// and cmd-v on macOS.
fn is_paste(logical: &WinitKey, mods: ModifiersState) -> bool {
    match logical {
        WinitKey::Named(NamedKey::Insert) => mods == ModifiersState::SHIFT,
        WinitKey::Character(c) if c.eq_ignore_ascii_case("v") => {
            mods == ModifiersState::CONTROL | ModifiersState::SHIFT
                || (cfg!(target_os = "macos") && mods == ModifiersState::SUPER)
        }
        _ => false,
    }
}

/// A character key with macOS's Option held, which types a character of
/// its own (`π`, or `[` on a Swedish keyboard): it goes as Alt with the
/// plain key, `alt-p`, and what it typed, for the editor to type that when
/// the alt key isn't bound or it's plain ASCII. Shifted, a letter is its
/// capital; another key's shifted character depends on the layout, so it's
/// the one typed. None elsewhere, and with Control or Command held, which
/// stop Option typing.
#[cfg(target_os = "macos")]
fn option_key(event: &KeyEvent, mods: ModifiersState) -> Option<Input> {
    use winit::platform::modifier_supplement::KeyEventExtModifierSupplement;
    if !mods.alt_key() || mods.control_key() || mods.super_key() {
        return None;
    }
    let WinitKey::Character(plain) = event.key_without_modifiers() else {
        return None;
    };
    let one = |text: &str| {
        let mut chars = text.chars();
        match (chars.next(), chars.next()) {
            (Some(c), None) => Some(c),
            _ => None,
        }
    };
    let plain = one(&plain)?;
    let typed = event.text.as_deref().unwrap_or_default();
    let c = match (mods.shift_key(), plain.is_alphabetic()) {
        (false, _) => plain,
        (true, true) => plain.to_uppercase().next()?,
        (true, false) => one(typed)?,
    };
    let key = Key {
        code: KeyCode::Char(c),
        mods: Mods::ALT,
    };
    Some(Input::KeyOrText(key, typed.to_owned()))
}

#[cfg(not(target_os = "macos"))]
fn option_key(_event: &KeyEvent, _mods: ModifiersState) -> Option<Input> {
    None
}

/// A key press as Greed names keys: shifted characters are the character
/// itself ("G"), so shift only counts for other keys. Without ctrl or alt,
/// a character key is the text it types, which is what a dead key before it
/// made of it ("é" from "´" then "e").
fn key(event: &KeyEvent, mods: ModifiersState) -> Option<Key> {
    key_from(&event.logical_key, event.text.as_deref(), mods)
}

fn key_from(logical: &WinitKey, text: Option<&str>, mods: ModifiersState) -> Option<Key> {
    let code = match logical {
        WinitKey::Named(named) => match named {
            NamedKey::Enter => KeyCode::Enter,
            NamedKey::Escape => KeyCode::Esc,
            NamedKey::Tab => KeyCode::Tab,
            NamedKey::Backspace => KeyCode::Backspace,
            NamedKey::Delete => KeyCode::Delete,
            NamedKey::Insert => KeyCode::Insert,
            NamedKey::ArrowUp => KeyCode::Up,
            NamedKey::ArrowDown => KeyCode::Down,
            NamedKey::ArrowLeft => KeyCode::Left,
            NamedKey::ArrowRight => KeyCode::Right,
            NamedKey::Home => KeyCode::Home,
            NamedKey::End => KeyCode::End,
            NamedKey::PageUp => KeyCode::PageUp,
            NamedKey::PageDown => KeyCode::PageDown,
            NamedKey::Space => KeyCode::Char(' '),
            NamedKey::F1 => KeyCode::F(1),
            NamedKey::F2 => KeyCode::F(2),
            NamedKey::F3 => KeyCode::F(3),
            NamedKey::F4 => KeyCode::F(4),
            NamedKey::F5 => KeyCode::F(5),
            NamedKey::F6 => KeyCode::F(6),
            NamedKey::F7 => KeyCode::F(7),
            NamedKey::F8 => KeyCode::F(8),
            NamedKey::F9 => KeyCode::F(9),
            NamedKey::F10 => KeyCode::F(10),
            NamedKey::F11 => KeyCode::F(11),
            NamedKey::F12 => KeyCode::F(12),
            _ => return None,
        },
        // Command on a Mac (Super elsewhere) is for the system and the
        // menus: with a character it's no key, rather than the plain one,
        // which would be an editing key.
        WinitKey::Character(_) if mods.super_key() => return None,
        WinitKey::Character(logical) => {
            let typed = text.filter(|_| !mods.control_key() && !mods.alt_key());
            let mut chars = typed.unwrap_or(logical).chars();
            match (chars.next(), chars.next()) {
                (Some(c), None) if !c.is_control() => KeyCode::Char(c),
                _ => return None,
            }
        }
        _ => return None,
    };
    let mut out = Mods::NONE;
    if mods.control_key() {
        out = out | Mods::CTRL;
    }
    if mods.alt_key() {
        out = out | Mods::ALT;
    }
    if mods.shift_key() && !matches!(code, KeyCode::Char(_)) {
        out = out | Mods::SHIFT;
    }
    Some(Key { code, mods: out })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cmd_click_is_a_ctrl_click_on_a_mac_only() {
        assert!(mouse_ctrl(ModifiersState::CONTROL));
        assert!(!mouse_ctrl(ModifiersState::SHIFT));
        assert_eq!(mouse_ctrl(ModifiersState::SUPER), cfg!(target_os = "macos"));
    }

    #[test]
    fn the_surface_takes_theme_colors_as_they_are() {
        use wgpu::TextureFormat::{
            Bgra8Unorm, Bgra8UnormSrgb, Rgb10a2Unorm, Rgba8UnormSrgb, Rgba16Float,
        };
        assert_eq!(
            surface_format(&[Rgba16Float, Bgra8UnormSrgb, Bgra8Unorm]),
            Some(Bgra8Unorm),
            "a compositor offering float first must not get it (#34)"
        );
        assert_eq!(
            surface_format(&[Rgba16Float, Rgb10a2Unorm, Rgba8UnormSrgb]),
            Some(Rgb10a2Unorm)
        );
        assert_eq!(surface_format(&[Rgba16Float]), Some(Rgba16Float));
        assert_eq!(surface_format(&[]), None);
    }

    #[test]
    fn ctrl_shift_v_and_shift_insert_paste_and_plain_v_types() {
        let v = WinitKey::Character("V".into());
        assert!(is_paste(
            &v,
            ModifiersState::CONTROL | ModifiersState::SHIFT
        ));
        assert!(is_paste(
            &WinitKey::Named(NamedKey::Insert),
            ModifiersState::SHIFT
        ));
        assert!(
            !is_paste(&v, ModifiersState::CONTROL),
            "ctrl-v is the editor's"
        );
        assert!(!is_paste(&v, ModifiersState::SHIFT));
        assert!(!is_paste(
            &WinitKey::Named(NamedKey::Insert),
            ModifiersState::empty()
        ));
    }

    fn char_key(logical: &str, text: Option<&str>, mods: ModifiersState) -> Option<Key> {
        key_from(&WinitKey::Character(logical.into()), text, mods)
    }

    #[test]
    fn character_keys_are_the_text_they_type_unless_ctrl_or_alt_is_held() {
        let typed = |c| {
            Some(Key {
                code: KeyCode::Char(c),
                mods: Mods::NONE,
            })
        };
        // A dead key's accent and then "e" type "é".
        assert_eq!(
            char_key("e", Some("é"), ModifiersState::empty()),
            typed('é')
        );
        assert_eq!(char_key("G", Some("G"), ModifiersState::SHIFT), typed('G'));
        assert_eq!(
            char_key("c", Some("\u{3}"), ModifiersState::CONTROL),
            Some(Key {
                code: KeyCode::Char('c'),
                mods: Mods::CTRL,
            }),
            "ctrl-c is the key, not the control character it types"
        );
        assert_eq!(char_key("´", None, ModifiersState::empty()), typed('´'));
        assert_eq!(char_key("e", Some("\u{7f}"), ModifiersState::empty()), None);
    }

    #[test]
    fn a_character_with_command_or_super_held_is_no_key() {
        assert_eq!(char_key("c", Some("c"), ModifiersState::SUPER), None);
        assert_eq!(
            char_key(
                "P",
                Some("P"),
                ModifiersState::SUPER | ModifiersState::SHIFT
            ),
            None
        );
        assert_eq!(
            key_from(
                &WinitKey::Named(NamedKey::ArrowLeft),
                None,
                ModifiersState::SUPER
            ),
            Some(Key {
                code: KeyCode::Left,
                mods: Mods::NONE,
            }),
            "other keys still go"
        );
    }

    #[test]
    fn dead_keys_wait_for_the_next_key() {
        let dead = WinitKey::Dead(Some('´'));
        assert_eq!(key_from(&dead, None, ModifiersState::empty()), None);
    }

    #[test]
    fn a_kept_size_is_two_numbers_a_screen_could_have() {
        assert_eq!(
            parse_size("1280 800\n"),
            Some(LogicalSize::new(1280.0, 800.0))
        );
        assert_eq!(
            parse_size("1280.5 800"),
            Some(LogicalSize::new(1280.5, 800.0))
        );
        for bad in ["", "1280", "1280 800 3", "wide tall", "10 10", "1e9 800"] {
            assert_eq!(parse_size(bad), None, "{bad:?}");
        }
    }
}
