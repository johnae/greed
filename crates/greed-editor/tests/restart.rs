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
    let app = world.project("app", &[("a.txt", "first"), ("b.txt", "second")]);
    let other = world.project("other", &[]);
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
    for session in &mut sessions {
        assert!(session.wait().unwrap().success(), "it ended by itself");
    }
    kill_sessions(&world.root.join("run/greed"), |_| true);
}

#[test]
fn greed_restart_leaves_a_session_with_unsaved_changes_and_services_follow_the_last() {
    let Some(world) = World::new("restart") else {
        return;
    };
    let app = world.project("app", &[("a.txt", "first")]);
    let notes = world.project("work", &[("a.txt", "first")]);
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
    let out = said(&["restart", "--idle"]);
    assert!(out.contains("work started again"), "{out}");
    assert!(!is_behind(&world, "work") && !is_behind(&world, "chat.service"));
    let out = said(&["restart"]);
    assert!(out.contains("every session runs this greed"), "{out}");
    let out = said(&["restart", "nothing-like-it"]);
    assert!(out.contains("no session called nothing-like-it"), "{out}");
    for session in &mut sessions {
        let _ = session.wait();
    }
    kill_sessions(&world.root.join("run/greed"), |_| true);
}

#[test]
fn greed_ssh_asks_about_the_sessions_there_and_starts_them_again_there() {
    let Some(world) = World::new("behind-ssh") else {
        return;
    };
    let app = world.project("app", &[("a.txt", "first")]);
    let other = world.project("other", &[]);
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
    for session in &mut sessions[..1] {
        let _ = session.wait();
    }
    kill_sessions(&world.root.join("run/greed"), |_| true);
    let _ = sessions[1].wait();
}
