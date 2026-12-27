//! `greed ctl`, `greed ls` and `greed mcp` against real sessions.

mod common;

use std::io::Write;
use std::process::{Child, Command, Stdio};

use common::{GREED, World, running};
use greed_core::control;

/// A headless session for `project`, started like `greed serve` does it.
fn serve(world: &World, project: &std::path::Path) -> Child {
    let mut command = Command::new(GREED);
    command
        .arg("serve")
        .arg(project)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    world.env(&mut command);
    command.spawn().unwrap()
}

fn text(out: &std::process::Output) -> (String, String) {
    (
        String::from_utf8_lossy(&out.stdout).into_owned(),
        String::from_utf8_lossy(&out.stderr).into_owned(),
    )
}

#[test]
fn ctl_says_when_no_editor_is_running() {
    let Some(world) = World::new("ctl-none") else {
        return;
    };
    let out = world.greed(&["ctl", "tools"]);
    assert!(!out.status.success());
    assert!(
        text(&out).1.contains("no editor is running"),
        "{:?}",
        text(&out)
    );
    // Help needs no editor.
    for help in ["--help", "help", "-h"] {
        let out = world.greed(&["ctl", help]);
        assert!(out.status.success(), "{help}: {:?}", text(&out));
        assert!(
            text(&out).0.contains("usage: greed ctl"),
            "{help}: {:?}",
            text(&out)
        );
    }
}

#[test]
fn ctl_runs_tools_with_arguments_as_pairs_or_json() {
    let Some(world) = World::new("ctl-tools") else {
        return;
    };
    let project = world.project("tools", &[("a.txt", "one\ntwo\nthree\n")]);
    let mut server = serve(&world, &project.join("a.txt"));
    world.wait_for("the session", running);

    let (tools, _) = text(&world.greed(&["ctl", "tools"]));
    for name in ["focus", "read", "propose", "eval"] {
        assert!(
            tools.lines().any(|l| l.starts_with(name)),
            "{name} in {tools}"
        );
    }
    let (lines, _) = text(&world.greed(&["ctl", "read", "path=a.txt", "from_line=2", "to_line=2"]));
    assert_eq!(lines.trim(), "two", "pairs, with numbers parsed as JSON");
    let (lines, _) = text(&world.greed(&["ctl", "read", r#"{"path": "a.txt", "from_line": 3}"#]));
    assert_eq!(lines.trim(), "three", "one JSON object");
    let (focus, _) = text(&world.greed(&["ctl", "focus"]));
    assert!(
        focus.contains("\"path\""),
        "JSON results are pretty-printed: {focus}"
    );
    let (status, _) = text(&world.greed(&["ctl", "status"]));
    let status: serde_json::Value = serde_json::from_str(&status).unwrap();
    assert_eq!(status["schema"], 1, "{status}");
    assert_eq!(status["session"], "tools", "{status}");
    assert!(
        status["attention"].is_array() && status["agents"].is_array(),
        "{status}"
    );

    let failed = world.greed(&["ctl", "nope"]);
    assert!(!failed.status.success());
    assert!(
        text(&failed).1.contains("no tool called nope"),
        "{:?}",
        text(&failed)
    );
    let bad = world.greed(&["ctl", "read", "no-equals-sign"]);
    assert!(
        text(&bad).1.contains("expected KEY=VALUE"),
        "{:?}",
        text(&bad)
    );
    // A tool's help, and arguments it doesn't take.
    let (help, _) = text(&world.greed(&["ctl", "shell_run", "--help"]));
    assert!(
        help.contains("Run a command line")
            && help.contains("command")
            && help.contains("required"),
        "{help}"
    );
    let wrong = world.greed(&["ctl", "shell_run", "cmd=ls"]);
    assert!(!wrong.status.success());
    assert!(
        text(&wrong)
            .1
            .contains("shell_run has no argument cmd; it takes background, command (required)"),
        "{:?}",
        text(&wrong)
    );
    let missing = world.greed(&["ctl", "shell_run"]);
    assert!(
        text(&missing).1.contains("shell_run needs command"),
        "{:?}",
        text(&missing)
    );

    // Run by an agent, greed ctl's calls are the agent's: with agents' eval
    // off, its eval is refused, while yours still runs.
    world.eval("tools", "require('@greed').option.set('agent-eval', 'off')");
    let mut by_agent = Command::new(GREED);
    by_agent.args(["ctl", "eval", "code=return 1 + 1"]);
    world.env(&mut by_agent);
    let refused = by_agent.env("CLAUDECODE", "1").output().unwrap();
    assert!(!refused.status.success());
    assert!(
        text(&refused).1.contains("eval is turned off"),
        "{:?}",
        text(&refused)
    );
    assert_eq!(world.eval("tools", "return 1 + 1"), "2");

    world.eval("tools", "require('@greed').quit()");
    let _ = server.wait();
}

#[test]
fn an_agents_hooks_in_a_terminal_reach_the_status() {
    let Some(world) = World::new("ctl-hooks") else {
        return;
    };
    let project = world.project("hooks", &[("a.txt", "one\n")]);
    let mut server = serve(&world, &project.join("a.txt"));
    world.wait_for("the session", running);
    // An agent's hook in a terminal says it waits for you, as Claude Code's
    // would: the hook's input goes along as JSON, to the greed and the
    // terminal the terminal's programs are told of.
    let told = project.join("told");
    let terminal = world.eval(
        "hooks",
        &format!(
            "return require('@terminal').open({{ 'sh', '-c', 'echo \"$GREED_TERMINAL_ID $GREED_BIN\" > {}; sleep 30' }}).buffer:id()",
            told.display()
        ),
    );
    world.wait_for("the terminal to say", |_| told.exists());
    let greed = std::fs::canonicalize(GREED).unwrap();
    assert_eq!(
        std::fs::read_to_string(&told).unwrap().trim(),
        format!("{terminal} {}", greed.display())
    );
    // Watching the status: the whole of it at once, then again as it changes.
    let mut watch = Command::new(GREED);
    watch
        .args(["ctl", "watch", "hooks"])
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    world.env(&mut watch);
    let mut watch = watch.spawn().unwrap();
    let (lines, watched) = std::sync::mpsc::channel::<String>();
    let watch_out = std::io::BufReader::new(watch.stdout.take().unwrap());
    std::thread::spawn(move || {
        use std::io::BufRead;
        for line in watch_out.lines().map_while(Result::ok) {
            if lines.send(line).is_err() {
                return;
            }
        }
    });
    let first = watched
        .recv_timeout(std::time::Duration::from_secs(10))
        .unwrap();
    assert!(first.contains("\"schema\":1"), "{first}");
    let mut hook = Command::new(GREED);
    hook.args([
        "ctl",
        "agent_hook",
        &format!("terminal={terminal}"),
        "hook=@-",
    ])
    .stdin(Stdio::piped())
    .stdout(Stdio::piped())
    .stderr(Stdio::piped());
    world.env(&mut hook);
    let mut hook = hook.spawn().unwrap();
    hook.stdin
        .take()
        .unwrap()
        .write_all(br#"{"hook_event_name": "PermissionRequest", "tool_name": "Bash"}"#)
        .unwrap();
    let said = hook.wait_with_output().unwrap();
    assert_eq!(text(&said).0.trim(), "waiting", "{:?}", text(&said));
    let changed = loop {
        let line = watched
            .recv_timeout(std::time::Duration::from_secs(10))
            .unwrap();
        if line.contains("\"waiting\"") {
            break line;
        }
    };
    assert!(
        changed.contains(&format!("terminal:{terminal}")),
        "{changed}"
    );
    let _ = watch.kill();
    let _ = watch.wait();
    let (status, _) = text(&world.greed(&["ctl", "status"]));
    let status: serde_json::Value = serde_json::from_str(&status).unwrap();
    let id = format!("terminal:{terminal}");
    assert!(
        status["agents"]
            .as_array()
            .unwrap()
            .iter()
            .any(|a| a["id"] == id.as_str() && a["status"] == "waiting"),
        "{status}"
    );
    assert!(
        status["attention"]
            .as_array()
            .unwrap()
            .iter()
            .any(|n| n["id"] == id.as_str() && n["reason"] == "claude waits for your answer"),
        "{status}"
    );
    // `greed ls` asks each session how its agents are doing.
    let (listed, _) = text(&world.greed(&["ls"]));
    assert!(listed.contains("◆ 1 waiting for you"), "{listed}");

    world.eval("hooks", "require('@greed').quit()");
    let _ = server.wait();
}

#[test]
fn several_sessions_need_a_name_and_ls_lists_them_with_their_projects() {
    let Some(world) = World::new("ctl-several") else {
        return;
    };
    let first = world.project("first", &[]);
    let second = world.project("second", &[]);
    let mut servers = [serve(&world, &first), serve(&world, &second)];
    world.wait_for("both sessions", |w| w.sessions().lines().count() == 2);

    let listed = world.sessions();
    assert!(listed.contains(first.to_str().unwrap()) && listed.contains(second.to_str().unwrap()));
    let out = world.greed(&["ctl", "focus"]);
    assert!(
        text(&out).1.contains("several editors are running"),
        "{:?}",
        text(&out)
    );
    // In a project's folder, or one inside it, its session is the one meant.
    let current = "code=return require('@greed').session.current()";
    let inside = second.join("src");
    std::fs::create_dir_all(&inside).unwrap();
    for dir in [&second, &inside] {
        let (said, err) = text(&world.greed_in(dir, &["ctl", "eval", current]));
        assert_eq!(said.trim(), "second", "{err}");
    }
    let (said, _) = text(&world.greed_in(&first, &["ctl", "eval", current]));
    assert_eq!(said.trim(), "first");
    assert_eq!(
        world.eval("second", "return require('@greed').session.current()"),
        "second"
    );

    for name in ["first", "second"] {
        world.eval(name, "require('@greed').quit()");
    }
    for server in &mut servers {
        let _ = server.wait();
    }
}

#[test]
fn greed_mcp_speaks_mcp_on_stdio() {
    let Some(world) = World::new("mcp") else {
        return;
    };
    let project = world.project("mcp", &[("a.txt", "hello mcp")]);
    let mut server = serve(&world, &project.join("a.txt"));
    world.wait_for("the session", running);

    let mut command = Command::new(GREED);
    command
        .arg("mcp")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    world.env(&mut command);
    let mut mcp = command.spawn().unwrap();
    let mut input = mcp.stdin.take().unwrap();
    writeln!(
        input,
        r#"{{"jsonrpc":"2.0","id":1,"method":"initialize","params":{{"protocolVersion":"2025-06-18"}}}}"#
    )
    .unwrap();
    writeln!(
        input,
        r#"{{"jsonrpc":"2.0","method":"notifications/initialized"}}"#
    )
    .unwrap();
    writeln!(
        input,
        r#"{{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{{"name":"read","arguments":{{}}}}}}"#
    )
    .unwrap();
    drop(input);
    let out = mcp.wait_with_output().unwrap();
    let answers: Vec<serde_json::Value> = String::from_utf8(out.stdout)
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    assert_eq!(
        answers.len(),
        2,
        "the notification gets no answer: {answers:?}"
    );
    assert_eq!(answers[0]["result"]["serverInfo"]["name"], "greed");
    assert_eq!(answers[1]["result"]["content"][0]["text"], "hello mcp");

    world.eval("mcp", "require('@greed').quit()");
    let _ = server.wait();
}

#[test]
fn greed_mcp_asks_a_client_that_can_ask_its_user_through_it() {
    use std::io::BufRead;
    let Some(world) = World::new("mcp-elicit") else {
        return;
    };
    let project = world.project("mcp-elicit", &[("a.txt", "hello")]);
    let mut server = serve(&world, &project.join("a.txt"));
    world.wait_for("the session", running);
    // Greed asks you first, once, whether a client may ask you itself (the
    // agent plugin's tests cover that); "always" lets this one.
    world.eval(
        "mcp-elicit",
        "require('@greed').option.set('agent-client-asks', 'always')",
    );

    let mut command = Command::new(GREED);
    command
        .arg("mcp")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    world.env(&mut command);
    let mut mcp = command.spawn().unwrap();
    let mut input = mcp.stdin.take().unwrap();
    let mut output = std::io::BufReader::new(mcp.stdout.take().unwrap());
    let mut next = || {
        let mut line = String::new();
        output.read_line(&mut line).unwrap();
        serde_json::from_str::<serde_json::Value>(&line).unwrap()
    };
    writeln!(
        input,
        r#"{{"jsonrpc":"2.0","id":1,"method":"initialize","params":{{"protocolVersion":"2025-06-18","capabilities":{{"elicitation":{{}}}}}}}}"#
    )
    .unwrap();
    assert_eq!(next()["id"], 1);
    // Setting an option agents may not set by themselves asks, here.
    let call = |input: &mut std::process::ChildStdin, id: u32| {
        writeln!(
            input,
            r#"{{"jsonrpc":"2.0","id":{id},"method":"tools/call","params":{{"name":"run_command","arguments":{{"name":"set","args":["chat-agents-send=nowhere"]}}}}}}"#
        )
        .unwrap();
    };
    for (id, action, refused) in [(2, "decline", true), (3, "accept", false)] {
        call(&mut input, id);
        let asked = next();
        assert_eq!(asked["method"], "elicitation/create", "{asked}");
        let message = asked["params"]["message"].as_str().unwrap();
        assert!(message.contains("chat-agents-send"), "{message}");
        writeln!(
            input,
            r#"{{"jsonrpc":"2.0","id":{},"result":{{"action":"{action}"}}}}"#,
            asked["id"]
        )
        .unwrap();
        let answer = next();
        assert_eq!(answer["id"], id);
        assert_eq!(
            answer["result"]["isError"].as_bool().unwrap_or(false),
            refused,
            "{action}: {answer}"
        );
    }
    drop(input);
    let _ = mcp.wait();

    world.eval("mcp-elicit", "require('@greed').quit()");
    let _ = server.wait();
}

#[test]
fn edit_opens_files_and_waits_until_they_are_done_with() {
    let Some(world) = World::new("ctl-edit") else {
        return;
    };
    let project = world.project("edit", &[("a.txt", "a\n"), ("msg", "msg\n")]);
    let mut server = serve(&world, &project.join("a.txt"));
    world.wait_for("the session", running);
    let shown = "require('@greed').view():buffer():path() or ''";

    let opened = world.greed(&["edit", project.join("a.txt").to_str().unwrap()]);
    assert!(opened.status.success(), "{:?}", text(&opened));

    let msg = project.join("msg");
    let wait = |world: &World| {
        let mut command = Command::new(GREED);
        command
            .args(["edit", "--wait", msg.to_str().unwrap()])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped());
        world.env(&mut command);
        command.spawn().unwrap()
    };
    let msg_shown = |w: &World| w.eval("edit", shown).ends_with("/msg");
    // :q in it lets `greed edit` go, succeeding.
    let mut editing = wait(&world);
    world.wait_for("msg to show", msg_shown);
    assert!(editing.try_wait().unwrap().is_none(), "it waits");
    world.eval("edit", "require('@greed').run('quit')");
    assert!(editing.wait().unwrap().success());
    // :cq fails it.
    let editing = wait(&world);
    world.wait_for("msg to show again", msg_shown);
    world.eval("edit", "require('@greed').run('quit-abort')");
    let out = editing.wait_with_output().unwrap();
    assert!(!out.status.success());
    assert!(
        String::from_utf8_lossy(&out.stderr).contains(":cq"),
        "{out:?}"
    );

    world.eval("edit", "require('@greed').quit()");
    let _ = server.wait();
}

#[test]
fn the_hub_follows_the_other_sessions_and_the_rest_follow_the_hub() {
    let Some(world) = World::new("ctl-hub") else {
        return;
    };
    let mut servers: Vec<Child> = ["alpha", "beta", "gamma"]
        .iter()
        .map(|name| serve(&world, &world.project(name, &[("a.txt", "one\n")])))
        .collect();
    world.wait_for("three sessions", |w| w.sessions().lines().count() == 3);
    // An agent waits in beta.
    let terminal = world.eval(
        "beta",
        "return require('@terminal').open({ 'sh', '-c', 'sleep 60' }).buffer:id()",
    );
    world.eval(
        "beta",
        &format!(
            "require('@terminal').agent_report(require('@greed').buffer({terminal}), \
             {{ source = 'hook', trusted = true, name = 'claude', state = 'waiting' }})"
        ),
    );
    // alpha, first by name, is the hub and sees it; gamma sees it through
    // the hub.
    let sees = |w: &World, name: &str| {
        w.eval(
            name,
            "local found = require('@hub').elsewhere() \
             for _, f in found do if f.session == 'beta' and f.agent.status == 'waiting' then return 'yes' end end \
             return 'no'",
        ) == "yes"
    };
    world.wait_for("the hub to see beta's agent", |w| sees(w, "alpha"));
    world.wait_for("gamma to see it through the hub", |w| sees(w, "gamma"));
    for name in ["alpha", "beta", "gamma"] {
        world.eval(name, "require('@greed').quit()");
    }
    for server in &mut servers {
        let _ = server.wait();
    }
}

/// A window called `client` ("gui@testbox") attached to the session `name`
/// in the sessions folder `run`.
fn attach_window(run: &std::path::Path, name: &str, client: &str) -> control::Attachment {
    use greed_core::server::Input;
    let dir = run.join("greed");
    let token = std::fs::read_to_string(dir.join(format!("{name}.token"))).unwrap();
    let mut params = control::handshake();
    params["client"] = serde_json::json!({ "kind": "gui", "name": client });
    let mut attached = control::Client::connect(&dir.join(format!("{name}.sock")), token.trim())
        .unwrap()
        .attach_with(&params)
        .unwrap();
    let resize = Input::Resize(greed_core::render::Size {
        width: 80,
        height: 20,
    });
    writeln!(
        attached.writer,
        "{}",
        serde_json::to_string(&resize).unwrap()
    )
    .unwrap();
    attached
}

/// The next notification `attached` gets, within 30 seconds.
fn next_notice(attached: &mut control::Attachment) -> greed_core::Notice {
    use greed_core::server::Output;
    use std::io::BufRead;
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
    loop {
        assert!(std::time::Instant::now() < deadline, "no notification came");
        let mut line = String::new();
        attached.reader.read_line(&mut line).unwrap();
        if let Ok(Output::Notify(notice)) = serde_json::from_str::<Output>(&line) {
            return notice;
        }
    }
}

/// Fails if `attached` gets a notification in the next four seconds.
fn no_notice(attached: &mut control::Attachment) {
    use greed_core::server::Output;
    use std::io::BufRead;
    let quiet = std::time::Instant::now() + std::time::Duration::from_secs(4);
    attached
        .reader
        .get_ref()
        .set_read_timeout(Some(std::time::Duration::from_millis(500)))
        .unwrap();
    // A line cut off by the timeout is read on into the same buffer.
    let mut line = String::new();
    while std::time::Instant::now() < quiet {
        if attached.reader.read_line(&mut line).is_ok() {
            assert!(
                !matches!(serde_json::from_str::<Output>(&line), Ok(Output::Notify(_))),
                "told twice: {line}"
            );
            line.clear();
        }
    }
    attached.reader.get_ref().set_read_timeout(None).unwrap();
}

/// Starts an agent waiting in a terminal of the session `name`, as its
/// hooks say it, through `eval` (the world's, or another machine's).
fn agent_waits(eval: impl Fn(&str) -> String) {
    let terminal = eval("return require('@terminal').open({ 'sh', '-c', 'sleep 60' }).buffer:id()");
    eval(&format!(
        "require('@terminal').agent_report(require('@greed').buffer({terminal}), \
         {{ source = 'hook', trusted = true, name = 'claude', state = 'waiting' }})"
    ));
}

#[test]
fn an_agent_waiting_in_one_session_is_told_to_your_client_in_another() {
    let Some(world) = World::new("ctl-told") else {
        return;
    };
    let mut servers: Vec<Child> = ["alpha", "beta", "gamma"]
        .iter()
        .map(|name| serve(&world, &world.project(name, &[("a.txt", "one\n")])))
        .collect();
    world.wait_for("three sessions", |w| w.sessions().lines().count() == 3);
    let mut attached = attach_window(&world.root.join("run"), "gamma", "gui@testbox");
    // Wait until the hub knows of the client before the agent waits.
    world.wait_for("the hub to see the client", |w| {
        w.eval(
            "alpha",
            "local s = require('@hub').machine().gamma return tostring(s and s.clients and s.clients[1])",
        ) == "gui@testbox"
    });
    agent_waits(|code| world.eval("beta", code));
    // The window in gamma hears that an agent waits in beta.
    let notice = next_notice(&mut attached);
    assert!(notice.title.contains("waits for you"), "{notice:?}");
    assert!(notice.body.contains("beta"), "{notice:?}");
    for name in ["alpha", "beta", "gamma"] {
        world.eval(name, "require('@greed').quit()");
    }
    for server in &mut servers {
        let _ = server.wait();
    }
}

fn answer_a_question_there(machines: &common::TwoMachines) {
    let root = &machines.world.root;
    let (got, said) = (
        root.join("answers").display().to_string(),
        root.join("answered").display().to_string(),
    );
    // An agent in beta, there, asks on a page and waits.
    machines.eval(
        "beta",
        true,
        &format!(
            "local greed = require('@greed') greed.spawn(function() \
             for _, tool in require('@agent').tools() do if tool.name == 'ask' then \
             local r = tool.run({{ questions = {{ {{ id = 'name', question = 'Called?', choices = {{ 'rope' }} }} }} }}, require('@agent').caller()) \
             greed.fs.write({got:?}, greed.json.encode(r)) end end end)"
        ),
    );
    // From alpha, here, once its hub hears of it, answered as you.
    machines.eval(
        "alpha",
        false,
        &format!(
            "local greed = require('@greed') local hub = require('@hub') \
             greed.spawn(function() \
             for _ = 1, 200 do \
             for _, f in hub.sessions() do \
             local asking = f.status and f.status.asking \
             if f.session == 'beta' and f.machine and asking and asking[1] then \
             greed.fs.write({said:?}, tostring(hub.answer(f, asking[1], {{ name = 'rope' }}))) return end end \
             greed.sleep(100) end \
             greed.fs.write({said:?}, 'never heard') end)"
        ),
    );
    common::wait_until("the answer sent there", || {
        std::path::Path::new(&said).exists()
    });
    assert_eq!(std::fs::read_to_string(&said).unwrap(), "nil");
    common::wait_until("the agent there to have it", || {
        std::path::Path::new(&got).exists()
    });
    let answers = std::fs::read_to_string(&got).unwrap();
    assert!(answers.contains("\"name\":\"rope\""), "{answers}");
}

/// From alpha, here, closes the terminal of an agent in beta, on the other
/// machine, where it runs: over ssh, as you, without asking there where
/// nobody looks.
fn close_an_agent_there(machines: &common::TwoMachines) {
    let terminals = || {
        machines.eval(
            "beta",
            true,
            "return #require('@core').objects.list('terminal')",
        )
    };
    assert_eq!(terminals(), "2", "two agents' terminals there");
    // It waits for greed ctl, so it runs on its own and says how it went.
    let said = machines.world.root.join("acted").display().to_string();
    machines.eval(
        "alpha",
        false,
        &format!(
            "local greed = require('@greed') local hub = require('@hub') \
             greed.spawn(function() \
             for _, f in hub.elsewhere() do \
             if f.session == 'beta' and f.machine then \
             greed.fs.write({said:?}, tostring(hub.act(f, 'close'))) return end end \
             greed.fs.write({said:?}, 'none') end)"
        ),
    );
    common::wait_until("the action there", || std::path::Path::new(&said).exists());
    let acted = std::fs::read_to_string(&said).unwrap();
    assert_eq!(acted, "nil", "acted: {acted}");
    assert_eq!(terminals(), "1", "one closed");
}

/// Calls the session at `place` from the one `eval` runs in, with something
/// longer than an argument can be, as a photo is: it gets there whole, so
/// the answer names the agent there isn't.
fn long_params_arrive(world: &World, place: &str, eval: impl Fn(&str) -> String) {
    let answer = world.root.join("long").display().to_string();
    eval(&format!(
        "local greed = require('@greed') \
         greed.spawn(function() local _, why = require('@hub').call({{ {place} }}, 'agent/stop', {{ id = string.rep('x', 300000) }}) \
         greed.fs.write({answer:?}, tostring(why)) end)"
    ));
    common::wait_until("beta to answer", || {
        std::fs::read_to_string(&answer).is_ok_and(|said| said.contains(&"x".repeat(300_000)))
    });
}

#[test]
fn hubs_on_two_machines_follow_each_other_and_tell_you_once() {
    let Some(world) = World::new("ctl-hosts") else {
        return;
    };
    let machines = common::TwoMachines::new(&world);
    let eval = |name: &str, there: bool, code: &str| machines.eval(name, there, code);
    // Each machine reached the other with greed ssh lately, which noted it.
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    for (data, other) in [("data/greed", "there"), ("there/data/greed", "here")] {
        let dir = world.root.join(data);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("ssh-hosts"), format!("{{\"{other}\": {now}}}")).unwrap();
    }
    let mut servers = [machines.serve("alpha", false), machines.serve("beta", true)];
    for (name, there) in [("alpha", false), ("beta", true)] {
        common::wait_until(name, || eval(name, there, "return 'up'") == "up");
    }
    let mut attached = attach_window(&world.root.join("run"), "alpha", "gui@desk");
    // Each hub sees the other machine, and not itself through it.
    let seen = |name: &str, there: bool| {
        eval(
            name,
            there,
            "local n = 0 for _, m in require('@hub').machines() do n += 1 end \
             local me = require('@agent').host().id \
             return `{n} {require('@hub').machines()[me] == nil}`",
        )
    };
    common::wait_until("alpha to follow there", || seen("alpha", false) == "1 true");
    common::wait_until("beta to follow here", || seen("beta", true) == "1 true");
    long_params_arrive(&world, "session = 'beta', via = 'there'", |code| {
        eval("alpha", false, code)
    });
    agent_waits(|code| eval("beta", true, code));
    // alpha has the agent on the other machine, and tells the window here.
    common::wait_until("alpha to see the agent there", || {
        eval(
            "alpha",
            false,
            "for _, f in require('@hub').elsewhere() do \
             if f.session == 'beta' and f.machine and f.agent.status == 'waiting' then return 'yes' end end \
             return 'no'",
        ) == "yes"
    });
    // space space lists it, and the session it's in, by the machine's name.
    let places = eval(
        "alpha",
        false,
        "local out = {} for _, p in require('@hub').places() do \
         table.insert(out, `{p.kind}: {p.label} [{table.concat(p.tags or {}, ' ')}]`) end \
         return table.concat(out, '\\n')",
    );
    assert!(
        places.contains("agent: claude waiting in beta on ")
            && places.contains("session: beta on ")
            && places.contains("[waiting "),
        "{places}"
    );
    let notice = next_notice(&mut attached);
    assert!(notice.title.contains("waits for you"), "{notice:?}");
    assert!(notice.body.contains("beta on "), "{notice:?}");
    // And only once, though both hubs see it.
    no_notice(&mut attached);
    // With a window from this desk on the other machine too, its own hub
    // tells it there, and this one leaves it be.
    let mut there = attach_window(&world.root.join("there/run"), "beta", "tui@desk");
    common::wait_until("alpha to see the window there", || {
        eval(
            "alpha",
            false,
            "for _, m in require('@hub').machines() do local s = m.sessions.beta \
             if s and s.clients[1] == 'tui@desk' then return 'yes' end end return 'no'",
        ) == "yes"
    });
    agent_waits(|code| eval("beta", true, code));
    let notice = next_notice(&mut there);
    assert!(notice.body.contains("beta"), "{notice:?}");
    no_notice(&mut attached);
    close_an_agent_there(&machines);
    answer_a_question_there(&machines);
    eval("alpha", false, "require('@greed').quit()");
    eval("beta", true, "require('@greed').quit()");
    for server in &mut servers {
        let _ = server.wait();
    }
}

#[test]
fn greed_ls_says_nothing_a_style_from_your_config_tells_a_person() {
    let Some(world) = World::new("ctl-ls-style") else {
        return;
    };
    let config = world.root.join("config/greed/init.luau");
    let mut init = std::fs::read_to_string(&config).unwrap();
    init.push_str("require(\"@greed\").option.set(\"editing-style\", \"vscode\")\n");
    std::fs::write(&config, init).unwrap();
    let out = world.greed(&["ls"]);
    let (said, err) = text(&out);
    assert!(out.status.success(), "{said:?} {err:?}");
    assert!(
        !said.contains("ctrl-P") && !err.contains("ctrl-P"),
        "{said:?} {err:?}"
    );
}

/// Starts the acp plugin's fake agent in the session `name`, its session
/// idle and ready; returns its id as the status names it.
fn fake_agent(world: &World, name: &str) -> String {
    let id = world.eval(
        name,
        "local greed = require('@greed') local acp = require('@acp') \
         local fake = { name = 'fake', title = 'Fake', commands = { { 'sh', greed.plugin.dirs().acp .. '/test/fake-agent.sh' } } } \
         acp.register(fake) \
         local s = assert(acp.start(fake, greed.project.current().root)) \
         return 'agent-session:' .. s.id",
    );
    world.wait_for("the agent to be ready", |w| {
        w.eval(
            name,
            "for _, s in require('@acp').sessions() do if s.status == 'idle' then return 'idle' end end return 'no'",
        ) == "idle"
    });
    id
}

#[test]
fn an_agents_transcript_is_followed_and_talked_to_from_another_session() {
    use std::io::BufRead;
    let Some(world) = World::new("ctl-follow") else {
        return;
    };
    let mut servers: Vec<Child> = ["alpha", "beta"]
        .iter()
        .map(|name| serve(&world, &world.project(name, &[("a.txt", "a\n")])))
        .collect();
    world.wait_for("two sessions", |w| w.sessions().lines().count() == 2);
    let agent = fake_agent(&world, "beta");

    // greed ctl follow prints the transcript, then each change, a line each.
    let mut command = Command::new(GREED);
    command
        .args(["ctl", "--session", "beta", "follow", &agent])
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    world.env(&mut command);
    let mut follow = command.spawn().unwrap();
    // Read on a thread of its own, so a line that never comes fails the test
    // rather than holding it up.
    let stdout = follow.stdout.take().unwrap();
    let (lines, read) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        for line in std::io::BufReader::new(stdout)
            .lines()
            .map_while(Result::ok)
        {
            if lines.send(line).is_err() {
                return;
            }
        }
    });
    let next = || {
        read.recv_timeout(std::time::Duration::from_secs(20))
            .expect("greed ctl follow said nothing more")
    };
    let first = next();
    assert!(first.contains(&format!("\"id\":\"{agent}\"")), "{first}");

    let params = format!("{{\"id\":\"{agent}\",\"text\":\"hello\"}}");
    let out = world.greed(&["ctl", "--session", "beta", "call", "agent/send", &params]);
    assert!(out.status.success(), "{:?}", text(&out));
    let mut heard = String::new();
    while !heard.contains("Hello there") {
        heard.push_str(&next());
    }
    assert!(
        heard.contains("\"text\":\"hello\""),
        "your message came first: {heard}"
    );
    let _ = follow.kill();
    let _ = follow.wait();

    // From alpha, the hub, as the phone's page does: follow it, ask it to
    // edit, and answer its question.
    let log = world.root.join("followed");
    world.eval(
        "alpha",
        &format!(
            "local greed = require('@greed') local hub = require('@hub') \
             local said = {{}} \
             hub.stream({{ session = 'beta' }}, {{ 'follow', '{agent}' }}, function(change) \
               table.insert(said, greed.json.encode(change)) \
               greed.fs.write({log:?}, table.concat(said, '\\n')) end, function() end)"
        ),
    );
    let sent = world.root.join("sent");
    world.eval(
        "alpha",
        &format!(
            "local greed = require('@greed') \
             greed.spawn(function() local _, why = require('@hub').call({{ session = 'beta' }}, 'agent/send', {{ id = '{agent}', text = 'edit a.txt' }}) \
             greed.fs.write({sent:?}, tostring(why or 'sent')) end)"
        ),
    );
    common::wait_until("alpha to send it", || {
        std::fs::read_to_string(&sent).is_ok_and(|said| said == "sent")
    });
    long_params_arrive(&world, "session = 'beta'", |code| world.eval("alpha", code));
    // The question's id and the option that allows it, as alpha heard them.
    let allow = || -> Option<(String, String)> {
        let said = std::fs::read_to_string(&log).ok()?;
        said.lines()
            .filter_map(|line| serde_json::from_str::<serde_json::Value>(line).ok())
            .flat_map(|change| change["entries"].as_array().cloned().unwrap_or_default())
            .find_map(|entry| {
                let asked = &entry["permission"];
                let option = asked["options"]
                    .as_array()?
                    .iter()
                    .find(|option| option["kind"] == "allow_once")?;
                Some((
                    asked["id"].as_str()?.to_owned(),
                    option["id"].as_str()?.to_owned(),
                ))
            })
    };
    common::wait_until("the question to reach alpha", || allow().is_some());
    let (question, option) = allow().unwrap();
    world.eval(
        "alpha",
        &format!(
            "require('@greed').spawn(function() require('@hub').call({{ session = 'beta' }}, 'agent/answer', {{ id = '{agent}', question = '{question}', option = '{option}' }}) end)"
        ),
    );
    world.wait_for("the edit, allowed from alpha", |_| {
        std::fs::read_to_string(world.root.join("beta/a.txt")).is_ok_and(|a| a == "edited\n")
            || std::fs::read_to_string(&log).is_ok_and(|said| said.contains("Edited it."))
    });
    for name in ["alpha", "beta"] {
        world.eval(name, "require('@greed').quit()");
    }
    for server in &mut servers {
        let _ = server.wait();
    }
}
