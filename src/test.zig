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

    // Every character must take exactly one cell and stay in it. The half-width
    // voiced sound marks do not: some terminals join them onto the cell before
    for ([_]types.Charset{ .MIX, .KATAKANA, .CYRILLIC, .GREEK, .BRAILLE, .ARABIC, .HEBREW, .DEVANAGARI, .RUNIC }) |set| {
        cloud.setCharset(set);
        for (cloud.char_pool.items) |entry| {
            const cp = entry.codepoint;
            const joins = cp == 0xFF9E or cp == 0xFF9F or (cp >= 0x0300 and cp <= 0x036F) or
                (cp >= 0x0591 and cp <= 0x05C7) or (cp >= 0x064B and cp <= 0x065F) or
                (cp >= 0x0900 and cp <= 0x0903) or (cp >= 0x093A and cp <= 0x094F and cp != 0x093D);
            if (joins) @panic("a charset holds a character that joins onto the one before it");
        }
    }
    std.debug.print("charset cells test passed!\n", .{});

    // Density: clamped, stepped in whole tenths, less of it starts fewer streams
    cloud.lines = 24;
    cloud.cols = 80;
    cloud.setDensity(1.0);
    const full_rate = cloud.droplets_per_sec;
    cloud.setDensity(0.5);
    if (!(cloud.droplets_per_sec < full_rate * 0.5)) @panic("half density does not thin the rain");
    try cloud.saveStartupSettings();
    cloud.stepDensity(false);
    if (@abs(cloud.density - 0.4) > 0.001) @panic("density step down");
    for (0..20) |_| cloud.stepDensity(false);
    if (cloud.density != cloud_mod.MIN_DENSITY) @panic("density lower bound");
    for (0..20) |_| cloud.stepDensity(true);
    if (cloud.density != cloud_mod.MAX_DENSITY) @panic("density upper bound");
    if (@abs(cloud.droplets_per_sec - full_rate) > 0.001) @panic("full density changes the spawn rate");
    // (`restart` itself needs a terminal: the wasm build is checked for that)
    if (@abs(cloud.startup.density - 0.5) > 0.001) @panic("the launch density is not kept for restart");
    cloud.setDensity(1.0);
    try cloud.saveStartupSettings();
    std.debug.print("density test passed!\n", .{});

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
    const long_message = comptime blk: {
        var buf: [4 * 60]u8 = undefined;
        for (0..60) |i| @memcpy(buf[i * 4 ..][0..4], "{|}~");
        const frozen = buf;
        break :blk frozen;
    };
    const messages = [_][]const u8{ "", "   ", "HI", "Wake up, Neo...", "supercalifragilisticexpialidocious", "caf\u{e9} \u{65e5}\u{672c}", &long_message };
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

    // Detail: fewer gradient steps at each level, never the head's pair. The
    // governor lowers for a terminal that is behind, raises again once it
    // keeps up with room to spare, and waits longer after a raise that did
    // not hold
    const detail = @import("detail.zig");
    const Detail = detail.Detail;
    const used = struct {
        fn count(level: Detail) usize {
            var pair_seen: [17]bool = @splat(false);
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
    // Below full, what was bold is brighter instead: by a sixth of its own
    // brightness (so not at all in a dim tail), within the range, onto a pair
    // the level uses; flat and full leave it alone
    if (Detail.plain.streamPair(5, true, 15) != 5 or Detail.plain.streamPair(7, true, 15) != 8 or
        Detail.plain.streamPair(13, true, 15) != 15 or Detail.plain.streamPair(7, false, 15) != 7 or
        Detail.plain.streamPair(15, true, 15) != 15 or Detail.medium.streamPair(8, true, 15) != 10 or
        Detail.medium.streamPair(8, false, 15) != 8 or Detail.low.streamPair(12, true, 15) != 15 or
        Detail.flat.streamPair(5, true, 15) != Detail.flat.streamPair(5, false, 15) or
        Detail.full.streamPair(5, true, 15) != 5 or Detail.plain.streamPair(16, true, 15) != 16 or
        Detail.plain.streamPair(1, true, 2) != 1)
    {
        @panic("bold does not turn into brightness below full detail");
    }
    if (Detail.parse("medium") != .medium or Detail.parse("auto") != null) @panic("detail names are wrong");

    const sec = std.time.ns_per_s;
    const target_ns = sec / 100;
    const Feed = struct {
        gov: detail.Governor = .{},
        lowered: u32 = 0,
        raised: u32 = 0,

        /// Feeds `seconds` of frames that each took `frame_ns`, `write_ns` of it writing
        fn run(self: *@This(), seconds: u64, frame_ns: u64, write_ns: u64) void {
            self.lowered = 0;
            self.raised = 0;
            for (0..seconds * sec / frame_ns) |_| {
                if (self.gov.frame(frame_ns, write_ns, target_ns, true, true)) |step| switch (step) {
                    .lower => self.lowered += 1,
                    .raise => self.raised += 1,
                };
            }
        }
    };
    var feed = Feed{};
    // Busy nine tenths of the time, but every frame on time: nothing to lower, no room to raise
    feed.run(120, target_ns, target_ns * 9 / 10);
    if (feed.lowered != 0 or feed.raised != 0) @panic("governor changed something for a terminal that just keeps up");
    // Writes that take twice the frame time: the terminal is behind
    const calm = target_ns / 20;
    feed.run(1, 2 * target_ns, 2 * target_ns);
    if (feed.lowered != 0) @panic("governor reacted to one slow second");
    feed.run(1, target_ns, target_ns / 2);
    feed.run(1, 2 * target_ns, 2 * target_ns);
    if (feed.lowered != 0) @panic("governor did not forget one slow second");
    feed.run(1, 2 * target_ns, 2 * target_ns);
    if (feed.lowered != 1) @panic("governor did not lower after two slow seconds");
    feed.run(3, 2 * target_ns, 2 * target_ns);
    if (feed.lowered != 3) @panic("governor did not keep lowering while behind");
    feed.run(9, target_ns, calm);
    if (feed.raised != 0) @panic("governor raised too soon");
    feed.run(1, target_ns, calm);
    if (feed.raised != 1) @panic("governor did not raise");
    // The raise did not hold: back down, and twice as long until the next try
    feed.run(2, 2 * target_ns, 2 * target_ns);
    if (feed.lowered == 0) @panic("governor did not take back a raise");
    feed.run(19, target_ns, calm);
    if (feed.raised != 0) @panic("governor did not wait longer after a failed raise");
    feed.run(1, target_ns, calm);
    if (feed.raised != 1) @panic("governor gave up raising");
    feed.gov.loadChanged();
    feed.run(10, target_ns, calm);
    if (feed.raised != 1) @panic("governor kept waiting after the load changed");
    // Nothing left to lower or to raise
    var gov = detail.Governor{};
    for (0..500) |_| if (gov.frame(2 * target_ns, 2 * target_ns, target_ns, false, true) != null) @panic("governor lowered below the lowest");
    gov = .{};
    for (0..2000) |_| if (gov.frame(target_ns, calm, target_ns, true, false) != null) @panic("governor raised above the highest");
    // One write that blocks for seconds counts as that many slow seconds
    gov = .{};
    if (gov.frame(3 * sec, 3 * sec, target_ns, true, true) != .lower) @panic("governor missed a long blocked frame");
    // A stopped process is not a slow terminal
    gov = .{};
    if (gov.frame(3600 * sec, 3600 * sec, target_ns, true, true) != null) @panic("governor took a suspend for a slow terminal");

    // Frame rate: "auto" or a number in range; the `f` key goes around auto,
    // 120, 60, 30, 20, and a rate in between moves to the next step
    if (detail.parseFps("auto") == null or detail.parseFps("auto").? != null) @panic("fps auto was not read");
    if (detail.parseFps("30").? != 30 or detail.parseFps("0") != null or detail.parseFps("999") != null or detail.parseFps("x") != null) @panic("fps was not read");
    if (detail.autoFpsLower(60) != 30 or detail.autoFpsLower(30) != 20 or detail.autoFpsLower(20) != null or
        detail.autoFpsHigher(20) != 30 or detail.autoFpsHigher(30) != 60 or detail.autoFpsHigher(60) != null)
    {
        @panic("the automatic frame rates do not step");
    }
    var fps: ?u16 = null;
    for ([_]?u16{ 120, 60, 30, 20, null }) |want| {
        fps = detail.cycleFps(fps, true);
        if (fps != want) @panic("fps does not cycle forward");
    }
    for ([_]?u16{ 20, 30, 60, 120, null }) |want| {
        fps = detail.cycleFps(fps, false);
        if (fps != want) @panic("fps does not cycle backward");
    }
    if (detail.cycleFps(45, true) != 30 or detail.cycleFps(45, false) != 60 or detail.cycleFps(10, true) != null or detail.cycleFps(240, false) != null) @panic("fps between the steps does not cycle");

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
