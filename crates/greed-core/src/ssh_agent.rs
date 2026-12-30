//! Your ssh agents, reached through the session: it listens on a socket of
//! its own, which its shells and terminals have as `SSH_AUTH_SOCK`. The
//! keys there are those of the agent on its own machine and of the ones
//! that attached clients relay, each from the machine it's on; signing
//! goes to the agent that has the key.
//!
//! What goes over the socket is the ssh agent protocol: each message is
//! its length, a big-endian u32, then its body, whose first byte is its
//! type. Requests on one connection are answered in order.

use std::collections::HashSet;
use std::io::{self, Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::time::Duration;

use crossbeam_channel::{Receiver, Sender};

/// How long a request waits for its answer: long enough to press y in the
/// editor and touch a hardware key.
pub const WAIT: Duration = Duration::from_secs(120);

/// How long an agent that doesn't answer keeps the others' keys from a
/// program that lists them.
pub(crate) const PATIENCE: Duration = Duration::from_secs(2);

/// `SSH_AGENT_FAILURE`, the body of the answer to a request that can't be
/// answered.
const FAILURE: [u8; 1] = [5];

/// `SSH2_AGENTC_REQUEST_IDENTITIES`, the body of a request for the keys
/// there are, and the type of its answer.
pub(crate) const LIST: [u8; 1] = [11];
const KEYS: u8 = 12;

/// `SSH2_AGENTC_SIGN_REQUEST`: a request to sign with one of your keys.
const SIGN_REQUEST: u8 = 13;

/// The longest message read or passed on, as OpenSSH's agent has it.
const MESSAGE_LIMIT: u32 = 256 * 1024;

/// A key an agent has: what names it, and its comment.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Key {
    pub blob: Vec<u8>,
    comment: Vec<u8>,
}

impl Key {
    /// What its owner calls it, its comment, if it has one.
    pub fn name(&self) -> Option<String> {
        let name = String::from_utf8_lossy(&self.comment).trim().to_owned();
        (!name.is_empty()).then_some(name)
    }
}

/// Takes a string, its length and then its bytes, off the front of `rest`.
fn take_string<'a>(rest: &mut &'a [u8]) -> Option<&'a [u8]> {
    let (length, after) = rest.split_first_chunk::<4>()?;
    let (string, after) = after.split_at_checked(u32::from_be_bytes(*length) as usize)?;
    *rest = after;
    Some(string)
}

/// The keys in `answer`, an agent's to being asked for them; none when it
/// failed or doesn't make sense.
pub(crate) fn keys_in(answer: &[u8]) -> Option<Vec<Key>> {
    let (count, mut rest) = answer.strip_prefix(&[KEYS])?.split_first_chunk::<4>()?;
    (0..u32::from_be_bytes(*count))
        .map(|_| {
            Some(Key {
                blob: take_string(&mut rest)?.to_vec(),
                comment: take_string(&mut rest)?.to_vec(),
            })
        })
        .collect()
}

/// The answer that lists `keys`, each once, as long as they fit.
pub(crate) fn key_list<'a>(keys: impl IntoIterator<Item = &'a Key>) -> Vec<u8> {
    let mut seen = HashSet::new();
    let mut listed = Vec::new();
    let mut count: u32 = 0;
    for key in keys {
        let size = listed.len() + key.blob.len() + key.comment.len() + 16;
        if size > MESSAGE_LIMIT as usize || !seen.insert(&key.blob) {
            continue;
        }
        for string in [&key.blob, &key.comment] {
            // Both came in a message, which is no longer than this.
            let length = u32::try_from(string.len()).unwrap_or(MESSAGE_LIMIT);
            listed.extend(length.to_be_bytes());
            listed.extend(string);
        }
        count += 1;
    }
    let mut answer = vec![KEYS];
    answer.extend(count.to_be_bytes());
    answer.extend(listed);
    answer
}

/// The key `body` asks to sign with, if that's what it asks.
fn signs_with(body: &[u8]) -> Option<&[u8]> {
    take_string(&mut body.strip_prefix(&[SIGN_REQUEST])?)
}

/// The socket the session `name` listens on for its programs' agent
/// requests, in a folder of the session's own beside its socket.
pub fn socket_of(name: &str) -> PathBuf {
    crate::control::sessions_dir().join(name).join("agent.sock")
}

/// A request from a program in the session, for the editor to answer with
/// [`Request::respond`]. Dropping it answers that it failed.
#[derive(Debug)]
pub struct Request {
    /// The message's body, without its length.
    pub body: Vec<u8>,
    reply: Sender<Option<Vec<u8>>>,
}

impl Request {
    /// Whether it asks to sign with one of your keys.
    pub fn is_sign(&self) -> bool {
        self.body.first() == Some(&SIGN_REQUEST)
    }

    /// The key it asks to sign with, if it does.
    pub(crate) fn signs_with(&self) -> Option<&[u8]> {
        signs_with(&self.body)
    }

    /// Whether it asks for the keys there are.
    pub(crate) fn is_list(&self) -> bool {
        self.body == LIST
    }

    /// Sends back the answer's body, or with `None` that it failed.
    pub fn respond(self, answer: Option<Vec<u8>>) {
        // The program may have given up and gone; then nobody wants it.
        let _ = self.reply.send(answer);
    }
}

/// The listening agent socket. Dropping it removes the socket and its
/// folder.
pub struct Listener {
    path: PathBuf,
    requests: Receiver<Request>,
}

impl Listener {
    /// Requests from every connection, in the order they arrive.
    pub fn requests(&self) -> &Receiver<Request> {
        &self.requests
    }
}

impl Drop for Listener {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.path);
        if let Some(dir) = self.path.parent() {
            let _ = std::fs::remove_dir(dir);
        }
    }
}

/// Listens on `path`, in a folder only you can use, which is made if it
/// isn't there. A socket a session that ended left there is replaced; one
/// another session still answers on is left alone and this fails. `own` is
/// the socket of the agent on this machine, if there's one: what it can
/// answer it does, and only the rest becomes a [`Request`].
pub fn listen(path: &Path, own: Option<PathBuf>) -> io::Result<Listener> {
    let dir = path
        .parent()
        .ok_or_else(|| io::Error::other("the agent socket needs a folder"))?;
    crate::control::make_sessions_dir(dir)?;
    if UnixStream::connect(path).is_ok() {
        return Err(io::Error::new(
            io::ErrorKind::AddrInUse,
            format!("another session answers on {}", path.display()),
        ));
    }
    let _ = std::fs::remove_file(path);
    let listener = UnixListener::bind(path)?;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    let (sender, requests) = crossbeam_channel::unbounded();
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let sender = sender.clone();
            let own = own.clone().map(OwnAgent::new);
            // With no thread to spare, the connection is dropped.
            let _ = std::thread::Builder::new().spawn(move || serve(stream, &sender, own));
        }
    });
    Ok(Listener {
        path: path.to_owned(),
        requests,
    })
}

/// The agent on this machine, for one connection to the session's socket.
/// It has a connection of its own to it, kept as long, since an agent
/// remembers what a connection is for (`session-bind@openssh.com`).
struct OwnAgent {
    socket: PathBuf,
    stream: Option<UnixStream>,
    /// Its keys, once asked for them.
    keys: Option<Vec<Key>>,
}

impl OwnAgent {
    fn new(socket: PathBuf) -> Self {
        Self {
            socket,
            stream: None,
            keys: None,
        }
    }

    /// Its answer to the request `body`, or none when it's not there.
    fn ask(&mut self, body: &[u8]) -> Option<Vec<u8>> {
        let mut stream = match self.stream.take() {
            Some(stream) => stream,
            None => connect(&self.socket, WAIT).ok()?,
        };
        write_message(&mut stream, body).ok()?;
        let answer = read_message(&mut stream).ok()?;
        self.stream = Some(stream);
        Some(answer)
    }

    /// Its keys. After [`PATIENCE`] without them, as while it's locked,
    /// `give_up` says whether to go on without.
    fn list(&mut self, give_up: impl FnOnce() -> bool) -> Option<&[Key]> {
        self.keys = self.ask_for_keys(give_up).ok();
        self.keys.as_deref()
    }

    fn ask_for_keys(&mut self, give_up: impl FnOnce() -> bool) -> io::Result<Vec<Key>> {
        let mut stream = match self.stream.take() {
            Some(stream) => stream,
            None => connect(&self.socket, WAIT)?,
        };
        stream.set_read_timeout(Some(PATIENCE))?;
        write_message(&mut stream, &LIST)?;
        let mut first = [0];
        let began = stream.read_exact(&mut first);
        // macOS refuses this once the agent has closed its end, with its
        // answer still there to read.
        let _ = stream.set_read_timeout(Some(WAIT));
        if let Err(err) = began {
            let slow = matches!(
                err.kind(),
                io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
            );
            if !slow {
                return Err(err);
            }
            if give_up() {
                // Not asked again for each key a program tries.
                return Ok(Vec::new());
            }
            stream.read_exact(&mut first)?;
        }
        let answer = read_message(&mut first.chain(&mut stream))?;
        self.stream = Some(stream);
        Ok(keys_in(&answer).unwrap_or_default())
    }

    /// [`Self::ask`], except that a request to sign with a key it doesn't
    /// have gets none.
    fn answer(&mut self, body: &[u8]) -> Option<Vec<u8>> {
        let is_sign = body.first() == Some(&SIGN_REQUEST);
        if is_sign && !signs_with(body).is_some_and(|key| self.has(key)) {
            return None;
        }
        self.ask(body)
    }

    fn has(&mut self, blob: &[u8]) -> bool {
        if self.keys.is_none() {
            self.list(|| true);
        }
        self.keys.iter().flatten().any(|key| key.blob == blob)
    }
}

/// Answers one connection's requests, one at a time, until it closes. Keys
/// `own` has are listed first and signed with there; without it, or for
/// any other key, the session answers.
fn serve(mut stream: UnixStream, requests: &Sender<Request>, mut own: Option<OwnAgent>) {
    // Hands `body` to the session, which answers on what this gives back.
    let pass_on = |body: Vec<u8>| {
        let (reply, answer) = crossbeam_channel::bounded(1);
        let _ = requests.send(Request { body, reply });
        answer
    };
    while let Ok(body) = read_message(&mut stream) {
        let answer = if body == LIST {
            // Both at once, as either may take a while.
            let answer = pass_on(body);
            // Longer than the session waits for a client that's silent.
            let short = PATIENCE * 2;
            let receive = |wait| keys_in(&answer.recv_timeout(wait).ok().flatten()?);
            let mut theirs = None;
            let mine = own.as_mut().and_then(|own| {
                own.list(|| {
                    theirs = receive(short);
                    theirs.as_ref().is_some_and(|keys| !keys.is_empty())
                })
            });
            if theirs.is_none() {
                let has_keys = mine.is_some_and(|keys| !keys.is_empty());
                theirs = receive(if has_keys { short } else { WAIT });
            }
            (mine.is_some() || theirs.is_some())
                .then(|| key_list(mine.into_iter().flatten().chain(theirs.iter().flatten())))
        } else {
            own.as_mut()
                .and_then(|own| own.answer(&body))
                .or_else(|| pass_on(body).recv_timeout(WAIT).ok().flatten())
        };
        if write_message(&mut stream, answer.as_deref().unwrap_or(&FAILURE)).is_err() {
            return;
        }
    }
}

fn connect(socket: &Path, wait: Duration) -> io::Result<UnixStream> {
    let stream = UnixStream::connect(socket)?;
    stream.set_read_timeout(Some(wait))?;
    Ok(stream)
}

/// Reads one message's body; fails at the end, or on one too long.
fn read_message(reader: &mut impl Read) -> io::Result<Vec<u8>> {
    let mut length = [0; 4];
    reader.read_exact(&mut length)?;
    let length = u32::from_be_bytes(length);
    if length == 0 || length > MESSAGE_LIMIT {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "not an ssh agent message",
        ));
    }
    let mut body = vec![0; length as usize];
    reader.read_exact(&mut body)?;
    Ok(body)
}

fn write_message(writer: &mut impl Write, body: &[u8]) -> io::Result<()> {
    let length = u32::try_from(body.len())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "an answer too long to send"))?;
    writer.write_all(&length.to_be_bytes())?;
    writer.write_all(body)?;
    writer.flush()
}

/// Asks the agent listening on `socket`, on this machine, the request
/// whose body is `body`, and gives back its answer's body. A client calls
/// this for the session's `Output::SshAgentRequest`.
pub fn ask(socket: &Path, body: &[u8]) -> io::Result<Vec<u8>> {
    ask_within(socket, body, WAIT)
}

/// [`ask`], waiting for the answer at most `wait`.
fn ask_within(socket: &Path, body: &[u8], wait: Duration) -> io::Result<Vec<u8>> {
    let mut stream = connect(socket, wait)?;
    write_message(&mut stream, body)?;
    read_message(&mut stream)
}

/// [`ask`] with the request and its answer in base64, as they go between
/// a session and its client; an error says why it couldn't be asked, as
/// without an agent (`socket`) or with one that doesn't answer.
pub fn ask_base64(socket: Option<&Path>, body: &str) -> Result<String, String> {
    use base64::Engine;
    let engine = &base64::engine::general_purpose::STANDARD;
    let body = engine.decode(body).map_err(|err| err.to_string())?;
    let socket = socket.ok_or("there's no ssh agent here (SSH_AUTH_SOCK isn't set)")?;
    let answer = ask(socket, &body).map_err(|err| {
        format!(
            "your ssh agent at {} doesn't answer: {err}",
            socket.display()
        )
    })?;
    Ok(engine.encode(answer))
}

/// Whether the agent at `socket` answers, asked for its keys within a
/// couple of seconds.
pub fn answers(socket: &Path) -> bool {
    ask_within(socket, &LIST, Duration::from_secs(2))
        .is_ok_and(|answer| answer.first() == Some(&KEYS))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_message_is_its_length_then_its_body() {
        let mut sent = Vec::new();
        write_message(&mut sent, &[11]).unwrap();
        assert_eq!(sent, [0, 0, 0, 1, 11]);
        assert_eq!(read_message(&mut sent.as_slice()).unwrap(), [11]);
        assert!(
            read_message(&mut [0u8, 0, 0, 0].as_slice()).is_err(),
            "an empty message isn't one"
        );
        assert!(
            read_message(&mut [0xffu8, 0, 0, 0].as_slice()).is_err(),
            "nor is one longer than an agent reads"
        );
    }
}
