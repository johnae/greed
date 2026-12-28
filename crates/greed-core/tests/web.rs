//! `greed.web.serve`: files from a plugin's folder, WebSocket connections to
//! its handlers, and what a plugin may serve.

use std::io::{Read, Write};
use std::net::TcpStream;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use greed_core::Editor;
use greed_core::luau::Host;
use greed_text::ClientId;
use tungstenite::Message;

fn temp_dir(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("greed-web-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

/// Finishes the host's background work until `done` says so, or fails
/// after ten seconds.
fn until(host: &Host, done: impl Fn(&Host) -> bool) {
    let jobs = host.finished_jobs();
    let deadline = Instant::now() + Duration::from_secs(10);
    while !done(host) {
        assert!(Instant::now() < deadline, "gave up waiting");
        if let Ok(job) = jobs.recv_timeout(Duration::from_millis(50)) {
            host.finish_job(job).unwrap();
        }
    }
}

/// What a plain HTTP request for `request_line` gets back, whole.
fn fetch(port: u16, request_line: &str) -> String {
    let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
    write!(stream, "{request_line}\r\nHost: localhost\r\n\r\n").unwrap();
    let mut answer = String::new();
    stream.read_to_string(&mut answer).unwrap();
    answer
}

fn serving(root: &Path) -> (Host, u16) {
    let host = Host::new(Editor::new(ClientId(1))).unwrap();
    host.eval(&format!(
        r#"local greed = require("@greed")
        heard = {{}}
        server = greed.web.serve({{
            root = {root:?},
            on_open = function(opened)
                table.insert(heard, `open {{opened.query}} {{opened.host}}`)
            end,
            on_message = function(connection, text)
                table.insert(heard, `message {{text}}`)
                server:send(connection, `echo {{text}}`)
            end,
            on_close = function(connection)
                table.insert(heard, "closed")
            end,
        }})"#,
        root = root.display().to_string()
    ))
    .unwrap();
    let port = host.eval("return server.port").unwrap().parse().unwrap();
    (host, port)
}

#[test]
fn files_in_the_root_are_served_and_nothing_else() {
    let root = temp_dir("files");
    std::fs::write(root.join("index.html"), "<p>hello</p>").unwrap();
    std::fs::write(root.join(".devices"), "secret").unwrap();
    let (_host, port) = serving(&root);

    let page = fetch(port, "GET / HTTP/1.1");
    assert!(page.starts_with("HTTP/1.1 200 OK"), "{page}");
    assert!(page.contains("Content-Type: text/html"), "{page}");
    assert!(
        page.contains("Content-Security-Policy: default-src 'self'"),
        "{page}"
    );
    assert!(page.contains("media-src 'self' blob:;"), "{page}");
    assert!(page.ends_with("<p>hello</p>"), "{page}");

    let hidden = fetch(port, "GET /.devices HTTP/1.1");
    assert!(hidden.starts_with("HTTP/1.1 404"), "{hidden}");
    let climbed = fetch(port, "GET /../../etc/passwd HTTP/1.1");
    assert!(climbed.starts_with("HTTP/1.1 404"), "{climbed}");
    let posted = fetch(port, "POST / HTTP/1.1");
    assert!(posted.starts_with("HTTP/1.1 405"), "{posted}");
    let head = fetch(port, "HEAD / HTTP/1.1");
    assert!(
        head.starts_with("HTTP/1.1 200") && !head.contains("hello"),
        "{head}"
    );
    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn a_websocket_connection_reaches_the_plugin_and_hears_back() {
    let root = temp_dir("socket");
    let (host, port) = serving(&root);
    let client = std::thread::spawn(move || {
        let (mut socket, _) =
            tungstenite::connect(format!("ws://127.0.0.1:{port}/ws?code=4242")).unwrap();
        socket.send(Message::text("hi")).unwrap();
        let answer = socket.read().unwrap();
        socket.close(None).unwrap();
        // Read until the server agrees to close.
        while socket.read().is_ok() {}
        answer.into_text().unwrap().as_str().to_owned()
    });
    until(&host, |host| {
        host.eval("return heard[#heard] == 'closed'").unwrap() == "true"
    });
    assert_eq!(client.join().unwrap(), "echo hi");
    let heard = host.eval("return table.concat(heard, '|')").unwrap();
    assert_eq!(
        heard,
        format!("open code=4242 127.0.0.1:{port}|message hi|closed")
    );

    // Stopped, it takes no more connections.
    host.eval("server:stop()").unwrap();
    std::thread::sleep(Duration::from_millis(100));
    assert!(tungstenite::connect(format!("ws://127.0.0.1:{port}/ws")).is_err());
    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn a_connection_told_to_close_does_even_in_the_middle_of_a_message() {
    let root = temp_dir("close");
    let (host, port) = serving(&root);
    let (mut socket, _) = tungstenite::connect(format!("ws://127.0.0.1:{port}/ws")).unwrap();
    socket.send(Message::text("hi")).unwrap();
    until(&host, |host| {
        host.eval("return #heard == 2").unwrap() == "true"
    });
    let tungstenite::stream::MaybeTlsStream::Plain(mut stream) = socket.into_inner() else {
        panic!("not a plain stream");
    };
    // A long message, a byte at a time, faster than the server looks for
    // what it has to send.
    let sending = std::thread::spawn(move || {
        let started = Instant::now();
        stream
            .write_all(&[0x81, 0xfe, 0xff, 0xff, 0, 0, 0, 0])
            .unwrap();
        while started.elapsed() < Duration::from_secs(8) {
            if stream.write_all(b"x").is_err() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        false
    });
    std::thread::sleep(Duration::from_millis(100));
    host.eval("server:close(1)").ok();
    host.eval("for n = 1, 100 do server:close(n) end").unwrap();
    assert!(sending.join().unwrap(), "closed while it still sent");
    until(&host, |host| {
        host.eval("return heard[#heard] == 'closed'").unwrap() == "true"
    });
    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn messages_wait_with_the_client_while_the_plugin_is_behind() {
    let (events, received) = crossbeam_channel::unbounded();
    let server = greed_core::web::Server::start("127.0.0.1", 0, None, events).unwrap();
    let port = server.address().port();
    let (mut socket, _) = tungstenite::connect(format!("ws://127.0.0.1:{port}/ws")).unwrap();
    for n in 0..200 {
        socket.send(Message::text(n.to_string())).unwrap();
    }
    std::thread::sleep(Duration::from_millis(300));
    let few = received.len();
    assert!(few < 100, "{few} read ahead");
    let mut heard = Vec::new();
    while heard.len() < 200 {
        let event = received.recv_timeout(Duration::from_secs(5)).unwrap();
        if let greed_core::web::Event::Message { connection, text } = event {
            server.taken(connection);
            heard.push(text);
        }
    }
    assert_eq!(heard.last().unwrap(), "199", "all of them, in order");
}

#[test]
fn a_plugin_serves_only_its_own_folder_unless_it_may_read_files() {
    let host = Host::new(Editor::new(ClientId(1))).unwrap();
    let plugin = |name: &str, capabilities: &str, root: &str| {
        let dir = temp_dir(name);
        std::fs::write(
            dir.join("plugin.toml"),
            format!("name = \"{name}\"\ncapabilities = [{capabilities}]\n"),
        )
        .unwrap();
        std::fs::write(dir.join("index.html"), "page").unwrap();
        let root = if root == "own" {
            dir.display().to_string()
        } else {
            root.to_owned()
        };
        std::fs::write(
            dir.join("init.luau"),
            format!(
                "local server = require('@greed').web.serve({{ root = {root:?} }})\nserver:stop()\n"
            ),
        )
        .unwrap();
        dir
    };
    let elsewhere = std::env::temp_dir().display().to_string();

    let own = plugin("web-own", "\"web\"", "own");
    host.load_dirs(std::slice::from_ref(&own)).unwrap();

    let outside = plugin("web-outside", "\"web\"", &elsewhere);
    let refused = host
        .load_dirs(std::slice::from_ref(&outside))
        .unwrap_err()
        .to_string();
    assert!(
        refused.contains("only serve files from its own folder"),
        "{refused}"
    );

    let reader = plugin("web-reader", "\"web\", \"fs.read\"", &elsewhere);
    host.load_dirs(std::slice::from_ref(&reader)).unwrap();

    let without = plugin("web-without", "", "own");
    let refused = host
        .load_dirs(std::slice::from_ref(&without))
        .unwrap_err()
        .to_string();
    assert!(refused.contains("web"), "{refused}");

    for dir in [own, outside, reader, without] {
        let _ = std::fs::remove_dir_all(dir);
    }
}

#[test]
fn connections_past_the_limit_are_closed_until_others_end() {
    let root = temp_dir("limit");
    std::fs::write(root.join("index.html"), "home").unwrap();
    let (_host, port) = serving(&root);
    // Each holds its thread while it doesn't finish its request.
    let held: Vec<TcpStream> = (0..greed_core::web::CONNECTION_LIMIT)
        .map(|_| TcpStream::connect(("127.0.0.1", port)).unwrap())
        .collect();
    std::thread::sleep(Duration::from_millis(200));
    // A refused one may be reset rather than closed.
    let answer = || {
        let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
        let _ = write!(stream, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n");
        let mut answer = String::new();
        let _ = stream.read_to_string(&mut answer);
        answer
    };
    assert_eq!(answer(), "", "closed with no answer");
    drop(held);
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        if answer().ends_with("home") {
            break;
        }
        assert!(Instant::now() < deadline, "served again once they ended");
        std::thread::sleep(Duration::from_millis(50));
    }
    let _ = std::fs::remove_dir_all(&root);
}
