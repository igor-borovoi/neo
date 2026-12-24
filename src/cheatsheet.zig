//! The keys, in a box in the middle of the screen while the rain is paused.
//! Native hosts only; the browser page shows the same list as HTML.
const std = @import("std");
const types = @import("types.zig");
const term = @import("term.zig");

const TITLE = " Keys ";
const Row = struct { keys: []const u8, does: []const u8 };
pub const ROWS = [_]Row{
    .{ .keys = "Space, p", .does = "resume (paused)" },
    .{ .keys = "Up, Down", .does = "speed" },
    .{ .keys = "Left, Right", .does = "charset" },
    .{ .keys = "c, C", .does = "color" },
    .{ .keys = "+, -", .does = "density" },
    .{ .keys = "d, D", .does = "shading detail" },
    .{ .keys = "f, F", .does = "frame rate" },
    .{ .keys = "Enter", .does = "message" },
    .{ .keys = "r", .does = "restart as launched" },
    .{ .keys = "q, Esc", .does = "quit" },
};
const KEYS_WIDTH: u16 = 13;
const DOES_WIDTH: u16 = 20;
pub const WIDTH: u16 = KEYS_WIDTH + DOES_WIDTH + 4; // borders and a space inside each
pub const HEIGHT: u16 = ROWS.len + 2;

/// Whether there is room for it under the two notice rows
pub fn fits() bool {
    return term.cols() >= WIDTH and term.lines() >= HEIGHT + 4;
}

pub fn draw(ascii_borders: bool) void {
    if (!fits()) return;
    const left = (term.cols() - WIDTH) / 2;
    const top = (term.lines() - HEIGHT) / 2;

    term.attrReset();
    term.attrBoldOn();
    border(top, left, "┌", "┐", TITLE, ascii_borders);
    for (ROWS, 1..) |row, i| {
        const y = top + @as(u16, @intCast(i));
        put(y, left, "│", '|', ascii_borders);
        for (1..WIDTH - 1) |j| {
            const ch: u8 = if (j >= 2 and j - 2 < row.keys.len)
                row.keys[j - 2]
            else if (j >= 2 + KEYS_WIDTH and j - 2 - KEYS_WIDTH < row.does.len)
                row.does[j - 2 - KEYS_WIDTH]
            else
                ' ';
            term.putAscii(y, left + @as(u16, @intCast(j)), ch);
        }
        put(y, left + WIDTH - 1, "│", '|', ascii_borders);
    }
    border(top + HEIGHT - 1, left, "└", "┘", "", ascii_borders);
    term.attrReset();
}

fn border(y: u16, left: u16, start: []const u8, end: []const u8, label: []const u8, ascii: bool) void {
    put(y, left, start, '+', ascii);
    for (1..WIDTH - 1) |i| {
        const x = left + @as(u16, @intCast(i));
        if (i >= 2 and i - 2 < label.len) term.putAscii(y, x, label[i - 2]) else put(y, x, "─", '-', ascii);
    }
    put(y, left + WIDTH - 1, end, '+', ascii);
}

fn put(y: u16, x: u16, utf8: []const u8, ascii: u8, ascii_borders: bool) void {
    if (ascii_borders) return term.putAscii(y, x, ascii);
    var entry = types.CharEntry{
        .codepoint = std.unicode.utf8Decode(utf8) catch return,
        .utf8 = @splat(0),
        .utf8_len = @intCast(utf8.len),
    };
    @memcpy(entry.utf8[0..utf8.len], utf8);
    term.putEntry(y, x, &entry);
}
