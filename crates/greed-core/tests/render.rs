use greed_core::render::grid::screen_rows;
use greed_core::render::{
    CellWidth, Decorations, Frame, Plain, Position, Renderer, Role, Row, Size, Span, Status,
    StatusLine, Surface, SurfaceId, Tag,
};
use greed_core::{Editor, Scroll, parse_marked};
use greed_text::{ClientId, Selection};

fn editor(marked: &str) -> Editor {
    let (text, selection) = parse_marked(marked).unwrap();
    let mut ed = Editor::new(ClientId(1));
    let (_, view) = ed.open("file", &text, Some("notes.md".into()));
    ed.view_mut(view).selection = selection;
    ed
}

fn frame(ed: &mut Editor, width: u16, height: u16) -> Frame {
    Renderer::new(CellWidth).frame(
        ed,
        Size { width, height },
        &Status::Default { message: None },
        &Plain,
    )
}

/// The text of each row of the panes and tab line, as one row per screen
/// row (see `screen_rows`), without the status line.
fn rows(frame: &Frame) -> Vec<String> {
    let mut rows = screen_rows(frame);
    rows.pop();
    rows.iter().map(Row::text).collect()
}

/// The status line.
fn status(frame: &Frame) -> &Row {
    &frame.surface(SurfaceId::Status).unwrap().rows[0]
}

/// The surfaces with roles `role` picks, bottom first.
fn having(frame: &Frame, role: fn(&Role) -> bool) -> Vec<&Surface> {
    frame.surfaces.iter().filter(|s| role(&s.role)).collect()
}

fn floats(frame: &Frame) -> Vec<&Surface> {
    having(frame, |r| matches!(r, Role::Float { .. }))
}

fn panels(frame: &Frame) -> Vec<&Surface> {
    having(frame, |r| matches!(r, Role::Panel { .. }))
}

/// The one pane's rect: where the main view goes.
fn main_rect(frame: &Frame) -> greed_core::render::Rect {
    let panes = having(frame, |r| matches!(r, Role::Pane { .. }));
    assert_eq!(panes.len(), 1);
    panes[0].rect
}

/// The text of every span in the panes, tab line and status line carrying
/// `tag`.
fn tagged(frame: &Frame, tag: &Tag) -> Vec<String> {
    screen_rows(frame)
        .iter()
        .flat_map(|r| &r.spans)
        .filter(|s| s.tags.contains(tag))
        .map(|s| s.text.clone())
        .collect()
}

#[test]
fn lines_get_numbers_and_empty_rows_stay_empty() {
    let mut ed = editor("|hello\nworld");
    let f = frame(&mut ed, 20, 4);
    assert_eq!(rows(&f), ["1 hello", "2 world", ""]);
    assert_eq!(tagged(&f, &Tag::GUTTER), ["1 ", "2 "]);
}

#[test]
fn the_gutter_fits_the_largest_line_number() {
    let text = (1..=10)
        .map(|n| n.to_string())
        .collect::<Vec<_>>()
        .join("\n");
    let mut ed = editor(&format!("|{text}"));
    let f = frame(&mut ed, 20, 11);
    assert_eq!(rows(&f)[0], " 1 1");
    assert_eq!(rows(&f)[9], "10 10");
}

#[test]
fn long_lines_wrap_at_word_boundaries() {
    let mut ed = editor("|the quick brown fox\nend");
    let f = frame(&mut ed, 12, 5);
    assert_eq!(rows(&f), ["1 the quick ", "  brown fox", "2 end", ""]);
}

#[test]
fn wrapped_rows_line_up_under_the_lines_indent() {
    let mut ed = editor("|  the quick brown fox\nend");
    let f = frame(&mut ed, 14, 5);
    assert_eq!(rows(&f), ["1   the quick ", "    brown fox", "2 end", ""]);
    // The cursor at the line's start shows there once, not on the copies.
    assert_eq!(f.cursor, Some(Position { col: 2, row: 0 }));
    // An indent past half the row is dropped, so the text keeps its room.
    let mut deep = editor("|          one two three four");
    let f = frame(&mut deep, 18, 4);
    assert_eq!(rows(&f), ["1           one ", "  two three four", ""]);
}

#[test]
fn a_bar_over_a_lines_indent_shows_on_each_of_its_rows() {
    use greed_core::Mark;
    let mut ed = editor("|  the quick brown fox\n  short");
    let buffer = ed.view(ed.focus()).buffer;
    let bar = |at: usize| Mark {
        range: at..at + 1,
        style: "agent.bar".into(),
        text: Some("▍".into()),
        overlay: true,
        ..Mark::default()
    };
    ed.decorate(buffer, "bar", vec![bar(0), bar(22)]);
    let f = frame(&mut ed, 14, 6);
    assert_eq!(
        rows(&f),
        ["1 ▍ the quick ", "  ▍ brown fox", "2 ▍ short", "", ""]
    );
}

#[test]
fn a_marks_wrapped_text_starts_each_row_its_line_wraps_onto() {
    use greed_core::Mark;
    let mut ed = editor("|the quick brown fox\nshort");
    let buffer = ed.view(ed.focus()).buffer;
    let bar = |at: usize, wrapped: bool| Mark {
        range: at..at,
        style: "agent.bar".into(),
        text: Some("▎ ".into()),
        wrapped,
        ..Mark::default()
    };
    ed.decorate(buffer, "bar", vec![bar(0, true), bar(20, true)]);
    let f = frame(&mut ed, 14, 6);
    assert_eq!(
        rows(&f),
        ["1 ▎ the quick ", "  ▎ brown fox", "2 ▎ short", "", ""]
    );
    assert_eq!(tagged(&f, &Tag::from("agent.bar")).len(), 3);
    // The cursor stays on the text, never on a copy.
    assert_eq!(f.cursor, Some(Position { col: 4, row: 0 }));
    // Without it, the text shows once and the row starts at the edge.
    ed.decorate(buffer, "bar", vec![bar(0, false)]);
    let f = frame(&mut ed, 14, 6);
    assert_eq!(rows(&f)[..2], ["1 ▎ the quick ", "  brown fox"]);
}

#[test]
fn a_click_on_a_wrapped_rows_indent_goes_to_its_first_character() {
    let mut ed = editor("|  the quick brown fox");
    let renderer = Renderer::new(CellWidth);
    renderer.frame(
        &mut ed,
        Size {
            width: 12,
            height: 4,
        },
        &Status::Default { message: None },
        &Plain,
    );
    let view = ed.focus();
    // Beside the line numbers the text is 10 cells wide, so row 1 is
    // "  quick ": its indent is a copy of the line's, and "quick" is at 6.
    assert_eq!(renderer.byte_at(&ed, view, 0, 1), Some(6));
    assert_eq!(renderer.byte_at(&ed, view, 3, 1), Some(7));
}

#[test]
fn words_longer_than_the_row_break_anywhere() {
    let mut ed = editor("|abcdefghijkl");
    let f = frame(&mut ed, 7, 4);
    assert_eq!(rows(&f), ["1 abcde", "  fghij", "  kl"]);
}

#[test]
fn wide_characters_and_tabs_take_their_width() {
    let mut ed = editor("|\tx\n日本語");
    let f = frame(&mut ed, 7, 4);
    assert_eq!(rows(&f), ["1     x", "2 日本", "  語"]);
}

#[test]
fn selections_and_cursors_are_tagged() {
    let mut ed = editor("^hello| wo|rld");
    let f = frame(&mut ed, 20, 2);
    assert_eq!(tagged(&f, &Tag::SELECTION), ["hello"]);
    assert_eq!(tagged(&f, &Tag::CURSOR), ["r"]);
    // A block cursor sits on the selection's last character, as in Helix.
    assert_eq!(f.cursor, Some(Position { col: 6, row: 0 }));
}

#[test]
fn a_bar_cursor_sits_between_characters_and_shows_only_on_cursors() {
    let mut ed = editor("^hello| ^wo|rld");
    ed.set_cursor_shape("helix", greed_core::CursorShape::Bar);
    let f = frame(&mut ed, 20, 2);
    assert_eq!(f.cursor, Some(Position { col: 7, row: 0 }));
    assert!(
        tagged(&f, &Tag::CURSOR).is_empty(),
        "no cursors drawn on selections"
    );
    ed.set_cursor_shape("helix", greed_core::CursorShape::Block);
    let f = frame(&mut ed, 20, 2);
    assert_eq!(
        tagged(&f, &Tag::CURSOR),
        ["o"],
        "each selection shows its cursor"
    );
}

#[test]
fn a_cursor_at_the_end_of_a_line_sits_after_it() {
    let mut ed = editor("ab|\ncd");
    let f = frame(&mut ed, 20, 3);
    assert_eq!(f.cursor, Some(Position { col: 4, row: 0 }));
    assert_eq!(rows(&f), ["1 ab", "2 cd"]);
}

#[test]
fn the_view_scrolls_to_keep_the_cursor_visible() {
    let text: Vec<String> = (0..50).map(|n| format!("line {n}")).collect();
    let mut ed = editor(&format!("|{}", text.join("\n")));
    let view = ed.focus();
    let end = ed.buffer(ed.view(view).buffer).text().len_bytes();
    ed.view_mut(view).selection = greed_text::Selection::point(end);

    let f = frame(&mut ed, 20, 5);
    assert_eq!(
        rows(&f),
        [
            "46 line 45",
            "47 line 46",
            "48 line 47",
            "49 line 48",
            "50 line 49"
        ][1..]
    );
    assert_eq!(ed.view(view).scroll, Scroll { line: 46, row: 0 });
    assert_eq!(f.cursor, Some(Position { col: 10, row: 3 }));

    ed.view_mut(view).selection = greed_text::Selection::point(0);
    let f = frame(&mut ed, 20, 5);
    assert_eq!(rows(&f)[0], " 1 line 0");
    assert_eq!(ed.view(view).scroll, Scroll::default());
}

#[test]
fn at_the_end_the_view_fills_rows_its_buffer_gave_up_and_elsewhere_stays() {
    let text: Vec<String> = (0..50).map(|n| format!("line {n}")).collect();
    let mut ed = editor(&format!("|{}", text.join("\n")));
    let view = ed.focus();
    let len = |ed: &Editor| ed.buffer(ed.view(view).buffer).text().len_bytes();
    let line_start =
        |ed: &Editor, line: usize| ed.buffer(ed.view(view).buffer).text().line_to_byte(line);
    // The lines from `first` on go, as a box around a prompt gets shorter.
    let cut = |ed: &mut Editor, first: usize| {
        let (from, to) = (line_start(ed, first) - 1, len(ed));
        let changes =
            greed_text::ChangeSet::from_changes(len(ed), [(from, to, None::<&str>)]).unwrap();
        ed.apply(
            view,
            changes,
            greed_text::Author::User(ClientId(1)),
            None,
            None,
        )
        .unwrap();
    };

    ed.view_mut(view).selection = Selection::point(len(&ed));
    frame(&mut ed, 20, 5);
    assert_eq!(ed.view(view).scroll.line, 46);
    cut(&mut ed, 47);
    let f = frame(&mut ed, 20, 5);
    assert_eq!(ed.view(view).scroll.line, 43, "the end back at the bottom");
    assert_eq!(rows(&f).last().map(String::as_str), Some("47 line 46"));

    // With the cursor up in the text, the view stays where it is.
    let mut ed = editor(&format!("|{}", text.join("\n")));
    assert_eq!(ed.focus(), view, "the closures above name this view");
    ed.view_mut(view).selection = Selection::point(len(&ed));
    frame(&mut ed, 20, 5);
    ed.view_mut(view).selection = Selection::point(line_start(&ed, 47));
    cut(&mut ed, 49);
    frame(&mut ed, 20, 5);
    assert_eq!(
        ed.view(view).scroll.line,
        46,
        "empty below the end, as it was"
    );
}

#[test]
fn a_buffer_at_the_bottom_sits_on_its_views_edge_until_it_fills_them() {
    let mut ed = editor("one\ntwo\nthree|");
    let view = ed.focus();
    let buffer = ed.view(view).buffer;
    let f = frame(&mut ed, 20, 6);
    assert_eq!(
        rows(&f),
        ["1 one", "2 two", "3 three", "", ""],
        "from the top as usual"
    );

    ed.set_at_bottom(buffer, true);
    let f = frame(&mut ed, 20, 6);
    let mut want = vec![String::new(); 2];
    want.extend(["1 one", "2 two", "3 three"].map(String::from));
    assert_eq!(rows(&f), want, "the empty rows above it");
    assert_eq!(f.cursor, Some(Position { col: 7, row: 4 }));
    // Its view is the rows it's drawn in, so the mouse finds its text there.
    assert_eq!(ed.view(view).area.map(|a| a.y), Some(2));

    let text: Vec<String> = (0..10).map(|n| format!("line {n}")).collect();
    let mut ed = editor(&format!("{}|", text.join("\n")));
    let buffer = ed.view(ed.focus()).buffer;
    ed.set_at_bottom(buffer, true);
    let f = frame(&mut ed, 20, 6);
    assert_eq!(
        rows(&f)[0],
        " 6 line 5",
        "taller than the view, it fills it"
    );

    // Scrolled past its end, as by the wheel, with the cursor up in it: its
    // end stays on the bottom edge. Scrolled up, it stays where it was put.
    let view = ed.focus();
    let line_8 = ed.buffer(buffer).text().line_to_byte(8);
    ed.view_mut(view).selection = Selection::point(line_8);
    ed.view_mut(view).scroll = Scroll { line: 8, row: 0 };
    let f = frame(&mut ed, 20, 6);
    assert_eq!(rows(&f).last().unwrap(), "10 line 9", "{:?}", rows(&f));
    assert_eq!(rows(&f)[0], " 6 line 5");
    ed.view_mut(view).selection = Selection::point(ed.buffer(buffer).text().line_to_byte(3));
    ed.view_mut(view).scroll = Scroll { line: 2, row: 0 };
    let f = frame(&mut ed, 20, 6);
    assert_eq!(rows(&f)[0], " 3 line 2");

    // Any other buffer may still scroll past its end.
    ed.set_at_bottom(buffer, false);
    ed.view_mut(view).selection = Selection::point(line_8);
    ed.view_mut(view).scroll = Scroll { line: 8, row: 0 };
    let f = frame(&mut ed, 20, 6);
    assert_eq!(rows(&f)[0], " 9 line 8");
}

#[test]
fn pinned_lines_stay_at_the_bottom_while_the_rest_scrolls_above_them() {
    let text: Vec<String> = (0..10).map(|n| format!("line {n}")).collect();
    let mut ed = editor(&format!("{}|", text.join("\n")));
    let view = ed.focus();
    let buffer = ed.view(view).buffer;
    let line_start = |ed: &Editor, line: usize| ed.buffer(buffer).text().line_to_byte(line);
    ed.set_pinned(buffer, 2);
    // Text inserted at `at`, as an agent's reply comes in above the box.
    let insert = |ed: &mut Editor, at: usize, text: &str| {
        let len = ed.buffer(buffer).text().len_bytes();
        let changes = greed_text::ChangeSet::from_changes(len, [(at, at, Some(text))]).unwrap();
        let author = greed_text::Author::User(ClientId(1));
        ed.apply_to_buffer(buffer, changes, author, None, None)
            .unwrap();
    };
    let renderer = Renderer::new(CellWidth);
    let size = Size {
        width: 20,
        height: 6,
    };
    let draw = |ed: &mut Editor| {
        let f = renderer.frame(ed, size, &Status::Default { message: None }, &Plain);
        rows(&f)
    };
    let pinned = [" 9 line 8", "10 line 9"];
    assert_eq!(
        draw(&mut ed),
        [" 6 line 5", " 7 line 6", " 8 line 7", pinned[0], pinned[1]],
        "with the cursor in them, the end of the rest above them"
    );
    // The mouse finds the pinned lines where they're drawn.
    assert_eq!(renderer.byte_at(&ed, view, 0, 3), Some(line_start(&ed, 8)));
    assert_eq!(renderer.byte_at(&ed, view, 0, 0), Some(line_start(&ed, 5)));

    // Text coming in above them is followed while the end was in sight.
    let at = line_start(&ed, 8);
    insert(&mut ed, at, "line 7b\n");
    let shown = draw(&mut ed);
    assert_eq!(shown[2], " 9 line 7b", "{shown:?}");
    assert_eq!(&shown[3..], ["10 line 8", "11 line 9"]);

    // The cursor up in the rest scrolls it, and they stay.
    ed.view_mut(view).selection = Selection::point(0);
    let shown = draw(&mut ed);
    assert_eq!(&shown[..3], [" 1 line 0", " 2 line 1", " 3 line 2"]);
    assert_eq!(&shown[3..], ["10 line 8", "11 line 9"]);
    // Back in them, the end of the rest again.
    ed.view_mut(view).selection = Selection::point(ed.buffer(buffer).text().len_bytes());
    let shown = draw(&mut ed);
    assert_eq!(shown[2], " 9 line 7b", "{shown:?}");
    // Scrolled up there, as by the wheel, it stays as more comes.
    ed.view_mut(view).scroll = Scroll { line: 0, row: 0 };
    draw(&mut ed);
    let at = line_start(&ed, 9);
    insert(&mut ed, at, "line 7c\n");
    let shown = draw(&mut ed);
    assert_eq!(shown[0], " 1 line 0", "{shown:?}");
    assert_eq!(&shown[3..], ["11 line 8", "12 line 9"]);

    // When it all fits, it's drawn as usual.
    let mut ed = editor("one\ntwo\nthree|");
    let buffer = ed.view(ed.focus()).buffer;
    ed.set_pinned(buffer, 1);
    let f = frame(&mut ed, 20, 6);
    assert_eq!(rows(&f), ["1 one", "2 two", "3 three", "", ""]);
}

#[test]
fn a_view_scrolled_before_its_pinned_lines_first_show_stays_there() {
    let text: Vec<String> = (0..10).map(|n| format!("line {n}")).collect();
    let mut ed = editor(&format!("{}|", text.join("\n")));
    let view = ed.focus();
    let buffer = ed.view(view).buffer;
    ed.set_pinned(buffer, 1);
    // Like a thread, which opens at what started it with the cursor in the
    // box under it.
    ed.view_mut(view).placed = true;
    for _ in 0..2 {
        let f = frame(&mut ed, 20, 5);
        assert_eq!(
            rows(&f),
            [" 1 line 0", " 2 line 1", " 3 line 2", "10 line 9"]
        );
    }
    // Scrolled past the end, it follows that again.
    ed.view_mut(view).scroll.line = 9;
    ed.view_mut(view).placed = true;
    let f = frame(&mut ed, 20, 5);
    assert_eq!(
        rows(&f),
        [" 7 line 6", " 8 line 7", " 9 line 8", "10 line 9"]
    );
}

#[test]
fn a_scroll_margin_keeps_rows_in_sight_around_the_cursor_but_the_buffers_ends() {
    let text: Vec<String> = (0..50).map(|n| format!("line {n}")).collect();
    let mut ed = editor(&format!("|{}", text.join("\n")));
    ed.set_scroll_margin(2);
    let view = ed.focus();
    let line_start =
        |ed: &Editor, line: usize| ed.buffer(ed.view(view).buffer).text().line_to_byte(line);
    // Eight rows of text; with the cursor on each line in turn, the line
    // at the top of the view.
    for (line, top) in [
        (0, 0),
        (5, 0),
        (6, 1),
        (10, 5),
        (8, 5),
        (6, 4),
        (49, 42),
        (47, 42),
        (1, 0),
    ] {
        ed.view_mut(view).selection = Selection::point(line_start(&ed, line));
        frame(&mut ed, 20, 9);
        assert_eq!(ed.view(view).scroll.line, top, "cursor on line {line}");
    }
}

#[test]
fn a_scroll_margin_counts_wrapped_rows() {
    // The first line wraps into four rows: the margin keeps its last one
    // above the cursor, and the line below it.
    let mut ed = editor("aaaa bbbb cccc dddd\n|x\ny\nz");
    ed.set_scroll_margin(1);
    let f = frame(&mut ed, 8, 4);
    assert_eq!(rows(&f), ["  dddd", "2 x", "3 y"]);
}

#[test]
fn a_scroll_margin_past_half_the_view_keeps_the_cursor_in_the_middle() {
    let text: Vec<String> = (0..50).map(|n| format!("line {n}")).collect();
    let mut ed = editor(&format!("|{}", text.join("\n")));
    ed.set_scroll_margin(100);
    let view = ed.focus();
    for line in 10..20 {
        let at = ed.buffer(ed.view(view).buffer).text().line_to_byte(line);
        ed.view_mut(view).selection = Selection::point(at);
        let f = frame(&mut ed, 20, 8);
        // Seven rows of text: three above the cursor and three below.
        assert_eq!(f.cursor.map(|c| c.row), Some(3), "cursor on line {line}");
    }
}

#[test]
fn views_remember_which_bytes_they_showed() {
    let text: Vec<String> = (0..50).map(|n| format!("line {n}")).collect();
    let mut ed = editor(&format!("|{}", text.join("\n")));
    let view = ed.focus();
    assert_eq!(ed.view(view).visible, None);

    frame(&mut ed, 20, 5);
    let shown = "line 0\nline 1\nline 2\nline 3".len();
    assert_eq!(ed.view(view).visible, Some(0..shown));

    // Wrapped rows leave room for fewer lines.
    let mut ed = editor("|aaaa bbbb cccc dddd\nx\ny\nz");
    let view = ed.focus();
    frame(&mut ed, 12, 5);
    assert_eq!(
        ed.view(view).visible,
        Some(0.."aaaa bbbb cccc dddd\nx\ny".len())
    );
}

#[test]
fn scrolling_counts_wrapped_rows() {
    let mut ed = editor("aaaa bbbb cccc dddd\n|x");
    let f = frame(&mut ed, 8, 3);
    // The first line wraps into four rows; only the last fits above "x".
    assert_eq!(rows(&f), ["  dddd", "2 x"]);
    assert_eq!(ed.view(ed.focus()).scroll, Scroll { line: 0, row: 3 });
}

#[test]
fn the_status_line_shows_mode_file_and_position() {
    let mut ed = editor("ab\nc|d");
    let f = frame(&mut ed, 24, 3);
    assert_eq!(status(&f).text(), " HELIX  notes.md    2:2 ");
    assert_eq!(tagged(&f, &Tag::MODE), [" HELIX "]);

    let f = Renderer::new(CellWidth).frame(
        &mut ed,
        Size {
            width: 24,
            height: 3,
        },
        &Status::Default {
            message: Some("saved"),
        },
        &Plain,
    );
    assert_eq!(status(&f).text(), " HELIX  saved       2:2 ");
}

#[test]
fn long_paths_keep_their_end_on_the_status_line() {
    let (text, selection) = parse_marked("|x").unwrap();
    let mut ed = Editor::new(ClientId(1));
    let (_, view) = ed.open(
        "file",
        &text,
        Some("/very/long/path/to/some/notes.md".into()),
    );
    ed.view_mut(view).selection = selection;
    let f = frame(&mut ed, 30, 2);
    let status = status(&f).text();
    assert_eq!(status, " HELIX  …to/some/notes.md 1:1 ");
    assert_eq!(status.chars().count(), 30);
}

#[test]
fn highlights_tag_text_with_inner_and_first_captures_winning() {
    use greed_core::syntax::Highlight;
    use std::sync::Arc;

    let mut ed = editor("|let s = \"a\\n\";");
    let h = |range: std::ops::Range<usize>, capture: &str| Highlight {
        range,
        capture: Arc::from(capture),
        marked: false,
    };
    let highlights = vec![
        h(8..13, "string"),
        h(0..3, "keyword"),
        h(0..3, "keyword.storage"),
        h(10..12, "escape"),
    ];
    let f = Renderer::new(CellWidth).frame(
        &mut ed,
        Size {
            width: 30,
            height: 2,
        },
        &Status::Default { message: None },
        &Fixed {
            highlights: highlights.clone(),
        },
    );
    let syntax: Vec<(String, String)> = screen_rows(&f)[0]
        .spans
        .iter()
        .filter_map(|s| {
            let tag = s.tags.first().filter(|t| !t.name().starts_with("ui."))?;
            Some((s.text.clone(), tag.name().to_owned()))
        })
        .collect();
    assert_eq!(
        syntax,
        [
            ("let".to_string(), "keyword".to_string()),
            ("\"a".to_string(), "string".to_string()),
            ("\\n".to_string(), "escape".to_string()),
            ("\"".to_string(), "string".to_string()),
        ]
    );
}

#[test]
fn floating_views_get_a_box_and_the_cursor_when_focused() {
    use greed_core::{Anchor, Extent, FloatOptions};
    let mut ed = editor("|main");
    let list = ed.create_buffer("picker", "one\ntwo");
    ed.float(
        list,
        FloatOptions {
            title: Some("Files".into()),
            width: Extent::Cells(12),
            height: Extent::Cells(4),
            anchor: Anchor::Center,
            focus: true,
            x: None,
            y: None,
            tab: false,
            label: None,
            footer: None,
            border: true,
            hidden: false,
            shared: false,
        },
    );
    let f = frame(&mut ed, 20, 9);
    let floats = floats(&f);
    assert_eq!(floats.len(), 1);
    let float = floats[0];
    // 12x4 outside the border, centred in the 20x8 above the status line.
    assert_eq!(
        (
            float.rect.x,
            float.rect.y,
            float.rect.width,
            float.rect.height
        ),
        (5, 3, 10, 2)
    );
    let Role::Float { title, .. } = &float.role else {
        panic!("a float")
    };
    assert_eq!(title.as_deref(), Some("Files"));
    let rows: Vec<String> = float.rows.iter().map(Row::text).collect();
    assert_eq!(rows, ["one", "two"]);
    assert_eq!(f.cursor, Some(Position { col: 5, row: 3 }));
    // The main view still renders underneath, with its status line.
    assert_eq!(screen_rows(&f)[0].text(), "1 main");
}

#[test]
fn plugin_status_lines_are_padded_and_trimmed() {
    let span = |text: &str, tag: Tag| Span::new(text, [tag].into_iter().collect());
    let line = StatusLine {
        left: vec![
            span(" N ", Tag::MODE),
            span(" a/long/path/file.rs", Tag::STATUS),
        ],
        right: vec![span("3:4 ", Tag::STATUS)],
        actions: Vec::new(),
        message: false,
    };
    let render = |width| {
        let mut ed = editor("|x");
        let f = Renderer::new(CellWidth).frame(
            &mut ed,
            Size { width, height: 2 },
            &Status::Line(line.clone()),
            &Plain,
        );
        status(&f).text()
    };
    assert_eq!(render(32), " N  a/long/path/file.rs     3:4 ");
    assert_eq!(render(20), " N …ath/file.rs 3:4 ");
}

#[test]
fn a_click_on_a_status_segment_finds_its_action() {
    let span = |text: &str| Span::new(text, [Tag::STATUS].into_iter().collect());
    let line = StatusLine {
        left: vec![span(" N "), span("agenda")],
        right: vec![span("2 due"), span(" 3:4 ")],
        actions: vec![None, Some("left".into()), Some("right".into())],
        message: false,
    };
    let mut ed = editor("|x");
    let renderer = Renderer::new(CellWidth);
    let size = Size {
        width: 20,
        height: 3,
    };
    renderer.frame(&mut ed, size, &Status::Line(line), &Plain);
    let at = |col| renderer.hit(&ed, col, 2).action.map(|a| a.to_string());
    assert_eq!(at(0), None, "a segment without one");
    assert_eq!(at(3).as_deref(), Some("left"));
    assert_eq!(at(8).as_deref(), Some("left"));
    assert_eq!(at(9), None, "the padding");
    assert_eq!(at(10).as_deref(), Some("right"), "the right side");
    assert_eq!(at(15), None, "a segment past the actions");
    assert_eq!(renderer.hit(&ed, 3, 0).action, None, "another row");
}

#[test]
fn a_click_on_a_float_over_a_header_button_goes_to_the_float() {
    use greed_core::{Anchor, Extent};
    let span = |text: &str| Span::new(text, [Tag::STATUS].into_iter().collect());
    let mut ed = editor("|x");
    let pane = ed.focus();
    let header = StatusLine {
        left: vec![span("[Accept all]")],
        right: vec![],
        actions: vec![Some("accept".into())],
        message: false,
    };
    ed.set_header(pane, Some(&std::sync::Arc::new(header)), None);
    let renderer = Renderer::new(CellWidth);
    let size = Size {
        width: 20,
        height: 8,
    };
    renderer.frame(&mut ed, size, &Status::Default { message: None }, &Plain);
    assert_eq!(
        renderer.hit(&ed, 2, 0).action.as_deref(),
        Some("accept"),
        "the button, uncovered"
    );
    let buffer = ed.view(pane).buffer;
    let float = ed.float(
        buffer,
        float_options(Extent::Cells(10), Extent::Cells(3), Anchor::TopLeft),
    );
    renderer.frame(&mut ed, size, &Status::Default { message: None }, &Plain);
    let hit = renderer.hit(&ed, 2, 0);
    assert_eq!(hit.action, None, "{hit:?}");
    assert_eq!(hit.view, Some(float));
}

/// Decorations given up front, for tests.
struct Fixed {
    highlights: Vec<greed_core::syntax::Highlight>,
}

impl Decorations for Fixed {
    fn highlights(
        &self,
        _: greed_core::BufferId,
        _: &greed_text::Rope,
        _: std::ops::Range<usize>,
    ) -> Vec<greed_core::syntax::Highlight> {
        self.highlights.clone()
    }
}

#[test]
fn marks_can_style_the_line_numbers_of_their_lines() {
    use greed_core::Mark;
    let mut ed = editor("|one\ntwo\nthree");
    let buffer = ed.view(ed.focus()).buffer;
    let mark = |range, gutter: &str| Mark {
        range,
        style: "x".into(),
        gutter: Some(gutter.into()),
        ..Mark::default()
    };
    ed.decorate(
        buffer,
        "lsp",
        vec![mark(1..6, "warning"), mark(2..3, "error")],
    );
    let f = frame(&mut ed, 20, 4);
    let screen = screen_rows(&f);
    let gutter: Vec<Vec<&str>> = screen
        .iter()
        .filter_map(|r| r.spans.iter().find(|s| s.tags.contains(&Tag::GUTTER)))
        .map(|s| s.tags.iter().map(Tag::name).collect())
        .collect();
    // Every line the mark touches; the last mark's style is on top.
    assert_eq!(
        gutter,
        [
            vec!["ui.gutter", "warning", "error"],
            vec!["ui.gutter", "warning"],
            vec!["ui.gutter"],
        ]
    );
}

#[test]
fn a_sign_with_an_action_is_a_button_in_the_gutter() {
    use greed_core::Mark;
    let mut ed = editor("|one\ntwo");
    let buffer = ed.view(ed.focus()).buffer;
    ed.decorate(
        buffer,
        "vcs",
        vec![Mark {
            range: 0..0,
            style: "diff.plus".into(),
            sign: Some("+".into()),
            action: Some("toggle-change".into()),
            ..Mark::default()
        }],
    );
    let renderer = Renderer::new(CellWidth);
    let size = Size {
        width: 20,
        height: 2,
    };
    renderer.frame(&mut ed, size, &Status::Default { message: None }, &Plain);
    let hit = renderer.hit(&ed, 0, 0);
    assert_eq!(hit.action.as_deref(), Some("toggle-change"));
    assert_eq!(hit.pos, Some(0), "the cursor lands on the line");
    assert_eq!(
        renderer.hit(&ed, 1, 0).action.as_deref(),
        Some("toggle-change"),
        "the whole sign column is"
    );
    assert_eq!(
        renderer.hit(&ed, 0, 1).action,
        None,
        "the second line has no sign"
    );
    assert_eq!(renderer.hit(&ed, 2, 0).action, None, "the number isn't");
    assert_eq!(
        renderer.hit(&ed, 3, 0).action,
        None,
        "the number's padding isn't"
    );
    assert_eq!(renderer.hit(&ed, 4, 0).action, None, "the text isn't");
}

#[test]
fn decorations_tag_their_text_and_lines_style_whole_rows() {
    use greed_core::Mark;
    let mut ed = editor("|one\ntwo");
    let buffer = ed.view(ed.focus()).buffer;
    ed.decorate(
        buffer,
        "picker",
        vec![
            Mark {
                range: 4..7,
                style: "picker.current".into(),
                line: true,
                ..Mark::default()
            },
            Mark {
                range: 5..6,
                style: "match".into(),
                ..Mark::default()
            },
        ],
    );
    let f = frame(&mut ed, 20, 3);
    assert_eq!(tagged(&f, &Tag::from("match")), ["w"]);
    let rows = screen_rows(&f);
    assert!(rows[0].tags.is_empty());
    assert_eq!(rows[1].tags.as_slice(), [Tag::from("picker.current")]);
}

#[test]
fn a_views_own_marks_show_in_it_alone_and_go_when_it_closes() {
    use greed_core::{Mark, ViewId};
    let mut ed = editor("|one two");
    let main = ed.focus();
    let buffer = ed.view(main).buffer;
    let note = |at: usize, text: &str| Mark {
        range: at..at,
        style: "hint".into(),
        text: Some(text.into()),
        ..Mark::default()
    };
    ed.decorate(buffer, "blame", vec![note(0, "all ")]);
    ed.decorate_in(buffer, "blame", Some(main), None, vec![note(4, "mine ")]);
    let elsewhere = ViewId(main.0 + 100);
    ed.decorate_in(
        buffer,
        "blame",
        Some(elsewhere),
        None,
        vec![note(4, "other ")],
    );
    assert_eq!(rows(&frame(&mut ed, 30, 2)), ["1 all one mine two"]);

    // Replacing a view's marks keeps every view's in the same namespace.
    ed.decorate_in(buffer, "blame", Some(main), None, Vec::new());
    assert_eq!(rows(&frame(&mut ed, 30, 2)), ["1 all one two"]);
    assert_eq!(ed.buffer(buffer).marks("blame").len(), 2);

    let split = ed.split(main);
    ed.decorate_in(buffer, "blame", Some(split), None, vec![note(4, "split ")]);
    assert!(ed.close(split));
    assert_eq!(ed.buffer(buffer).marks("blame").len(), 2, "its marks went");
}

#[test]
fn a_view_with_its_cursor_hidden_draws_no_cursor_or_selection() {
    let mut ed = editor("^ab| c|d");
    let view = ed.focus();
    let shown = frame(&mut ed, 10, 3);
    assert!(shown.cursor.is_some());
    assert_eq!(tagged(&shown, &Tag::SELECTION), ["ab"]);
    assert_eq!(tagged(&shown, &Tag::CURSOR), ["d"]);
    ed.hide_cursor(view, true);
    let shown = frame(&mut ed, 10, 3);
    assert!(shown.cursor.is_none(), "no cursor");
    assert!(
        tagged(&shown, &Tag::SELECTION).is_empty(),
        "nor its selections"
    );
    assert!(tagged(&shown, &Tag::CURSOR).is_empty());
    ed.hide_cursor(view, false);
    assert!(frame(&mut ed, 10, 3).cursor.is_some());
}

#[test]
fn padding_leaves_room_above_and_left_of_a_views_text() {
    use greed_core::Padding;
    let mut ed = editor("a|b\ncd");
    let view = ed.focus();
    ed.set_padding(
        view,
        Padding {
            top: 1,
            left: 3,
            right: 0,
        },
    );
    let shown = frame(&mut ed, 12, 5);
    assert_eq!(rows(&shown), ["", "   1 ab", "   2 cd", ""]);
    // The cursor, and what's clicked, are where the text went.
    assert_eq!(shown.cursor, Some(Position { col: 6, row: 1 }));
    ed.set_padding(view, Padding::default());
    assert_eq!(rows(&frame(&mut ed, 12, 5)), ["1 ab", "2 cd", "", ""]);
}

#[test]
fn a_client_without_its_status_line_gives_the_row_to_the_text() {
    let mut ed = editor("|a\nb\nc");
    let client = ed.client();
    assert!(frame(&mut ed, 10, 3).surface(SurfaceId::Status).is_some());
    assert!(ed.set_status_line(client, false));
    let shown = frame(&mut ed, 10, 3);
    assert!(shown.surface(SurfaceId::Status).is_none(), "no status line");
    let text: Vec<String> = screen_rows(&shown).iter().map(Row::text).collect();
    assert_eq!(text, ["1 a", "2 b", "3 c"], "the text has every row");
    // A message shows anyway, like a question waiting for a key.
    let asked = Renderer::new(CellWidth).frame(
        &mut ed,
        Size {
            width: 10,
            height: 3,
        },
        &Status::Default {
            message: Some("run? y n"),
        },
        &Plain,
    );
    assert!(
        asked.surface(SurfaceId::Status).is_some(),
        "a message shows"
    );
    assert!(ed.set_status_line(client, true));
    assert!(frame(&mut ed, 10, 3).surface(SurfaceId::Status).is_some());
}

#[test]
fn a_view_leaves_out_the_marks_of_the_namespaces_it_hides() {
    use greed_core::Mark;
    let mut ed = editor("|one two");
    let main = ed.focus();
    let buffer = ed.view(main).buffer;
    let note = |at: usize, text: &str| Mark {
        range: at..at,
        style: "hint".into(),
        text: Some(text.into()),
        sign: Some("E".into()),
        ..Mark::default()
    };
    ed.decorate(buffer, "lsp", vec![note(4, "oops ")]);
    assert_eq!(rows(&frame(&mut ed, 30, 2)), ["E 1 one oops two"]);
    ed.hide_marks(main, vec!["lsp".into()]);
    assert_eq!(
        rows(&frame(&mut ed, 30, 2)),
        ["1 one two"],
        "nor its sign column"
    );
    ed.hide_marks(main, Vec::new());
    assert_eq!(rows(&frame(&mut ed, 30, 2)), ["E 1 one oops two"]);
}

#[test]
fn marks_add_text_that_isnt_in_the_buffer() {
    use greed_core::Mark;
    let mut ed = editor("let x = 1|;\nfoo()");
    let buffer = ed.view(ed.focus()).buffer;
    ed.decorate(
        buffer,
        "hints",
        vec![
            Mark {
                range: 5..5,
                style: "hint".into(),
                text: Some(": i32".into()),
                ..Mark::default()
            },
            Mark {
                range: 11..14,
                style: "diagnostic.error".into(),
                text: Some("not found".into()),
                eol: true,
                ..Mark::default()
            },
        ],
    );
    let f = frame(&mut ed, 30, 3);
    assert_eq!(rows(&f), ["1 let x: i32 = 1;", "2 foo() not found"]);
    assert_eq!(tagged(&f, &Tag::from("hint")), [": i32"]);
    assert_eq!(
        tagged(&f, &Tag::from("diagnostic.error")),
        ["foo", "not found"]
    );
    // The cursor counts the inserted text's width but can't land in it.
    assert_eq!(f.cursor, Some(Position { col: 16, row: 0 }));

    // Text past the edge is cut off rather than wrapped, up to the last cell.
    let f = frame(&mut ed, 12, 6);
    assert!(
        rows(&f).contains(&"2 foo() not ".to_string()),
        "{:?}",
        rows(&f)
    );
}

#[test]
fn text_after_a_line_stays_put_with_the_cursor_on_its_end_and_reaches_the_edge() {
    use greed_core::Mark;
    // "1 ab", the line's end cell as the space, then 15 cells to the edge.
    let bar = format!("{}│", " ".repeat(14));
    for text in ["ab|\ncd", "ab\n|cd"] {
        let mut ed = editor(text);
        let buffer = ed.view(ed.focus()).buffer;
        ed.decorate(
            buffer,
            "box",
            vec![Mark {
                range: 0..0,
                style: "border".into(),
                text: Some(bar.as_str().into()),
                eol: true,
                ..Mark::default()
            }],
        );
        let f = frame(&mut ed, 20, 3);
        assert_eq!(rows(&f)[0], format!("1 ab {bar}"), "cursor in {text:?}");
    }
}

#[test]
fn overlay_text_at_a_lines_end_goes_on_past_it_and_the_cursor_stays_put() {
    use greed_core::Mark;
    // A ruler drawn over the line's end cell and the empty space after it.
    for (text, at, ruler, row, shown, cursor) in [
        ("|\nx", 0, "    │", 0, "1     │", (2, 0)),
        ("ab|\nx", 2, "  │", 0, "1 ab  │", (4, 0)),
        ("ab\n|x", 2, "  │", 0, "1 ab  │", (2, 1)),
        ("x\nab|", 4, "  │", 1, "2 ab  │", (4, 1)),
    ] {
        let mut ed = editor(text);
        let buffer = ed.view(ed.focus()).buffer;
        ed.decorate(
            buffer,
            "ruler",
            vec![Mark {
                range: at..at,
                style: "border".into(),
                text: Some(ruler.into()),
                overlay: true,
                ..Mark::default()
            }],
        );
        let f = frame(&mut ed, 12, 4);
        assert_eq!(rows(&f)[row], shown, "{text:?}");
        let (col, row) = cursor;
        assert_eq!(f.cursor, Some(Position { col, row }), "{text:?}");
    }
}

#[test]
fn a_cursor_shows_over_overlay_text_unless_it_is_above() {
    use greed_core::Mark;
    // The primary cursor is the terminal's own; another one, on the empty
    // second line, is drawn.
    for (above, shown) in [(false, vec!["│"]), (true, vec![])] {
        let mut ed = editor("|x\n|\ny");
        let buffer = ed.view(ed.focus()).buffer;
        ed.decorate(
            buffer,
            "ruler",
            vec![Mark {
                range: 2..2,
                style: "border".into(),
                text: Some("│ │".into()),
                overlay: true,
                above,
                ..Mark::default()
            }],
        );
        let f = frame(&mut ed, 12, 3);
        assert_eq!(tagged(&f, &Tag::CURSOR), shown, "above: {above}");
    }
}

#[test]
fn overlay_text_past_a_lines_end_leaves_text_after_the_line_where_it_is() {
    use greed_core::Mark;
    let mut ed = editor("ab|\nx");
    let buffer = ed.view(ed.focus()).buffer;
    ed.decorate(
        buffer,
        "lsp",
        vec![Mark {
            range: 0..0,
            style: "diagnostic.error".into(),
            text: Some("bad".into()),
            eol: true,
            ..Mark::default()
        }],
    );
    // Rulers three and six cells past the line's end: the first falls on
    // the note and gives way, the second is past it.
    ed.decorate(
        buffer,
        "ruler",
        vec![Mark {
            range: 2..2,
            style: "border".into(),
            text: Some("   │  │".into()),
            overlay: true,
            ..Mark::default()
        }],
    );
    let f = frame(&mut ed, 14, 3);
    assert_eq!(rows(&f)[0], "1 ab bad  │");
    assert_eq!(f.cursor, Some(Position { col: 4, row: 0 }));
    assert_eq!(tagged(&f, &Tag::from("diagnostic.error")), ["bad"]);
    let f = frame(&mut ed, 9, 3);
    assert_eq!(rows(&f)[0].trim_end(), "1 ab bad", "cut off at the edge");
    assert_eq!(rows(&f)[1], "2 x", "nothing wraps");
}

#[test]
fn signs_get_a_column_before_the_line_numbers() {
    use greed_core::Mark;
    let mut ed = editor("|a\nb\nc");
    let buffer = ed.view(ed.focus()).buffer;
    let f = frame(&mut ed, 20, 4);
    assert_eq!(rows(&f), ["1 a", "2 b", "3 c"], "no column without signs");
    ed.decorate(
        buffer,
        "lsp",
        vec![Mark {
            range: 2..3,
            style: "diagnostic.error".into(),
            sign: Some("E".into()),
            ..Mark::default()
        }],
    );
    let f = frame(&mut ed, 20, 4);
    assert_eq!(rows(&f), ["  1 a", "E 2 b", "  3 c"]);
    assert_eq!(tagged(&f, &Tag::from("diagnostic.error")), ["E ", "b"]);
}

#[test]
fn marks_can_draw_above_the_selection() {
    use greed_core::Mark;
    let mut ed = editor("^abc|");
    let buffer = ed.view(ed.focus()).buffer;
    let mark = |style: &str, above| Mark {
        range: 0..3,
        style: style.into(),
        above,
        ..Mark::default()
    };
    ed.decorate(buffer, "x", vec![mark("under", false), mark("flash", true)]);
    let f = frame(&mut ed, 20, 2);
    let rows = screen_rows(&f);
    let span = rows[0].spans.iter().find(|s| s.text == "abc").unwrap();
    let names: Vec<&str> = span.tags.iter().map(Tag::name).collect();
    assert_eq!(names, ["under", "ui.selection", "flash"]);
}

#[test]
fn floats_can_be_placed_side_by_side() {
    use greed_core::{Anchor, Extent, FloatOptions};
    let mut ed = editor("|main");
    let float = |x: Option<Extent>, y: Option<Extent>| FloatOptions {
        title: None,
        width: Extent::percent(50),
        height: Extent::Cells(4),
        anchor: Anchor::Center,
        focus: false,
        x,
        y,
        tab: false,
        label: None,
        footer: None,
        border: true,
        hidden: false,
        shared: false,
    };
    let left = ed.create_buffer("picker", "a");
    let right = ed.create_buffer("preview", "b");
    ed.float(left, float(Some(Extent::Cells(0)), Some(Extent::Cells(1))));
    ed.float(
        right,
        float(Some(Extent::percent(50)), Some(Extent::Cells(1))),
    );
    let f = frame(&mut ed, 20, 9);
    let rects: Vec<_> = floats(&f)
        .iter()
        .map(|f| (f.rect.x, f.rect.y, f.rect.width, f.rect.height))
        .collect();
    // Positions are of the outside of the border, which is one cell wide.
    assert_eq!(rects, [(1, 2, 8, 2), (11, 2, 8, 2)]);

    // A box that would hang off the edge is moved back on screen.
    let edge = ed.create_buffer("x", "c");
    ed.float(edge, float(Some(Extent::Cells(18)), None));
    let f = frame(&mut ed, 20, 9);
    assert_eq!(floats(&f)[2].rect.x, 11);
}

/// A bordered float with nothing set but what's given.
fn float_options(
    width: greed_core::Extent,
    height: greed_core::Extent,
    anchor: greed_core::Anchor,
) -> greed_core::FloatOptions {
    greed_core::FloatOptions {
        title: None,
        width,
        height,
        anchor,
        focus: false,
        x: None,
        y: None,
        tab: false,
        label: None,
        footer: None,
        border: true,
        hidden: false,
        shared: false,
    }
}

#[test]
fn a_float_in_shares_keeps_its_proportions_on_screens_of_other_sizes() {
    use greed_core::{Anchor, Extent};
    let mut ed = editor("|main");
    let buffer = ed.create_buffer("x", "a");
    let options = greed_core::FloatOptions {
        x: Some(Extent::Share(2500)),
        y: Some(Extent::Share(1250)),
        ..float_options(Extent::Share(3750), Extent::percent(50), Anchor::Center)
    };
    ed.float(buffer, options);
    // The outside of the border, as cells of the screen above the status
    // line.
    let outside = |f: &Frame| {
        let r = floats(f)[0].rect;
        (r.x - 1, r.y - 1, r.width + 2, r.height + 2)
    };
    assert_eq!(outside(&frame(&mut ed, 80, 33)), (20, 4, 30, 16));
    assert_eq!(outside(&frame(&mut ed, 160, 65)), (40, 8, 60, 32));
    assert_eq!(outside(&frame(&mut ed, 40, 17)), (10, 2, 15, 8));
}

#[test]
fn floats_go_to_the_edge_or_corner_their_anchor_says() {
    use greed_core::{Anchor, Extent};
    let at = |anchor: Anchor| {
        let mut ed = editor("|main");
        let buffer = ed.create_buffer("x", "a");
        ed.float(
            buffer,
            float_options(Extent::Cells(6), Extent::Cells(4), anchor),
        );
        let r = floats(&frame(&mut ed, 20, 11))[0].rect;
        (r.x - 1, r.y - 1)
    };
    // 20 by 10 above the status line, the box 6 by 4.
    assert_eq!(at(Anchor::TopLeft), (0, 0));
    assert_eq!(at(Anchor::TopRight), (14, 0));
    assert_eq!(at(Anchor::BottomLeft), (0, 6));
    assert_eq!(at(Anchor::BottomRight), (14, 6));
    assert_eq!(at(Anchor::Left), (0, 3));
    assert_eq!(at(Anchor::Right), (14, 3));
    assert_eq!(at(Anchor::Top), (7, 0));
    assert_eq!(at(Anchor::Bottom), (7, 6));
    assert_eq!(at(Anchor::Center), (7, 3));
}

#[test]
fn a_clients_own_float_is_drawn_for_it_alone_and_a_shared_one_for_all() {
    use greed_core::{Anchor, Extent};
    let mut ed = editor("|main");
    assert!(ed.add_client(ClientId(2)));
    let own = ed.create_buffer("picker", "mine");
    let shared = ed.create_buffer("review", "ours");
    ed.set_acting(ClientId(2));
    let options = float_options(Extent::Cells(10), Extent::Cells(3), Anchor::Center);
    let picker = ed.float(own, options.clone());
    let review = ed.float(
        shared,
        greed_core::FloatOptions {
            shared: true,
            ..options
        },
    );
    let ids = |f: &Frame| -> Vec<SurfaceId> { floats(f).iter().map(|s| s.id).collect() };
    let theirs = frame(&mut ed, 30, 9);
    assert_eq!(
        ids(&theirs),
        [SurfaceId::View(picker), SurfaceId::View(review)]
    );
    ed.set_acting(ClientId(1));
    let mine = frame(&mut ed, 30, 9);
    assert_eq!(ids(&mine), [SurfaceId::View(review)]);
    // Its own goes when it does.
    assert_eq!(ed.close_floats_of(ClientId(2)), [picker]);
    assert!(ed.find_view(picker).is_none() && ed.find_view(review).is_some());
}

#[test]
fn panels_take_room_from_the_main_view() {
    use greed_core::{Extent, PanelOptions, Side};
    let mut ed = editor("hello|");
    let main = ed.main();
    let tree = ed.create_buffer("tree", "src/\nREADME.md");
    let panel = ed.panel(
        tree,
        PanelOptions {
            side: Side::Left,
            width: Extent::Cells(8),
            title: Some("Files".into()),
            focus: false,
            stack: None,
            height: None,
            fit: false,
            folded: false,
            label: None,
        },
    );
    let f = frame(&mut ed, 30, 5);
    // The panel is 8 wide, then a separator column, then the main view.
    assert_eq!(panels(&f).len(), 1);
    let p = panels(&f)[0];
    assert_eq!(
        (p.rect.x, p.rect.y, p.rect.width, p.rect.height),
        (0, 1, 8, 3)
    );
    let title = Some("Files".to_owned());
    assert_eq!(
        p.role,
        Role::Panel {
            separator: 8,
            title,
            label: None,
            gap: false,
        }
    );
    assert_eq!(p.rows[0].text(), "src/");
    let main_area = main_rect(&f);
    assert_eq!((main_area.x, main_area.width, main_area.height), (9, 21, 4));
    assert_eq!(screen_rows(&f)[0].text(), "1 hello");
    // The cursor sits in the main view, after the panel.
    assert_eq!(f.cursor, Some(Position { col: 9 + 7, row: 0 }));
    // The status line still spans the screen.
    assert_eq!(status(&f).text().chars().count(), 30);

    ed.set_focus(panel);
    assert_eq!(ed.focus(), panel);
    assert!(ed.close(panel));
    assert_eq!(ed.focus(), main);
    let f = frame(&mut ed, 30, 5);
    assert!(panels(&f).is_empty());
    assert_eq!((main_rect(&f).x, main_rect(&f).width), (0, 30));
}

#[test]
fn panels_in_a_stack_share_a_column() {
    use greed_core::{Extent, PanelOptions, Side};
    let mut ed = editor("hello|");
    let stacked = |title: &str, width, height| PanelOptions {
        side: Side::Left,
        width: Extent::Cells(width),
        title: Some(title.into()),
        focus: false,
        stack: Some("drawer".into()),
        height,
        fit: false,
        folded: false,
        label: None,
    };
    let tree = ed.create_buffer("tree", "src/");
    let files = ed.panel(tree, stacked("Files", 8, None));
    let list = ed.create_buffer("agents", "lexer");
    let agents = ed.panel(list, stacked("Agents", 20, Some(Extent::Cells(3))));
    let f = frame(&mut ed, 30, 10);
    let area = |view| {
        let p = panels(&f)
            .into_iter()
            .find(|p| p.id == SurfaceId::View(view))
            .unwrap();
        (p.rect.x, p.rect.y, p.rect.width, p.rect.height)
    };
    // Nine rows above the status line: Agents takes a blank row, its
    // title and three, Files the rest, in the first one's width.
    assert_eq!(area(files), (0, 1, 8, 3));
    assert_eq!(area(agents), (0, 6, 8, 3));
    assert_eq!(main_rect(&f).x, 9);
    // Resizing either one resizes the column.
    assert!(ed.resize_pane(agents, greed_core::layout::Direction::Right, 2));
    let f = frame(&mut ed, 30, 10);
    assert_eq!(main_rect(&f).x, 11);
    // Alone, a panel takes the whole height, whatever its height says.
    assert!(ed.close(files));
    let f = frame(&mut ed, 30, 10);
    let p = panels(&f)[0];
    assert_eq!((p.rect.y, p.rect.width, p.rect.height), (1, 10, 8));
}

#[test]
fn a_panel_squeezed_past_its_title_shows_none() {
    use greed_core::{Extent, PanelOptions, Side};
    let mut ed = editor("hello|");
    let stacked = |title: &str| PanelOptions {
        side: Side::Left,
        width: Extent::Cells(8),
        title: Some(title.into()),
        focus: false,
        stack: Some("drawer".into()),
        height: Some(Extent::Cells(10)),
        fit: false,
        folded: false,
        label: None,
    };
    for title in ["One", "Two", "Three"] {
        let buffer = ed.create_buffer("tree", title);
        ed.panel(buffer, stacked(title));
    }
    let f = frame(&mut ed, 30, 16);
    let mut bottom = 0;
    for p in panels(&f) {
        let Role::Panel { title, .. } = &p.role else {
            unreachable!()
        };
        // A title goes on the row above its rect, which must be below the
        // panel before it.
        if title.is_some() {
            assert!(p.rect.y > bottom, "{title:?} at {} over {bottom}", p.rect.y);
        }
        bottom = p.rect.y + p.rect.height;
    }
}

#[test]
fn stacked_panels_can_fit_their_lines_and_fold_to_their_titles() {
    use greed_core::{Extent, PanelOptions, Side};
    let mut ed = editor("hello|");
    let stacked = |title: &str, fit| PanelOptions {
        side: Side::Left,
        width: Extent::Cells(8),
        title: Some(title.into()),
        focus: false,
        stack: Some("drawer".into()),
        height: Some(Extent::Cells(5)),
        fit,
        folded: false,
        label: None,
    };
    let tree = ed.create_buffer("tree", "src/\nlib/\nREADME.md");
    let files = ed.panel(
        tree,
        PanelOptions {
            height: None,
            ..stacked("Files", false)
        },
    );
    let list = ed.create_buffer("agents", "lexer\nbench\n");
    let agents = ed.panel(list, stacked("Agents", true));
    let area = |ed: &mut Editor, view| {
        let f = frame(ed, 30, 13);
        let p = panels(&f)
            .into_iter()
            .find(|p| p.id == SurfaceId::View(view))
            .unwrap();
        (p.rect.y, p.rect.height)
    };
    // Two sessions take two rows, under five, and the tree the rest of
    // the twelve.
    assert_eq!(area(&mut ed, agents), (10, 2));
    assert_eq!(area(&mut ed, files), (1, 7));
    // Folded, the agents are only their title, and the tree grows.
    assert!(ed.set_folded(agents, true));
    assert_eq!(area(&mut ed, agents).1, 0);
    assert_eq!(area(&mut ed, files), (1, 9));
    // Folding the tree leaves its title on top and the agents under it,
    // past a blank row and their title, with the rest of the rows.
    assert!(ed.set_folded(agents, false));
    assert!(ed.set_folded(files, true));
    assert_eq!(area(&mut ed, files), (1, 0));
    assert_eq!(area(&mut ed, agents), (3, 9));
    assert!(!ed.set_folded(agents, true), "the last one open stays open");
    assert!(!ed.set_folded(ed.main(), true), "only panels fold");
}

#[test]
fn a_stack_fitting_more_than_the_screen_shares_it() {
    use greed_core::{Extent, PanelOptions, Side};
    let mut ed = editor("hello|");
    let fitting = |title: &str| PanelOptions {
        side: Side::Left,
        width: Extent::Cells(8),
        title: Some(title.into()),
        focus: false,
        stack: Some("drawer".into()),
        height: None,
        fit: true,
        folded: false,
        label: None,
    };
    let short = ed.create_buffer("tree", "src/\nlib/");
    let files = ed.panel(short, fitting("Files"));
    let list = ed.create_buffer("agents", "lexer");
    let agents = ed.panel(
        list,
        PanelOptions {
            height: Some(Extent::Cells(3)),
            ..fitting("Agents")
        },
    );
    let area = |ed: &mut Editor, view| {
        let f = frame(ed, 30, 13);
        let p = panels(&f)
            .into_iter()
            .find(|p| p.id == SurfaceId::View(view))
            .unwrap();
        (p.rect.y, p.rect.height)
    };
    // A short tree takes its two lines and the agents sit right under it,
    // taking the rows left over so the column is filled.
    assert_eq!(area(&mut ed, files), (1, 2));
    assert_eq!(area(&mut ed, agents), (5, 7));
    // Filtered to one of its lines (the cursor's, which shows anyway), the
    // tree takes that one.
    let only_src = greed_core::line_filter::LineFilter::new(
        "src",
        greed_core::line_filter::Keep::Regex("src".into()),
        0,
    )
    .unwrap();
    ed.filter(files, Some(only_src));
    assert_eq!(area(&mut ed, files), (1, 1));
    ed.filter(files, None);
    // A long one takes what the agents leave.
    let long = "line\n".repeat(40);
    let long = ed.create_buffer("tree", &long);
    ed.show(files, long);
    assert_eq!(area(&mut ed, files), (1, 8));
    assert_eq!(area(&mut ed, agents), (11, 1));
}

#[test]
fn right_panels_sit_after_the_main_view() {
    use greed_core::{Extent, PanelOptions, Side};
    let mut ed = editor("|x");
    let b = ed.create_buffer("outline", "fn main");
    ed.panel(
        b,
        PanelOptions {
            side: Side::Right,
            width: Extent::percent(25),
            title: None,
            focus: true,
            stack: None,
            height: None,
            fit: false,
            folded: false,
            label: None,
        },
    );
    let f = frame(&mut ed, 40, 4);
    let p = panels(&f)[0];
    assert_eq!((p.rect.x, p.rect.y, p.rect.width), (30, 0, 10));
    let title = None;
    assert_eq!(
        p.role,
        Role::Panel {
            separator: 29,
            title,
            label: None,
            gap: false,
        }
    );
    assert_eq!((main_rect(&f).x, main_rect(&f).width), (0, 29));
    // The focused panel has the cursor.
    assert_eq!(f.cursor, Some(Position { col: 30, row: 0 }));
}

#[test]
fn overlay_marks_draw_over_the_text_without_moving_it() {
    use greed_core::Mark;
    let mut ed = editor("hello |world\nfoo");
    let buffer = ed.view(ed.focus()).buffer;
    let label = |at: usize, text: &str| Mark {
        range: at..at,
        style: "jump.label".into(),
        text: Some(text.into()),
        overlay: true,
        ..Mark::default()
    };
    ed.decorate(buffer, "jump", vec![label(6, "ab"), label(12, "c")]);
    let f = frame(&mut ed, 20, 3);
    assert_eq!(rows(&f), ["1 hello abrld", "2 coo"]);
    assert_eq!(tagged(&f, &Tag::from("jump.label")), ["ab", "c"]);
    // The cursor is where it was; the text didn't move.
    assert_eq!(f.cursor, Some(Position { col: 8, row: 0 }));
}

#[test]
fn a_float_anchored_at_the_cursor_opens_below_it_or_above_near_the_bottom() {
    use greed_core::{Anchor, Extent, FloatOptions};
    let options = FloatOptions {
        title: None,
        width: Extent::Cells(8),
        height: Extent::Cells(4),
        anchor: Anchor::Cursor,
        focus: false,
        x: None,
        y: None,
        tab: false,
        label: None,
        footer: None,
        border: true,
        hidden: false,
        shared: false,
    };
    let mut ed = editor("ab|c\nd");
    let cursor = frame(&mut ed, 30, 10)
        .cursor
        .expect("the cursor is on screen");
    let menu = ed.create_buffer("menu", "item");
    ed.float(menu, options.clone());
    let f = frame(&mut ed, 30, 10);
    let rect = floats(&f)[0].rect;
    // The list's text starts under the cursor, on the row below it.
    assert_eq!((rect.x, rect.y), (cursor.col, cursor.row + 2), "{rect:?}");
    assert_eq!(f.cursor, Some(cursor), "the cursor stays in the text");

    let mut ed = editor("a\nb\nc\nd\ne\nf\ng\nh|");
    let cursor = frame(&mut ed, 30, 10).cursor.unwrap();
    let menu = ed.create_buffer("menu", "item");
    ed.float(menu, options);
    let rect = floats(&frame(&mut ed, 30, 10))[0].rect;
    assert_eq!(
        rect.y + rect.height + 1,
        cursor.row,
        "above the cursor: {rect:?}"
    );
}

#[test]
fn a_float_anchored_above_the_cursor_opens_above_it_or_below_near_the_top() {
    use greed_core::{Anchor, Extent, FloatOptions};
    let options = FloatOptions {
        title: None,
        width: Extent::Cells(8),
        height: Extent::Cells(3),
        anchor: Anchor::AboveCursor,
        focus: false,
        x: None,
        y: None,
        tab: false,
        label: None,
        footer: None,
        border: true,
        hidden: false,
        shared: false,
    };
    let mut ed = editor("a\nb\nc\nd\ne|");
    let cursor = frame(&mut ed, 30, 10).cursor.unwrap();
    let help = ed.create_buffer("signature", "fn f()");
    ed.float(help, options.clone());
    let rect = floats(&frame(&mut ed, 30, 10))[0].rect;
    assert_eq!(rect.y + rect.height + 1, cursor.row, "above: {rect:?}");

    let mut ed = editor("ab|c\nd");
    let cursor = frame(&mut ed, 30, 10).cursor.unwrap();
    let help = ed.create_buffer("signature", "fn f()");
    ed.float(help, options);
    let rect = floats(&frame(&mut ed, 30, 10))[0].rect;
    assert_eq!(rect.y, cursor.row + 2, "no room above, so below: {rect:?}");
}

/// Each row's text without the gutter (line numbers and signs).
fn body(frame: &Frame) -> Vec<String> {
    rows(frame)
        .iter()
        .map(|row| {
            let row = row.trim_start();
            let row = row.trim_start_matches(|c: char| c.is_ascii_digit());
            row.strip_prefix(' ').unwrap_or(row).to_owned()
        })
        .collect()
}
#[test]
fn concealed_text_is_hidden_except_on_lines_with_a_cursor() {
    use greed_core::Mark;
    let mut ed = editor("|top\na **b** [[note]]");
    let buffer = ed.view(ed.main()).buffer;
    let hide = |from, to, text: Option<&str>| Mark {
        range: from..to,
        style: "markup".into(),
        conceal: true,
        text: text.map(Into::into),
        ..Mark::default()
    };
    // "a **b** [[note]]" starts at byte 4.
    ed.decorate(
        buffer,
        "md",
        vec![
            hide(6, 8, None),
            hide(9, 11, None),
            hide(12, 20, Some("note")),
        ],
    );
    assert_eq!(body(&frame(&mut ed, 20, 3))[1], "a b note");

    let main = ed.main();
    ed.view_mut(main).selection = greed_text::Selection::point(5);
    assert_eq!(
        body(&frame(&mut ed, 30, 3))[1],
        "a **b** [[note]]",
        "the cursor's line shows everything"
    );
}

#[test]
fn folded_lines_are_hidden_until_a_cursor_goes_in() {
    use greed_core::Mark;
    let mut ed = editor("# A\none\ntwo\n# B|");
    let buffer = ed.view(ed.main()).buffer;
    ed.decorate(
        buffer,
        "fold",
        vec![Mark {
            range: 0..11,
            style: "fold".into(),
            fold: true,
            ..Mark::default()
        }],
    );
    assert_eq!(body(&frame(&mut ed, 20, 5))[..3], ["# A", "# B", ""]);

    let main = ed.main();
    ed.view_mut(main).selection = greed_text::Selection::point(5);
    assert_eq!(
        body(&frame(&mut ed, 20, 5))[..4],
        ["# A", "one", "two", "# B"],
        "a cursor inside opens it"
    );
}

#[test]
fn virtual_lines_show_under_their_line_and_count_when_scrolling() {
    use greed_core::Mark;
    let mut ed = editor("a\nb\nc\nd|");
    let buffer = ed.view(ed.main()).buffer;
    ed.decorate(
        buffer,
        "notes",
        vec![Mark {
            range: 0..1,
            style: "note".into(),
            lines: vec!["x".into(), "y".into()],
            ..Mark::default()
        }],
    );
    assert_eq!(
        body(&frame(&mut ed, 20, 7))[..6],
        ["a", "x", "y", "b", "c", "d"]
    );
    // On a short screen the cursor's line stays in view.
    let f = frame(&mut ed, 20, 4);
    assert!(body(&f).contains(&"d".to_owned()), "{:?}", body(&f));
}

#[test]
fn virtual_lines_under_the_last_line_stay_on_screen_with_the_cursor_there() {
    use greed_core::Mark;
    let mut ed = editor("a\nb\nc\nd\ne\nf|");
    let buffer = ed.view(ed.main()).buffer;
    ed.decorate(
        buffer,
        "box",
        vec![Mark {
            range: 10..11,
            style: "note".into(),
            lines: vec!["x".into(), "y".into()],
            ..Mark::default()
        }],
    );
    let f = frame(&mut ed, 20, 5);
    let rows = body(&f);
    let at = rows
        .iter()
        .position(|r| r == "f")
        .expect("the cursor's line");
    assert_eq!(rows[at..at + 3], ["f", "x", "y"], "{rows:?}");
}

#[test]
fn parts_of_virtual_lines_can_have_styles_of_their_own() {
    use greed_core::{Mark, VirtualLine};
    let mut ed = editor("a|");
    let buffer = ed.view(ed.main()).buffer;
    let line = VirtualLine {
        text: "let x = 2;".into(),
        styles: vec![(8..9, "diff.plus.change".into())],
        actions: Vec::new(),
    };
    ed.decorate(
        buffer,
        "diff",
        vec![Mark {
            range: 0..0,
            style: "diff.plus".into(),
            lines: vec![line],
            ..Mark::default()
        }],
    );
    let f = frame(&mut ed, 20, 3);
    assert_eq!(body(&f)[1], "let x = 2;");
    assert_eq!(tagged(&f, &Tag::from("diff.plus")).concat(), "let x = 2;");
    assert_eq!(tagged(&f, &Tag::from("diff.plus.change")), ["2"]);
}

#[test]
fn a_buffer_can_go_without_line_numbers() {
    let mut ed = editor("|one\ntwo");
    let buffer = ed.view(ed.main()).buffer;
    assert_eq!(rows(&frame(&mut ed, 12, 3))[0], "1 one");
    ed.set_line_numbers(buffer, false);
    assert_eq!(rows(&frame(&mut ed, 12, 3))[0], "one");
}

#[test]
fn views_remember_the_room_they_had() {
    let mut ed = editor("|one");
    let main = ed.main();
    assert_eq!(ed.view(main).size, None);
    let buffer = ed.view(main).buffer;
    ed.set_line_numbers(buffer, false);
    frame(&mut ed, 30, 10);
    // The status line takes a row.
    assert_eq!(ed.view(main).size, Some((9, 30)));
}

#[test]
fn panes_share_the_screen_with_a_line_between() {
    use greed_core::layout::Direction;
    let mut ed = editor("|left\ntwo");
    let main = ed.main();
    let buffer = ed.view(main).buffer;
    ed.set_line_numbers(buffer, false);
    let other = ed.create_buffer("scratch", "right");
    ed.set_line_numbers(other, false);
    let right = ed.split_pane(main, Direction::Right, Some(other)).unwrap();
    assert_eq!(ed.main(), right, "the new pane is active");
    let f = frame(&mut ed, 21, 4);
    assert_eq!(
        rows(&f),
        [
            "left      │right     ",
            "two       │          ",
            "          │          "
        ]
    );
    let below = ed.split_pane(right, Direction::Down, None).unwrap();
    let f = frame(&mut ed, 21, 6);
    assert_eq!(
        rows(&f),
        [
            "left      │right     ",
            "two       │          ",
            "          │──────────",
            "          │right     ",
            "          │          ",
        ]
    );
    // The cursor is in the focused pane.
    assert_eq!(f.cursor, Some(Position { col: 11, row: 3 }));
    assert_eq!(ed.view(below).area.map(|a| (a.x, a.y)), Some((11, 3)));
}

#[test]
fn a_zoomed_tab_shows_only_its_active_pane() {
    use greed_core::layout::Direction;
    let mut ed = editor("|one");
    let main = ed.main();
    let buffer = ed.view(main).buffer;
    ed.set_line_numbers(buffer, false);
    ed.split_pane(main, Direction::Right, None);
    ed.set_zoomed(true);
    assert_eq!(rows(&frame(&mut ed, 12, 2)), ["one"]);
}

#[test]
fn more_than_one_tab_shows_the_tabs_above() {
    let mut ed = editor("|one");
    let main = ed.main();
    let buffer = ed.view(main).buffer;
    ed.set_line_numbers(buffer, false);
    let first = ed.current_tab().id();
    ed.new_tab(Some(buffer));
    let f = frame(&mut ed, 30, 4);
    assert_eq!(rows(&f)[0], " 1 notes.md  2 notes.md       ");
    let screen = screen_rows(&f);
    let active: Vec<_> = screen[0]
        .spans
        .iter()
        .filter(|s| s.tags.contains(&Tag::TABLINE_ACTIVE))
        .map(|s| s.text.as_str())
        .collect();
    assert_eq!(active, [" 2 notes.md "]);
    ed.rename_tab(first, Some("work".into()));
    ed.switch_tab(first);
    assert_eq!(
        rows(&frame(&mut ed, 30, 4))[0],
        " 1 work  2 notes.md           "
    );
    assert_eq!(rows(&frame(&mut ed, 30, 4))[1].trim_end(), "one");
}

#[test]
fn image_marks_place_their_image_cut_to_the_view() {
    use greed_core::image::Image;
    use greed_core::render::{ImagePlacement, Rect};
    use greed_core::{Mark, MarkImage};
    use std::sync::Arc;

    let text: String = (0..20)
        .map(|i| format!("line {i}\n"))
        .collect::<Vec<_>>()
        .concat();
    let mut ed = editor(&format!("|{text}"));
    let buffer = ed.view(ed.main()).buffer;
    ed.set_line_numbers(buffer, false);
    let image = Image::from_pixels(4, 3, 3, &[0; 36]).unwrap();
    let id = ed.images_mut().insert(Arc::new(image));
    // An image 4 cells wide and 3 high from line 1, column 2.
    let start = "line 0\n".len() + 2;
    ed.decorate(
        buffer,
        "pictures",
        vec![Mark {
            range: start..start + "line 1\nline 2\nline".len(),
            style: "image".into(),
            image: Some(MarkImage {
                id,
                cols: 4,
                rows: 3,
                col: 0,
                row: 0,
            }),
            ..Mark::default()
        }],
    );
    let placed = |ed: &mut Editor| frame(ed, 20, 6).images;
    let rect = |x, y, width, height| Rect {
        x,
        y,
        width,
        height,
    };
    assert_eq!(
        placed(&mut ed),
        [ImagePlacement {
            id,
            rect: rect(2, 1, 4, 3),
            col: 0,
            row: 0,
            cols: 4,
            rows: 3
        }]
    );
    // Scrolled down to line 2, the image loses its first row.
    let main = ed.main();
    let line = |n: usize| (0..n).map(|i| format!("line {i}\n").len()).sum::<usize>();
    ed.view_mut(main).selection = greed_text::Selection::point(line(4));
    ed.view_mut(main).scroll = Scroll { line: 2, row: 0 };
    let shown = placed(&mut ed);
    assert_eq!(shown.len(), 1);
    assert_eq!((shown[0].rect, shown[0].row), (rect(2, 0, 4, 2), 1));
    // Scrolled past it, it's gone; an image nobody has is never placed.
    ed.view_mut(main).selection = greed_text::Selection::point(line(7));
    ed.view_mut(main).scroll = Scroll { line: 5, row: 0 };
    assert_eq!(placed(&mut ed), []);
}

/// `ranges` of the focused buffer drawn `scale` times bigger.
fn scaled(ed: &mut Editor, ranges: &[(std::ops::Range<usize>, u8)]) {
    use greed_core::Mark;
    let buffer = ed.view(ed.focus()).buffer;
    let marks = ranges
        .iter()
        .map(|(range, scale)| Mark {
            range: range.clone(),
            style: "markup.heading".into(),
            scale: *scale,
            ..Mark::default()
        })
        .collect();
    ed.decorate(buffer, "rich", marks);
}

/// Each row's spans as (text, scale), without the gutter.
fn scales(row: &Row) -> Vec<(String, u8)> {
    row.spans
        .iter()
        .filter(|s| !s.tags.contains(&Tag::GUTTER))
        .map(|s| (s.text.clone(), s.scale))
        .collect()
}

#[test]
fn scaled_text_takes_that_many_cells_across_and_rows_down() {
    let mut ed = editor("|# Big\nnext");
    scaled(&mut ed, &[(0..5, 2)]);
    let f = frame(&mut ed, 20, 5);
    assert_eq!(rows(&f), ["1 # Big", "", "2 next", ""]);
    let screen = screen_rows(&f);
    assert_eq!(scales(&screen[0]), [("# Big".to_owned(), 2)]);
    assert_eq!(screen[0].covers, 1, "the row below is part of it");
    assert_eq!(screen[1].covers, 0);
    assert_eq!(screen[2].covers, 0);
}

#[test]
fn sizes_mix_in_a_line_and_the_row_is_as_tall_as_the_largest() {
    let mut ed = editor("|ab cd");
    scaled(&mut ed, &[(0..2, 3)]);
    let f = frame(&mut ed, 20, 5);
    let screen = screen_rows(&f);
    assert_eq!(
        scales(&screen[0]),
        [("ab".to_owned(), 3), (" cd".to_owned(), 1)]
    );
    assert_eq!(screen[0].covers, 2);
    assert_eq!(rows(&f), ["1 ab cd", "", "", ""]);
}

#[test]
fn scaled_text_wraps_by_the_cells_it_takes() {
    // Eight cells of text: four characters at twice the size.
    let mut ed = editor("|abcdefgh");
    scaled(&mut ed, &[(0..8, 2)]);
    let f = frame(&mut ed, 10, 5);
    assert_eq!(rows(&f), ["1 abcd", "", "  efgh", ""]);
    let screen = screen_rows(&f);
    assert_eq!((screen[0].covers, screen[2].covers), (1, 1));
}

#[test]
fn scrolling_counts_the_rows_scaled_lines_take() {
    let text = "one\ntwo\nthree\nfour\nfive";
    let mut ed = editor(&format!("{text}|"));
    let ranges: Vec<_> = [0..3, 4..7, 8..13, 14..18, 19..23]
        .into_iter()
        .map(|r| (r, 2))
        .collect();
    scaled(&mut ed, &ranges);
    let f = frame(&mut ed, 20, 5);
    assert_eq!(rows(&f), ["4 four", "", "5 five", ""]);
    assert_eq!(f.cursor.map(|c| c.row), Some(2));
    assert_eq!(ed.view(ed.focus()).scroll, Scroll { line: 3, row: 0 });
}

#[test]
fn the_mouse_finds_scaled_text_in_any_of_its_cells() {
    let mut ed = editor("|ab\ncd");
    scaled(&mut ed, &[(0..2, 2)]);
    let renderer = Renderer::new(CellWidth);
    renderer.frame(
        &mut ed,
        Size {
            width: 20,
            height: 5,
        },
        &Status::Default { message: None },
        &Plain,
    );
    let view = ed.focus();
    // "a" takes text cells 0-1 and "b" 2-3, on rows 0 and 1.
    assert_eq!(renderer.byte_at(&ed, view, 1, 0), Some(0));
    assert_eq!(renderer.byte_at(&ed, view, 2, 1), Some(1));
    assert_eq!(renderer.byte_at(&ed, view, 0, 2), Some(3), "the next line");
}

#[test]
fn a_scaled_button_is_clicked_on_any_row_it_takes() {
    use greed_core::Mark;
    let mut ed = editor("|x");
    let buffer = ed.view(ed.focus()).buffer;
    ed.decorate(
        buffer,
        "rich",
        vec![Mark {
            range: 0..0,
            style: "button".into(),
            text: Some("go".into()),
            action: Some("run-it".into()),
            scale: 2,
            ..Mark::default()
        }],
    );
    let renderer = Renderer::new(CellWidth);
    renderer.frame(
        &mut ed,
        Size {
            width: 20,
            height: 5,
        },
        &Status::Default { message: None },
        &Plain,
    );
    // "1 " is the gutter, then "go" takes columns 2-5 on rows 0 and 1.
    for row in [0, 1] {
        let hit = renderer.hit(&ed, 3, row);
        assert_eq!(hit.action.as_deref(), Some("run-it"), "row {row}");
    }
    assert_eq!(renderer.hit(&ed, 3, 2).action, None);
}

#[test]
fn concealed_text_shows_as_its_mark_says_on_the_cursors_line() {
    use greed_core::{Mark, Reveal};
    // "- [ ] task": the box is bytes 2-5.
    let mut ed = editor("|- [ ] task");
    let buffer = ed.view(ed.main()).buffer;
    let shown = |ed: &mut Editor, reveal: Reveal, at: usize| {
        ed.decorate(
            buffer,
            "md",
            vec![Mark {
                range: 2..5,
                style: "notes.todo".into(),
                conceal: true,
                text: Some("☐".into()),
                reveal,
                ..Mark::default()
            }],
        );
        let main = ed.main();
        ed.view_mut(main).selection = greed_text::Selection::point(at);
        body(&frame(ed, 20, 2))[0].clone()
    };
    assert_eq!(
        shown(&mut ed, Reveal::Line, 0),
        "- [ ] task",
        "line: the cursor's line"
    );
    assert_eq!(shown(&mut ed, Reveal::Never, 3), "- ☐ task", "never");
    assert_eq!(
        shown(&mut ed, Reveal::Cursor, 2),
        "- ☐ task",
        "cursor: at the start, as a click puts it, it stays"
    );
    assert_eq!(
        shown(&mut ed, Reveal::Cursor, 3),
        "- [ ] task",
        "cursor: inside it shows"
    );
    assert_eq!(
        shown(&mut ed, Reveal::Cursor, 8),
        "- ☐ task",
        "cursor: elsewhere on the line"
    );
}

#[test]
fn markup_shown_only_while_typing_follows_the_editors_typing_reveal() {
    use greed_core::{Mark, Reveal};
    // "a [] b": the brackets drawn as a border, as a table's are.
    let mut ed = editor("a []| b");
    let buffer = ed.view(ed.main()).buffer;
    ed.decorate(
        buffer,
        "md",
        vec![Mark {
            range: 2..4,
            style: "table".into(),
            conceal: true,
            text: Some("│".into()),
            reveal: Reveal::Typing,
            ..Mark::default()
        }],
    );
    // Moving around, other markup opens with the cursor inside; this doesn't.
    ed.set_reveal(Reveal::Cursor);
    ed.set_typing_reveal(Reveal::Never);
    assert_eq!(body(&frame(&mut ed, 20, 2))[0], "a │ b");
    // Typing, it shows on the cursor's line as written.
    ed.set_reveal(Reveal::Line);
    ed.set_typing_reveal(Reveal::Line);
    assert_eq!(body(&frame(&mut ed, 20, 2))[0], "a [] b");
}

#[test]
fn markup_you_cant_edit_stays_hidden_while_typing() {
    use greed_core::{Mark, Reveal};
    // An agent's answer over the box you type in: the cursor clicked up into
    // the answer doesn't open its table's markup.
    let mut ed = editor("a [|] b\nc [] d");
    let buffer = ed.view(ed.main()).buffer;
    let mark = |at: usize, reveal: Reveal| Mark {
        range: at..at + 2,
        style: "table".into(),
        conceal: true,
        text: Some("│".into()),
        reveal,
        ..Mark::default()
    };
    ed.set_reveal(Reveal::Line);
    ed.set_typing_reveal(Reveal::Line);
    for reveal in [Reveal::Auto, Reveal::Typing] {
        ed.decorate(buffer, "md", vec![mark(2, reveal), mark(9, reveal)]);
        let main = ed.main();
        ed.set_readonly_before(buffer, Some(7));
        ed.view_mut(main).selection = greed_text::Selection::point(3);
        assert_eq!(body(&frame(&mut ed, 20, 3))[..2], ["a │ b", "c │ d"]);
        // In the part you write, it shows as written.
        ed.view_mut(main).selection = greed_text::Selection::point(10);
        assert_eq!(body(&frame(&mut ed, 20, 3))[..2], ["a │ b", "c [] d"]);
        ed.set_readonly_before(buffer, None);
        ed.set_readonly(buffer, true);
        assert_eq!(body(&frame(&mut ed, 20, 3))[..2], ["a │ b", "c │ d"]);
        ed.set_readonly(buffer, false);
    }
}

#[test]
fn a_cursor_on_hidden_text_shows_where_the_text_drawn_there_starts() {
    use greed_core::{Mark, Reveal};
    // "a [  ] b": the brackets and spaces are bytes 2-5, drawn as a border.
    let mut ed = editor("|a [  ] b");
    let buffer = ed.view(ed.main()).buffer;
    ed.decorate(
        buffer,
        "md",
        vec![
            Mark {
                range: 2..6,
                style: "table".into(),
                conceal: true,
                text: Some("│ ".into()),
                reveal: Reveal::Never,
                ..Mark::default()
            },
            Mark {
                range: 7..7,
                style: "hint".into(),
                text: Some("::".into()),
                ..Mark::default()
            },
        ],
    );
    let at = |ed: &mut Editor, pos: usize| {
        let main = ed.main();
        ed.view_mut(main).selection = greed_text::Selection::point(pos);
        frame(ed, 20, 2)
    };
    let f = at(&mut ed, 2);
    assert_eq!(body(&f)[0], "a │  ::b");
    assert_eq!(
        f.cursor,
        Some(Position { col: 4, row: 0 }),
        "on the border, its first cell"
    );
    let f = at(&mut ed, 4);
    assert_eq!(
        f.cursor,
        Some(Position { col: 6, row: 0 }),
        "inside the hidden text: on what's drawn next"
    );
    let f = at(&mut ed, 7);
    assert_eq!(
        f.cursor,
        Some(Position { col: 9, row: 0 }),
        "on shown text: past text a mark shows before it"
    );
}

#[test]
fn concealed_text_marked_auto_shows_as_the_editor_says() {
    use greed_core::{Mark, Reveal};
    let mut ed = editor("|- [ ] task");
    let buffer = ed.view(ed.main()).buffer;
    ed.decorate(
        buffer,
        "md",
        vec![Mark {
            range: 2..5,
            style: "notes.todo".into(),
            conceal: true,
            text: Some("☐".into()),
            reveal: Reveal::Auto,
            ..Mark::default()
        }],
    );
    let shown = |ed: &mut Editor, reveal: Reveal, at: usize| {
        ed.set_reveal(reveal);
        let main = ed.main();
        ed.view_mut(main).selection = greed_text::Selection::point(at);
        body(&frame(ed, 20, 2))[0].clone()
    };
    assert_eq!(shown(&mut ed, Reveal::Line, 0), "- [ ] task", "line");
    assert_eq!(shown(&mut ed, Reveal::Never, 0), "- ☐ task", "never");
    assert_eq!(
        shown(&mut ed, Reveal::Cursor, 3),
        "- [ ] task",
        "cursor, inside"
    );
    assert_eq!(
        shown(&mut ed, Reveal::Cursor, 0),
        "- ☐ task",
        "cursor, before"
    );
    assert_eq!(ed.reveal(), Reveal::Cursor);
    ed.set_reveal(Reveal::Auto);
    assert_eq!(
        ed.reveal(),
        Reveal::Line,
        "auto isn't a way to reveal of its own"
    );
}

#[test]
fn a_cursor_on_hidden_text_shows_on_the_first_character_after_it() {
    use greed_core::{Mark, Reveal};
    // "# Plan" with its "# " hidden, as Markdown shows a heading.
    let mut ed = editor("|# Plan\nnext");
    let buffer = ed.view(ed.main()).buffer;
    ed.decorate(
        buffer,
        "md",
        vec![Mark {
            range: 0..2,
            style: "markdown.marker".into(),
            conceal: true,
            reveal: Reveal::Never,
            ..Mark::default()
        }],
    );
    let f = frame(&mut ed, 20, 3);
    assert_eq!(body(&f)[0], "Plan");
    // Line numbers take two cells; "P" is the first shown.
    let cursor = f.cursor.expect("the cursor shows");
    assert_eq!((cursor.col, cursor.row), (2, 0));
}

#[test]
fn floats_can_hide_go_without_a_border_and_label_their_border() {
    use greed_core::render::grid::compose;
    use greed_core::theme::Medium;
    use greed_core::{Anchor, Extent, FloatOptions, VirtualLine};
    let mut ed = editor("|main");
    let options = FloatOptions {
        title: Some("term".into()),
        width: Extent::Cells(20),
        height: Extent::Cells(4),
        anchor: Anchor::Top,
        focus: false,
        x: Some(Extent::Cells(0)),
        y: Some(Extent::Cells(0)),
        tab: false,
        label: Some(VirtualLine {
            text: "‹ 2/3 ›".into(),
            styles: vec![(0..3, "ui.float.title".into())],
            actions: Vec::new(),
        }),
        footer: Some(VirtualLine::from("○●○")),
        border: true,
        hidden: false,
        shared: false,
    };
    let boxed = ed.create_buffer("x", "boxed");
    let hidden = ed.create_buffer("x", "hidden");
    let bare = ed.create_buffer("x", "bare");
    ed.float(boxed, options.clone());
    ed.float(
        hidden,
        FloatOptions {
            hidden: true,
            ..options.clone()
        },
    );
    ed.float(
        bare,
        FloatOptions {
            border: false,
            title: None,
            width: Extent::Cells(10),
            height: Extent::Cells(1),
            y: Some(Extent::Cells(6)),
            ..options
        },
    );
    let f = frame(&mut ed, 20, 9);
    assert_eq!(floats(&f).len(), 2, "the hidden one isn't drawn");
    let bare_rect = floats(&f)[1].rect;
    assert_eq!(
        (bare_rect.x, bare_rect.y, bare_rect.width, bare_rect.height),
        (0, 6, 10, 1),
        "without a border the text takes the whole box"
    );
    let grid = compose(&f, Medium::Tui);
    let line = |y: usize| grid[y].iter().map(|c| c.text.as_str()).collect::<String>();
    assert_eq!(line(0), "┌─ term ─ ‹ 2/3 › ─┐");
    assert_eq!(line(3), "└────── ○●○ ───────┘");
    assert_eq!(line(6), "bare                ");
}

#[test]
fn a_rounded_float_gets_rounded_corners_in_the_terminal_where_the_theme_says() {
    use greed_core::render::grid::compose;
    use greed_core::theme::{Entry, Medium, Style};
    use greed_core::{Anchor, Extent, FloatOptions};
    let rounded = Style {
        rounded: Some(true),
        ..Style::default()
    };
    let corners = |entry: Entry| {
        let mut ed = editor("|main");
        ed.theme_mut().set("ui.float", entry);
        let float = ed.create_buffer("x", "boxed");
        ed.float(
            float,
            FloatOptions {
                title: None,
                width: Extent::Cells(6),
                height: Extent::Cells(1),
                anchor: Anchor::Top,
                focus: false,
                x: Some(Extent::Cells(0)),
                y: Some(Extent::Cells(0)),
                tab: false,
                label: None,
                footer: None,
                border: true,
                hidden: false,
                shared: false,
            },
        );
        let f = frame(&mut ed, 12, 4);
        let grid = compose(&f, Medium::Tui);
        let line = |y: usize| grid[y].iter().map(|c| c.text.as_str()).collect::<String>();
        (line(0), line(2))
    };
    let (top, bottom) = corners(Entry::new(rounded));
    assert!(
        top.starts_with("╭────╮") && bottom.starts_with("╰────╯"),
        "{top}\n{bottom}"
    );
    let only_window = corners(Entry {
        gui: rounded,
        ..Entry::default()
    });
    assert!(only_window.0.starts_with("┌────┐"), "{}", only_window.0);
    let only_terminal = corners(Entry {
        tui: rounded,
        ..Entry::default()
    });
    assert!(only_terminal.0.starts_with("╭────╮"), "{}", only_terminal.0);
}

#[test]
fn a_click_on_a_floats_border_label_or_footer_finds_its_action() {
    use greed_core::{Anchor, Extent, FloatOptions, VirtualLine};
    let mut ed = editor("|main");
    // ‹ and › are three bytes each.
    let label = VirtualLine {
        text: "‹ 2/3 ›".into(),
        styles: Vec::new(),
        actions: vec![
            (0..3, "float-previous".into()),
            (8..11, "float-next".into()),
        ],
    };
    let footer = VirtualLine {
        text: "○●○".into(),
        styles: Vec::new(),
        actions: vec![(0..3, "float-go 1".into()), (6..9, "float-go 3".into())],
    };
    let boxed = ed.create_buffer("x", "boxed");
    ed.float(
        boxed,
        FloatOptions {
            title: Some("term".into()),
            width: Extent::Cells(20),
            height: Extent::Cells(4),
            anchor: Anchor::Top,
            focus: false,
            x: Some(Extent::Cells(0)),
            y: Some(Extent::Cells(0)),
            tab: false,
            label: Some(label),
            footer: Some(footer),
            border: true,
            hidden: false,
            shared: false,
        },
    );
    let renderer = Renderer::new(CellWidth);
    let size = Size {
        width: 20,
        height: 9,
    };
    renderer.frame(&mut ed, size, &Status::Default { message: None }, &Plain);
    let at = |col, row| renderer.hit(&ed, col, row).action.map(|a| a.to_string());
    // As drawn: "┌─ term ─ ‹ 2/3 › ─┐" and "└────── ○●○ ───────┘".
    assert_eq!(at(10, 0).as_deref(), Some("float-previous"));
    assert_eq!(at(12, 0), None, "a part without one");
    assert_eq!(at(16, 0).as_deref(), Some("float-next"));
    assert_eq!(at(3, 0), None, "the title");
    assert_eq!(at(8, 3).as_deref(), Some("float-go 1"));
    assert_eq!(at(9, 3), None, "the dot without one");
    assert_eq!(at(10, 3).as_deref(), Some("float-go 3"));
    assert_eq!(
        renderer.hit(&ed, 10, 0).border,
        Some("top"),
        "still the border"
    );
}

#[test]
fn other_clients_cursors_and_selections_show_in_their_colors() {
    let mut ed = editor("|hello world");
    let view = ed.focus();
    let second = ClientId(2);
    assert!(ed.add_client(second));
    ed.set_acting(second);
    ed.view_mut(view).selection = Selection::single(6, 11);
    let color = ed.client_state(second).unwrap().color();
    ed.set_acting(ClientId(1));
    let f = frame(&mut ed, 20, 2);
    let peer = |what: &str| Tag::from(format!("ui.{what}.peer.{color}").as_str());
    assert_eq!(tagged(&f, &peer("selection")), ["worl", "d"]);
    assert_eq!(tagged(&f, &peer("cursor")), ["d"]);
    assert!(
        tagged(&f, &Tag::SELECTION).is_empty(),
        "the first client's is empty"
    );
    // The second sees the first's cursor in its color.
    ed.set_acting(second);
    let first_color = ed.client_state(ClientId(1)).unwrap().color();
    let f = frame(&mut ed, 20, 2);
    let first = Tag::from(format!("ui.cursor.peer.{first_color}").as_str());
    assert_eq!(tagged(&f, &first), ["h"]);
    assert_eq!(tagged(&f, &Tag::SELECTION), ["world"]);
    // A client that went isn't drawn.
    ed.set_acting(ClientId(1));
    ed.park_client(second);
    let f = frame(&mut ed, 20, 2);
    assert!(tagged(&f, &peer("cursor")).is_empty());
}

/// An editor showing `lines` numbered lines without line numbers, laid out
/// at a screen size of `rows` by `cols`, like a terminal sized for another
/// client, the cursor on line `at`.
fn sized_screen(lines: usize, rows: u16, cols: u16, at: usize) -> Editor {
    sized_screen_keeping(lines, rows, cols, at, None)
}

/// As `sized_screen`, keeping row `keep` of the screen in sight, like where
/// a terminal's program has its cursor.
fn sized_screen_keeping(
    lines: usize,
    rows: u16,
    cols: u16,
    at: usize,
    keep: Option<u16>,
) -> Editor {
    let text: Vec<String> = (0..lines).map(|n| format!("line {n}")).collect();
    let mut ed = Editor::new(ClientId(1));
    let (buffer, view) = ed.open("terminal", &text.join("\n"), None);
    ed.set_line_numbers(buffer, false);
    ed.set_screen_size(
        buffer,
        Some(greed_core::ScreenSize {
            rows,
            cols,
            note: Some("sized for tui@desk".into()),
            cursor_row: keep,
        }),
    );
    let pos = text[..at].iter().map(|l| l.len() + 1).sum();
    ed.view_mut(view).selection = Selection::point(pos);
    ed
}

/// Each row's text, as `compose` draws them for a terminal.
fn composed(frame: &Frame) -> Vec<String> {
    use greed_core::render::grid::compose;
    compose(frame, greed_core::theme::Medium::Tui)
        .iter()
        .map(|row| {
            row.iter()
                .map(|c| c.text.as_str())
                .collect::<String>()
                .trim_end()
                .to_owned()
        })
        .collect()
}

#[test]
fn a_screen_shows_its_buffers_last_lines_cropped_to_the_programs_cursor() {
    // Fifteen lines, the screen the last ten; six rows of room.
    let mut ed = sized_screen_keeping(15, 10, 12, 0, Some(2));
    let f = frame(&mut ed, 30, 7);
    assert_eq!(
        f.surfaces[0].rows[0].text(),
        "line 5",
        "the screen's first line"
    );
    let shown = composed(&f);
    assert_eq!(
        (&*shown[0], &*shown[5]),
        ("line 5", "line 10"),
        "row 2 in sight"
    );
    // The client's own cursor, up in the scrollback, isn't on screen.
    assert_eq!(greed_core::render::grid::cursor(&f), None);
    // Without a row to keep, nor the cursor in the screen, the bottom shows.
    let mut ed = sized_screen(15, 10, 12, 0);
    let f = frame(&mut ed, 30, 7);
    let shown = composed(&f);
    assert_eq!((&*shown[0], &*shown[5]), ("line 9", "line 14"));
}

#[test]
fn a_buffer_with_a_screen_size_is_laid_out_at_it_whatever_room_its_view_has() {
    use greed_core::render::grid::{compose, cursor};
    use greed_core::theme::Medium;
    // Six rows of room, a screen of ten: the last line is the cursor's.
    let mut ed = sized_screen(10, 10, 12, 9);
    let f = frame(&mut ed, 30, 7);
    let pane = &f.surfaces[0];
    assert_eq!(pane.rect.height, 6);
    assert_eq!(pane.rows.len(), 10, "laid out at the screen's size");
    assert_eq!(
        pane.content,
        Some(Size {
            width: 12,
            height: 10
        })
    );
    assert_eq!(pane.note.as_deref(), Some("sized for tui@desk"));
    // The view says the room it has, for its own client to follow.
    let view = ed.view(ed.focus());
    assert_eq!(view.size, Some((6, 30)));

    // A terminal crops it to the rows with the cursor, which moves up with
    // them; no note, as nothing's left over.
    let text = |grid: Vec<Vec<greed_core::render::grid::Cell>>| -> Vec<String> {
        grid.iter()
            .map(|row| row.iter().map(|c| c.text.as_str()).collect::<String>())
            .collect()
    };
    let shown = text(compose(&f, Medium::Tui));
    assert_eq!(shown[0].trim_end(), "line 4");
    assert_eq!(shown[5].trim_end(), "line 9");
    let at = cursor(&f).unwrap();
    assert_eq!((at.row, f.cursor.unwrap().row), (5, 9));

    // The cursor near the top: the rows from the top show.
    let mut ed = sized_screen(10, 10, 12, 1);
    let f = frame(&mut ed, 30, 7);
    let shown = text(compose(&f, Medium::Tui));
    assert_eq!(shown[0].trim_end(), "line 0");
    assert_eq!(cursor(&f).unwrap().row, 1);
}

#[test]
fn a_screen_smaller_than_the_view_leaves_room_with_its_note() {
    use greed_core::render::grid::compose;
    use greed_core::theme::Medium;
    let mut ed = sized_screen(3, 3, 12, 0);
    let f = frame(&mut ed, 30, 7);
    let rows: Vec<String> = compose(&f, Medium::Tui)
        .iter()
        .map(|row| row.iter().map(|c| c.text.as_str()).collect::<String>())
        .collect();
    assert_eq!(rows[0].trim_end(), "line 0");
    assert_eq!(rows[2].trim_end(), "line 2");
    assert_eq!(rows[3].trim(), "", "nothing below the screen");
    assert!(
        rows[5].ends_with("sized for tui@desk"),
        "the note at the bottom right: {:?}",
        rows[5]
    );
}

#[test]
fn a_named_buffer_is_called_by_its_name_in_the_tab_line_a_float_and_the_status_line() {
    use greed_core::{Anchor, Extent};
    let mut ed = editor("|main");
    let term = ed.create_buffer("terminal", "$ ");
    ed.set_buffer_name(term, Some("nu ~/src"));
    assert_eq!(ed.buffer(term).title(), "nu ~/src");
    let mut options = float_options(Extent::Cells(16), Extent::Cells(4), Anchor::Center);
    options.tab = true;
    let float = ed.float(term, options);
    let f = frame(&mut ed, 30, 9);
    let Role::Float { title, .. } = &floats(&f)[0].role else {
        panic!("a float")
    };
    assert_eq!(title.as_deref(), Some("nu ~/src"), "named on its border");
    // Focused, it's what the status line is about, as one of the tab's.
    ed.set_focus(float);
    let f = frame(&mut ed, 30, 9);
    assert!(
        status(&f).text().contains("nu ~/src"),
        "{}",
        status(&f).text()
    );
    // A tab showing it is called by it, and a new file without a path is
    // "untitled".
    ed.new_tab(Some(term));
    ed.new_tab(None);
    let f = frame(&mut ed, 60, 9);
    let tabs = screen_rows(&f)[0].text();
    assert!(
        tabs.contains("2 nu ~/src") && tabs.contains("3 untitled"),
        "{tabs}"
    );
    ed.set_buffer_name(term, None);
    assert_eq!(ed.buffer(term).title(), "terminal", "its kind, unnamed");
}

#[test]
fn a_plain_mark_draws_its_text_without_syntax_highlighting() {
    use greed_core::Mark;
    use greed_core::syntax::Highlight;
    use std::sync::Arc;

    let mut ed = editor("|~a~ ~b~");
    let buffer = ed.view(ed.focus()).buffer;
    let highlights = vec![
        Highlight {
            range: 0..3,
            capture: Arc::from("markup.strikethrough"),
            marked: false,
        },
        Highlight {
            range: 4..7,
            capture: Arc::from("markup.strikethrough"),
            marked: false,
        },
    ];
    ed.decorate(
        buffer,
        "transcript",
        vec![Mark {
            range: 4..7,
            style: "x".into(),
            plain: true,
            ..Mark::default()
        }],
    );
    let f = Renderer::new(CellWidth).frame(
        &mut ed,
        Size {
            width: 20,
            height: 2,
        },
        &Status::Default { message: None },
        &Fixed { highlights },
    );
    let struck: Vec<String> = screen_rows(&f)[0]
        .spans
        .iter()
        .filter(|s| s.tags.iter().any(|t| t.name() == "markup.strikethrough"))
        .map(|s| s.text.clone())
        .collect();
    assert_eq!(struck, ["~a~"], "only the text outside the plain mark");
}

#[test]
fn a_marked_language_colours_over_plain_and_the_marks_styles() {
    use greed_core::Mark;
    use greed_core::syntax::Highlight;
    use std::sync::Arc;

    let mut ed = editor("|run ls -la");
    let buffer = ed.view(ed.focus()).buffer;
    let h = |range, capture: &str, marked| Highlight {
        range,
        capture: Arc::from(capture),
        marked,
    };
    let highlights = vec![
        h(0..11, "text.paragraph", false),
        h(4..6, "function", true),
        h(7..11, "constant", true),
    ];
    ed.decorate(
        buffer,
        "transcript",
        vec![Mark {
            range: 0..11,
            style: "diff.minus".into(),
            plain: true,
            ..Mark::default()
        }],
    );
    let f = Renderer::new(CellWidth).frame(
        &mut ed,
        Size {
            width: 20,
            height: 2,
        },
        &Status::Default { message: None },
        &Fixed { highlights },
    );
    let tags_of = |text: &str| -> Vec<String> {
        let span = screen_rows(&f)[0]
            .spans
            .iter()
            .find(|s| s.text.contains(text))
            .cloned()
            .unwrap_or_else(|| panic!("{text} drawn"));
        span.tags.iter().map(|t| t.name().to_owned()).collect()
    };
    assert_eq!(
        tags_of("run"),
        ["diff.minus"],
        "the buffer's own is left out"
    );
    assert_eq!(
        tags_of("ls"),
        ["diff.minus", "function"],
        "the mark's language on top"
    );
    assert_eq!(tags_of("-la"), ["diff.minus", "constant"]);
}

#[test]
fn a_message_of_several_lines_shows_its_first_on_the_status_line() {
    let mut ed = editor("|x");
    let f = Renderer::new(CellWidth).frame(
        &mut ed,
        Size {
            width: 40,
            height: 3,
        },
        &Status::Default {
            message: Some("it failed\nstack traceback:\n\tsomewhere"),
        },
        &Plain,
    );
    let text = status(&f).text();
    assert!(text.contains("it failed …"), "{text}");
    assert!(
        !text.contains("traceback") && !text.contains('\n'),
        "{text}"
    );
}

#[test]
fn a_narrowed_view_shows_only_its_lines_wherever_the_cursor_is() {
    let mut ed = editor("a\nb\nc\nd\ne|");
    let main = ed.main();
    ed.narrow(main, Some(&(1..3)));
    assert_eq!(
        body(&frame(&mut ed, 20, 5))[..3],
        ["b", "c", ""],
        "the cursor on e doesn't show it"
    );
    ed.view_mut(main).scroll = Scroll { line: 4, row: 0 };
    assert_eq!(
        body(&frame(&mut ed, 20, 5))[..2],
        ["b", "c"],
        "nor scrolling past"
    );

    ed.narrow(main, None);
    ed.view_mut(main).scroll = Scroll::default();
    assert_eq!(body(&frame(&mut ed, 20, 6))[..5], ["a", "b", "c", "d", "e"]);
}

#[test]
fn lines_that_dont_wrap_are_cut_at_the_edge_marked_and_scroll_sideways_to_the_cursor() {
    use greed_core::Mark;
    let mut ed = editor("|abcdefghijklmnopqrstuvwxyz\nwrapped words go on and on\n");
    let buffer = ed.view(ed.main()).buffer;
    ed.decorate(
        buffer,
        "table",
        vec![Mark {
            range: 0..26,
            nowrap: true,
            ..Mark::default()
        }],
    );
    let shown = body(&frame(&mut ed, 12, 6));
    assert_eq!(
        shown[0], "abcdefghi›",
        "cut at the edge, saying there's more"
    );
    assert_eq!(shown[1].trim_end(), "wrapped", "other lines still wrap");

    let main = ed.main();
    ed.view_mut(main).selection = greed_text::Selection::point(25);
    let shown = body(&frame(&mut ed, 12, 6));
    assert_eq!(
        shown[0], "‹stuvwxyz",
        "scrolled to show the cursor on z, a cell from the edge"
    );
    assert_eq!(ed.view(main).columns, 17);

    ed.view_mut(main).selection = greed_text::Selection::point(2);
    let shown = body(&frame(&mut ed, 12, 6));
    assert_eq!(
        shown[0], "‹cdefghij›",
        "back as little as shows it, clear of the mark"
    );
}

#[test]
fn a_scene_with_a_negative_row_starts_below_its_mark() {
    use greed_core::{Mark, MarkScene, VirtualLine};
    // A chart's comment line, the chart drawn under it as lines of its own.
    let mut ed = editor("<!-- chart -->|\ntail");
    let buffer = ed.view(ed.main()).buffer;
    let id = ed.scenes_mut().insert(greed_core::scene::Spec::default());
    ed.decorate(
        buffer,
        "chart",
        vec![
            Mark {
                range: 0..14,
                style: "".into(),
                lines: vec![VirtualLine::from("⠉⠉"), VirtualLine::from("⣀⣀")],
                ..Mark::default()
            },
            Mark {
                range: 0..0,
                style: "".into(),
                scene: Some(MarkScene {
                    id,
                    cols: 2,
                    rows: 2,
                    col: 0,
                    row: -1,
                }),
                ..Mark::default()
            },
        ],
    );
    let placed = frame(&mut ed, 20, 8).scenes;
    assert_eq!(placed.len(), 1);
    assert_eq!(
        (placed[0].rect.y, placed[0].rect.height, placed[0].row),
        (1, 2, 0),
        "over the two lines under the comment, which stays in sight"
    );
}

#[test]
fn a_scene_is_placed_over_its_text_only_while_every_line_of_it_shows() {
    use greed_core::{Mark, MarkScene};
    // The chart's characters are lines 1 to 3; the cursor is after them.
    let mut ed = editor("head\n⠉⠉\n⠒⠒\n⣀⣀\ntail|");
    let buffer = ed.view(ed.main()).buffer;
    let id = ed.scenes_mut().insert(greed_core::scene::Spec::default());
    let scene = |to: usize| Mark {
        range: 5..to,
        style: "".into(),
        scene: Some(MarkScene {
            id,
            cols: 2,
            rows: 3,
            col: 0,
            row: 0,
        }),
        ..Mark::default()
    };
    // Over its three lines, each a row: placed.
    let end = "head\n⠉⠉\n⠒⠒\n⣀⣀".len();
    ed.decorate(buffer, "chart", vec![scene(end)]);
    let placed = frame(&mut ed, 20, 8).scenes;
    assert_eq!(placed.len(), 1);
    assert_eq!((placed[0].rect.y, placed[0].rect.height), (1, 3));
    // Its lines folded away under the first: the characters show, as they
    // are, and nothing is drawn over what's after them.
    let mut folded = vec![scene(end)];
    folded.push(Mark {
        range: 5..end,
        style: "fold".into(),
        fold: true,
        ..Mark::default()
    });
    ed.decorate(buffer, "chart", folded);
    assert!(
        frame(&mut ed, 20, 8).scenes.is_empty(),
        "not over the text after it"
    );
    // Over fewer lines than its rows, as when its text changed: not placed.
    ed.decorate(buffer, "chart", vec![scene(10)]);
    assert!(frame(&mut ed, 20, 8).scenes.is_empty());
    // A line added under its last line, as a shell adds space under a
    // block, is below it: placed. One between its lines isn't.
    let under = |line_end: usize| Mark {
        range: line_end..line_end,
        style: "".into(),
        lines: vec![greed_core::VirtualLine::from("")],
        ..Mark::default()
    };
    ed.decorate(buffer, "chart", vec![scene(end), under(end)]);
    assert_eq!(frame(&mut ed, 20, 8).scenes.len(), 1, "space under it");
    let middle = "head\n⠉⠉".len();
    ed.decorate(buffer, "chart", vec![scene(end), under(middle)]);
    assert!(
        frame(&mut ed, 20, 8).scenes.is_empty(),
        "a line between its lines"
    );
}

#[test]
fn a_panels_background_reaches_its_edges_past_its_text() {
    use greed_core::render::grid::compose;
    use greed_core::theme::{Color, Entry, Medium, Style};
    use greed_core::{Extent, PanelOptions, Side};
    let mut ed = editor("hello|");
    let shade = Color::Rgb(1, 2, 3);
    ed.theme_mut().set(
        "ui.panel",
        Entry::new(Style {
            bg: Some(shade),
            ..Style::default()
        }),
    );
    let tree = ed.create_buffer("tree", "src/");
    ed.panel(
        tree,
        PanelOptions {
            side: Side::Left,
            width: Extent::Cells(8),
            title: None,
            focus: false,
            stack: None,
            height: None,
            fit: false,
            folded: false,
            label: None,
        },
    );
    let f = frame(&mut ed, 20, 4);
    let grid = compose(&f, Medium::Tui);
    for (y, row) in grid.iter().take(3).enumerate() {
        for (x, cell) in row.iter().take(7).enumerate() {
            assert_eq!(cell.style.bg, Some(shade), "cell {x},{y}: {:?}", cell.text);
        }
    }
}

#[test]
fn a_whole_row_style_stays_off_a_views_padding() {
    use greed_core::{Mark, Padding};
    let mut ed = editor("|one");
    let view = ed.focus();
    let buffer = ed.view(view).buffer;
    ed.decorate(
        buffer,
        "card",
        vec![Mark {
            range: 0..3,
            style: "card".into(),
            line: true,
            ..Mark::default()
        }],
    );
    ed.set_padding(
        view,
        Padding {
            top: 0,
            left: 2,
            right: 0,
        },
    );
    let f = frame(&mut ed, 12, 3);
    let row = &screen_rows(&f)[0];
    assert_eq!(row.tags.as_slice(), [Tag::from("card")]);
    assert_eq!(row.spans[0].text, "  ");
    assert_eq!(
        row.spans[0].tags.as_slice(),
        [Tag::TEXT],
        "the margin is drawn as the pane's own text, over the card"
    );
}

#[test]
fn a_right_margin_narrows_the_text_and_a_card_stops_before_it() {
    use greed_core::{Mark, Padding};
    let mut ed = editor("|one two three four");
    let view = ed.focus();
    let buffer = ed.view(view).buffer;
    ed.decorate(
        buffer,
        "card",
        vec![Mark {
            range: 0..3,
            style: "card".into(),
            line: true,
            ..Mark::default()
        }],
    );
    ed.set_line_numbers(buffer, false);
    ed.set_padding(
        view,
        Padding {
            top: 0,
            left: 1,
            right: 3,
        },
    );
    let f = frame(&mut ed, 12, 3);
    let row = &screen_rows(&f)[0];
    let last = row.spans.last().expect("a margin");
    assert_eq!(
        (last.text.as_str(), last.tags.as_slice()),
        ("   ", [Tag::TEXT].as_slice())
    );
    let width: usize = row.spans.iter().map(|s| s.text.chars().count()).sum();
    assert_eq!(width, 12, "{row:?}");
}

#[test]
fn a_cards_blank_line_keeps_its_left_margin() {
    use greed_core::{Mark, Padding};
    let mut ed = editor("|one\n\nthree");
    let view = ed.focus();
    let buffer = ed.view(view).buffer;
    ed.decorate(
        buffer,
        "card",
        vec![Mark {
            range: 0..10,
            style: "card".into(),
            line: true,
            ..Mark::default()
        }],
    );
    ed.set_line_numbers(buffer, false);
    ed.set_padding(
        view,
        Padding {
            top: 0,
            left: 2,
            right: 1,
        },
    );
    let f = frame(&mut ed, 12, 4);
    let blank = &screen_rows(&f)[1];
    let first = blank.spans.first().expect("a margin");
    assert_eq!(
        (first.text.as_str(), first.tags.as_slice()),
        ("  ", [Tag::TEXT].as_slice()),
        "{blank:?}"
    );
}

#[test]
fn a_click_on_a_panels_title_finds_it_whatever_its_margin() {
    use greed_core::{Extent, Padding, PanelOptions, Side};
    let mut ed = editor("hello|");
    let list = ed.create_buffer("tree", "src/");
    let panel = ed.panel(
        list,
        PanelOptions {
            side: Side::Left,
            width: Extent::Cells(8),
            title: Some("Files".into()),
            focus: false,
            stack: None,
            height: None,
            fit: false,
            folded: false,
            label: None,
        },
    );
    ed.set_padding(
        panel,
        Padding {
            top: 2,
            left: 1,
            right: 0,
        },
    );
    let renderer = Renderer::new(CellWidth);
    let size = Size {
        width: 30,
        height: 8,
    };
    renderer.frame(&mut ed, size, &Status::Default { message: None }, &Plain);
    let hit = renderer.hit(&ed, 2, 0);
    assert_eq!(
        (hit.view, hit.border),
        (Some(panel), Some("top")),
        "{hit:?}"
    );
    assert_eq!(renderer.hit(&ed, 2, 2).border, None, "its margin isn't");
    // Resizing it counts its margin as part of it.
    let before = main_rect(&frame(&mut ed, 30, 8)).x;
    assert!(ed.resize_pane(panel, greed_core::layout::Direction::Right, 2));
    assert_eq!(main_rect(&frame(&mut ed, 30, 8)).x, before + 2);
}

#[test]
fn panes_with_margins_still_meet_at_the_line_between() {
    use greed_core::Padding;
    use greed_core::layout::Direction;
    let mut ed = editor("|left");
    let main = ed.main();
    ed.set_line_numbers(ed.view(main).buffer, false);
    let other = ed.create_buffer("scratch", "right");
    ed.set_line_numbers(other, false);
    let right = ed.split_pane(main, Direction::Right, Some(other)).unwrap();
    let margin = Padding {
        top: 1,
        left: 1,
        right: 1,
    };
    ed.set_padding(main, margin);
    ed.set_padding(right, margin);
    let renderer = Renderer::new(CellWidth);
    let size = Size {
        width: 21,
        height: 4,
    };
    renderer.frame(&mut ed, size, &Status::Default { message: None }, &Plain);
    assert_eq!(ed.neighbor(main, Direction::Right), Some(right));
    assert_eq!(ed.neighbor(right, Direction::Left), Some(main));
    // The line between is at column 10, past the left pane's right margin.
    let line = renderer.hit(&ed, 10, 1);
    assert_eq!(
        (line.view, line.edge),
        (Some(main), Some("right")),
        "{line:?}"
    );
    let margin = renderer.hit(&ed, 9, 1);
    assert_eq!(
        (margin.view, margin.edge, margin.pos),
        (Some(main), None, None)
    );
}

#[test]
fn the_lines_around_the_pane_your_keys_go_to_are_its_frame() {
    use greed_core::layout::Direction;
    use greed_core::render::grid::compose;
    use greed_core::theme::{Color, Entry, Medium, Style};
    let mut ed = editor("|left");
    let main = ed.main();
    let right = ed.split_pane(main, Direction::Right, None).unwrap();
    let below = ed.split_pane(right, Direction::Down, None).unwrap();
    // Margins inside the panes don't keep their lines apart from them.
    let margin = greed_core::Padding {
        top: 1,
        left: 1,
        right: 1,
    };
    for view in [main, right, below] {
        ed.set_padding(view, margin);
    }
    let red = Style {
        fg: Color::parse("red"),
        ..Style::default()
    };
    ed.theme_mut().set(
        "ui.pane.border.active",
        Entry {
            style: red,
            ..Entry::default()
        },
    );
    let f = frame(&mut ed, 21, 6);
    assert_eq!(f.focused, Some(SurfaceId::View(below)));
    let grid = compose(&f, Medium::Tui);
    let fg = |x: usize, y: usize| grid[y][x].style.fg;
    assert_eq!(fg(10, 3), red.fg, "the line beside it");
    assert_eq!(grid[3][10].text, "┃", "heavy");
    assert_eq!(fg(14, 2), red.fg, "and the one over it");
    assert_ne!(fg(10, 0), red.fg, "but not beside another pane");
    ed.set_focus(main);
    let f = frame(&mut ed, 21, 6);
    let grid = compose(&f, Medium::Tui);
    let fg = |x: usize, y: usize| grid[y][x].style.fg;
    assert_eq!(fg(10, 0), red.fg);
    assert_eq!(fg(10, 4), red.fg, "all the way down its side");
    assert_ne!(fg(14, 2), red.fg, "the line between the others isn't");
}

#[test]
fn a_pane_your_keys_dont_go_to_shows_where_its_cursor_waits() {
    use greed_core::layout::Direction;
    let mut ed = editor("le|ft");
    let main = ed.main();
    let buffer = ed.view(main).buffer;
    ed.set_line_numbers(buffer, false);
    ed.split_pane(main, Direction::Right, None).unwrap();
    let f = frame(&mut ed, 21, 4);
    assert_eq!(
        tagged(&f, &Tag::CURSOR_INACTIVE),
        ["f"],
        "the left pane's cursor, not the focused one's"
    );
    ed.set_focus(main);
    let f = frame(&mut ed, 21, 4);
    assert_eq!(
        tagged(&f, &Tag::CURSOR_INACTIVE),
        ["f"],
        "now the right one's"
    );
}
