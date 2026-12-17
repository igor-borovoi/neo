//! Expands `{time}`, `{date}` and `{until:18:00}` placeholders in message text.
//!
//! `{name}` uses the default format, `{name:format}` a custom one built from
//! YYYY MM DD HH mm ss. `{until:HH:mm}` (or HH:mm:ss) counts down to the next
//! time the clock shows that. Anything unrecognized is kept as typed.
const std = @import("std");

const Placeholder = struct { name: []const u8, default_format: []const u8 };
const placeholders = [_]Placeholder{
    .{ .name = "time", .default_format = "HH:mm:ss" },
    .{ .name = "date", .default_format = "YYYY-MM-DD" },
};

/// A countdown rests at 00:00:00 this long before aiming for the next day
const UNTIL_REST_SECONDS = 60;

const Fields = struct { year: u32, month: u32, day: u32, hour: u32, minute: u32, second: u32 };

/// Append `template` to `out` with placeholders filled in. `local_seconds` is
/// local wall-clock time as seconds since 1970. Returns whether there were any.
pub fn expand(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    template: []const u8,
    local_seconds: i64,
) !bool {
    var found = false;
    var rest = template;
    while (std.mem.indexOfScalar(u8, rest, '{')) |open| {
        try out.appendSlice(allocator, rest[0..open]);
        rest = rest[open..];
        const close = std.mem.indexOfScalar(u8, rest, '}') orelse break;
        if (secondsUntil(rest[1..close], local_seconds)) |left| {
            var buf: [16]u8 = undefined;
            const text = std.fmt.bufPrint(&buf, "{d:0>2}:{d:0>2}:{d:0>2}", .{ left / 3600, left / 60 % 60, left % 60 }) catch unreachable;
            try out.appendSlice(allocator, text);
            found = true;
            rest = rest[close + 1 ..];
        } else if (formatFor(rest[1..close])) |format| {
            try appendFormatted(allocator, out, format, fieldsFrom(local_seconds));
            found = true;
            rest = rest[close + 1 ..];
        } else {
            try out.append(allocator, '{');
            rest = rest[1..];
        }
    }
    try out.appendSlice(allocator, rest);
    return found;
}

fn secondsUntil(body: []const u8, local_seconds: i64) ?u32 {
    const prefix = "until:";
    if (!std.ascii.startsWithIgnoreCase(body, prefix)) return null;
    const target = parseClock(body[prefix.len..]) orelse return null;
    const day = std.time.s_per_day;
    const now: i64 = @mod(local_seconds, day);
    const since: i64 = @mod(now - target, day);
    return if (since < UNTIL_REST_SECONDS) 0 else @intCast(day - since);
}

/// "HH:mm" or "HH:mm:ss" as seconds into the day
fn parseClock(text: []const u8) ?u32 {
    var parts = std.mem.splitScalar(u8, text, ':');
    const limits = [_]u32{ 24, 60, 60 };
    var total: u32 = 0;
    for (limits, 0..) |limit, i| {
        const part = parts.next() orelse if (i == 2) "0" else return null;
        const value = std.fmt.parseInt(u8, part, 10) catch return null;
        if (value >= limit) return null;
        total = total * 60 + value;
    }
    return if (parts.next() == null) total else null;
}

fn formatFor(body: []const u8) ?[]const u8 {
    const colon = std.mem.indexOfScalar(u8, body, ':');
    const name = body[0 .. colon orelse body.len];
    for (placeholders) |p| {
        if (!std.ascii.eqlIgnoreCase(name, p.name)) continue;
        const custom = if (colon) |c| body[c + 1 ..] else "";
        return if (custom.len > 0) custom else p.default_format;
    }
    return null;
}

fn appendFormatted(allocator: std.mem.Allocator, out: *std.ArrayList(u8), format: []const u8, f: Fields) !void {
    const codes = [_]struct { []const u8, u32 }{
        .{ "YYYY", f.year }, .{ "MM", f.month },  .{ "DD", f.day },
        .{ "HH", f.hour },   .{ "mm", f.minute }, .{ "ss", f.second },
    };
    var i: usize = 0;
    next: while (i < format.len) {
        for (codes) |code| {
            if (!std.mem.startsWith(u8, format[i..], code[0])) continue;
            var buf: [10]u8 = undefined;
            const digits = std.fmt.bufPrint(&buf, "{d:0>2}", .{code[1]}) catch unreachable;
            try out.appendSlice(allocator, digits);
            i += code[0].len;
            continue :next;
        }
        try out.append(allocator, format[i]);
        i += 1;
    }
}

fn fieldsFrom(local_seconds: i64) Fields {
    const epoch = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(local_seconds, 0)) };
    const year_day = epoch.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = epoch.getDaySeconds();
    return .{
        .year = year_day.year,
        .month = month_day.month.numeric(),
        .day = @as(u32, month_day.day_index) + 1,
        .hour = day_seconds.getHoursIntoDay(),
        .minute = day_seconds.getMinutesIntoHour(),
        .second = day_seconds.getSecondsIntoMinute(),
    };
}
