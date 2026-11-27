//! Language servers through the Luau API, against the fake server.

mod support;

use std::time::Duration;

use greed_core::luau::Host;
use greed_core::{Editor, FIRST_CLIENT};
use greed_text::ClientId;

fn host() -> Host {
    let mut editor = Editor::new(ClientId(1));
    editor.open(
        "file",
        "let x = bad;",
        Some(std::env::temp_dir().join("greed-lsp-luau/main.rs")),
    );
    let host = Host::new(editor).unwrap();
    support::serve_rust(&host);
    host
}

/// Handles server events until `done` says to stop.
fn pump(host: &Host, mut done: impl FnMut(&Host) -> bool) {
    let events = host.lsp_events();
    while !done(host) {
        let event = events
            .recv_timeout(Duration::from_secs(5))
            .expect("server answered");
        host.handle_lsp(event).unwrap();
    }
}

#[test]
fn diagnostics_arrive_and_are_announced() {
    let h = host();
    h.load_str(
        "watch",
        "local greed = require('@greed')\ngreed.on('lsp.diagnostics', function(ev)\n  local d = greed.lsp.diagnostics(ev.buffer)[1]\n  greed.echo(ev.buffer:slice(d.from, d.to) .. ': ' .. d.message)\nend)",
    )
    .unwrap();
    assert!(h.sync_lsp().is_empty());
    let mut messages = Vec::new();
    pump(&h, |h| {
        messages.extend(h.with_editor_mut(Editor::take_messages));
        !messages.is_empty()
    });
    assert_eq!(messages, ["bad: bad word"]);
}

#[test]
fn a_buffers_servers_are_named_asked_one_by_one_and_report_together() {
    let mut editor = Editor::new(ClientId(1));
    editor.open(
        "file",
        "let x = bad;",
        Some(std::env::temp_dir().join("greed-lsp-luau-two/main.rs")),
    );
    let h = Host::new(editor).unwrap();
    let lint = support::Options {
        source: "lint",
        lacks: &["textDocument/hover"],
        ..support::Options::default()
    };
    let (launcher, _started) =
        support::launcher_by(vec![("lint", lint)], support::Options::default());
    h.set_lsp_launcher(launcher);
    h.load_str(
        "two",
        r#"
        local greed = require("@greed")
        greed.lsp.trust(nil)
        greed.lsp.server({ language = "rust", command = { "sh" }, root_markers = { "Cargo.toml" } })
        greed.lsp.server({ language = "rust", name = "lint", command = { "lint" } })
        greed.lsp.on_notification("$/progress", function(params, language, root, server, name)
            if params.value.kind == "end" then
                greed.echo(`progress from {name} {server}`)
            end
        end)
        greed.command { name = "ask", run = function(ctx)
            local servers = greed.lsp.servers_of(ctx.buffer)
            local params = {
                textDocument = { uri = greed.lsp.uri(ctx.buffer) },
                position = greed.lsp.position(ctx.buffer, 4, servers[2].id),
            }
            local main = greed.lsp.request(ctx.buffer, "textDocument/hover", params)
            local _, err = greed.lsp.request(ctx.buffer, "textDocument/hover", params, servers[2].id)
            local sources = {}
            for _, d in greed.lsp.diagnostics(ctx.buffer) do
                table.insert(sources, `{d.source}:{d.server == servers[1].id or d.server == servers[2].id}`)
            end
            table.sort(sources)
            greed.echo(table.concat({
                servers[1].name, servers[2].name,
                tostring(servers[2].capabilities.hoverProvider),
                tostring(greed.lsp.capabilities(ctx.buffer, servers[2].id).hoverProvider),
                main.contents, err.message, table.concat(sources, " "),
            }, ", "))
        end }
        "#,
    )
    .unwrap();
    assert!(h.sync_lsp().is_empty());
    pump(&h, |h| {
        h.with_editor(|ed| {
            let buffer = ed.buffers().next().unwrap();
            greed_core::lsp::diagnostics(buffer).len() == 2
        })
    });
    h.run(FIRST_CLIENT, "ask").unwrap();
    let mut messages = Vec::new();
    pump(&h, |h| {
        messages.extend(h.with_editor_mut(Editor::take_messages));
        messages.iter().any(|m| m.starts_with("rust, "))
    });
    let progress: Vec<&String> = messages
        .iter()
        .filter(|m| m.starts_with("progress"))
        .collect();
    assert_eq!(progress.len(), 2, "{messages:?}");
    assert!(
        progress
            .iter()
            .any(|m| m.starts_with("progress from lint ")),
        "{messages:?}"
    );
    let said = messages.iter().find(|m| m.starts_with("rust, ")).unwrap();
    assert_eq!(
        said,
        "rust, lint, nil, nil, hover at 0:4, not supported, fake:true lint:true"
    );
}

#[test]
fn commands_wait_for_answers() {
    let h = host();
    h.load_str(
        "ask",
        r#"
        local greed = require("@greed")
        greed.command { name = "hover", run = function(ctx)
            local params = {
                textDocument = { uri = greed.lsp.uri(ctx.buffer) },
                position = greed.lsp.position(ctx.buffer, 4),
            }
            local result = greed.lsp.request(ctx.buffer, "textDocument/hover", params)
            greed.echo(result.contents)
            local _, err = greed.lsp.request(ctx.buffer, "fail", {})
            greed.echo("error: " .. err.message)
        end }
        "#,
    )
    .unwrap();
    h.sync_lsp();
    h.run(FIRST_CLIENT, "hover").unwrap();
    let mut messages = Vec::new();
    pump(&h, |h| {
        messages.extend(h.with_editor_mut(Editor::take_messages));
        messages.len() == 2
    });
    assert_eq!(messages, ["hover at 0:4", "error: nope"]);
}

#[test]
fn a_command_waiting_on_a_server_that_stops_gets_an_error() {
    let h = host();
    h.load_str(
        "ask",
        r#"
        local greed = require("@greed")
        greed.command { name = "ask", run = function(ctx)
            local result, err = greed.lsp.request(ctx.buffer, "die", {})
            greed.echo(`{result} {err.code} {err.message}`)
        end }
        "#,
    )
    .unwrap();
    h.sync_lsp();
    h.run(FIRST_CLIENT, "ask").unwrap();
    let mut messages = Vec::new();
    pump(&h, |h| {
        messages.extend(h.with_editor_mut(Editor::take_messages));
        !messages.is_empty()
    });
    assert_eq!(messages, ["nil -32603 the language server stopped"]);
}

#[test]
fn a_place_a_server_names_in_a_file_without_a_server_is_counted_its_way() {
    let h = host();
    h.sync_lsp();
    pump(&h, support::has_diagnostics);
    // A definition in a file just opened, which no server has yet.
    h.with_editor_mut(|ed| {
        ed.open("file", "é = 1", Some("notes.txt".into()));
    });
    let said = h
        .eval(
            r#"
            local greed = require("@greed")
            local main, notes
            for _, b in greed.buffers() do
                if b:path() and string.find(b:path(), "main.rs$") then main = b end
                if b:path() and string.find(b:path(), "notes.txt$") then notes = b end
            end
            local server = greed.lsp.servers_of(main)[1].id
            local at = greed.lsp.offset(notes, { line = 0, character = 2 }, server)
            local ok = pcall(greed.lsp.offset, notes, { line = 0, character = 2 })
            return `{at} {ok}`
            "#,
        )
        .unwrap();
    // The fake server counts bytes: é is two.
    assert_eq!(
        said, "2 false",
        "its own way; without a server, no way to tell"
    );
}

#[test]
fn requests_need_a_server_and_a_command() {
    let h = host();
    let err = h
        .eval("require('@greed').lsp.request(require('@greed').view():buffer(), 'x', {})")
        .unwrap_err()
        .to_string();
    assert!(err.contains("can only be used in a command"), "{err}");

    h.with_editor_mut(|ed| {
        ed.open("file", "", Some("notes.txt".into()));
    });
    h.load_str(
        "ask",
        "local greed = require('@greed')\ngreed.command { name = 'ask', run = function(ctx) greed.lsp.request(ctx.buffer, 'x', {}) end }",
    )
    .unwrap();
    let err = h.run(FIRST_CLIENT, "ask").unwrap_err().to_string();
    assert!(err.contains("no language server"), "{err}");
}

#[test]
fn server_settings_need_a_command() {
    let h = host();
    let err = h
        .eval("require('@greed').lsp.server({ language = 'rust', command = {} })")
        .unwrap_err()
        .to_string();
    assert!(err.contains("needs a command"), "{err}");
}

fn plugin(name: &str) -> std::path::PathBuf {
    std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../runtime/plugins")
        .join(name)
}

/// A host with the default lsp plugin loaded and the fake server connected.
fn with_plugin() -> Host {
    let h = host();
    h.load_dirs(&[
        plugin("core"),
        plugin("helix"),
        plugin("picker"),
        plugin("multibuffer"),
        plugin("statusline"),
        plugin("markdown"),
        plugin("lsp"),
    ])
    .unwrap();
    // Core runs servers only in trusted projects and asks about others;
    // these test servers, not trust.
    h.eval("require('@greed').option.set('project-trust', 'off')")
        .unwrap();
    h.sync_lsp();
    // Wait for the first diagnostics.
    pump(&h, support::has_diagnostics);
    // What loading said, like that it took a while on a busy machine, isn't
    // what the tests look at.
    h.with_editor_mut(Editor::take_messages);
    h
}

fn cursor(h: &Host) -> usize {
    h.with_editor(|ed| ed.view(ed.main()).selection.primary().head)
}

fn move_cursor(h: &Host, pos: usize) {
    h.with_editor_mut(|ed| {
        let main = ed.main();
        ed.view_mut(main).selection = greed_text::Selection::point(pos);
    });
}

/// Presses keys, then handles server events until `done`.
fn press_and_wait(h: &Host, keys: &str, done: impl FnMut(&Host) -> bool) {
    h.press_keys(keys).unwrap();
    pump(h, done);
}

#[test]
fn the_lsp_plugin_shows_hover_text() {
    let h = with_plugin();
    move_cursor(&h, 4);
    press_and_wait(&h, "space k", |h| {
        h.with_editor(|ed| !ed.floats().is_empty())
    });
    let text = h.with_editor(|ed| {
        let float = ed.floats()[0].view;
        ed.buffer(ed.view(float).buffer).text().to_string()
    });
    assert_eq!(text, "hover at 0:4");
    assert_eq!(
        h.eval("local b = require('@greed').view():buffer() return b:language(), require('@markdown').reading(b)")
            .unwrap(),
        "markdown\ttrue",
        "shown as a Markdown document"
    );
    h.press_keys("esc").unwrap();
    assert!(h.with_editor(|ed| ed.floats().is_empty()));
}

#[test]
fn the_lsp_plugin_goes_to_definitions_and_problems() {
    let h = with_plugin();
    press_and_wait(&h, "g d", |h| cursor(h) == 8);

    move_cursor(&h, 0);
    h.press_keys("] d").unwrap();
    assert_eq!(cursor(&h), 8);
    assert_eq!(
        h.with_editor_mut(Editor::take_messages)
            .last()
            .map(String::as_str),
        Some("error: bad word")
    );
    h.press_keys("] d").unwrap();
    assert_eq!(
        h.with_editor_mut(Editor::take_messages)
            .last()
            .map(String::as_str),
        Some("no more problems")
    );
    h.press_keys("[ d").unwrap();
    assert_eq!(cursor(&h), 8);
}

#[test]
fn the_lsp_plugin_marks_problems_with_signs_and_messages() {
    use greed_core::render::{CellWidth, Plain, Renderer, Size, Status};
    let h = with_plugin();
    let marks = |h: &Host| -> Vec<(Option<String>, Option<String>)> {
        h.with_editor(|ed| {
            ed.buffer(ed.view(ed.main()).buffer)
                .marks("lsp")
                .iter()
                .map(|m| {
                    (
                        m.sign.as_deref().map(str::to_owned),
                        m.text.as_deref().map(str::to_owned),
                    )
                })
                .collect()
        })
    };
    assert_eq!(
        marks(&h),
        [
            (Some("E".to_owned()), None),
            (None, Some("bad word".to_owned()))
        ]
    );
    let row = h.with_editor_mut(|ed| {
        let size = Size {
            width: 40,
            height: 2,
        };
        let status = Status::Default { message: None };
        let frame = Renderer::new(CellWidth).frame(ed, size, &status, &Plain);
        greed_core::render::grid::text_rows(&frame).swap_remove(0)
    });
    assert_eq!(row, "E 1 let x = bad; bad word");

    h.eval("require('@greed').option.set('diagnostic-messages', false)")
        .unwrap();
    assert_eq!(
        marks(&h),
        [(Some("E".to_owned()), None)],
        "turning messages off takes them away at once"
    );
}

#[test]
fn empty_answers_from_the_server_say_so_instead_of_failing() {
    let h = with_plugin();
    let said = |h: &Host| h.with_editor_mut(Editor::take_messages);
    // The end of the line: past the "bad word" problem, where the server
    // has nothing to say.
    move_cursor(&h, 12);
    press_and_wait(&h, "g d", |h| h.with_editor(|ed| !ed.messages().is_empty()));
    assert_eq!(
        said(&h).last().map(String::as_str),
        Some("no definition found")
    );
    assert_eq!(cursor(&h), 12, "it stays where it was");

    press_and_wait(&h, "space k", |h| {
        h.with_editor(|ed| !ed.messages().is_empty())
    });
    assert_eq!(
        said(&h).last().map(String::as_str),
        Some("nothing to show here")
    );
    assert!(
        h.with_editor(|ed| ed.floats().is_empty()),
        "no empty window"
    );
}

#[test]
fn the_status_line_counts_errors_and_warnings() {
    let h = with_plugin();
    h.load_dirs(&[plugin("statusline")]).unwrap();
    let line = h
        .status_line(None, 80)
        .unwrap()
        .expect("the plugin builds one");
    let right: String = line.right.iter().map(|s| s.text.as_str()).collect();
    assert!(right.trim_start().starts_with("E1 "), "{right}");
    assert!(!right.contains('W'), "no warnings: {right}");
}

/// The lines of the completion menu, if it's open.
fn completion_menu(h: &Host) -> Option<Vec<String>> {
    h.with_editor(|ed| {
        ed.floats().iter().find_map(|f| {
            let buffer = ed.buffer(ed.view(f.view).buffer);
            (buffer.kind() == "completion").then(|| {
                buffer
                    .text()
                    .to_string()
                    .lines()
                    .map(str::trim)
                    .map(str::to_owned)
                    .collect()
            })
        })
    })
}

fn main_text(h: &Host) -> String {
    h.with_editor(|ed| ed.buffer(ed.view(ed.main()).buffer).text().to_string())
}

/// Lets the typing pause run out, then waits for the server's answer.
fn pause_and_wait(h: &Host) {
    while let Some(due) = h.next_timer() {
        h.fire_timers(due).unwrap();
    }
    pump(h, |h| completion_menu(h).is_some());
}

#[test]
fn completions_show_as_you_type_and_narrow_as_you_go() {
    let h = with_plugin();
    move_cursor(&h, 12);
    h.press_keys("i space b a").unwrap();
    pause_and_wait(&h);
    let menu = completion_menu(&h).unwrap();
    assert!(
        menu.iter()
            .any(|l| l.starts_with("bad_thing") && l.ends_with("fn()")),
        "items show their detail: {menu:?}"
    );
    assert!(menu.iter().any(|l| l == "badge"), "{menu:?}");
    assert!(
        !menu.iter().any(|l| l.starts_with("other")),
        "only what matches: {menu:?}"
    );
    h.press_keys("d g").unwrap();
    assert_eq!(
        completion_menu(&h).unwrap()[0],
        "badge",
        "typing narrows it"
    );
    h.press_keys("enter").unwrap();
    assert_eq!(main_text(&h), "let x = bad; badge");
    assert!(completion_menu(&h).is_none(), "taking one closes the menu");
    assert_eq!(h.with_editor(|ed| ed.mode().to_owned()), "helix-insert");
}

#[test]
fn tab_moves_through_completions_and_esc_closes_them_and_insert_mode() {
    let h = with_plugin();
    move_cursor(&h, 12);
    h.press_keys("i space s n").unwrap();
    pause_and_wait(&h);
    h.press_keys("enter").unwrap();
    assert_eq!(
        main_text(&h),
        "let x = bad; snip(x)",
        "a snippet goes in with its places filled as written"
    );
    // Its place is selected, to type over; tab goes on to its end.
    h.press_keys("tab").unwrap();

    h.press_keys("space b").unwrap();
    pause_and_wait(&h);
    let first = completion_menu(&h).unwrap()[0].clone();
    h.press_keys("tab shift-tab tab").unwrap();
    h.press_keys("esc").unwrap();
    assert!(completion_menu(&h).is_none());
    assert_eq!(
        h.with_editor(|ed| ed.mode().to_owned()),
        "helix",
        "esc also leaves insert"
    );
    assert!(main_text(&h).ends_with(" b"), "nothing was put in: {first}");
}

#[test]
fn without_a_formatter_the_language_server_formats() {
    let h = with_plugin();
    h.load_dirs(&[plugin("cmdline"), plugin("languages"), plugin("format")])
        .unwrap();
    // No formatter program for Rust here, so the server's turn.
    h.eval("require('@languages').set('rust', { formatter = {} })")
        .unwrap();
    h.run(FIRST_CLIENT, "format").unwrap();
    pump(&h, |h| main_text(h).starts_with("// formatted\n"));
    assert_eq!(main_text(&h), "// formatted\nlet x = bad;");
}

/// The items of the open picker, if there is one.
fn picker_items(h: &Host) -> Option<Vec<String>> {
    h.with_editor(|ed| {
        ed.floats().iter().find_map(|f| {
            let buffer = ed.buffer(ed.view(f.view).buffer);
            (buffer.kind() == "picker").then(|| {
                buffer
                    .text()
                    .to_string()
                    .lines()
                    .skip(1)
                    .map(|l| l.trim().to_owned())
                    .collect()
            })
        })
    })
}

/// What a fake server works as and is set up with: its options, and more
/// fields for `greed.lsp.server` in Luau, like `except = { "hover" }`.
type Fake<'a> = (support::Options, &'a str);

/// A host with the default lsp plugin loaded and two fake servers for Rust:
/// the main one as `main` says, and `lint` beside it as `lint` says.
fn with_two(main: Fake, lint: Fake) -> Host {
    let ((main, main_spec), (lint, spec)) = (main, lint);
    let mut editor = Editor::new(ClientId(1));
    editor.open(
        "file",
        "let x = bad;",
        Some(std::env::temp_dir().join("greed-lsp-two/main.rs")),
    );
    let h = Host::new(editor).unwrap();
    let lint = support::Options {
        source: "lint",
        ..lint
    };
    let (launcher, _started) = support::launcher_by(vec![("lint", lint)], main);
    h.set_lsp_launcher(launcher);
    h.load_dirs(&[
        plugin("core"),
        plugin("helix"),
        plugin("picker"),
        plugin("multibuffer"),
        plugin("statusline"),
        plugin("markdown"),
        plugin("lsp"),
    ])
    .unwrap();
    h.load_str(
        "servers",
        &format!(
            r#"
            local greed = require("@greed")
            greed.option.set("project-trust", "off")
            greed.lsp.trust(nil)
            greed.lsp.server({{ language = "rust", command = {{ "sh" }}, root_markers = {{ "Cargo.toml" }}, {main_spec} }})
            greed.lsp.server({{ language = "rust", name = "lint", command = {{ "lint" }}, {spec} }})
            "#
        ),
    )
    .unwrap();
    h.sync_lsp();
    // Both have reported.
    pump(&h, |h| {
        h.with_editor(|ed| {
            let buffer = ed.buffer(ed.view(ed.main()).buffer);
            greed_core::lsp::diagnostics(buffer).len() == 2
        })
    });
    h.with_editor_mut(Editor::take_messages);
    h
}

/// The text of the first float, once one shows.
fn float_text(h: &Host) -> Option<String> {
    h.with_editor(|ed| {
        ed.floats()
            .first()
            .map(|f| ed.buffer(ed.view(f.view).buffer).text().to_string())
    })
}

#[test]
fn hover_goes_to_the_first_server_that_does_it_and_may() {
    let no_hover = support::Options {
        lacks: &["textDocument/hover"],
        ..support::Options::default()
    };
    let both = support::Options::default();
    for (main, lint, answers) in [
        // The main one doesn't hover: lint does.
        ((no_hover, ""), (both, ""), "lint: hover at 0:4"),
        // Both do: the main one, first.
        ((both, ""), (both, ""), "hover at 0:4"),
        // Both do, but the main one is kept from it, and lint only does it.
        (
            (both, "except = { 'hover' }"),
            (both, "only = { 'hover' }"),
            "lint: hover at 0:4",
        ),
    ] {
        let h = with_two(main, lint);
        move_cursor(&h, 4);
        press_and_wait(&h, "space k", |h| float_text(h).is_some());
        assert_eq!(float_text(&h).unwrap(), answers);
    }
}

#[test]
fn completions_from_every_server_show_together_each_once() {
    let h = with_two(
        (support::Options::default(), ""),
        (support::Options::default(), ""),
    );
    move_cursor(&h, 12);
    h.press_keys("i space b a").unwrap();
    pause_and_wait(&h);
    let menu = completion_menu(&h).unwrap();
    assert!(menu.iter().any(|l| l == "bad_lint"), "{menu:?}");
    let badges = menu.iter().filter(|l| *l == "badge").count();
    assert_eq!(badges, 1, "offered by both, listed once: {menu:?}");
}

#[test]
fn code_actions_from_every_server_run_on_the_server_that_offered_them() {
    let h = with_two(
        (support::Options::default(), ""),
        (support::Options::default(), ""),
    );
    move_cursor(&h, 9);
    press_and_wait(&h, "space a", |h| picker_items(h).is_some());
    let items = picker_items(&h).unwrap();
    // Each hears of its own problem there, as it sent it, to fix.
    for wanted in [
        "Make it good (1 known)",
        "lint: Make it good (1 known)",
        "lint: Add a comment",
    ] {
        assert!(items.iter().any(|i| i == wanted), "{wanted}: {items:?}");
    }
    // Resolved by the server that offered it, which knows it.
    press_and_wait(&h, "l i n t space c o m m e n t enter", |h| {
        main_text(h) == "// resolved\nlet x = bad;"
    });
}

#[test]
fn servers_beside_the_main_one_show_by_name_as_objects_and_in_the_status_line() {
    let h = with_two(
        (support::Options::default(), ""),
        (support::Options::default(), ""),
    );
    let shown = h
        .eval(
            r#"
            local greed = require("@greed")
            local core = require("@core")
            local status = require("@lsp").status
            local buffer = greed.view():buffer()
            local ids = {}
            for _, object in core.objects.list("language-server") do
                local buffers = core.objects.related(object).buffers or {}
                table.insert(ids, `{string.match(object.id, "^[^@]*")} {#buffers}`)
            end
            table.sort(ids)
            return `{status.text(buffer)} | {table.concat(ids, ", ")}`
            "#,
        )
        .unwrap();
    assert_eq!(
        shown,
        "sh · lint | language-server:rust 1, language-server:rust/lint 1"
    );
}

#[test]
fn the_server_that_formats_is_the_first_that_does_it_and_may() {
    let no_format = support::Options {
        lacks: &["textDocument/formatting"],
        ..support::Options::default()
    };
    let h = with_two((no_format, ""), (support::Options::default(), ""));
    h.load_dirs(&[plugin("cmdline"), plugin("languages"), plugin("format")])
        .unwrap();
    h.eval("require('@languages').set('rust', { formatter = {} })")
        .unwrap();
    h.run(FIRST_CLIENT, "format").unwrap();
    pump(&h, |h| main_text(h).starts_with("// formatted\n"));

    // One kept from formatting doesn't, though it could.
    let h = with_two(
        (no_format, ""),
        (support::Options::default(), "except = { 'format' }"),
    );
    h.load_dirs(&[plugin("cmdline"), plugin("languages"), plugin("format")])
        .unwrap();
    h.eval("require('@languages').set('rust', { formatter = {} })")
        .unwrap();
    h.run(FIRST_CLIENT, "format").unwrap();
    let said = h.with_editor_mut(Editor::take_messages);
    assert_eq!(main_text(&h), "let x = bad;", "{said:?}");
}

#[test]
fn rename_starts_from_the_name_and_changes_it_where_the_server_says() {
    let h = with_plugin();
    move_cursor(&h, 9);
    press_and_wait(&h, "space r", |h| {
        h.with_editor(|ed| {
            ed.floats()
                .iter()
                .any(|f| ed.buffer(ed.view(f.view).buffer).kind() == "prompt")
        })
    });
    let prompt = h.with_editor(|ed| {
        let float = ed.floats()[0].view;
        ed.buffer(ed.view(float).buffer).text().to_string()
    });
    assert_eq!(prompt, "bad", "it starts from the server's name");
    press_and_wait(&h, "backspace backspace backspace g o o d enter", |h| {
        main_text(h) == "let x = good;"
    });
}

#[test]
fn references_are_listed_and_taken_to() {
    let h = with_plugin();
    move_cursor(&h, 9);
    press_and_wait(&h, "g r", |h| picker_items(h).is_some());
    let items = picker_items(&h).unwrap();
    assert_eq!(items.len(), 2, "{items:?}");
    assert!(
        items.iter().all(|i| i.ends_with("main.rs:1: let x = bad;")),
        "{items:?}"
    );
    h.press_keys("enter").unwrap();
    assert_eq!(cursor(&h), 4, "the first, in order");
}

#[test]
fn code_actions_apply_edits_run_commands_and_resolve() {
    let h = with_plugin();
    move_cursor(&h, 9);
    press_and_wait(&h, "space a", |h| picker_items(h).is_some());
    let items = picker_items(&h).unwrap();
    assert_eq!(
        items,
        ["Make it good (1 known)", "Shout", "Add a comment"],
        "the preferred one first; the problem here goes along"
    );
    h.press_keys("enter").unwrap();
    assert_eq!(main_text(&h), "let x = good;");

    // A command: the server sends the edit back to apply.
    press_and_wait(&h, "space a", |h| picker_items(h).is_some());
    press_and_wait(&h, "s h o u t enter", |h| main_text(h) == "LET x = good;");

    // An action without its edit yet: it's asked for.
    press_and_wait(&h, "space a", |h| picker_items(h).is_some());
    press_and_wait(&h, "c o m m e n t enter", |h| {
        main_text(h) == "// resolved\nLET x = good;"
    });
}

#[test]
fn the_problems_list_has_files_that_are_not_open() {
    let h = with_plugin();
    pump(&h, |h| {
        h.eval("return #require('@greed').lsp.problems()").unwrap() == "2"
    });
    h.press_keys("space D").unwrap();
    let items = picker_items(&h).unwrap();
    assert_eq!(items.len(), 2, "{items:?}");
    assert!(
        items[0].ends_with("main.rs:1: error: bad word"),
        "errors first: {items:?}"
    );
    assert!(
        items[1].ends_with("other.rs:3: warning: unused thing"),
        "{items:?}"
    );
}

/// The open multibuffer's text, the text its found marks cover with their
/// styles, and its header notes, as Luau sees them.
fn multibuffer(h: &Host) -> String {
    h.eval(
        r#"
        local greed = require("@greed")
        for _, b in greed.buffers() do
            if b:kind() == "multibuffer" then
                local text = b:text()
                local out = { text }
                for _, m in b:decorations("multibuffer.found") do
                    table.insert(out, `{string.sub(text, m.from + 1, m.to)}={m.style}`)
                end
                for _, m in b:decorations("multibuffer.headers") do
                    local pieces = (m.lines :: { any })[2]
                    table.insert(out, if pieces[2] then pieces[2].text else "-")
                end
                return table.concat(out, "|")
            end
        end
        return "none"
        "#,
    )
    .unwrap()
}

#[test]
fn ctrl_e_puts_references_in_a_multibuffer() {
    let h = with_plugin();
    move_cursor(&h, 9);
    press_and_wait(&h, "g r", |h| picker_items(h).is_some());
    h.press_keys("ctrl-e").unwrap();
    assert_eq!(
        multibuffer(&h),
        "2 references\nlet x = bad;\n|x=ui.search.match|bad=ui.search.match|-"
    );
}

#[test]
fn ctrl_e_puts_problems_in_a_multibuffer_with_their_messages() {
    // The other file's problem is read from disk.
    let dir = std::env::temp_dir().join("greed-lsp-luau");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("other.rs"), "fn a() {}\n\nunused();\n").unwrap();
    let h = with_plugin();
    pump(&h, |h| {
        h.eval("return #require('@greed').lsp.problems()").unwrap() == "2"
    });
    h.press_keys("space D ctrl-e").unwrap();
    assert_eq!(
        multibuffer(&h),
        "2 problems\nlet x = bad;\nunused();\n\
         |bad=diagnostic.error|unuse=diagnostic.warning\
         |  error: bad word|  warning: unused thing"
    );
}

/// The signature help window's text and the part picked out, if it's open.
fn signature(h: &Host) -> Option<(String, String)> {
    h.with_editor(|ed| {
        ed.floats().iter().find_map(|f| {
            let buffer = ed.buffer(ed.view(f.view).buffer);
            (buffer.kind() == "signature").then(|| {
                let text = buffer.text().to_string();
                let active = buffer
                    .marks("signature")
                    .first()
                    .map(|m| text[m.range.clone()].to_owned())
                    .unwrap_or_default();
                (text, active)
            })
        })
    })
}

#[test]
fn signature_help_follows_the_parameter_being_typed_and_closes_after_the_call() {
    let h = with_plugin();
    move_cursor(&h, 12);
    press_and_wait(&h, "i space a d d (", |h| signature(h).is_some());
    assert_eq!(
        signature(&h).unwrap(),
        ("fn add(a: i32, b: i32)".to_owned(), "a: i32".to_owned())
    );
    press_and_wait(&h, "1 ,", |h| {
        signature(h).is_some_and(|(_, active)| active == "b: i32")
    });
    press_and_wait(&h, "space 2 )", |h| signature(h).is_none());

    press_and_wait(&h, "space f (", |h| signature(h).is_some());
    h.press_keys("esc").unwrap();
    assert!(signature(&h).is_none(), "leaving insert mode closes it");
}

#[test]
fn a_server_asking_to_pick_waits_for_the_picker_and_hears_the_answer() {
    let h = with_plugin();
    h.load_str(
        "ask",
        r#"
        local greed = require("@greed")
        greed.command { name = "ask-server", run = function(ctx)
            greed.lsp.request(ctx.buffer, "workspace/executeCommand", { command = "ask" })
        end }
        "#,
    )
    .unwrap();
    h.run(FIRST_CLIENT, "ask-server").unwrap();
    pump(&h, |h| picker_items(h).is_some());
    assert_eq!(picker_items(&h).unwrap(), ["Yes", "No"]);
    h.press_keys("down enter").unwrap();
    pump(&h, |h| main_text(h).starts_with("No"));
    assert_eq!(main_text(&h), "No x = bad;");
}

#[test]
fn notifications_reach_the_plugins_listening_with_the_servers_language_and_root() {
    let h = host();
    h.load_str(
        "listen",
        "local greed = require('@greed')\ngreed.lsp.on_notification('$/progress', function(params, language, root)\n  greed.echo(`{language} {params.token} {params.value.kind} {root == greed.lsp.root(greed.view():buffer())}`)\nend)",
    )
    .unwrap();
    h.sync_lsp();
    let mut messages = Vec::new();
    pump(&h, |h| {
        messages.extend(h.with_editor_mut(Editor::take_messages));
        messages.len() == 2
    });
    assert_eq!(messages, ["rust index begin true", "rust index end true"]);
}

/// A folder with two Rust projects, `a` and `b`, each with a Cargo.toml.
fn two_projects(name: &str) -> std::path::PathBuf {
    let dir = std::env::temp_dir().join(format!("greed-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    for project in ["a", "b"] {
        std::fs::create_dir_all(dir.join(project)).unwrap();
        std::fs::write(dir.join(project).join("Cargo.toml"), "").unwrap();
    }
    dir
}

#[test]
fn each_projects_buffers_show_their_own_servers_root_and_work() {
    let dir = two_projects("lsp-status");
    let mut editor = Editor::new(ClientId(1));
    for project in ["a", "b"] {
        editor.open(
            "file",
            "let x = bad;",
            Some(dir.join(project).join("main.rs")),
        );
    }
    let h = Host::new(editor).unwrap();
    support::serve_rust(&h);
    h.load_dirs(&[
        plugin("core"),
        plugin("helix"),
        plugin("picker"),
        plugin("multibuffer"),
        plugin("statusline"),
        plugin("markdown"),
        plugin("lsp"),
    ])
    .unwrap();
    h.eval("require('@greed').option.set('project-trust', 'off')")
        .unwrap();
    // Before any server runs, where they would.
    let roots = r#"
        local greed = require("@greed")
        local status = require("@lsp").status
        local out = {}
        for _, b in greed.buffers() do
            local project = b:path() and string.match(b:path(), "/(%w)/main.rs$")
            if project then
                table.insert(out, `{project} {greed.lsp.root(b)} {status.text(b)}`)
            end
        end
        table.sort(out)
        return table.concat(out, ", ")
    "#;
    let (a, b) = (
        dir.join("a").display().to_string(),
        dir.join("b").display().to_string(),
    );
    assert_eq!(
        h.eval(roots).unwrap(),
        format!("a {a} sh starting, b {b} sh starting")
    );
    h.sync_lsp();
    pump(&h, |h| {
        h.with_editor(|ed| {
            ed.buffers()
                .filter(|b| !b.marks(greed_core::lsp::DIAGNOSTICS).is_empty())
                .count()
                == 2
        })
    });
    assert_eq!(h.eval(roots).unwrap(), format!("a {a} sh, b {b} sh"));
    let running = h
        .eval("local out = {}\nfor _, s in require('@greed').lsp.running() do table.insert(out, `{s.language} {s.root} {s.command[1]} {s.ready}`) end\nreturn table.concat(out, ', ')")
        .unwrap();
    assert_eq!(running, format!("rust {a} sh true, rust {b} sh true"));

    // Work a's server reports shows on a's buffers only.
    h.eval(&format!(
        "local status = require('@lsp').status\nstatus.progress(status.key('rust', '{a}'), {{ token = 1, value = {{ kind = 'begin', title = 'Indexing' }} }})"
    ))
    .unwrap();
    assert_eq!(
        h.eval(roots).unwrap(),
        format!("a {a} sh: indexing, b {b} sh")
    );
    std::fs::remove_dir_all(&dir).unwrap();
}

/// A host with the lsp and agent plugins, and a "probe" plugin whose
/// `call(tool, args)` runs an agent tool in the background and keeps what
/// it said in `out`.
fn with_agent() -> Host {
    let h = host();
    h.load_dirs(&[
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
        plugin("statusline"),
        plugin("lsp"),
    ])
    .unwrap();
    h.eval("require('@greed').option.set('project-trust', 'off')")
        .unwrap();
    // The file is outside the project, so the agent names it in full.
    let dir = std::env::temp_dir().join("greed-lsp-luau");
    let dir = dir.display().to_string();
    h.load_str(
        "probe",
        &format!(
            r#"
        local greed = require("@greed")
        local agent = require("@agent")
        local probe = {{}}
        function probe.call(name, args)
            if args.path then
                args.path = "{dir}/" .. args.path
            end
            for _, tool in agent.tools() do
                if tool.name == name then
                    greed.spawn(function()
                        local ok, out = pcall(tool.run, args, agent.caller())
                        probe.out = if ok then out else "error: " .. tostring(out)
                    end)
                end
            end
        end
        return probe
        "#
        ),
    )
    .unwrap();
    h.sync_lsp();
    pump(&h, support::has_diagnostics);
    h
}

fn probe_out(h: &Host) -> Option<String> {
    let out = h.eval("require('@probe').out").unwrap();
    (out != "nil").then_some(out)
}

fn pending(h: &Host) -> String {
    h.eval("require('@agent').pending()").unwrap()
}

#[test]
fn an_agent_renames_through_the_server_as_a_proposal() {
    let h = with_agent();
    h.eval(r#"require("@probe").call("rename", { path = "main.rs", line = 1, name = "bad", new_name = "good" })"#)
        .unwrap();
    pump(&h, |h| pending(h) != "0");
    assert_eq!(
        main_text(&h),
        "let x = bad;",
        "nothing changes before it's accepted"
    );
    accept_and_wait(&h);
    assert_eq!(main_text(&h), "let x = good;");
    let out = probe_out(&h).unwrap();
    assert!(out.starts_with("accepted 1 of 1 changes"), "{out}");
    assert!(
        out.ends_with("the language server reports no errors or warnings in main.rs"),
        "it heard what the server made of it: {out}"
    );
}

#[test]
fn an_agent_hears_the_errors_its_accepted_change_made() {
    let h = with_agent();
    h.eval(r#"require("@probe").call("propose", { path = "main.rs", edits = { { old_text = "let x", new_text = "let bad" } } })"#)
        .unwrap();
    pump(&h, |h| pending(h) != "0" || probe_out(h).is_some());
    accept_and_wait(&h);
    let out = probe_out(&h).unwrap();
    assert!(out.contains("\nmain.rs:1: error: bad word"), "{out}");
}

#[test]
fn an_agent_rename_needs_the_name_on_that_line() {
    let h = with_agent();
    h.eval(r#"require("@probe").call("rename", { path = "main.rs", line = 1, name = "ba", new_name = "x" })"#)
        .unwrap();
    let out = probe_out(&h).unwrap();
    assert!(out.contains("ba isn't on line 1"), "{out}");
}

#[test]
fn an_agent_lists_code_actions_and_proposes_one_by_title() {
    let h = with_agent();
    h.eval(r#"require("@probe").call("code_actions", { path = "main.rs", line = 1 })"#)
        .unwrap();
    pump(&h, |h| probe_out(h).is_some());
    assert_eq!(
        probe_out(&h).unwrap(),
        "Shout\nMake it good (1 known) (quickfix), preferred\nAdd a comment"
    );

    // One that needs resolving first.
    h.eval(r#"require("@probe").out = nil; require("@probe").call("code_action", { path = "main.rs", line = 1, title = "Add a comment" })"#)
        .unwrap();
    pump(&h, |h| pending(h) != "0" || probe_out(h).is_some());
    assert_eq!(probe_out(&h), None, "it waits for the user");
    accept_and_wait(&h);
    assert_eq!(main_text(&h), "// resolved\nlet x = bad;");
    assert!(probe_out(&h).unwrap().starts_with("accepted 1 of 1"));
}

#[test]
fn an_agent_code_action_that_runs_a_command_is_refused() {
    let h = with_agent();
    h.eval(
        r#"require("@probe").call("code_action", { path = "main.rs", line = 1, title = "Shout" })"#,
    )
    .unwrap();
    pump(&h, |h| probe_out(h).is_some());
    let out = probe_out(&h).unwrap();
    assert!(
        out.contains("runs a command in the language server"),
        "{out}"
    );
    assert_eq!(main_text(&h), "let x = bad;");
}

/// Accepts every proposed change, sends the edit to the server, and waits
/// for the tool, which waits for what the server makes of it.
fn accept_and_wait(h: &Host) {
    h.press_keys("space o A").unwrap();
    h.sync_lsp();
    pump(h, |h| probe_out(h).is_some());
}

#[test]
fn a_language_names_servers_to_run_beside_its_main_one_and_drops_those_it_leaves_out() {
    let dir = std::env::temp_dir().join(format!("greed-lsp-beside-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("lint.toml"), "").unwrap();
    let mut editor = Editor::new(ClientId(1));
    editor.open("file", "let x = bad;", Some(dir.join("main.rs")));
    let h = Host::new(editor).unwrap();
    let lint = support::Options {
        source: "lint",
        ..support::Options::default()
    };
    let (launcher, _started) =
        support::launcher_by(vec![("lint", lint)], support::Options::default());
    h.set_lsp_launcher(launcher);
    let runtime = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../runtime/plugins");
    for plugin in ["core", "cmdline", "languages"] {
        h.load_dir(&runtime.join(plugin)).unwrap();
    }
    h.load_str(
        "config",
        r#"
        local greed = require("@greed")
        greed.lsp.trust(nil)
        require("@languages").set("rust", { servers = {
            { "sh" },
            { name = "lint", command = { "lint" }, when = { "lint.toml" }, except = { "hover" } },
            { name = "absent", command = { "absent" }, when = { "nowhere.toml" } },
        } })
        "#,
    )
    .unwrap();
    h.sync_lsp();
    pump(&h, |h| {
        h.with_editor(|ed| greed_core::lsp::diagnostics(ed.buffers().next().unwrap()).len() == 2)
    });
    let servers = "local out = {}\nfor _, s in require('@greed').lsp.servers_of(require('@greed').view():buffer()) do table.insert(out, `{s.name} {table.concat(s.except, '+')}`) end\nreturn table.concat(out, ', ')";
    assert_eq!(h.eval(servers).unwrap(), "rust , lint hover");

    // Left out, it's set up no more: the buffer has only the main one.
    h.eval("require('@languages').set('rust', { servers = { { 'sh' } } })")
        .unwrap();
    h.sync_lsp();
    assert_eq!(h.eval(servers).unwrap(), "rust ");
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_languages_settings_and_start_options_reach_its_server_set_on_their_own() {
    let mut editor = Editor::new(ClientId(1));
    editor.open(
        "file",
        "let x = 1;",
        Some(std::env::temp_dir().join("greed-lsp-languages/main.rs")),
    );
    let h = Host::new(editor).unwrap();
    let (launcher, _started) = support::launcher();
    h.set_lsp_launcher(launcher);
    let runtime = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../runtime/plugins");
    for plugin in ["core", "cmdline", "languages"] {
        h.load_dir(&runtime.join(plugin)).unwrap();
    }
    // As a config does: only the options, Rust's servers as they were.
    h.load_str(
        "config",
        r#"
        local greed = require("@greed")
        greed.lsp.trust(nil)
        local languages = require("@languages")
        languages.set("rust", { init_options = { symbols = "all" } })
        languages.set("rust", { settings = { ["rust-analyzer"] = { cargo = { features = "all" } } } })
        greed.command { name = "probe", run = function(ctx)
            local seen = greed.lsp.request(ctx.buffer, "probe", {})
            greed.echo(greed.json.encode({ init = seen.initialize.initializationOptions, changed = seen.changed }))
        end }
        "#,
    )
    .unwrap();
    h.sync_lsp();
    h.run(FIRST_CLIENT, "probe").unwrap();
    // What the probe said, past any other message, like a stall under load.
    let mut said = None;
    pump(&h, |h| {
        let messages = h.with_editor_mut(Editor::take_messages);
        said = said
            .take()
            .or_else(|| messages.into_iter().find(|m| m.starts_with('{')));
        said.is_some()
    });
    let seen: serde_json::Value = serde_json::from_str(&said.unwrap()).unwrap();
    assert_eq!(
        seen["init"],
        serde_json::json!({ "symbols": "all" }),
        "{seen}"
    );
    assert_eq!(
        seen["changed"]["settings"]["rust-analyzer"]["cargo"]["features"], "all",
        "{seen}"
    );
}

#[test]
fn a_server_beside_the_main_one_gets_its_folder_in_the_setting_it_names() {
    let mut editor = Editor::new(ClientId(1));
    editor.open(
        "file",
        "let x = 1;",
        Some(std::env::temp_dir().join("greed-lsp-folder-setting/main.rs")),
    );
    let h = Host::new(editor).unwrap();
    let (launcher, _started) = support::launcher();
    h.set_lsp_launcher(launcher);
    let runtime = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../runtime/plugins");
    for plugin in ["core", "cmdline", "languages"] {
        h.load_dir(&runtime.join(plugin)).unwrap();
    }
    h.load_str(
        "config",
        r#"
        local greed = require("@greed")
        greed.lsp.trust(nil)
        require("@languages").set("rust", { servers = {
            { "sh" },
            { name = "lint", command = { "sh" }, settings = { validate = "on" }, folder_setting = "workspaceFolder" },
        } })
        greed.command { name = "probe", run = function(ctx)
            for _, server in greed.lsp.servers_of(ctx.buffer) do
                if server.name == "lint" then
                    local seen = greed.lsp.request(ctx.buffer, "probe", {}, server.id)
                    greed.echo(greed.json.encode(seen.changed.settings))
                end
            end
        end }
        "#,
    )
    .unwrap();
    h.sync_lsp();
    h.run(FIRST_CLIENT, "probe").unwrap();
    let mut said = None;
    pump(&h, |h| {
        let messages = h.with_editor_mut(Editor::take_messages);
        said = said
            .take()
            .or_else(|| messages.into_iter().find(|m| m.starts_with('{')));
        said.is_some()
    });
    let seen: serde_json::Value = serde_json::from_str(&said.unwrap()).unwrap();
    assert_eq!(seen["validate"], "on", "{seen}");
    let folder = seen["workspaceFolder"]["uri"].as_str().unwrap_or_default();
    assert!(folder.starts_with("file:///"), "{seen}");
}

/// The text of what the acting client's view shows: the picker's, once open.
fn shown(h: &Host) -> String {
    h.eval("return require('@greed').view():buffer():text()")
        .unwrap()
}

#[test]
fn project_symbols_of_a_kind_ask_for_every_kind_and_keep_those() {
    let h = with_plugin();
    // Every kind it was told of, as the server tells it.
    h.eval("require('@greed').run('pick-workspace-symbol')")
        .unwrap();
    pump(&h, |h| shown(h).contains("Parser"));
    let all = shown(&h);
    assert!(all.contains("struct"), "{all}");
    assert!(
        !all.contains("parse_line"),
        "types only, as rust-analyzer: {all}"
    );
    h.press_keys("esc").unwrap();
    // Functions: asked for every kind, the types left out, methods kept.
    h.eval("require('@greed').run('pick-workspace-symbol', { args = { 'function' } })")
        .unwrap();
    pump(&h, |h| shown(h).contains("parse_line"));
    let functions = shown(&h);
    assert!(
        functions.contains("parse_line") && functions.contains("function"),
        "{functions}"
    );
    assert!(
        functions.contains("next") && functions.contains("method"),
        "{functions}"
    );
    assert!(!functions.contains("Parser"), "{functions}");
}

/// A host with the status line's plugins and a Rust file in a project of
/// its own, whose server runs `script` in sh.
fn status_host(name: &str, script: &str) -> (Host, std::path::PathBuf) {
    let dir = std::env::temp_dir().join(format!("greed-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("Cargo.toml"), "").unwrap();
    let mut editor = Editor::new(ClientId(1));
    editor.open("file", "fn main() {}\n", Some(dir.join("main.rs")));
    let h = Host::new(editor).unwrap();
    h.load_dirs(&[
        plugin("core"),
        plugin("helix"),
        plugin("picker"),
        plugin("multibuffer"),
        plugin("statusline"),
        plugin("markdown"),
        plugin("lsp"),
        plugin("cmdline"),
        plugin("languages"),
    ])
    .unwrap();
    h.eval(&format!(
        "local greed = require('@greed')\ngreed.option.set('project-trust', 'off')\ngreed.lsp.server({{ language = 'rust', command = {{ 'sh', '-c', {script:?} }} }})"
    ))
    .unwrap();
    (h, dir)
}

const STATUS: &str = "return require('@lsp').status.text(require('@greed').buffers()[1])";

#[test]
fn a_server_that_keeps_dying_as_it_starts_says_it_failed_and_what_it_said() {
    let (h, dir) = status_host("lsp-dies", "echo 'needs a runtime' >&2; exit 1");
    let events = h.lsp_events();
    let mut gave_up = Vec::new();
    for _ in 0..10 {
        gave_up.extend(h.sync_lsp());
        if !gave_up.is_empty() {
            break;
        }
        if let Ok(event) = events.recv_timeout(Duration::from_secs(5)) {
            h.handle_lsp(event).unwrap();
        }
    }
    assert!(gave_up[0].starts_with("sh keeps stopping"), "{gave_up:?}");
    assert_eq!(h.eval(STATUS).unwrap(), "sh failed, see :health");
    let said = h
        .eval("local f = require('@greed').lsp.failures()[1]\nreturn `{f.language} {f.name} {f.said[#f.said]}`")
        .unwrap();
    assert_eq!(said, "rust rust needs a runtime");
    // :health shows what it said.
    let health = h
        .eval("return table.concat(require('@languages').running_report({}, require('@greed').lsp.failures()), '\\n')")
        .unwrap();
    assert!(health.contains("needs a runtime"), "{health}");
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_server_that_doesnt_answer_for_a_while_says_so() {
    let (h, dir) = status_host("lsp-hangs", "echo 'loading the world' >&2; exec sleep 5");
    assert!(h.sync_lsp().is_empty());
    h.eval("require('@lsp').status.patience = 20").unwrap();
    assert_eq!(h.eval(STATUS).unwrap(), "sh starting");
    std::thread::sleep(Duration::from_millis(50));
    assert_eq!(h.eval(STATUS).unwrap(), "sh not answering, see :health");
    // :health shows what it said so far, once it has come in.
    let report = "return table.concat(require('@languages').running_report(require('@greed').lsp.running(), {}), '\\n')";
    let started = std::time::Instant::now();
    let mut health = h.eval(report).unwrap();
    while !health.contains("loading the world") && started.elapsed() < Duration::from_secs(5) {
        std::thread::sleep(Duration::from_millis(20));
        health = h.eval(report).unwrap();
    }
    assert!(health.contains("loading the world"), "{health}");
    std::fs::remove_dir_all(&dir).unwrap();
}
