use std::collections::{BTreeMap, HashMap};
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use greed_text::{Assoc, Author, ChangeSet, Rope, Selection, Transaction, TxId, TxMeta};
use smallvec::SmallVec;

use crate::history::{History, SavedHistory, Step};
use crate::keymap::Key;
use crate::{Error, ViewId};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct BufferId(pub u32);

/// One namespace's marks, and what finding those over a range needs.
#[derive(Debug, Clone, Default)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "what the marks have, to skip namespaces without"
)]
struct Marks {
    list: Vec<Mark>,
    /// Whether `list` is in the order the marks start in, as plugins mostly
    /// set them, so those near a range are found by halving.
    sorted: bool,
    /// When it isn't, where each mark is in `list`, in the order they
    /// start in, to find them by halving all the same.
    by_start: Vec<u32>,
    /// At least the longest mark's length in bytes.
    longest: usize,
    /// Whether any mark has a sign or folds, which drawing looks for in
    /// the whole buffer, so it can pass namespaces without.
    signs: bool,
    folds: bool,
    /// Whether any mark highlights its text as a language.
    languages: bool,
    /// The ranges of the marks that draw their text without syntax
    /// highlighting, in order, kept for the parse to leave out.
    plain: Vec<Range<usize>>,
}

impl Marks {
    fn new(list: Vec<Mark>) -> Self {
        let mut marks = Marks {
            list,
            ..Marks::default()
        };
        marks.measure();
        marks
    }

    fn measure(&mut self) {
        self.sorted = self.list.is_sorted_by_key(|m| m.range.start);
        self.by_start.clear();
        if !self.sorted {
            self.by_start
                .extend((0..self.list.len()).filter_map(|i| u32::try_from(i).ok()));
            self.by_start
                .sort_by_key(|&i| self.list[i as usize].range.start);
        }
        self.look();
        self.plain = plain_of(&self.list).collect();
        self.plain.sort_by_key(|range| range.start);
    }

    /// Finds the longest mark and what the marks have among them.
    fn look(&mut self) {
        self.longest = self.list.iter().map(|m| m.range.len()).max().unwrap_or(0);
        self.signs = self.list.iter().any(|m| m.sign.is_some());
        self.folds = self.list.iter().any(|m| m.fold);
        self.languages = self.list.iter().any(|m| m.language.is_some());
    }

    /// The marks that may touch `range`, among others, in their order.
    fn near(&self, range: Range<usize>) -> Near<'_> {
        let from = range.start.saturating_sub(self.longest);
        if self.sorted {
            let first = self.list.partition_point(|m| m.range.start < from);
            let past = self.list.partition_point(|m| m.range.start <= range.end);
            return Near::Slice(self.list[first..past.max(first)].iter());
        }
        let start = |i: &u32| self.list[*i as usize].range.start;
        let first = self.by_start.partition_point(|i| start(i) < from);
        let past = self.by_start.partition_point(|i| start(i) <= range.end);
        let mut picked = self.by_start[first..past.max(first)].to_vec();
        picked.sort_unstable();
        Near::Picked(picked.into_iter(), &self.list)
    }

    /// Replaces the marks starting in `range` with `marks`, putting them
    /// where those were in the list: what it costs is mostly what it
    /// replaces. Gives `marks` back when it can't: one starts outside
    /// `range`, or those it would take away aren't side by side in the
    /// list and only `view`'s, or `range` ends before it starts.
    fn replace(
        &mut self,
        view: Option<ViewId>,
        range: &Range<usize>,
        marks: Vec<Mark>,
    ) -> Result<(), Vec<Mark>> {
        if range.start > range.end || !marks.iter().all(|m| range.contains(&m.range.start)) {
            return Err(marks);
        }
        // Where those in `range` are in the order marks start in, and in
        // the list.
        let (from, to, gone) = if self.sorted {
            let from = self.list.partition_point(|m| m.range.start < range.start);
            let to = self.list.partition_point(|m| m.range.start < range.end);
            (from, to, from..to)
        } else {
            let start = |i: &u32| self.list[*i as usize].range.start;
            let from = self.by_start.partition_point(|i| start(i) < range.start);
            let to = self.by_start.partition_point(|i| start(i) < range.end);
            let picked = &self.by_start[from..to];
            let gone =
                if let (Some(&first), Some(&last)) = (picked.iter().min(), picked.iter().max()) {
                    first as usize..last as usize + 1
                } else {
                    // Before all of those that start after it, which may
                    // be in any order among themselves.
                    let next = self.by_start[to..].iter().min();
                    let at = next.map_or(self.list.len(), |&i| i as usize);
                    at..at
                };
            if gone.len() != picked.len() {
                return Err(marks);
            }
            (from, to, gone)
        };
        if self.list[gone.clone()].iter().any(|m| m.view != view) {
            return Err(marks);
        }

        let longest = |marks: &[Mark]| marks.iter().map(|m| m.range.len()).max().unwrap_or(0);
        let mut plain: Vec<_> = plain_of(&marks).collect();
        plain.sort_by_key(|r| r.start);
        let first = self.plain.partition_point(|r| r.start < range.start);
        let past = self.plain.partition_point(|r| r.start < range.end);
        self.plain.splice(first..past, plain);

        let added = gone.start..gone.start + marks.len();
        let longest_now = longest(&marks);
        let was_longest = longest(&self.list[gone.clone()]) == self.longest;
        let in_order = marks.is_sorted_by_key(|m| m.range.start);
        let old: Vec<Mark> = self.list.splice(gone.clone(), marks).collect();
        self.longest = if was_longest && longest_now < self.longest {
            longest(&self.list)
        } else {
            self.longest.max(longest_now)
        };
        let any = |had: bool, test: fn(&Mark) -> bool| {
            self.list[added.clone()].iter().any(test)
                || had && (!old.iter().any(test) || self.list.iter().any(test))
        };
        self.signs = any(self.signs, |m| m.sign.is_some());
        self.folds = any(self.folds, |m| m.fold);
        self.languages = any(self.languages, |m| m.language.is_some());

        if self.sorted && in_order {
            return Ok(());
        }
        let index = |i: usize| u32::try_from(i).unwrap_or(u32::MAX);
        if self.sorted {
            self.sorted = false;
            self.by_start = (0..self.list.len()).map(index).collect();
        } else {
            for i in &mut self.by_start {
                let at = *i as usize;
                if at >= gone.end {
                    *i = index(at - gone.end + added.end);
                }
            }
            self.by_start.splice(from..to, added.clone().map(index));
        }
        let list = &self.list;
        self.by_start[from..from + added.len()].sort_by_key(|&i| list[i as usize].range.start);
        Ok(())
    }

    /// Moves the marks through `changes`, whose first change is at `first`,
    /// dropping those whose text went. Those ending before it stay as they
    /// are, so a terminal adding at its end moves few.
    fn map(&mut self, changes: &ChangeSet, first: usize) {
        let mut longest = self.longest;
        // Whether one went that what's known of them all may be due to.
        let mut told = false;
        // Whether the mark is still there.
        let mut moved = |mark: &mut Mark| {
            let was_empty = mark.range.is_empty();
            let was_longest = mark.range.len() == self.longest;
            let start = changes.map_pos(mark.range.start, Assoc::After);
            let end = changes.map_pos(mark.range.end, Assoc::Before);
            mark.range = start..end.max(start);
            longest = longest.max(mark.range.len());
            let there = was_empty || start < end;
            told |= !there
                && (was_longest || mark.sign.is_some() || mark.fold || mark.language.is_some());
            there
        };
        let before = |m: &Mark| m.range.start.saturating_add(self.longest) < first;
        if self.sorted {
            let kept = self.list.partition_point(before);
            let mut after = self.list.split_off(kept);
            after.retain_mut(&mut moved);
            self.list.append(&mut after);
        } else {
            let list = &mut self.list;
            let kept = self
                .by_start
                .partition_point(|&i| before(&list[i as usize]));
            let mut dropped: Vec<u32> = self.by_start[kept..]
                .iter()
                .copied()
                .filter(|&i| !moved(&mut list[i as usize]))
                .collect();
            if !dropped.is_empty() {
                dropped.sort_unstable();
                let mut at = 0..;
                list.retain(|_| {
                    at.next()
                        .is_some_and(|i| dropped.binary_search(&i).is_err())
                });
                self.by_start
                    .retain_mut(|i| match dropped.binary_search(i) {
                        Ok(_) => false,
                        Err(under) => {
                            *i -= u32::try_from(under).unwrap_or(0);
                            true
                        }
                    });
            }
        }
        // Moving keeps the order; the longest can only be guessed high.
        self.longest = longest;
        if told {
            self.look();
        }
        self.plain.retain_mut(|range| {
            if range.end < first {
                return true;
            }
            let start = changes.map_pos(range.start, Assoc::After);
            let end = changes.map_pos(range.end, Assoc::Before);
            *range = start..end.max(start);
            start < end
        });
    }
}

/// The ranges of those of `marks` that draw their text without syntax
/// highlighting.
fn plain_of(marks: &[Mark]) -> impl Iterator<Item = Range<usize>> {
    marks
        .iter()
        .filter(|m| m.plain && !m.range.is_empty())
        .map(|m| m.range.clone())
}

/// The marks [`Marks::near`] finds, in their namespace's order.
enum Near<'a> {
    Slice(std::slice::Iter<'a, Mark>),
    Picked(std::vec::IntoIter<u32>, &'a [Mark]),
}

impl<'a> Iterator for Near<'a> {
    type Item = &'a Mark;

    fn next(&mut self) -> Option<&'a Mark> {
        match self {
            Near::Slice(marks) => marks.next(),
            Near::Picked(at, list) => at.next().map(|i| &list[i as usize]),
        }
    }
}

/// Open text, backed by a file or not.
#[derive(Debug)]
#[expect(clippy::struct_excessive_bools, reason = "independent flags")]
pub struct Buffer {
    id: BufferId,
    text: Rope,
    kind: Arc<str>,
    path: Option<PathBuf>,
    history: History,
    /// The latest transaction(s): the buffer's version. Empty until the first
    /// edit.
    version: SmallVec<[TxId; 1]>,
    /// The version last loaded from or written to the file.
    saved: SmallVec<[TxId; 1]>,
    /// Where in the undo tree that text was, so undo or redo back to it
    /// counts as unmodified.
    saved_place: Option<u64>,
    /// How many times it was written to its file, for language servers to
    /// hear of each save.
    saves: u64,
    readonly: bool,
    /// Whether it's for the user's eyes only, so agents don't read it.
    private: bool,
    /// Where the part of the text only plugins can change ends, when that's
    /// only its start, like a transcript above the box you write in. It
    /// moves with edits: what plugins insert there joins the read-only part,
    /// what you type there stays writable.
    readonly_before: Option<usize>,
    /// Whether the file wasn't UTF-8 and what couldn't be read was replaced,
    /// so saving over it would lose that.
    lossy: bool,
    /// Whether the main view shows line numbers beside it.
    line_numbers: bool,
    /// Whether its views show it against their bottom edge while it's
    /// shorter than them, as a chat's messages sit on its box.
    at_bottom: bool,
    /// How many lines at its end its views keep at their bottom edge, the
    /// rest scrolling above them, as the box you write in under a chat.
    pinned: usize,
    /// How many columns apart its tab stops are.
    tab_width: usize,
    /// Kept open while nothing shows it, though it has no file.
    kept: bool,
    /// Single keys bound for this buffer alone, ahead of every keymap layer.
    keys: HashMap<Key, Arc<str>>,
    /// The language set for the buffer, overriding the detected one.
    language: Option<Arc<str>>,
    /// The language its file name says, from the editor's file types.
    detected: Option<Arc<str>>,
    /// Decorations by namespace. They move with edits.
    marks: BTreeMap<Arc<str>, Marks>,
    /// Places plugins follow through edits, by id.
    tracked: HashMap<TrackId, Tracked>,
    next_track: u64,
    /// The text edits changed since plugins were last told, as it is now.
    changed: Option<Range<usize>>,
    /// The size its text is laid out at in every view, whatever room a view
    /// has, like a terminal's screen, which can be one size only.
    screen_size: Option<ScreenSize>,
    /// What a buffer without a file is called where it shows, like a
    /// terminal's "nu ~/src", set by the plugin that made it.
    name: Option<Arc<str>>,
}

/// The size a buffer's text is laid out at, in rows and columns, and what a
/// client shows on a view of another size: why it doesn't fit.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScreenSize {
    pub rows: u16,
    pub cols: u16,
    pub note: Option<Arc<str>>,
    /// The row of the screen, its buffer's last `rows` lines, to keep in
    /// sight where it's cropped, like where a terminal's program has its
    /// cursor.
    pub cursor_row: Option<u16>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct TrackId(pub u64);

/// A range of the text that moves with edits without being drawn, so a
/// plugin can find a place again after the text around it changed. A
/// position is an empty range.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Tracked {
    pub range: Range<usize>,
    /// The side of text inserted exactly at the start, and at the end, that
    /// each stays on.
    pub gravity: (Assoc, Assoc),
    /// Whether all of the range's text was deleted. It stays deleted, even
    /// if undo brings the text back. A range that started empty never is.
    pub deleted: bool,
}

/// Text drawn with a style, e.g. a search match. It moves with edits; text
/// typed at either edge stays outside it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[expect(clippy::struct_excessive_bools, reason = "flags set from Luau")]
pub struct Mark {
    pub range: Range<usize>,
    /// A style name for the theme.
    pub style: Arc<str>,
    /// Style the whole of every line the mark touches, not just its text.
    pub line: bool,
    /// Text shown that isn't in the buffer, like an inlay hint: at the start
    /// of the range, or after the end of its line with `eol`.
    pub text: Option<Arc<str>>,
    pub eol: bool,
    /// A symbol for the sign column, next to the line numbers.
    pub sign: Option<Arc<str>>,
    /// A style for the line number of each line the mark touches.
    pub gutter: Option<Arc<str>>,
    /// Draw over selections and cursors rather than under them, e.g. for a
    /// flash that must show even on selected text.
    pub above: bool,
    /// Draw `text` over the characters from the start of the range, like a
    /// jump label, instead of inserting it.
    pub overlay: bool,
    /// With `text` at the start of a line, draw it again at the start of
    /// each row the line wraps onto, like the bar beside a card.
    pub wrapped: bool,
    /// Hide the range's text, showing `text` (if any) in its place, e.g. the
    /// brackets of a `[[link]]`, except where `reveal` says.
    pub conceal: bool,
    /// When a concealing mark shows its text after all.
    pub reveal: Reveal,
    /// Hide the lines after the range's first line, up to its last, unless a
    /// cursor is in them, e.g. a section folded under its heading.
    pub fold: bool,
    /// With `fold`, show the lines while a cursor is on the first line too,
    /// as a part hidden under the line that says when it shows.
    pub peek: bool,
    /// Don't wrap the lines the range touches: what's past the right edge is
    /// out of sight, and the view scrolls sideways to show the cursor, as
    /// for a wide table.
    pub nowrap: bool,
    /// Draw the range's text without syntax highlighting, e.g. a tool's
    /// output in an agent's Markdown transcript.
    pub plain: bool,
    /// Highlight the range's text as this language (a name or a file
    /// extension, like "bash" or "rs"), over the buffer's own, e.g. a
    /// command in a line that's no language at all.
    pub language: Option<Arc<str>>,
    /// Lines shown under the range's last line that aren't in the buffer,
    /// like a list of backlinks. The cursor never goes on them.
    pub lines: Vec<VirtualLine>,
    /// An image drawn over the text from the start of the range.
    pub image: Option<MarkImage>,
    /// A scene drawn over the text from the start of the range, by the
    /// clients that can; the text there is what the others show.
    pub scene: Option<MarkScene>,
    /// A command that clicking the mark's `text` runs, with the cursor put
    /// at the start of the range first, like a button.
    pub action: Option<Arc<str>>,
    /// How many times bigger the range's text (and the mark's `text`) is:
    /// each character takes that many cells across, and its row that many
    /// rows down. 0 and 1 are the normal size.
    pub scale: u8,
    /// Anything its owner wants kept with it, like a problem's message.
    /// Never drawn.
    pub data: Option<serde_json::Value>,
    /// The one view that draws it, as `view:decorate` sets; every view of
    /// the buffer when none.
    pub view: Option<ViewId>,
}

/// When a concealing mark shows the text it hides, so it can be edited.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Reveal {
    /// When a cursor is on its line.
    #[default]
    Line,
    /// When a cursor is inside it, past its start: a click, which puts the
    /// cursor at the start, leaves it hidden.
    Cursor,
    /// Never.
    Never,
    /// As the editor says for all such marks at once, e.g. on its line
    /// only while typing (see [`crate::Editor::set_reveal`]).
    Auto,
    /// As the editor says for markup that shows only while typing, like a
    /// table's borders (see [`crate::Editor::set_typing_reveal`]).
    Typing,
}

/// A line a mark shows under the text: drawn in the mark's style, with
/// `styles` on top of parts of it (byte ranges of `text`), like the words
/// that changed in a proposed line. On a float's border, `actions` are the
/// commands parts of it run when clicked (byte ranges too), like a label's
/// arrows going to the float before or after.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct VirtualLine {
    pub text: Arc<str>,
    pub styles: Vec<(Range<usize>, Arc<str>)>,
    pub actions: Vec<(Range<usize>, Arc<str>)>,
}

impl From<&str> for VirtualLine {
    fn from(text: &str) -> Self {
        VirtualLine {
            text: text.into(),
            ..VirtualLine::default()
        }
    }
}

/// An image over a block of cells: `cols` by `rows`, right of and below
/// the mark's start. `col` and `row` say which of the image's cells is at
/// the start, so an image whose top or left was cut off still lines up.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct MarkImage {
    pub id: crate::image::ImageId,
    pub cols: u16,
    pub rows: u16,
    pub col: u16,
    pub row: u16,
}

/// A scene over a block of cells, as `MarkImage` places an image. A
/// negative `row` starts it that many rows below the mark's start, like a
/// chart under the comment line that asks for it.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct MarkScene {
    pub id: crate::scene::SceneId,
    pub cols: u16,
    pub rows: u16,
    pub col: u16,
    pub row: i32,
}

impl Buffer {
    /// Creates a buffer. `kind` says what it is (`"file"`, `"terminal"`, …)
    /// and picks its keymaps and event handlers.
    pub fn new(id: BufferId, kind: impl Into<Arc<str>>, text: &str) -> Self {
        Self {
            id,
            text: Rope::from_str(text),
            kind: kind.into(),
            path: None,
            history: History::default(),
            version: SmallVec::new(),
            saved: SmallVec::new(),
            saved_place: Some(0),
            saves: 0,
            readonly: false,
            private: false,
            readonly_before: None,
            lossy: false,
            line_numbers: true,
            at_bottom: false,
            pinned: 0,
            tab_width: crate::render::TAB_WIDTH,
            kept: false,
            keys: HashMap::new(),
            language: None,
            detected: None,
            marks: BTreeMap::new(),
            tracked: HashMap::new(),
            next_track: 0,
            changed: None,
            screen_size: None,
            name: None,
        }
    }

    /// The marks in namespace `ns`.
    pub fn marks(&self, ns: &str) -> &[Mark] {
        self.marks.get(ns).map_or(&[], |marks| &marks.list)
    }

    /// Every mark, by namespace.
    pub fn all_marks(&self) -> impl Iterator<Item = &Mark> {
        self.marks.values().flat_map(|marks| &marks.list)
    }

    /// Whether any mark highlights its range as a language.
    pub fn has_marked_languages(&self) -> bool {
        self.marks.values().any(|marks| marks.languages)
    }

    /// The ranges marks highlight as another language, with the language,
    /// in the order they start in.
    pub fn marked_languages(&self) -> Vec<(Arc<str>, Range<usize>)> {
        let mut found: Vec<_> = self
            .marks
            .values()
            .filter(|marks| marks.languages)
            .flat_map(|marks| &marks.list)
            .filter(|m| !m.range.is_empty())
            .filter_map(|m| Some((m.language.clone()?, m.range.clone())))
            .collect();
        found.sort_by_key(|(_, range)| range.start);
        found
    }

    /// The ranges marks draw without syntax highlighting (`plain`), in
    /// order, which the buffer's own parse leaves out.
    pub fn plain_ranges(&self) -> Vec<Range<usize>> {
        let mut found: Vec<_> = self
            .marks
            .values()
            .flat_map(|marks| marks.plain.iter().cloned())
            .collect();
        found.sort_by_key(|range| range.start);
        found
    }

    /// The marks over `pos`, with their namespaces: those whose range holds
    /// it, and empty ones that start there.
    pub fn marks_at(&self, pos: usize) -> impl Iterator<Item = (&str, &Mark)> {
        self.marks.iter().flat_map(move |(ns, marks)| {
            marks
                .near(pos..pos)
                .filter(move |m| {
                    m.range.contains(&pos) || (m.range.is_empty() && m.range.start == pos)
                })
                .map(move |m| (&**ns, m))
        })
    }

    /// The marks `view` draws: its own and every view's, less those in the
    /// namespaces it leaves out (`hidden`).
    pub fn marks_for(&self, view: ViewId, hidden: Arc<[Arc<str>]>) -> impl Iterator<Item = &Mark> {
        self.marks_over(view, hidden, 0..usize::MAX)
    }

    /// Like [`Buffer::marks_for`], only those touching `range`: starting at
    /// or before its end and ending at or after its start. Each
    /// namespace's come in their order, as `marks_for` has them.
    pub fn marks_over(
        &self,
        view: ViewId,
        hidden: Arc<[Arc<str>]>,
        range: Range<usize>,
    ) -> impl Iterator<Item = &Mark> {
        let (from, to) = (range.start, range.end);
        self.marks
            .iter()
            .filter(move |(ns, _)| !hidden.contains(ns))
            .flat_map(move |(_, marks)| marks.near(from..to))
            .filter(move |m| m.view.is_none_or(|v| v == view))
            .filter(move |m| m.range.start <= to && m.range.end >= from)
    }

    /// Whether any mark `view` draws has a sign, as [`Buffer::marks_for`]
    /// has them.
    pub fn has_signs(&self, view: ViewId, hidden: &[Arc<str>]) -> bool {
        self.marks
            .iter()
            .filter(|(ns, marks)| marks.signs && !hidden.contains(ns))
            .flat_map(|(_, marks)| &marks.list)
            .any(|m| m.sign.is_some() && m.view.is_none_or(|v| v == view))
    }

    /// The marks `view` draws that fold, as [`Buffer::marks_for`] has them.
    pub fn folds_for<'a>(
        &'a self,
        view: ViewId,
        hidden: &'a [Arc<str>],
    ) -> impl Iterator<Item = &'a Mark> {
        self.marks
            .iter()
            .filter(|(ns, marks)| marks.folds && !hidden.contains(ns))
            .flat_map(|(_, marks)| &marks.list)
            .filter(move |m| m.fold && m.view.is_none_or(|v| v == view))
    }

    /// Replaces the marks in namespace `ns` that only `view` draws (with
    /// none, those every view draws) and that start within `range`, if
    /// given, with `marks`, keeping the rest.
    pub(crate) fn set_marks_in(
        &mut self,
        ns: &str,
        view: Option<ViewId>,
        range: Option<Range<usize>>,
        mut marks: Vec<Mark>,
    ) {
        if let (Some(range), Some(there)) = (&range, self.marks.get_mut(ns)) {
            match there.replace(view, range, marks) {
                Ok(()) => {
                    if there.list.is_empty() {
                        self.marks.remove(ns);
                    }
                    return;
                }
                Err(back) => marks = back,
            }
        }
        let range = range.unwrap_or(0..usize::MAX);
        let mut kept = self
            .marks
            .remove(ns)
            .map(|marks| marks.list)
            .unwrap_or_default();
        kept.retain(|m| m.view != view || !range.contains(&m.range.start));
        kept.extend(marks);
        self.set_marks(ns, kept);
    }

    /// Takes away the marks only `view` draws, once it's gone.
    pub(crate) fn forget_view(&mut self, view: ViewId) {
        for marks in self.marks.values_mut() {
            marks.list.retain(|m| m.view != Some(view));
            marks.measure();
        }
        self.marks.retain(|_, marks| !marks.list.is_empty());
    }

    /// Replaces the marks in namespace `ns`.
    pub(crate) fn set_marks(&mut self, ns: &str, marks: Vec<Mark>) {
        if marks.is_empty() {
            self.marks.remove(ns);
        } else {
            self.marks.insert(ns.into(), Marks::new(marks));
        }
    }

    /// Starts following `range` (clamped to the text) through edits.
    pub(crate) fn track(&mut self, range: Range<usize>, gravity: (Assoc, Assoc)) -> TrackId {
        let end = range.end.min(self.text.len_bytes());
        let id = TrackId(self.next_track);
        self.next_track += 1;
        let tracked = Tracked {
            range: range.start.min(end)..end,
            gravity,
            deleted: false,
        };
        self.tracked.insert(id, tracked);
        id
    }

    /// Where the range tracked as `id` is now, unless it was forgotten.
    pub fn tracked(&self, id: TrackId) -> Option<&Tracked> {
        self.tracked.get(&id)
    }

    pub(crate) fn forget(&mut self, id: TrackId) {
        self.tracked.remove(&id);
    }

    /// Moves every mark and tracked range through `changes`, dropping marks
    /// whose text went.
    fn map_marks(&mut self, changes: &ChangeSet) {
        for t in self.tracked.values_mut() {
            let was_empty = t.range.is_empty();
            let start = changes.map_pos(t.range.start, t.gravity.0);
            let end = changes.map_pos(t.range.end, t.gravity.1).max(start);
            t.range = start..end;
            t.deleted |= !was_empty && start == end;
        }
        let Some(edited) = changes.changed_range() else {
            return;
        };
        for marks in self.marks.values_mut() {
            marks.map(changes, edited.start);
        }
        self.marks.retain(|_, marks| !marks.list.is_empty());
    }

    /// Adds what `changes` changed to the text plugins haven't been told
    /// about, moving what was there through them.
    fn note_changed(&mut self, changes: &ChangeSet) {
        let Some(new) = changes.changed_range() else {
            return;
        };
        self.changed = Some(match self.changed.take() {
            Some(old) => {
                let start = changes.map_pos(old.start, Assoc::Before);
                let end = changes.map_pos(old.end, Assoc::After);
                start.min(new.start)..end.max(new.end)
            }
            None => new,
        });
    }

    /// The text edits changed since this was last called, as it is now, or
    /// `None` if they changed nothing.
    pub fn take_changed(&mut self) -> Option<Range<usize>> {
        self.changed.take()
    }

    #[must_use]
    pub fn with_path(mut self, path: impl Into<PathBuf>) -> Self {
        self.path = Some(path.into());
        self
    }

    pub fn id(&self) -> BufferId {
        self.id
    }

    pub fn text(&self) -> &Rope {
        &self.text
    }

    pub fn kind(&self) -> &str {
        &self.kind
    }

    pub fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    /// Sets the buffer's file, returning the previous one.
    pub(crate) fn set_path(&mut self, path: Option<PathBuf>) -> Option<PathBuf> {
        std::mem::replace(&mut self.path, path)
    }

    /// Whether only plugins can change the text.
    pub fn is_readonly(&self) -> bool {
        self.readonly
    }

    /// Whether it's for the user's eyes only.
    pub fn is_private(&self) -> bool {
        self.private
    }

    pub(crate) fn set_private(&mut self) {
        self.private = true;
    }

    pub(crate) fn set_readonly(&mut self, readonly: bool) {
        self.readonly = readonly;
    }

    /// Where the read-only start of the text ends, if only its start is.
    pub fn readonly_before(&self) -> Option<usize> {
        self.readonly_before
    }

    /// Makes the text before `pos` (clamped to the text) read-only and the
    /// rest writable, or with `None`, all of it writable again.
    pub(crate) fn set_readonly_before(&mut self, pos: Option<usize>) {
        self.readonly_before = pos.map(|pos| pos.min(self.text.len_bytes()));
    }

    /// Whether typing can change the text at `pos`.
    pub(crate) fn can_type_at(&self, pos: usize) -> bool {
        !self.readonly && self.readonly_before.is_none_or(|before| pos >= before)
    }

    /// Whether `changes` reach into the read-only start of the text.
    pub(crate) fn touches_readonly_start(&self, changes: &ChangeSet) -> bool {
        let first = changes.changed_range().map(|range| range.start);
        matches!((self.readonly_before, first), (Some(before), Some(first)) if first < before)
    }

    /// Whether the file wasn't UTF-8 when opened, so the text has
    /// replacements in it and saving over the file is refused.
    pub fn is_lossy(&self) -> bool {
        self.lossy
    }

    pub(crate) fn set_lossy(&mut self, lossy: bool) {
        self.lossy = lossy;
    }

    pub fn line_numbers(&self) -> bool {
        self.line_numbers
    }

    pub(crate) fn set_line_numbers(&mut self, on: bool) {
        self.line_numbers = on;
    }

    pub fn at_bottom(&self) -> bool {
        self.at_bottom
    }

    pub(crate) fn set_at_bottom(&mut self, on: bool) {
        self.at_bottom = on;
    }

    pub fn pinned(&self) -> usize {
        self.pinned
    }

    pub(crate) fn set_pinned(&mut self, lines: usize) {
        self.pinned = lines;
    }

    /// How many columns apart its tab stops are.
    pub fn tab_width(&self) -> usize {
        self.tab_width
    }

    /// Sets how many columns apart its tab stops are, at least 1.
    pub(crate) fn set_tab_width(&mut self, width: usize) {
        self.tab_width = width.max(1);
    }

    /// Whether it stays open while nothing shows it, though it has no file.
    pub fn is_kept(&self) -> bool {
        self.kept
    }

    pub(crate) fn set_kept(&mut self, kept: bool) {
        self.kept = kept;
    }

    /// The size its text is laid out at in every view, if it has one.
    pub fn screen_size(&self) -> Option<&ScreenSize> {
        self.screen_size.as_ref()
    }

    /// Lays its text out at `size` in every view, or with `None` at each
    /// view's own size again.
    pub fn set_screen_size(&mut self, size: Option<ScreenSize>) {
        self.screen_size = size;
    }

    /// What it's called where it shows, if it was given a name.
    pub fn name(&self) -> Option<&str> {
        self.name.as_deref()
    }

    /// Names it, or with `None` (or "") leaves it unnamed again.
    pub fn set_name(&mut self, name: Option<&str>) {
        self.name = name.filter(|n| !n.is_empty()).map(Arc::from);
    }

    /// What it's called where it shows: its file's name, the name it was
    /// given, "untitled" for a file not saved yet, or its kind, like
    /// "terminal".
    pub fn title(&self) -> String {
        match (self.path().and_then(|p| p.file_name()), self.name()) {
            (Some(file), _) => file.to_string_lossy().into_owned(),
            (None, Some(name)) => name.to_owned(),
            (None, None) if self.kind() == "file" => "untitled".to_owned(),
            (None, None) => self.kind().to_owned(),
        }
    }

    /// The command `key` runs in this buffer whatever the mode, if it's
    /// bound for the buffer.
    pub fn key(&self, key: Key) -> Option<&Arc<str>> {
        self.keys.get(&key)
    }

    pub(crate) fn set_keys(&mut self, keys: HashMap<Key, Arc<str>>) {
        self.keys = keys;
    }

    /// The language the text is in: the one set for the buffer, or the one
    /// its file name says.
    pub fn language(&self) -> Option<&str> {
        self.language.as_deref().or(self.detected.as_deref())
    }

    pub(crate) fn set_language(&mut self, language: Option<Arc<str>>) {
        self.language = language;
    }

    pub(crate) fn set_detected(&mut self, language: Option<Arc<str>>) {
        self.detected = language;
    }

    /// Writes the text to the buffer's file, whole (see [`crate::files::write`]).
    /// Refused if the file didn't open as UTF-8.
    pub fn save(&mut self) -> std::io::Result<()> {
        let path = self
            .path
            .as_deref()
            .ok_or_else(|| std::io::Error::other("this buffer has no file"))?;
        if self.lossy {
            return Err(std::io::Error::other(format!(
                "{} isn't UTF-8, so saving would replace what couldn't be read; save to another path instead",
                path.display()
            )));
        }
        crate::files::write(path, |out| self.text.write_to(out)).map_err(|err| {
            std::io::Error::new(err.kind(), format!("can't save {}: {err}", path.display()))
        })?;
        self.mark_saved();
        self.saves += 1;
        Ok(())
    }

    /// How many times it was written to its file; reading it again from the
    /// file doesn't count.
    pub fn saves(&self) -> u64 {
        self.saves
    }

    /// Counts the text as what its file holds, as after a save.
    pub(crate) fn mark_saved(&mut self) {
        self.saved = self.version.clone();
        self.saved_place = self.history.place();
    }

    pub fn history(&self) -> &History {
        &self.history
    }

    /// Takes back an undo tree kept from before (`History::saved`), whose
    /// current step is the text as it is now; only while nothing was done
    /// since the buffer was loaded. The text stays as saved.
    pub fn restore_history(&mut self, saved: &SavedHistory) -> Result<(), String> {
        let unmodified = !self.is_modified();
        self.history.restore(saved, self.text.len_bytes())?;
        if unmodified {
            self.saved_place = self.history.place();
        }
        Ok(())
    }

    /// Stops keeping undo history, for buffers whose edits nobody undoes,
    /// like a terminal's: what's kept goes, and later edits aren't kept.
    pub fn forget_history(&mut self) {
        self.history.forget();
    }

    /// Lets go of the undo history so far, keeping later edits: undo can't
    /// go back past now, as at a shell's prompt after a command runs.
    pub fn clear_history(&mut self) {
        self.history.clear();
    }

    /// Makes redo follow undo-tree node `child` (see `History::prefer`).
    pub(crate) fn prefer_branch(&mut self, child: usize) {
        self.history.prefer(child);
    }

    /// True if the text changed since it was loaded or last saved, and undo
    /// or redo hasn't brought it back to that.
    pub fn is_modified(&self) -> bool {
        self.version != self.saved
            && (self.saved_place.is_none() || self.saved_place != self.history.place())
    }

    pub fn version(&self) -> &[TxId] {
        &self.version
    }

    /// Applies a transaction made against the current version and records it
    /// as an undo step. Returns the selection that follows it.
    pub fn apply(&mut self, tx: Transaction, current: &Selection) -> Result<Selection, Error> {
        let after = self.commit(tx, Some(current), true)?;
        Ok(after.expect("a selection to map gives one back"))
    }

    /// Applies a transaction made without a view. Undoing or redoing it
    /// leaves views where the change moves them, unless it sets a selection,
    /// which is returned and which redo restores.
    pub fn apply_detached(&mut self, tx: Transaction) -> Result<Option<Selection>, Error> {
        self.commit(tx, None, true)
    }

    /// Applies a transaction without keeping it to undo, like output
    /// streaming in above a prompt: undo and redo skip it, and the steps
    /// kept still take back only what they did (see `History::skip`).
    /// `current` is the selection of the view it's made in, if any; returns
    /// the selection that follows it, as `apply` and `apply_detached` do.
    pub fn apply_unrecorded(
        &mut self,
        tx: Transaction,
        current: Option<&Selection>,
    ) -> Result<Option<Selection>, Error> {
        self.commit(tx, current, false)
    }

    fn commit(
        &mut self,
        tx: Transaction,
        current: Option<&Selection>,
        record: bool,
    ) -> Result<Option<Selection>, Error> {
        self.check_author(&tx.meta.author, &tx.changes)?;
        self.check_version(&tx.meta)?;
        let before = self.text.clone();
        let mapped = tx.apply(&mut self.text, current.unwrap_or(&Selection::point(0)))?;
        let after = (current.is_some() || tx.selection.is_some()).then_some(mapped);
        let inverse = tx.changes.invert(&before)?;
        self.map_readonly(&tx.changes, &tx.meta.author);
        self.map_marks(&tx.changes);
        self.note_changed(&tx.changes);
        self.version = SmallVec::from_buf([tx.meta.id]);
        if !record {
            self.history.skip(tx.changes, &self.text);
            return Ok(after);
        }
        self.history
            .commit(tx, inverse, current.cloned(), after.clone());
        Ok(after)
    }

    /// Undoes the current undo step as a new transaction with id `id`.
    /// Returns the restored selection, or `None` if there is nothing to undo.
    pub fn undo(
        &mut self,
        id: TxId,
        author: Author,
        current: &Selection,
    ) -> Result<Option<Selection>, Error> {
        let Some(step) = self.history.undo_step() else {
            return Ok(None);
        };
        let selection = self.step(step, id, author, "undo", current)?;
        self.history.move_up();
        Ok(Some(selection))
    }

    /// Redoes the most recently undone step as a new transaction with id
    /// `id`. Returns the restored selection, or `None` if there is nothing to
    /// redo.
    pub fn redo(
        &mut self,
        id: TxId,
        author: Author,
        current: &Selection,
    ) -> Result<Option<Selection>, Error> {
        let Some(step) = self.history.redo_step() else {
            return Ok(None);
        };
        let selection = self.step(step, id, author, "redo", current)?;
        self.history.move_down();
        Ok(Some(selection))
    }

    fn step(
        &mut self,
        step: Step,
        id: TxId,
        author: Author,
        cause: &str,
        current: &Selection,
    ) -> Result<Selection, Error> {
        self.check_author(&author, &step.changes)?;
        let tx = Transaction {
            changes: step.changes,
            selection: step.selection,
            meta: TxMeta::new(id, &self.version, author).with_cause(cause),
        };
        let inverse = tx.changes.invert(&self.text)?;
        let selection = tx.apply(&mut self.text, current)?;
        self.map_readonly(&tx.changes, &tx.meta.author);
        self.map_marks(&tx.changes);
        self.note_changed(&tx.changes);
        self.version = SmallVec::from_buf([id]);
        self.history.record(tx, inverse);
        Ok(selection)
    }

    /// Refuses `changes` by anyone but a plugin where the text is read-only.
    fn check_author(&self, author: &Author, changes: &ChangeSet) -> Result<(), Error> {
        if matches!(author, Author::Plugin(_)) {
            return Ok(());
        }
        if self.readonly {
            return Err(Error::ReadOnly);
        }
        if self.touches_readonly_start(changes) {
            return Err(Error::ReadOnlyPart);
        }
        Ok(())
    }

    fn map_readonly(&mut self, changes: &ChangeSet, author: &Author) {
        let assoc = if matches!(author, Author::Plugin(_)) {
            Assoc::After
        } else {
            Assoc::Before
        };
        self.readonly_before = self.readonly_before.map(|pos| changes.map_pos(pos, assoc));
    }

    fn check_version(&self, meta: &TxMeta) -> Result<(), Error> {
        if meta.parents.as_slice() == self.version.as_slice() {
            Ok(())
        } else {
            Err(Error::StaleVersion {
                expected: self.version.to_vec(),
                actual: meta.parents.to_vec(),
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Marks spread over 2000 bytes, a few long ones among them, from a
    /// fixed seed.
    fn spread(seed: u64, count: usize) -> Vec<Mark> {
        let mut state = seed;
        let mut next = move |below: usize| {
            state = state
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1);
            usize::try_from(state >> 33).unwrap_or(0) % below
        };
        (0..count)
            .map(|i| {
                let start = next(2000);
                let len = if i % 25 == 0 { next(600) } else { next(12) };
                Mark {
                    range: start..start + len,
                    style: Arc::from(format!("s{i}")),
                    ..Mark::default()
                }
            })
            .collect()
    }

    /// What `marks_over` must give: each namespace's marks touching
    /// `range`, in their order.
    fn expected<'a>(buffer: &'a Buffer, range: &Range<usize>) -> Vec<&'a Mark> {
        buffer
            .all_marks()
            .filter(|m| m.range.start <= range.end && m.range.end >= range.start)
            .collect()
    }

    fn check(buffer: &Buffer) {
        let hidden: Arc<[Arc<str>]> = Arc::from([]);
        for start in (0..2100).step_by(37) {
            for len in [0, 1, 30, 400] {
                let range = start..start + len;
                let found: Vec<&Mark> = buffer
                    .marks_over(ViewId(0), hidden.clone(), range.clone())
                    .collect();
                assert_eq!(found, expected(buffer, &range), "over {range:?}");
            }
        }
    }

    #[test]
    fn marks_over_a_range_are_those_touching_it_sorted_or_not() {
        let mut buffer = Buffer::new(BufferId(1), "file", &"x".repeat(2000));
        let mut sorted = spread(1, 3000);
        sorted.sort_by_key(|m| m.range.start);
        buffer.set_marks("sorted", sorted);
        buffer.set_marks("unsorted", spread(2, 500));
        assert!(buffer.marks.get("sorted").is_some_and(|m| m.sorted));
        check(&buffer);

        // An insertion in the middle and a deletion before it move and
        // drop marks as mapping every one of them would.
        let mut changes = ChangeSet::default();
        changes.retain(300);
        changes.delete(40);
        changes.retain(900);
        changes.insert("inserted");
        changes.retain(760);
        let mapped = |marks: &[Mark]| -> Vec<Range<usize>> {
            marks
                .iter()
                .filter_map(|m| {
                    let start = changes.map_pos(m.range.start, Assoc::After);
                    let end = changes.map_pos(m.range.end, Assoc::Before).max(start);
                    (m.range.is_empty() || start < end).then_some(start..end)
                })
                .collect()
        };
        let want = (
            mapped(buffer.marks("sorted")),
            mapped(buffer.marks("unsorted")),
        );
        buffer.map_marks(&changes);
        let ranges = |ns| {
            buffer
                .marks(ns)
                .iter()
                .map(|m| m.range.clone())
                .collect::<Vec<_>>()
        };
        assert_eq!((ranges("sorted"), ranges("unsorted")), want);
        check(&buffer);
    }

    /// What `marks` says about its list holds.
    fn sound(marks: &Marks) {
        let fresh = Marks::new(marks.list.clone());
        assert!(!marks.sorted || fresh.sorted);
        if !marks.sorted {
            let starts = |by: &[u32]| -> Vec<usize> {
                by.iter()
                    .map(|&i| marks.list[i as usize].range.start)
                    .collect()
            };
            assert!(starts(&marks.by_start).is_sorted());
            let mut all = marks.by_start.clone();
            all.sort_unstable();
            assert!(all.iter().map(|&i| i as usize).eq(0..marks.list.len()));
        }
        assert!(marks.longest >= fresh.longest);
        let ranges = |marks: &Marks| {
            let mut plain: Vec<_> = marks.plain.iter().map(|r| (r.start, r.end)).collect();
            assert!(plain.is_sorted_by_key(|r| r.0));
            plain.sort_unstable();
            plain
        };
        assert_eq!(ranges(marks), ranges(&fresh));
        assert_eq!(
            (marks.signs, marks.folds, marks.languages),
            (fresh.signs, fresh.folds, fresh.languages)
        );
    }

    #[test]
    fn marks_replaced_in_a_range_are_as_if_all_were_set() {
        // A few marks a line of ten bytes, in order or not within it, as
        // the Markdown look sets them.
        let line = |n: usize, seed: usize| -> Vec<Mark> {
            (0..(n + seed) % 4)
                .map(|i| Mark {
                    range: n * 10 + (i * (seed % 3 + 5)) % 9..n * 10 + 9,
                    style: Arc::from(format!("{seed}.{n}.{i}")),
                    plain: (n + i).is_multiple_of(5),
                    sign: (n * 7 + seed).is_multiple_of(90).then(|| Arc::from("!")),
                    fold: (n * 3 + seed).is_multiple_of(80),
                    ..Mark::default()
                })
                .collect()
        };
        let mut lines: Vec<Vec<Mark>> = (0..100).map(|n| line(n, 1)).collect();
        let mut buffer = Buffer::new(BufferId(1), "file", &"x".repeat(1000));
        buffer.set_marks("look", lines.concat());
        for seed in 2..400 {
            let first = (seed * 37) % 100;
            let last = (first + seed % 5).min(99);
            for (n, marks) in lines.iter_mut().enumerate().take(last + 1).skip(first) {
                *marks = line(n, seed);
            }
            buffer.set_marks_in(
                "look",
                None,
                Some(first * 10..(last + 1) * 10),
                lines[first..=last].concat(),
            );
            assert_eq!(buffer.marks("look"), lines.concat(), "after {seed}");
            sound(&buffer.marks["look"]);
        }
        check(&buffer);

        // All of them gone leaves nothing, and one can come back.
        buffer.set_marks_in("look", None, Some(0..1000), Vec::new());
        assert!(!buffer.marks.contains_key("look"));
        buffer.set_marks_in("look", None, Some(0..10), line(0, 3));
        assert_eq!(buffer.marks("look"), line(0, 3));
    }

    #[test]
    fn marks_replaced_in_a_range_leave_another_views_alone() {
        let mark = |start: usize, view: Option<ViewId>| Mark {
            range: start..start + 2,
            view,
            ..Mark::default()
        };
        let own = Some(ViewId(1));
        let mut buffer = Buffer::new(BufferId(1), "file", &"x".repeat(100));
        buffer.set_marks("ns", vec![mark(10, None), mark(12, own), mark(14, None)]);
        buffer.set_marks_in("ns", None, Some(10..20), vec![mark(16, None)]);
        assert_eq!(buffer.marks("ns"), [mark(12, own), mark(16, None)]);
        sound(&buffer.marks["ns"]);
    }

    #[test]
    fn marks_new_to_a_range_go_between_those_before_and_after() {
        let mark = |range: Range<usize>| Mark {
            range,
            ..Mark::default()
        };
        let mut buffer = Buffer::new(BufferId(1), "file", &"x".repeat(100));
        // The later line's marks don't start with the one that comes first.
        buffer.set_marks("ns", vec![mark(25..29), mark(20..29)]);
        buffer.set_marks_in("ns", None, Some(10..20), vec![mark(10..12)]);
        assert_eq!(
            buffer.marks("ns"),
            [mark(10..12), mark(25..29), mark(20..29)]
        );
        sound(&buffer.marks["ns"]);

        // A range that ends before it starts has none in it.
        let (from, to) = (40, 10);
        buffer.set_marks_in("ns", None, Some(from..to), Vec::new());
        assert_eq!(buffer.marks("ns").len(), 3);
        sound(&buffer.marks["ns"]);
    }

    #[test]
    fn edits_move_marks_in_any_order() {
        let mut buffer = Buffer::new(BufferId(1), "file", &"x".repeat(2000));
        for seed in 0..40 {
            let mut marks = spread(seed, 300);
            for (i, mark) in marks.iter_mut().enumerate() {
                mark.plain = i % 3 == 0;
            }
            // The only ones of their kind, for some edits to take away.
            let own = usize::try_from(seed).unwrap() * 45 + 5;
            marks.push(Mark {
                range: own..own + 9,
                sign: Some(Arc::from("!")),
                fold: true,
                language: Some(Arc::from("sh")),
                ..Mark::default()
            });
            buffer.set_marks("ns", marks.clone());
            let at = usize::try_from(seed).unwrap() * 45;
            let mut changes = ChangeSet::default();
            changes.retain(at);
            changes.delete(60);
            changes.insert("some words");
            changes.retain(1940 - at);
            marks.retain_mut(|m| {
                let was_empty = m.range.is_empty();
                let start = changes.map_pos(m.range.start, Assoc::After);
                let end = changes.map_pos(m.range.end, Assoc::Before);
                m.range = start..end.max(start);
                was_empty || start < end
            });
            buffer.map_marks(&changes);
            assert_eq!(buffer.marks("ns"), marks);
            sound(&buffer.marks["ns"]);
        }
    }

    #[test]
    fn unsorted_marks_near_a_range_are_found_without_going_through_all() {
        // Short marks in no order, as a plugin drawing a long transcript's
        // pieces as they come sets them.
        let mut buffer = Buffer::new(BufferId(1), "file", &"x".repeat(20_000));
        let marks: Vec<Mark> = (0..2000)
            .map(|i| {
                let start = (i * 7919) % 19_990;
                Mark {
                    range: start..start + 5,
                    ..Mark::default()
                }
            })
            .collect();
        buffer.set_marks("unsorted", marks);
        let marks = buffer.marks.get("unsorted").unwrap();
        assert!(!marks.sorted);
        let near = marks.near(10_000..10_080).count();
        assert!(near < 40, "{near} of 2000 looked at for 80 bytes");
    }

    #[test]
    fn signs_and_folds_are_found_in_their_namespaces_only() {
        let mut buffer = Buffer::new(BufferId(1), "file", &"x".repeat(100));
        buffer.set_marks("plain", spread(3, 50));
        assert!(!buffer.has_signs(ViewId(0), &[]));
        assert_eq!(buffer.folds_for(ViewId(0), &[]).count(), 0);
        let sign = Mark {
            range: 10..12,
            sign: Some(Arc::from("!")),
            ..Mark::default()
        };
        let fold = Mark {
            range: 20..40,
            fold: true,
            view: Some(ViewId(2)),
            ..Mark::default()
        };
        buffer.set_marks("both", vec![sign, fold]);
        assert!(buffer.has_signs(ViewId(0), &[]));
        assert!(!buffer.has_signs(ViewId(0), &[Arc::from("both")]));
        // The fold is only view 2's.
        assert_eq!(buffer.folds_for(ViewId(0), &[]).count(), 0);
        assert_eq!(buffer.folds_for(ViewId(2), &[]).count(), 1);
    }
}
