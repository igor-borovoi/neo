//! Windows console backend: VT escape sequences over the Win32 console API.
//! No ncurses dependency; requires Windows 10+ virtual terminal support.
const std = @import("std");
const types = @import("types.zig");
const palette = @import("palette.zig");

const HANDLE = ?*anyopaque;
const DWORD = u32;
const WORD = u16;
const BOOL = i32;
const UINT = u32;

const STD_INPUT_HANDLE: DWORD = 0xFFFF_FFF6;
const STD_OUTPUT_HANDLE: DWORD = 0xFFFF_FFF5;
const CP_UTF8: UINT = 65001;

const ENABLE_PROCESSED_OUTPUT: DWORD = 0x0001;
const ENABLE_VIRTUAL_TERMINAL_PROCESSING: DWORD = 0x0004;
const ENABLE_WINDOW_INPUT: DWORD = 0x0008;
const ENABLE_EXTENDED_FLAGS: DWORD = 0x0080;

const KEY_EVENT: WORD = 0x0001;
const WINDOW_BUFFER_SIZE_EVENT: WORD = 0x0004;

const VK_LEFT: WORD = 0x25;
const VK_UP: WORD = 0x26;
const VK_RIGHT: WORD = 0x27;
const VK_DOWN: WORD = 0x28;

const COORD = extern struct { X: i16, Y: i16 };
const SMALL_RECT = extern struct { Left: i16, Top: i16, Right: i16, Bottom: i16 };

const CONSOLE_SCREEN_BUFFER_INFO = extern struct {
    dwSize: COORD,
    dwCursorPosition: COORD,
    wAttributes: WORD,
    srWindow: SMALL_RECT,
    dwMaximumWindowSize: COORD,
};

const KEY_EVENT_RECORD = extern struct {
    bKeyDown: BOOL,
    wRepeatCount: WORD,
    wVirtualKeyCode: WORD,
    wVirtualScanCode: WORD,
    uChar: extern union { UnicodeChar: u16, AsciiChar: u8 },
    dwControlKeyState: DWORD,
};

const INPUT_RECORD = extern struct {
    EventType: WORD,
    Event: extern union {
        KeyEvent: KEY_EVENT_RECORD,
        WindowBufferSizeEvent: COORD,
    },
};

extern "kernel32" fn GetStdHandle(nStdHandle: DWORD) callconv(.winapi) HANDLE;
extern "kernel32" fn GetConsoleMode(hConsoleHandle: HANDLE, lpMode: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetConsoleMode(hConsoleHandle: HANDLE, dwMode: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn GetConsoleOutputCP() callconv(.winapi) UINT;
extern "kernel32" fn SetConsoleOutputCP(wCodePageID: UINT) callconv(.winapi) BOOL;
extern "kernel32" fn GetConsoleScreenBufferInfo(hConsoleOutput: HANDLE, lpInfo: *CONSOLE_SCREEN_BUFFER_INFO) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(hFile: HANDLE, lpBuffer: [*]const u8, nBytes: DWORD, lpWritten: ?*DWORD, lpOverlapped: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn ReadConsoleInputW(hConsoleInput: HANDLE, lpBuffer: [*]INPUT_RECORD, nLength: DWORD, lpRead: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn GetNumberOfConsoleInputEvents(hConsoleInput: HANDLE, lpcNumberOfEvents: *DWORD) callconv(.winapi) BOOL;

const gpa = std.heap.page_allocator;
const default_fg: u32 = 0xCCCCCC;
const csi = "\x1b[";

var h_in: HANDLE = null;
var h_out: HANDLE = null;
var saved_in_mode: DWORD = 0;
var saved_out_mode: DWORD = 0;
var saved_cp: UINT = 0;
var term_active = false;

/// How a cell is drawn. All zeroes is the terminal default (SGR 0).
const Attr = packed struct(u32) {
    color: u24 = 0, // RGB for .rgb, the SGR code for .theme
    kind: enum(u2) { default, rgb, theme } = .default,
    bold: bool = false,
    reverse: bool = false,
    _pad: u4 = 0,
};

const Cell = struct {
    cp: u21 = ' ',
    attr: Attr = .{},

    fn eql(a: Cell, b: Cell) bool {
        return a.cp == b.cp and @as(u32, @bitCast(a.attr)) == @as(u32, @bitCast(b.attr));
    }
};

// Drawing goes to `back`; refresh() sends only the cells that differ from
// `front` (what the terminal shows). The terminal repaints on its own clock,
// in the middle of a frame's output too, so a cell that the rain draws and an
// overlay then covers must never reach it: it would flicker through.
var grid_lines: u16 = 24;
var grid_cols: u16 = 80;
var back: []Cell = &.{};
var front: []Cell = &.{};
var full_repaint = false; // the screen content is unknown: clear it, redraw all

var cur_attr: Attr = .{}; // applied to the cells drawn next
var sent_attr: ?Attr = null; // SGR state of the terminal, null if unknown

var buf: std.ArrayList(u8) = .empty;

var color_overrides: [256]?u32 = @splat(null);
var pair_rgb: [256]u32 = @splat(default_fg);
var pair_theme_sgr: [256]?u8 = @splat(null); // set for pairs using the theme's colors
var background_pair: i16 = -1; // colors text drawn without a pair, as curses' bkgdset does

fn out(s: []const u8) void {
    buf.appendSlice(gpa, s) catch {};
}

fn outFmt(comptime fmt: []const u8, args: anytype) void {
    var tmp: [64]u8 = undefined;
    const s = std.fmt.bufPrint(&tmp, fmt, args) catch return;
    out(s);
}

fn moveTo(y: u16, x: u16) void {
    outFmt(csi ++ "{d};{d}H", .{ @as(u32, y) + 1, @as(u32, x) + 1 });
}

fn flushBuf() void {
    if (buf.items.len == 0) return;
    var written: DWORD = 0;
    _ = WriteFile(h_out, buf.items.ptr, @intCast(buf.items.len), &written, null);
    buf.clearRetainingCapacity();
}

fn refreshSize() void {
    var info: CONSOLE_SCREEN_BUFFER_INFO = undefined;
    if (h_out == null or GetConsoleScreenBufferInfo(h_out, &info) == 0) return;
    const new_cols: u16 = @intCast(@max(1, info.srWindow.Right - info.srWindow.Left + 1));
    const new_lines: u16 = @intCast(@max(1, info.srWindow.Bottom - info.srWindow.Top + 1));
    if (new_lines == grid_lines and new_cols == grid_cols and back.len > 0) return;
    grid_lines = new_lines;
    grid_cols = new_cols;
    const size = @as(usize, grid_lines) * @as(usize, grid_cols);
    if (back.len != size) {
        gpa.free(back);
        gpa.free(front);
        back = gpa.alloc(Cell, size) catch @panic("OOM");
        front = gpa.alloc(Cell, size) catch @panic("OOM");
    }
    @memset(back, .{});
    full_repaint = true; // a resize leaves the old content reflowed on screen
}

fn setCell(y: u16, x: u16, cp: u21, attr: Attr) void {
    if (y >= grid_lines or x >= grid_cols) return;
    const i = @as(usize, y) * grid_cols + x;
    if (i >= back.len) return;
    // A blank looks the same in any color, so keep one form of it
    const blank = (cp == ' ' or cp == 0) and !attr.reverse;
    back[i] = if (blank) .{} else .{ .cp = cp, .attr = attr };
}

fn sendAttr(attr: Attr) void {
    if (sent_attr) |sent| {
        if (@as(u32, @bitCast(sent)) == @as(u32, @bitCast(attr))) return;
    }
    sent_attr = attr;
    out(csi ++ "0");
    if (attr.bold) out(";1");
    if (attr.reverse) out(";7");
    switch (attr.kind) {
        .default => {},
        .rgb => outFmt(";38;2;{d};{d};{d}", .{ (attr.color >> 16) & 0xFF, (attr.color >> 8) & 0xFF, attr.color & 0xFF }),
        .theme => outFmt(";{d}", .{attr.color}),
    }
    out("m");
}

pub fn initTerm(usr_color_mode: types.ColorMode) types.ColorMode {
    h_in = GetStdHandle(STD_INPUT_HANDLE);
    h_out = GetStdHandle(STD_OUTPUT_HANDLE);
    if (h_out == null) {
        std.debug.print("Error: no console output handle\n", .{});
        std.process.exit(1);
    }

    _ = GetConsoleMode(h_out, &saved_out_mode);
    if (SetConsoleMode(h_out, ENABLE_PROCESSED_OUTPUT | ENABLE_VIRTUAL_TERMINAL_PROCESSING) == 0) {
        std.debug.print("Error: this console does not support VT sequences (Windows 10+ required)\n", .{});
        std.process.exit(1);
    }
    saved_cp = GetConsoleOutputCP();
    _ = SetConsoleOutputCP(CP_UTF8);

    if (h_in != null) {
        _ = GetConsoleMode(h_in, &saved_in_mode);
        _ = SetConsoleMode(h_in, ENABLE_WINDOW_INPUT | ENABLE_EXTENDED_FLAGS);
    }

    refreshSize();
    term_active = true;
    // Alternate screen buffer, hidden cursor, cleared screen
    out(csi ++ "?1049h" ++ csi ++ "?25l" ++ csi ++ "2J" ++ csi ++ "H");
    flushBuf();

    return if (usr_color_mode == .INVALID) .TRUECOLOR else usr_color_mode;
}

pub fn endTerm() void {
    if (!term_active) return;
    term_active = false;
    out(csi ++ "0m" ++ csi ++ "?25h" ++ csi ++ "?1049l");
    flushBuf();
    _ = SetConsoleOutputCP(saved_cp);
    if (h_out != null) _ = SetConsoleMode(h_out, saved_out_mode);
    if (h_in != null) _ = SetConsoleMode(h_in, saved_in_mode);
}

pub fn wantsAscii() bool {
    return false;
}

pub fn getKey() types.Key {
    const hin = h_in orelse return .none;
    while (true) {
        var avail: DWORD = 0;
        if (GetNumberOfConsoleInputEvents(hin, &avail) == 0 or avail == 0) return .none;
        var rec: INPUT_RECORD = undefined;
        var nread: DWORD = 0;
        if (ReadConsoleInputW(hin, @ptrCast(&rec), 1, &nread) == 0 or nread == 0) return .none;
        switch (rec.EventType) {
            KEY_EVENT => {
                const ke = rec.Event.KeyEvent;
                if (ke.bKeyDown == 0) continue;
                switch (ke.wVirtualKeyCode) {
                    VK_UP => return .up,
                    VK_DOWN => return .down,
                    VK_LEFT => return .left,
                    VK_RIGHT => return .right,
                    else => {
                        const ch = ke.uChar.UnicodeChar;
                        if (ch != 0 and ch < 0x80) return .{ .char = @intCast(ch) };
                    },
                }
            },
            WINDOW_BUFFER_SIZE_EVENT => return .resize,
            else => {},
        }
    }
}

pub fn refresh() void {
    // Synchronized output: terminals that know it show the frame all at once
    out(csi ++ "?2026h");
    if (full_repaint) {
        full_repaint = false;
        sendAttr(.{});
        out(csi ++ "2J");
        @memset(front, .{});
    }
    // Where the terminal's cursor is, if the next cell can go there unmoved
    var cursor: ?usize = null;
    for (back, front, 0..) |cell, *shown, i| {
        if (cell.eql(shown.*)) continue;
        shown.* = cell;
        const x = i % grid_cols;
        if (cursor != i) moveTo(@intCast(i / grid_cols), @intCast(x));
        sendAttr(cell.attr);
        var utf8: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(cell.cp, &utf8) catch 0;
        out(utf8[0..len]);
        // Only ASCII is sure to be one column wide, and the last column leaves
        // the cursor in place
        cursor = if (len == 1 and x + 1 < grid_cols) i + 1 else null;
    }
    out(csi ++ "?2026l");
    flushBuf();
}

pub fn lines() u16 {
    refreshSize();
    return grid_lines;
}

pub fn cols() u16 {
    refreshSize();
    return grid_cols;
}

pub fn clearScreen() void {
    // No full repaint: refresh() sends just the cells that end up different
    @memset(back, .{});
}

pub fn printOverlay(y: u16, x: u16, text: []const u8) void {
    var attr = pairAttr(background_pair, true);
    attr.reverse = true;
    var col: usize = x;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |cp| : (col += 1) {
        if (col >= grid_cols) break;
        setCell(y, @intCast(col), cp, attr);
    }
    attrReset();
}

/// The terminal default for a negative pair.
fn pairAttr(pair: i16, bold: bool) Attr {
    if (pair < 0) return .{ .bold = bold };
    if (pair_theme_sgr[@intCast(pair)]) |sgr| return .{ .kind = .theme, .color = sgr, .bold = bold };
    return .{ .kind = .rgb, .color = @intCast(pair_rgb[@intCast(pair)] & 0xFFFFFF), .bold = bold };
}

pub fn attrSet(bold: bool, pair: i16) void {
    if (pair < 0) {
        cur_attr = .{ .kind = .rgb, .color = default_fg, .bold = bold };
        return;
    }
    cur_attr = pairAttr(pair, bold);
}

pub fn attrBoldOn() void {
    cur_attr.bold = true;
}

pub fn attrReset() void {
    cur_attr = pairAttr(background_pair, false);
}

pub fn putEntry(y: u16, x: u16, entry: *const types.CharEntry) void {
    setCell(y, x, entry.codepoint, cur_attr);
}

pub fn putAscii(y: u16, x: u16, ch: u8) void {
    setCell(y, x, ch, cur_attr);
}

pub fn isCellEmpty(y: u16, x: u16) bool {
    if (y >= grid_lines or x >= grid_cols) return true;
    const i = @as(usize, y) * grid_cols + x;
    if (i >= back.len) return true;
    const cp = back[i].cp;
    return cp == 0 or cp == ' ';
}

pub fn useDefaultColors() void {}

pub fn initPair(pair: i16, fg: i16, bg: i16) void {
    _ = bg;
    if (pair < 0) return;
    pair_theme_sgr[@intCast(pair)] = null;
    pair_rgb[@intCast(pair)] = if (fg >= 0 and fg < 256)
        color_overrides[@intCast(fg)] orelse palette.xterm[@intCast(fg)]
    else
        default_fg;
}

/// Pair using one of the terminal theme's 16 ANSI colors, or its text color for
/// -1, on the theme's background.
pub fn initThemePair(pair: i16, ansi: i16) void {
    if (pair < 0) return;
    pair_theme_sgr[@intCast(pair)] = switch (ansi) {
        0...7 => @intCast(30 + ansi),
        8...15 => @intCast(90 + ansi - 8),
        else => 39,
    };
}

pub fn initColor(idx: i16, r: i16, g: i16, b: i16) void {
    if (idx < 0 or idx >= 256) return;
    const scale = palette.scaleComponent;
    color_overrides[@intCast(idx)] = (scale(r) << 16) | (scale(g) << 8) | scale(b);
}

pub fn setBackgroundPair(pair: i16) void {
    background_pair = pair;
}
