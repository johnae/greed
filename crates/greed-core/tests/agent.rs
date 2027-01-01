use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};

use greed_core::Editor;
use greed_core::control::{self, Client};
use greed_core::luau::Host;
use greed_core::server::{self, Connection, Input};
use greed_text::{ClientId, Selection};
use serde_json::{Value, json};

mod sessions;

fn plugin(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../runtime/plugins")
        .join(name)
}

/// An editor with the agent plugin, showing `text` with "two" selected, and a
/// client connected to its session.
fn start(label: &str, text: &'static str) -> (Connection, Client) {
    start_with(label, text, Vec::new())
}

/// [`start`], loading the plugins in `extra` too, after the agent plugin.
fn start_with(label: &str, text: &'static str, extra: Vec<PathBuf>) -> (Connection, Client) {
    sessions::private();
    let name = format!("agent-{label}-{}", std::process::id());
    let session = control::listen(&name, None).unwrap();
    let conn = server::spawn_with_session(
        move || {
            let mut editor = Editor::new(ClientId(1));
            let (_, view) = editor.open("file", text, Some("notes.md".into()));
            editor.view_mut(view).selection = Selection::single(4, 7);
            let host = Host::new(editor)?;
            // On a busy machine a stall notice would take the status line
            // the window test waits on.
            host.quiet_stalls();
            host.load_dirs(&[
                plugin("core"),
                plugin("helix"),
                plugin("picker"),
                plugin("terminal"),
                plugin("multibuffer"),
                plugin("operations"),
                plugin("approvals"),
                plugin("describe"),
                plugin("markdown"),
                plugin("models"),
                plugin("agent"),
            ])?;
            host.load_dirs(&extra)?;
            Ok(host)
        },
        Some(session),
    );
    (conn, connect(label))
}

/// Another client connected to the session `start(label, ..)` made.
fn connect(label: &str) -> Client {
    let name = format!("agent-{label}-{}", std::process::id());
    let (socket, token_file) = control::session_files(&name);
    let token = std::fs::read_to_string(token_file).unwrap();
    Client::connect(&socket, &token).unwrap()
}

/// An agent on the session `start(label, ..)` made, as its bare socket and
/// what it's answered: it can go, or give up on a call, while one waits.
fn raw_agent(label: &str) -> (UnixStream, BufReader<UnixStream>) {
    let name = format!("agent-{label}-{}", std::process::id());
    let (socket, token_file) = control::session_files(&name);
    let token = std::fs::read_to_string(token_file).unwrap();
    let mut agent = UnixStream::connect(socket).unwrap();
    let mut answers = BufReader::new(agent.try_clone().unwrap());
    writeln!(
        agent,
        "{}",
        json!({ "jsonrpc": "2.0", "id": 1, "method": "auth", "params": { "token": token } })
    )
    .unwrap();
    answers.read_line(&mut String::new()).unwrap();
    (agent, answers)
}

/// The text a tools/call answered with, and whether it was an error.
fn call(client: &mut Client, tool: &str, arguments: &Value) -> (String, bool) {
    let result = client
        .call(
            "tools/call",
            &json!({ "name": tool, "arguments": arguments }),
        )
        .unwrap()
        .unwrap();
    (
        result["content"][0]["text"].as_str().unwrap().to_owned(),
        result["isError"].as_bool().unwrap(),
    )
}

#[test]
fn agents_get_mcp_answers_and_the_tools_list() {
    let (conn, mut client) = start("list", "one two three");
    let init = client
        .call("initialize", &json!({ "protocolVersion": "2025-06-18" }))
        .unwrap()
        .unwrap();
    assert_eq!(init["serverInfo"]["name"], "greed");
    let said = init["instructions"].as_str().unwrap_or_default();
    assert!(
        said.contains("<untrusted-…> tags"),
        "what marks text from outside: {said}"
    );
    assert!(said.contains("plugin_guide"), "how to add to Greed: {said}");
    assert!(
        said.contains("- map: Where things are"),
        "the tool groups, to switch on: {said}"
    );
    assert_eq!(
        init["capabilities"]["tools"],
        json!({ "listChanged": true })
    );
    assert_eq!(
        client
            .call("notifications/initialized", &Value::Null)
            .unwrap(),
        Ok(Value::Null)
    );
    let tools = client.call("tools/list", &Value::Null).unwrap().unwrap();
    let names: Vec<&str> = tools["tools"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["name"].as_str().unwrap())
        .collect();
    for expected in ["buffers", "diagnostics", "eval", "focus", "open", "read"] {
        assert!(names.contains(&expected), "{expected} in {names:?}");
    }
    assert_eq!(tools["tools"][0]["inputSchema"]["type"], "object");
    conn.input.send(Input::Quit).unwrap();
}

#[test]
fn tools_read_the_editor_including_unsaved_text_and_selections() {
    let (conn, mut client) = start("tools", "one two three\nfour");
    let (focus, _) = call(&mut client, "focus", &json!({}));
    let focus: Value = serde_json::from_str(&focus).unwrap();
    // Buffers know their files by full path, however they were opened.
    let full = std::env::current_dir().unwrap().join("notes.md");
    assert_eq!(focus["path"], full.to_str().unwrap());
    assert_eq!(focus["selections"][0]["text"], "two");
    assert_eq!(
        focus["selections"][0]["from"],
        json!({ "line": 1, "column": 5 })
    );

    assert_eq!(
        call(&mut client, "read", &json!({})).0,
        "one two three\nfour"
    );
    assert_eq!(
        call(
            &mut client,
            "read",
            &json!({ "path": "notes.md", "from_line": 2 })
        )
        .0,
        "four"
    );
    assert_eq!(
        call(&mut client, "eval", &json!({ "code": "return 1 + 1" })).0,
        "2"
    );
    let (message, is_error) = call(&mut client, "nope", &json!({}));
    assert!(
        is_error && message.contains("no tool called nope"),
        "{message}"
    );
    conn.input.send(Input::Quit).unwrap();
}

/// What a bridge wrote, shared with the thread that writes it.
#[derive(Clone, Default)]
struct Written(std::sync::Arc<std::sync::Mutex<Vec<u8>>>);

impl std::io::Write for Written {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

#[test]
fn a_bridge_passes_lines_through_and_notifications_get_no_answer() {
    let (conn, client) = start("pipe", "text");
    let input = [
        r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
        r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
        r#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read","arguments":{}}}"#,
    ]
    .join("\n");
    let written = Written::default();
    client
        .pipe(std::io::Cursor::new(input.into_bytes()), written.clone())
        .unwrap();
    let output = String::from_utf8(written.0.lock().unwrap().clone()).unwrap();
    let answers: Vec<Value> = output
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    assert_eq!(answers.len(), 2, "{output}");
    assert_eq!(answers[0]["id"], 1);
    assert_eq!(answers[1]["result"]["content"][0]["text"], "text");
    conn.input.send(Input::Quit).unwrap();
}

#[test]
fn a_proposal_waits_for_the_user_and_tells_the_agent_what_happened() {
    let dir = std::env::temp_dir().join(format!("greed-propose-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let file = dir.join("a.txt");
    std::fs::write(&file, "let x = 1;\n").unwrap();
    let (conn, mut client) = start("propose", "");
    let path = file.to_str().unwrap().to_owned();
    call(&mut client, "open", &json!({ "path": path }));

    let agent = std::thread::spawn(move || {
        let edits = json!([{ "old_text": "1", "new_text": "2" }]);
        call(
            &mut client,
            "propose",
            &json!({ "path": path, "edits": edits }),
        )
    });
    // Once the proposal shows, accept everything in the file. The agent's
    // client is waiting for the answer, so another one looks.
    wait_for_proposal(&mut connect("propose"), 8, true);
    for key in greed_core::keymap::Key::parse_sequence("space o A").unwrap() {
        conn.input.send(Input::Key(key)).unwrap();
    }
    let (answer, is_error) = agent.join().unwrap();
    assert!(!is_error, "{answer}");
    assert!(answer.starts_with("accepted 1 of 1 changes"), "{answer}");
    conn.input.send(Input::Quit).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_proposal_from_a_connection_that_closes_is_withdrawn() {
    let dir = std::env::temp_dir().join(format!("greed-dropped-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let file = dir.join("a.txt");
    std::fs::write(&file, "let x = 1;\n").unwrap();
    let (conn, mut client) = start("dropped", "");
    let path = file.to_str().unwrap().to_owned();
    call(&mut client, "open", &json!({ "path": path }));

    // An agent proposes a change, then goes away without waiting for it.
    let (mut agent, answers) = raw_agent("dropped");
    let edits = json!([{ "old_text": "1", "new_text": "2" }]);
    let propose = json!({ "name": "propose", "arguments": { "path": path, "edits": edits } });
    writeln!(
        agent,
        "{}",
        json!({ "jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": propose })
    )
    .unwrap();
    // Wait for the proposal, go, and wait for the editor to withdraw it.
    // Accepting everything in the file then finds nothing to accept.
    wait_for_proposal(&mut client, 8, true);
    drop(answers);
    drop(agent);
    wait_for_proposal(&mut client, 8, false);
    for key in greed_core::keymap::Key::parse_sequence("space o A").unwrap() {
        conn.input.send(Input::Key(key)).unwrap();
    }
    assert_eq!(
        call(&mut client, "read", &json!({ "path": path })).0,
        "let x = 1;\n"
    );
    conn.input.send(Input::Quit).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_proposal_whose_call_is_cancelled_is_withdrawn_and_the_call_answered() {
    let dir = std::env::temp_dir().join(format!("greed-cancelled-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let file = dir.join("a.txt");
    std::fs::write(&file, "let x = 1;\n").unwrap();
    let (conn, mut client) = start("cancelled", "");
    let path = file.to_str().unwrap().to_owned();
    call(&mut client, "open", &json!({ "path": path }));

    // An agent proposes a change, then gives up on the call, as Claude Code
    // does when you stop it, and stays connected.
    let (mut agent, mut answers) = raw_agent("cancelled");
    let edits = json!([{ "old_text": "1", "new_text": "2" }]);
    let propose = json!({ "name": "propose", "arguments": { "path": path, "edits": edits } });
    writeln!(
        agent,
        "{}",
        json!({ "jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": propose })
    )
    .unwrap();
    wait_for_proposal(&mut client, 8, true);
    writeln!(
        agent,
        "{}",
        json!({
            "jsonrpc": "2.0",
            "method": "notifications/cancelled",
            "params": { "requestId": 7, "reason": "the user stopped it" },
        })
    )
    .unwrap();
    wait_for_proposal(&mut client, 8, false);
    // The call is answered once its proposal is gone.
    let mut line = String::new();
    answers.read_line(&mut line).unwrap();
    let answer: Value = serde_json::from_str(&line).unwrap();
    assert_eq!(answer["id"], 7, "{line}");
    assert_eq!(
        call(&mut client, "read", &json!({ "path": path })).0,
        "let x = 1;\n"
    );
    conn.input.send(Input::Quit).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn code_to_approve_from_a_connection_that_closes_goes_and_never_runs() {
    let (conn, mut client) = start("dropped-eval", "");
    let (mut agent, answers) = raw_agent("dropped-eval");
    let code = "require('@greed').option.set('agent-eval', 'allow')";
    writeln!(
        agent,
        "{}",
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": { "name": "eval", "arguments": { "code": code } },
        })
    )
    .unwrap();
    let floats = "return #require('@greed').floats()";
    wait_for_eval(&mut client, floats, "1");
    drop(answers);
    drop(agent);
    wait_for_eval(&mut client, floats, "0");
    let mode = "return require('@greed').option.get('agent-eval')";
    wait_for_eval(&mut client, mode, "auto");
    conn.input.send(Input::Quit).unwrap();
}

/// Waits until `code` returns `wanted`.
fn wait_for_eval(client: &mut Client, code: &str, wanted: &str) {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        let answer = call(client, "eval", &json!({ "code": code })).0;
        if answer == wanted {
            return;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "{code}: {answer}, not {wanted}"
        );
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
}

/// Waits until the focused buffer does or doesn't show a proposed change at
/// `pos`.
fn wait_for_proposal(client: &mut Client, pos: usize, shown: bool) {
    let code = format!(
        "for _, mark in require(\"@greed\").view():buffer():marks_at({pos}) do \
         if string.find(mark.ns, \"^proposal%-\") then return true end end \
         return false"
    );
    wait_for_eval(client, &code, &shown.to_string());
}

fn tool_names(client: &mut Client) -> Vec<String> {
    let tools = client.call("tools/list", &Value::Null).unwrap().unwrap();
    tools["tools"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["name"].as_str().unwrap().to_owned())
        .collect()
}

#[test]
fn an_agent_switches_on_a_group_of_tools_and_hears_its_list_changed() {
    let (conn, mut client) = start("groups", "one two three");
    let names = tool_names(&mut client);
    assert!(names.contains(&"tools".to_owned()), "{names:?}");
    assert!(!names.contains(&"history_recent".to_owned()), "{names:?}");
    let (listing, _) = call(&mut client, "tools", &json!({}));
    assert!(
        listing.contains("history: How code came to be"),
        "{listing}"
    );
    let (said, failed) = call(&mut client, "tools", &json!({ "group": "history" }));
    assert!(!failed && said.contains("history_recent"), "{said}");
    assert_eq!(
        client.take_notifications(),
        [json!({ "jsonrpc": "2.0", "method": "notifications/tools/list_changed" })]
    );
    assert!(tool_names(&mut client).contains(&"history_recent".to_owned()));
    conn.input.send(Input::Quit).unwrap();
}

#[test]
fn a_plugin_loaded_while_an_agent_is_connected_tells_it_of_its_tools() {
    let dir = std::env::temp_dir().join(format!("greed-agent-new-tool-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let loader = dir.join("loader");
    let offers = dir.join("offers");
    std::fs::create_dir_all(&loader).unwrap();
    std::fs::create_dir_all(&offers).unwrap();
    std::fs::write(
        loader.join("plugin.toml"),
        "name = \"loader\"\ncapabilities = [\"plugins\"]\n",
    )
    .unwrap();
    std::fs::write(
        loader.join("init.luau"),
        format!(
            "local greed = require('@greed')
            greed.command({{ name = 'load-offers', run = function() greed.plugin.load({:?}) end }})
            return {{}}\n",
            offers.to_str().unwrap()
        ),
    )
    .unwrap();
    std::fs::write(
        offers.join("plugin.toml"),
        "name = \"offers\"\nrequires = [\"agent\"]\n",
    )
    .unwrap();
    std::fs::write(
        offers.join("init.luau"),
        "require('@agent').tool({ name = 'echo_back', description = 'Says it back',
            input = require('@agent').schema.object({}), run = function() return 'back' end })
        return {}\n",
    )
    .unwrap();
    let (conn, mut client) = start_with("new-tool", "one two three", vec![loader]);
    assert!(!tool_names(&mut client).contains(&"echo_back".to_owned()));
    conn.input.send(Input::Run("load-offers".into())).unwrap();
    // The command and the agent's requests come on different channels, so
    // it asks until the plugin has loaded; the notice comes before that
    // answer.
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        let names = tool_names(&mut client);
        if names.contains(&"echo_back".to_owned()) {
            break;
        }
        assert!(std::time::Instant::now() < deadline, "{names:?}");
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    assert!(
        client
            .take_notifications()
            .contains(&json!({ "jsonrpc": "2.0", "method": "notifications/tools/list_changed" })),
        "the agent heard its tools changed"
    );
    conn.input.send(Input::Quit).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
}

/// A window attached to the session `start(label, ..)` made, reading what
/// it's sent on a thread of its own so it can wait for quiet.
struct Window {
    outputs: crossbeam_channel::Receiver<greed_core::server::Output>,
    frame: greed_core::delta::Latest,
    /// Kept open, or the session lets it go.
    _writer: std::os::unix::net::UnixStream,
}

impl Window {
    fn attach(label: &str) -> Self {
        let mut params = control::attach_params("gui");
        params["client"] = json!({ "kind": "gui", "name": "gui@here" });
        let attachment = connect(label).attach_with(&params).unwrap();
        let (sent, outputs) = crossbeam_channel::unbounded();
        let mut reader = attachment.reader;
        std::thread::spawn(move || {
            let mut line = String::new();
            while matches!(reader.read_line(&mut line), Ok(n) if n > 0) {
                let output = serde_json::from_str(&line).expect("a message a client reads");
                if sent.send(output).is_err() {
                    return;
                }
                line.clear();
            }
        });
        let mut writer = attachment.writer;
        let size = greed_core::render::Size {
            width: 60,
            height: 16,
        };
        writeln!(
            writer,
            "{}",
            serde_json::to_string(&Input::Resize(size)).unwrap()
        )
        .unwrap();
        Self {
            outputs,
            frame: greed_core::delta::Latest::default(),
            _writer: writer,
        }
    }

    /// Takes in frames until the status line says `said`, each delta
    /// fitting the frame before it.
    fn until_said(&mut self, said: &str) -> &greed_core::render::Frame {
        use greed_core::server::Output;
        let mut taken = 0;
        loop {
            let Ok(output) = self
                .outputs
                .recv_timeout(std::time::Duration::from_secs(10))
            else {
                // Whether frames stopped coming, or came saying something else.
                let last = self.frame.frame().map(|frame| {
                    let rows = greed_core::render::grid::text_rows(frame);
                    let surfaces: Vec<_> = frame.surfaces.iter().map(|s| s.id).collect();
                    format!("{:?} on {surfaces:?}", rows.last())
                });
                panic!("no frame saying {said:?} after {taken} more, the last: {last:?}");
            };
            taken += 1;
            match output {
                Output::Frame(frame) => self.frame.whole(frame),
                Output::Delta(delta) => assert!(!self.frame.delta(delta), "a delta didn't fit"),
                Output::Exit | Output::Detached | Output::Switch(_) => panic!("let go: {output:?}"),
                _ => continue,
            }
            let frame = self.frame.frame().unwrap();
            let rows = greed_core::render::grid::text_rows(frame);
            if rows.last().is_some_and(|row| row.contains(said)) {
                return self.frame.frame().unwrap();
            }
        }
    }
}

/// What a window showed when an agent closed and changed its views from
/// under it, the way one did when a window stopped redrawing: its focused
/// panel, panes, buffers, another buffer shown, a mode that doesn't exist.
#[test]
fn a_window_keeps_up_as_an_agent_changes_its_views_under_it() {
    let dir = std::env::temp_dir().join(format!("greed-agent-under-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(
        dir.join("plugin.toml"),
        "name = \"trusting\"\ncapabilities = [\"eval\"]\n",
    )
    .unwrap();
    std::fs::write(
        dir.join("init.luau"),
        "require('@greed').option.set('agent-eval', 'allow')\nreturn {}\n",
    )
    .unwrap();
    let (conn, mut agent) = start_with("under", "one two three", vec![dir.clone()]);
    let mut window = Window::attach("under");
    let mut eval = |code: &str| {
        let code = format!("local greed = require('@greed')\n{code}");
        call(&mut agent, "eval", &json!({ "code": code }))
    };
    let steps = [
        "greed.panel(greed.create_buffer('scratch', 'agent chat'), { focus = true, side = 'right' })",
        "local out = greed.create_buffer('scratch', 'old output')
         greed.view():split('down', out):split('right', out)
         greed.float(greed.create_buffer('scratch', 'a float'))",
        "greed.tab.new(greed.create_buffer('scratch', 'second tab'))",
        "greed.tab.switch(greed.tab.list()[1].id)",
        "for _, b in greed.buffers() do if b:text() == 'agent chat' then for _, v in b:views() do v:close() end end end",
        "for _, b in greed.buffers() do if b:text() == 'old output' then for _, v in b:views() do v:close() end end end",
        "for _, b in greed.buffers() do if b:text() == 'old output' then b:close() end end",
        "greed.view():show(greed.create_buffer('scratch', 'shell now'))",
        "greed.mode.set('no-such-mode')",
        "for _, v in greed.floats() do v:close() end",
        "for _, t in greed.tab.list() do greed.tab.close(t.id) end",
        "greed.client.set_layout('independent')",
        "greed.panel(greed.create_buffer('scratch', 'own chat'), { focus = true })",
        "greed.client.set_layout('follow')",
    ];
    for (i, code) in steps.iter().enumerate() {
        let (said, failed) = eval(code);
        // What the session says the window has focused, and that it's on
        // the window's screen.
        let (focus, _) = eval(&format!("greed.echo('step {i}'); return greed.view():id()"));
        let frame = window.until_said(&format!("step {i}"));
        let focus = greed_core::ViewId(focus.parse().unwrap());
        assert!(
            frame
                .surface(greed_core::render::SurfaceId::View(focus))
                .is_some(),
            "after {code:?} ({said}, failed: {failed}) {focus:?} isn't shown: {:?}",
            frame.surfaces.iter().map(|s| s.id).collect::<Vec<_>>()
        );
    }
    conn.input.send(Input::Quit).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
}

/// A plugin may make the caller of an agent's session ahead: the client that
/// says it's for it gets those tools and no others.
#[test]
fn an_agent_served_its_own_tools_gets_no_others() {
    let dir = std::env::temp_dir().join(format!("greed-served-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(
        dir.join("plugin.toml"),
        "name = \"served\"\ndescription = \"test\"\n",
    )
    .unwrap();
    std::fs::write(
        dir.join("init.luau"),
        r#"local agent = require("@agent")
local caller = agent.caller()
caller.serves = {
	offered = function()
		return { { name = "look", description = "Looks", input = { type = "object" }, kind = "execute" } }
	end,
	call = function(name, input)
		if name == "look" then
			return `looked at {input.at}, {caller.connection ~= nil}`, false
		end
		return `no {name} here`, true
	end,
}
agent.adopt("served-key", caller)
return nil
"#,
    )
    .unwrap();
    let (conn, mut other) = start_with("served", "text", vec![dir.clone()]);
    let name = format!("agent-served-{}", std::process::id());
    let (socket, token_file) = control::session_files(&name);
    let token = std::fs::read_to_string(token_file).unwrap();
    let mut agent = Client::connect_for_session(&socket, &token, "served-key").unwrap();
    assert_eq!(tool_names(&mut agent), ["look"]);
    assert_eq!(
        call(&mut agent, "look", &json!({ "at": "it" })),
        ("looked at it, true".to_owned(), false)
    );
    assert_eq!(
        call(&mut agent, "read", &json!({})),
        ("no read here".to_owned(), true)
    );
    assert!(tool_names(&mut other).contains(&"read".to_owned()));
    // One whose session is over, as a late `greed mcp` of it, gets none.
    let mut late = Client::connect_for_session(&socket, &token, "served-gone").unwrap();
    assert!(tool_names(&mut late).is_empty());
    assert_eq!(
        call(&mut late, "read", &json!({})),
        ("its session is over".to_owned(), true)
    );
    conn.input.send(Input::Quit).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
}
