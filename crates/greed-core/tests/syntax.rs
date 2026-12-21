use std::path::Path;
use std::time::Duration;

use greed_core::Editor;
use greed_core::syntax::{Highlight, Syntax};
use greed_text::ClientId;

fn editor(text: &str, path: &str) -> Editor {
    let mut ed = Editor::new(ClientId(1));
    ed.open("file", text, Some(path.into()));
    ed
}

/// Waits for the worker to finish one parse and keeps it.
fn wait(syntax: &mut Syntax) {
    let parsed = syntax
        .results()
        .recv_timeout(Duration::from_secs(5))
        .expect("parse finished");
    syntax.receive(parsed);
}

fn captured(highlights: &[Highlight], range: std::ops::Range<usize>) -> Vec<&str> {
    highlights
        .iter()
        .filter(|h| h.range == range)
        .map(|h| &*h.capture)
        .collect()
}

#[test]
fn every_bundled_language_loads() {
    let syntax = Syntax::new();
    for (file, name) in [
        ("a.rs", "rust"),
        ("Cargo.toml", "toml"),
        ("a.json", "json"),
        ("init.luau", "luau"),
        ("x.lua", "luau"),
        ("README.md", "markdown"),
    ] {
        let language = syntax.language_for(Path::new(file)).unwrap();
        assert_eq!(language.name, name, "{file}");
    }
    assert!(syntax.language_for(Path::new("notes.txt")).is_none());
    assert!(syntax.language_for(Path::new("Makefile")).is_none());
}

#[test]
fn parsed_buffers_highlight_their_visible_range() {
    let text = "fn main() {\n    let s = \"hi\";\n}\n";
    let ed = editor(text, "main.rs");
    let mut syntax = Syntax::new();
    syntax.update(&ed);
    wait(&mut syntax);

    let buffer = ed.buffers().next().unwrap();
    let all = syntax.highlights(buffer.id(), buffer.text(), 0..text.len());
    assert!(captured(&all, 0..2).contains(&"keyword"), "{all:?}");
    assert!(
        captured(&all, 3..7)
            .iter()
            .any(|c| c.starts_with("function")),
        "{all:?}"
    );
    let string = text.find('"').unwrap();
    assert!(
        captured(&all, string..string + 4).contains(&"string"),
        "{all:?}"
    );

    // Only the requested range is queried.
    let first_line = syntax.highlights(buffer.id(), buffer.text(), 0..11);
    assert!(first_line.iter().all(|h| h.range.start < 11));
}

#[test]
fn unchanged_buffers_are_not_parsed_again() {
    let ed = editor("fn a() {}", "a.rs");
    let mut syntax = Syntax::new();
    syntax.update(&ed);
    wait(&mut syntax);
    syntax.update(&ed);
    assert!(
        syntax
            .results()
            .recv_timeout(Duration::from_millis(200))
            .is_err()
    );
}

#[test]
fn buffers_without_a_language_or_too_big_are_skipped() {
    let mut ed = editor("plain text", "notes.txt");
    ed.open("file", "fn big() {}", Some("big.rs".into()));
    let mut syntax = Syntax::new();
    syntax.max_bytes = 5;
    syntax.update(&ed);
    assert!(
        syntax
            .results()
            .recv_timeout(Duration::from_millis(200))
            .is_err()
    );
    for buffer in ed.buffers() {
        assert!(
            syntax
                .highlights(buffer.id(), buffer.text(), 0..100)
                .is_empty()
        );
    }
}

#[test]
fn buffers_without_files_highlight_in_the_language_they_are_given() {
    let mut ed = Editor::new(ClientId(1));
    ed.open("file", "", None);
    let preview = ed.create_buffer("preview", "fn main() {}");
    let mut syntax = Syntax::new();
    syntax.update(&ed);
    let text = ed.buffer(preview).text().clone();
    assert!(syntax.highlights(preview, &text, 0..12).is_empty());

    ed.set_language(preview, Some("rust".into()));
    syntax.update(&ed);
    wait(&mut syntax);
    let all = syntax.highlights(preview, &text, 0..12);
    assert!(captured(&all, 0..2).contains(&"keyword"), "{all:?}");

    // Switching to a language Greed doesn't know drops the highlights.
    ed.set_language(preview, Some("klingon".into()));
    syntax.update(&ed);
    assert!(syntax.highlights(preview, &text, 0..12).is_empty());
}

fn host(text: &str, language: Option<&str>) -> greed_core::luau::Host {
    let mut ed = Editor::new(ClientId(1));
    ed.open("file", text, None);
    let host = greed_core::luau::Host::new(ed).unwrap();
    if let Some(language) = language {
        host.eval(&format!(
            "require('@greed').view():buffer():set_language('{language}')"
        ))
        .unwrap();
    }
    host
}

fn eval(host: &greed_core::luau::Host, body: &str) -> String {
    host.eval(&format!(
        "(function() local greed = require('@greed') local b = greed.view():buffer() {body} end)()"
    ))
    .unwrap()
}

const RUST: &str = "fn add(a: i32, b: i32) -> i32 {\n    a + b\n}\n\nfn two() {}\n";

#[test]
fn plugins_walk_the_syntax_tree() {
    let h = host(RUST, Some("rust"));
    // The name of the first function.
    let name = eval(
        &h,
        "local n = b:node_at(3) return `{n.kind} {n.from} {n.to} {n.field} {n:text()}`",
    );
    assert_eq!(name, "identifier 3 6 name add");
    let up = eval(&h, "return b:node_at(3):parent().kind");
    assert_eq!(up, "function_item");
    let body = eval(&h, "return b:node_at(3):parent():child('body'):text()");
    assert_eq!(body, "{\n    a + b\n}");
    let params = eval(
        &h,
        "local ps = b:node_at(3):parent():child('parameters') \
         local out = {} for _, p in ps:named_children() do table.insert(out, p:text()) end \
         return `{#ps:children()} {table.concat(out, '|')}`",
    );
    assert_eq!(params, "5 a: i32|b: i32");
    let next = eval(
        &h,
        "local f = b:node_at(3):parent() return `{f:next():child('name'):text()} {f:prev()}`",
    );
    assert_eq!(next, "two nil");
    assert_eq!(eval(&h, "return b:tree().kind"), "source_file");
    assert_eq!(eval(&h, "return tostring(b:node_at(3))"), "(identifier)");
    // The same node found twice is equal.
    assert_eq!(
        eval(&h, "return tostring(b:node_at(3) == b:node_at(4))"),
        "true"
    );
}

#[test]
fn the_tree_follows_edits_right_away() {
    let h = host(RUST, Some("rust"));
    let kind = eval(
        &h,
        "b:edit(function(e) e:replace(0, 2, 'pub fn') end) \
         return `{b:node_at(0).kind} {b:node_at(7):text()}`",
    );
    assert_eq!(kind, "visibility_modifier add");
    let stale = eval(
        &h,
        "local n = b:node_at(7) b:edit(function(e) e:insert(0, ' ') end) \
         local ok, err = pcall(n.text, n) return tostring(err)",
    );
    assert!(stale.contains("changed since"), "{stale}");
}

#[test]
fn queries_return_their_captures_by_match() {
    let h = host(RUST, Some("rust"));
    let names = eval(
        &h,
        "local out = {} \
         for _, m in b:query('(function_item name: (identifier) @name) @fn') do \
           table.insert(out, `{m.name:text()}@{m.fn.from}`) end \
         return table.concat(out, ' ')",
    );
    assert_eq!(names, "add@0 two@45");
    let ranged = eval(&h, "return #b:query('(function_item) @fn', { from = 45 })");
    assert_eq!(ranged, "1");
    let predicate = eval(&h, "return #b:query('((identifier) @id (#eq? @id \"b\"))')");
    assert_eq!(predicate, "2");
    let bad = eval(
        &h,
        "local ok, err = pcall(b.query, b, '(no_such_node) @x') return tostring(err)",
    );
    assert!(bad.contains("query"), "{bad}");
}

#[test]
fn buffers_without_a_grammar_have_no_tree() {
    let h = host("plain text", None);
    assert_eq!(
        eval(
            &h,
            "return `{b:tree()} {b:node_at(0)} {#b:query('(x) @y')}`"
        ),
        "nil nil 0"
    );
    let unknown = host("plain text", Some("klingon"));
    assert_eq!(eval(&unknown, "return tostring(b:tree())"), "nil");
}

#[test]
fn a_highlights_query_set_replaces_the_grammars_own() {
    let text = "fn main() {}";
    let ed = editor(text, "main.rs");
    let mut syntax = Syntax::new();
    syntax.update(&ed);
    wait(&mut syntax);
    let buffer = ed.buffers().next().unwrap();
    let all = |syntax: &Syntax| syntax.highlights(buffer.id(), buffer.text(), 0..text.len());

    syntax
        .set_query("rust", "highlights", Some("\"fn\" @custom.fn".into()))
        .unwrap();
    assert_eq!(captured(&all(&syntax), 0..2), ["custom.fn"]);
    assert_eq!(
        syntax.query_source("rust", "highlights").as_deref(),
        Some("\"fn\" @custom.fn")
    );

    // A query the grammar can't compile is refused, and the last one stays.
    let err = syntax
        .set_query("rust", "highlights", Some("(no_such_node) @x".into()))
        .unwrap_err();
    assert!(err.contains("no_such_node"), "{err}");
    assert_eq!(captured(&all(&syntax), 0..2), ["custom.fn"]);

    syntax.set_query("rust", "highlights", None).unwrap();
    assert!(captured(&all(&syntax), 0..2).contains(&"keyword"));

    // Languages without a grammar keep their queries for plugins to read.
    syntax
        .set_query("klingon", "textobjects", Some("anything".into()))
        .unwrap();
    assert_eq!(
        syntax.query_source("klingon", "textobjects").as_deref(),
        Some("anything")
    );
}

#[test]
fn code_blocks_and_inline_text_in_markdown_are_highlighted_in_their_own_language() {
    let text = "# Title\n\nSome *emphasis* here.\n\n```rust\nfn main() {}\n```\n\n```klingon\nqapla\n```\n";
    let ed = editor(text, "README.md");
    let mut syntax = Syntax::new();
    syntax.update(&ed);
    wait(&mut syntax);
    let buffer = ed.buffers().next().unwrap();
    let all = syntax.highlights(buffer.id(), buffer.text(), 0..text.len());

    let fn_at = text.find("fn main").unwrap();
    assert!(
        captured(&all, fn_at..fn_at + 2).contains(&"keyword"),
        "Rust inside the code block: {all:?}"
    );
    let emphasis = text.find("*emphasis*").unwrap();
    assert!(
        captured(&all, emphasis..emphasis + "*emphasis*".len()).contains(&"text.emphasis"),
        "Markdown's inline text: {all:?}"
    );
    // A language Greed has no grammar for is left as it is.
    let klingon = text.find("qapla").unwrap();
    assert!(
        all.iter()
            .all(|h| !h.range.contains(&klingon) || !h.capture.starts_with("keyword"))
    );

    // An injections query set in place of the grammar's own is used, here
    // one that injects nothing.
    syntax
        .set_query("markdown", "injections", Some(String::new()))
        .unwrap();
    syntax.update(&ed);
    wait(&mut syntax);
    let all = syntax.highlights(buffer.id(), buffer.text(), 0..text.len());
    assert!(
        !captured(&all, fn_at..fn_at + 2).contains(&"keyword"),
        "{all:?}"
    );
}

#[test]
fn plain_text_is_left_out_of_the_buffers_own_parse() {
    // Tool rows in a transcript, with Markdown between them: a `~` in each
    // would strike through what's between, were they Markdown.
    let text = "  ✓ cd ~/one\nI said this.\n  ✓ TMPDIR=~/two cargo test\n";
    let mut ed = editor(text, "transcript.md");
    let id = ed.buffers().next().unwrap().id();
    let said = text.find("said").unwrap();
    let struck = |syntax: &mut Syntax, ed: &Editor| {
        let buffer = ed.find_buffer(id).unwrap();
        syntax
            .highlights(id, buffer.text(), 0..text.len())
            .iter()
            .any(|h| h.range.contains(&said) && &*h.capture == "markup.strikethrough")
    };
    let mut syntax = Syntax::new();
    // Greed's own, which knows strikethrough.
    let inline =
        include_str!("../../../runtime/plugins/languages/queries/markdown_inline/highlights.scm");
    syntax
        .set_query("markdown_inline", "highlights", Some(inline.to_owned()))
        .unwrap();
    syntax.update(&ed);
    wait(&mut syntax);
    assert!(struck(&mut syntax, &ed), "as Markdown, the `~`s strike it");

    let line = |n: usize| {
        let start: usize = text.split('\n').take(n).map(|l| l.len() + 1).sum();
        start..start + text.split('\n').nth(n).unwrap().len()
    };
    let plain = |range| greed_core::Mark {
        range,
        style: "text".into(),
        plain: true,
        ..Default::default()
    };
    ed.decorate(id, "rows", vec![plain(line(0)), plain(line(2))]);
    syntax.update(&ed);
    wait(&mut syntax);
    assert!(!struck(&mut syntax, &ed), "the tool rows aren't Markdown");

    // The marks move with an edit before them, and what they leave out too.
    let view = ed.focus();
    edit(&mut ed, view, &[(0, 0, "Hi.\n")]);
    syntax.update(&ed);
    wait(&mut syntax);
    let buffer = ed.find_buffer(id).unwrap();
    let moved = said + 4;
    assert!(
        !syntax
            .highlights(id, buffer.text(), 0..buffer.text().len_bytes())
            .iter()
            .any(|h| h.range.contains(&moved) && &*h.capture == "markup.strikethrough"),
        "after an edit before them too"
    );
    edit(&mut ed, view, &[(0, 4, "")]);
    syntax.update(&ed);
    wait(&mut syntax);

    // Taking the marks away makes them Markdown again, with no edit.
    ed.decorate(id, "rows", Vec::new());
    syntax.update(&ed);
    wait(&mut syntax);
    assert!(struck(&mut syntax, &ed));
}

#[test]
fn a_mark_highlights_its_text_as_the_language_it_names() {
    let text =
        "Bash  if true; then echo hi; fi\n\nNix  { buildPhase = ''if true; then make; fi''; }\n";
    let mut ed = editor(text, "transcript.md");
    let id = ed.buffers().next().unwrap().id();
    let span = |from: &str, to: &str| text.find(from).unwrap()..text.find(to).unwrap() + to.len();
    let mark = |range, language: &str| greed_core::Mark {
        range,
        style: "none".into(),
        language: Some(language.into()),
        ..Default::default()
    };
    let mut syntax = Syntax::new();
    syntax.update(&ed);
    wait(&mut syntax);
    let buffer = ed.find_buffer(id).unwrap();
    let all = syntax.highlights(id, buffer.text(), 0..text.len());
    let if_at = text.find("if").unwrap();
    assert!(
        !captured(&all, if_at..if_at + 2).contains(&"keyword"),
        "no mark, no Bash: {all:?}"
    );

    ed.decorate(
        id,
        "tools",
        vec![
            mark(span("if true", "hi; fi"), "bash"),
            mark(span("{ build", "; }"), "nix"),
        ],
    );
    syntax.update(&ed);
    wait(&mut syntax);
    let buffer = ed.find_buffer(id).unwrap();
    let all = syntax.highlights(id, buffer.text(), 0..text.len());
    assert!(
        captured(&all, if_at..if_at + 2).contains(&"keyword"),
        "the marked command is Bash: {all:?}"
    );
    let phase = text.rfind("if").unwrap();
    assert!(
        captured(&all, phase..phase + 2).contains(&"keyword"),
        "the build phase inside the marked Nix is Bash too: {all:?}"
    );

    // Taking the marks away takes their languages away, with no edit.
    ed.decorate(id, "tools", Vec::new());
    syntax.update(&ed);
    wait(&mut syntax);
    let buffer = ed.find_buffer(id).unwrap();
    let all = syntax.highlights(id, buffer.text(), 0..text.len());
    assert!(!captured(&all, if_at..if_at + 2).contains(&"keyword"));
}

#[test]
fn a_mark_highlights_its_language_in_a_buffer_of_no_language() {
    let text = "what ran:\nif true; then echo hi; fi\n";
    let mut ed = editor(text, "output.txt");
    let id = ed.buffers().next().unwrap().id();
    assert!(ed.find_buffer(id).unwrap().language().is_none());
    let mut syntax = Syntax::new();
    let from = text.find("if").unwrap();
    ed.decorate(
        id,
        "ui",
        vec![greed_core::Mark {
            range: from..text.len(),
            style: "none".into(),
            language: Some("bash".into()),
            ..Default::default()
        }],
    );
    syntax.update(&ed);
    wait(&mut syntax);
    let buffer = ed.find_buffer(id).unwrap();
    let all = syntax.highlights(id, buffer.text(), 0..text.len());
    assert!(
        captured(&all, from..from + 2).contains(&"keyword"),
        "the marked text is Bash: {all:?}"
    );
    assert!(
        all.iter().all(|h| h.range.start >= from),
        "the rest has no language to colour it: {all:?}"
    );
    assert!(syntax.tree(buffer).is_none(), "nor a tree of its own");
}

#[test]
fn rust_macro_bodies_are_highlighted_as_rust() {
    let text = "fn f() { println!(\"{}\", 1 + 2); }";
    let ed = editor(text, "a.rs");
    let mut syntax = Syntax::new();
    syntax.update(&ed);
    wait(&mut syntax);
    let buffer = ed.buffers().next().unwrap();
    let all = syntax.highlights(buffer.id(), buffer.text(), 0..text.len());
    let one = text.find('1').unwrap();
    assert!(
        captured(&all, one..one + 1)
            .iter()
            .any(|c| c.starts_with("constant") || c.starts_with("number")),
        "{all:?}"
    );
}

#[test]
fn queries_for_languages_no_buffer_is_in_compile_when_one_opens() {
    let mut syntax = Syntax::new();
    // Nothing is in Python yet, so a broken query isn't noticed now.
    syntax
        .set_query("python", "highlights", Some("(no_such_node) @x".into()))
        .unwrap();
    let text = "def f(): pass";
    let ed = editor(text, "a.py");
    syntax.update(&ed);
    wait(&mut syntax);
    let problems = syntax.take_problems();
    assert_eq!(problems.len(), 1, "{problems:?}");
    assert!(problems[0].contains("python highlights"), "{problems:?}");
    // The grammar's own query is used instead.
    let buffer = ed.buffers().next().unwrap();
    let all = syntax.highlights(buffer.id(), buffer.text(), 0..text.len());
    assert!(captured(&all, 0..3).contains(&"keyword"), "{all:?}");

    // One that compiles is used once a buffer needs it.
    let mut syntax = Syntax::new();
    syntax
        .set_query("python", "highlights", Some("\"def\" @custom".into()))
        .unwrap();
    syntax.update(&ed);
    wait(&mut syntax);
    assert!(syntax.take_problems().is_empty());
    let all = syntax.highlights(buffer.id(), buffer.text(), 0..text.len());
    assert_eq!(captured(&all, 0..3), ["custom"]);
}

#[test]
fn grammars_load_from_webassembly_and_parse_like_built_in_ones() {
    let wasm = std::fs::read(
        Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/samples/tree-sitter-json.wasm"),
    )
    .unwrap();
    let mut syntax = Syntax::new();
    // A query set before the grammar arrives is used once it does.
    syntax
        .set_query(
            "jsonish",
            "highlights",
            Some("(number) @constant.numeric".into()),
        )
        .unwrap();
    assert!(syntax.load_grammar("jsonish", "json", b"not wasm").is_err());
    syntax.load_grammar("jsonish", "json", &wasm).unwrap();
    assert!(syntax.names().contains(&"jsonish"));

    let text = "{\"a\": 42}";
    let mut ed = Editor::new(ClientId(1));
    let buffer = ed.create_buffer("file", text);
    ed.set_language(buffer, Some("jsonish".into()));
    syntax.update(&ed);
    wait(&mut syntax);
    let all = syntax.highlights(buffer, ed.buffer(buffer).text(), 0..text.len());
    let at = text.find("42").unwrap();
    assert_eq!(captured(&all, at..at + 2), ["constant.numeric"], "{all:?}");
}

/// Highlights of a buffer in `language` with `text`, after one parse.
fn highlights_as(
    ed: &mut Editor,
    syntax: &mut Syntax,
    language: &str,
    text: &str,
) -> Vec<Highlight> {
    let buffer = ed.create_buffer("file", text);
    ed.set_language(buffer, Some(language.into()));
    syntax.update(ed);
    wait(syntax);
    syntax.highlights(buffer, ed.buffer(buffer).text(), 0..text.len())
}

#[test]
fn a_language_can_use_another_ones_grammar_and_queries() {
    let mut ed = Editor::new(ClientId(1));
    let mut syntax = Syntax::new();
    assert!(syntax.share_grammar("starlark", "klingon").is_err());
    syntax
        .set_query("python", "highlights", Some("\"def\" @custom".into()))
        .unwrap();
    syntax
        .set_query("python", "folds", Some("(block) @fold".into()))
        .unwrap();
    syntax.share_grammar("starlark", "python").unwrap();
    assert!(syntax.names().contains(&"starlark"));

    // Python's queries, as long as it has none of its own.
    let text = "def f():\n    pass\n";
    let all = highlights_as(&mut ed, &mut syntax, "starlark", text);
    assert_eq!(captured(&all, 0..3), ["custom"], "{all:?}");
    assert_eq!(
        syntax.query_source("starlark", "folds").as_deref(),
        Some("(block) @fold")
    );

    // Python's changing reaches it too.
    syntax
        .set_query("python", "highlights", Some("\"def\" @changed".into()))
        .unwrap();
    let all = highlights_as(&mut ed, &mut syntax, "starlark", text);
    assert_eq!(captured(&all, 0..3), ["changed"], "{all:?}");

    // Its own come first, and leave Python's alone.
    syntax
        .set_query("starlark", "highlights", Some("\"def\" @own".into()))
        .unwrap();
    let all = highlights_as(&mut ed, &mut syntax, "starlark", text);
    assert_eq!(captured(&all, 0..3), ["own"], "{all:?}");
    let all = highlights_as(&mut ed, &mut syntax, "python", text);
    assert_eq!(captured(&all, 0..3), ["changed"], "{all:?}");
}

/// A file big enough that parsing it again takes a while.
const LINE: &str = "fn f() { let x = 1; }\n";
const LINES: usize = 20_000;

/// Checks that the `fn` on each of `lines` is highlighted as a keyword
/// where it is in the buffer's text now.
fn assert_fn_keywords(syntax: &Syntax, ed: &Editor, buffer: greed_core::BufferId, lines: &[usize]) {
    let text = ed.buffer(buffer).text();
    for &line in lines {
        let start = text.line_to_byte(line);
        let end = text.line_to_byte(line + 1);
        let at = start + text.byte_slice(start..end).to_string().find("fn").unwrap();
        let found = syntax.highlights(buffer, text, start..end);
        assert!(
            captured(&found, at..at + 2).contains(&"keyword"),
            "line {line}, fn at {at}: {found:?}"
        );
    }
}

fn big_rust() -> (Editor, greed_core::BufferId, greed_core::ViewId, Syntax) {
    let mut ed = Editor::new(ClientId(1));
    let (buffer, view) = ed.open("file", &LINE.repeat(LINES), Some("big.rs".into()));
    let mut syntax = Syntax::new();
    // Every parse on the editor's thread is out of time at once.
    syntax.in_time = Duration::ZERO;
    syntax.update(&ed);
    wait(&mut syntax);
    (ed, buffer, view, syntax)
}

fn edit(ed: &mut Editor, view: greed_core::ViewId, changes: &[(usize, usize, &str)]) {
    let len = ed.buffer(ed.view(view).buffer).text().len_bytes();
    let changes = greed_text::ChangeSet::from_changes(
        len,
        changes
            .iter()
            .map(|&(from, to, text)| (from, to, Some(text))),
    )
    .unwrap();
    ed.apply(
        view,
        changes,
        greed_text::Author::User(ClientId(1)),
        None,
        None,
    )
    .unwrap();
}

/// After an edit, the highlights follow the text at once, from the tree
/// before it with the edit applied; a plugin asking for the tree gets that
/// tree too when parsing again runs out of time; and the worker's new parse
/// replaces it after.
fn check_edit(
    ed: &mut Editor,
    view: greed_core::ViewId,
    syntax: &mut Syntax,
    change: impl FnOnce(&mut Editor),
    lines: &[usize],
) {
    let buffer = ed.view(view).buffer;
    change(ed);
    syntax.update(ed);
    assert_fn_keywords(syntax, ed, buffer, lines);
    let (_, tree) = syntax
        .tree(ed.buffer(buffer))
        .expect("a tree right after the edit");
    assert_eq!(
        tree.root_node().end_byte(),
        ed.buffer(buffer).text().len_bytes()
    );
    assert_fn_keywords(syntax, ed, buffer, lines);
    wait(syntax);
    syntax.update(ed);
    assert_fn_keywords(syntax, ed, buffer, lines);
}

#[test]
fn highlights_follow_edits_while_the_buffer_is_parsed_again() {
    let (mut ed, buffer, view, mut syntax) = big_rust();
    let (mid, last) = (LINES / 2, LINES - 1);
    assert_fn_keywords(&syntax, &ed, buffer, &[0, mid, last]);

    // At the start, in the middle and at the end.
    check_edit(
        &mut ed,
        view,
        &mut syntax,
        |ed| edit(ed, view, &[(0, 0, "  ")]),
        &[0, 1, mid, last],
    );
    let middle = ed.buffer(buffer).text().line_to_byte(mid);
    check_edit(
        &mut ed,
        view,
        &mut syntax,
        |ed| edit(ed, view, &[(middle, middle, "\n\n    ")]),
        &[0, mid - 1, mid + 2, last + 2],
    );
    let end = ed.buffer(buffer).text().len_bytes();
    check_edit(
        &mut ed,
        view,
        &mut syntax,
        |ed| edit(ed, view, &[(end, end, "fn g() {}\n")]),
        &[0, mid + 2, last + 2],
    );
    // The new function has its highlights once the new tree is in.
    assert_fn_keywords(&syntax, &ed, buffer, &[last + 3]);

    // Several cursors: two spaces before every thousandth line.
    let text = ed.buffer(buffer).text().clone();
    let starts: Vec<usize> = (0..LINES)
        .step_by(1000)
        .map(|l| text.line_to_byte(l))
        .collect();
    let changes: Vec<(usize, usize, &str)> = starts.iter().map(|&at| (at, at, "  ")).collect();
    check_edit(
        &mut ed,
        view,
        &mut syntax,
        |ed| edit(ed, view, &changes),
        &[0, 999, 1000, 1001, mid + 2, last + 2],
    );

    // Undo takes each back, and the highlights go back with the text.
    for lines in [
        &[0, 1000, mid + 2, last + 3][..],
        &[0, mid + 2, last + 2],
        &[0, mid, last],
    ] {
        check_edit(
            &mut ed,
            view,
            &mut syntax,
            |ed| assert!(ed.undo(view).unwrap()),
            lines,
        );
    }
}

#[test]
fn a_parse_that_runs_out_of_time_keeps_the_tree_before_with_the_edit_applied() {
    let (mut ed, buffer, view, mut syntax) = big_rust();
    let mid = LINES / 2;
    // Every function moves into another one, so none of the tree before
    // can be reused: more than parsing again can do in no time at all.
    let end = ed.buffer(buffer).text().len_bytes();
    edit(
        &mut ed,
        view,
        &[(0, 0, "fn outer() {\n"), (end, end, "}\n")],
    );
    syntax.update(&ed);
    let (_, tree) = syntax
        .tree(ed.buffer(buffer))
        .expect("the tree before, edited");
    assert_eq!(
        tree.root_node().end_byte(),
        ed.buffer(buffer).text().len_bytes()
    );
    assert_eq!(tree.root_node().named_child_count(), LINES);
    assert_fn_keywords(&syntax, &ed, buffer, &[1, mid, LINES]);

    // The new tree, parsed in the background, comes after.
    wait(&mut syntax);
    syntax.update(&ed);
    let (_, tree) = syntax.tree(ed.buffer(buffer)).unwrap();
    assert_eq!(tree.root_node().named_child_count(), 1);
    assert_fn_keywords(&syntax, &ed, buffer, &[0, 1, mid, LINES]);
}

#[test]
fn the_tree_as_parsed_stands_in_after_an_edit_without_parsing_again() {
    let mut ed = Editor::new(ClientId(1));
    let (buffer, view) = ed.open("file", "fn a() {}\n", Some("t.rs".into()));
    let mut syntax = Syntax::new();
    assert!(
        syntax.parsed_tree(ed.buffer(buffer)).is_none(),
        "nothing before a first parse"
    );
    syntax.update(&ed);
    wait(&mut syntax);
    let len = ed.buffer(buffer).text().len_bytes();
    edit(&mut ed, view, &[(len, len, "fn b() {}\n")]);
    let (_, tree) = syntax.parsed_tree(ed.buffer(buffer)).unwrap();
    assert!(
        tree.root_node().has_changes(),
        "the tree before, told about the edit"
    );
    assert_eq!(tree.root_node().named_child_count(), 1);
    syntax.update(&ed);
    wait(&mut syntax);
    let (_, tree) = syntax.parsed_tree(ed.buffer(buffer)).unwrap();
    assert!(!tree.root_node().has_changes());
    assert_eq!(
        tree.root_node().named_child_count(),
        2,
        "the worker's parse"
    );
}

#[test]
fn a_marked_language_leaves_out_what_marks_draw_plain_like_a_box_border() {
    let text = "│ if true; then │\n│   echo hi     │\n│ fi            │\n";
    let mut ed = editor(text, "output.txt");
    let id = ed.buffers().next().unwrap().id();
    let mut marks = vec![greed_core::Mark {
        range: 0..text.len(),
        style: "none".into(),
        language: Some("bash".into()),
        ..Default::default()
    }];
    // Each row's "│ " and its padding up to " │", as a box draws them.
    let mut at = 0;
    for line in text.split_inclusive('\n') {
        let left = "│ ".len();
        let right = line
            .trim_end_matches('\n')
            .trim_end_matches('│')
            .trim_end()
            .len();
        for range in [at..at + left, at + right..at + line.len() - 1] {
            marks.push(greed_core::Mark {
                range,
                style: "none".into(),
                plain: true,
                ..Default::default()
            });
        }
        at += line.len();
    }
    ed.decorate(id, "ui", marks);
    let mut syntax = Syntax::new();
    syntax.update(&ed);
    wait(&mut syntax);
    let buffer = ed.find_buffer(id).unwrap();
    let all = syntax.highlights(id, buffer.text(), 0..text.len());
    let at_if = text.find("if").unwrap();
    let at_fi = text.find("fi").unwrap();
    assert!(
        captured(&all, at_if..at_if + 2).contains(&"keyword"),
        "the box's border isn't in what's parsed: {all:?}"
    );
    assert!(
        captured(&all, at_fi..at_fi + 2).contains(&"keyword"),
        "{all:?}"
    );
}
