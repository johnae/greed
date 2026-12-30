//! Programs in a session reaching your ssh agent through an attached
//! client that relays it.

use std::io::{BufRead, Read, Write};
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use greed_core::Editor;
use greed_core::control::{self, Attachment, Client};
use greed_core::luau::Host;
use greed_core::render::Size;
use greed_core::server::{self, Connection, Input, Output};
use greed_core::ssh_agent;
use greed_text::ClientId;

mod sessions;

const LIST_KEYS: [u8; 1] = [11];
const FAILURE: [u8; 1] = [5];
/// A plugin that lets every program sign.
const ALLOW: &str = "local greed = require('@greed')
    greed.on('ssh_agent.use', function(event)
        greed.ssh_agent.answer(event.id, event.host ~= nil)
    end)";

/// A session listening for agent requests, with `plugin` loaded if given,
/// and its agent socket and a way to attach to it, relaying an agent or not.
struct Session {
    conn: Connection,
    agent: PathBuf,
    socket: PathBuf,
    token: String,
}

impl Session {
    fn start(label: &str, plugin: Option<&'static str>) -> Self {
        Self::start_with(label, plugin, None)
    }

    /// One on a machine that has an ssh agent of its own, at `own`.
    fn start_with(label: &str, plugin: Option<&'static str>, own: Option<PathBuf>) -> Self {
        sessions::private();
        let name = format!("agent-{label}-{}", std::process::id());
        let mut session = control::listen(&name, None).unwrap();
        let agent = ssh_agent::socket_of(&name);
        session.serve_ssh_agent(&agent, own).unwrap();
        let socket = session.socket.clone();
        let token = std::fs::read_to_string(control::session_files(&name).1).unwrap();
        let conn = server::spawn_with_session(
            move || {
                let mut editor = Editor::new(ClientId(1));
                editor.open("file", "hello", None);
                let host = Host::new(editor)?;
                if let Some(plugin) = plugin {
                    host.load_str("user/agent", plugin)?;
                }
                Ok(host)
            },
            Some(session),
        );
        Self {
            conn,
            agent,
            socket,
            token,
        }
    }

    /// Attaches a client, which relays the agent at `relays` if given, once
    /// the session has it: after its first frame. Counts the requests it
    /// gets.
    fn attach(&self, relays: Option<PathBuf>) -> Arc<AtomicUsize> {
        let got = Arc::new(AtomicUsize::new(0));
        let count = got.clone();
        let mut params = control::attach_params("tui");
        params["ssh_agent"] = serde_json::Value::Bool(relays.is_some());
        let Attachment {
            mut reader,
            mut writer,
            ..
        } = Client::connect(&self.socket, &self.token)
            .unwrap()
            .attach_with(&params)
            .unwrap();
        let resize = Input::Resize(Size {
            width: 20,
            height: 4,
        });
        writeln!(writer, "{}", serde_json::to_string(&resize).unwrap()).unwrap();
        let mut line = String::new();
        while !matches!(
            serde_json::from_str(&line),
            Ok(Output::Frame(_) | Output::Delta(_))
        ) {
            line.clear();
            reader.read_line(&mut line).unwrap();
        }
        std::thread::spawn(move || {
            for line in reader.lines() {
                let Ok(line) = line else { return };
                let Ok(Output::SshAgentRequest(id, body)) = serde_json::from_str(&line) else {
                    continue;
                };
                count.fetch_add(1, Ordering::SeqCst);
                let answer = ssh_agent::ask_base64(relays.as_deref(), &body).ok();
                let reply = serde_json::to_string(&Input::SshAgentReply(id, answer)).unwrap();
                if writeln!(writer, "{reply}").is_err() {
                    return;
                }
            }
        });
        got
    }

    /// What a program in the session gets for `request`.
    fn ask(&self, request: &[u8]) -> Vec<u8> {
        ssh_agent::ask(&self.agent, request).unwrap()
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.conn.input.send(Input::Quit);
    }
}

/// An ssh agent's message part: a string's length and then the string.
fn string(text: &str) -> Vec<u8> {
    let mut out = u32::try_from(text.len()).unwrap().to_be_bytes().to_vec();
    out.extend(text.as_bytes());
    out
}

/// An agent's answer listing the keys `names`.
fn keys(names: &[&str]) -> Vec<u8> {
    let mut answer = vec![12];
    answer.extend(u32::try_from(names.len()).unwrap().to_be_bytes());
    for name in names {
        answer.extend(string(name));
        answer.extend(string(&format!("{name}'s comment")));
    }
    answer
}

/// A request to sign with the key `name`.
fn sign(name: &str) -> Vec<u8> {
    let mut request = vec![13];
    request.extend(string(name));
    request.extend(string("what to sign"));
    request.extend([0; 4]);
    request
}

/// What the fake agent `label` answers to signing.
fn signed(label: &str) -> Vec<u8> {
    let mut answer = vec![14];
    answer.extend(string(label));
    answer
}

/// A fake ssh agent on this machine with the keys `names`, and how many
/// times it signed. Any other request gets how many came before it on the
/// same connection.
fn fake_agent(label: &'static str, names: &'static [&'static str]) -> (PathBuf, Arc<AtomicUsize>) {
    let dir = std::env::temp_dir().join(format!("greed-fake-agent-{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("agent.sock");
    let listener = UnixListener::bind(&path).unwrap();
    let signs = Arc::new(AtomicUsize::new(0));
    let count = signs.clone();
    std::thread::spawn(move || {
        for mut stream in listener.incoming().flatten() {
            let count = count.clone();
            std::thread::spawn(move || {
                let mut length = [0; 4];
                for before in 0u8.. {
                    if stream.read_exact(&mut length).is_err() {
                        return;
                    }
                    let mut body = vec![0; u32::from_be_bytes(length) as usize];
                    stream.read_exact(&mut body).unwrap();
                    let answer = match body[0] {
                        11 => keys(names),
                        13 if names.iter().any(|name| body == sign(name)) => {
                            count.fetch_add(1, Ordering::SeqCst);
                            signed(label)
                        }
                        13 => FAILURE.to_vec(),
                        _ => vec![6, before],
                    };
                    let length = u32::try_from(answer.len()).unwrap().to_be_bytes();
                    stream.write_all(&[&length[..], &answer].concat()).unwrap();
                }
            });
        }
    });
    (path, signs)
}

fn remove(agent: &Path) {
    let _ = std::fs::remove_dir_all(agent.parent().unwrap());
}

#[test]
fn listing_keys_asks_only_the_clients_that_relay_an_agent() {
    let (agent, _) = fake_agent("list", &["laptop"]);
    let session = Session::start("list", None);
    let relaying = session.attach(Some(agent.clone()));
    let other = session.attach(None);
    for _ in 0..2 {
        assert_eq!(session.ask(&LIST_KEYS), keys(&["laptop"]));
    }
    assert_eq!(relaying.load(Ordering::SeqCst), 2);
    assert_eq!(other.load(Ordering::SeqCst), 0);
    remove(&agent);
}

#[test]
fn the_keys_of_every_client_show_and_each_signs_where_it_is() {
    let (first, first_signs) = fake_agent("first", &["first", "both"]);
    let (second, second_signs) = fake_agent("second", &["second", "both"]);
    let session = Session::start("several", Some(ALLOW));
    session.attach(Some(first.clone()));
    session.attach(Some(second.clone()));
    let listed = session.ask(&LIST_KEYS);
    assert!(
        listed == keys(&["second", "both", "first"])
            || listed == keys(&["first", "both", "second"]),
        "each once: {listed:?}"
    );
    assert_eq!(session.ask(&sign("first")), signed("first"));
    assert_eq!(session.ask(&sign("second")), signed("second"));
    assert_eq!(session.ask(&sign("nobody's")), FAILURE);
    assert_eq!(first_signs.load(Ordering::SeqCst), 1);
    assert_eq!(second_signs.load(Ordering::SeqCst), 1);
    remove(&first);
    remove(&second);
}

#[test]
fn a_client_whose_agent_never_answers_holds_the_others_keys_up_only_shortly() {
    let (agent, _) = fake_agent("awake", &["awake"]);
    // It takes connections, and that's all.
    let asleep = agent.with_file_name("asleep.sock");
    let _asleep = UnixListener::bind(&asleep).unwrap();
    let session = Session::start("asleep", None);
    session.attach(Some(agent.clone()));
    session.attach(Some(asleep));
    let began = std::time::Instant::now();
    assert_eq!(session.ask(&LIST_KEYS), keys(&["awake"]));
    assert!(began.elapsed() < std::time::Duration::from_secs(30));
    remove(&agent);
}

#[test]
fn the_machines_own_keys_come_first_and_sign_without_asking() {
    let (own, own_signs) = fake_agent("own", &["own", "both"]);
    let (theirs, their_signs) = fake_agent("theirs", &["both", "theirs"]);
    // No plugin may allow anything here.
    let session = Session::start_with("own", None, Some(own.clone()));
    assert_eq!(session.ask(&LIST_KEYS), keys(&["own", "both"]), "alone");
    session.attach(Some(theirs.clone()));
    assert_eq!(session.ask(&LIST_KEYS), keys(&["own", "both", "theirs"]));
    assert_eq!(session.ask(&sign("own")), signed("own"));
    assert_eq!(session.ask(&sign("both")), signed("own"));
    assert_eq!(
        session.ask(&sign("theirs")),
        FAILURE,
        "that has to be asked"
    );
    assert_eq!(own_signs.load(Ordering::SeqCst), 2);
    assert_eq!(their_signs.load(Ordering::SeqCst), 0);
    remove(&own);
    remove(&theirs);
}

#[test]
fn a_silent_agent_hides_nobody_elses_keys() {
    let (own, _) = fake_agent("loud", &["own"]);
    let (theirs, _) = fake_agent("there", &["theirs"]);
    let silent = own.with_file_name("silent.sock");
    let _silent = UnixListener::bind(&silent).unwrap();

    // One of the clients' agents.
    let session = Session::start_with("silent", Some(ALLOW), Some(own.clone()));
    session.attach(Some(theirs.clone()));
    session.attach(Some(silent.clone()));
    assert_eq!(session.ask(&LIST_KEYS), keys(&["own", "theirs"]));

    // The machine's own, on one connection as ssh has it.
    let session = Session::start_with("silent-own", Some(ALLOW), Some(silent));
    session.attach(Some(theirs.clone()));
    let mut program = std::os::unix::net::UnixStream::connect(&session.agent).unwrap();
    let mut ask = |request: &[u8], expected: Vec<u8>| {
        let length = u32::try_from(request.len()).unwrap().to_be_bytes();
        program.write_all(&[&length[..], request].concat()).unwrap();
        let mut answer = vec![0; 4 + expected.len()];
        program.read_exact(&mut answer).unwrap();
        assert_eq!(answer[4..], expected);
    };
    ask(&LIST_KEYS, keys(&["theirs"]));
    ask(&sign("theirs"), signed("there"));
    remove(&own);
    remove(&theirs);
}

#[test]
fn the_machines_own_agent_gets_one_connection_for_each_a_program_makes() {
    let (own, _) = fake_agent("kept", &["own"]);
    let session = Session::start_with("kept", None, Some(own.clone()));
    let mut program = std::os::unix::net::UnixStream::connect(&session.agent).unwrap();
    // Like session-bind, which the agent remembers for the connection.
    for before in 0..3 {
        program.write_all(&[0, 0, 0, 1, 27]).unwrap();
        let mut answer = [0; 6];
        program.read_exact(&mut answer).unwrap();
        assert_eq!(answer, [0, 0, 0, 2, 6, before]);
    }
    remove(&own);
}

#[test]
fn with_the_machines_own_agent_gone_the_clients_still_answer() {
    let (agent, _) = fake_agent("left", &["laptop"]);
    let session = Session::start_with("left", Some(ALLOW), Some(agent.with_file_name("gone")));
    assert_eq!(session.ask(&LIST_KEYS), FAILURE);
    session.attach(Some(agent.clone()));
    assert_eq!(session.ask(&LIST_KEYS), keys(&["laptop"]));
    assert_eq!(session.ask(&sign("laptop")), signed("left"));
    remove(&agent);
}

#[test]
fn with_no_client_relaying_an_agent_a_request_fails_at_once() {
    let session = Session::start("none", None);
    assert_eq!(session.ask(&LIST_KEYS), FAILURE, "nobody attached");
    let other = session.attach(None);
    assert_eq!(session.ask(&LIST_KEYS), FAILURE, "one that doesn't relay");
    assert_eq!(other.load(Ordering::SeqCst), 0);
}

#[test]
fn signing_with_no_plugin_to_ask_is_refused() {
    let (agent, signs) = fake_agent("unasked", &["laptop"]);
    let session = Session::start("unasked", None);
    session.attach(Some(agent.clone()));
    assert_eq!(session.ask(&sign("laptop")), FAILURE);
    assert_eq!(signs.load(Ordering::SeqCst), 0, "the agent never saw it");
    remove(&agent);
}

#[test]
fn signing_goes_on_once_a_plugin_allows_it() {
    let (agent, signs) = fake_agent("allowed", &["laptop"]);
    let session = Session::start("allowed", Some(ALLOW));
    session.attach(Some(agent.clone()));
    // The keys weren't listed before.
    assert_eq!(session.ask(&sign("laptop")), signed("allowed"));
    assert_eq!(signs.load(Ordering::SeqCst), 1);
    assert_eq!(session.ask(&[13, 1, 2]), FAILURE, "it names no key");
    remove(&agent);
}

#[test]
fn plugins_hear_what_the_key_is_called_and_when_a_request_is_over() {
    let (agent, signs) = fake_agent("named", &["laptop", "other"]);
    let noted = agent.with_file_name("over");
    let plugin = format!(
        "local greed = require('@greed')
         greed.on('ssh_agent.use', function(event)
             if event.key == \"laptop's comment\" then
                 greed.ssh_agent.answer(event.id, true)
             else
                 greed.detach()
             end
         end)
         greed.on('ssh_agent.over', function(event)
             greed.fs.write('{}', tostring(greed.ssh_agent.answer(event.id, true)))
         end)",
        noted.display()
    );
    let session = Session::start("named", Some(plugin.leak()));
    session.attach(Some(agent.clone()));
    assert_eq!(session.ask(&sign("laptop")), signed("named"));
    assert!(!noted.exists(), "answered in time");
    // The client goes while its key is asked about.
    assert_eq!(session.ask(&sign("other")), FAILURE);
    let heard = (0..500).any(|_| {
        std::thread::sleep(std::time::Duration::from_millis(10));
        std::fs::read_to_string(&noted).is_ok_and(|said| said == "false")
    });
    assert!(heard, "plugins hear that it no longer waits");
    assert_eq!(signs.load(Ordering::SeqCst), 1);
    remove(&agent);
}

#[test]
fn signing_a_plugin_refuses_is_refused() {
    let (agent, signs) = fake_agent("refused", &["laptop"]);
    let session = Session::start(
        "refused",
        Some(
            "local greed = require('@greed')
             greed.on('ssh_agent.use', function(event)
                 greed.sleep(10)
                 greed.ssh_agent.answer(event.id, false)
             end)",
        ),
    );
    session.attach(Some(agent.clone()));
    assert_eq!(session.ask(&sign("laptop")), FAILURE);
    assert_eq!(signs.load(Ordering::SeqCst), 0);
    remove(&agent);
}

#[test]
fn an_agent_that_answers_is_told_from_one_whose_socket_is_gone() {
    let (agent, _) = fake_agent("answers", &[]);
    assert!(ssh_agent::answers(&agent));
    let gone = agent.with_file_name("gone.sock");
    assert!(!ssh_agent::answers(&gone));
    // Asked through it, it says why, naming the socket.
    let why = ssh_agent::ask_base64(Some(&gone), "Cw==").unwrap_err();
    assert!(
        why.contains("doesn't answer") && why.contains("gone.sock"),
        "{why}"
    );
    remove(&agent);
}
