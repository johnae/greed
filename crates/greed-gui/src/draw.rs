//! A frame's grid of cells as what the GPU draws: rectangles for
//! backgrounds, lines and the cursor, and glyphs from the atlas. Each
//! shaped cluster is put at its own cell, so a glyph from a fallback font
//! or a ligature never pushes the rest of the line off the grid.

use std::collections::HashMap;
use std::hash::{Hash, Hasher};
use std::rc::Rc;

use bytemuck::{Pod, Zeroable};
use cosmic_text::PhysicalGlyph;
use greed_core::CursorShape;
use greed_core::image::ImageId;
use greed_core::render::grid::{self, Cell, Content};
use greed_core::render::{Frame, ImagePlacement, Position, Rect};
use greed_core::theme::{Checkbox, Medium, Style, Underline};
use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};

use crate::boxdraw;
use crate::color::{Look, Palette, Rgba, look};
use crate::columns::{Columns, lay_out, lay_out_row, style_of};
use crate::text::{Atlas, Fonts, Full, Slot, TextStyle};

/// One quad on screen, in pixels from the top left.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Pod, Zeroable)]
pub struct Instance {
    pub pos: [f32; 2],
    pub size: [f32; 2],
    /// The atlas region, as 0-1 coordinates: left, top, right, bottom.
    pub uv: [f32; 4],
    pub color: [f32; 4],
    /// `RECT`, `MASK`, `COLOR`, `ROUND` or `SHADOW`.
    pub kind: u32,
    /// The box it's drawn within, as left, top, right, bottom; what's
    /// outside isn't drawn, like the rows of a pane gliding past its edge.
    pub clip: [f32; 4],
}

/// A clip that cuts nothing.
pub const NO_CLIP: [f32; 4] = [-1.0e9, -1.0e9, 1.0e9, 1.0e9];

/// A rectangle of one color.
pub const RECT: u32 = 0;
/// A glyph drawn in the text's color.
pub const MASK: u32 = 1;
/// A glyph with colors of its own, like an emoji.
pub const COLOR: u32 = 2;
/// A box with rounded corners: `uv[0]` their radius, `uv[1]` the width of
/// its outline, or 0 to fill it.
pub const ROUND: u32 = 3;
/// A soft shadow: a box with corners `uv[0]` round, inset `uv[1]` from the
/// quad's edges and fading out over `uv[1]` either side of its edge.
pub const SHADOW: u32 = 4;

/// What one frame draws: the background, then the quads in order, then the
/// images over them. Scenes' images go between the quads' backgrounds and
/// the rest, under the text.
pub struct Scene {
    pub background: Rgba,
    pub instances: Vec<Instance>,
    /// How many of the quads are backgrounds, drawn under scenes.
    pub backgrounds: usize,
    pub under: Vec<(ImageId, Instance)>,
    pub images: Vec<(ImageId, Instance)>,
    /// Where each row's cells went, for the mouse.
    pub columns: Columns,
}

/// Where each image goes, `COLOR` quads to draw with the image's own
/// texture: the part of it from its cell (`col`, `row`) on, stretched over
/// the cells it's placed on.
fn images(placements: &[ImagePlacement], cell_w: f32, cell_h: f32) -> Vec<(ImageId, Instance)> {
    placements
        .iter()
        .map(|p| {
            let (cols, rows) = (f32::from(p.cols.max(1)), f32::from(p.rows.max(1)));
            let instance = Instance {
                pos: [f32::from(p.rect.x) * cell_w, f32::from(p.rect.y) * cell_h],
                size: [
                    f32::from(p.rect.width) * cell_w,
                    f32::from(p.rect.height) * cell_h,
                ],
                uv: [
                    f32::from(p.col) / cols,
                    f32::from(p.row) / rows,
                    ((f32::from(p.col) + f32::from(p.rect.width)) / cols).min(1.0),
                    ((f32::from(p.row) + f32::from(p.rect.height)) / rows).min(1.0),
                ],
                color: [1.0; 4],
                kind: COLOR,
                clip: NO_CLIP,
            };
            (p.id, instance)
        })
        .collect()
}

fn rect(x: f32, y: f32, w: f32, h: f32, color: Rgba) -> Instance {
    Instance {
        pos: [x, y],
        size: [w, h],
        uv: [0.0; 4],
        color,
        kind: RECT,
        clip: NO_CLIP,
    }
}

/// What the window draws besides the grid's cells: images, and the floats
/// it gives a look of its own.
#[derive(Debug, Default)]
pub struct Chrome<'a> {
    pub images: &'a [ImagePlacement],
    /// Images under the text, as scenes are drawn.
    pub under: &'a [ImagePlacement],
    /// Each float's text, which its border goes around one cell out.
    pub floats: Vec<Rect>,
    /// The grid without its floats, what's under them: what shows around a
    /// rounded border, and how the text beside a float is laid out. Empty
    /// without floats.
    pub beneath: Vec<Vec<Cell>>,
    /// Floats with rounded corners and an outline instead of box lines.
    pub rounded: bool,
    /// Floats casting a soft shadow on what's under them: unless the theme
    /// turns it off.
    pub shadows: bool,
    /// How text looks where nothing says otherwise (`ui.text`): its
    /// background is the window's, behind every cell.
    pub text: Style,
    /// The cells lit up as the mouse is over them.
    pub hover: Option<Hovered>,
}

/// Cells `from` to `to` (not included) of `row`: something the mouse is
/// over whose style asks to be lit up then (`hover`), like a button.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Hovered {
    pub row: usize,
    pub from: usize,
    pub to: usize,
}

impl Hovered {
    fn holds(&self, (col, row): (usize, usize)) -> bool {
        row == self.row && (self.from..self.to).contains(&col)
    }
}

/// What the mouse can light up in `grid`: each run of cells in one style
/// that asks for it.
pub fn hoverable(grid: &[Vec<Cell>]) -> Vec<Hovered> {
    let mut out = Vec::new();
    for (row, cells) in grid.iter().enumerate() {
        let mut col = 0;
        for same in cells.chunk_by(|a, b| a.style == b.style) {
            if same[0].style.hover == Some(true) {
                out.push(Hovered {
                    row,
                    from: col,
                    to: col + same.len(),
                });
            }
            col += same.len();
        }
    }
    out
}

/// The run of `runs` the mouse at `at` (column, row) is over, if any.
pub fn hovered(runs: &[Hovered], at: (usize, usize)) -> Option<Hovered> {
    runs.iter().copied().find(|h| h.holds(at))
}

/// What an input method is composing, `text`, put into `grid` at `at` as
/// it would be typed there: underlined, the rest of the row moved along
/// (and cut at its end). Gives where the cursor goes, `cursor` bytes into
/// it (its end when not given).
pub fn preedit(
    grid: &mut [Vec<Cell>],
    at: Position,
    text: &str,
    cursor: Option<usize>,
) -> Position {
    let (col, row) = (usize::from(at.col), usize::from(at.row));
    let Some(cells) = grid.get_mut(row).filter(|r| col <= r.len()) else {
        return at;
    };
    let style = Style {
        underline: Some(Underline::Line),
        ..cells.get(col).map_or_else(Style::default, |c| c.style)
    };
    let mut added = Vec::new();
    let mut before = 0;
    for (i, c) in text.char_indices() {
        let wide = c.width().unwrap_or(1).max(1);
        if cursor.is_none_or(|k| i < k) {
            before += wide;
        }
        added.push(Cell {
            text: c.to_string(),
            style,
            scale: 1,
        });
        // A wide character's later cell comes empty.
        for _ in 1..wide {
            added.push(Cell {
                text: String::new(),
                style,
                scale: 1,
            });
        }
    }
    let width = cells.len();
    cells.splice(col..col, added);
    cells.truncate(width);
    Position {
        col: u16::try_from((col + before).min(width.saturating_sub(1))).unwrap_or(at.col),
        row: at.row,
    }
}

/// How much of a hovered cell's text color goes into its background.
const HOVER_LIGHT: f32 = 0.18;

impl<'a> Chrome<'a> {
    /// What `frame` has besides its cells, its floats looking as the theme's
    /// `ui.float` says for the window (`rounded`, `shadow`). Floats cast a
    /// shadow unless the theme says `shadow = false`.
    pub fn of(frame: &'a Frame) -> Self {
        let float = frame.theme.style("ui.float", Medium::Gui);
        // A float without a border is plain cells, with no box drawn around it.
        let floats: Vec<Rect> = frame.bordered_floats().collect();
        let beneath = if floats.is_empty() {
            Vec::new()
        } else {
            grid::compose_beneath(frame, Medium::Gui)
        };
        Chrome {
            images: &frame.images,
            under: &[],
            floats,
            beneath,
            rounded: float.rounded == Some(true),
            shadows: float.shadow != Some(false),
            text: frame.theme.style("ui.text", Medium::Gui),
            hover: None,
        }
    }
}

/// `grid` drawn with `fonts`, the cursor at `cursor` in `shape` if given,
/// with `chrome`'s images over it and its looks. Fails when the atlas fills
/// up; clear it and build again.
pub fn build(
    grid: &[Vec<Cell>],
    cursor: Option<(Position, CursorShape)>,
    chrome: &Chrome,
    fonts: &mut Fonts,
    atlas: &mut Atlas,
    palette: &Palette,
) -> Result<Scene, Full> {
    let mut drawn = TextRows::default();
    build_with(grid, cursor, chrome, (fonts, atlas, &mut drawn), palette)
}

/// Each row's text as drawn last, to draw again for a row drawn the same,
/// where it was or moved by scrolling: shaping and placing glyphs is most of
/// the work, and most frames change a row or two.
#[derive(Default)]
pub struct TextRows {
    /// The atlas the quads point into, as how often it was cleared.
    atlas: u64,
    /// The rows of the frame before, and of this one so far, by row.
    before: Vec<Option<Rc<TextRow>>>,
    now: Vec<Option<Rc<TextRow>>>,
    /// The rows of the frame before by their text's hash, made when a row
    /// isn't where it was.
    moved: Option<HashMap<u64, usize>>,
}

/// What a row's text was drawn from, and its quads, from the row's top.
struct TextRow {
    hash: u64,
    cells: Vec<Cell>,
    looks: Vec<Look>,
    heights: Vec<usize>,
    xs: Option<Vec<f32>>,
    outlined: Vec<bool>,
    hidden: Vec<bool>,
    quads: Vec<Instance>,
}

impl TextRow {
    /// Draws `row`'s text as [`text_row`] does, its quads from its top.
    fn new(
        (row, looks): (&[Cell], &[Look]),
        at: &RowAt,
        (fonts, atlas): (&mut Fonts, &mut Atlas),
    ) -> Result<Self, Full> {
        let mut quads = Vec::new();
        text_row(row, looks, at, fonts, atlas, &mut quads)?;
        let top = at.y as f32 * fonts.cell_h;
        for quad in &mut quads {
            quad.pos[1] -= top;
        }
        Ok(TextRow {
            hash: text_hash(row),
            cells: row.to_vec(),
            looks: looks.to_vec(),
            heights: at.heights.to_vec(),
            xs: at.columns.row(at.y).map(<[f32]>::to_vec),
            outlined: at.outlined.to_vec(),
            hidden: at.hidden.to_vec(),
            quads,
        })
    }

    fn drew(&self, cells: &[Cell], looks: &[Look], at: &RowAt) -> bool {
        self.cells == cells
            && self.looks == looks
            && self.heights == at.heights
            && self.xs.as_deref() == at.columns.row(at.y)
            && self.outlined == at.outlined
            && self.hidden == at.hidden
    }
}

/// A hash of a row's text, to find it again where it moved.
fn text_hash(cells: &[Cell]) -> u64 {
    let mut hasher = std::hash::DefaultHasher::new();
    for cell in cells {
        cell.text.hash(&mut hasher);
        cell.scale.hash(&mut hasher);
    }
    hasher.finish()
}

impl TextRows {
    /// Starts a frame: what the last one drew is what this one can reuse.
    fn start(&mut self, atlas: &Atlas) {
        if self.atlas == atlas.cleared {
            self.before = std::mem::take(&mut self.now);
        } else {
            self.atlas = atlas.cleared;
            self.before.clear();
            self.now.clear();
        }
        self.moved = None;
    }

    /// The row the frame before drew as `row` is drawn now, at its own
    /// row or another.
    fn find(&mut self, row: &[Cell], looks: &[Look], at: &RowAt) -> Option<Rc<TextRow>> {
        if let Some(Some(drawn)) = self.before.get(at.y)
            && drawn.drew(row, looks, at)
        {
            return Some(drawn.clone());
        }
        let before = &self.before;
        let moved = self.moved.get_or_insert_with(|| {
            before
                .iter()
                .enumerate()
                .filter_map(|(y, drawn)| Some((drawn.as_ref()?.hash, y)))
                .collect()
        });
        let drawn = self.before[*moved.get(&text_hash(row))?].as_ref()?;
        drawn.drew(row, looks, at).then(|| drawn.clone())
    }

    /// Draws `row`'s text as [`text_row`] does, or puts in the quads it
    /// made for a row drawn the same way last time.
    fn draw(
        &mut self,
        (row, looks): (&[Cell], &[Look]),
        at: &RowAt,
        (fonts, atlas): (&mut Fonts, &mut Atlas),
        out: &mut Vec<Instance>,
    ) -> Result<(), Full> {
        let top = at.y as f32 * fonts.cell_h;
        let drawn = match self.find(row, looks, at) {
            Some(drawn) => drawn,
            None => Rc::new(TextRow::new((row, looks), at, (fonts, atlas))?),
        };
        out.extend(drawn.quads.iter().map(|quad| {
            let mut quad = *quad;
            quad.pos[1] += top;
            quad
        }));
        if self.now.len() <= at.y {
            self.now.resize_with(at.y + 1, || None);
        }
        self.now[at.y] = Some(drawn);
        Ok(())
    }
}

/// [`build`], drawing rows' text again from `drawn` where it can.
pub fn build_with(
    grid: &[Vec<Cell>],
    cursor: Option<(Position, CursorShape)>,
    chrome: &Chrome,
    (fonts, atlas, drawn): (&mut Fonts, &mut Atlas, &mut TextRows),
    palette: &Palette,
) -> Result<Scene, Full> {
    drawn.start(atlas);
    let (cw, ch) = (fonts.cell_w, fonts.cell_h);
    let background = look(&chrome.text, palette).bg;
    let mut looks: Vec<Vec<Look>> = grid
        .iter()
        .map(|row| row.iter().map(|cell| look(&cell.style, palette)).collect())
        .collect();
    let heights = cell_heights(grid);
    // What the mouse is over: its background a little toward its text's
    // color, as a badge so it reads as one thing.
    if let Some(h) = chrome.hover
        && let Some(row) = looks.get_mut(h.row)
    {
        for l in row.iter_mut().take(h.to).skip(h.from) {
            for i in 0..3 {
                l.bg[i] += (l.fg[i] - l.bg[i]) * HOVER_LIGHT;
            }
            l.badge = true;
        }
    }
    // The cursor takes the cells of what it's on: a scaled character's are
    // wider and taller.
    let cursor = cursor.map(|(at, shape)| {
        let (col, row) = (usize::from(at.col), usize::from(at.row));
        let cell = grid.get(row).and_then(|r| r.get(col));
        let k = cell.map_or(1, |c| usize::from(c.scale.max(1)));
        let wide = cell.map_or(1, |c| c.text.width().max(1));
        (shape, col, row, wide * k, k)
    });
    // A block cursor shows its cells reversed.
    if let Some((CursorShape::Block, col, row, w, h)) = cursor {
        for line in looks.iter_mut().skip(row).take(h) {
            for l in line.iter_mut().skip(col).take(w) {
                std::mem::swap(&mut l.fg, &mut l.bg);
            }
        }
    }
    // Floats are boxes over what's under them: its backgrounds (going on
    // under rounded borders), then every float's shadow, so none falls on
    // another float, then their fills and outlines, then the backgrounds
    // inside them (a picker's current line, a title over the outline).
    let regions = regions(grid, chrome);
    let mut columns = lay_out(grid, &looks, &snaps(grid, &regions), fonts);
    let beneath = beneath_looks(chrome, &regions, palette);
    let hidden = beside_floats(&mut columns, chrome, &beneath, &regions, fonts);
    let boxes = float_boxes(chrome, &looks, (cw, ch));
    let mut instances = Vec::new();
    let fill = |pass: Pass, out: &mut Vec<Instance>| {
        backgrounds(
            &looks, &heights, &regions, pass, &columns, ch, background, out,
        );
    };
    fill(Pass::Under, &mut instances);
    let rounded = chrome.rounded;
    if rounded {
        beneath_borders(
            &beneath,
            &chrome.floats,
            &columns,
            ch,
            background,
            &mut instances,
        );
    }
    float_shapes(&boxes, chrome, background, &mut instances);
    fill(Pass::Floats { border: !rounded }, &mut instances);
    let backgrounds = instances.len();
    let border: Vec<Vec<bool>> = regions
        .iter()
        .map(|row| {
            row.iter()
                .map(|&r| rounded && r == Region::Border)
                .collect()
        })
        .collect();
    lines_under(&looks, &heights, &columns, fonts, &mut instances);
    for (y, (row, row_looks)) in grid.iter().zip(&looks).enumerate() {
        let at = RowAt {
            y,
            heights: &heights[y],
            columns: &columns,
            outlined: &border[y],
            hidden: hidden.get(y).map_or(&[], Vec::as_slice),
        };
        drawn.draw((row, row_looks), &at, (fonts, atlas), &mut instances)?;
    }
    if let Some((shape, col, row, w, h)) = cursor {
        let (x, w) = columns.span(row, col, col + w);
        let (y, h) = (row as f32 * ch, h as f32 * ch);
        let color = looks
            .get(row)
            .and_then(|r| r.get(col))
            .map_or(background, |l| l.fg);
        let line = (cw / 8.0).round().max(1.0);
        match shape {
            CursorShape::Block => {}
            CursorShape::Bar => instances.push(rect(x, y, line, h, color)),
            CursorShape::Underline => instances.push(rect(x, y + h - line, w, line, color)),
        }
    }
    Ok(Scene {
        background,
        instances,
        backgrounds,
        under: images(chrome.under, cw, ch),
        images: images(chrome.images, cw, ch),
        columns,
    })
}

/// Draws each of `contents`, views laid out at another size than they have
/// (like a terminal sized for another client's screen), scaled into its
/// rect from its top left, keeping its shape, over `scene`.
pub fn add_scaled(
    scene: &mut Scene,
    contents: &[Content],
    shape: CursorShape,
    chrome: &Chrome,
    fonts: &mut Fonts,
    atlas: &mut Atlas,
    palette: &Palette,
) -> Result<(), Full> {
    let (cw, ch) = (fonts.cell_w, fonts.cell_h);
    let plain = Chrome {
        text: chrome.text,
        ..Chrome::default()
    };
    for content in contents {
        let rows = content.grid.len();
        let cols = content.grid.first().map_or(0, Vec::len);
        if rows == 0 || cols == 0 {
            continue;
        }
        let r = content.rect;
        let scale = (f32::from(r.width) / cols as f32).min(f32::from(r.height) / rows as f32);
        let cursor = content.cursor.map(|at| (at, shape));
        let drawn = build(&content.grid, cursor, &plain, fonts, atlas, palette)?;
        let (left, top) = (f32::from(r.x) * cw, f32::from(r.y) * ch);
        scene
            .instances
            .extend(drawn.instances.into_iter().map(|mut quad| {
                quad.pos = [left + quad.pos[0] * scale, top + quad.pos[1] * scale];
                quad.size = [quad.size[0] * scale, quad.size[1] * scale];
                quad
            }));
    }
    Ok(())
}

/// A run of cells shaped together: the text, and the cell each byte starts.
struct Run {
    text: String,
    /// The byte offset of each cell's text, with its column, in order.
    starts: Vec<(usize, usize)>,
    style: TextStyle,
    /// How many rows its line takes, for its baseline.
    height: usize,
}

/// Where a row's text goes: row `y`, how many rows each cell's text
/// takes (see [`cell_heights`]), its cells placed as `columns` says, and
/// which cells a float's rounded outline takes.
struct RowAt<'a> {
    y: usize,
    heights: &'a [usize],
    columns: &'a Columns,
    outlined: &'a [bool],
    /// Which cells are under a float though outside it (see
    /// [`beside_floats`]): their text isn't drawn.
    hidden: &'a [bool],
}

/// The glyphs of a row, in runs of one weight, slant, size and font so
/// ligatures and shaping work across them; box-drawing characters as
/// rectangles, except where a float's outline is. Text of every size sits
/// on one baseline.
fn text_row(
    row: &[Cell],
    looks: &[Look],
    at: &RowAt,
    fonts: &mut Fonts,
    atlas: &mut Atlas,
    out: &mut Vec<Instance>,
) -> Result<(), Full> {
    let (cw, ch) = (fonts.cell_w, fonts.cell_h);
    let top = at.y as f32 * ch;
    let unit = fonts.baseline;
    let baseline = |height: usize| top + height as f32 * unit;
    let mut run: Option<Run> = None;
    for (x, cell) in row.iter().enumerate() {
        let l = looks[x];
        let height = at.heights.get(x).copied().unwrap_or(1);
        if height == 0 || at.hidden.get(x) == Some(&true) {
            continue;
        }
        // A checkbox goes over its cells, in place of their text.
        if let Some(kind) = l.checkbox {
            if let Some(done) = run.take() {
                shape_run(&done, at, looks, baseline(done.height), fonts, atlas, out)?;
            }
            if x == 0 || looks[x - 1].checkbox != Some(kind) {
                let end = (x..looks.len())
                    .find(|&e| looks[e].checkbox != Some(kind))
                    .unwrap_or(looks.len());
                checkbox(
                    kind,
                    at.columns.span(at.y, x, end),
                    at,
                    &l,
                    fonts,
                    atlas,
                    out,
                )?;
            }
            continue;
        }
        if cell.text.is_empty() {
            continue;
        }
        let left = at.columns.x(at.y, x);
        let k = f32::from(cell.scale.max(1));
        let mut chars = cell.text.chars();
        let one = match (chars.next(), chars.next()) {
            (Some(c), None) => Some(c),
            _ => None,
        };
        if let Some(cap) = one.and_then(|c| round_cap(c, left, top, cw * k, ch * k, l.fg)) {
            if let Some(done) = run.take() {
                shape_run(&done, at, looks, baseline(done.height), fonts, atlas, out)?;
            }
            out.push(cap);
            continue;
        }
        if let Some(rects) = one.and_then(|c| boxdraw::rects(c, cw * k, ch * k)) {
            if let Some(done) = run.take() {
                shape_run(&done, at, looks, baseline(done.height), fonts, atlas, out)?;
            }
            if !at.outlined.get(x).copied().unwrap_or(false) {
                for r in rects {
                    out.push(rect(left + r.x, top + r.y, r.w, r.h, l.fg));
                }
            }
            continue;
        }
        let style = style_of(cell, &l);
        if run
            .as_ref()
            .is_some_and(|r| r.style != style || r.height != height)
            && let Some(done) = run.take()
        {
            shape_run(&done, at, looks, baseline(done.height), fonts, atlas, out)?;
        }
        let r = run.get_or_insert_with(|| Run {
            text: String::new(),
            starts: Vec::new(),
            style,
            height,
        });
        r.starts.push((r.text.len(), x));
        r.text.push_str(&cell.text);
    }
    if let Some(done) = run {
        shape_run(&done, at, looks, baseline(done.height), fonts, atlas, out)?;
    }
    Ok(())
}

/// `run`'s glyphs, each cluster where its cell's text goes, on the baseline
/// at `baseline` pixels down.
fn shape_run(
    run: &Run,
    at: &RowAt,
    looks: &[Look],
    baseline: f32,
    fonts: &mut Fonts,
    atlas: &mut Atlas,
    out: &mut Vec<Instance>,
) -> Result<(), Full> {
    let (glyphs, _) = fonts.shape(&run.text, run.style);
    let size = atlas.size as f32;
    // Where each cluster starts in the shaped line, so marks drawn after
    // their base keep their place.
    let mut cluster: Option<(usize, f32)> = None;
    for glyph in glyphs.iter() {
        // A space draws nothing, and most cells are spaces.
        if matches!(run.text.as_bytes().get(glyph.start..glyph.end), Some(b" ")) {
            continue;
        }
        let i = run.starts.partition_point(|&(byte, _)| byte <= glyph.start);
        let Some(&(_, col)) = run.starts.get(i.saturating_sub(1)) else {
            continue;
        };
        let cluster_x = match cluster {
            Some((start, x)) if start == glyph.start => x,
            _ => {
                cluster = Some((glyph.start, glyph.x));
                glyph.x
            }
        };
        let offset = at.columns.x(at.y, col) - cluster_x;
        let physical = glyph.physical((offset, baseline), 1.0);
        if let Some(slot) = atlas.slot(physical.cache_key, fonts)? {
            out.push(glyph_quad(&physical, &slot, size, looks[col].fg));
        }
    }
    Ok(())
}

/// The quad that draws a glyph from its place in the atlas, in `color`
/// unless it has colors of its own.
fn glyph_quad(physical: &PhysicalGlyph, slot: &Slot, size: f32, color: Rgba) -> Instance {
    Instance {
        pos: [
            (physical.x + slot.left) as f32,
            (physical.y - slot.top) as f32,
        ],
        size: [slot.w as f32, slot.h as f32],
        uv: [
            slot.x as f32 / size,
            slot.y as f32 / size,
            (slot.x + slot.w) as f32 / size,
            (slot.y + slot.h) as f32 / size,
        ],
        color,
        kind: if slot.color { COLOR } else { MASK },
        clip: NO_CLIP,
    }
}

/// A checkbox over the cells from `left` across `width`: an outlined box,
/// or for a checked one a filled box with a tick in the background's color,
/// or for a choice a ring, with a dot in it when chosen.
fn checkbox(
    kind: Checkbox,
    (left, width): (f32, f32),
    at: &RowAt,
    look: &Look,
    fonts: &mut Fonts,
    atlas: &mut Atlas,
    out: &mut Vec<Instance>,
) -> Result<(), Full> {
    let ch = fonts.cell_h;
    let side = (ch * 0.62).min(width);
    let (x, y) = (
        left + (width - side) / 2.0,
        at.y as f32 * ch + (ch - side) / 2.0,
    );
    let radius = side * 0.22;
    let line = (ch / 14.0).round().max(1.0);
    match kind {
        Checkbox::Empty => {
            out.push(rounded(x, y, side, side, radius, line, look.fg));
            return Ok(());
        }
        Checkbox::Choice | Checkbox::Chosen => {
            out.push(rounded(x, y, side, side, side / 2.0, line, look.fg));
            if kind == Checkbox::Chosen {
                let dot = side * 0.45;
                let inset = (side - dot) / 2.0;
                out.push(rounded(
                    x + inset,
                    y + inset,
                    dot,
                    dot,
                    dot / 2.0,
                    0.0,
                    look.fg,
                ));
            }
            return Ok(());
        }
        Checkbox::Checked => {}
    }
    out.push(rounded(x, y, side, side, radius, 0.0, look.fg));
    let bold = TextStyle {
        bold: true,
        ..TextStyle::default()
    };
    let (glyphs, _) = fonts.shape("✓", bold);
    let atlas_size = atlas.size as f32;
    for glyph in glyphs.iter() {
        // In the middle of the box: a tick is about 0.7 of the font's size.
        let baseline = y + side / 2.0 + 0.35 * glyph.font_size;
        let physical = glyph.physical((x + (side - glyph.w) / 2.0 - glyph.x, baseline), 1.0);
        if let Some(slot) = atlas.slot(physical.cache_key, fonts)? {
            out.push(glyph_quad(&physical, &slot, atlas_size, look.bg));
        }
    }
    Ok(())
}

/// Underlines and strikethroughs, under the glyphs, on each row's shared
/// baseline. Rows under scaled text have none of their own.
fn lines_under(
    looks: &[Vec<Look>],
    heights: &[Vec<usize>],
    columns: &Columns,
    fonts: &Fonts,
    instances: &mut Vec<Instance>,
) {
    let ch = fonts.cell_h;
    let thickness = (ch / 16.0).round().max(1.0);
    for (y, row) in looks.iter().enumerate() {
        let top = y as f32 * ch;
        for (x, l) in row.iter().enumerate() {
            let height = heights[y].get(x).copied().unwrap_or(1);
            if height == 0 {
                continue;
            }
            let (baseline, bottom) = (height as f32 * fonts.baseline, height as f32 * ch);
            let (left, w) = columns.span(y, x, x + 1);
            if let Some((_, color)) = l.underline {
                let under = (top + baseline + thickness).min(top + bottom - thickness);
                instances.push(rect(left, under, w, thickness, color));
            }
            if let Some(color) = l.rule {
                instances.push(rect(left, top + bottom - thickness, w, thickness, color));
            }
            if l.strikethrough {
                let middle = top + (baseline * 0.65).round();
                instances.push(rect(left, middle, w, thickness, l.fg));
            }
        }
    }
}

/// How many rows each cell's text takes: one, and one more for each row
/// under it in a scaled line's rows (cells with scale 0), so the text of a
/// line with big text in it sits on one baseline; 0 for the cells in those
/// rows. Other panes' rows beside a scaled line are rows of their own.
fn cell_heights(grid: &[Vec<Cell>]) -> Vec<Vec<usize>> {
    let covered = |y: usize, x: usize| {
        grid.get(y)
            .and_then(|r| r.get(x))
            .is_some_and(|c| c.scale == 0)
    };
    grid.iter()
        .enumerate()
        .map(|(y, row)| {
            (0..row.len())
                .map(|x| {
                    if covered(y, x) {
                        0
                    } else {
                        1 + (y + 1..grid.len())
                            .take_while(|&below| covered(below, x))
                            .count()
                    }
                })
                .collect()
        })
        .collect()
}

/// A box with rounded corners, `ROUND`, of `color`.
fn rounded(x: f32, y: f32, w: f32, h: f32, radius: f32, outline: f32, color: Rgba) -> Instance {
    Instance {
        pos: [x, y],
        size: [w, h],
        uv: [radius, outline, radius, outline],
        color,
        kind: ROUND,
        clip: NO_CLIP,
    }
}

/// The floats' boxes: every shadow first, so none falls on another float,
/// then each fill, and its outline when rounded. A shadow on a light
/// `background` is lighter than on a dark one, where it has to be deeper to
/// show at all.
fn float_shapes(boxes: &[FloatBox], chrome: &Chrome, background: Rgba, out: &mut Vec<Instance>) {
    if chrome.shadows {
        let light = 0.2126 * background[0] + 0.7152 * background[1] + 0.0722 * background[2];
        let depth = if light > 0.5 { 0.18 } else { 0.7 };
        out.extend(boxes.iter().map(|b| b.shadow(depth)));
    }
    for b in boxes {
        out.push(b.fill());
        if chrome.rounded {
            b.outline(out);
        }
    }
}

/// A float as the window draws it: where its box goes in pixels (through
/// the middle of its border cells when rounded, around them when not), and
/// its colors.
struct FloatBox {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    radius: f32,
    line: f32,
    /// How far its shadow fades out.
    blur: f32,
    fill: Rgba,
    border: Rgba,
}

impl FloatBox {
    /// Its shadow: one soft edge, a little lower than the box, so it falls
    /// mostly below it, as from a light above; black at `depth` opacity
    /// where it's darkest.
    fn shadow(&self, depth: f32) -> Instance {
        let blur = self.blur;
        Instance {
            pos: [self.x - blur, self.y - blur + blur / 2.0],
            size: [self.w + 2.0 * blur, self.h + 2.0 * blur],
            uv: [self.radius, blur, self.radius, blur],
            color: [0.0, 0.0, 0.0, depth],
            kind: SHADOW,
            clip: NO_CLIP,
        }
    }

    /// Its fill, over whatever shadows fell on it.
    fn fill(&self) -> Instance {
        self.shape(0.0, self.fill)
    }

    /// Its rounded outline, in its border's color.
    fn outline(&self, out: &mut Vec<Instance>) {
        out.push(self.shape(self.line, self.border));
    }

    fn shape(&self, outline: f32, color: Rgba) -> Instance {
        rounded(self.x, self.y, self.w, self.h, self.radius, outline, color)
    }
}

/// The boxes of `chrome`'s floats, colored as their cells are.
fn float_boxes(chrome: &Chrome, looks: &[Vec<Look>], (cw, ch): (f32, f32)) -> Vec<FloatBox> {
    let line = (ch / 16.0).round().max(1.0);
    chrome
        .floats
        .iter()
        .filter_map(|r| {
            let (x, y) = (usize::from(r.x), usize::from(r.y));
            // Colored as its top left corner, a border cell: a text cell may
            // have the cursor on it, or a line's style.
            let corner = looks.get(y.checked_sub(1)?)?.get(x.checked_sub(1)?)?;
            let (fill, border) = (corner.bg, corner.fg);
            // The border is the cells around the text.
            let (left, top) = ((f32::from(r.x) - 1.0) * cw, (f32::from(r.y) - 1.0) * ch);
            let (w, h) = (
                (f32::from(r.width) + 2.0) * cw,
                (f32::from(r.height) + 2.0) * ch,
            );
            let (dx, dy, radius) = if chrome.rounded {
                (cw / 2.0, ch / 2.0, cw.min(ch) * 0.8)
            } else {
                (0.0, 0.0, 0.0)
            };
            Some(FloatBox {
                x: left + dx,
                y: top + dy,
                w: w - 2.0 * dx,
                h: h - 2.0 * dy,
                radius,
                line,
                blur: ch * 0.6,
                fill,
                border,
            })
        })
        .collect()
}

/// Where a cell is, for floats drawn as boxes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Region {
    Outside,
    /// In a float's border, the cells around its text.
    Border,
    /// Text in a float's border, like its title.
    Title,
    Inside,
}

/// Each cell's region, for `chrome`'s floats.
fn regions(grid: &[Vec<Cell>], chrome: &Chrome) -> Vec<Vec<Region>> {
    let mut regions: Vec<Vec<Region>> = grid
        .iter()
        .map(|row| vec![Region::Outside; row.len()])
        .collect();
    for r in &chrome.floats {
        let (x, y) = (usize::from(r.x), usize::from(r.y));
        let (w, h) = (usize::from(r.width), usize::from(r.height));
        let (Some(left), Some(top)) = (x.checked_sub(1), y.checked_sub(1)) else {
            continue;
        };
        for (row, cells) in regions.iter_mut().enumerate().skip(top).take(h + 2) {
            let edge = row == top || row == y + h;
            for (col, cell) in cells.iter_mut().enumerate().skip(left).take(w + 2) {
                // Text in the border, like a title, sits on the float's
                // color over its outline.
                let line = grid[row][col]
                    .text
                    .chars()
                    .next()
                    .is_none_or(|c| boxdraw::rects(c, 1.0, 1.0).is_some());
                *cell = match (edge || col == left || col == x + w, line) {
                    (true, true) => Region::Border,
                    (true, false) => Region::Title,
                    (false, _) => Region::Inside,
                };
            }
        }
    }
    regions
}

/// Which backgrounds a pass draws.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Pass {
    /// Outside floats, where the window's own color needs no drawing.
    Under,
    /// Inside floats, every cell, so it covers their fill, outline and
    /// shadow; with `border`, their border cells too.
    Floats { border: bool },
}

impl Pass {
    /// Whether a cell in `region` is drawn, and if so, even in the window's
    /// own color.
    fn draws(self, region: Region) -> Option<bool> {
        match (self, region) {
            (Pass::Under, Region::Outside) => Some(false),
            (Pass::Floats { .. }, Region::Inside | Region::Title)
            | (Pass::Floats { border: true }, Region::Border) => Some(true),
            _ => None,
        }
    }
}

/// How a run of cells' background is drawn.
#[derive(Debug, Clone, Copy, PartialEq)]
enum Shape {
    Block,
    /// A box with rounded corners inside the cells, for a style that asks
    /// for one, like a key cap.
    Badge,
    /// A badge's outline, for a style that asks for one, like the cursor
    /// of a pane your keys don't go to.
    Outline,
    /// A pill as tall as the text, for a title on a rounded float's outline.
    Title,
}

/// The backgrounds `pass` draws, a rectangle for each run of one color, or
/// a badge or pill over the background beside it. A cell of scaled text
/// has its background as tall as the rows it takes (`heights`), and the
/// cells under it none of their own: those rows are laid out apart, so
/// theirs would land elsewhere.
#[expect(
    clippy::too_many_arguments,
    reason = "each pass draws from the same frame's parts"
)]
fn backgrounds(
    looks: &[Vec<Look>],
    heights: &[Vec<usize>],
    regions: &[Vec<Region>],
    pass: Pass,
    columns: &Columns,
    ch: f32,
    background: Rgba,
    out: &mut Vec<Instance>,
) {
    let titled = pass == Pass::Floats { border: false };
    // Cards as left, width, color, top and bottom: a run in the next row at
    // the same place and color makes one taller. They go under the rest of
    // the pass, so a cell of another color in one, like the cursor's, shows.
    let mut cards: Vec<(f32, f32, Rgba, f32, f32)> = Vec::new();
    let start = out.len();
    for (y, row) in looks.iter().enumerate() {
        let top = y as f32 * ch;
        let carded = carded(row, |x| pass.draws(regions[y][x]).is_some());
        let mut x = 0;
        for same in carded.chunk_by(|a, b| a == b) {
            if let Some(bg) = same[0] {
                let (left, w) = columns.span(y, x, x + same.len());
                match cards
                    .iter_mut()
                    .find(|c| (c.0, c.1, c.2, c.4) == (left, w, bg, top))
                {
                    Some(card) => card.4 = top + ch,
                    None => cards.push((left, w, bg, top, top + ch)),
                }
            }
            x += same.len();
        }
        let bgs: Vec<Option<(Rgba, Shape, usize)>> = row
            .iter()
            .zip(&regions[y])
            .enumerate()
            .map(|(x, (l, &r))| {
                let height = heights[y].get(x).copied().unwrap_or(1);
                match pass.draws(r) {
                    _ if carded[x] == Some(l.bg) => None,
                    Some(always) if height > 0 && (always || l.bg != background) => {
                        let shape = if l.outline {
                            Shape::Outline
                        } else if l.badge {
                            Shape::Badge
                        } else if titled && r == Region::Title {
                            Shape::Title
                        } else {
                            Shape::Block
                        };
                        Some((l.bg, shape, height))
                    }
                    _ => None,
                }
            })
            .collect();
        let mut x = 0;
        for same in bgs.chunk_by(|a, b| a == b) {
            let (left, w) = columns.span(y, x, x + same.len());
            let beside = x
                .checked_sub(1)
                .and_then(|b| bgs[b])
                .filter(|b| b.1 == Shape::Block);
            x += same.len();
            match same[0] {
                Some((bg, Shape::Block, height)) => {
                    out.push(rect(left, top, w, ch * height as f32, bg));
                }
                Some((bg, shape, height)) => {
                    let h = ch * height as f32;
                    if let Some((under, _, _)) = beside {
                        out.push(rect(left, top, w, h, under));
                    }
                    out.push(badge(left, top, w, h, shape, bg));
                }
                None => {}
            }
        }
    }
    out.splice(
        start..start,
        cards.into_iter().map(|(left, w, bg, top, bottom)| {
            let h = bottom - top;
            rounded(
                left,
                top,
                w,
                h,
                (ch * 0.4).min(w / 2.0).min(h / 2.0),
                0.0,
                bg,
            )
        }),
    );
}

/// The color of the card each cell of `row` is in, if any. A card is a run
/// of cells whose style asks for one, in the color most of them have, and
/// the cells of that color either side, like text put in over its rows
/// with a style of its own.
fn carded(row: &[Look], drawn: impl Fn(usize) -> bool) -> Vec<Option<Rgba>> {
    let card: Vec<bool> = (0..row.len()).map(|x| row[x].card && drawn(x)).collect();
    let mut carded = vec![None; row.len()];
    let mut x = 0;
    for run in card.chunk_by(|a, b| a == b) {
        let (from, to) = (x, x + run.len());
        x = to;
        if !run[0] {
            continue;
        }
        let mut counts: Vec<(Rgba, usize)> = Vec::new();
        for l in &row[from..to] {
            match counts.iter_mut().find(|c| c.0 == l.bg) {
                Some(c) => c.1 += 1,
                None => counts.push((l.bg, 1)),
            }
        }
        let bg = counts.iter().max_by_key(|c| c.1).map(|c| c.0);
        // Its ends in other colors, like a margin, stay out; inside, like
        // the cursor, they're drawn over it.
        let ours = |x: &usize| Some(row[*x].bg) == bg;
        let (Some(first), Some(last)) = ((from..to).find(ours), (from..to).rfind(ours)) else {
            continue;
        };
        let joins = |x: &usize| ours(x) && drawn(*x);
        let left = (0..first).rev().take_while(joins).count();
        let right = (last + 1..row.len()).take_while(joins).count();
        carded[first - left..=last + right].fill(bg);
    }
    carded
}

/// Under the border cells of rounded floats, whose box goes through their
/// middle, what's under the float there (`beneath`): the floats took the
/// place of those cells, and a code block's or a panel's color, say,
/// should go on behind the border.
fn beneath_borders(
    beneath: &[Option<Vec<Look>>],
    floats: &[Rect],
    columns: &Columns,
    ch: f32,
    background: Rgba,
    out: &mut Vec<Instance>,
) {
    for r in floats {
        let (x0, y0) = (usize::from(r.x), usize::from(r.y));
        let (Some(left), Some(top)) = (x0.checked_sub(1), y0.checked_sub(1)) else {
            continue;
        };
        let (right, bottom) = (x0 + usize::from(r.width), y0 + usize::from(r.height));
        for (y, row) in beneath.iter().enumerate().take(bottom + 1).skip(top) {
            let Some(row) = row else { continue };
            let edge = y == top || y == bottom;
            for x in (left..=right.min(row.len().saturating_sub(1)))
                .filter(|&x| edge || x == left || x == right)
            {
                if row[x].bg != background {
                    let (cx, w) = columns.span(y, x, x + 1);
                    out.push(rect(cx, y as f32 * ch, w, ch, row[x].bg));
                }
            }
        }
    }
}

/// How what's under the floats looks, on each row a float is on.
fn beneath_looks(
    chrome: &Chrome,
    regions: &[Vec<Region>],
    palette: &Palette,
) -> Vec<Option<Vec<Look>>> {
    chrome
        .beneath
        .iter()
        .zip(regions)
        .map(|(row, regions)| {
            regions
                .iter()
                .any(|&r| r != Region::Outside)
                .then(|| row.iter().map(|c| look(&c.style, palette)).collect())
        })
        .collect()
}

/// Lays out the cells beside floats, on the rows they're on, where they'd
/// be with nothing over the row: prose beside a float goes on from where it
/// is under it rather than starting again at its edge. Returns, for each
/// row, the cells that puts under a float, whose text isn't drawn.
fn beside_floats(
    columns: &mut Columns,
    chrome: &Chrome,
    beneath: &[Option<Vec<Look>>],
    regions: &[Vec<Region>],
    fonts: &mut Fonts,
) -> Vec<Vec<bool>> {
    beneath
        .iter()
        .zip(&chrome.beneath)
        .zip(regions)
        .enumerate()
        .map(|(y, ((looks, row), regions))| {
            let Some(looks) = looks else {
                return Vec::new();
            };
            let snaps = row_snaps(row, &[]);
            let Some(under) = lay_out_row(row, looks, &snaps, fonts) else {
                return Vec::new();
            };
            let outside: Vec<bool> = regions.iter().map(|&r| r == Region::Outside).collect();
            columns.keep_beneath(y, &under, &outside)
        })
        .collect()
}

/// A badge behind text from `x` to `x + w` in a row at `top`: a box with
/// rounded corners a little inside its cells, so badges side by side stay
/// apart, or only its outline; or for a title, a pill with round ends.
fn badge(x: f32, top: f32, w: f32, ch: f32, shape: Shape, color: Rgba) -> Instance {
    let (h, gap, round) = if shape == Shape::Title {
        (ch * 0.84, 0.0, 0.5)
    } else {
        (ch * 0.8, ch * 0.02, 0.3)
    };
    let w = w - 2.0 * gap;
    rounded(
        x + gap,
        top + (ch - h) / 2.0,
        w,
        h,
        w.min(h) * round,
        if shape == Shape::Outline {
            (ch * 0.06).max(1.0)
        } else {
            0.0
        },
        color,
    )
}

/// The round ends Powerline fonts have for pills (U+E0B6 on the left, U+E0B4
/// on the right) as half circles in `color`, drawn crisp at any size rather
/// than from whatever font has them. The box reaches into the cell beside,
/// the pill's own, which is the same color.
fn round_cap(c: char, x: f32, top: f32, cw: f32, ch: f32, color: Rgba) -> Option<Instance> {
    let radius = cw.min(ch / 2.0);
    match c {
        '\u{e0b6}' => Some(rounded(x, top, 2.0 * cw, ch, radius, 0.0, color)),
        '\u{e0b4}' => Some(rounded(x - cw, top, 2.0 * cw, ch, radius, 0.0, color)),
        _ => None,
    }
}

/// Where a row's flowing prose must leave off and its cells go back to
/// their columns: where it goes into or out of a float, and at box-drawing
/// characters, the borders between panes and panels.
fn snaps(grid: &[Vec<Cell>], regions: &[Vec<Region>]) -> Vec<Vec<bool>> {
    grid.iter()
        .zip(regions)
        .map(|(row, regions)| row_snaps(row, regions))
        .collect()
}

/// [`snaps`] for one row, with its cells' `regions`, or none (`&[]`) for
/// a row as it is with no floats over it.
fn row_snaps(row: &[Cell], regions: &[Region]) -> Vec<bool> {
    row.iter()
        .enumerate()
        .map(|(x, cell)| {
            let border = cell
                .text
                .chars()
                .next()
                .is_some_and(|c| boxdraw::rects(c, 1.0, 1.0).is_some());
            border || (x > 0 && regions.get(x) != regions.get(x - 1))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cells(text: &str) -> Vec<Cell> {
        text.chars()
            .map(|c| Cell {
                text: c.to_string(),
                style: Style::default(),
                scale: 1,
            })
            .collect()
    }

    fn text(row: &[Cell]) -> String {
        row.iter().map(|c| c.text.as_str()).collect()
    }

    #[test]
    fn rows_drawn_again_from_before_come_out_as_drawn_anew() {
        let mut fonts = Fonts::new(None, 15.0);
        let mut atlas = Atlas::new(1024);
        let palette = Palette::default();
        let chrome = Chrome::default();
        let mut drawn = TextRows::default();
        let first = vec![cells("fn main() {"), cells("    one();"), cells("}")];
        let mut second = first.clone();
        second[1] = cells("    two();");
        let scrolled = vec![cells("    two();"), cells("}"), cells("fn main() {")];
        let cursor = Some((Position { col: 4, row: 1 }, CursorShape::Block));
        // A row changed, the cursor on it, then the atlas starting over, then
        // rows moving up.
        for (grid, clear) in [
            (&first, false),
            (&first, false),
            (&second, false),
            (&second, true),
            (&scrolled, false),
        ] {
            if clear {
                atlas.clear();
            }
            let kept = build_with(
                grid,
                cursor,
                &chrome,
                (&mut fonts, &mut atlas, &mut drawn),
                &palette,
            )
            .unwrap()
            .instances;
            let anew = build(grid, cursor, &chrome, &mut fonts, &mut atlas, &palette)
                .unwrap()
                .instances;
            assert_eq!(kept, anew);
        }
    }

    #[test]
    fn card_rows_stacked_on_each_other_are_one_rounded_box() {
        let mut fonts = Fonts::new(None, 15.0);
        let mut atlas = Atlas::new(1024);
        let palette = Palette::default();
        let (cw, ch) = (fonts.cell_w, fonts.cell_h);
        let shade = Some(greed_core::theme::Color::Rgb(40, 40, 60));
        let mut drawn = |card: Option<bool>| {
            let style = Style {
                bg: shade,
                card,
                ..Style::default()
            };
            let mut grid = vec![cells("          "); 5];
            for row in &mut grid[1..4] {
                for cell in &mut row[2..8] {
                    cell.style = style;
                }
                // A bar put in before it, of its color but no card of its own.
                row[1].style.bg = shade;
                // A margin after it, of the row's style but its own color.
                row[8].style = Style {
                    bg: Some(greed_core::theme::Color::Rgb(10, 10, 10)),
                    ..style
                };
            }
            // Something of another color in it, like the cursor.
            grid[2][5].style.bg = Some(greed_core::theme::Color::Rgb(200, 200, 200));
            build(
                &grid,
                None,
                &Chrome::default(),
                &mut fonts,
                &mut atlas,
                &palette,
            )
            .unwrap()
            .instances
        };
        let instances = drawn(Some(true));
        let rounded: Vec<_> = instances.iter().filter(|i| i.kind == ROUND).collect();
        assert_eq!(rounded.len(), 1, "{rounded:?}");
        assert_eq!(rounded[0].pos, [cw, ch]);
        assert_eq!(rounded[0].size, [7.0 * cw, 3.0 * ch]);
        let card = instances.iter().position(|i| i.kind == ROUND).unwrap();
        let inside = instances
            .iter()
            .position(|i| i.kind == RECT && i.pos == [5.0 * cw, 2.0 * ch])
            .expect("the cell of another color");
        assert!(card < inside, "drawn over the card");
        assert!(!drawn(None).iter().any(|i| i.kind == ROUND));
    }

    #[test]
    fn what_an_input_method_composes_goes_in_at_the_cursor_underlined_pushing_the_rest_along() {
        let mut grid = vec![cells("ab cd    ")];
        let at = Position { col: 3, row: 0 };
        let cursor = preedit(&mut grid, at, "日本", None);
        assert_eq!(text(&grid[0]), "ab 日本cd", "wide ones take two cells");
        assert_eq!(grid[0].len(), 9, "cut at the row's end");
        assert_eq!(grid[0][3].style.underline, Some(Underline::Line));
        assert_eq!(grid[0][7].style.underline, None, "what it pushed along");
        assert_eq!(cursor.col, 7, "after it");
        let mut grid = vec![cells("ab cd    ")];
        let cursor = preedit(&mut grid, at, "日本", Some("日".len()));
        assert_eq!(cursor.col, 5, "where the input method says, in bytes");
    }

    #[test]
    fn a_float_is_colored_as_its_border_whatever_its_first_text_cell_shows() {
        let plain = |fg: Rgba, bg: Rgba| Look {
            fg,
            bg,
            bold: false,
            italic: false,
            underline: None,
            strikethrough: false,
            prose: false,
            font: None,
            badge: false,
            outline: false,
            card: false,
            rule: None,
            checkbox: None,
        };
        let (edge, inside, cursor) = (
            [0.5, 0.5, 0.5, 1.0],
            [0.1, 0.1, 0.1, 1.0],
            [1.0, 0.0, 1.0, 1.0],
        );
        let mut looks = vec![vec![plain(edge, inside); 5]; 3];
        // The cursor on its first text cell, a heading's line style before it.
        looks[1][1] = plain(inside, cursor);
        looks[1][0] = plain(cursor, inside);
        let chrome = Chrome {
            images: &[],
            under: &[],
            floats: vec![Rect {
                x: 1,
                y: 1,
                width: 3,
                height: 1,
            }],
            beneath: Vec::new(),
            rounded: true,
            shadows: false,
            text: Style::default(),
            hover: None,
        };
        let boxes = float_boxes(&chrome, &looks, (8.0, 16.0));
        assert_eq!((boxes[0].fill, boxes[0].border), (inside, edge));
    }
}
