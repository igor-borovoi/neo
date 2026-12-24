//! Settings file: where it lives, its starting content, and its parser. For now
//! it only defines the "custom" color.
const std = @import("std");
const builtin = @import("builtin");

pub const MAX_COLORS = 16;

pub const CustomTheme = struct {
    /// The rain as 0xRRGGBB, from the dim tail to the bright head
    colors: [MAX_COLORS]u24 = default_colors ++ @as([MAX_COLORS - default_colors.len]u24, @splat(0)),
    len: u8 = default_colors.len,
    /// The letters of a message; null shades them like the rain
    message: ?u24 = 0xffd166,
};

const default_colors = [_]u24{ 0x0b3d2e, 0x0f5f45, 0x128a5f, 0x16b078, 0x19d38f, 0x4be9ae, 0x7dffcf, 0xffffff };

pub const FILE_NAME = "config.toml";

pub const TEMPLATE =
    \\# neo-zig settings. Delete this file to get the defaults back.
    \\
    \\# The "custom" color: neo-zig --color=custom, or press c until it comes up.
    \\# Colors are hex, "#rrggbb".
    \\[custom]
    \\# The rain, from the dim tail to the bright head (2 to 16 colors)
    \\colors = ["#0b3d2e", "#0f5f45", "#128a5f", "#16b078", "#19d38f", "#4be9ae", "#7dffcf", "#ffffff"]
    \\# The letters of a message, or "gradient" to shade them like the rain
    \\message = "#ffd166"
    \\
;

/// `#rrggbb` as 0xRRGGBB
fn parseColor(text: []const u8) ?u24 {
    if (text.len != 7 or text[0] != '#') return null;
    for (text[1..]) |ch| if (!std.ascii.isHex(ch)) return null; // parseInt would take "_"
    return std.fmt.parseInt(u24, text[1..], 16) catch null;
}

pub const Parsed = struct {
    theme: CustomTheme = .{},
    /// First line that was not understood and so was skipped, 0 for none
    bad_line: u32 = 0,
};

/// Reads the part of TOML the settings need: tables, and keys whose value is a
/// string or an array of strings (which may span lines).
pub fn parse(text: []const u8) Parsed {
    var result: Parsed = .{};
    var scanner: Scanner = .{ .text = text };
    var in_custom = false;
    while (true) {
        scanner.skipSpace(true);
        if (scanner.peek() == null) break;
        const line = scanner.line;
        if (!parseStatement(&scanner, &result.theme, &in_custom)) {
            if (result.bad_line == 0) result.bad_line = line;
            scanner.skipLine();
        }
    }
    return result;
}

const Scanner = struct {
    text: []const u8,
    pos: usize = 0,
    line: u32 = 1,

    fn peek(self: *const Scanner) ?u8 {
        return if (self.pos < self.text.len) self.text[self.pos] else null;
    }

    /// Skip blanks and comments, and line ends too if `newlines` is set.
    fn skipSpace(self: *Scanner, newlines: bool) void {
        while (self.peek()) |ch| {
            switch (ch) {
                ' ', '\t', '\r' => self.pos += 1,
                '#' => while (self.peek()) |c| {
                    if (c == '\n') break;
                    self.pos += 1;
                },
                '\n' => {
                    if (!newlines) return;
                    self.pos += 1;
                    self.line += 1;
                },
                else => return,
            }
        }
    }

    fn skipLine(self: *Scanner) void {
        while (self.peek()) |ch| {
            self.pos += 1;
            if (ch == '\n') {
                self.line += 1;
                return;
            }
        }
    }

    /// Nothing but blanks and a comment up to the end of the line.
    fn atLineEnd(self: *Scanner) bool {
        self.skipSpace(false);
        return self.peek() == null or self.peek() == '\n';
    }

    /// A quoted string on one line. Escapes are not needed for colors.
    fn string(self: *Scanner) ?[]const u8 {
        const quote = self.peek() orelse return null;
        if (quote != '"' and quote != '\'') return null;
        const start = self.pos + 1;
        const len = std.mem.indexOfAny(u8, self.text[start..], &[_]u8{ quote, '\n' }) orelse return null;
        if (self.text[start + len] != quote) return null;
        self.pos = start + len + 1;
        return self.text[start .. start + len];
    }
};

fn parseStatement(scanner: *Scanner, theme: *CustomTheme, in_custom: *bool) bool {
    if (scanner.peek() == '[') {
        const start = scanner.pos + 1;
        const len = std.mem.indexOfAny(u8, scanner.text[start..], "]\n") orelse return false;
        if (scanner.text[start + len] != ']') return false;
        in_custom.* = std.mem.eql(u8, std.mem.trim(u8, scanner.text[start .. start + len], " \t"), "custom");
        scanner.pos = start + len + 1;
        return scanner.atLineEnd();
    }
    if (!in_custom.*) { // a table this version does not know
        scanner.skipLine();
        return true;
    }

    const key_start = scanner.pos;
    while (scanner.peek()) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-') break;
        scanner.pos += 1;
    }
    const key = scanner.text[key_start..scanner.pos];
    scanner.skipSpace(false);
    if (key.len == 0 or scanner.peek() != '=') return false;
    scanner.pos += 1;
    scanner.skipSpace(false);

    var items: [MAX_COLORS][]const u8 = undefined;
    var len: u8 = 0;
    const is_array = scanner.peek() == '[';
    if (is_array) {
        scanner.pos += 1;
        while (true) {
            scanner.skipSpace(true);
            if (scanner.peek() == ']') break;
            if (len == MAX_COLORS) return false;
            items[len] = scanner.string() orelse return false;
            len += 1;
            scanner.skipSpace(true);
            if (scanner.peek() == ',') scanner.pos += 1 else if (scanner.peek() != ']') return false;
        }
        scanner.pos += 1;
    } else {
        items[0] = scanner.string() orelse return false;
        len = 1;
    }
    if (!scanner.atLineEnd()) return false;

    if (std.mem.eql(u8, key, "message") and !is_array) {
        theme.message = if (std.mem.eql(u8, items[0], "gradient")) null else parseColor(items[0]) orelse return false;
        return true;
    }
    if (std.mem.eql(u8, key, "colors") and is_array and len >= 2) {
        var colors: [MAX_COLORS]u24 = undefined;
        for (items[0..len], colors[0..len]) |item, *color| color.* = parseColor(item) orelse return false;
        @memcpy(theme.colors[0..len], colors[0..len]);
        theme.len = len;
        return true;
    }
    return false;
}

/// The folder the settings file goes in: `%APPDATA%\neo-zig` on Windows,
/// `$XDG_CONFIG_HOME/neo-zig` or `~/.config/neo-zig` elsewhere.
pub fn dirPath(buf: []u8, env: *const std.process.Environ.Map) ?[]const u8 {
    if (builtin.os.tag == .windows) {
        const appdata = env.get("APPDATA") orelse return null;
        return std.fmt.bufPrint(buf, "{s}\\neo-zig", .{appdata}) catch null;
    }
    if (env.get("XDG_CONFIG_HOME")) |xdg| {
        if (std.fs.path.isAbsolute(xdg)) return std.fmt.bufPrint(buf, "{s}/neo-zig", .{xdg}) catch null;
    }
    const home = env.get("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/.config/neo-zig", .{home}) catch null;
}

/// Read the settings, first writing the file if there is none. Any failure
/// (no home folder, read-only disk) leaves the defaults in place.
pub fn load(io: std.Io, env: *const std.process.Environ.Map) Parsed {
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_path = dirPath(&dir_buf, env) orelse return .{};
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, dir_path) catch return .{};
    var dir = cwd.openDir(io, dir_path, .{}) catch return .{};
    defer dir.close(io);

    var text_buf: [16 * 1024]u8 = undefined;
    const text = dir.readFile(io, FILE_NAME, &text_buf) catch |err| {
        if (err == error.FileNotFound) {
            dir.writeFile(io, .{ .sub_path = FILE_NAME, .data = TEMPLATE, .flags = .{ .exclusive = true } }) catch {};
        }
        return .{};
    };
    return parse(text);
}
