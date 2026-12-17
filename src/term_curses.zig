const std = @import("std");
const c = @cImport({
    @cDefine("_XOPEN_SOURCE_EXTENDED", "1");
    @cInclude("ncurses.h");
    @cInclude("locale.h");
});

const builtin = @import("builtin");
const types = @import("types.zig");

var locale_str: ?[]const u8 = null;

pub fn initTerm(usr_color_mode: types.ColorMode) types.ColorMode {
    if (c.setlocale(c.LC_ALL, "")) |loc| locale_str = std.mem.span(loc);

    _ = c.initscr();
    disableRepeatChar();
    // After Esc, ncurses waits to see whether an arrow or function key
    // sequence follows. Its default of one second froze the screen when
    // closing the message box with Esc; 25 ms is plenty for a local terminal.
    _ = c.set_escdelay(25);
    if (c.has_colors()) {
        _ = c.start_color();
    }
    _ = c.cbreak();
    _ = c.curs_set(0);
    _ = c.noecho();
    _ = c.nodelay(c.stdscr, true);
    _ = c.keypad(c.stdscr, true);
    _ = c.clear();
    _ = c.refresh();

    if (!c.has_colors()) return .MONO;
    if (usr_color_mode != .INVALID) return usr_color_mode;
    if (c.COLORS >= 256) {
        return if (c.can_change_color()) .TRUECOLOR else .COLOR256;
    }
    return .COLOR16;
}

/// Apple's system ncurses (6.0 from 2015) mishandles the terminfo `rep`
/// capability for non-ASCII characters: a run of identical ones, like the
/// message box border, is dropped from the output. Terminals whose terminfo
/// has `rep` (kitty, for one) then show a broken box. Clearing the capability
/// makes ncurses write every cell out. Newer ncurses hides this struct and
/// the problem has only been seen with Apple's copy, so this is limited to
/// macOS.
fn disableRepeatChar() void {
    // Comptime branch: term.h is only imported when building for macOS
    if (builtin.os.tag == .macos) {
        const t = @cImport({
            @cInclude("term.h");
        });
        const repeat_char_index = 121; // `repeat_char` in term.h
        const term = t.cur_term orelse return;
        if (term.*.type.num_Strings > repeat_char_index) {
            term.*.type.Strings[repeat_char_index] = null;
        }
    }
}

pub fn endTerm() void {
    _ = c.endwin();
}

pub fn wantsAscii() bool {
    const loc = locale_str orelse return false;
    return std.mem.indexOf(u8, loc, "UTF") == null;
}

pub fn getKey() types.Key {
    const ch = c.getch();
    return switch (ch) {
        -1 => .none,
        c.KEY_UP => .up,
        c.KEY_DOWN => .down,
        c.KEY_LEFT => .left,
        c.KEY_RIGHT => .right,
        c.KEY_RESIZE => .resize,
        c.KEY_ENTER => .{ .char = '\n' },
        c.KEY_BACKSPACE => .{ .char = 127 },
        else => if (ch >= 0 and ch < 256) .{ .char = @intCast(ch) } else .none,
    };
}

pub fn refresh() void {
    _ = c.refresh();
}

pub fn clearLine(y: u16) void {
    _ = c.move(@intCast(y), 0);
    _ = c.clrtoeol();
}

pub fn printOverlay(y: u16, x: u16, text: []const u8) void {
    _ = c.attr_set(c.A_BOLD | c.A_REVERSE, 0, null);
    _ = c.mvaddnstr(@intCast(y), @intCast(x), text.ptr, @intCast(text.len));
}

pub fn lines() u16 {
    return @intCast(c.LINES);
}

pub fn cols() u16 {
    return @intCast(c.COLS);
}

/// `erase` rather than `clear`: `clear` also makes the next refresh wipe the
/// real terminal and repaint every cell, which shows as a blank flash followed
/// by all the rain popping back at once. With `erase` ncurses only sends the
/// cells that differ after the redraw.
pub fn clearScreen() void {
    _ = c.erase();
}

pub fn attrSet(bold: bool, pair: i16) void {
    _ = c.attr_set(if (bold) c.A_BOLD else 0, pair, null);
}

pub fn attrBoldOn() void {
    _ = c.attron(c.A_BOLD);
}

pub fn attrReset() void {
    _ = c.attr_set(0, 0, null);
}

pub fn putEntry(y: u16, x: u16, entry: *const types.CharEntry) void {
    _ = c.mvaddstr(@intCast(y), @intCast(x), &entry.utf8);
}

pub fn putAscii(y: u16, x: u16, ch: u8) void {
    _ = c.mvaddch(@intCast(y), @intCast(x), ch);
}

pub fn isCellEmpty(y: u16, x: u16) bool {
    const ch = c.mvinch(@intCast(y), @intCast(x));
    return ch == c.ERR or ch == 0 or ch == ' ';
}

pub fn useDefaultColors() void {
    _ = c.use_default_colors();
}

pub fn initPair(pair: i16, fg: i16, bg: i16) void {
    _ = c.init_pair(pair, fg, bg);
}

/// Pair using one of the terminal theme's 16 ANSI colors, or its text color for
/// -1, on the theme's background.
pub fn initThemePair(pair: i16, ansi: i16) void {
    _ = c.init_pair(pair, ansi, -1);
}

pub fn initColor(idx: i16, r: i16, g: i16, b: i16) void {
    _ = c.init_color(idx, r, g, b);
}

pub fn setBackgroundPair(pair: i16) void {
    _ = c.bkgdset(@intCast(c.COLOR_PAIR(pair)));
}
