//! A small web server for plugins (`greed.web.serve`): the files of one
//! folder, and one WebSocket path, [`SOCKET_PATH`], whose connections and
//! messages go to the plugin that started it. Who may connect and what they
//! may do is the plugin's to decide; this only carries bytes. It listens on
//! localhost unless told otherwise, for `tailscale serve` or an ssh tunnel
//! to put in front of it.

use std::collections::HashMap;
use std::io::{self, ErrorKind, Read, Write};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, Shutdown, SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, Sender, TryRecvError};
use tungstenite::protocol::WebSocketConfig;
use tungstenite::{Message, WebSocket};

/// The path WebSocket connections are made on.
pub const SOCKET_PATH: &str = "/ws";

/// The longest request head read, line and headers together.
const HEAD_LIMIT: usize = 16 * 1024;

/// The longest message a connection may send.
const MESSAGE_LIMIT: usize = 1 << 20;

/// The biggest file served.
const FILE_LIMIT: u64 = 32 << 20;

/// How often a connection checks for messages to send while it waits for
/// one to arrive.
const POLL: Duration = Duration::from_millis(20);

/// How long a client may take to send its request, and to take a piece of
/// the answer.
const PATIENCE: Duration = Duration::from_secs(10);

/// How long a connection may take nothing of what it's sent. What passes
/// it on to a phone may read no more until a slow one has a whole photo.
const TAKING: Duration = Duration::from_secs(60);

/// How long a connection being closed has to take what was sent to it.
const CLOSING: Duration = Duration::from_secs(2);

/// How many of a connection's messages may wait for the plugin; no more are
/// read until it took some.
const WAITING_LIMIT: usize = 64;

/// The most connections served at once, each with a thread; more are
/// closed as they come, so a flood can't take the editor's threads.
pub const CONNECTION_LIMIT: usize = 64;

/// Pages may load and connect to what this server serves, and show images
/// and videos they got over that connection, and nothing else.
const CSP: &str = "default-src 'self'; connect-src 'self'; img-src 'self' data: blob:; \
                   media-src 'self' blob:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

static NEXT_CONNECTION: AtomicU64 = AtomicU64::new(1);

/// What happened on a server, for its plugin.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Event {
    /// A WebSocket connection opened. `query` is what followed `?` in its
    /// URL; `origin` and `host` are its headers, for the plugin to check.
    Opened {
        connection: u64,
        query: String,
        origin: Option<String>,
        host: Option<String>,
    },
    Message {
        connection: u64,
        text: String,
    },
    Closed {
        connection: u64,
    },
}

enum Outgoing {
    Text(String),
    Close,
}

/// An open connection, as the server has it.
struct Open {
    out: Sender<Outgoing>,
    /// How many of its messages wait for the plugin.
    waiting: Arc<AtomicUsize>,
    stream: TcpStream,
    /// Disconnected once its thread is done.
    ended: Receiver<()>,
}

impl Open {
    /// Closes it, after what was sent to it before.
    fn close(self) {
        let _ = self.out.send(Outgoing::Close);
        let (stream, ended) = (self.stream, self.ended);
        // Its thread may be busy with a client that sends a message bit by
        // bit, or takes nothing.
        let _ = std::thread::Builder::new().spawn(move || {
            let _ = ended.recv_timeout(CLOSING);
            let _ = stream.shutdown(Shutdown::Both);
        });
    }
}

type Connections = Arc<Mutex<HashMap<u64, Open>>>;

/// A listening server. Dropping it stops listening and closes its
/// connections.
pub struct Server {
    address: SocketAddr,
    stopped: Arc<AtomicBool>,
    connections: Connections,
}

impl Server {
    /// Listens on `address` and `port` (0 for any free one), serving the
    /// files in `root` (none without one) and passing WebSocket connections
    /// on [`SOCKET_PATH`] to `events`.
    pub fn start(
        address: &str,
        port: u16,
        root: Option<&Path>,
        events: Sender<Event>,
    ) -> io::Result<Server> {
        let listener = TcpListener::bind((address, port))?;
        let address = listener.local_addr()?;
        let root = root.map(Path::canonicalize).transpose()?;
        let stopped = Arc::new(AtomicBool::new(false));
        let connections: Connections = Arc::default();
        let (stop, open) = (stopped.clone(), connections.clone());
        let busy = Arc::new(AtomicUsize::new(0));
        std::thread::Builder::new()
            .name("greed-web".to_owned())
            .spawn(move || {
                for stream in listener.incoming() {
                    if stop.load(Ordering::Acquire) {
                        return;
                    }
                    let Ok(stream) = stream else { continue };
                    if busy.fetch_add(1, Ordering::AcqRel) >= CONNECTION_LIMIT {
                        busy.fetch_sub(1, Ordering::AcqRel);
                        continue;
                    }
                    let (root, events, open) = (root.clone(), events.clone(), open.clone());
                    let done = busy.clone();
                    let spawned = std::thread::Builder::new().spawn(move || {
                        let _ = handle(stream, root.as_deref(), &events, &open);
                        done.fetch_sub(1, Ordering::AcqRel);
                    });
                    // With no thread to spare, the connection is dropped.
                    if spawned.is_err() {
                        busy.fetch_sub(1, Ordering::AcqRel);
                    }
                }
            })?;
        Ok(Server {
            address,
            stopped,
            connections,
        })
    }

    /// Where it listens.
    pub fn address(&self) -> SocketAddr {
        self.address
    }

    /// Sends `text` to `connection`. False if it has closed.
    pub fn send(&self, connection: u64, text: String) -> bool {
        lock(&self.connections)
            .get(&connection)
            .is_some_and(|open| open.out.send(Outgoing::Text(text)).is_ok())
    }

    /// Says a message of `connection` reached the plugin, so another may
    /// wait in its place.
    pub fn taken(&self, connection: u64) {
        if let Some(open) = lock(&self.connections).get(&connection) {
            open.waiting.fetch_sub(1, Ordering::AcqRel);
        }
    }

    /// Closes `connection`, after what was sent to it before.
    pub fn close(&self, connection: u64) {
        let open = lock(&self.connections).remove(&connection);
        if let Some(open) = open {
            open.close();
        }
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        self.stopped.store(true, Ordering::Release);
        for (_, open) in lock(&self.connections).drain() {
            open.close();
        }
        // The listener only sees it's stopped when a connection comes.
        let mut wake = self.address;
        if wake.ip().is_unspecified() {
            wake.set_ip(match wake.ip() {
                IpAddr::V4(_) => IpAddr::V4(Ipv4Addr::LOCALHOST),
                IpAddr::V6(_) => IpAddr::V6(Ipv6Addr::LOCALHOST),
            });
        }
        let _ = TcpStream::connect_timeout(&wake, Duration::from_millis(200));
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Answers one request: a file, or a WebSocket connection kept open until
/// either end closes it.
fn handle(
    mut stream: TcpStream,
    root: Option<&Path>,
    events: &Sender<Event>,
    connections: &Connections,
) -> io::Result<()> {
    // A client that stalls doesn't keep its thread.
    stream.set_write_timeout(Some(PATIENCE))?;
    let head = read_head(&mut stream)?;
    let mut headers = [httparse::EMPTY_HEADER; 64];
    let mut request = httparse::Request::new(&mut headers);
    if !matches!(request.parse(&head), Ok(httparse::Status::Complete(_))) {
        return respond(
            &mut stream,
            "400 Bad Request",
            b"bad request\n",
            None,
            false,
        );
    }
    let header = |name: &str| {
        request
            .headers
            .iter()
            .find(|h| h.name.eq_ignore_ascii_case(name))
            .and_then(|h| std::str::from_utf8(h.value).ok())
            .map(str::to_owned)
    };
    let method = request.method.unwrap_or_default().to_owned();
    let target = request.path.unwrap_or("/");
    let (path, query) = target.split_once('?').unwrap_or((target, ""));
    let (path, query) = (path.to_owned(), query.to_owned());
    let upgrade = header("upgrade").is_some_and(|u| u.eq_ignore_ascii_case("websocket"));
    let (origin, host) = (header("origin"), header("host"));
    if path == SOCKET_PATH && upgrade {
        let connection = NEXT_CONNECTION.fetch_add(1, Ordering::Relaxed);
        let opened = Event::Opened {
            connection,
            query,
            origin,
            host,
        };
        let replay = Replay {
            head,
            at: 0,
            stream,
        };
        return socket(replay, connection, opened, events, connections);
    }
    match method.as_str() {
        "GET" | "HEAD" => serve_file(&mut stream, root, &path, method == "HEAD"),
        _ => respond(
            &mut stream,
            "405 Method Not Allowed",
            b"only GET\n",
            None,
            false,
        ),
    }
}

/// Reads up to the blank line that ends a request's head, and maybe a bit
/// past it.
fn read_head(stream: &mut TcpStream) -> io::Result<Vec<u8>> {
    let mut head = Vec::with_capacity(1024);
    let mut chunk = [0; 1024];
    // For all of it, however it comes.
    let deadline = Instant::now() + PATIENCE;
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(ErrorKind::TimedOut.into());
        }
        stream.set_read_timeout(Some(left))?;
        let read = stream.read(&mut chunk)?;
        if read == 0 {
            return Err(ErrorKind::UnexpectedEof.into());
        }
        head.extend_from_slice(&chunk[..read]);
        if head.windows(4).any(|w| w == b"\r\n\r\n") {
            return Ok(head);
        }
        if head.len() > HEAD_LIMIT {
            return Err(io::Error::new(
                ErrorKind::InvalidData,
                "request head too long",
            ));
        }
    }
}

/// A stream that gives back what was already read from it first, so the
/// WebSocket handshake reads the request head again.
struct Replay {
    head: Vec<u8>,
    at: usize,
    stream: TcpStream,
}

impl Read for Replay {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.at < self.head.len() {
            let read = (&self.head[self.at..]).read(buf)?;
            self.at += read;
            return Ok(read);
        }
        self.stream.read(buf)
    }
}

impl Write for Replay {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.stream.write(buf)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.stream.flush()
    }
}

/// Keeps a WebSocket connection open, passing its messages on and sending
/// what's queued for it, until either end closes it.
fn socket(
    stream: Replay,
    connection: u64,
    opened: Event,
    events: &Sender<Event>,
    connections: &Connections,
) -> io::Result<()> {
    let config = WebSocketConfig::default()
        .max_message_size(Some(MESSAGE_LIMIT))
        .max_frame_size(Some(MESSAGE_LIMIT));
    let mut socket = tungstenite::accept_with_config(stream, Some(config))
        .map_err(|err| io::Error::other(err.to_string()))?;
    let stream = &socket.get_ref().stream;
    stream.set_read_timeout(Some(POLL))?;
    stream.set_write_timeout(Some(TAKING))?;
    let (out, queued) = crossbeam_channel::unbounded();
    let (_ending, ended) = crossbeam_channel::bounded(0);
    let waiting = Arc::new(AtomicUsize::new(0));
    let open = Open {
        out,
        waiting: waiting.clone(),
        stream: stream.try_clone()?,
        ended,
    };
    lock(connections).insert(connection, open);
    let talked = if events.send(opened).is_ok() {
        talk(&mut socket, connection, &queued, &waiting, events)
    } else {
        Ok(())
    };
    lock(connections).remove(&connection);
    // Ended here, whoever else still holds it.
    let _ = socket.get_ref().stream.shutdown(Shutdown::Both);
    let _ = events.send(Event::Closed { connection });
    talked.map_err(|err| io::Error::other(err.to_string()))
}

fn talk(
    socket: &mut WebSocket<Replay>,
    connection: u64,
    queued: &Receiver<Outgoing>,
    waiting: &AtomicUsize,
    events: &Sender<Event>,
) -> tungstenite::Result<()> {
    loop {
        loop {
            match queued.try_recv() {
                Ok(Outgoing::Text(text)) => socket.send(Message::text(text))?,
                Ok(Outgoing::Close) | Err(TryRecvError::Disconnected) => {
                    let _ = socket.close(None);
                    let _ = flush(socket);
                    return Ok(());
                }
                Err(TryRecvError::Empty) => break,
            }
        }
        if waiting.load(Ordering::Acquire) >= WAITING_LIMIT {
            std::thread::sleep(POLL);
            continue;
        }
        match socket.read() {
            Ok(Message::Text(text)) => {
                waiting.fetch_add(1, Ordering::AcqRel);
                let text = text.as_str().to_owned();
                if events.send(Event::Message { connection, text }).is_err() {
                    return Ok(());
                }
            }
            Ok(Message::Close(_))
            | Err(tungstenite::Error::ConnectionClosed | tungstenite::Error::AlreadyClosed) => {
                return Ok(());
            }
            Ok(Message::Binary(_) | Message::Ping(_) | Message::Pong(_) | Message::Frame(_)) => {}
            Err(err) if timed_out(&err) => flush(socket)?,
            Err(err) => return Err(err),
        }
    }
}

pub(crate) fn flush<S: Read + Write>(socket: &mut WebSocket<S>) -> tungstenite::Result<()> {
    match socket.flush() {
        Err(err) if timed_out(&err) => Ok(()),
        other => other,
    }
}

/// Whether `err` only means the read timeout passed with nothing to read.
pub(crate) fn timed_out(err: &tungstenite::Error) -> bool {
    matches!(err, tungstenite::Error::Io(err)
        if matches!(err.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut))
}

/// Sends the file `path` names in `root`, or says it isn't there.
fn serve_file(
    stream: &mut TcpStream,
    root: Option<&Path>,
    path: &str,
    head_only: bool,
) -> io::Result<()> {
    let found = root
        .and_then(|root| file_for(root, path))
        .filter(|file| file.metadata().is_ok_and(|m| m.len() <= FILE_LIMIT));
    let Some(file) = found else {
        return respond(stream, "404 Not Found", b"not found\n", None, head_only);
    };
    let body = std::fs::read(&file)?;
    respond(stream, "200 OK", &body, Some(&file), head_only)
}

/// The file in `root` that the URL path `path` names: `index.html` for a
/// folder. None for anything outside `root`, hidden (a part starting with
/// `.`), escaped (`%`) or not a file.
fn file_for(root: &Path, path: &str) -> Option<PathBuf> {
    let relative = path.strip_prefix('/')?;
    let relative = if relative.is_empty() || relative.ends_with('/') {
        format!("{relative}index.html")
    } else {
        relative.to_owned()
    };
    let suspect = relative.contains(['\\', '%', '\0'])
        || relative
            .split('/')
            .any(|part| part.is_empty() || part.starts_with('.'));
    if suspect {
        return None;
    }
    let file = root.join(&relative).canonicalize().ok()?;
    (file.starts_with(root) && file.is_file()).then_some(file)
}

fn content_type(file: Option<&Path>) -> &'static str {
    let extension = file
        .and_then(Path::extension)
        .and_then(|e| e.to_str())
        .unwrap_or("");
    match extension {
        "html" => "text/html; charset=utf-8",
        "js" | "mjs" => "text/javascript; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "json" => "application/json",
        "webmanifest" => "application/manifest+json",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "ico" => "image/x-icon",
        "woff2" => "font/woff2",
        "txt" => "text/plain; charset=utf-8",
        _ if file.is_none() => "text/plain; charset=utf-8",
        _ => "application/octet-stream",
    }
}

fn respond(
    stream: &mut TcpStream,
    status: &str,
    body: &[u8],
    file: Option<&Path>,
    head_only: bool,
) -> io::Result<()> {
    let head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {}\r\nContent-Length: {}\r\n\
         Cache-Control: no-cache\r\nX-Content-Type-Options: nosniff\r\n\
         Referrer-Policy: no-referrer\r\nContent-Security-Policy: {CSP}\r\n\
         Connection: close\r\n\r\n",
        content_type(file),
        body.len()
    );
    stream.write_all(head.as_bytes())?;
    if !head_only {
        stream.write_all(body)?;
    }
    stream.flush()
}

#[cfg(test)]
mod tests {
    use super::file_for;

    #[test]
    fn only_files_inside_the_root_are_served() {
        let root = std::env::temp_dir().join(format!("greed-web-{}", std::process::id()));
        std::fs::create_dir_all(root.join("app")).unwrap();
        std::fs::write(root.join("index.html"), "home").unwrap();
        std::fs::write(root.join("app/index.html"), "app").unwrap();
        std::fs::write(root.join(".token"), "secret").unwrap();
        let root = root.canonicalize().unwrap();
        assert_eq!(file_for(&root, "/"), Some(root.join("index.html")));
        assert_eq!(file_for(&root, "/app/"), Some(root.join("app/index.html")));
        for refused in [
            "/.token",
            "/../etc/passwd",
            "/app/../.token",
            "/%2e%2e/x",
            "//etc/passwd",
            "/app\\..\\x",
            "no-slash",
            "/missing.js",
            "/app",
        ] {
            assert_eq!(file_for(&root, refused), None, "{refused}");
        }
        let _ = std::fs::remove_dir_all(&root);
    }
}
