use greed_core::Editor;
use greed_core::control::{self, Client};
use greed_core::luau::Host;
use greed_core::server::{self, Connection, Input};
use greed_text::ClientId;
use serde_json::json;

mod sessions;

/// A server answering requests on a session socket with `plugin`.
fn start(name: &str, plugin: &'static str) -> (Connection, std::path::PathBuf, String) {
    sessions::private();
    let session = control::listen(name, None).unwrap();
    let socket = session.socket.clone();
    let (_, token_file) = control::session_files(name);
    let token = std::fs::read_to_string(token_file).unwrap();
    let conn = server::spawn_with_session(
        move || {
            let mut editor = Editor::new(ClientId(1));
            editor.open("file", "hello", None);
            let host = Host::new(editor)?;
            if !plugin.is_empty() {
                host.load_str("answers", plugin)?;
            }
            Ok(host)
        },
        Some(session),
    );
    (conn, socket, token)
}

const ECHO: &str = r#"
local greed = require("@greed")
greed.on("control.request", function(req)
  if req.method == "echo" then
    greed.control.reply(req.id, { got = req.params, text = greed.view():buffer():text() })
  elseif req.method == "who" then
    greed.control.reply(req.id, req.client)
  elseif req.method == "later" then
    greed.sleep(10)
    greed.control.reply(req.id, "done")
  else
    greed.control.reply(req.id, nil, "unknown method " .. req.method)
  end
end)
"#;

fn name(test: &str) -> String {
    format!("test-{test}-{}", std::process::id())
}

#[test]
fn plugins_answer_requests_from_the_session_socket() {
    let (conn, socket, token) = start(&name("echo"), ECHO);
    let mut client = Client::connect(&socket, &token).unwrap();
    assert_eq!(
        client.call("echo", &json!({ "n": 1 })).unwrap(),
        Ok(json!({ "got": { "n": 1 }, "text": "hello" }))
    );
    assert_eq!(
        client.call("later", &json!(null)).unwrap(),
        Ok(json!("done"))
    );
    assert_eq!(
        client.call("nope", &json!(null)).unwrap(),
        Err("unknown method nope".to_owned())
    );
    conn.input.send(Input::Quit).unwrap();
    conn.server.join().unwrap().unwrap();
    assert!(!socket.exists(), "the socket goes when the editor stops");
}

#[test]
fn an_answer_with_broken_utf8_arrives_with_the_broken_bytes_replaced() {
    let plugin = r#"
local greed = require("@greed")
greed.on("control.request", function(req)
  greed.control.send(req.connection, "said", { text = "\xA5 sent" })
  greed.control.reply(req.id, { text = "\xA5 cut" })
end)
"#;
    let (conn, socket, token) = start(&name("broken-utf8"), plugin);
    let mut client = Client::connect(&socket, &token).unwrap();
    assert_eq!(
        client.call("any", &json!(null)).unwrap(),
        Ok(json!({ "text": "\u{fffd} cut" }))
    );
    conn.input.send(Input::Quit).unwrap();
    conn.server.join().unwrap().unwrap();
}

#[test]
fn a_services_session_is_named_apart_from_any_projects() {
    assert_eq!(control::service_session("chat"), "chat.service");
    assert_eq!(control::service_of("chat.service"), Some("chat"));
    assert_eq!(control::service_of("chat"), None);
    assert_eq!(
        control::service_of(".service"),
        None,
        "no service has no name"
    );
    // A project's session name never has a dot, whatever its folder's called.
    let project = greed_core::project::session_name(std::path::Path::new("/p/chat.service"), &[]);
    assert_eq!(control::service_of(&project), None, "{project}");
}

#[test]
fn connections_need_the_sessions_token() {
    let (conn, socket, _) = start(&name("token"), ECHO);
    let err = Client::connect(&socket, "wrong").err().unwrap();
    assert!(err.to_string().contains("wrong token"), "{err}");
    conn.input.send(Input::Quit).unwrap();
}

#[test]
fn requests_fail_clearly_when_no_plugin_answers() {
    let (conn, socket, token) = start(&name("unanswered"), "");
    let mut client = Client::connect(&socket, &token).unwrap();
    let answer = client.call("echo", &json!(null)).unwrap();
    assert!(answer.unwrap_err().contains("no plugin answers"));
    conn.input.send(Input::Quit).unwrap();
}

#[test]
fn starting_a_session_clears_what_crashed_ones_left() {
    sessions::private();
    let stale = name("stale");
    let (socket, token) = control::session_files(&stale);
    std::fs::create_dir_all(control::sessions_dir()).unwrap();
    // A socket nothing listens on any more, as a crash leaves it. The token
    // goes first: another test's session starting may clear the socket as
    // soon as it's there.
    std::fs::write(&token, "x").unwrap();
    drop(std::os::unix::net::UnixListener::bind(&socket).unwrap());
    let session = control::listen(&name("fresh"), None).unwrap();
    assert!(!socket.exists() && !token.exists());
    drop(session);
}

#[test]
fn a_second_session_with_a_running_ones_name_is_refused() {
    sessions::private();
    let name = name("twice");
    let first = control::listen(&name, None).unwrap();
    let (_, token_file) = control::session_files(&name);
    let token = std::fs::read_to_string(&token_file).unwrap();
    assert_eq!(token.len(), 32, "the token is there once it listens");
    let err = control::listen(&name, None).err().expect("refused");
    assert!(err.to_string().contains("already running"), "{err}");
    assert!(
        std::os::unix::net::UnixStream::connect(&first.socket).is_ok(),
        "the first one still answers"
    );
    assert_eq!(
        std::fs::read_to_string(&token_file).unwrap(),
        token,
        "and its token is untouched"
    );
}

#[test]
fn a_session_name_too_long_for_a_socket_is_refused_clearly() {
    sessions::private();
    let name = "x".repeat(200);
    let err = control::listen(&name, None).err().expect("refused");
    assert!(err.to_string().contains("too long"), "{err}");
}

#[test]
fn a_session_says_which_project_it_is_for_as_soon_as_it_listens() {
    sessions::private();
    let name = format!("described-{}", std::process::id());
    let root = std::path::Path::new("/some/project");
    let session = control::listen(&name, Some(root)).unwrap();
    assert!(
        session.socket.starts_with(control::socket_temp_dir()),
        "a test's sessions stay out of the user's folder: {}",
        session.socket.display()
    );
    let found = control::sessions().unwrap();
    let info = found.iter().find(|s| s.name == name).expect("listed");
    assert_eq!(info.root.as_deref(), Some(root));
    drop(session);
    assert!(
        !control::sessions().unwrap().iter().any(|s| s.name == name),
        "gone with the session"
    );
}

#[test]
fn greed_ctls_connections_are_a_shells_and_nothing_else_can_become_one() {
    let (conn, socket, token) = start(&name("shell"), ECHO);
    let mut shell = Client::connect_as(&socket, &token, true).unwrap();
    assert_eq!(shell.call("who", &json!(null)).unwrap(), Ok(json!("shell")));
    // One an agent opened says so, and can't take it back.
    let mut agents = Client::connect_for_agent(&socket, &token).unwrap();
    assert_eq!(
        agents.call("who", &json!(null)).unwrap(),
        Ok(json!("agent_shell"))
    );
    agents
        .call("auth", &json!({ "token": token, "shell": true }))
        .unwrap()
        .unwrap();
    assert_eq!(
        agents.call("who", &json!(null)).unwrap(),
        Ok(json!("agent_shell"))
    );
    // A plain connection, like greed mcp's, stays one even if what comes
    // through it says otherwise later.
    let mut plain = Client::connect(&socket, &token).unwrap();
    assert_eq!(
        plain.call("who", &json!(null)).unwrap(),
        Ok(json!("socket"))
    );
    plain
        .call("auth", &json!({ "token": token, "shell": true }))
        .unwrap()
        .unwrap();
    assert_eq!(
        plain.call("who", &json!(null)).unwrap(),
        Ok(json!("socket"))
    );
    // Nor after a wrong token, which leaves it unauthed for a moment.
    plain
        .call("auth", &json!({ "token": "wrong" }))
        .unwrap()
        .unwrap_err();
    plain
        .call("auth", &json!({ "token": token, "shell": true }))
        .unwrap()
        .unwrap();
    assert_eq!(
        plain.call("who", &json!(null)).unwrap(),
        Ok(json!("socket"))
    );
    conn.input.send(Input::Quit).unwrap();
    conn.server.join().unwrap().unwrap();
}

const ASK_BACK: &str = r#"
local greed = require("@greed")
local heard = nil
greed.on("control.request", function(req)
  if req.method == "ask" then
    greed.control.reply(req.id, true)
    local result, err = greed.control.request(req.connection, "elicitation/create", { message = req.params })
    heard = if result then result else { failed = err }
  elseif req.method == "heard" then
    greed.control.reply(req.id, heard or false)
  end
end)
"#;

#[test]
fn plugins_ask_the_client_a_request_came_from_and_wait_for_its_answer() {
    let (conn, socket, token) = start(&name("ask-back"), ASK_BACK);
    let mut client = Client::connect(&socket, &token).unwrap();
    client
        .set_wait(Some(std::time::Duration::from_secs(10)))
        .unwrap();
    assert_eq!(
        client.call("ask", &json!("May I?")).unwrap(),
        Ok(json!(true))
    );
    let asked = client.next_notification().unwrap();
    assert_eq!(asked["method"], "elicitation/create");
    assert_eq!(asked["params"]["message"], "May I?");
    assert_eq!(
        client.call("heard", &json!(null)).unwrap(),
        Ok(json!(false)),
        "it waits for the answer"
    );
    client
        .respond(&asked["id"], &json!({ "action": "accept" }))
        .unwrap();
    let mut heard = Ok(json!(false));
    for _ in 0..100 {
        heard = client.call("heard", &json!(null)).unwrap();
        if heard != Ok(json!(false)) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    assert_eq!(heard, Ok(json!({ "action": "accept" })));

    // A client that goes away without answering ends the wait, saying so.
    assert_eq!(
        client.call("ask", &json!("Again?")).unwrap(),
        Ok(json!(true))
    );
    client.next_notification().unwrap();
    drop(client);
    let mut other = Client::connect(&socket, &token).unwrap();
    for _ in 0..100 {
        heard = other.call("heard", &json!(null)).unwrap();
        if heard != Ok(json!({ "action": "accept" })) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    assert_eq!(heard, Ok(json!({ "failed": "the connection closed" })));
    conn.input.send(Input::Quit).unwrap();
    conn.server.join().unwrap().unwrap();
}

const NOTIFY: &str = r#"
local greed = require("@greed")
local last
greed.on("control.request", function(req)
  if req.method == "tell" then
    last = req.connection
    local sent = greed.control.send(req.connection, "notifications/tools/list_changed", { n = 1 })
    greed.control.reply(req.id, sent)
  elseif req.method == "tell-last" then
    greed.control.reply(req.id, greed.control.send(last, "notifications/hello", nil))
  end
end)
"#;

#[test]
fn plugins_send_notifications_to_the_connection_a_request_came_on() {
    let (conn, socket, token) = start(&name("notify"), NOTIFY);
    let mut client = Client::connect(&socket, &token).unwrap();
    assert_eq!(client.call("tell", &json!(null)).unwrap(), Ok(json!(true)));
    assert_eq!(
        client.take_notifications(),
        [
            json!({ "jsonrpc": "2.0", "method": "notifications/tools/list_changed", "params": { "n": 1 } })
        ],
        "it came before the answer, and the answer still came"
    );
    // Once that connection is gone, sending to it says so.
    drop(client);
    let mut other = Client::connect(&socket, &token).unwrap();
    let mut gone = Ok(json!(true));
    for _ in 0..50 {
        gone = other.call("tell-last", &json!(null)).unwrap();
        if gone == Ok(json!(false)) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    assert_eq!(gone, Ok(json!(false)));
    assert!(
        other.take_notifications().is_empty(),
        "nothing went to another connection"
    );
    conn.input.send(Input::Quit).unwrap();
    conn.server.join().unwrap().unwrap();
}

const CLOSED: &str = r#"
local greed = require("@greed")
local waiting, closed = {}, {}
greed.on("control.request", function(req)
  if req.method == "me" then
    greed.control.reply(req.id, req.connection)
  elseif req.method == "waiting" then
    greed.control.reply(req.id, waiting)
  elseif req.method == "closed" then
    greed.control.reply(req.id, closed)
  elseif req.method == "wait" then
    -- No answer, like a proposal nobody has decided on.
    table.insert(waiting, req.connection)
  end
end)
greed.on("control.closed", function(event)
  table.insert(closed, event.connection)
end)
"#;

/// The connections the plugin lists for `method`, asked through `client`
/// until `id` is among them.
fn listed(client: &mut Client, method: &str, id: &serde_json::Value) -> Vec<serde_json::Value> {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        let ids = client
            .call(method, &json!(null))
            .unwrap()
            .unwrap()
            .as_array()
            .cloned()
            .unwrap_or_default();
        if ids.contains(id) {
            return ids;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "{id} not {method}: {ids:?}"
        );
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
}

#[test]
fn plugins_hear_when_a_connection_closes_even_with_a_request_waiting() {
    use std::io::{BufRead, BufReader, Write};
    let (conn, socket, token) = start(&name("closed"), CLOSED);
    let mut watcher = Client::connect(&socket, &token).unwrap();

    let mut idle = Client::connect(&socket, &token).unwrap();
    let idle_id = idle.call("me", &json!(null)).unwrap().unwrap();
    drop(idle);
    listed(&mut watcher, "closed", &idle_id);

    // One that goes while the editor still owes it an answer.
    let mut waiting = std::os::unix::net::UnixStream::connect(&socket).unwrap();
    let mut answers = BufReader::new(waiting.try_clone().unwrap());
    let mut line = String::new();
    for (id, method, params) in [
        (1, "auth", json!({ "token": token })),
        (2, "me", json!(null)),
    ] {
        let request = json!({ "jsonrpc": "2.0", "id": id, "method": method, "params": params });
        writeln!(waiting, "{request}").unwrap();
        line.clear();
        answers.read_line(&mut line).unwrap();
    }
    let waiting_id = serde_json::from_str::<serde_json::Value>(&line).unwrap()["result"].clone();
    writeln!(
        waiting,
        "{}",
        json!({ "jsonrpc": "2.0", "id": 3, "method": "wait", "params": null })
    )
    .unwrap();
    listed(&mut watcher, "waiting", &waiting_id);
    drop(answers);
    drop(waiting);
    let closed = listed(&mut watcher, "closed", &waiting_id);
    assert!(
        !closed.contains(&watcher.call("me", &json!(null)).unwrap().unwrap()),
        "one still open isn't closed"
    );
    conn.input.send(Input::Quit).unwrap();
    conn.server.join().unwrap().unwrap();
}

#[test]
fn a_connection_that_never_asked_anything_closes_without_waking_plugins() {
    let (conn, socket, token) = start(&name("probed"), CLOSED);
    let mut watcher = Client::connect(&socket, &token).unwrap();
    // Looking whether the session is there, as listing sessions does, and
    // only signing in.
    for _ in 0..5 {
        drop(std::os::unix::net::UnixStream::connect(&socket).unwrap());
    }
    drop(Client::connect(&socket, &token).unwrap());

    let mut asked = Client::connect(&socket, &token).unwrap();
    let asked_id = asked.call("me", &json!(null)).unwrap().unwrap();
    drop(asked);
    assert_eq!(listed(&mut watcher, "closed", &asked_id), vec![asked_id]);
    conn.input.send(Input::Quit).unwrap();
    conn.server.join().unwrap().unwrap();
}

#[test]
fn a_line_too_long_ends_its_connection_and_the_session_goes_on() {
    use std::io::{Read, Write};
    let (conn, socket, token) = start(&name("long"), ECHO);
    let mut stream = std::os::unix::net::UnixStream::connect(&socket).unwrap();
    // Before it says the token, with no line break: more than a session reads.
    let chunk = vec![b'x'; 1 << 20];
    let limit = usize::try_from(control::LINE_LIMIT).unwrap();
    let mut sent = 0;
    while sent <= limit {
        if stream.write_all(&chunk).is_err() {
            break;
        }
        sent += chunk.len();
    }
    // macOS refuses this once the session has closed its end, which is what
    // the test is after.
    let _ = stream.set_read_timeout(Some(std::time::Duration::from_secs(10)));
    // Closed (or reset) without an answer.
    let mut rest = Vec::new();
    let _ = stream.read_to_end(&mut rest);
    assert!(rest.is_empty(), "{}", String::from_utf8_lossy(&rest));
    let mut client = Client::connect(&socket, &token).unwrap();
    assert!(client.call("echo", &json!(1)).unwrap().is_ok());
    conn.input.send(Input::Quit).unwrap();
}

#[test]
fn a_sessions_folder_others_can_write_in_or_a_link_is_refused() {
    use std::os::unix::fs::PermissionsExt;
    let base = std::env::temp_dir().join(format!("greed-sessions-dir-{}", std::process::id()));
    let ours = base.join("ours");
    std::fs::create_dir_all(&ours).unwrap();
    std::fs::set_permissions(&ours, std::fs::Permissions::from_mode(0o700)).unwrap();
    control::check_sessions_dir(&ours).unwrap();
    let open = base.join("open");
    std::fs::create_dir_all(&open).unwrap();
    std::fs::set_permissions(&open, std::fs::Permissions::from_mode(0o777)).unwrap();
    assert!(
        control::check_sessions_dir(&open).is_err(),
        "anyone can write in it"
    );
    let link = base.join("link");
    std::os::unix::fs::symlink(&ours, &link).unwrap();
    assert!(control::check_sessions_dir(&link).is_err(), "a link");
    std::fs::remove_dir_all(&base).unwrap();
}

#[test]
fn a_sessions_folder_is_made_closed_to_others_and_one_left_open_is_closed() {
    use std::os::unix::fs::{MetadataExt, PermissionsExt};
    let base = std::env::temp_dir().join(format!("greed-make-sessions-{}", std::process::id()));
    let mode = |dir: &std::path::Path| std::fs::metadata(dir).unwrap().mode() & 0o777;
    let new = base.join("new/run");
    control::make_sessions_dir(&new).unwrap();
    assert_eq!(mode(&new), 0o700);
    // As greed 0.3.0 left it under a umask of 002, as Ubuntu's is.
    let left = base.join("left");
    std::fs::create_dir_all(&left).unwrap();
    std::fs::set_permissions(&left, std::fs::Permissions::from_mode(0o775)).unwrap();
    control::make_sessions_dir(&left).unwrap();
    assert_eq!(mode(&left), 0o700, "closed again");
    let link = base.join("link");
    std::os::unix::fs::symlink(&new, &link).unwrap();
    assert!(
        control::make_sessions_dir(&link).is_err(),
        "a link stays refused"
    );
    std::fs::remove_dir_all(&base).unwrap();
}

const ORDER: &str = r#"
local greed = require("@greed")
greed.on("control.request", function(req)
  if req.method == "slow" then
    greed.sleep(300)
    greed.control.reply(req.id, "slow")
  elseif req.method == "fast" then
    greed.control.reply(req.id, "fast")
  elseif req.method == "both" then
    greed.control.reply(req.id, req.params)
    greed.control.send(req.connection, "after", req.params)
  elseif req.method == "flood" then
    for i = 1, 20000 do
      if not greed.control.send(req.connection, "flood", { n = i, pad = string.rep("x", 200) }) then
        break
      end
    end
    greed.control.reply(req.id, "flooded")
  else
    greed.control.reply(req.id, nil, "unknown method " .. req.method)
  end
end)
"#;

/// A connection to `socket` that's past auth, read and written by hand to
/// see each line as it comes.
fn raw(
    socket: &std::path::Path,
    token: &str,
) -> (
    std::os::unix::net::UnixStream,
    std::io::BufReader<std::os::unix::net::UnixStream>,
) {
    use std::io::{BufRead, Write};
    let mut stream = std::os::unix::net::UnixStream::connect(socket).unwrap();
    let auth =
        json!({ "jsonrpc": "2.0", "id": 0, "method": "auth", "params": { "token": token.trim() } });
    writeln!(stream, "{auth}").unwrap();
    let mut reader = std::io::BufReader::new(stream.try_clone().unwrap());
    let mut line = String::new();
    reader.read_line(&mut line).unwrap();
    assert!(line.contains("true"), "{line}");
    (stream, reader)
}

fn next(reader: &mut std::io::BufReader<std::os::unix::net::UnixStream>) -> serde_json::Value {
    use std::io::BufRead;
    let mut line = String::new();
    reader.read_line(&mut line).unwrap();
    serde_json::from_str(&line).unwrap_or_else(|_| panic!("not JSON: {line:?}"))
}

#[test]
fn a_slow_request_doesnt_hold_up_the_ones_after_it() {
    use std::io::Write;
    let (conn, socket, token) = start(&name("pipelined"), ORDER);
    let (mut stream, mut reader) = raw(&socket, &token);
    writeln!(
        stream,
        "{}",
        json!({ "jsonrpc": "2.0", "id": 1, "method": "slow" })
    )
    .unwrap();
    writeln!(
        stream,
        "{}",
        json!({ "jsonrpc": "2.0", "id": 2, "method": "fast" })
    )
    .unwrap();
    assert_eq!(next(&mut reader)["id"], 2, "the fast one is answered first");
    assert_eq!(next(&mut reader)["id"], 1);
    conn.input.send(Input::Quit).unwrap();
}

#[test]
fn a_reply_is_never_overtaken_by_a_notification_sent_after_it() {
    use std::io::Write;
    let (conn, socket, token) = start(&name("ordered"), ORDER);
    let (mut stream, mut reader) = raw(&socket, &token);
    for n in 1..=200 {
        let both = json!({ "jsonrpc": "2.0", "id": n, "method": "both", "params": { "n": n } });
        writeln!(stream, "{both}").unwrap();
    }
    for n in 1..=200 {
        let reply = next(&mut reader);
        assert_eq!(reply["id"], n, "the reply first: {reply}");
        let after = next(&mut reader);
        assert_eq!(after["method"], "after", "{after}");
        assert_eq!(after["params"]["n"], n);
    }
    conn.input.send(Input::Quit).unwrap();
}

#[test]
fn a_connection_that_stops_reading_is_cut_off_without_holding_up_the_editor() {
    use std::io::Write;
    let (conn, socket, token) = start(&name("slowreader"), ORDER);
    let (mut stuck, _never_read) = raw(&socket, &token);
    writeln!(
        stuck,
        "{}",
        json!({ "jsonrpc": "2.0", "id": 1, "method": "flood" })
    )
    .unwrap();
    // Others are answered at once meanwhile.
    let mut other = Client::connect(&socket, &token).unwrap();
    let asked = std::time::Instant::now();
    assert_eq!(other.call("fast", &json!(null)).unwrap(), Ok(json!("fast")));
    assert!(
        asked.elapsed() < std::time::Duration::from_secs(2),
        "{:?}",
        asked.elapsed()
    );
    conn.input.send(Input::Quit).unwrap();
}

#[test]
fn a_client_that_closes_its_side_gets_its_answers_and_is_done_at_once() {
    let (conn, socket, token) = start(&name("finish"), ORDER);
    let client = Client::connect(&socket, &token).unwrap();
    let input = [
        json!({ "jsonrpc": "2.0", "id": 1, "method": "fast" }).to_string(),
        json!({ "jsonrpc": "2.0", "id": 2, "method": "slow" }).to_string(),
    ]
    .join("\n");
    let mut written = Vec::new();
    let started = std::time::Instant::now();
    client
        .pipe(std::io::Cursor::new(input.into_bytes()), &mut written)
        .unwrap();
    let answers: Vec<serde_json::Value> = String::from_utf8(written)
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    assert_eq!(answers.len(), 2, "both answered: {answers:?}");
    assert!(
        started.elapsed() < std::time::Duration::from_secs(1),
        "done once answered, not after a wait: {:?}",
        started.elapsed()
    );
    conn.input.send(Input::Quit).unwrap();
}
