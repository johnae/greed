//! Sessions of another build of greed than the one you run: asked about when
//! you'd attach to one, here or over ssh, and started again with yours. The
//! build is the test's to say, in the file a session describes itself in.

mod common;

use std::path::Path;
use std::process::{Child, Command, Stdio};

use common::{GREED, Step, World, kill_sessions, running};

/// A headless session for the project at `project`, that says it runs
/// another build once it's there.
fn serve_behind(world: &World, project: &Path) -> Child {
    let mut command = Command::new(GREED);
    command
        .arg("serve")
        .arg(project)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    world.env(&mut command);
    let child = command.spawn().unwrap();
    let name = project.file_name().unwrap().to_str().unwrap();
    // It answers once it has loaded.
    world.wait_for("the session", |world| {
        world.eval(name, "return 'there'") == "there"
    });
    make_behind(world, name);
    child
}

/// A project's folder as the shell in it names it: macOS's temporary one is
/// behind a link.
fn project(world: &World, name: &str, files: &[(&str, &str)]) -> std::path::PathBuf {
    world.project(name, files).canonicalize().unwrap()
}

/// Has the session `name` say it runs another build.
fn make_behind(world: &World, name: &str) {
    let mut info = describes(world, name);
    info["build"] = OTHER_BUILD.into();
    std::fs::write(describe_file(world, name), info.to_string()).unwrap();
}

fn describe_file(world: &World, name: &str) -> std::path::PathBuf {
    world.root.join(format!("run/greed/{name}.json"))
}

fn describes(world: &World, name: &str) -> serde_json::Value {
    serde_json::from_str(&std::fs::read_to_string(describe_file(world, name)).unwrap()).unwrap()
}

/// Whether the session `name` still runs the build it was given.
fn is_behind(world: &World, name: &str) -> bool {
    describes(world, name)["build"] == OTHER_BUILD
}

const OTHER_BUILD: &str = "000000000000";
const ASKS: &str = "Restart with this Greed?";

#[test]
fn a_session_of_another_build_is_started_again_with_what_it_had_open_when_you_say_so() {
    let Some(world) = World::new("behind") else {
        return;
    };
    let app = project(&world, "app", &[("a.txt", "first"), ("b.txt", "second")]);
    let other = project(&world, "other", &[]);
    let mut sessions = [serve_behind(&world, &app), serve_behind(&world, &other)];
    world.eval("app", "require('@greed').open('b.txt')");

    // Not now shows it as it is, and it isn't asked again.
    for steps in [
        &[
            Step::Shows(ASKS),
            Step::Keys("\x1b"),
            Step::Shows("second"),
            Step::Keys(":detach\r"),
        ][..],
        &[Step::Shows("second"), Step::Keys(":detach\r")],
    ] {
        world.terminal(&app, "", &[], steps);
        assert!(is_behind(&world, "app") && is_behind(&world, "other"));
    }

    // Asked anew for another session, 1 restarts them both.
    for name in ["app", "other"] {
        std::fs::remove_file(world.root.join(format!("run/greed/{name}.left"))).unwrap();
    }
    world.terminal(
        &app,
        "",
        &[],
        &[
            Step::Shows(ASKS),
            Step::Keys("1"),
            Step::Shows("second"),
            Step::Keys(":detach\r"),
        ],
    );
    assert!(!is_behind(&world, "app") && !is_behind(&world, "other"));
    for (session, name) in sessions.iter_mut().zip(["app", "other"]) {
        assert!(
            session.try_wait().unwrap().is_none(),
            "it's the same process"
        );
        assert_eq!(describes(&world, name)["pid"], session.id());
    }
    end(&world, &mut sessions);
}

/// Ends every session, the ones this process started and those they did.
fn end(world: &World, sessions: &mut [Child]) {
    kill_sessions(&world.root.join("run/greed"), |_| true);
    for session in sessions {
        let _ = session.wait();
    }
}

/// Luau that gives each terminal's text, after how many views show it.
const SHOWN: &str = "local out = {}
    for _, buffer in require('@greed').buffers() do
        if buffer:kind() == 'terminal' then
            table.insert(out, `{#buffer:views()}|{buffer:text()}`)
        end
    end
    table.sort(out)
    return table.concat(out, '\\n==\\n')";

/// Starts the terminals the tests hand over: one counting in the pane, one
/// that says what it's told beside it, and the hidden alt-f one.
fn start_terminals(world: &World) {
    let code = r#"
        local greed, terminal = require("@greed"), require("@terminal")
        terminal.open({ "sh", "-c", "trap 'echo piped' PIPE; echo counter $$; i=0; while :; do i=$((i+1)); echo n$i; sleep 0.02; done" })
        terminal.open({ "sh", "-c", "echo talker $$; echo known $GREED_TERMINAL_ID; while read x; do echo said $x; done; exit 7" }, { split = "right" })
        greed.option.set("terminal-shell", "cat")
        terminal.toggle_float()
        terminal.terminal(greed.view():buffer()):write("floating\n")
        terminal.toggle_float()
        return "ok"
    "#;
    let mut command = Command::new(GREED);
    command.args(["ctl", "eval", &format!("code={code}")]);
    world.env(&mut command);
    let out = command.env("GREED_SESSION", "app").output().unwrap();
    assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), "ok", "{out:?}");
    world.wait_for("the terminals", |world| {
        let shown = world.eval("app", SHOWN);
        shown.contains("n20") && shown.contains("talker") && shown.contains("floating")
    });
}

/// The numbers the counting terminal shows.
fn counted(shown: &str) -> Vec<u32> {
    shown
        .split("\\n")
        .flat_map(str::lines)
        .filter_map(|line| line.trim().strip_prefix('n')?.parse().ok())
        .collect()
}

/// What follows `word` on the line that starts with it.
fn after<'a>(shown: &'a str, word: &str) -> &'a str {
    let from = shown
        .find(word)
        .unwrap_or_else(|| panic!("no {word} in {shown}"));
    shown[from + word.len()..]
        .split_whitespace()
        .next()
        .unwrap()
}

/// Checks that the terminals of [`start_terminals`], as `before` shows them,
/// went on.
fn went_on(world: &World, before: &str) {
    let last = *counted(before).last().unwrap();
    world.wait_for("the count to go on", |world| {
        counted(&world.eval("app", SHOWN)).last() > Some(&(last + 10))
    });
    let shown = world.eval("app", SHOWN);
    let numbers = counted(&shown);
    let all: Vec<u32> = (1..=u32::try_from(numbers.len()).unwrap()).collect();
    assert_eq!(numbers, all, "none lost or doubled");
    for word in ["counter ", "talker "] {
        assert_eq!(after(before, word), after(&shown, word), "the same process");
    }
    assert_eq!(shown.matches("==").count(), 2, "three terminals: {shown}");

    // An agent's hooks in it still find it.
    let code = format!(
        "return require('@terminal').known({}).buffer:text()",
        after(&shown, "known ")
    );
    assert!(world.eval("app", &code).contains("talker"));

    // Typing reaches it where it was, its end is told, and the float shows
    // again.
    let code = "local greed, terminal = require('@greed'), require('@terminal')
        for _, buffer in greed.buffers() do
            if string.find(buffer:text(), 'talker', 1, true) then
                terminal.terminal(buffer):write('hello\\n\\4')
            end
        end
        terminal.toggle_float()
        local shown = greed.view():buffer():text()
        terminal.toggle_float()
        return `{#greed.tab.current().panes} {shown}`";
    let float = world.eval("app", code);
    assert!(
        float.starts_with('2') && float.contains("floating"),
        "{float}"
    );
    world.wait_for("its end", |world| {
        let code = "local greed, terminal = require('@greed'), require('@terminal')
            for _, buffer in greed.buffers() do
                if string.find(buffer:text(), 'said hello', 1, true) then
                    return terminal.terminal(buffer):exit_code()
                end
            end";
        world.eval("app", code) == "7"
    });
}

#[test]
fn what_runs_in_terminals_goes_on_in_the_greed_that_takes_over() {
    let Some(world) = World::new("terminals-go-on") else {
        return;
    };
    let app = project(&world, "app", &[("a.txt", "first")]);
    let mut sessions = [serve_behind(&world, &app)];
    start_terminals(&world);

    // Nothing in it stops, so it counts as idle.
    let before = world.eval("app", SHOWN);
    let out = world.greed(&["restart", "--idle"]);
    let said = String::from_utf8_lossy(&out.stdout).into_owned();
    assert!(said.contains("app started again"), "{said}{out:?}");
    assert!(!is_behind(&world, "app"));
    went_on(&world, &before);

    // What's open is written down again, for when it ends some other way.
    let saved = world.root.join("cache/greed/sessions/app.json");
    let saved = std::fs::read_to_string(saved).unwrap();
    assert!(
        saved.contains("talker") && !saved.contains("quit"),
        "{saved}"
    );

    // And again, by name, though it runs this build.
    let before = world.eval("app", SHOWN);
    let out = world.greed(&["restart", "app"]);
    assert!(out.status.success(), "{out:?}");
    let shown = world.eval("app", SHOWN);
    assert_eq!(after(&before, "counter "), after(&shown, "counter "));
    end(&world, &mut sessions);
}

#[test]
fn a_session_goes_on_with_its_own_greed_when_the_other_does_not_start() {
    let Some(world) = World::new("fall-back") else {
        return;
    };
    let app = project(&world, "app", &[("a.txt", "first")]);
    let mut sessions = [serve_behind(&world, &app)];
    start_terminals(&world);
    let before = world.eval("app", SHOWN);
    let broken = world.root.join("broken-greed");
    std::fs::write(&broken, "not a program").unwrap();
    let hand_over = |to: &Path| {
        let code = format!("require('@core').file.hand_over('{}')", to.display());
        world.eval("app", &code)
    };
    let said = hand_over(&world.root.join("nowhere"));
    assert!(said.is_empty(), "{said}");
    assert!(is_behind(&world, "app"), "it never went");
    hand_over(&broken);
    world.wait_for("the session", |world| {
        describe_file(world, "app").exists() && !is_behind(world, "app")
    });
    world.wait_for("its answer", |world| {
        world.eval("app", "return 'there'") == "there"
    });
    went_on(&world, &before);
    end(&world, &mut sessions);
}

#[test]
fn greed_restart_leaves_a_session_with_unsaved_changes_and_services_follow_the_last() {
    let Some(world) = World::new("restart") else {
        return;
    };
    let app = project(&world, "app", &[("a.txt", "first")]);
    let notes = project(&world, "work", &[("a.txt", "first")]);
    let mut sessions = [serve_behind(&world, &app), serve_behind(&world, &notes)];
    let shown = |change: &str| {
        let code = format!(
            "local g = require('@greed') local b = g.open('a.txt') or g.view():buffer() \
             {change} return require('@core').file.unsaved(b)"
        );
        world.eval("work", &code)
    };
    let unsaved = shown("b:edit(function(e) e:insert(0, 'new ') end)");
    assert_eq!(unsaved, "true");
    world.eval(
        "app",
        "local g = require('@greed') g.spawn(g.session.start, 'chat.service')",
    );
    world.wait_for("the service", |world| {
        world.eval("chat.service", "return 'there'") == "there"
    });
    make_behind(&world, "chat.service");

    let said = |args: &[&str]| {
        let out = world.greed(args);
        String::from_utf8_lossy(&out.stdout).into_owned() + &String::from_utf8_lossy(&out.stderr)
    };
    let out = said(&["restart", "--all"]);
    assert!(out.contains("app started again"), "{out}");
    assert!(
        out.contains("work stays as it is: it has unsaved changes in") && out.contains("a.txt"),
        "{out}"
    );
    assert!(!is_behind(&world, "app") && is_behind(&world, "work"));
    assert!(is_behind(&world, "chat.service"), "work still uses it");

    assert_eq!(shown("g.run('undo')"), "false");
    // One of a later version isn't taken back to this one.
    let version = |to: Option<&str>| {
        let mut info = describes(&world, "work");
        info["version"] = to.into();
        std::fs::write(describe_file(&world, "work"), info.to_string()).unwrap();
    };
    version(Some("99.0.0"));
    let out = said(&["restart", "--all"]);
    assert!(out.contains("nothing to start again"), "{out}");
    let out = said(&["restart"]);
    assert!(out.contains("or a later version"), "{out}");
    assert!(is_behind(&world, "work"));
    version(None);
    let out = said(&["restart", "--idle"]);
    assert!(out.contains("work started again"), "{out}");
    assert!(!is_behind(&world, "work") && !is_behind(&world, "chat.service"));
    let out = said(&["restart"]);
    assert!(out.contains("every session runs this greed"), "{out}");
    let out = said(&["restart", "nothing-like-it"]);
    assert!(out.contains("no session called nothing-like-it"), "{out}");
    end(&world, &mut sessions);
}

#[test]
fn greed_ssh_asks_about_the_sessions_there_and_starts_them_again_there() {
    let Some(world) = World::new("behind-ssh") else {
        return;
    };
    let app = project(&world, "app", &[("a.txt", "first")]);
    let other = project(&world, "other", &[]);
    let mut sessions = [serve_behind(&world, &app), serve_behind(&world, &other)];
    world.eval("app", "require('@greed').open('a.txt')");
    let ssh = world.root.join("fake-ssh");
    std::fs::write(&ssh, "#!/bin/sh\n[ \"$1\" = -G ] && exit 0\nexec sh -s\n").unwrap();
    std::fs::set_permissions(&ssh, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let env = [
        ("GREED_SSH", ssh.to_str().unwrap()),
        ("GREED_REMOTE", GREED),
    ];
    let line = format!("ssh box {}", app.display());
    // Only the one opened, the second of "all", "only app" and "not now".
    world.terminal(
        &world.root,
        &line,
        &env,
        &[
            Step::Shows("these run another on box"),
            Step::Keys("2"),
            Step::Shows("first"),
            Step::Keys(":detach\r"),
        ],
    );
    assert!(!is_behind(&world, "app") && is_behind(&world, "other"));
    assert!(running(&world));

    // Landing in one that isn't behind, or is new, asks about the rest too;
    // not now is for good.
    let fresh = project(&world, "fresh", &[("a.txt", "brand new")]);
    let line = format!("ssh box {}", fresh.join("a.txt").display());
    for steps in [
        &[
            Step::Shows("Not now, open fresh"),
            Step::Keys("\x1b"),
            Step::Shows("brand new"),
            Step::Keys(":detach\r"),
        ][..],
        &[Step::Shows("brand new"), Step::Keys(":detach\r")],
    ] {
        world.terminal(&world.root, &line, &env, steps);
        assert!(is_behind(&world, "other"));
    }
    end(&world, &mut sessions);
}

#[test]
fn a_session_kept_by_unsaved_changes_says_so_once_and_asks_when_they_are_saved() {
    let Some(world) = World::new("behind-unsaved") else {
        return;
    };
    let app = project(&world, "app", &[("a.txt", "first")]);
    let mut sessions = [serve_behind(&world, &app)];
    let change = |what: &str| {
        let code = format!("local g = require('@greed') g.open('a.txt') {what} return 'done'");
        world.eval("app", &code)
    };
    change("g.view():buffer():edit(function(e) e:insert(0, 'new ') end)");
    for steps in [
        &[
            Step::Shows("Save to restart with this Greed"),
            Step::Keys("1"),
            Step::Shows("new first"),
            Step::Keys(":detach\r"),
        ][..],
        &[Step::Shows("new first"), Step::Keys(":detach\r")],
    ] {
        world.terminal(&app, "", &[], steps);
        assert!(is_behind(&world, "app"));
    }
    change("g.view():buffer():save()");
    world.terminal(
        &app,
        "",
        &[],
        &[
            Step::Shows(ASKS),
            Step::Keys("1"),
            Step::Shows("new first"),
            Step::Keys(":detach\r"),
        ],
    );
    assert!(!is_behind(&world, "app"));
    end(&world, &mut sessions);
}
