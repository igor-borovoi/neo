const std = @import("std");
const types = @import("types.zig");
const palette = @import("palette.zig");

const allocator = std.heap.wasm_allocator;

const default_fg: u32 = 0xCCCCCC;

const Glyph = struct {
    cp: u21 = ' ',
    style: u32 = 0,
};

/// Overlapping streams write a cell several times a frame, and most cells end the
/// frame as they began, so only the final difference is sent to the canvas.
const Cell = struct {
    glyph: Glyph = .{},
    shown: Glyph = .{}, // what the canvas has
    touched: bool = false, // listed in `touched`
};

var grid_lines: u16 = 24;
var grid_cols: u16 = 80;
var cells: []Cell = &.{};
var touched: std.ArrayList(u32) = .empty; // indexes of cells written this frame
var ops: std.ArrayList(u32) = .empty;
var clear_requested: bool = false;

var cur_rgb: u32 = default_fg;
var cur_bold: bool = false;

var color_overrides: [256]?u32 = @splat(null);
var pair_rgb: [256]u32 = @splat(default_fg);

pub fn setSize(new_lines: u16, new_cols: u16) void {
    const size = @as(usize, new_lines) * @as(usize, new_cols);
    if (cells.len != size) {
        allocator.free(cells);
        cells = allocator.alloc(Cell, size) catch @panic("OOM");
    }
    grid_lines = new_lines;
    grid_cols = new_cols;
    clearScreen();
}

pub fn beginFrame() void {
    ops.clearRetainingCapacity();
    clear_requested = false;
}

/// Build the draw ops for the cells that changed since the last frame.
pub fn endFrame() void {
    for (touched.items) |idx| {
        const cell = &cells[idx];
        cell.touched = false;
        if (std.meta.eql(cell.glyph, cell.shown)) continue;
        const pos = ((idx / grid_cols) << 16) | (idx % grid_cols);
        ops.appendSlice(allocator, &.{ pos, cell.glyph.cp, cell.glyph.style }) catch continue;
        cell.shown = cell.glyph;
    }
    touched.clearRetainingCapacity();
}

pub fn opsPtr() [*]const u32 {
    return ops.items.ptr;
}

pub fn opsLen() usize {
    return ops.items.len;
}

pub fn clearRequested() bool {
    return clear_requested;
}

pub fn lines() u16 {
    return grid_lines;
}

pub fn cols() u16 {
    return grid_cols;
}

pub fn clearScreen() void {
    @memset(cells, .{});
    touched.clearRetainingCapacity();
    ops.clearRetainingCapacity();
    clear_requested = true;
}

pub fn attrSet(bold: bool, pair: i16) void {
    cur_bold = bold;
    cur_rgb = if (pair >= 0) pair_rgb[@intCast(pair)] else default_fg;
}

pub fn attrBoldOn() void {
    cur_bold = true;
}

pub fn attrReset() void {
    cur_bold = false;
    cur_rgb = default_fg;
}

fn putCp(y: u16, x: u16, cp: u21) void {
    if (y >= grid_lines or x >= grid_cols) return;
    // Blank cells look the same in every style
    const style = if (cp == ' ') 0 else (cur_rgb << 8) | @intFromBool(cur_bold);
    const idx = @as(u32, y) * grid_cols + x;
    const cell = &cells[idx];
    cell.glyph = .{ .cp = cp, .style = style };
    if (cell.touched) return;
    touched.append(allocator, idx) catch return;
    cell.touched = true;
}

pub fn putEntry(y: u16, x: u16, entry: *const types.CharEntry) void {
    putCp(y, x, entry.codepoint);
}

pub fn putAscii(y: u16, x: u16, ch: u8) void {
    putCp(y, x, ch);
}

pub fn isCellEmpty(y: u16, x: u16) bool {
    if (y >= grid_lines or x >= grid_cols) return true;
    const cp = cells[@as(usize, y) * grid_cols + x].glyph.cp;
    return cp == 0 or cp == ' ';
}

pub fn useDefaultColors() void {}

pub fn initPair(pair: i16, fg: i16, bg: i16) void {
    _ = bg;
    if (pair < 0) return;
    pair_rgb[@intCast(pair)] = if (fg >= 0 and fg < 256)
        color_overrides[@intCast(fg)] orelse palette.xterm[@intCast(fg)]
    else
        default_fg;
}

/// There is no terminal theme here, so this falls back to the standard colors.
pub fn initThemePair(pair: i16, ansi: i16) void {
    initPair(pair, ansi, -1);
}

pub fn initColor(idx: i16, r: i16, g: i16, b: i16) void {
    if (idx < 0 or idx >= 256) return;
    const scale = palette.scaleComponent;
    color_overrides[@intCast(idx)] = (scale(r) << 16) | (scale(g) << 8) | scale(b);
}

var hud_pair: i16 = -1;

pub fn setBackgroundPair(pair: i16) void {
    hud_pair = pair;
}

/// Color of the page's notices and message box, which are HTML.
pub fn hudRgb() u32 {
    return if (hud_pair >= 0) pair_rgb[@intCast(hud_pair)] else default_fg;
}
