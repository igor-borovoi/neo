const std = @import("std");
const types = @import("types.zig");
const cloud_mod = @import("cloud.zig");
const Cloud = cloud_mod.Cloud;
const time = @import("time.zig");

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

    std.debug.print("spawnDroplets test passed!\n", .{});
    std.debug.print("Cloud reset test passed!\n", .{});
    std.debug.print("Zig neo core logic working correctly!\n", .{});
}
