const std = @import("std");

const types = @import("types.zig");
const term = @import("term.zig");
const cloud_mod = @import("cloud.zig");
const Cloud = cloud_mod.Cloud;
const time = @import("time.zig");
const controls = @import("controls.zig");
const config = @import("config.zig");
const Editor = @import("editor.zig").Editor;
const detail_mod = @import("detail.zig");
const cheatsheet = @import("cheatsheet.zig");

const charsetName = controls.charsetName;
const cycleCharsetForward = controls.cycleCharsetForward;
const cycleCharsetBackward = controls.cycleCharsetBackward;

/// Shown where the notices are for the first seconds. Short, so it fits
/// a narrow window: the full list of keys is one key press away.
const START_HINT = " Space: pause and list the keys ";
const START_HINT_SECONDS = 6;
const PAUSE_NOTICE = " Paused - press Space to resume ";
/// Long enough to stay up for as long as anyone leaves it paused
const PAUSE_NOTICE_SECONDS = 365 * 24 * 60 * 60;

const NotificationState = struct {
    message: [64]u8 = undefined,
    message_len: usize = 0,
    deadline: time.Instant = .{},

    fn setMessage(self: *NotificationState, msg: []const u8, duration_sec: u64, now: time.Instant) void {
        const copy_len = @min(msg.len, self.message.len - 1);
        @memcpy(self.message[0..copy_len], msg[0..copy_len]);
        self.message[copy_len] = 0;
        self.message_len = copy_len;
        self.deadline = .{ .nanoseconds = now.nanoseconds + @as(i96, @intCast(duration_sec)) * std.time.ns_per_s };
    }

    fn isActive(self: *const NotificationState, now: time.Instant) bool {
        if (self.message_len == 0) return false;
        return now.order(self.deadline) == .lt;
    }

    fn getMessage(self: *const NotificationState) []const u8 {
        return self.message[0..self.message_len];
    }
};

const Column = struct {
    y: f32, // Current vertical position
    speed: f32, // Falling speed
    length: usize, // Trail length
    active: bool, // Whether this column is active
    frame_counter: usize, // For consistent animation
};

fn getTerminalSize() struct { width: usize, height: usize } {
    // Simple terminal size detection for now
    // In real terminals, this would check COLUMNS/LINES environment variables
    return .{ .width = 120, .height = 30 };
}

fn simpleMatrixMode(target_fps: f32, io: std.Io) !void {
    // Use dynamic terminal size detection
    const term_size = getTerminalSize();
    const num_cols = term_size.width;
    const num_rows = term_size.height;
    const max_trail = 8;

    var columns: [200]Column = undefined;
    var screen: [60][200]u8 = undefined;
    var seed: u64 = 0x1234567;

    // Initialize columns
    var i: usize = 0;
    while (i < num_cols) : (i += 1) {
        seed = seed *% 1103515245 +% 12345;
        columns[i] = Column{
            .y = -@as(f32, @floatFromInt(seed % 20)),
            .speed = 0.8 + @as(f32, @floatFromInt(seed % 5)) / 10.0,
            .length = seed % max_trail + 3,
            .active = true,
            .frame_counter = seed % 5,
        };
    }

    var frame_count: usize = 0;
    const target_period_ns = @as(u64, @intFromFloat(@round(1.0 / target_fps * 1.0e9)));
    var prev_time = time.Instant.now(io);

    while (true) {
        const now = time.Instant.now(io);

        // TODO: Add resize checking back when basic functionality works

        // Clear screen buffer
        var row: usize = 0;
        while (row < num_rows) : (row += 1) {
            var col_idx: usize = 0;
            while (col_idx < num_cols) : (col_idx += 1) {
                screen[row][col_idx] = ' ';
            }
        }

        // Update and draw columns
        var col_idx: usize = 0;
        while (col_idx < num_cols) : (col_idx += 1) {
            var col = &columns[col_idx];

            // Update position
            col.y += col.speed;

            // Reset column if it goes off screen
            if (col.y > @as(f32, @floatFromInt(num_rows + 3))) {
                seed = seed *% 1103515245 +% 12345;
                col.y = -@as(f32, @floatFromInt(seed % 10));
                col.speed = 0.8 + @as(f32, @floatFromInt(seed % 5)) / 10.0;
                col.length = seed % max_trail + 3;
                col.frame_counter = 0;
            }

            // Draw trail above the head (traditional Matrix style)
            var trail_pos: i32 = @as(i32, @intFromFloat(@floor(col.y))) - 1;
            var trail_idx: usize = 0;
            while (trail_idx < col.length and trail_pos >= 0) : (trail_idx += 1) {
                if (trail_pos >= 0 and @as(usize, @intCast(trail_pos)) < num_rows) {
                    const trail_row = @as(usize, @intCast(trail_pos));
                    // Use consistent seed for stable characters
                    const pos_seed = seed + @as(u64, col_idx) * 1000 + @as(u64, trail_idx) * 100 + @as(u64, trail_row) * 10;
                    const char_code = 33 + (pos_seed % 94); // ASCII 33-126
                    screen[trail_row][col_idx] = @as(u8, @intCast(char_code));
                }
                trail_pos -= 1;
            }

            // Draw the bright head
            const head_y = @floor(col.y);
            if (head_y >= 0 and head_y < @as(f32, @floatFromInt(num_rows))) {
                const head_row = @as(usize, @intFromFloat(head_y));
                seed = seed *% 1103515245 +% 12345;
                const char_code = 33 + (seed % 94);
                screen[head_row][col_idx] = @as(u8, @intCast(char_code));
            }
        }

        // Move cursor to top and print screen
        std.debug.print("\x1b[H", .{});
        var r: usize = 0;
        while (r < num_rows) : (r += 1) {
            var col: usize = 0;
            while (col < num_cols) : (col += 1) {
                std.debug.print("{c}", .{screen[r][col]});
            }
            std.debug.print("\n", .{});
        }

        // Frame timing
        const elapsed = now.since(prev_time);
        var delay: u64 = 0;
        if (elapsed < target_period_ns) {
            delay = target_period_ns - elapsed;
        }
        time.sleep(io, delay);
        prev_time = now;

        frame_count += 1;
        // Exit after 10 seconds for demo
        if (frame_count > @as(usize, @intFromFloat(@round(target_fps * 10)))) break;
    }
}

/// What is sent to the terminal: the frame rate and the shading detail, each
/// picked by hand or left to the governor.
const Quality = struct {
    /// null: auto
    detail_choice: ?detail_mod.Detail,
    fps_choice: ?u16,
    /// What it was launched with, for `r`
    detail_startup: ?detail_mod.Detail,
    fps_startup: ?u16,
    /// The frame rate in use
    fps: u16,
    governor: detail_mod.Governor = .{},
    /// A key changed something, so a notice of the governor's is out of date
    set_by_hand: bool = false,

    fn init(detail_choice: ?detail_mod.Detail, fps_choice: ?u16) Quality {
        return .{
            .detail_choice = detail_choice,
            .fps_choice = fps_choice,
            .detail_startup = detail_choice,
            .fps_startup = fps_choice,
            .fps = fps_choice orelse detail_mod.FPS_AUTO[0],
        };
    }

    fn setDetail(self: *Quality, cloud: *Cloud, choice: ?detail_mod.Detail) void {
        self.detail_choice = choice;
        // Auto starts from the top and works its way down if it has to
        cloud.setDetail(choice orelse .full);
        self.governor = .{};
        self.set_by_hand = true;
    }

    fn setFps(self: *Quality, choice: ?u16) void {
        self.fps_choice = choice;
        self.fps = choice orelse detail_mod.FPS_AUTO[0];
        self.governor = .{};
        self.set_by_hand = true;
    }

    fn frameNs(self: *const Quality) u64 {
        return std.time.ns_per_s / @as(u64, self.fps);
    }

    fn governed(self: *const Quality) bool {
        return self.fps_choice == null or self.detail_choice == null;
    }

    fn fpsCanDrop(self: *const Quality) bool {
        return self.fps_choice == null and detail_mod.autoFpsLower(self.fps) != null;
    }

    fn canLower(self: *const Quality, cloud: *const Cloud) bool {
        return self.fpsCanDrop() or (self.detail_choice == null and cloud.detail != detail_mod.Detail.lowest);
    }

    fn canRaise(self: *const Quality, cloud: *const Cloud) bool {
        return (self.detail_choice == null and cloud.detail != .full) or
            (self.fps_choice == null and detail_mod.autoFpsHigher(self.fps) != null);
    }

    /// Frames go first: down to 30 a second the rain still shows every step
    /// it takes, while less detail is there to see.
    fn lower(self: *Quality, cloud: *Cloud) void {
        if (self.fpsCanDrop()) {
            self.fps = detail_mod.autoFpsLower(self.fps).?;
        } else {
            cloud.setDetail(cloud.detail.lower());
        }
    }

    /// The other way around: the detail comes back before the frames do.
    fn raise(self: *Quality, cloud: *Cloud) void {
        if (self.detail_choice == null and cloud.detail != .full) {
            cloud.setDetail(cloud.detail.higher());
        } else {
            self.fps = detail_mod.autoFpsHigher(self.fps).?;
        }
    }
};

fn restartCloud(cloud: *Cloud) void {
    cloud.restart() catch |err| {
        std.debug.print("Restart failed: {}\n", .{err});
    };
}

fn resizeCloud(cloud: *Cloud) void {
    cloud.resize() catch |err| {
        std.debug.print("Resize failed: {}\n", .{err});
    };
}

fn handleInput(cloud: *Cloud, editor: *Editor, notification: *NotificationState, quality: *Quality, now: time.Instant) bool {
    const key = term.getKey();
    if (key == .none) return false;

    // Ctrl+C arrives as a raw key on Windows and must quit from the editor too
    const ctrl_c = key == .char and key.char == 3;
    if (editor.active and key != .resize and !ctrl_c) {
        switch (editor.handleKey(key)) {
            .editing => {},
            .submitted => {
                if (cloud.pause) cloud.togglePause();
                cloud.showMessage(editor.text()) catch return true;
            },
            .cancelled => cloud.force_draw_everything = true, // erase the box
        }
        return true;
    }

    switch (key) {
        .none => unreachable,
        .resize => resizeCloud(cloud),
        .up => {
            cloud.speedUp();
            var buf: [64]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, " Speed: {d:.0} ", .{cloud.speed}) catch return true;
            notification.setMessage(msg, 5, now);
        },
        .down => {
            cloud.speedDown();
            var buf: [64]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, " Speed: {d:.0} ", .{cloud.speed}) catch return true;
            notification.setMessage(msg, 5, now);
        },
        .right => {
            cloud.setCharset(cycleCharsetForward(cloud.charset));
            var buf: [64]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, " Charset: {s} ", .{charsetName(cloud.charset)}) catch return true;
            notification.setMessage(msg, 5, now);
        },
        .left => {
            cloud.setCharset(cycleCharsetBackward(cloud.charset));
            var buf: [64]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, " Charset: {s} ", .{charsetName(cloud.charset)}) catch return true;
            notification.setMessage(msg, 5, now);
        },
        .char => |ch| switch (ch) {
            'r' => {
                restartCloud(cloud);
                quality.setDetail(cloud, quality.detail_startup);
                quality.setFps(quality.fps_startup);
            },
            'd', 'D' => {
                quality.setDetail(cloud, detail_mod.cycle(quality.detail_choice, ch == 'd'));
                var buf: [64]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, " Detail: {s} ", .{detail_mod.choiceName(quality.detail_choice)}) catch return true;
                notification.setMessage(msg, 5, now);
            },
            'f', 'F' => {
                quality.setFps(detail_mod.cycleFps(quality.fps_choice, ch == 'f'));
                var buf: [64]u8 = undefined;
                const msg = if (quality.fps_choice) |fps|
                    std.fmt.bufPrint(&buf, " Frame rate: {d} ", .{fps}) catch return true
                else
                    " Frame rate: auto ";
                notification.setMessage(msg, 5, now);
            },
            '+', '=', '-', '_' => {
                cloud.stepDensity(ch == '+' or ch == '=');
                var buf: [64]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, " Density: {d:.1} ", .{cloud.density}) catch return true;
                notification.setMessage(msg, 5, now);
            },
            'p', ' ' => cloud.togglePause(),
            '\r', '\n' => editor.open(cloud.message.template.items),
            'c', 'C' => {
                const next = if (ch == 'c') controls.cycleColorForward(cloud.color) else controls.cycleColorBackward(cloud.color);
                cloud.setColor(next) catch return true;
                cloud.force_draw_everything = true;
                var buf: [64]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, " Color: {s} ", .{controls.colorName(cloud.color)}) catch return true;
                notification.setMessage(msg, 5, now);
            },
            // 27 is Esc; 3 is Ctrl+C delivered as a raw key on Windows
            'q', 27, 3 => cloud.raining = false,
            else => {},
        },
    }

    return true;
}

fn checkTerminalResize(cloud: *Cloud) void {
    const new_lines = term.lines();
    const new_cols = term.cols();

    if (new_lines != cloud.lines or new_cols != cloud.cols) {
        resizeCloud(cloud);
        term.clearScreen();
    }
}

fn printVersion() noreturn {
    std.debug.print("neo-zig 0.9.12 (Zig version)\n", .{});
    std.debug.print("Built from neo C++ version\n", .{});
    std.debug.print("Copyright (C) 2021 Stewart Reive\n", .{});
    std.debug.print("Zig port Copyright (C) 2025-2026 Ihar Baravy\n", .{});
    std.debug.print("Licensed under GPLv3+\n", .{});
    std.process.exit(0);
}

fn printHelp(appName: []const u8, env: *const std.process.Environ.Map) noreturn {
    std.debug.print("Usage: {s} [OPTIONS]\n", .{appName});
    std.debug.print("\n", .{});
    std.debug.print("Simulate the digital rain from \"The Matrix\"\n", .{});
    std.debug.print("\n", .{});
    std.debug.print("Options:\n", .{});
    std.debug.print("  -h, --help             show this help message\n", .{});
    std.debug.print("  -V, --version          print the version\n", .{});
    std.debug.print("  -S, --speed=NUM        set the scroll speed, 1-100 (default: 20)\n", .{});
    std.debug.print("  -c, --color=COLOR       set the color (green, gold, red, etc.; custom = the one in the settings file)\n", .{});
    std.debug.print("      --colormode=MODE    set color mode (0=mono, 16=16 colors, 256=256 colors, 32=truecolor)\n", .{});
    std.debug.print("  -m, --message=STR      reveal a message in the rain (Enter edits it while running)\n", .{});
    std.debug.print("                         {{time}} and {{date}} are filled in and tick, {{time:HH:mm}} sets a format\n", .{});
    std.debug.print("                         {{until:18:00}} counts down to a time of day\n", .{});
    std.debug.print("  -a, --async            asynchronous scroll speed\n", .{});
    std.debug.print("      --charset=STR      character set: katakana, mix, ascii, cyrillic, braille, greek, etc.\n", .{});
    std.debug.print("                         mix = Japanese 60%%, Cyrillic 20%%, Braille 12%%, ASCII 8%%\n", .{});
    std.debug.print("      --benchmark=SECS   run benchmark for specified seconds\n", .{});
    std.debug.print("      --seed=NUM         set random seed for reproducible results\n", .{});
    std.debug.print("      --no-glitch        disable glitch animation\n", .{});
    std.debug.print("      --fps=NUM          frame rate: auto, or 5-240 (default: auto)\n", .{});
    std.debug.print("      --detail=LEVEL     shading detail: auto, full, plain, medium, low, flat (default: auto)\n", .{});
    std.debug.print("                         auto: 60 frames a second and full detail; while the terminal cannot\n", .{});
    std.debug.print("                         keep up with the rain, first 30 and 20 frames, then less detail\n", .{});
    std.debug.print("      --density=NUM      how much rain falls, 0.1-1.0 of the usual amount (default: 1.0)\n", .{});
    std.debug.print("                         less rain is also less work for a slow terminal\n", .{});
    std.debug.print("      --droplets=NUM     set maximum number of droplets (default: based on terminal width)\n", .{});
    std.debug.print("\n", .{});
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    if (config.dirPath(&dir_buf, env)) |dir| {
        std.debug.print("Settings file (defines the custom color): {s}{c}{s}\n", .{ dir, std.fs.path.sep, config.FILE_NAME });
    }
    std.debug.print("If you see a blank screen, try --colormode=0 for monochrome mode.\n", .{});
    std.debug.print("This is a Zig port of the original C++ neo program.\n", .{});
    std.debug.print("See the C++ version for full feature support.\n", .{});
    std.process.exit(0);
}

pub fn main(init: std.process.Init) !void {
    // Simple argument parsing
    var args_iter = try init.minimal.args.iterateAllocator(init.gpa);
    defer args_iter.deinit();
    const program_name = args_iter.next() orelse "neo-zig";

    var usr_color_mode: types.ColorMode = .INVALID;
    var speed: f32 = cloud_mod.DEFAULT_SPEED;
    var fixed_detail: ?detail_mod.Detail = null; // null: chosen while running
    var fixed_fps: ?u16 = null; // null: chosen while running
    var show_help = false;
    var show_version = false;
    var requested_color: ?types.Color = null;
    var requested_charset: ?types.Charset = null;
    var async_mode_requested = false;
    var requested_message: ?[]const u8 = null;
    var benchmark_seconds: ?f32 = null;
    var seed: ?u64 = null;
    var disable_glitch = false;
    var droplet_count: ?u32 = null;
    var density: f32 = 1.0;

    while (args_iter.next()) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            show_help = true;
        } else if (std.mem.eql(u8, arg, "-V") or std.mem.eql(u8, arg, "--version")) {
            show_version = true;
        } else if (std.mem.eql(u8, arg, "-S") or std.mem.eql(u8, arg, "--speed") or
            std.mem.startsWith(u8, arg, "-S=") or std.mem.startsWith(u8, arg, "--speed="))
        {
            const speed_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: {s} requires a value\n", .{arg});
                    std.process.exit(1);
                };
            speed = std.fmt.parseFloat(f32, speed_str) catch {
                std.debug.print("Error: invalid speed value: {s}\n", .{speed_str});
                std.process.exit(1);
            };
        } else if (std.mem.eql(u8, arg, "-c") or std.mem.eql(u8, arg, "--color") or
            std.mem.startsWith(u8, arg, "-c=") or std.mem.startsWith(u8, arg, "--color="))
        {
            const color_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: {s} requires a value\n", .{arg});
                    std.process.exit(1);
                };

            if (std.mem.eql(u8, color_str, "green")) {
                requested_color = .GREEN;
            } else if (std.mem.eql(u8, color_str, "green2")) {
                requested_color = .GREEN2;
            } else if (std.mem.eql(u8, color_str, "green3")) {
                requested_color = .GREEN3;
            } else if (std.mem.eql(u8, color_str, "gold")) {
                requested_color = .GOLD;
            } else if (std.mem.eql(u8, color_str, "red")) {
                requested_color = .RED;
            } else if (std.mem.eql(u8, color_str, "blue")) {
                requested_color = .BLUE;
            } else if (std.mem.eql(u8, color_str, "cyan")) {
                requested_color = .CYAN;
            } else if (std.mem.eql(u8, color_str, "yellow")) {
                requested_color = .YELLOW;
            } else if (std.mem.eql(u8, color_str, "orange")) {
                requested_color = .ORANGE;
            } else if (std.mem.eql(u8, color_str, "purple")) {
                requested_color = .PURPLE;
            } else if (std.mem.eql(u8, color_str, "pink")) {
                requested_color = .PINK;
            } else if (std.mem.eql(u8, color_str, "rainbow")) {
                requested_color = .RAINBOW;
            } else if (std.mem.eql(u8, color_str, "gray")) {
                requested_color = .GRAY;
            } else if (std.mem.eql(u8, color_str, "pink2")) {
                requested_color = .PINK2;
            } else if (std.mem.eql(u8, color_str, "vaporwave")) {
                requested_color = .VAPORWAVE;
            } else if (std.mem.eql(u8, color_str, "custom")) {
                requested_color = .CUSTOM;
            }
        } else if (std.mem.eql(u8, arg, "--colormode") or std.mem.startsWith(u8, arg, "--colormode=")) {
            const mode_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: {s} requires a value\n", .{arg});
                    std.process.exit(1);
                };
            if (std.mem.eql(u8, mode_str, "0") or std.mem.eql(u8, mode_str, "mono")) {
                usr_color_mode = .MONO;
            } else if (std.mem.eql(u8, mode_str, "16")) {
                usr_color_mode = .COLOR16;
            } else if (std.mem.eql(u8, mode_str, "256")) {
                usr_color_mode = .COLOR256;
            } else if (std.mem.eql(u8, mode_str, "32")) {
                usr_color_mode = .TRUECOLOR;
            }
        } else if (std.mem.eql(u8, arg, "-m") or std.mem.eql(u8, arg, "--message") or
            std.mem.startsWith(u8, arg, "-m=") or std.mem.startsWith(u8, arg, "--message="))
        {
            requested_message = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: {s} requires a value\n", .{arg});
                    std.process.exit(1);
                };
        } else if (std.mem.eql(u8, arg, "-a") or std.mem.eql(u8, arg, "--async")) {
            async_mode_requested = true;
        } else if (std.mem.eql(u8, arg, "--charset") or std.mem.startsWith(u8, arg, "--charset=")) {
            const charset_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: {s} requires a value\n", .{arg});
                    std.process.exit(1);
                };

            if (std.mem.eql(u8, charset_str, "ascii")) {
                requested_charset = .DEFAULT;
            } else if (std.mem.eql(u8, charset_str, "extended")) {
                requested_charset = .EXTENDED_DEFAULT;
            } else if (std.mem.eql(u8, charset_str, "english")) {
                requested_charset = .ENGLISH_LETTERS;
            } else if (std.mem.eql(u8, charset_str, "digits") or std.mem.eql(u8, charset_str, "dec") or std.mem.eql(u8, charset_str, "decimal")) {
                requested_charset = .ENGLISH_DIGITS;
            } else if (std.mem.eql(u8, charset_str, "punc")) {
                requested_charset = .ENGLISH_PUNCTUATION;
            } else if (std.mem.eql(u8, charset_str, "bin") or std.mem.eql(u8, charset_str, "binary")) {
                requested_charset = .BINARY;
            } else if (std.mem.eql(u8, charset_str, "hex") or std.mem.eql(u8, charset_str, "hexadecimal")) {
                requested_charset = .HEX;
            } else if (std.mem.eql(u8, charset_str, "katakana")) {
                requested_charset = .KATAKANA;
            } else if (std.mem.eql(u8, charset_str, "greek")) {
                requested_charset = .GREEK;
            } else if (std.mem.eql(u8, charset_str, "cyrillic")) {
                requested_charset = .CYRILLIC;
            } else if (std.mem.eql(u8, charset_str, "arabic")) {
                requested_charset = .ARABIC;
            } else if (std.mem.eql(u8, charset_str, "hebrew")) {
                requested_charset = .HEBREW;
            } else if (std.mem.eql(u8, charset_str, "devanagari")) {
                requested_charset = .DEVANAGARI;
            } else if (std.mem.eql(u8, charset_str, "braille")) {
                requested_charset = .BRAILLE;
            } else if (std.mem.eql(u8, charset_str, "runic")) {
                requested_charset = .RUNIC;
            } else if (std.mem.eql(u8, charset_str, "mix") or std.mem.eql(u8, charset_str, "mixed")) {
                requested_charset = .MIX;
            } else {
                std.debug.print("Unsupported charset specified: {s}\n", .{charset_str});
                std.process.exit(1);
            }
        } else if (std.mem.eql(u8, arg, "--benchmark") or std.mem.startsWith(u8, arg, "--benchmark=")) {
            const bench_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: --benchmark requires a value\n", .{});
                    std.process.exit(1);
                };
            benchmark_seconds = std.fmt.parseFloat(f32, bench_str) catch null;
        } else if (std.mem.eql(u8, arg, "--seed") or std.mem.startsWith(u8, arg, "--seed=")) {
            const seed_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: --seed requires a value\n", .{});
                    std.process.exit(1);
                };
            seed = try std.fmt.parseInt(u64, seed_str, 10);
        } else if (std.mem.eql(u8, arg, "--detail") or std.mem.startsWith(u8, arg, "--detail=")) {
            const detail_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: --detail requires a value\n", .{});
                    std.process.exit(1);
                };
            if (std.mem.eql(u8, detail_str, "auto")) {
                fixed_detail = null;
            } else {
                fixed_detail = detail_mod.Detail.parse(detail_str) orelse {
                    std.debug.print("Unsupported detail level specified: {s}\n", .{detail_str});
                    std.process.exit(1);
                };
            }
        } else if (std.mem.eql(u8, arg, "--fps") or std.mem.startsWith(u8, arg, "--fps=")) {
            const fps_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: --fps requires a value\n", .{});
                    std.process.exit(1);
                };
            fixed_fps = detail_mod.parseFps(fps_str) orelse {
                std.debug.print("Unsupported frame rate specified: {s} (auto, or {d}-{d})\n", .{ fps_str, detail_mod.FPS_MIN, detail_mod.FPS_MAX });
                std.process.exit(1);
            };
        } else if (std.mem.eql(u8, arg, "--no-glitch")) {
            disable_glitch = true;
        } else if (std.mem.eql(u8, arg, "--droplets") or std.mem.startsWith(u8, arg, "--droplets=")) {
            const droplets_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: --droplets requires a value\n", .{});
                    std.process.exit(1);
                };
            droplet_count = try std.fmt.parseInt(u32, droplets_str, 10);
        } else if (std.mem.eql(u8, arg, "--density") or std.mem.startsWith(u8, arg, "--density=")) {
            const density_str = if (std.mem.indexOfScalar(u8, arg, '=')) |eq|
                arg[eq + 1 ..]
            else
                args_iter.next() orelse {
                    std.debug.print("Error: --density requires a value\n", .{});
                    std.process.exit(1);
                };
            density = std.fmt.parseFloat(f32, density_str) catch std.math.nan(f32);
            if (!(density >= cloud_mod.MIN_DENSITY and density <= cloud_mod.MAX_DENSITY)) {
                std.debug.print("Unsupported density specified: {s} ({d:.1}-{d:.1})\n", .{ density_str, cloud_mod.MIN_DENSITY, cloud_mod.MAX_DENSITY });
                std.process.exit(1);
            }
        }
    }

    if (show_help) {
        printHelp(program_name, init.environ_map);
    }

    if (show_version) {
        printVersion();
    }

    // Writes the settings file on the first run
    const settings = config.load(init.io, init.environ_map);

    // Initialize the terminal backend; resolves the effective color mode
    const color_mode = term.initTerm(usr_color_mode);
    defer term.endTerm();
    const use_ascii = term.wantsAscii();

    // Create cloud
    const allocator = init.gpa;

    var cloud = Cloud.init(allocator, init.io, color_mode, use_ascii);
    defer cloud.deinit();

    cloud.setSpeed(speed);
    cloud.setDensity(density);
    if (fixed_detail) |level| cloud.detail = level;
    cloud.custom_theme = settings.theme;

    // Apply requested charset
    if (requested_charset) |charset| {
        cloud.charset = charset;
    }

    // Apply async mode
    if (async_mode_requested) {
        cloud.setAsync(true);
    }

    // Apply glitch disable
    if (disable_glitch) {
        cloud.glitchy = false;
    }

    // Apply droplet count limit
    if (droplet_count) |count| {
        cloud.max_droplets_per_column = @as(u8, @intCast(@min(count, 255)));
    }

    // Apply message
    if (requested_message) |message| {
        try cloud.setMessage(message);
    }

    // Apply seed: use provided seed or generate random one
    const actual_seed: u64 = if (seed) |s| s else blk: {
        var buf: [8]u8 = undefined;
        init.io.random(&buf);
        break :blk @bitCast(buf);
    };
    cloud.setSeed(actual_seed);

    // Initialize - must call reset() first to get terminal dimensions
    try cloud.reset();

    // Initialize colors after reset (needs terminal dimensions)
    const color_to_use = requested_color orelse .GREEN;
    try cloud.setColor(color_to_use);
    try cloud.saveStartupSettings();

    // Benchmark tracking
    const benchmark_mode = benchmark_seconds != null;
    var bench_start_time: ?time.Instant = null;
    var bench_frame_count: u64 = 0;
    var bench_frame_times: std.ArrayList(u64) = undefined;
    var bench_droplet_counts: std.ArrayList(u32) = undefined;
    var bench_peak_droplets: u32 = 0;

    if (benchmark_mode) {
        bench_frame_times = std.ArrayList(u64).initCapacity(std.heap.page_allocator, 1000) catch @panic("OOM");
        bench_droplet_counts = std.ArrayList(u32).initCapacity(std.heap.page_allocator, 1000) catch @panic("OOM");
    }
    defer {
        if (benchmark_mode) {
            bench_frame_times.deinit(std.heap.page_allocator);
            bench_droplet_counts.deinit(std.heap.page_allocator);
        }
    }

    // Main loop
    var notification = NotificationState{};
    var editor = Editor{ .ascii_borders = use_ascii };
    var notice_width: usize = 0; // cells of its row the notification covers
    // Changes the program makes by itself are announced on the first row and
    // the keys on the second, so they never cover each other
    var auto_notice = NotificationState{};
    var auto_notice_width: usize = 0;
    var pause_notice_shown = false;
    var prev_time = time.Instant.now(init.io);
    // A benchmark must draw the same thing on every run
    var quality = Quality.init(fixed_detail, fixed_fps);
    var write_ns: u64 = 0; // how long the last frame took to reach the terminal
    var governed_speed = cloud.speed;
    var governed_density = cloud.density;
    var sheet_shown = false;
    var start_hint = NotificationState{};
    var start_hint_shown = false;
    if (!benchmark_mode) start_hint.setMessage(START_HINT, START_HINT_SECONDS, prev_time);
    var governed_cells = @as(u32, cloud.lines) * cloud.cols;

    if (settings.bad_line != 0) {
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, " " ++ config.FILE_NAME ++ ": line {d} ignored ", .{settings.bad_line}) catch "";
        notification.setMessage(msg, 8, prev_time);
    }

    while (cloud.raining) {
        const cur_time = time.Instant.now(init.io);

        _ = handleInput(&cloud, &editor, &notification, &quality, cur_time);

        // Say how to get out of a pause, since the screen just stands still.
        // The list of keys says it too, so this is for windows too small for it
        if (cloud.pause and !cheatsheet.fits()) {
            if (!notification.isActive(cur_time)) {
                notification.setMessage(PAUSE_NOTICE, PAUSE_NOTICE_SECONDS, cur_time);
                pause_notice_shown = true;
            }
        } else if (pause_notice_shown) {
            notification.message_len = 0;
            pause_notice_shown = false;
            cloud.force_draw_everything = true; // bring back the row under the notice
        }

        // Check for terminal resize every frame
        checkTerminalResize(&cloud);

        if (quality.set_by_hand) {
            // What the key picked has its own notice, the governor's is out of date
            quality.set_by_hand = false;
            auto_notice.message_len = 0;
        }
        if (quality.governed() and !benchmark_mode and !cloud.pause) {
            const cells = @as(u32, cloud.lines) * cloud.cols;
            if (cloud.speed != governed_speed or cloud.density != governed_density or cells != governed_cells) {
                governed_speed = cloud.speed;
                governed_density = cloud.density;
                governed_cells = cells;
                quality.governor.loadChanged();
            }
            const step = quality.governor.frame(cur_time.since(prev_time), write_ns, quality.frameNs(), quality.canLower(&cloud), quality.canRaise(&cloud));
            if (step) |dir| {
                if (dir == .lower) quality.lower(&cloud) else quality.raise(&cloud);
                // Both at once: the changes can come a second apart, and one
                // notice would cover the other
                var buf: [64]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, " Auto: {d} fps, detail {s} ", .{ quality.fps, cloud.detail.name() }) catch "";
                auto_notice.setMessage(msg, 3, cur_time);
            }
        }

        // Initialize benchmark start time on first frame
        if (benchmark_mode and bench_start_time == null) {
            bench_start_time = cur_time;
        }

        // The keys, for as long as it stands still. The message box takes its place
        const show_sheet = cloud.pause and !editor.active and cheatsheet.fits();
        if (sheet_shown and !show_sheet) cloud.force_draw_everything = true; // bring back the rain under it
        sheet_shown = show_sheet;

        // Its job is done once the pause has been found
        if (cloud.pause) start_hint.message_len = 0;
        // A notice for a key takes its place
        const show_hint = start_hint.isActive(cur_time) and !notification.isActive(cur_time) and term.cols() >= START_HINT.len;
        if (start_hint_shown and !show_hint) cloud.force_draw_everything = true;
        start_hint_shown = show_hint;

        cloud.rain();

        // Notification overlay (takes precedence over benchmark)
        const notification_active = notification.isActive(cur_time);
        // The notice covers only its own cells, the rain keeps running beside
        // it. Once it gets shorter or goes away, the next frame redraws the
        // rain it was hiding.
        const new_notice_width = if (notification_active) notification.getMessage().len else 0;
        if (new_notice_width < notice_width) cloud.force_draw_everything = true;
        notice_width = new_notice_width;
        const auto_notice_active = auto_notice.isActive(cur_time) and term.lines() > 1;
        const new_auto_width = if (auto_notice_active) auto_notice.getMessage().len else 0;
        if (new_auto_width < auto_notice_width) cloud.force_draw_everything = true;
        auto_notice_width = new_auto_width;
        // The first row is for what the program changes by itself, the second
        // for the keys and the start hint, so neither covers the other
        const key_row: u16 = if (term.lines() > 1) 1 else 0;
        if (auto_notice_active) term.printOverlay(0, 0, auto_notice.getMessage());
        if (show_hint) term.printOverlay(key_row, 0, START_HINT);
        if (notification_active) {
            term.printOverlay(key_row, 0, notification.getMessage());
        } else if (benchmark_mode) {
            // Benchmark overlay
            const frame_start = time.Instant.now(init.io);

            bench_frame_count += 1;

            const active_droplets: u32 = @intCast(cloud.active_droplets.items.len);
            if (active_droplets > bench_peak_droplets) {
                bench_peak_droplets = active_droplets;
            }

            // Calculate elapsed benchmark time
            const bench_elapsed_ns = cur_time.since(bench_start_time.?);
            const bench_elapsed_sec = @as(f64, @floatFromInt(bench_elapsed_ns)) / 1.0e9;
            const bench_total_sec = benchmark_seconds.?;

            // Calculate current FPS
            const frame_time_ns = cur_time.since(prev_time);
            const current_fps = if (frame_time_ns > 1) 1.0e9 / @as(f64, @floatFromInt(frame_time_ns)) else 1.0;

            // Draw benchmark overlay at start of first row with reverse video
            var overlay_buf: [80]u8 = undefined;
            const overlay = std.fmt.bufPrint(&overlay_buf, " {d:5.0}/s D:{d:3} {d:.1}/{d:.0}s ", .{
                current_fps, active_droplets, bench_elapsed_sec, bench_total_sec,
            }) catch "";
            term.printOverlay(0, 5, overlay);

            // Track frame time (excluding overlay drawing)
            const frame_end = time.Instant.now(init.io);
            const actual_frame_ns = frame_end.since(frame_start);
            bench_frame_times.append(std.heap.page_allocator, actual_frame_ns) catch {};
            bench_droplet_counts.append(std.heap.page_allocator, active_droplets) catch {};

            // Check if benchmark is complete
            if (bench_elapsed_sec >= bench_total_sec) {
                cloud.raining = false;
            }
        }

        if (editor.active) {
            editor.draw();
            cloud.current_attr = null; // the box changed the terminal attributes
        } else if (show_sheet) {
            cheatsheet.draw(use_ascii);
            cloud.current_attr = null;
        }

        const write_start = time.Instant.now(init.io);
        term.refresh();
        const frame_end = time.Instant.now(init.io);
        write_ns = frame_end.since(write_start);

        if (!benchmark_mode) {
            const spent = frame_end.since(cur_time);
            const frame_ns = quality.frameNs();
            if (spent < frame_ns) time.sleep(init.io, frame_ns - spent);
        }

        prev_time = cur_time;
    }

    // Show benchmark results
    if (benchmark_mode and bench_frame_count > 0) {
        term.endTerm();

        // Calculate statistics
        var total_frame_ns: u64 = 0;
        var min_frame_ns: u64 = std.math.maxInt(u64);
        var max_frame_ns: u64 = 0;
        var total_droplets: u64 = 0;

        for (bench_frame_times.items) |ft| {
            total_frame_ns += ft;
            if (ft < min_frame_ns) min_frame_ns = ft;
            if (ft > max_frame_ns) max_frame_ns = ft;
        }
        for (bench_droplet_counts.items) |dc| {
            total_droplets += dc;
        }

        const avg_frame_ns = total_frame_ns / bench_frame_count;
        const avg_frame_ms = @as(f64, @floatFromInt(avg_frame_ns)) / 1.0e6;
        const min_frame_ms = @as(f64, @floatFromInt(min_frame_ns)) / 1.0e6;
        const max_frame_ms = @as(f64, @floatFromInt(max_frame_ns)) / 1.0e6;
        const avg_droplets = @as(f64, @floatFromInt(total_droplets)) / @as(f64, @floatFromInt(bench_frame_count));

        // Calculate actual duration from benchmark timing
        const bench_end_time = time.Instant.now(init.io);
        const actual_duration_ns = bench_end_time.since(bench_start_time.?);
        const actual_duration = @as(f64, @floatFromInt(actual_duration_ns)) / 1.0e9;
        const throughput = @as(f64, @floatFromInt(bench_frame_count)) / actual_duration;

        const cols: u32 = cloud.cols;
        const lines: u32 = cloud.lines;

        var bench_buf: [512]u8 = undefined;
        var bench_fba = std.heap.FixedBufferAllocator.init(&bench_buf);

        const printRow = struct {
            fn printRow(fba: *std.heap.FixedBufferAllocator, comptime fmt: []const u8, args: anytype) void {
                fba.end_index = 0; // Reset buffer for each row
                const content = std.fmt.allocPrint(fba.allocator(), fmt, args) catch return;
                const content_len = std.unicode.utf8CountCodepoints(content) catch content.len;
                const padding = if (content_len < 58) 58 - content_len else 0;
                const spaces = " " ** 80;
                std.debug.print("║{s}{s}║\n", .{ content, spaces[0..padding] });
            }
        }.printRow;

        std.debug.print("\n", .{});
        std.debug.print("╔══════════════════════════════════════════════════════════╗\n", .{});
        std.debug.print("║                  BENCHMARK RESULTS                       ║\n", .{});
        std.debug.print("╠══════════════════════════════════════════════════════════╣\n", .{});
        printRow(&bench_fba, "  Terminal:      {d} cols × {d} lines", .{ cols, lines });
        printRow(&bench_fba, "  Duration:      {d:.1} seconds", .{actual_duration});
        printRow(&bench_fba, "  Seed:          {d}", .{actual_seed});
        std.debug.print("╠══════════════════════════════════════════════════════════╣\n", .{});
        printRow(&bench_fba, "  Frames:        {d}", .{bench_frame_count});
        printRow(&bench_fba, "  Throughput:    {d:.1}/s", .{throughput});
        const avg_frame_us = avg_frame_ms * 1000.0;
        const min_frame_us = min_frame_ms * 1000.0;
        const max_frame_us = max_frame_ms * 1000.0;
        printRow(&bench_fba, "  Render time:   {d:.1} µs avg ({d:.1} - {d:.1} µs)", .{ avg_frame_us, min_frame_us, max_frame_us });
        std.debug.print("╠══════════════════════════════════════════════════════════╣\n", .{});
        printRow(&bench_fba, "  Droplets:      {d:.1} avg / {d} peak", .{ avg_droplets, bench_peak_droplets });
        std.debug.print("╚══════════════════════════════════════════════════════════╝\n", .{});
        std.debug.print("\n", .{});
    }
}
