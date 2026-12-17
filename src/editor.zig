//! Centered text box for editing the hidden message while the rain runs.
//! Native hosts only; the browser page uses an HTML input instead.
const std = @import("std");
const types = @import("types.zig");
const term = @import("term.zig");

const BOX_WIDTH: u16 = 60;
const TITLE = " Message ";
const HELP = " Enter: show  Esc: cancel ";

pub const Result = enum { editing, submitted, cancelled };

pub const Editor = struct {
    active: bool = false,
    ascii_borders: bool = false,
    buf: [256]u8 = undefined,
    len: usize = 0,
    cursor: usize = 0,

    pub fn open(self: *Editor, initial: []const u8) void {
        self.len = 0;
        for (initial) |byte| {
            if (byte & 0xC0 == 0x80) continue; // UTF-8 continuation byte
            if (self.len == self.buf.len) break;
            self.buf[self.len] = if (byte >= ' ' and byte <= '~') byte else '?';
            self.len += 1;
        }
        self.cursor = self.len;
        self.active = true;
    }

    pub fn text(self: *const Editor) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn handleKey(self: *Editor, key: types.Key) Result {
        switch (key) {
            .left => self.cursor -|= 1,
            .right => self.cursor = @min(self.cursor + 1, self.len),
            .up => self.cursor = 0,
            .down => self.cursor = self.len,
            .char => |ch| switch (ch) {
                '\r', '\n' => {
                    self.active = false;
                    return .submitted;
                },
                27 => {
                    self.active = false;
                    return .cancelled;
                },
                8, 127 => if (self.cursor > 0) {
                    std.mem.copyForwards(u8, self.buf[self.cursor - 1 ..], self.buf[self.cursor..self.len]);
                    self.cursor -= 1;
                    self.len -= 1;
                },
                21 => { // Ctrl+U
                    self.len = 0;
                    self.cursor = 0;
                },
                ' '...'~' => if (self.len < self.buf.len) {
                    std.mem.copyBackwards(u8, self.buf[self.cursor + 1 ..], self.buf[self.cursor..self.len]);
                    self.buf[self.cursor] = ch;
                    self.cursor += 1;
                    self.len += 1;
                },
                else => {},
            },
            .none, .resize => {},
        }
        return .editing;
    }

    pub fn draw(self: *const Editor) void {
        const width = @min(BOX_WIDTH, term.cols());
        if (width < 8 or term.lines() < 3) return;
        const left = (term.cols() - width) / 2;
        const top = (term.lines() - 3) / 2;

        term.attrReset();
        term.attrBoldOn();
        self.drawBorder(top, left, width, "┌", "┐", TITLE);
        self.drawBorder(top + 2, left, width, "└", "┘", HELP);
        self.put(top + 1, left, "│", '|');
        self.put(top + 1, left + width - 1, "│", '|');

        // Scroll so the cursor stays visible, one space of padding each side
        const field: usize = width - 4;
        const first = (self.cursor + 1) -| field;
        term.putAscii(top + 1, left + 1, ' ');
        term.putAscii(top + 1, left + width - 2, ' ');
        for (0..field) |i| {
            const idx = first + i;
            const ch = if (idx < self.len) self.buf[idx] else ' ';
            term.putAscii(top + 1, left + 2 + @as(u16, @intCast(i)), ch);
        }
        const under = [_]u8{if (self.cursor < self.len) self.buf[self.cursor] else ' '};
        term.printOverlay(top + 1, left + 2 + @as(u16, @intCast(self.cursor - first)), &under);
        term.attrReset();
    }

    fn drawBorder(self: *const Editor, y: u16, left: u16, width: u16, start: []const u8, end: []const u8, label: []const u8) void {
        self.put(y, left, start, '+');
        for (1..width - 1) |i| {
            const x = left + @as(u16, @intCast(i));
            // Label after one border cell, dropped if it doesn't fit
            if (label.len + 3 <= width and i >= 2 and i - 2 < label.len) {
                term.putAscii(y, x, label[i - 2]);
            } else {
                self.put(y, x, "─", '-');
            }
        }
        self.put(y, left + width - 1, end, '+');
    }

    fn put(self: *const Editor, y: u16, x: u16, utf8: []const u8, ascii: u8) void {
        if (self.ascii_borders) return term.putAscii(y, x, ascii);
        var entry = types.CharEntry{
            .codepoint = std.unicode.utf8Decode(utf8) catch return,
            .utf8 = @splat(0),
            .utf8_len = @intCast(utf8.len),
        };
        @memcpy(entry.utf8[0..utf8.len], utf8);
        term.putEntry(y, x, &entry);
    }
};
