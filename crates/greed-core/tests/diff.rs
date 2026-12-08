use greed_core::diff::line_changes;

/// `old` with the changes applied, last first so offsets stay valid.
fn apply(old: &str, changes: &[(std::ops::Range<usize>, String)]) -> String {
    let mut text = old.to_owned();
    for (range, new) in changes.iter().rev() {
        text.replace_range(range.clone(), new);
    }
    text
}

#[test]
fn changes_are_whole_lines_and_turn_old_into_new() {
    let old = "a\nb\nc\nd\n";
    let new = "a\nB\nc\nd\ne\n";
    let changes = line_changes(old, new);
    assert_eq!(
        changes,
        [(2..4, "B\n".to_owned()), (8..8, "e\n".to_owned())]
    );
    assert_eq!(apply(old, &changes), new);
}

#[test]
fn edge_cases_round_trip() {
    for (old, new) in [
        ("", "new file\n"),
        ("gone\n", ""),
        ("same\n", "same\n"),
        ("no newline", "no newline\nnow two"),
        ("x\ny\nz\n", "z\ny\nx\n"),
    ] {
        assert_eq!(
            apply(old, &line_changes(old, new)),
            new,
            "{old:?} -> {new:?}"
        );
    }
    assert!(line_changes("same\n", "same\n").is_empty());
}

#[test]
fn unified_shows_changed_lines_with_three_around_them() {
    for (old, new, hunks) in [
        (
            "a\nb\nc\nd\ne\nf\ng\nc\nd\ne\n",
            "A\nb\nc\nd\ne\nf\ng\nE\n",
            "@@ -1,10 +1,8 @@\n-a\n+A\n b\n c\n d\n e\n f\n g\n-c\n-d\n-e\n+E\n",
        ),
        ("", "x\ny\nz\n", "@@ -0,0 +1,3 @@\n+x\n+y\n+z\n"),
        ("x\ny\nz\n", "", "@@ -1,3 +0,0 @@\n-x\n-y\n-z\n"),
        (
            "unknown",
            "nope",
            "@@ -1 +1 @@\n-unknown\n\\ No newline at end of file\n+nope\n\\ No newline at end of file\n",
        ),
        (
            "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\n",
            "a\nB\nc\nd\ne\nf\ng\nh\ni\nj\nk\nL\n",
            "@@ -1,5 +1,5 @@\n a\n-b\n+B\n c\n d\n e\n@@ -9,4 +9,4 @@\n i\n j\n k\n-l\n+L\n",
        ),
        (
            "one\ntwo\n",
            "one\nTWO",
            "@@ -1,2 +1,2 @@\n one\n-two\n+TWO\n\\ No newline at end of file\n",
        ),
    ] {
        assert_eq!(greed_core::diff::unified(old, new), hunks, "{old:?}");
    }
}

#[test]
fn the_same_text_shows_no_diff() {
    assert_eq!(greed_core::diff::unified("same\n", "same\n"), "");
    assert_eq!(greed_core::diff::unified("", ""), "");
}
