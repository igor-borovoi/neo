const std = @import("std");
const types = @import("types.zig");
const cloud_mod = @import("cloud.zig");
const Cloud = cloud_mod.Cloud;
const time = @import("time.zig");
const controls = @import("controls.zig");
const template = @import("template.zig");
const Editor = @import("editor.zig").Editor;
const MessageLayer = @import("message.zig").MessageLayer;

pub fn main(init: std.process.Init) !void {
    std.debug.print("Testing Zig neo without ncurses...\n", .{});

    const allocator = init.gpa;
    const io = init.io;

    var cloud = Cloud.init(allocator, io, .COLOR256, true);
    defer cloud.deinit();

    std.debug.print("Cloud initialized successfully!\n", .{});
    std.debug.print("Lines: {}, Cols: {}\n", .{ cloud.lines, cloud.cols });
    std.debug.print("Droplet density: {}\n", .{cloud.droplet_density});
    std.debug.print("Characters per second: {}\n", .{cloud.chars_per_sec});

    // Test reset (without ncurses)
    // This will test the timestamp initialization
    std.debug.print("Testing cloud reset...\n", .{});

    // Test reset functionality
    cloud.lines = 24;
    cloud.cols = 80;

    // Call reset to properly initialize everything
    cloud.reset() catch @panic("Reset failed");

    std.debug.print("col_stat initialized with {} columns\n", .{cloud.col_stat.items.len});

    // Initialize timestamps for spawnDroplets test
    const now = time.Instant.now(io);
    cloud.last_spawn_time = now;

    // Temporarily modify droplets_per_sec to force spawning for testing
    cloud.droplets_per_sec = 100.0; // High rate for testing

    // Create artificial time difference by sleeping
    time.sleep(io, 10 * std.time.ns_per_ms); // Sleep 10ms
    const future_time = time.Instant.now(io);

    cloud.spawnDroplets(future_time);

    // Keep high spawn rate for visual test
    // cloud.droplets_per_sec = original_dps;

    // Test Matrix rain effect simulation
    std.debug.print("\n=== Matrix Rain Effect Test ===\n", .{});

    // Verify Matrix effect is working
    var alive_count: usize = 0;
    for (cloud.droplets.items) |droplet| {
        if (droplet.is_alive) alive_count += 1;
    }

    if (alive_count > 0) {
        std.debug.print("✅ Matrix rain effect working! {} droplets active\n", .{alive_count});
    } else {
        std.debug.print("❌ No droplets spawned - Matrix effect not working\n", .{});
    }
    std.debug.print("Alive droplets: {}\n", .{alive_count});

    // Simulate a few frames of rain
    for (0..3) |frame| {
        std.debug.print("Frame {}:\n", .{frame});

        // Show droplet positions
        for (cloud.droplets.items) |droplet| {
            if (droplet.is_alive) {
                std.debug.print("  Droplet col={} head={d:.1} tail={d:.1}\n", .{ droplet.bound_col, droplet.head_pos, droplet.getTailPos() });
            }
        }

        // For testing, just call rain again
        cloud.rain();
    }

    // Speed must change the fall rate of live droplets and the spawn rate
    cloud.setSpeed(20);
    const spawn_before = cloud.droplets_per_sec;
    const rate_before = cloud.droplets.items[cloud.active_droplets.items[0]].chars_per_sec;
    cloud.setSpeed(100);
    const rate_after = cloud.droplets.items[cloud.active_droplets.items[0]].chars_per_sec;
    if (@abs(rate_after / rate_before - 5.0) > 0.01) @panic("setSpeed did not rescale live droplets");
    if (@abs(cloud.droplets_per_sec / spawn_before - 5.0) > 0.01) @panic("setSpeed did not rescale spawning");
    for (0..200) |_| cloud.speedDown();
    if (cloud.speed != cloud_mod.MIN_SPEED) @panic("speedDown did not reach the minimum");
    for (0..200) |_| cloud.speedUp();
    if (cloud.speed != cloud_mod.MAX_SPEED) @panic("speedUp did not reach the maximum");
    std.debug.print("setSpeed test passed!\n", .{});

    // Both binary digits must be reachable (index parity once hid half of every charset)
    cloud.setCharset(.BINARY);
    var seen = [_]bool{ false, false };
    for (0..64) |line| {
        const cp = cloud.getChar(@intCast(line), 5).codepoint;
        if (cp == '0' or cp == '1') seen[cp - '0'] = true;
    }
    if (!seen[0] or !seen[1]) @panic("getChar does not reach the whole charset");
    std.debug.print("getChar coverage test passed!\n", .{});

    // No two charsets may produce the same characters (some once fell back to ASCII)
    var pools: [controls.CHARSET_CYCLE.len][types.CHAR_POOL_SIZE]u21 = undefined;
    for (controls.CHARSET_CYCLE, 0..) |charset, i| {
        cloud.setCharset(charset);
        for (cloud.char_pool.items, 0..) |entry, j| pools[i][j] = entry.codepoint;
        for (pools[0..i], 0..) |*other, k| {
            if (std.mem.eql(u21, other, &pools[i])) {
                std.debug.print("{s} and {s} are the same\n", .{ controls.charsetName(charset), controls.charsetName(controls.CHARSET_CYCLE[k]) });
                @panic("duplicate charsets");
            }
        }
    }
    std.debug.print("charsets differ test passed!\n", .{});

    // Message layout must never fail or write outside the mask, at any size
    var layer = MessageLayer{};
    defer layer.deinit(allocator);
    const messages = [_][]const u8{ "", "   ", "HI", "Wake up, Neo...", "supercalifragilisticexpialidocious", "caf\u{e9} \u{65e5}\u{672c}", "{|}~" ** 60 };
    for (messages) |text| {
        try layer.setTemplate(allocator, text);
        for (1..40) |l| {
            for (1..140) |c| try layer.layout(allocator, l, c, 0);
        }
    }
    try layer.setTemplate(allocator, "HI");
    try layer.layout(allocator, 24, 80, 0);
    if (std.mem.indexOfScalar(bool, layer.mask.items, true) == null) @panic("message mask is empty");
    std.debug.print("message layout test passed!\n", .{});

    // Replacing a visible message keeps its brightness and moves the cells
    // from the old letters to the new ones over time, never all at once
    {
        const quarter_second = 250 * std.time.ns_per_ms;
        const size = 24 * 80;
        // Every cell takes part once the noise is below the intensity
        const always = 0;
        for (0..40) |_| layer.advance(quarter_second); // through the delay and the fade in
        if (layer.intensity != 1.0) @panic("message did not become visible");
        const old = try allocator.dupe(bool, layer.mask.items);
        defer allocator.free(old);

        try layer.setTemplate(allocator, "BYE");
        try layer.replace(allocator, 0);
        const new = try allocator.dupe(bool, layer.mask.items);
        defer allocator.free(new);
        if (std.mem.eql(bool, old, new)) @panic("replacement has the same letters");

        var changed_before: usize = 0;
        for (0..12) |step| {
            var changed: usize = 0;
            for (0..size) |i| {
                const is_letter = layer.cellState(i / 80, i % 80, always) == .letter;
                if (is_letter != old[i] and is_letter != new[i]) @panic("cell shows neither message");
                if (old[i] != new[i] and is_letter == new[i]) changed += 1;
            }
            if (step == 0 and changed != 0) @panic("old message was cut off at once");
            if (changed < changed_before) @panic("cells went back to the old message");
            if (layer.intensity != 1.0) @panic("brightness jumped during the change");
            changed_before = changed;
            layer.advance(quarter_second);
        }
        for (0..size) |i| {
            if ((layer.cellState(i / 80, i % 80, always) == .letter) != new[i]) @panic("change did not complete");
        }

        // Removing a visible message fades it out
        try layer.setTemplate(allocator, "");
        try layer.replace(allocator, 0);
        if (layer.intensity != 1.0) @panic("removed message vanished at once");
        layer.advance(quarter_second);
        if (layer.intensity >= 1.0 or layer.intensity <= 0.0) @panic("removed message is not fading");
        for (0..12) |_| layer.advance(quarter_second);
        if (layer.intensity != 0.0) @panic("removed message did not fade out");

        // A hidden message is replaced right away and fades in
        try layer.setTemplate(allocator, "HI");
        try layer.replace(allocator, 0);
        if (layer.intensity != 0.0) @panic("new message did not start hidden");
        layer.advance(quarter_second);
        if (layer.intensity <= 0.0) @panic("new message did not start to appear");
    }
    std.debug.print("message change test passed!\n", .{});

    // Templates, at 2024-02-29 12:45:09
    const cases = [_]struct { []const u8, []const u8, bool }{
        .{ "{time}", "12:45:09", true },
        .{ "{date}", "2024-02-29", true },
        .{ "at {TIME:HH:mm} on {date:DD.MM.YYYY}!", "at 12:45 on 29.02.2024!", true },
        .{ "{time:}", "12:45:09", true },
        .{ "{tiem} {time", "{tiem} {time", false },
        .{ "{x{time:ss}}", "{x09}", true },
        .{ "plain", "plain", false },
        .{ "{until:18:00}", "05:14:51", true },
        .{ "{until:12:45:10}", "00:00:01", true },
        .{ "{until:12:45:09}", "00:00:00", true },
        .{ "{until:12:45}", "00:00:00", true }, // rests for a minute
        .{ "{until:12:44:09}", "23:59:00", true }, // then aims for tomorrow
        .{ "{until:00:00}", "11:14:51", true },
        .{ "{until} {until:25:00} {until:18} {until:1:2:3:4}", "{until} {until:25:00} {until:18} {until:1:2:3:4}", false },
    };
    for (cases) |case| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const found = try template.expand(allocator, &out, case[0], 1709210709);
        if (!std.mem.eql(u8, out.items, case[1]) or found != case[2]) {
            std.debug.print("{s} gave {s}\n", .{ case[0], out.items });
            @panic("template expansion is wrong");
        }
    }
    std.debug.print("template test passed!\n", .{});

    // Settings file: the starting content gives the defaults, edits are read,
    // and a bad line is reported and leaves the default in place
    const config = @import("config.zig");
    const fresh = config.parse(config.TEMPLATE);
    if (fresh.bad_line != 0 or !std.meta.eql(fresh.theme, config.CustomTheme{})) @panic("the settings template is not the defaults");
    const edited = config.parse("# top\r\n[custom] # the color\r\ncolors = [\r\n  \"#102030\", # dim\r\n  '#AbCdEf' ,\"#ffffff\",\r\n]\r\nmessage = \"gradient\"\r\n[later]\r\nnonsense\r\n");
    if (edited.bad_line != 0 or edited.theme.len != 3 or edited.theme.message != null or
        edited.theme.colors[0] != 0x102030 or edited.theme.colors[1] != 0xabcdef or edited.theme.colors[2] != 0xffffff)
    {
        @panic("settings were not read");
    }
    const broken = config.parse("[custom]\ncolors = [\"#102030\"]\nmessage = \"green\"\nmessage = #ffd166\nspeed = \"3\"\n");
    if (broken.bad_line != 2 or !std.meta.eql(broken.theme, config.CustomTheme{})) @panic("bad settings were not rejected");
    std.debug.print("settings test passed!\n", .{});

    // Editor: insert in the middle, delete, submit
    var editor = Editor{};
    editor.open("NO");
    _ = editor.handleKey(.left);
    _ = editor.handleKey(.{ .char = 'E' });
    _ = editor.handleKey(.{ .char = 'x' });
    _ = editor.handleKey(.{ .char = 127 });
    if (!std.mem.eql(u8, editor.text(), "NEO")) @panic("editor editing is wrong");
    for (0..400) |_| _ = editor.handleKey(.{ .char = 'A' });
    if (editor.text().len != editor.buf.len) @panic("editor did not stop at its limit");
    if (editor.handleKey(.{ .char = '\n' }) != .submitted or editor.active) @panic("editor did not submit");
    std.debug.print("editor test passed!\n", .{});

    // Detail: fewer gradient steps at each level, never the head's pair; and the governor lowers the level for a terminal that is
    // behind, raises it again once it keeps up, and waits longer after a
    // raise that did not hold
    const detail = @import("detail.zig");
    const Detail = detail.Detail;
    const used = struct {
        fn count(level: Detail) usize {
            var pair_seen = [_]bool{false} ** 17;
            var n: usize = 0;
            for (1..16) |p| {
                const q = level.pair(@intCast(p), 15);
                // Flat is one pair for all, the others only round up
                if ((q < p and level != .flat) or q > 15) @panic("detail made a pair dimmer or out of range");
                if (!pair_seen[@intCast(q)]) n += 1;
                pair_seen[@intCast(q)] = true;
            }
            return n;
        }
    }.count;
    if (used(.full) != 15 or used(.plain) != 15 or used(.medium) != 8 or used(.low) != 4 or used(.flat) != 1) {
        @panic("detail levels use the wrong number of pairs");
    }
    if (Detail.low.pair(16, 15) != 16 or Detail.flat.pair(0, 15) != 0) @panic("detail changed a pair outside the gradient");
    if (Detail.medium.pair(1, 2) != 1) @panic("detail changed a palette too small to reduce");
    if (Detail.parse("medium") != .medium or Detail.parse("auto") != null) @panic("detail names are wrong");

    const sec = std.time.ns_per_s;
    const frame_ns = sec / 100;
    const run = struct {
        /// Feeds `seconds` of frames, `busy` of each spent writing; returns the level reached
        fn run(gov: *detail.Governor, start: Detail, seconds: usize, busy: u64) Detail {
            var level = start;
            for (0..seconds * 100) |_| {
                if (gov.frame(frame_ns, busy, level)) |next| level = next;
            }
            return level;
        }
    }.run;
    var gov = detail.Governor{};
    if (run(&gov, .full, 120, frame_ns / 20) != .full) @panic("governor lowered the detail of a terminal that keeps up");
    if (run(&gov, .full, 1, frame_ns) != .full) @panic("governor reacted to one slow second");
    if (run(&gov, .full, 1, frame_ns / 20) != .full) @panic("governor did not forget one slow second");
    if (run(&gov, .full, 2, frame_ns) != .plain) @panic("governor did not lower the detail");
    if (run(&gov, .plain, 60, frame_ns) != Detail.lowest) @panic("governor did not reach the lowest detail");
    if (run(&gov, .flat, 9, frame_ns / 20) != .flat) @panic("governor raised the detail too soon");
    if (run(&gov, .flat, 1, frame_ns / 20) != .low) @panic("governor did not raise the detail");
    // The raise did not hold: back down, and twice as long until the next try
    if (run(&gov, .low, 2, frame_ns) != .flat) @panic("governor did not take back a raise");
    if (run(&gov, .flat, 19, frame_ns / 20) != .flat) @panic("governor did not wait longer after a failed raise");
    if (run(&gov, .flat, 1, frame_ns / 20) != .low) @panic("governor gave up raising");
    gov.loadChanged();
    if (run(&gov, .low, 10, frame_ns / 20) != .medium) @panic("governor kept waiting after the load changed");
    // One write that blocks for seconds counts as that many slow seconds
    gov = .{};
    if (gov.frame(3 * sec, 3 * sec, .full) != .plain) @panic("governor missed a long blocked frame");
    // A stopped process is not a slow terminal
    gov = .{};
    if (gov.frame(3600 * sec, 3600 * sec, .full) != null) @panic("governor took a suspend for a slow terminal");
    // The `d` key goes around: auto, full ... flat, auto; Shift+D the other way
    var choice: ?Detail = null;
    for ([_]?Detail{ .full, .plain, .medium, .low, .flat, null }) |want| {
        choice = detail.cycle(choice, true);
        if (choice != want) @panic("detail does not cycle forward");
    }
    for ([_]?Detail{ .flat, .low, .medium, .plain, .full, null }) |want| {
        choice = detail.cycle(choice, false);
        if (choice != want) @panic("detail does not cycle backward");
    }
    if (!std.mem.eql(u8, detail.choiceName(null), "auto") or !std.mem.eql(u8, detail.choiceName(.low), "low")) @panic("detail choice names are wrong");
    std.debug.print("detail test passed!\n", .{});

    std.debug.print("spawnDroplets test passed!\n", .{});
    std.debug.print("Cloud reset test passed!\n", .{});
    std.debug.print("Zig neo core logic working correctly!\n", .{});
}
