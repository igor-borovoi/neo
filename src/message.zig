//! Hidden message layer: big letters that exist only as a mask over the
//! screen. `Cloud.getAttr` brightens the rain where it passes through a letter
//! and dims it elsewhere. Letter cells also keep their character after the
//! stream has moved on, so the rain gradually develops the text.
const std = @import("std");
const template_mod = @import("template.zig");

const GLYPH_W = 5;
const GLYPH_H = 7;
/// Glyph plus one pixel of spacing
const ADVANCE_X = GLYPH_W + 1;
const ADVANCE_Y = GLYPH_H + 1;
const MAX_SCALE = 8;

const START_DELAY_MS = 4_000; // let the rain fill the screen first
const FADE_MS = 2_000;
const HOLD_MS = 20_000;
const GAP_MS = 15_000;
/// How long a visible message takes to turn into its replacement
const CHANGE_MS = 2_000;
/// Longest step the clock takes in one frame, so a pause doesn't skip ahead
const MAX_STEP_MS = 250;

pub const CellState = enum { normal, letter, backdrop };

pub const MessageLayer = struct {
    /// As typed, including placeholders
    template: std.ArrayList(u8) = .empty,
    /// What is on screen: placeholders filled in, reduced to the font's characters
    text: std.ArrayList(u8) = .empty,
    /// The text contains placeholders, so it changes and stays up once shown
    dynamic: bool = false,
    local_seconds: i64 = 0,
    mask: std.ArrayList(bool) = .empty,
    /// The letters being replaced, while `change` is `.swapping`
    old_mask: std.ArrayList(bool) = .empty,
    /// A message replaced while visible is not cut off: `.swapping` moves each
    /// cell from the old letters to the new ones at its own moment, `.removing`
    /// fades the old letters out when the new text is empty.
    change: enum { none, swapping, removing } = .none,
    change_ns: u64 = 0,
    /// Intensity when `.removing` began
    change_from: f32 = 0.0,
    /// Per cell: char pool index + 1 of the last character a stream left there,
    /// 0 if none has passed. Covers the whole screen, not just letters, so that a
    /// ticking clock can light its new digits at once.
    trail: std.ArrayList(u16) = .empty,
    any_trail: bool = false,
    /// Cells showing their trail character right now
    lit: std.ArrayList(bool) = .empty,
    lines: usize = 0,
    cols: usize = 0,
    elapsed_ns: u64 = 0,
    /// 0 = hidden, 1 = fully shown
    intensity: f32 = 0.0,

    pub fn deinit(self: *MessageLayer, allocator: std.mem.Allocator) void {
        self.template.deinit(allocator);
        self.text.deinit(allocator);
        self.mask.deinit(allocator);
        self.old_mask.deinit(allocator);
        self.trail.deinit(allocator);
        self.lit.deinit(allocator);
    }

    /// Set the text as typed, which may contain placeholders (see template.zig).
    /// Takes effect at the next `layout`.
    pub fn setTemplate(self: *MessageLayer, allocator: std.mem.Allocator, template: []const u8) !void {
        self.template.clearRetainingCapacity();
        try self.template.appendSlice(allocator, template);
    }

    /// Start the message over for a screen size.
    pub fn layout(self: *MessageLayer, allocator: std.mem.Allocator, lines: usize, cols: usize, local_seconds: i64) !void {
        self.elapsed_ns = 0;
        self.intensity = 0.0;
        self.change = .none;
        self.lines = lines;
        self.cols = cols;
        self.local_seconds = local_seconds;
        try self.render(allocator);

        try self.mask.resize(allocator, lines * cols);
        try self.trail.resize(allocator, lines * cols);
        try self.lit.resize(allocator, lines * cols);
        self.clearTrail();
        self.paintText();
    }

    /// Switch to the current template while it is raining, on the same screen
    /// size. A hidden message starts to appear right away. A visible one is
    /// replaced gradually, at the brightness it has now, and the characters the
    /// rain has left on screen stay available to the new letters.
    pub fn replace(self: *MessageLayer, allocator: std.mem.Allocator, local_seconds: i64) !void {
        const visible = self.intensity > 0.0 and self.mask.items.len > 0;
        // A change still under way becomes the starting point of this one
        if (self.change == .swapping) {
            for (self.mask.items, 0..) |*cell, i| cell.* = self.maskAt(i);
        }
        self.change = .none;
        self.change_ns = 0;
        self.local_seconds = local_seconds;
        try self.render(allocator);

        if (!visible) {
            self.intensity = 0.0;
            self.clearTrail();
            self.paintText();
            self.startNow();
            return;
        }
        if (self.text.items.len == 0) {
            // Keep the old letters and let `advance` fade them out
            self.change = .removing;
            self.change_from = self.intensity;
            return;
        }
        try self.old_mask.resize(allocator, self.mask.items.len);
        @memcpy(self.old_mask.items, self.mask.items);
        self.paintText();
        self.change = .swapping;
        // Continue fading in from the current brightness, then hold
        const faded_in_ms: u64 = @intFromFloat(self.intensity * FADE_MS);
        self.elapsed_ns = (START_DELAY_MS + faded_in_ms) * std.time.ns_per_ms;
    }

    /// Update placeholders. Only a changed text repaints the mask.
    pub fn tick(self: *MessageLayer, allocator: std.mem.Allocator, local_seconds: i64) !void {
        if (!self.dynamic or local_seconds == self.local_seconds) return;
        self.local_seconds = local_seconds;
        try self.render(allocator);
        self.paintText();
    }

    /// The font covers ASCII, lowercase is shown as uppercase and anything else
    /// becomes '?'.
    fn render(self: *MessageLayer, allocator: std.mem.Allocator) !void {
        self.text.clearRetainingCapacity();
        self.dynamic = try template_mod.expand(allocator, &self.text, self.template.items, self.local_seconds);
        var len: usize = 0;
        for (self.text.items) |byte| {
            if (byte & 0xC0 == 0x80) continue; // UTF-8 continuation byte
            const upper = std.ascii.toUpper(byte);
            self.text.items[len] = if (std.ascii.isWhitespace(byte)) ' ' else if (upper >= ' ' and upper <= '~') upper else '?';
            len += 1;
        }
        const trimmed = std.mem.trim(u8, self.text.items[0..len], " ");
        std.mem.copyForwards(u8, self.text.items, trimmed);
        self.text.shrinkRetainingCapacity(trimmed.len);
    }

    /// Rebuild the mask, using the largest letters that fit.
    fn paintText(self: *MessageLayer) void {
        @memset(self.mask.items, false);
        if (self.text.items.len == 0) return;

        // Terminal cells are about twice as tall as wide, so prefer 2:1 pixels
        // and fall back to narrower ones before dropping a size.
        var sy: usize = MAX_SCALE;
        while (sy > 0) : (sy -= 1) {
            for ([_]usize{ 2 * sy, (3 * sy + 1) / 2 }) |sx| {
                if (self.fits(self.lines, self.cols, sx, sy)) return self.paint(self.lines, self.cols, sx, sy);
            }
        }
        // Last resort: narrow letters, breaking words and clipping if needed
        self.paint(self.lines, self.cols, 1, 1);
    }

    pub fn clearTrail(self: *MessageLayer) void {
        @memset(self.trail.items, 0);
        @memset(self.lit.items, false);
        self.any_trail = false;
    }

    /// Skip the initial delay, for a message entered while it is already raining.
    pub fn startNow(self: *MessageLayer) void {
        self.elapsed_ns = START_DELAY_MS * std.time.ns_per_ms;
    }

    /// Record that a stream's tail passed a cell. `stays` if it keeps its character.
    pub fn leave(self: *MessageLayer, line: usize, col: usize, char_pool_idx: u16, stays: bool) void {
        if (self.intensity <= 0.0) return;
        const idx = line * self.cols + col;
        self.trail.items[idx] = char_pool_idx + 1;
        self.lit.items[idx] = stays;
        self.any_trail = true;
    }

    pub fn advance(self: *MessageLayer, step_ns: u64) void {
        const step = @min(step_ns, MAX_STEP_MS * std.time.ns_per_ms);
        if (self.change != .none) {
            self.change_ns += step;
            if (self.change_ns >= CHANGE_MS * std.time.ns_per_ms) {
                if (self.change == .removing) {
                    self.intensity = 0.0;
                    @memset(self.mask.items, false);
                }
                self.change = .none;
            } else if (self.change == .removing) {
                self.intensity = self.change_from * (1.0 - self.changeProgress());
            }
        }
        if (self.text.items.len == 0) return;
        self.elapsed_ns += step;
        self.intensity = intensityAt(self.elapsed_ns / std.time.ns_per_ms, self.dynamic);
    }

    /// 0 when a change starts, 1 when it is complete
    fn changeProgress(self: *const MessageLayer) f32 {
        const total: f32 = CHANGE_MS * std.time.ns_per_ms;
        return @min(@as(f32, @floatFromInt(self.change_ns)) / total, 1.0);
    }

    /// Whether a cell belongs to a letter. While swapping, each cell changes
    /// over from the old letters at its own moment.
    fn maskAt(self: *const MessageLayer, idx: usize) bool {
        if (self.change == .swapping and idx < self.old_mask.items.len) {
            const moment: f32 = @floatFromInt(cellNoise(idx) % 1000);
            if (moment >= self.changeProgress() * 1000.0) return self.old_mask.items[idx];
        }
        return self.mask.items[idx];
    }

    /// `noise` is a stable per-cell value: cells join and leave the message at
    /// different moments, which makes it dissolve in and out in any color mode.
    pub fn cellState(self: *const MessageLayer, line: usize, col: usize, noise: u32) CellState {
        if (self.intensity <= 0.0) return .normal;
        if (@as(f32, @floatFromInt(noise % 1000)) >= self.intensity * 1000.0) return .normal;
        const idx = line * self.cols + col;
        if (idx >= self.mask.items.len) return .normal;
        return if (self.maskAt(idx)) .letter else .backdrop;
    }

    fn fits(self: *const MessageLayer, lines: usize, cols: usize, sx: usize, sy: usize) bool {
        const per_row = charsPerRow(cols, sx);
        if (per_row == 0) return false;
        var rows: usize = 0;
        var it = RowIterator{ .text = self.text.items, .width = per_row };
        while (it.next()) |_| rows += 1;
        return !it.broke_word and rows * ADVANCE_Y * sy <= lines + sy;
    }

    fn paint(self: *MessageLayer, lines: usize, cols: usize, sx: usize, sy: usize) void {
        const per_row = @max(charsPerRow(cols, sx), 1);
        var rows: usize = 0;
        var counter = RowIterator{ .text = self.text.items, .width = per_row };
        while (counter.next()) |_| rows += 1;

        var top = (lines -| (rows * ADVANCE_Y - 1) * sy) / 2;
        var it = RowIterator{ .text = self.text.items, .width = per_row };
        while (it.next()) |row| : (top += ADVANCE_Y * sy) {
            const left = (cols -| (row.len * ADVANCE_X - 1) * sx) / 2;
            for (row, 0..) |ch, i| {
                const glyph = glyphFor(ch);
                for (0..GLYPH_W * sx) |dx| {
                    for (0..GLYPH_H * sy) |dy| {
                        if ((glyph[dx / sx] >> @intCast(dy / sy)) & 1 == 0) continue;
                        const line = top + dy;
                        const col = left + i * ADVANCE_X * sx + dx;
                        if (line < lines and col < cols) self.mask.items[line * cols + col] = true;
                    }
                }
            }
        }
    }
};

fn charsPerRow(cols: usize, sx: usize) usize {
    return (cols + sx) / (ADVANCE_X * sx);
}

/// Stable per-cell value that is unrelated to the caller's `noise`, so the
/// order cells change over in does not follow the order they dissolve in.
fn cellNoise(idx: usize) u32 {
    var h: u32 = @truncate(idx);
    h = (h ^ 0x9E3779B9) *% 0x85EBCA6B;
    h ^= h >> 13;
    h *%= 0xC2B2AE35;
    h ^= h >> 16;
    return h;
}

fn intensityAt(elapsed_ms: u64, stay: bool) f32 {
    if (elapsed_ms < START_DELAY_MS) return 0.0;
    if (stay and elapsed_ms >= START_DELAY_MS + FADE_MS) return 1.0;
    const t = (elapsed_ms - START_DELAY_MS) % (FADE_MS + HOLD_MS + FADE_MS + GAP_MS);
    const fade: f32 = FADE_MS;
    if (t < FADE_MS) return @as(f32, @floatFromInt(t)) / fade;
    if (t < FADE_MS + HOLD_MS) return 1.0;
    if (t < FADE_MS + HOLD_MS + FADE_MS) return 1.0 - @as(f32, @floatFromInt(t - FADE_MS - HOLD_MS)) / fade;
    return 0.0;
}

/// Greedy word wrap
const RowIterator = struct {
    text: []const u8,
    width: usize,
    pos: usize = 0,
    broke_word: bool = false,

    fn next(self: *RowIterator) ?[]const u8 {
        while (self.pos < self.text.len and self.text[self.pos] == ' ') self.pos += 1;
        if (self.pos >= self.text.len) return null;
        const start = self.pos;
        var end = @min(start + self.width, self.text.len);
        if (end < self.text.len and self.text[end] != ' ') {
            if (std.mem.lastIndexOfScalar(u8, self.text[start..end], ' ')) |space| {
                end = start + space;
            } else {
                self.broke_word = true;
            }
        }
        self.pos = end;
        return std.mem.trimEnd(u8, self.text[start..end], " ");
    }
};

fn glyphFor(ch: u8) [GLYPH_W]u8 {
    return switch (ch) {
        ' '...'_' => font[ch - ' '],
        '{' => .{ 0x00, 0x08, 0x36, 0x41, 0x00 },
        '|' => .{ 0x00, 0x00, 0x77, 0x00, 0x00 },
        '}' => .{ 0x00, 0x41, 0x36, 0x08, 0x00 },
        '~' => .{ 0x02, 0x01, 0x02, 0x04, 0x02 },
        '`' => .{ 0x00, 0x01, 0x02, 0x04, 0x00 },
        else => font['?' - ' '],
    };
}

/// 5x7 font for ' '..'_'. Each byte is a column, lowest bit at the top.
const font = [_][GLYPH_W]u8{
    .{ 0x00, 0x00, 0x00, 0x00, 0x00 }, // space
    .{ 0x00, 0x00, 0x5F, 0x00, 0x00 }, // !
    .{ 0x00, 0x07, 0x00, 0x07, 0x00 }, // "
    .{ 0x14, 0x7F, 0x14, 0x7F, 0x14 }, // #
    .{ 0x24, 0x2A, 0x7F, 0x2A, 0x12 }, // $
    .{ 0x23, 0x13, 0x08, 0x64, 0x62 }, // %
    .{ 0x36, 0x49, 0x56, 0x20, 0x50 }, // &
    .{ 0x00, 0x08, 0x07, 0x03, 0x00 }, // '
    .{ 0x00, 0x1C, 0x22, 0x41, 0x00 }, // (
    .{ 0x00, 0x41, 0x22, 0x1C, 0x00 }, // )
    .{ 0x2A, 0x1C, 0x7F, 0x1C, 0x2A }, // *
    .{ 0x08, 0x08, 0x3E, 0x08, 0x08 }, // +
    .{ 0x00, 0x50, 0x30, 0x00, 0x00 }, // ,
    .{ 0x08, 0x08, 0x08, 0x08, 0x08 }, // -
    .{ 0x00, 0x60, 0x60, 0x00, 0x00 }, // .
    .{ 0x20, 0x10, 0x08, 0x04, 0x02 }, // /
    .{ 0x3E, 0x51, 0x49, 0x45, 0x3E }, // 0
    .{ 0x00, 0x42, 0x7F, 0x40, 0x00 }, // 1
    .{ 0x42, 0x61, 0x51, 0x49, 0x46 }, // 2
    .{ 0x21, 0x41, 0x45, 0x4B, 0x31 }, // 3
    .{ 0x18, 0x14, 0x12, 0x7F, 0x10 }, // 4
    .{ 0x27, 0x45, 0x45, 0x45, 0x39 }, // 5
    .{ 0x3C, 0x4A, 0x49, 0x49, 0x30 }, // 6
    .{ 0x01, 0x71, 0x09, 0x05, 0x03 }, // 7
    .{ 0x36, 0x49, 0x49, 0x49, 0x36 }, // 8
    .{ 0x06, 0x49, 0x49, 0x29, 0x1E }, // 9
    .{ 0x00, 0x36, 0x36, 0x00, 0x00 }, // :
    .{ 0x00, 0x56, 0x36, 0x00, 0x00 }, // ;
    .{ 0x08, 0x14, 0x22, 0x41, 0x00 }, // <
    .{ 0x14, 0x14, 0x14, 0x14, 0x14 }, // =
    .{ 0x00, 0x41, 0x22, 0x14, 0x08 }, // >
    .{ 0x02, 0x01, 0x51, 0x09, 0x06 }, // ?
    .{ 0x32, 0x49, 0x79, 0x41, 0x3E }, // @
    .{ 0x7E, 0x11, 0x11, 0x11, 0x7E }, // A
    .{ 0x7F, 0x49, 0x49, 0x49, 0x36 }, // B
    .{ 0x3E, 0x41, 0x41, 0x41, 0x22 }, // C
    .{ 0x7F, 0x41, 0x41, 0x22, 0x1C }, // D
    .{ 0x7F, 0x49, 0x49, 0x49, 0x41 }, // E
    .{ 0x7F, 0x09, 0x09, 0x09, 0x01 }, // F
    .{ 0x3E, 0x41, 0x49, 0x49, 0x7A }, // G
    .{ 0x7F, 0x08, 0x08, 0x08, 0x7F }, // H
    .{ 0x00, 0x41, 0x7F, 0x41, 0x00 }, // I
    .{ 0x20, 0x40, 0x41, 0x3F, 0x01 }, // J
    .{ 0x7F, 0x08, 0x14, 0x22, 0x41 }, // K
    .{ 0x7F, 0x40, 0x40, 0x40, 0x40 }, // L
    .{ 0x7F, 0x02, 0x0C, 0x02, 0x7F }, // M
    .{ 0x7F, 0x04, 0x08, 0x10, 0x7F }, // N
    .{ 0x3E, 0x41, 0x41, 0x41, 0x3E }, // O
    .{ 0x7F, 0x09, 0x09, 0x09, 0x06 }, // P
    .{ 0x3E, 0x41, 0x51, 0x21, 0x5E }, // Q
    .{ 0x7F, 0x09, 0x19, 0x29, 0x46 }, // R
    .{ 0x46, 0x49, 0x49, 0x49, 0x31 }, // S
    .{ 0x01, 0x01, 0x7F, 0x01, 0x01 }, // T
    .{ 0x3F, 0x40, 0x40, 0x40, 0x3F }, // U
    .{ 0x1F, 0x20, 0x40, 0x20, 0x1F }, // V
    .{ 0x3F, 0x40, 0x38, 0x40, 0x3F }, // W
    .{ 0x63, 0x14, 0x08, 0x14, 0x63 }, // X
    .{ 0x07, 0x08, 0x70, 0x08, 0x07 }, // Y
    .{ 0x61, 0x51, 0x49, 0x45, 0x43 }, // Z
    .{ 0x00, 0x7F, 0x41, 0x41, 0x00 }, // [
    .{ 0x02, 0x04, 0x08, 0x10, 0x20 }, // backslash
    .{ 0x00, 0x41, 0x41, 0x7F, 0x00 }, // ]
    .{ 0x04, 0x02, 0x01, 0x02, 0x04 }, // ^
    .{ 0x40, 0x40, 0x40, 0x40, 0x40 }, // _
};
