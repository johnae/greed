//! Runs the default `core` plugin's Luau tests, and checks that the test
//! harness reports failures usefully.

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

use greed_core::luau::{TestResult, run_suites, run_tests};

mod sessions;

fn core() -> PathBuf {
    plugin("core")
}

fn plugin(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../runtime/plugins")
        .join(name)
}

/// Runs the tests in `dir`, failing on any failure, and returns how many ran.
fn assert_all_pass(plugins: &[PathBuf], dir: &Path) -> usize {
    sessions::private();
    let results = run_tests(plugins, dir).unwrap();
    assert!(!results.is_empty(), "no tests found in {}", dir.display());
    let failures = failures(&results);
    assert!(failures.is_empty(), "\n{}", failures.join("\n\n"));
    results.len()
}

/// Each failed test's file, name and why it failed.
fn failures(results: &[TestResult]) -> Vec<String> {
    results
        .iter()
        .filter_map(|r| {
            r.failure
                .as_ref()
                .map(|f| format!("{} \"{}\":\n{f}", r.file.display(), r.name))
        })
        .collect()
}

#[test]
fn picker_plugin_tests_pass() {
    assert_all_pass(
        &[core(), plugin("helix"), plugin("picker")],
        &plugin("picker"),
    );
}

#[test]
fn core_plugin_tests_pass() {
    // A style from a test gets completion, pickers, the command line, the
    // setup page and describe without them naming it.
    let plugins = [
        core(),
        plugin("helix"),
        plugin("picker"),
        plugin("multibuffer"),
        plugin("statusline"),
        plugin("markdown"),
        plugin("lsp"),
        plugin("cmdline"),
        plugin("theme"),
        plugin("models"),
        plugin("terminal"),
        plugin("operations"),
        plugin("approvals"),
        plugin("agent"),
        plugin("scene"),
        plugin("shell"),
        plugin("blocks"),
        plugin("setup"),
        plugin("describe"),
    ];
    let count = assert_all_pass(&plugins, &core());
    assert!(count >= 10, "found only {count} tests");
}

#[test]
fn failures_name_the_line_and_what_differed() {
    let dir = std::env::temp_dir().join(format!("greed-test-harness-{}", std::process::id()));
    std::fs::create_dir_all(dir.join("test")).unwrap();
    std::fs::write(
        dir.join("test/sample.luau"),
        "local test = require('@greed/test')\ntest('passes', function(t)\n  t:buffer('|ab')\n  t:keys('l')\n  t:expect('a|b')\nend)\n\
         test('fails', function(t)\n  t:buffer('|ab')\n  t:keys('l')\n  t:expect('ab|')\nend)\n\
         test('errors', function(t)\n  t:run('no-such-command')\nend)\n",
    )
    .unwrap();

    let results = run_tests(&[core(), plugin("helix")], &dir).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();

    let summary: Vec<(&str, Option<&str>)> = results
        .iter()
        .map(|r| (r.name.as_str(), r.failure.as_deref()))
        .collect();
    assert_eq!(summary[0], ("passes", None));
    assert_eq!(summary[1].0, "fails");
    let failure = summary[1].1.unwrap();
    assert!(
        failure.contains("line 10: expected buffer \"ab|\", got \"a|b\""),
        "{failure}"
    );
    let failure = summary[2].1.unwrap();
    assert!(failure.contains("no-such-command"), "{failure}");
    // The API's errors name no line, so the line it was called from follows.
    assert!(failure.contains("sample.luau:13:"), "{failure}");
}

#[test]
fn a_test_waiting_for_nothing_fails_even_while_timers_go_round() {
    let dir = std::env::temp_dir().join(format!("greed-test-nothing-{}", std::process::id()));
    std::fs::create_dir_all(dir.join("test")).unwrap();
    std::fs::write(
        dir.join("test/stuck.luau"),
        r"local test = require('@greed/test')
local greed = require('@greed')
test('waits', function()
    greed.spawn(function()
        while true do
            greed.sleep(60000)
        end
    end)
    greed.signal():wait()
end)
",
    )
    .unwrap();
    let results = run_tests(&[core()], &dir).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
    let failure = results[0].failure.as_deref().unwrap_or_default();
    assert!(failure.contains("nothing will bring"), "{failure}");
}

#[test]
fn waiting_after_a_sleep_lets_timers_started_meanwhile_fire() {
    let dir = std::env::temp_dir().join(format!("greed-test-woken-{}", std::process::id()));
    std::fs::create_dir_all(dir.join("test")).unwrap();
    // The test's own body sleeps first, so a timer wakes it, as one waiting
    // its turn behind other work does on a busy machine.
    std::fs::write(
        dir.join("test/woken.luau"),
        r"local test = require('@greed/test')
local greed = require('@greed')
test('waits', function(t)
    greed.sleep(10)
    local done = false
    greed.spawn(function()
        greed.sleep(300)
        done = true
    end)
    t:wait_for(function()
        return done
    end, 3000)
end)
",
    )
    .unwrap();
    let results = run_tests(&[core()], &dir).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
    assert_eq!(results[0].failure, None);
}

#[test]
fn statusline_plugin_tests_pass() {
    // The mode says COMMAND on the command line.
    assert_all_pass(
        &[
            core(),
            plugin("helix"),
            plugin("picker"),
            plugin("cmdline"),
            plugin("statusline"),
        ],
        &plugin("statusline"),
    );
}

#[test]
fn hints_plugin_tests_pass() {
    assert_all_pass(
        &[core(), plugin("helix"), plugin("hints")],
        &plugin("hints"),
    );
}

#[test]
fn describe_plugin_tests_pass() {
    assert_all_pass(
        &[
            core(),
            plugin("helix"),
            plugin("picker"),
            plugin("describe"),
        ],
        &plugin("describe"),
    );
}

#[test]
fn edit_mode_plugin_tests_pass() {
    assert_all_pass(
        &[core(), plugin("helix"), plugin("picker"), plugin("vscode")],
        &plugin("vscode"),
    );
}

#[test]
fn prose_plugin_tests_pass() {
    assert_all_pass(
        &[core(), plugin("helix"), plugin("markdown"), plugin("prose")],
        &plugin("prose"),
    );
}

#[test]
fn cmdline_plugin_tests_pass() {
    // :norm is tried in the Vim style, alt-x in the vscode style, and
    // :only and :tabnew on the panes plugin's commands.
    assert_all_pass(
        &[
            core(),
            plugin("helix"),
            plugin("picker"),
            plugin("terminal"),
            plugin("statusline"),
            plugin("panes"),
            plugin("vscode"),
            plugin("cmdline"),
            plugin("vim"),
        ],
        &plugin("cmdline"),
    );
}

#[test]
fn vim_plugin_tests_pass() {
    // Vim uses the completion menu for ctrl-n in insert mode and the
    // command line for :, and :sp splits with the panes plugin. Its tests
    // paste in the vscode style too.
    let plugins = [
        core(),
        plugin("helix"),
        plugin("picker"),
        plugin("terminal"),
        plugin("panes"),
        plugin("multibuffer"),
        plugin("statusline"),
        plugin("markdown"),
        plugin("lsp"),
        plugin("cmdline"),
        plugin("vscode"),
        plugin("vim"),
    ];
    assert_all_pass(&plugins, &plugin("vim"));
}

#[test]
fn theme_plugin_tests_pass() {
    let plugins = [
        core(),
        plugin("helix"),
        plugin("picker"),
        plugin("cmdline"),
        plugin("theme"),
    ];
    assert_all_pass(&plugins, &plugin("theme"));
}

#[test]
fn flash_plugin_tests_pass() {
    assert_all_pass(
        &[core(), plugin("helix"), plugin("flash")],
        &plugin("flash"),
    );
}

#[test]
fn lsp_plugin_tests_pass() {
    let plugins = [
        core(),
        plugin("helix"),
        plugin("picker"),
        plugin("multibuffer"),
        plugin("statusline"),
        plugin("markdown"),
        plugin("lsp"),
    ];
    assert_all_pass(&plugins, &plugin("lsp"));
}

#[test]
fn languages_plugin_tests_pass() {
    assert_all_pass(
        &[
            core(),
            plugin("helix"),
            plugin("cmdline"),
            plugin("languages"),
        ],
        &plugin("languages"),
    );
}

#[test]
fn tree_plugin_tests_pass() {
    assert_all_pass(&[core(), plugin("helix"), plugin("tree")], &plugin("tree"));
}

/// Every default plugin's tests, with all the default plugins loaded the
/// way `greed test` runs them, so a plugin added later can't be missed here.
#[test]
fn every_default_plugin_passes_its_tests_with_the_others_loaded() {
    let root = core().parent().unwrap().to_owned();
    let mut all: Vec<PathBuf> = std::fs::read_dir(&root)
        .unwrap()
        .filter_map(|entry| Some(entry.ok()?.path()))
        .filter(|dir| dir.join("plugin.toml").is_file())
        .collect();
    all.sort();
    sessions::private();
    let suites: Vec<(Vec<PathBuf>, PathBuf)> = all
        .iter()
        .filter(|dir| dir.join("test").is_dir())
        .map(|dir| (all.clone(), dir.clone()))
        .collect();
    let mut ran = Vec::new();
    let mut failed = Vec::new();
    for ((_, dir), results) in suites.iter().zip(run_suites(&suites)) {
        let results = results.unwrap();
        assert!(!results.is_empty(), "no tests found in {}", dir.display());
        failed.extend(failures(&results));
        ran.push(dir.file_name().unwrap().to_string_lossy().into_owned());
    }
    assert!(failed.is_empty(), "\n{}", failed.join("\n\n"));
    for expected in ["agent", "core", "grep", "picker"] {
        assert!(
            ran.iter().any(|name| name == expected),
            "{expected} ran: {ran:?}"
        );
    }
}

/// The `"ui.…"` names in the default plugins' code, outside their tests.
fn ui_names(dir: &Path, names: &mut BTreeSet<String>) {
    for entry in std::fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            if path.file_name() != Some("test".as_ref()) {
                ui_names(&path, names);
            }
        } else if path.extension() == Some("luau".as_ref()) {
            let text = std::fs::read_to_string(&path).unwrap();
            for piece in text.split("\"ui.").skip(1) {
                let name: String = piece
                    .chars()
                    .take_while(|c| c.is_ascii_lowercase() || *c == '.')
                    .collect();
                if piece[name.len()..].starts_with('"') {
                    names.insert(format!("ui.{name}"));
                }
            }
        }
    }
}

#[test]
fn every_style_name_the_plugins_use_is_in_the_theme() {
    let mut names = BTreeSet::new();
    ui_names(&plugin(""), &mut names);
    // Set while flashing, and looked up with a fallback.
    names.remove("ui.flash.now");
    names.remove("ui.text");
    names.extend(["diff.plus", "diff.minus"].map(String::from));
    for severity in ["error", "warning", "info", "hint"] {
        names.insert(format!("diagnostic.sign.{severity}"));
        names.insert(format!("diagnostic.message.{severity}"));
    }
    assert!(names.len() > 20, "found the names: {names:?}");

    let host =
        greed_core::luau::Host::new(greed_core::Editor::new(greed_text::ClientId(1))).unwrap();
    host.load_dirs(&[
        core(),
        plugin("helix"),
        plugin("picker"),
        plugin("cmdline"),
        plugin("theme"),
    ])
    .unwrap();
    let missing: Vec<&String> = names
        .iter()
        .filter(|name| {
            // An entry for the name or one of its parents.
            let mut parts: Vec<&str> = name.split('.').collect();
            while !parts.is_empty() {
                let found = host
                    .eval(&format!(
                        "require('@greed').theme.get({:?}) ~= nil",
                        parts.join(".")
                    ))
                    .unwrap();
                if found == "true" {
                    return false;
                }
                parts.pop();
            }
            true
        })
        .collect();
    assert!(missing.is_empty(), "no theme entry for {missing:?}");
}

/// What `greed PATH` does in a session that's running: a file opens, there
/// yet or not, and only a folder outside the project says where to go.
#[test]
fn attaching_with_a_path_opens_a_file_and_stays_in_the_project() {
    let temp = std::env::temp_dir().canonicalize().unwrap();
    let dir = temp.join(format!("greed-attach-path-{}", std::process::id()));
    let app = dir.join("app");
    std::fs::create_dir_all(app.join("src")).unwrap();
    std::fs::create_dir_all(dir.join("other")).unwrap();
    std::fs::write(app.join("a.txt"), "a").unwrap();
    std::os::unix::fs::symlink(&app, dir.join("link")).unwrap();
    sessions::private();
    let mut editor = greed_core::Editor::new(greed_text::ClientId(1));
    editor.open("file", "", None);
    editor.set_project_root(app.clone());
    let host = greed_core::luau::Host::new(editor).unwrap();
    host.use_test_home(dir.join("home"));
    host.load_dirs(&[core()]).unwrap();
    let attach = |path: &Path| {
        host.with_editor_mut(greed_core::Editor::take_messages);
        let opening = greed_core::control::Opening::Nothing;
        host.client_attached(greed_core::FIRST_CLIENT, path.to_str(), opening, false)
            .unwrap();
        host.with_editor_mut(greed_core::Editor::take_messages)
            .join("\n")
    };
    let shown = || {
        host.eval("return require('@greed').view():buffer():path()")
            .unwrap()
    };

    // Coming to it, with a path or without, puts it in the recent projects.
    let recent = "return table.concat(require('@core').project.recent(), ' ')";
    assert_eq!(host.eval(recent).unwrap(), "");
    host.client_attached(
        greed_core::FIRST_CLIENT,
        None,
        greed_core::control::Opening::Nothing,
        false,
    )
    .unwrap();
    assert_eq!(host.eval(recent).unwrap(), app.to_str().unwrap());

    for file in [app.join("a.txt"), app.join("new.txt")] {
        attach(&file);
        assert_eq!(shown(), file.to_str().unwrap());
    }
    let before = shown();
    for inside in [app.clone(), app.join("src"), dir.join("link")] {
        assert_eq!(attach(&inside), "", "{}", inside.display());
    }
    let said = attach(&dir.join("other"));
    assert!(said.contains(":project goes to"), "{said}");
    assert_eq!(shown(), before);
    let root = host.eval("return require('@greed').project.current().root");
    assert_eq!(root.unwrap(), app.to_str().unwrap());
    std::fs::remove_dir_all(&dir).unwrap();
}

/// No default plugin replaces another's command or hides another's keys,
/// and every key runs a command that exists.
#[test]
fn the_default_plugins_leave_each_others_commands_and_keys_alone() {
    let root = core().parent().unwrap().to_owned();
    let mut all: Vec<PathBuf> = std::fs::read_dir(&root)
        .unwrap()
        .filter_map(|entry| Some(entry.ok()?.path()))
        .filter(|dir| dir.join("plugin.toml").is_file())
        .collect();
    all.sort();
    sessions::private();
    let mut editor = greed_core::Editor::new(greed_text::ClientId(1));
    editor.open("file", "", None);
    let host = greed_core::luau::Host::new(editor).unwrap();
    // Folders of its own, so blocks and plugins saved in your config don't
    // count as the default plugins'.
    host.use_test_home(std::env::temp_dir().join(format!("greed-keys-{}", std::process::id())));
    host.load_dirs(&all).unwrap();
    let warnings = host.warnings();
    assert!(warnings.is_empty(), "\n{}", warnings.join("\n"));
}
